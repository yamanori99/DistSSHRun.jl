if !isdefined(@__MODULE__, :_run_kit_setup)

    # Run the kit `setup` CLI as a subprocess (for CLI exit-code tests).
    #
    # Kit logs land under `<project>/.distsshkit/setup/`. When `project_root` is
    # omitted, use an ephemeral host so unit tests never write into the kit checkout.
    # SSH E2E passes an explicit durable host under `test/artifacts/ssh-e2e/`.
    # Child `setup` / `up` command. The second value is a temp host to remove
    # after the process exits. `nothing` means the caller owns `project_root`.
    function _kit_setup_cmd(;
            setup_args::AbstractVector,
            command::AbstractString = "setup",
            kit_root::String = _kit_root(),
            julia::String = _julia_exe(),
            project_root = nothing,
            extra_env::Dict{String, String} = Dict{String, String}()
        )
        args = String[String(a) for a in setup_args]
        owned = project_root === nothing
        proj = owned ? abspath(string(mktempdir())) : abspath(string(project_root))
        try
            owned && _write_host_project!(proj, "SetupCliHost")
            owned && _git_init_min!(proj)
            cmd = _kit_cli_cmd(vcat([String(command)], args); julia = julia, project = kit_root)
            base = Dict{String, String}(
                "DISTSSH_YES" => "1",
                "DISTSSH_PROJECT_ROOT" => proj
            )
            env = _child_julia_env(merge(base, extra_env))
            return setenv(cmd, env), owned ? proj : nothing
        catch
            owned && _rm_tempdir!(proj)
            rethrow()
        end
    end

    function _run_kit_setup(;
            setup_args::AbstractVector,
            command::AbstractString = "setup",
            kit_root::String = _kit_root(),
            julia::String = _julia_exe(),
            project_root = nothing,
            extra_env::Dict{String, String} = Dict{String, String}()
        )
        cmd, tmp = _kit_setup_cmd(;
            setup_args,
            command,
            kit_root,
            julia,
            project_root,
            extra_env
        )
        try
            return _run_subprocess(cmd)
        finally
            tmp === nothing || _rm_tempdir!(tmp)
        end
    end

    # Same children as `_run_kit_setup`, `_subprocess_width()` at a time.
    # Temp hosts stay up while any process in `calls` is still running.
    function _run_kit_setups(calls::AbstractVector)
        prepared = map(calls) do call
            _kit_setup_cmd(; call...)
        end
        try
            return _run_subprocesses(Cmd[cmd for (cmd, _) in prepared])
        finally
            for (_, tmp) in prepared
                tmp === nothing || _rm_tempdir!(tmp)
            end
        end
    end

    # `up add` then `up default` for the same channel and hosts.
    #
    # The old host-only `up` aligned in one shot. Verbs are separate: install the
    # kit channel, then switch the default. `default` confirms unless
    # `DISTSSH_YES` is set (`_run_kit_setup` sets it).
    function _run_kit_up_align(
            tail::AbstractVector;
            project_root,
            extra_env::Dict{String, String}
        )
        proc_add, out_add = _run_kit_setup(;
            command = "up",
            setup_args = ["add", tail...],
            project_root = project_root,
            extra_env = extra_env
        )
        proc_add.exitcode == 0 || return proc_add, out_add
        proc_def, out_def = _run_kit_setup(;
            command = "up",
            setup_args = ["default", tail...],
            project_root = project_root,
            extra_env = extra_env
        )
        return proc_def, out_add * out_def
    end

    # Apply a quiet+yes kit CLI session for bang-API setup tests (flags only;
    # callers that need auto-confirm must also set `session.cli_session.yes`).
    function _apply_quiet_setup_session!()
        DistSSHRun.apply_shared_cli_flags!(DistSSHRun.CliSharedFlags(quiet = true, yes = true))
        return nothing
    end

    # Redirect stdin/stdout to temp files; return `(captured_stdout, f's return value)`.
    #
    # Use only when asserting on printed messages. For return-value checks, prefer
    # `_apply_quiet_setup_session!` / `report=false` instead of discarding stdout.
    #
    # `probe_suspend=true` feeds stdin through a pipe after `PROGRESS_SUSPEND`
    # is already up (confirm `readline` is blocked) and returns that count as a
    # third value.
    function _capture_stdio(f::Function; probe_suspend::Bool = false)
        seen = Ref(0)
        return mktemp() do _stdin_path, stdin_io
            mktemp() do stdout_path, stdout_io
                value = if probe_suspend
                    pin = Pipe()
                    Base.link_pipe!(pin)
                    redirect_stdout(stdout_io) do
                        redirect_stdin(pin) do
                            feeder = @async begin
                                try
                                    t0 = time()
                                    while DistSSHRun.PROGRESS_SUSPEND[] == 0
                                        (time() - t0) > 5 && error("timeout waiting for progress suspend")
                                        yield()
                                    end
                                    seen[] = DistSSHRun.PROGRESS_SUSPEND[]
                                    write(pin.in, read(stdin_io))
                                finally
                                    close(pin.in)
                                end
                                return nothing
                            end
                            v = f(stdin_io, stdout_io)
                            wait(feeder)
                            return v
                        end
                    end
                else
                    redirect_stdout(stdout_io) do
                        redirect_stdin(stdin_io) do
                            f(stdin_io, stdout_io)
                        end
                    end
                end
                flush(stdout_io)
                out = read(stdout_path, String)
                probe_suspend || return out, value
                return out, value, seen[]
            end
        end
    end

    # Like `_capture_stdio`, for stderr: what it got, and the value of `f`.
    function _capture_stderr(f::Function)
        return mktemp() do path, io
            value = redirect_stderr(f, io)
            flush(io)
            return read(path, String), value
        end
    end

    function with_kit_noninteractive(f::Function, flag::Bool)
        prev = DistSSHRun.kit_noninteractive()
        DistSSHRun.set_kit_noninteractive!(flag)
        try
            return f()
        finally
            DistSSHRun.set_kit_noninteractive!(prev)
        end
    end

    # Run `f` with kit verbosity `v`, then restore the previous value.
    #
    # Use this whenever a test asserts on captured kit stdout. `Pkg.test()` pins
    # `:progress` (TTY CLI default); do not assume the module-load `:verbose`.
    function with_kit_verbosity(f, v::Symbol)
        prev = DistSSHRun.kit_verbosity()
        try
            DistSSHRun.set_kit_verbosity!(v)
            return f()
        finally
            DistSSHRun.close_log_file()
            DistSSHRun.progress_done!()
            DistSSHRun._set_kit_progress_sidecar!(nothing)
            DistSSHRun.set_kit_verbosity!(prev)
        end
    end

    # Seed `CURRENT_PROGRESS[]` so confirm paths enter `with_kit_progress_suspended`
    # with a live bar, restoring the previous progress state afterwards.
    #
    # Assert `PROGRESS_SUSPEND[] > 0` *during* stdin read (`probe_suspend`
    # on `_capture_stdio`), then `== 0` after the op returns (#374).
    # Post-return `drawn` / `cursor_hidden` are reset by cleanup even without
    # a live `KIT_PROGRESS_IO`, so they do not prove the prompt hid the bar.
    function _with_active_kit_progress(f::Function)
        prev = DistSSHRun.CURRENT_PROGRESS[]
        st = DistSSHRun.ProgressState("op", 1, 0, "op")
        DistSSHRun.CURRENT_PROGRESS[] = st
        try
            return f(st)
        finally
            DistSSHRun.CURRENT_PROGRESS[] = prev
        end
    end

    # Run the kit `go` CLI as a subprocess.
    #
    # Same project-root rule as [`_run_kit_setup`](@ref): omit `project_root` only for
    # ephemeral unit hosts; SSH E2E passes a kept host explicitly.
    function _run_kit_go(;
            script::AbstractString,
            hosts::Vector{String} = String[],
            script_args::Vector{String} = String[],
            kit_root::String = _kit_root(),
            julia::String = _julia_exe(),
            project_root = nothing,
            go_flags::Vector{String} = String[],
            extra_env::Dict{String, String} = Dict{String, String}()
        )
        function _run(proj)
            cmd = _kit_cli_cmd(
                vcat(["go"], go_flags, hosts, [String(script)], script_args);
                julia = julia,
                project = kit_root
            )
            base = Dict{String, String}(
                "DISTSSH_YES" => "1",
                "DISTSSH_PROJECT_ROOT" => proj
            )
            env = _child_julia_env(merge(base, extra_env))
            return _run_subprocess(setenv(cmd, env))
        end
        if project_root !== nothing
            return _run(abspath(string(project_root)))
        end
        return _with_tempdir() do proj
            _write_host_project!(proj, "GoCliHost")
            return _run(proj)
        end
    end

    # Run the kit `hostinfo` CLI as a subprocess.
    #
    # Same project-root rule as [`_run_kit_setup`](@ref).
    function _run_kit_hostinfo(;
            hostinfo_args::Vector{String},
            kit_root::String = _kit_root(),
            julia::String = _julia_exe(),
            project_root = nothing,
            extra_env::Dict{String, String} = Dict{String, String}()
        )
        function _run(proj)
            cmd = _kit_cli_cmd(vcat(["hostinfo"], hostinfo_args); julia = julia, project = kit_root)
            base = Dict{String, String}(
                "DISTSSH_YES" => "1",
                "DISTSSH_PROJECT_ROOT" => proj
            )
            env = _child_julia_env(merge(base, extra_env))
            return _run_subprocess(setenv(cmd, env))
        end
        if project_root !== nothing
            return _run(abspath(string(project_root)))
        end
        return _with_tempdir() do proj
            _write_host_project!(proj, "HostinfoCliHost")
            return _run(proj)
        end
    end

end
