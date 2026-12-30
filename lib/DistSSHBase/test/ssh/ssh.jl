using Test

const _NONPOSIX_PROBE_PAT = r"case x in x\) echo __DSR_POSIX_OK_[0-9a-fA-F]+__;; esac"

function _nonposix_logged(path::AbstractString)::Vector{String}
    isfile(path) || return String[]
    return split(read(path, String), '\n'; keepempty = false)
end

_nonposix_probe_line(line::AbstractString) = occursin(_NONPOSIX_PROBE_PAT, line)

function _nonposix_shell_env(
        double::AbstractString,
        logp::AbstractString;
        mode::AbstractString = "posix",
        noise::Bool = false,
    )::Dict{String, String}
    return Dict{String, String}(
        "DISTSSH_TEST" => "1",
        "DISTSSH_TEST_SSH" => String(double),
        "SHELL_DOUBLE_LOG" => String(logp),
        "SHELL_DOUBLE_MODE" => String(mode),
        "SHELL_DOUBLE_NOISE" => noise ? "1" : "0",
        "DISTSSH_TEST_POSIX_SHELL" => mode == "fish" ? "0" : "1",
    )
end

let _BASE = DistSSHBase
    @testset "remote shell quotes metacharacters" begin
        @test _BASE._remote_shell_path_word("/srv/x;id") == "'/srv/x;id'"
        @test _BASE._remote_shell_path_word("~/Repo") == "~/'Repo'"
        @test _BASE._remote_shell_path_word("~/a/b c") == "~/'a/b c'"
        @test _BASE._ssh_host_args("host", "true") == ["--", "host", "true"]
        @test_throws ArgumentError _BASE._ssh_host_args("-oBatchMode=yes", "true")
        @test_throws ArgumentError _BASE._ssh_host_args("user@-h", "true")
        @test_throws ArgumentError _BASE._ssh_host_args("host:/tmp/a\nb")
        @test _BASE._ssh_host_args("user@host:/tmp/a b") == ["--", "user@host:/tmp/a b"]
        @test_throws ArgumentError _BASE.ssh_addprocs_machine("-worker")
    end

    @testset "julia --version path is one shell word" begin
        path = "/opt/My Julia/bin/julia"
        remote = _BASE._remote_julia_version_remote_command(path)
        @test remote == "'/opt/My Julia/bin/julia' --version"
        @test _BASE._ssh_host_args("host.example", remote) == ["--", "host.example", remote]
        script = "set -- " * remote * "; printf '%s\\n%s' \"\$1\" \"\$2\""
        proc, out = _run_subprocess(`/bin/sh -c $script`)
        @test proc.exitcode == 0
        @test out == path * "\n--version"

        tricky = "/tmp/julia;echo pwned"
        tricky_remote = _BASE._remote_julia_version_remote_command(tricky)
        tricky_script = "set -- " * tricky_remote * "; printf %s \"\$1\""
        proc2, out2 = _run_subprocess(`/bin/sh -c $tricky_script`)
        @test proc2.exitcode == 0
        @test out2 == tricky

        apostrophe = "/opt/o'brien/bin/julia"
        apostrophe_remote = _BASE._remote_julia_version_remote_command(apostrophe)
        @test apostrophe_remote == "'/opt/o'\\''brien/bin/julia' --version"
        apostrophe_script = "set -- " * apostrophe_remote * "; printf '%s\\n%s' \"\$1\" \"\$2\""
        proc3, out3 = _run_subprocess(`/bin/sh -c $apostrophe_script`)
        @test proc3.exitcode == 0
        @test out3 == apostrophe * "\n--version"

        home = raw"$HOME/.juliaup/bin/julia"
        @test _BASE._remote_julia_version_remote_command(home) ==
            "\"\$HOME/.juliaup/bin/julia\" --version"
        tilde = "~/julia-1.x/bin/julia"
        @test _BASE._remote_julia_version_remote_command(tilde) ==
            "\"\$HOME/julia-1.x/bin/julia\" --version"
        special = "\$HOME/a`b c\"d\$e\\f"
        @test _BASE._remote_julia_version_remote_command(special) ==
            "\"\$HOME/a\\`b c\\\"d\\\$e\\\\f\" --version"

        home_dir = "/tmp/distssh-quote-home"
        for (spec, expanded) in (
                home => home_dir * "/.juliaup/bin/julia",
                tilde => home_dir * "/julia-1.x/bin/julia",
                "~/My Julia's/bin/julia" => home_dir * "/My Julia's/bin/julia",
                special => home_dir * "/a`b c\"d\$e\\f",
            )
            remote = _BASE._remote_julia_version_remote_command(spec)
            script = "set -- " * remote * "; printf '%s\\n%s' \"\$1\" \"\$2\""
            proc_h, out_h = _run_subprocess(setenv(`/bin/sh -c $script`, "HOME" => home_dir))
            @test proc_h.exitcode == 0
            @test out_h == expanded * "\n--version"
        end
    end

    @testset "remote path forbidden" begin
        @test _BASE._remote_path_forbidden("~/../u")
        @test _BASE._remote_path_forbidden("/a/../b")
        @test !_BASE._remote_path_forbidden("~/a/proj")
    end

    @testset "non-POSIX login shell is rejected before the first command" begin
        double = joinpath(@__DIR__, "..", "fixtures", "fake_shell_ssh.jl")

        @test _BASE._remote_shell_host_from_exec(
            ["/usr/bin/ssh", "-n", "--", "h.test", "true"],
        ) == "h.test"
        @test _BASE._remote_shell_host_from_exec(
            ["/usr/bin/ssh", "-G", "--", "h.test"],
        ) === nothing

        probe = _BASE._posix_probe_script("abc")
        @test !occursin("\$SHELL", probe)
        @test probe != _BASE._REMOTE_SHELL_NAME_SCRIPT
        sh_proc, sh_out = _run_subprocess(`/bin/sh -c $probe`)
        @test sh_proc.exitcode == 0
        @test occursin("__DSR_POSIX_OK_abc__", sh_out)
        fish = Sys.which("fish")
        if fish !== nothing
            fish_proc, fish_out = _run_subprocess(`$fish -c $probe`)
            @test fish_proc.exitcode != 0
            @test !occursin("__DSR_POSIX_OK_abc__", fish_out)
        end

        _with_tempdir() do dir
            logp = joinpath(dir, "ssh.log")
            try
                withenv(_nonposix_shell_env(double, logp)...) do
                    code, out = _BASE._remote_shell_status("posix-ok.test", "ok")
                    @test code == 0
                    @test strip(out) == "ok"
                    @test count(_nonposix_probe_line, _nonposix_logged(logp)) == 1
                    code2, out2 = _BASE._remote_shell_status("posix-ok.test", "ok")
                    @test code2 == 0
                    @test strip(out2) == "ok"
                end
                @test count(_nonposix_probe_line, _nonposix_logged(logp)) == 1

                rm(logp; force = true)
                withenv(_nonposix_shell_env(double, logp)...) do
                    code, out = _BASE._remote_shell_status("posix-fail.test", "nope")
                    @test code == 9
                    @test out == ""
                    @test any(_nonposix_probe_line, _nonposix_logged(logp))
                    rm(logp; force = true)
                    code2, _ = _BASE._remote_shell_status("posix-fail.test", "nope")
                    @test code2 == 9
                end
                lines = _nonposix_logged(logp)
                @test lines == ["nope"]
                @test !any(_nonposix_probe_line, lines)

                rm(logp; force = true)
                withenv(_nonposix_shell_env(double, logp; noise = true)...) do
                    code, _ = _BASE._remote_shell_status("posix-noise.test", "nope")
                    @test code == 9
                end
                @test any(_nonposix_probe_line, _nonposix_logged(logp))

                rm(logp; force = true)
                withenv(_nonposix_shell_env(double, logp)...) do
                    err = try
                        _BASE._remote_shell_status("posix-255.test", "sshfail")
                        nothing
                    catch e
                        e
                    end
                    @test err isa ArgumentError
                    @test !occursin("non-POSIX", err.msg)
                    @test !occursin("--help", err.msg)
                end
                @test any(_nonposix_probe_line, _nonposix_logged(logp))

                rm(logp; force = true)
                withenv(_nonposix_shell_env(double, logp; mode = "probe255")...) do
                    code, _ = _BASE._remote_shell_status("probe-unknown.test", "nope")
                    @test code == 9
                end
                unknown_lines = _nonposix_logged(logp)
                @test any(_nonposix_probe_line, unknown_lines)
                @test !any(==(_BASE._REMOTE_SHELL_NAME_SCRIPT), unknown_lines)

                rm(logp; force = true)
                fish_host = "fish.test"
                withenv(_nonposix_shell_env(double, logp; mode = "fish")...) do
                    err = try
                        _BASE._remote_shell_status(fish_host, "nope")
                        nothing
                    catch e
                        e
                    end
                    @test err isa ArgumentError
                    @test occursin("non-POSIX (/usr/bin/fish)", err.msg)
                    @test occursin("help setup", err.msg)
                    @test !occursin("remote command on $(fish_host) failed", err.msg)
                    @test !occursin("missing-tool", err.msg)
                    @test !occursin("--help", err.msg)
                    err_ok = try
                        _BASE._remote_shell_status(fish_host, "ok")
                        nothing
                    catch e
                        e
                    end
                    @test err_ok isa ArgumentError
                    @test occursin("non-POSIX (/usr/bin/fish)", err_ok.msg)
                    err2 = try
                        _BASE._remote_shell_status(fish_host, "nope")
                        nothing
                    catch e
                        e
                    end
                    @test err2 isa ArgumentError
                    @test occursin("non-POSIX (/usr/bin/fish)", err2.msg)
                end
                fish_lines = _nonposix_logged(logp)
                @test count(_nonposix_probe_line, fish_lines) == 3
                @test count(==(_BASE._REMOTE_SHELL_NAME_SCRIPT), fish_lines) == 3
                @test !any(==("nope"), fish_lines)
                @test !any(==("ok"), fish_lines)
                @test !any(line -> occursin("case x in", line) && occursin("echo \$SHELL", line), fish_lines)

                rm(logp; force = true)
                withenv(_nonposix_shell_env(double, logp; mode = "fish")...) do
                    cmd = _BASE._host_sync_remote_shell_cmd("summarize-fish.test", "nope")
                    proc = run(ignorestatus(cmd); wait = true)
                    @test proc.exitcode == 9
                    msg = _BASE.summarize_ssh_error(
                        Base.ProcessFailedException(Base.Process[proc]);
                        stderr = "missing-tool",
                    )
                    @test startswith(msg, "missing-tool")
                    @test occursin("non-POSIX (/usr/bin/fish)", msg)
                    @test occursin("help setup", msg)
                    @test !occursin("--help", msg)
                    sshfail = _BASE._host_sync_remote_shell_cmd("summarize-255.test", "sshfail")
                    denied = run(ignorestatus(sshfail); wait = true)
                    @test denied.exitcode == 255
                    plain = _BASE.summarize_ssh_error(
                        Base.ProcessFailedException(Base.Process[denied]);
                        stderr = "Permission denied (publickey).",
                    )
                    @test !occursin("non-POSIX", plain)
                    @test occursin("ssh-copy-id", plain)
                    # Only an exit of `ssh` itself (255) advises to check SSH.
                    closed = _BASE.summarize_ssh_error(
                        Base.ProcessFailedException(Base.Process[denied]);
                        stderr = "Connection closed by 192.0.2.1 port 22",
                    )
                    @test startswith(closed, "Connection closed by 192.0.2.1 port 22 Check: ssh -o")
                    @test !occursin("Check: ssh", msg)
                end

                rm(logp; force = true)
                withenv(_nonposix_shell_env(double, logp)...) do
                    hints = Vector{Union{Nothing, String}}(undef, 2)
                    @sync begin
                        Threads.@spawn begin
                            hints[1] = _BASE._remote_shell_failure_hint("posix-threads.test", 9)
                        end
                        Threads.@spawn begin
                            hints[2] = _BASE._remote_shell_failure_hint("posix-threads.test", 9)
                        end
                    end
                    @test hints[1] === nothing
                    @test hints[2] === nothing
                    @test _BASE._remote_posix_shell_cached("posix-threads.test")
                end

                _BASE._remote_posix_shell_remember!("opts-host.test")
                @test _BASE._remote_posix_shell_cached("opts-host.test")
                withenv(
                    "DISTSSH_SSH_OPTS" => "-o Foo=cache-bust",
                ) do
                    @test !_BASE._remote_posix_shell_cached("opts-host.test")
                end
                @test _BASE._remote_posix_shell_cached("opts-host.test")
            finally
                _BASE._clear_remote_posix_shell_cache!()
            end
        end
    end

    @testset "shell status of the remote command" begin
        double = joinpath(@__DIR__, "..", "fixtures", "fake_shell_ssh.jl")
        _with_tempdir() do dir
            logp = joinpath(dir, "ssh.log")
            ready = joinpath(dir, "ready")
            try
                withenv(_nonposix_shell_env(double, logp; mode = "exit3")...) do
                    code, out = _BASE._remote_shell_status("status-exit3.test", "ignored")
                    @test code == 3
                    @test out == ""
                end
                rm(logp; force = true)
                for (sig, status) in ((Base.SIGTERM, 143), (Base.SIGKILL, 137))
                    rm(ready; force = true)
                    host = "status-sig-$(Int(sig)).test"
                    withenv(
                        _nonposix_shell_env(double, logp; mode = "sleep")...,
                        "SHELL_DOUBLE_READY" => ready,
                    ) do
                        task = @async _BASE._remote_shell_status(host, "sleep")
                        _kill_ready_child(ready; signal = sig)
                        code, _ = fetch(task)
                        @test code == status
                    end
                end
            finally
                _BASE._clear_remote_posix_shell_cache!()
            end
        end
    end

    @testset "ssh explicit port" begin
        @test _BASE._ssh_host_connection_args("alice@h:2222", "true") ==
            ["-p", "2222", "--", "alice@h", "true"]
        @test _BASE._ssh_host_connection_args("alice@h", "true") == ["--", "alice@h", "true"]
        port_args, spec = _BASE._scp_remote_file_spec("alice@h:2222", "/tmp/x")
        @test port_args == ["-P", "2222"]
        @test spec == "alice@h:/tmp/x"
        withenv(
            "DISTSSH_SSH_OPTS" => "-o Port=2200 -p 2200",
        ) do
            argv = _BASE._ssh_remote_session_argv("alice@h:2222", "true")
            pidx = findfirst(==("-p"), argv)
            @test pidx !== nothing
            @test argv[pidx + 1] == "2222"
            @test count(x -> startswith(String(x), "Port="), argv) == 0
            @test count(==("-p"), argv) == 1
            opts = _BASE.ssh_connection_ssh_opts("alice@h:2222")
            @test opts[(end - 1):end] == ["-p", "2222"]
            @test count(==("-p"), opts) == 1
        end
        withenv(
            "DISTSSH_SSH_OPTS" => "-P tag -p -p2201 -oPort=2202 -o Port 2203",
        ) do
            ssh_opts = _BASE.ssh_forwarded_opts(host = nothing, explicit_port = 2222)
            @test "-P" in ssh_opts
            @test "tag" in ssh_opts
            @test count(==("-p"), ssh_opts) == 0
            scp_opts = _BASE.scp_forwarded_opts(host = nothing, explicit_port = 2222)
            @test "-p" in scp_opts
            @test count(==("-P"), scp_opts) == 0
        end
        withenv(
            "DISTSSH_SSH_OPTS" => "-o  Port=2200 -p 2200",
        ) do
            ssh_opts = _BASE.ssh_forwarded_opts(host = nothing, explicit_port = 2222)
            @test count(x -> occursin("Port=", String(x)), ssh_opts) == 0
            scp_opts = _BASE.scp_forwarded_opts(host = nothing, explicit_port = 2222)
            pidx = findfirst(==("-p"), scp_opts)
            @test pidx === nothing || scp_opts[pidx + 1] != "2200"
        end
        withenv(
            "DISTSSH_SSH_OPTS" => "-p 2200",
        ) do
            scp_opts = _BASE.scp_forwarded_opts(host = nothing, explicit_port = 2222)
            @test !("-p" in scp_opts)
            @test !any(x -> x == "2200", scp_opts)
        end
        @test_throws ArgumentError _BASE.ssh_openssh_dest("[-host]")
        for bad in ("::1", "[::1]", "2*[::1]", "user@[::1]", "[::1]:2222", "user@[::1]:2222")
            err = try
                _BASE.parse_machine_token(bad)
                nothing
            catch e
                e
            end
            @test err isa ArgumentError
            @test occursin("IPv6 literals are not supported", sprint(showerror, err))
            @test occursin("Host lab6", sprint(showerror, err))
        end
        if Sys.which("ssh") === nothing
            @test_skip "ssh not in PATH"
        else
            withenv(
                "DISTSSH_SSH_OPTS" => nothing,
                "DISTSSH_TEST" => nothing,
                "DISTSSH_TEST_SSH" => nothing,
            ) do
                cmd = _BASE._host_sync_remote_shell_cmd("alice@h:2222", "true")
                @test "-p" in cmd.exec
                @test "2222" in cmd.exec
                @test "--" in cmd.exec
                plain = _BASE._host_sync_remote_shell_cmd("alice@h", "true")
                @test !("-p" in plain.exec)
            end
        end
        flags = Cmd(["-p", "2222", "-o", "BatchMode=yes"])
        @test _BASE.explicit_port_from_sshflags(flags) == 2222
        @test _BASE.explicit_port_from_sshflags(Cmd(["-o", "BatchMode=yes"])) === nothing
    end

    @testset "placement endpoint from WorkerConfig host" begin
        @test _BASE.placement_ssh_endpoint_from_worker_host("::1") === nothing
        @test _BASE.placement_ssh_endpoint_from_worker_host("user@::1") === nothing
        @test _BASE.placement_ssh_endpoint_from_worker_host("[::1]") === nothing
        @test _BASE.placement_ssh_endpoint_from_worker_host(
            "lab-a",
            Cmd(["-p", "2222"]),
        ) == "lab-a:2222"
        @test _BASE.placement_ssh_endpoint_from_worker_host("user@lab-a") == "user@lab-a"
        @test _BASE.placement_ssh_endpoint_from_worker_host("-evil") === nothing
    end

    @testset "ssh -n vs stdin forward" begin
        if Sys.which("ssh") === nothing
            @test_skip "ssh not in PATH"
        else
            withenv(
                "DISTSSH_TEST" => nothing, "DISTSSH_TEST_SSH" => nothing,
            ) do
                cmd = _BASE._host_sync_remote_shell_cmd("host.test", "true")
                @test "-n" in cmd.exec
                fed = _BASE._host_sync_remote_shell_cmd(
                    "host.test", "true"; forward_stdin = true,
                )
                @test !("-n" in fed.exec)
            end
        end
    end

    @testset "worker script shell options" begin
        if Sys.which("ssh") === nothing
            @test_skip "ssh not in PATH"
        else
            withenv(
                "DISTSSH_TEST" => nothing, "DISTSSH_TEST_SSH" => nothing,
            ) do
                cmd = _BASE._host_sync_remote_shell_cmd("host.test", "echo a > b")
                @test last(cmd.exec) == "set +C\necho a > b"
                # csh stops at `set +C`, so the command that names the shell goes without it.
                name = _BASE._REMOTE_SHELL_NAME_SCRIPT
                as_is = _BASE._host_sync_remote_shell_cmd("host.test", name; as_is = true)
                @test last(as_is.exec) == name
                csh = Sys.which("csh")
                if csh !== nothing
                    @test !isempty(strip(read(Cmd([csh, "-f", "-c", last(as_is.exec)]), String)))
                end
            end
        end
    end

    @testset "fake double child env" begin
        withenv(
            "DISTSSH_TEST_POOL_MEM" => "",
            "DISTSSH_TEST_STATE_ROOT" => "",
            "JULIA_PROJECT" => "/throwaway/project",
        ) do
            child = _BASE._fake_double_child_julia_env()
            @test child["DISTSSH_TEST_POOL_MEM"] == ""
            @test child["DISTSSH_TEST_STATE_ROOT"] == ""
            @test !haskey(child, "JULIA_PROJECT")
            @test child["JULIA_LOAD_PATH"] == _BASE._child_load_path_string()
        end
    end
end
