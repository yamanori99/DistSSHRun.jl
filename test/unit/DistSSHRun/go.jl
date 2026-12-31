using Test
using Dates

# Oracle: slot plan, batch paths, julia resolve, missing-script surfaces, remote
# shell strings, and a signal-killed remote slot with no go.exitcode.
# Concurrent local `go!` is integration/go/overlap.jl.

@testset "go" begin
    saved_proj = get(ENV, "DISTSSH_PROJECT_ROOT", nothing)
    saved_done = get(ENV, "DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE", nothing)
    @testset "_go_plan_slots" begin
        let s = DistSSHRun._go_plan_slots(String[])
            @test length(s) == 1
            @test s[1].kind === :parent
        end
        @test_throws ArgumentError DistSSHRun._go_plan_slots(String[]; head_slots = 0)
        # `--repeat` pool helper: omit `:N` stays uncapped. go! / parse_go_args
        # reject the same token via `require_counted_placement_tokens`.
        let s = DistSSHRun._go_plan_slots(String[]; total = 1, head_slots = 1)
            @test length(s) == 1
            @test s[1].kind === :parent
            @test s[1].label == _go_local_slot_label()
        end
        @test_throws ArgumentError DistSSHRun.require_counted_placement_tokens(
            ["parent"]; command = :go
        )
        let s = DistSSHRun._go_plan_slots(["2*local"])
            @test length(s) == 2
            @test s[1].kind === :child && s[1].label == "local-1"
            @test s[2].kind === :child && s[2].label == "local-2"
        end
        let s = DistSSHRun._go_plan_slots(["user@lab", "2*user@lab2"])
            @test length(s) == 3
            @test s[1].kind === :child && s[1].label == "user@lab"
            @test s[2].label == "user@lab2-1"
            @test s[3].label == "user@lab2-2"
        end
        let s = DistSSHRun._go_plan_slots(["h1", "h2"]; head_slots = 0)
            @test length(s) == 2
            @test all(x -> x.kind === :child, s)
        end
        @test_throws ArgumentError DistSSHRun._go_plan_slots(String[]; head_slots = 0)
        @test_throws ArgumentError DistSSHRun._go_plan_slots(["0*local"])
        @test_throws ArgumentError DistSSHRun._go_plan_slots(["local:-1"])
        @test DistSSHRun._go_sanitize_label("user@lab") == "user@lab"
        _with_tempdir() do proj::String
            in_batch = joinpath(proj, "scripts", ".distssh", "go", "job_1")
            in_slot = joinpath(in_batch, "h1-1")
            @test DistSSHRun._go_remote_slot_rel(proj, in_slot, in_batch, "h1-1", "launch-x") ==
                joinpath("scripts", ".distssh", "go", "job_1", "launch-x", "h1-1")
            _with_tempdir() do out_dir::String
                out_slot = joinpath(out_dir, "h1-1")
                rel = DistSSHRun._go_remote_slot_rel(proj, out_slot, out_dir, "h1-1", "launch-x")
                @test rel == joinpath(".distssh", "go", basename(out_dir), "launch-x", "h1-1")
                @test !occursin("..", rel)
            end
        end
        @test DistSSHRun._go_sanitize_label("a/b c") == "a_b_c"
        @test DistSSHRun._go_sanitize_label("***") == "_"
        @test_throws ArgumentError DistSSHRun._go_plan_slots(
            ["lab:2222", "lab_2222"];
            head_slots = 0,
        )
        @test_throws ArgumentError DistSSHRun.parse_go_args(["parent:1", "job.jl"])
        let s = DistSSHRun._go_plan_slots(String[]; head_slots = 2)
            @test length(s) == 2
            @test s[1].label == _go_local_slot_dir(1; multi = true)
            @test s[2].label == _go_local_slot_dir(2; multi = true)
        end
        let s = DistSSHRun._go_plan_slots(String[]; head_slots = 4, total = 4)
            @test length(s) == 4
            @test all(x -> x.kind === :parent, s)
            @test s[1].label == _go_local_slot_dir(1; multi = true)
            @test s[4].label == _go_local_slot_dir(4; multi = true)
        end
        @test_throws ArgumentError DistSSHRun._go_plan_slots(String[]; total = 4)
        let s = DistSSHRun._go_plan_slots(String[]; head_slots = 10, total = 3)
            @test length(s) == 3
        end
        @test_throws ArgumentError DistSSHRun._go_plan_slots(String[]; head_slots = 2, total = 3)
        let s = DistSSHRun._go_plan_slots(["h1"]; total = 2)
            @test length(s) == 2
            @test all(x -> x.kind === :child && x.host == "h1", s)
        end
        let s = DistSSHRun._go_plan_slots(["a", "b"]; total = 4)
            @test count(x -> x.host == "a", s) == 2
            @test count(x -> x.host == "b", s) == 2
        end
        let s = DistSSHRun._go_plan_slots(["a", "b"]; total = 3)
            @test count(x -> x.host == "a", s) == 2
            @test count(x -> x.host == "b", s) == 1
        end
        let s = DistSSHRun._go_plan_slots(["h1"]; head_slots = 1, total = 4)
            @test count(x -> x.kind === :parent, s) == 1
            @test count(x -> x.host == "h1", s) == 3
        end
        let pool = DistSSHRun._go_repeat_pool(["h1"]; head_slots = 1)
            @test length(pool) == 2
            @test pool[1].role === :parent && pool[1].name == _go_local_slot_label()
            @test pool[2].role === :child && pool[2].name == "h1"
        end
        @test_throws ArgumentError DistSSHRun._go_plan_slots(
            ["1*h1", "1*parent"]; head_slots = 1, total = 2
        )
        @test_throws ArgumentError DistSSHRun._go_plan_slots(["1*h1"]; total = 2)
        @test_throws ArgumentError DistSSHRun._go_plan_slots(String[]; total = 0)
        @test_throws ArgumentError DistSSHRun._go_plan_slots(String[]; total = true)
        @test occursin("root@", DistSSHRun._doctor_launch_host_ssh_hint("192.0.2.11"))
        @test isempty(DistSSHRun._doctor_launch_host_ssh_hint("root@192.0.2.11"))
    end

    @testset "_go_script_relpath" begin
        ext = joinpath("_distsshrun_external", "outside.jl")
        _with_tempdir() do proj
            nested = joinpath(proj, "demos", "job.jl")
            mkpath(dirname(nested))
            touch(nested)
            @test DistSSHRun._go_script_relpath(proj, nested) == joinpath("demos", "job.jl")
            @test DistSSHRun._go_script_relpath(proj, "/tmp/outside.jl") == ext
            @test !DistSSHRun._script_inside_project(proj, "/tmp/outside.jl")
        end

        _with_tempdir() do base
            real_proj = joinpath(base, "real_proj")
            mkpath(joinpath(real_proj, "sub"))
            write(joinpath(real_proj, "sub", "job.jl"), "1\n")
            link_proj = joinpath(base, "link_proj")
            symlink(real_proj, link_proj)
            script_via_link = joinpath(link_proj, "sub", "job.jl")
            want = joinpath("sub", "job.jl")
            @test DistSSHRun._script_inside_project(real_proj, script_via_link)
            @test DistSSHRun._go_script_relpath(real_proj, script_via_link) == want
            @test DistSSHRun._script_inside_project(link_proj, script_via_link)
            @test DistSSHRun._go_script_relpath(link_proj, script_via_link) == want

            symlink(joinpath(real_proj, "sub"), joinpath(real_proj, "sub_link"))
            script_sub_link = joinpath(real_proj, "sub_link", "job.jl")
            @test DistSSHRun._go_script_relpath(real_proj, script_sub_link) == want

            outside = joinpath(base, "outside.jl")
            write(outside, "2\n")
            escape = joinpath(real_proj, "escape.jl")
            symlink(outside, escape)
            @test !DistSSHRun._script_inside_project(real_proj, escape)
            @test DistSSHRun._go_script_relpath(real_proj, escape) ==
                joinpath("_distsshrun_external", "escape.jl")
            @test !DistSSHRun._script_inside_project(real_proj, outside)
            @test DistSSHRun._go_script_relpath(real_proj, outside) ==
                joinpath("_distsshrun_external", "outside.jl")

            write(joinpath(base, "x.jl"), "3\n")
            priv_base = "/private" * base
            if ispath(priv_base)
                want_x = "x.jl"
                @test DistSSHRun._script_inside_project(base, joinpath(base, "x.jl"))
                @test DistSSHRun._go_script_relpath(base, joinpath(base, "x.jl")) == want_x
                @test DistSSHRun._script_inside_project(priv_base, joinpath(priv_base, "x.jl"))
                @test DistSSHRun._go_script_relpath(priv_base, joinpath(priv_base, "x.jl")) == want_x
                @test DistSSHRun._script_inside_project(base, joinpath(priv_base, "x.jl"))
                @test DistSSHRun._go_script_relpath(base, joinpath(priv_base, "x.jl")) == want_x
                @test DistSSHRun._script_inside_project(priv_base, joinpath(base, "x.jl"))
                @test DistSSHRun._go_script_relpath(priv_base, joinpath(base, "x.jl")) == want_x
                batch = DistSSHRun._go_batch_output_dir(base, joinpath(base, "x.jl"))
                @test startswith(batch, base)
                if startswith(base, "/var/") && !startswith(base, "/private")
                    @test !startswith(batch, "/private/var")
                end
            end
        end
    end

    @testset "_go_batch_output_dir" begin
        _with_tempdir() do proj
            script = joinpath(proj, "demos", "demo.jl")
            mkpath(dirname(script))
            touch(script)
            t = DateTime(2026, 8, 3, 13, 44, 28)
            batch = DistSSHRun._go_batch_output_dir(proj, script; now = t)
            @test batch == joinpath(proj, "demos", ".distssh", "go", "demo_20260803T134428Z")
            nested = joinpath(proj, "demos", "without_kit", "job.jl")
            mkpath(dirname(nested))
            touch(nested)
            nested_batch = DistSSHRun._go_batch_output_dir(proj, nested; now = t)
            @test nested_batch == joinpath(proj, "demos", "without_kit", ".distssh", "go", "job_20260803T134428Z")
            outside = joinpath(tempdir(), "outside-job.jl")
            write(outside, "nothing\n")
            other = DistSSHRun._go_batch_output_dir(proj, outside; now = t)
            @test other == joinpath(proj, ".distssh", "go", "outside-job_20260803T134428Z")
            @test isdir(batch)
            again = DistSSHRun._go_batch_output_dir(proj, script; now = t)
            @test again != batch
            @test isdir(again)
            @test startswith(basename(again), "demo_20260803T134428Z")
        end
    end

    @testset "_go_slot_exitcode" begin
        _with_tempdir() do d
            ssh0 = 0
            nonce = "thisLaunch"
            code(ssh, path; scp_failed) =
                DistSSHRun._go_slot_exitcode(ssh, path, nonce; scp_failed = scp_failed)
            missing = joinpath(d, "no-such")
            @test code(ssh0, missing; scp_failed = false) == 0
            @test code(ssh0, missing; scp_failed = true) == 1
            @test code(7, missing; scp_failed = false) == 7
            @test code(143, missing; scp_failed = false) == 143
            @test code(137, missing; scp_failed = false) == 137
            ec = joinpath(d, "go.exitcode")
            write(ec, "3\n$(nonce)\n")
            @test code(ssh0, ec; scp_failed = true) == 1
            @test code(ssh0, ec; scp_failed = false) == 3
            @test code(255, ec; scp_failed = false) == 3
            write(ec, "0\n$(nonce)\n")
            @test code(ssh0, ec; scp_failed = true) == 1
            @test code(ssh0, ec; scp_failed = false) == 0
            @test code(255, ec; scp_failed = false) == 0
            # Another launch's file, one with no nonce, and cut-off writes.
            for stale in ("0\nearlierLaunch\n", "0\n", "", "\n$(nonce)\n", "0\n$(nonce)\n0\n")
                write(ec, stale)
                @test code(255, ec; scp_failed = false) == 255
                @test code(143, ec; scp_failed = false) == 143
                @test code(ssh0, ec; scp_failed = false) == 1
            end
        end
    end

    # The slot `ssh` is SIGTERM'd before this launch writes `go.exitcode`. `scp`
    # brings back nothing, or the file an earlier launch left in the same remote
    # slot (its `0` was once reported as success). The slot keeps `128 + signal`.
    @testset "_go_run_remote_slot! signal without go.exitcode" begin
        for stale in (nothing, "0\n", "0\nearlierLaunch\n")
            _with_tempdir() do dir
                proj = joinpath(dir, "proj")
                mkdir(proj)
                script = joinpath(proj, "job.jl")
                started = joinpath(dir, "job.started")
                # The job runs only after the handshake, so `started` means the
                # signal cannot arrive before it.
                write(script, "write($(repr(started)), \"\"); sleep(5)\n")
                slot = joinpath(dir, "slot")
                bindir = joinpath(dir, "bin")
                mkdir(bindir)
                ready = joinpath(dir, "ssh.ready")
                ssh = joinpath(bindir, "ssh")
                scp = joinpath(bindir, "scp")
                fake_ssh = abspath(joinpath(@__DIR__, "..", "..", "fixtures", "fake_snapshot_ssh.jl"))
                ready_shell = replace(ready, "'" => "'\\''")
                write(
                    ssh,
                    """
                    #!/bin/sh
                    ready='$ready_shell'
                    for arg in "\$@"; do
                      case "\$arg" in
                        *--version*)
                          printf '%s\\n' 'julia version 1.10.10'
                          exit 0
                          ;;
                        *__DSR_POSIX_OK_*)
                          printf '%s\\n' "\$arg" | sed -n 's/.*\\(__DSR_POSIX_OK_[0-9a-fA-F][0-9a-fA-F]*__\\).*/\\1/p'
                          exit 0
                          ;;
                      esac
                      if [ -n "\$ready" ] && [ \${#arg} -gt 200 ]; then
                        printf '%s\\n' "\$\$" > "\$ready"
                        exec sleep 30
                      fi
                    done
                    printf '%s\\n' /usr/bin/julia
                    exit 0
                    """
                )
                stale_src = joinpath(dir, "stale.exitcode")
                stale === nothing || write(stale_src, stale)
                write(
                    scp,
                    """
                    #!/bin/sh
                    for dest in "\$@"; do :; done
                    [ ! -f '$stale_src' ] || cat '$stale_src' > "\$dest"
                    """
                )
                chmod(ssh, 0o755)
                chmod(scp, 0o755)
                host = "go-slot-sig.test"
                roots = joinpath(dir, "hosts")
                remote_fs = joinpath(roots, host)
                mkpath(remote_fs)
                cp(script, joinpath(remote_fs, "job.jl"))
                repo = abspath(joinpath(@__DIR__, "..", "..", ".."))
                ctl_lp = join(string.(LOAD_PATH), ':')
                path = string(bindir, ":", get(ENV, "PATH", ""))
                ssh_log = joinpath(dir, "ssh.log")
                result = try
                    withenv(
                        "PATH" => path,
                        "DISTSSH_TEST" => "1",
                        "DISTSSH_TEST_SSH" => fake_ssh,
                        "DISTSSH_TEST_SSH_LOG" => ssh_log,
                        "GO_SLOT_SSH_READY" => ready,
                        "DISTSSH_JOB_ID" => nothing,
                        "DISTSSH_TEST_SSH_LOGICAL_ROOT" => "/remote/proj",
                        "DISTSSH_TEST_SSH_HOST_ROOTS" => roots,
                        "DISTSSH_TEST_ACTIVE_PROJECT" => repo,
                        "DISTSSH_TEST_CONTROLLER_LOAD_PATH" => ctl_lp,
                        "JULIA_DEPOT_PATH" => get(ENV, "JULIA_DEPOT_PATH", nothing)
                    ) do
                        task = @async DistSSHRun._go_run_remote_slot!(
                            host,
                            proj,
                            "/remote/proj",
                            script,
                            String[],
                            "slot",
                            slot;
                            rank = 1,
                            quiet = true,
                            julia = "/usr/bin/julia"
                        )
                        t0 = time()
                        pid = nothing
                        while time() - t0 < 60
                            if isfile(ready) && isfile(started)
                                pid = tryparse(Int, strip(read(ready, String)))
                                pid === nothing || break
                            end
                            sleep(0.02)
                        end
                        pid === nothing && error("timed out waiting for $(ready)")
                        rc = ccall(:kill, Cint, (Cint, Cint), Cint(pid), Cint(Base.SIGTERM))
                        rc != 0 &&
                            Base.Libc.errno() != Base.Libc.ESRCH &&
                            error("kill $(pid) failed (errno=$(Base.Libc.errno()))")
                        return fetch(task)::DistSSHRun.DriveResult
                    end
                finally
                    DistSSHRun.DistSSHBase._clear_remote_posix_shell_cache!(host)
                end
                @test !result.ok
                @test result.exit_code == 143
                @test isfile(joinpath(slot, "go.exitcode")) == (stale !== nothing)
                # Without a job id, the host is still told to kill this slot, and
                # no other.
                commands = split(read(ssh_log, String), "\n---\n")
                launch = only(filter(c -> occursin("go.exitcode", c), commands))
                tag = match(r"distsshkit-job:(go-[A-Za-z0-9]+)", launch).captures[1]
                kills = filter(c -> occursin("pkill", c), commands)
                @test length(kills) == 1
                @test occursin(DistSSHRun._remote_tagged_pkill_sh(tag), only(kills))
            end
        end
    end

    @testset "output_dir + collect_spec::String errors" begin
        _with_tempdir() do proj
            script = joinpath(proj, "job.jl")
            write(script, "nothing\n")
            err = try
                DistSSHRun.go!(
                    script, String[]; head_slots = 1,
                    project = proj,
                    output_dir = joinpath(proj, "a"),
                    collect_spec = joinpath(proj, "b"),
                    quiet = true
                )
                nothing
            catch e
                e
            end
            @test err isa ArgumentError
            @test occursin("not both", sprint(showerror, err))
        end
    end

    @testset "_go_resolve_julia" begin
        real = DistSSHRun._go_julia_exe()
        @test DistSSHRun._go_resolve_julia(nothing) == real
        @test DistSSHRun._go_resolve_julia("auto") == real
        @test DistSSHRun._go_resolve_julia(real) == real
        @test_throws ArgumentError DistSSHRun._go_resolve_julia("/no/such/julia-bin")
        @test_throws ArgumentError DistSSHRun._go_resolve_julia("auto"; host = "no-such-host.invalid")
    end

    @testset "a project file with no Manifest is refused" begin
        _with_tempdir() do proj
            write(joinpath(proj, "Project.toml"), "name = \"GoBare\"\n")
            script = joinpath(proj, "job.jl")
            write(script, "true\n")
            err = try
                DistSSHRun.go!(script, String[]; head_slots = 1, project = proj, quiet = true)
                nothing
            catch e
                e
            end
            @test err isa ErrorException
            shown = sprint(showerror, err)
            @test occursin("no Manifest digest", shown)
            @test occursin("Pkg.instantiate", shown)
            @test occursin("--unsafe-skip-env-digests", shown)
            @test !occursin("--help", shown)
        end
    end

    @testset "script not found surfaces" begin
        _with_tempdir() do tmp
            missing = joinpath(tmp, "demos", "with_kit", "rho_sweep.jl")
            err_api = try
                DistSSHRun.go!(missing, String[]; project = tmp)
                nothing
            catch e
                e
            end
            @test err_api isa ArgumentError
            @test occursin("DistSSHRun.install_demos(; family=", sprint(showerror, err_api))

            err_cli = try
                DistSSHRun.go!(missing, String[]; project = tmp, hint_surface = :cli)
                nothing
            catch e
                e
            end
            @test err_cli isa ArgumentError
            @test occursin("demo install", sprint(showerror, err_cli))
        end
    end

    @testset "_go_remote_slot_shell_inner" begin
        inner = DistSSHRun._go_remote_slot_shell_inner(
            "~/proj",
            "demos/output/go_sim/root@192.0.2.10-1",
            "demos/pi_file.jl",
            String[],
            "julia",
            1
        )
        @test startswith(inner, "_distssh_start_hex()")
        @test occursin(r" -L \S*distsshkit-job:go-[A-Za-z0-9]{16}\b", inner)
        @test !occursin("DISTSSH_JOB_ID", inner)
        @test occursin("cd ", inner)
        slot = "demos/output/go_sim/root@192.0.2.10-1"
        slot_q = DistSSHRun._remote_shell_path_word(slot)
        @test occursin("_distssh_hold_lock $(slot_q)", inner)
        @test occursin("output lock: refusing", inner)
        @test !occursin("\$(dirname", inner)
        @test occursin("cd $(DistSSHRun._remote_shell_path_word("~/proj")) && mkdir -p $(slot_q)", inner)
        @test occursin("mkdir -p $(DistSSHRun._remote_shell_path_word(slot * "/.distssh"))", inner)
        log_q = DistSSHRun._remote_shell_path_word(slot * "/julia.stdout.log")
        @test occursin("tee $log_q", inner) || occursin("tee " * log_q, inner)
        @test occursin("go-handshake.jl", inner)
        @test occursin("go.exitcode", inner)
        @test !occursin("echo \\\$? >", inner)
        @test occursin("{ ", inner)
        @test !occursin("PIPESTATUS", inner)

        spaced = DistSSHRun._go_remote_slot_shell_inner(
            "~/proj",
            "slot",
            "job.jl",
            String[],
            "/opt/Julia 1.12/bin/julia",
            1
        )
        @test occursin(DistSSHRun._remote_shell_path_word("/opt/Julia 1.12/bin/julia"), spaced)

        with_args = DistSSHRun._go_remote_slot_shell_inner(
            "~/proj",
            "slot",
            "job.jl",
            ["8", "a b"],
            "julia",
            1
        )
        @test occursin("env -u JULIA_PROJECT", with_args)
        @test occursin("JULIA_LOAD_PATH=", with_args)
        @test occursin("--project=.", with_args)
        @test occursin("--startup-file=no", with_args)
        @test occursin(DistSSHRun._remote_shell_path_word("job.jl"), with_args)
        @test occursin(DistSSHRun._remote_shell_path_word("8"), with_args)
        @test occursin(DistSSHRun._remote_shell_path_word("a b"), with_args)
        @test occursin(
            DistSSHRun._remote_shell_path_word("slot/.distssh/provenance-slot.jl"),
            with_args
        )
        @test occursin("DISTSSH_INTERNAL_PROVENANCE_SLOT", with_args)

        # The script gets every argument as given, like on this machine.
        _with_tempdir() do d
            args = ["  a b ", "~/data", "~", "", "it's", "\$HOME", "*", "a\tb\nc"]
            julia = joinpath(d, "julia")
            write(
                julia, """
                #!/bin/sh
                while [ "\$1" != job.jl ]; do shift; done
                shift
                for a; do printf '%s\\0' "\$a"; done > got
                """
            )
            chmod(julia, 0o755)
            write(joinpath(d, "job.jl"), "")
            cmd = DistSSHRun._go_remote_slot_shell_inner(d, "slot", "job.jl", args, julia, 1)
            run(pipeline(Cmd(["sh", "-c", cmd]); stdout = devnull, stderr = devnull))
            @test split(read(joinpath(d, "got"), String), '\0')[1:(end - 1)] == args
        end

        withenv("DISTSSH_JOB_ID" => "repro-1") do
            tagged = DistSSHRun._go_remote_slot_shell_inner(
                "~/proj",
                "slot",
                "job.jl",
                String[],
                "julia",
                1
            )
            @test occursin(" -L ", tagged)
            @test occursin(" -L " * DistSSHRun._remote_shell_path_word("slot/distsshkit-job:repro-1"), tagged)
            @test occursin("printf '%s\\n' '#distsshkit-job:repro-1'", tagged)
            @test !occursin("--eval=", tagged)
            @test !occursin("include(popfirst!(ARGS))", tagged)
        end
    end

    # The other end of the slot's stdin closes when the controller or its ssh is
    # gone. A script that never yields has to end too.
    @testset "slot ends when its stdin closes" begin
        spin = "function f(x)\n    while true\n        x = x * 1.0000001\n        x > 1e300 && (x = 1.0)\n    end\nend\nf(1.0)\n"
        for body in ("sleep(600)\n", spin)
            _with_tempdir() do d
                loader = DistSSHRun.write_go_handshake_loader(d)
                script = joinpath(d, "job.jl")
                started = joinpath(d, "started")
                write(script, "write($(repr(started)), \"\")\n" * body)
                cmd = `$(Base.julia_cmd()) --project=$(Base.active_project()) --startup-file=no -L $loader $script`
                # `Pkg.test` has no `@stdlib` in its load path, and the loader needs SHA.
                cmd = addenv(cmd, "JULIA_LOAD_PATH" => _child_load_path(), "PATH" => "")
                proc = open(pipeline(ignorestatus(cmd); stderr = devnull); write = true, read = true)
                try
                    DistSSHRun.go_slot_controller_handshake!(proc, "stdin test")
                    @test timedwait(() -> isfile(started), 60.0) === :ok
                    sleep(1)
                    @test process_running(proc)
                    close(proc.in)
                    @test timedwait(() -> !process_running(proc), 20.0) === :ok
                finally
                    process_running(proc) && kill(proc, Base.SIGKILL)
                end
            end
        end
    end

    @testset "the slot gets variables on its stdin" begin
        _with_tempdir() do d
            loader = DistSSHRun.write_go_handshake_loader(d)
            script = joinpath(d, "job.jl")
            seen = joinpath(d, "seen")
            write(script, "write($(repr(seen)), ENV[\"DSR_TEST_A\"] * \"|\" * ENV[\"DSR_TEST_B\"])\n")
            cmd = `$(Base.julia_cmd()) --project=$(Base.active_project()) --startup-file=no -L $loader $script`
            cmd = addenv(cmd, "JULIA_LOAD_PATH" => _child_load_path())
            value = "it's 1\n\$HOME = é"
            proc = open(ignorestatus(cmd); write = true, read = true)
            try
                DistSSHRun.go_slot_controller_handshake!(
                    proc, "stdin test"; forward_env = ["DSR_TEST_A" => value, "DSR_TEST_B" => ""],
                )
                @test timedwait(() -> !process_running(proc), 60.0) === :ok
                @test read(seen, String) == value * "|"
            finally
                process_running(proc) && kill(proc, Base.SIGKILL)
            end
        end
    end

    @testset "remote slot shell drops a stale exit file" begin
        _with_tempdir() do d
            root = joinpath(d, "proj")
            slot = joinpath(root, "slot")
            mkpath(slot)
            write(joinpath(root, "job.jl"), "nothing\n")
            exitf = joinpath(slot, "go.exitcode")
            julia = joinpath(d, "julia")
            write(julia, "#!/bin/sh\nif [ -e slot/go.exitcode ]; then echo stale; else echo clean; fi\nwc -c < slot/.distssh/go.exitcode | tr -d ' '\nexit 7\n")
            chmod(julia, 0o755)
            write(exitf, "0\n")
            inner = withenv("DISTSSH_JOB_ID" => nothing) do
                DistSSHRun._go_remote_slot_shell_inner(
                    root, "slot", "job.jl", String[], julia, 1; exit_nonce = "n1"
                )
            end
            proc = run(ignorestatus(pipeline(Cmd(["sh", "-c", inner]); stdout = devnull, stderr = devnull)))
            @test proc.exitcode == 7
            # The script can fill the disk. The place of the exit code is taken before it starts.
            @test read(joinpath(slot, "julia.stdout.log"), String) == "clean\n257\n"
            @test DistSSHRun._go_exit_file_is_from(exitf, "n1")
            @test DistSSHRun._go_slot_exitcode(0, exitf, "n1"; scp_failed = false) == 7

            # Without a place for the exit code, the script does not start.
            # In another slot, because the first one stays locked until it is collected.
            started = joinpath(d, "started")
            write(julia, "#!/bin/sh\n: > '$started'\n")
            slot = joinpath(root, "slot2")
            mkpath(joinpath(slot, ".distssh", "go.exitcode"))
            inner = withenv("DISTSSH_JOB_ID" => nothing) do
                DistSSHRun._go_remote_slot_shell_inner(
                    root, "slot2", "job.jl", String[], julia, 1; exit_nonce = "n1"
                )
            end
            said = IOBuffer()
            proc = run(ignorestatus(pipeline(Cmd(["sh", "-c", inner]); stdout = said, stderr = said)))
            @test proc.exitcode == 1
            @test !ispath(started)
            log = joinpath(slot, "julia.stdout.log")
            text = String(take!(said)) * (isfile(log) ? read(log, String) : "")
            @test occursin("the file for its exit code could not be written", text)
        end
    end

    @testset "the handshake frame stays out of the slot log" begin
        nonce = "n1"
        frame = DistSSHRun._go_handshake_frame_line("payload", nonce)
        function read_frame(text)
            log = IOBuffer()
            wire = DistSSHRun._go_handshake_read_frame(IOBuffer(text), nonce, log)
            return wire, String(take!(log))
        end
        # The loader prints a newline before the frame.
        @test read_frame("\n$frame\n") == ("payload", "")
        @test read_frame("warn\n$frame\n") == ("payload", "warn\n")
        # Only that one empty line goes. The others are output.
        @test read_frame("\na\n\n\n$frame\n") == ("payload", "\na\n\n")
        # Without a usable frame, the log keeps every line.
        for text in ("a\n\n", "a\n$(DistSSHRun._go_handshake_frame_line("payload", "other"))\n")
            log = IOBuffer()
            @test_throws DistSSHRun.LoadedCodeMismatchError DistSSHRun._go_handshake_read_frame(
                IOBuffer(text), nonce, log,
            )
            @test String(take!(log)) == text
        end
    end

    @testset "remote slot shell POSIX exit status" begin
        _with_tempdir() do d
            exitf = joinpath(d, "go.exitcode")
            logf = joinpath(d, "julia.stdout.log")
            exit_q = DistSSHRun._remote_shell_path_word(exitf)
            log_q = DistSSHRun._remote_shell_path_word(logf)
            cd_q = DistSSHRun._remote_shell_path_word(d)
            function posix_go_exit_cmd(body::AbstractString)
                return string(
                    "cd $cd_q && { ", body, " 2>&1; echo \$? > ", exit_q, "; } | tee ", log_q, "; ",
                    "ec=\$(sed -n '1p' ", exit_q, " 2>/dev/null); ",
                    "case \"\$ec\" in ''|*[!0-9]*) ec=127;; esac; exit \$ec"
                )
            end
            shells = String["sh"]
            ispath("/bin/dash") && push!(shells, "dash")
            ispath("/bin/bash") && push!(shells, "bash")
            if Sys.which("zsh") !== nothing
                push!(shells, "zsh")
            end
            for shell in shells
                for (body, want) in (("true", 0), ("false", 1))
                    rm(exitf; force = true)
                    rm(logf; force = true)
                    cmd = ignorestatus(Cmd([shell, "-c", posix_go_exit_cmd(body)]))
                    @test run(cmd).exitcode == want
                    @test isfile(exitf)
                end
                rm(exitf; force = true)
                missing = string(
                    "cd $cd_q && rm -f ", exit_q, "; ",
                    "ec=\$(sed -n '1p' ", exit_q, " 2>/dev/null); ",
                    "case \"\$ec\" in ''|*[!0-9]*) ec=127;; esac; exit \$ec"
                )
                cmd = ignorestatus(Cmd([shell, "-c", missing]))
                @test run(cmd).exitcode == 127
            end
        end
    end

    @testset "product exit tail via fake_snapshot_ssh sh -c" begin
        fake = abspath(joinpath(@__DIR__, "..", "..", "fixtures", "fake_snapshot_ssh.jl"))
        _with_tempdir() do d
            exitf = joinpath(d, "go.exitcode")
            logf = joinpath(d, "julia.stdout.log")
            exit_q = DistSSHRun._remote_shell_path_word(exitf)
            log_q = DistSSHRun._remote_shell_path_word(logf)
            cd_q = DistSSHRun._remote_shell_path_word(d)
            function product_exit_script(body::AbstractString)
                return string(
                    "printf '%s\\n' go.exitcode; ",
                    "cd $cd_q && { ", body, " 2>&1; echo \$? > ", exit_q, "; } | tee ", log_q, "; ",
                    "ec=\$(sed -n '1p' ", exit_q, " 2>/dev/null); ",
                    "case \"\$ec\" in ''|*[!0-9]*) ec=127;; esac; exit \$ec"
                )
            end
            host = "go-posix-exit.test"
            for (body, want) in (("true", 0), ("false", 1))
                rm(exitf; force = true)
                rm(logf; force = true)
                script = product_exit_script(body)
                julia = joinpath(Sys.BINDIR, Base.julia_exename())
                proc = withenv("DISTSSH_TEST" => "1", "DISTSSH_TEST_SSH" => fake) do
                    run(
                        pipeline(
                            ignorestatus(`$julia --startup-file=no --compile=min $fake $host $script`);
                            stdout = devnull,
                            stderr = devnull
                        );
                        wait = true
                    )
                end
                @test proc.exitcode == want
                @test isfile(exitf)
            end
        end
    end

    @testset "job_id slot programfile + ARGS" begin
        _with_tempdir() do d
            write(joinpath(d, "Project.toml"), "[deps]\n")
            mark = joinpath(d, "RAN")
            argsf = joinpath(d, "ARGS")
            envf = joinpath(d, "ENVJOB")
            progf = joinpath(d, "PROGRAM")
            script = joinpath(d, "mark.jl")
            write(
                script, """
                write($(repr(mark)), "yes")
                write($(repr(argsf)), join(ARGS, '\\n'))
                write($(repr(envf)), get(ENV, "DISTSSH_JOB_ID", ""))
                write($(repr(progf)), PROGRAM_FILE)
                """
            )
            slot = joinpath(d, "slot")
            withenv("DISTSSH_JOB_ID" => "repro-1") do
                r = DistSSHRun._go_run_local_slot!(
                    d, script, ["a", "b c"], slot; rank = 1, quiet = true
                )
                @test r.ok
            end
            @test isfile(mark)
            @test split(read(argsf, String), '\n'; keepempty = false) == ["a", "b c"]
            @test strip(read(envf, String)) == "repro-1"
            @test abspath(strip(read(progf, String))) == abspath(script)
            @test isfile(joinpath(slot, DistSSHRun.kit_job_pkill_pattern("repro-1")))
            snap = DistSSHRun.TOML.parsefile(
                joinpath(slot, ".distssh", "provenance-slot.toml")
            )
            @test snap["version"] == string(VERSION)
        end
    end

    @testset "remote slot shell uses the rank it is given" begin
        DistSSHRun.reset_launch_rank_plan!(Int[])
        withenv("DISTSSH_JOB_SEED" => "11") do
            for rank in (3, 1)
                inner = DistSSHRun._go_remote_slot_shell_inner(
                    "~/proj", "slot", "job.jl", String[], "julia", rank
                )
                seed = DistSSHRun.worker_seed(11, rank)
                @test occursin(
                    "export DISTSSH_JOB_SEED=11 DISTSSH_WORKER_RANK=$(rank) DISTSSH_WORKER_SEED=$(seed) && ",
                    inner
                )
            end
        end
        DistSSHRun.reset_worker_seeds!()
    end

    @testset "slot rank and seed do not depend on start order" begin
        _with_tempdir() do proj
            write(joinpath(proj, "Project.toml"), "name = \"GoRanks\"\n")
            _sync_test_project_manifest!(proj)
            script = joinpath(proj, "job.jl")
            write(
                script, """
                write(
                    joinpath(ENV["DISTSSH_OUTPUT_DIR"], "rank.txt"),
                    ENV["DISTSSH_WORKER_RANK"] * " " * ENV["DISTSSH_WORKER_SEED"],
                )
                """
            )
            # This Julia never reports its own path, so every slot asks again.
            # Earlier askers wait longer: the first slot is the last to start.
            asked = mkpath(joinpath(proj, "asked"))
            real = joinpath(Sys.BINDIR, "julia")
            starter = joinpath(proj, "slow_julia")
            write(
                starter, """
                #!/bin/sh
                case "\$*" in
                *'print(joinpath(Sys.BINDIR'*)
                    n=1
                    # `set -C` creates the file or fails, in one step. `mkdir` of
                    # uutils up to 0.8.0 can succeed twice for one name.
                    while ! (set -C; : > "$(asked)/\$n") 2>/dev/null; do n=\$((n + 1)); done
                    case \$n in 1) ;; 2) sleep 2 ;; 3) sleep 1 ;; esac
                    exit 0 ;;
                esac
                exec "$(real)" "\$@"
                """
            )
            chmod(starter, 0o755)
            r = withenv("DISTSSH_JOB_SEED" => "11") do
                redirect_stdout(devnull) do
                    DistSSHRun.go!(
                        script, String[]; head_slots = 3,
                        project = proj, quiet = true, julia = starter
                    )
                end
            end
            @test r.ok
            # One lookup before the slots start, then one for each slot.
            @test length(readdir(asked)) == 4
            for i in 1:3
                got = read(joinpath(r.output_dir, _go_local_slot_dir(i; multi = true), "rank.txt"), String)
                @test got == "$(i) $(DistSSHRun.worker_seed(11, i))"
            end
        end
        DistSSHRun.reset_worker_seeds!()
    end

    @testset "report_go_errors" begin
        ok = DistSSHRun.GoResult(true, nothing, nothing, nothing, "job.jl", "/out")
        @test DistSSHRun.report_go_errors(ok)
        bad = DistSSHRun.GoResult(
            false,
            DistSSHRun.SyncResult(false, [DistSSHRun.HostResult("h1", false, "pull failed")], false),
            DistSSHRun.DriveResult(false, 2),
            DistSSHRun.CollectResult(false, 1),
            "job.jl",
            "/tmp/go-out";
            failed_step = "run"
        )
        buf = IOBuffer()
        @test !DistSSHRun.report_go_errors(bad; io = buf)
        txt = String(take!(buf))
        @test occursin("go failed at step: run", txt)
        @test occursin("output: /tmp/go-out", txt)
        @test occursin("sync h1: pull failed", txt)
        @test occursin("run exit 2", txt)
        @test occursin("collect exit 1", txt)
        kr = DistSSHRun.kit_run_result(bad)
        @test kr.kind === :go
        mktempdir() do rd
            withenv(DistSSHRun.DISTSSH_RUN_DIR_ENV => rd) do
                positional = DistSSHRun.GoResult(
                    false, nothing, nothing, nothing, "job.jl", "/out", "sync"
                )
                @test positional.failed_step == "sync"
                @test positional.run_dir == DistSSHRun.kit_run_dir()
            end
        end
        @test kr.output_dir == "/tmp/go-out"
        @test kr.exit_code == 2
        @test !DistSSHRun.report_run_errors(bad; io = IOBuffer())
    end

    @testset "quiet suppresses Log file on stdout" begin
        _with_tempdir() do proj
            write(joinpath(proj, "Project.toml"), "name = \"GoQuietLog\"\n")
            _sync_test_project_manifest!(proj)
            script = joinpath(proj, "job.jl")
            write(script, "true\n")
            with_kit_verbosity(:verbose) do
                out, _ = _capture_stdio() do _, _
                    DistSSHRun.go!(
                        script, String[]; head_slots = 1,
                        project = proj, quiet = true
                    )
                end
                @test !occursin("Log file:", out)
            end
            r = redirect_stdout(devnull) do
                DistSSHRun.go!(
                    script, String[]; head_slots = 1,
                    project = proj, quiet = true,
                    original_args = ["--head-slots", "1", "job.jl"]
                )
            end
            @test r.ok
            logs = filter(n -> startswith(n, "go_") && endswith(n, ".log"), readdir(r.output_dir))
            @test length(logs) == 1
            body = read(joinpath(r.output_dir, only(logs)), String)
            @test occursin("Subcommand args: go", body)
            @test occursin("Julia binary:", body)
            @test occursin("DistSSHRun:", body)
            @test occursin("Project:", body)
            @test occursin("Slots: 1", body)
            prog = read(joinpath(r.output_dir, "kit.progress"), String)
            @test occursin("label=ready", prog)
            @test occursin("label=run", prog)
            @test occursin("label=collect", prog)
            run_mark = findfirst("step kind=go label=run", prog)
            collect_mark = findfirst("step kind=go label=collect", prog)
            @test run_mark !== nothing && collect_mark !== nothing
            @test first(run_mark) < first(collect_mark)
            local_label = DistSSHRun.kit_head_host_label()
            run_span = findlast("label=$(local_label)/run", prog)
            @test run_span !== nothing
            @test first(run_span) < first(collect_mark)
        end
    end

    @testset "DISTSSH_HOSTS_FILE not reapplied when workers set" begin
        _with_tempdir() do proj
            write(joinpath(proj, "Project.toml"), "name = \"GoHosts\"\n")
            _sync_test_project_manifest!(proj)
            script = joinpath(proj, "job.jl")
            write(script, "true\n")
            hf = joinpath(proj, "hosts")
            write(hf, "1*no-such-host.invalid\n")
            withenv("DISTSSH_HOSTS_FILE" => hf) do
                redirect_stdout(devnull) do
                    r = DistSSHRun.go!(
                        script, String[]; head_slots = 1,
                        project = proj, quiet = true
                    )
                    @test r.ok
                end
            end
        end
    end

    @testset "later succeeding slot does not mask earlier failure" begin
        _with_tempdir() do proj::String
            write(joinpath(proj, "Project.toml"), "name = \"GoMask\"\n")
            _sync_test_project_manifest!(proj)
            script = joinpath(proj, "job.jl")
            write(
                script,
                """
                slot = basename(get(ENV, "DISTSSH_OUTPUT_DIR", ""))
                if endswith(slot, "-1")
                    exit(2)
                else
                    sleep(0.15)
                    exit(0)
                end
                """
            )
            r = redirect_stdout(devnull) do
                redirect_stderr(devnull) do
                    DistSSHRun.go!(
                        script, String[]; head_slots = 2,
                        project = proj, quiet = true
                    )
                end
            end
            @test !r.ok
            @test r.run.ok == false
            @test r.run.exit_code == 2
        end
    end

    @testset "_last_trace_location" begin
        colored = "eval: \e[90m#= script.jl:4 =#\e[39m\n"
        @test DistSSHRun._last_trace_location(colored) == "script.jl:4"
        plain = "eval: #= /tmp/a.jl:2 =#\nhi\neval: #= /tmp/a.jl:9 =#\n"
        @test DistSSHRun._last_trace_location(plain) == "/tmp/a.jl:9"
        full = "eval: \$(Expr(:toplevel, :(#= virt.jl:3 =#), :(f())))\n"
        @test DistSSHRun._last_trace_location(full) == "virt.jl:3"
        marked = "eval: #= /tmp/distsshkit-job:repro-1:1 =#\neval: #= job.jl:2 =#\n"
        @test DistSSHRun._last_trace_location(marked) == "job.jl:2"
        @test DistSSHRun._last_trace_location("eval: #= /tmp/distsshkit-job:repro-1:1 =#\n") === nothing
        @test DistSSHRun._last_trace_location("hello\nno trace\n") === nothing
    end

    @testset "failed slot names last top-level" begin
        _with_tempdir() do proj
            write(joinpath(proj, "Project.toml"), "name = \"GoFailSlot\"\n")
            _sync_test_project_manifest!(proj)
            script = joinpath(proj, "job.jl")
            write(
                script,
                """
                Base.TRACE_EVAL = :loc
                println("hello")
                error("boom")
                """
            )
            r = redirect_stdout(devnull) do
                redirect_stderr(devnull) do
                    DistSSHRun.go!(
                        script, String[]; head_slots = 1,
                        project = proj, quiet = true
                    )
                end
            end
            slot_dir = joinpath(r.output_dir, _go_local_slot_label())
            suffix = DistSSHRun._go_trace_suffix(slot_dir)
            @test !r.ok
            @test occursin("last top-level:", suffix)
            @test occursin("job.jl:", suffix)
        end
    end

    @testset "non-empty output directory" begin
        _with_tempdir() do proj
            write(joinpath(proj, "Project.toml"), "name = \"GoDirty\"\n")
            _sync_test_project_manifest!(proj)
            script = joinpath(proj, "job.jl")
            write(script, "println(\"ran\")\n")
            dirty = joinpath(proj, "batch")
            mkdir(dirty)
            write(joinpath(dirty, "stale.txt"), "old\n")
            err = try
                DistSSHRun.go!(
                    script;
                    project = proj,
                    output_dir = dirty,
                    head_slots = 1,
                    quiet = true,
                    hint_surface = :cli
                )
                nothing
            catch e
                e
            end
            @test err isa ArgumentError
            err isa ArgumentError || error("expected ArgumentError")
            @test occursin(dirty, err.msg)
            @test occursin("stale.txt", err.msg)
            @test occursin("Run `julia -m DistSSHKit help go` for flags.", err.msg)
            @test !occursin("--help", err.msg)
            @test isfile(joinpath(dirty, "stale.txt"))
            @test !isfile(joinpath(dirty, ".distssh.lock"))
            spec_err = try
                DistSSHRun.go!(
                    script;
                    project = proj,
                    collect_spec = dirty,
                    head_slots = 1,
                    quiet = true,
                    hint_surface = :api
                )
                nothing
            catch e
                e
            end
            @test spec_err isa ArgumentError
            spec_err isa ArgumentError || error("expected ArgumentError")
            @test occursin("Omit output_dir or pass an empty directory.", spec_err.msg)
            empty_dir = joinpath(proj, "empty-batch")
            mkdir(empty_dir)
            r = redirect_stdout(devnull) do
                DistSSHRun.go!(
                    script;
                    project = proj,
                    output_dir = empty_dir,
                    head_slots = 1,
                    quiet = true
                )
            end
            @test r.ok
            @test r.output_dir == DistSSHRun.canonical_local_path(empty_dir)
            code, err_txt = mktemp() do err_path, err_io
                status = redirect_stdout(devnull) do
                    redirect_stderr(err_io) do
                        withenv(
                            "DISTSSH_PROJECT_ROOT" => proj,
                            "DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE" => ""
                        ) do
                            DistSSHRun.main(["go", "-q", "--head-slots", "1", "--output-dir", dirty, script])
                        end
                    end
                end
                flush(err_io)
                return status, read(err_path, String)
            end
            @test code == 1
            @test occursin("Error:", err_txt)
            @test occursin("stale.txt", err_txt)
            @test occursin("help go", err_txt)
            @test !occursin("--help", err_txt)
        end
    end

    @testset "early go! exit drains deferred input hashes" begin
        _with_tempdir() do proj
            write(joinpath(proj, "Project.toml"), "name = \"GoHashDrain\"\n")
            _sync_test_project_manifest!(proj)
            script = joinpath(proj, "job.jl")
            write(script, "true\n")
            out = joinpath(proj, "out")
            DistSSHRun.await_declared_input_hashes!()
            try
                task = @async nothing
                lock(DistSSHRun._PENDING_INPUT_HASH_LOCK) do
                    push!(DistSSHRun._PENDING_INPUT_HASH_TASKS, task)
                end
                err = redirect_stderr(devnull) do
                    redirect_stdout(devnull) do
                        try
                            DistSSHRun.go!(
                                script,
                                ["1*user@hash-drain.test"];
                                project = proj,
                                output_dir = out,
                                quiet = true
                            )
                            nothing
                        catch e
                            e
                        end
                    end
                end
                @test err !== nothing
                @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)
                @test !isfile(joinpath(out, ".distssh.lock"))

                bad = @async error("hash failed early")
                lock(DistSSHRun._PENDING_INPUT_HASH_LOCK) do
                    push!(DistSSHRun._PENDING_INPUT_HASH_TASKS, bad)
                end
                out2 = joinpath(proj, "out-hash-fail")
                err2 = redirect_stderr(devnull) do
                    redirect_stdout(devnull) do
                        try
                            DistSSHRun.go!(
                                script,
                                ["1*user@hash-drain.test"];
                                project = proj,
                                output_dir = out2,
                                quiet = true
                            )
                            nothing
                        catch e
                            e
                        end
                    end
                end
                @test err2 isa TaskFailedException
                @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)
                @test !isfile(joinpath(out2, ".distssh.lock"))
            finally
                try
                    DistSSHRun.await_declared_input_hashes!()
                catch
                end
            end
        end
    end

    @testset "snapshot skips the in-tree path-source check" begin
        _with_tempdir() do root
            app = joinpath(root, "app")
            bar = joinpath(root, "Bar")
            mkpath(app)
            mkpath(joinpath(bar, "src"))
            write(joinpath(bar, "src", "Bar.jl"), "module Bar\nend\n")
            write(joinpath(bar, "Project.toml"), "name = \"Bar\"\n")
            write(
                joinpath(app, "Project.toml"),
                """
                name = "App"
                [deps]
                Bar = "22222222-2222-4222-8222-222222222222"
                [sources]
                Bar = {path = "../Bar"}
                """
            )
            _sync_test_project_manifest!(app)
            snap_id = "20260101T000000Z-aaaaaa"
            parent = DistSSHRun.run_identity(app)
            digests = Any[
                Dict{String, Any}("path" => "Project.toml", "blob" => parent["project.sha256"]),
            ]
            prev_rec = DistSSHRun.active_deploy_record()
            try
                DistSSHRun._set_active_deploy_record!(
                    DistSSHRun.build_deploy_record(
                        app,
                        :ship_tree;
                        deploy_id = snap_id,
                        ship_id = snap_id,
                        content_file_digests = digests,
                    )
                )
                script = joinpath(app, "job.jl")
                write(script, "println(\"SNAPSHOT_SIBLING_OK\")\n")
                plain = redirect_stdout(devnull) do
                    DistSSHRun.go!(
                        script, String[]; head_slots = 1,
                        project = app, quiet = true
                    )
                end
                @test plain.ok
                result = redirect_stdout(devnull) do
                    DistSSHRun.go!(
                        script, String[]; head_slots = 1,
                        project = app,
                        ship_id = snap_id,
                        quiet = true
                    )
                end
                @test result.ok
                # The script's output and nothing else, so no handshake frame.
                @test read(
                    joinpath(result.output_dir, _go_local_slot_label(), "julia.stdout.log"), String
                ) == "SNAPSHOT_SIBLING_OK\n"
            finally
                DistSSHRun._set_active_deploy_record!(prev_rec)
            end
        end
    end

    @testset "_go_complete! releases output lock when drift check fails" begin
        batch = mktempdir()
        proj = mktempdir()
        released = Ref(false)
        try
            write(joinpath(proj, "Project.toml"), "name = \"GoDrift\"\n")
            _sync_test_project_manifest!(proj)
            write(joinpath(proj, "job.jl"), "1\n")
            pack = DistSSHRun._pack_project_tree(proj)
            rows = Any[
                Dict{String, Any}("path" => p, "blob" => h) for (p, h) in pack.content_file_digests
            ]
            DistSSHRun._set_active_deploy_record!(
                Dict{String, Any}(
                    "mode" => "ship-tree",
                    "content_tree_hash" => pack.content_tree_hash,
                    "content_file_digests" => rows,
                )
            )
            rm(proj; recursive = true, force = true)
            function release()
                released[] = true
                lock_path = joinpath(batch, ".distssh.lock")
                isfile(lock_path) && rm(lock_path; force = true)
            end
            DistSSHRun.output_dir_lock!(batch)
            result = DistSSHRun.GoResult(
                true,
                nothing,
                DistSSHRun.DriveResult(true, 0),
                nothing,
                joinpath(dirname(proj), "job.jl"),
                batch,
            )
            DistSSHRun._go_complete!(
                result,
                batch,
                release,
                false,
                proj,
                proj,
                String[],
            )
            @test released[]
            @test DistSSHRun.output_dir_lock!(batch) isa Function
            rm(pack.directory; recursive = true, force = true)
        finally
            DistSSHRun._clear_active_deploy_record!()
            rm(batch; recursive = true, force = true)
        end
    end
    @testset "go! on one host through a stand-in ssh" begin
        ship_id = "20260101T000000Z-aaaaaa"

        # The worker is this machine: `ssh` runs the command here and logs it,
        # `scp` copies. The
        # small projects do not have DistSSHRun, which a slot loads, so it comes from
        # the environment of this test.
        function local_ssh!(bindir, log)
            mkpath(bindir)
            env = dirname(Base.active_project())
            ssh = joinpath(bindir, "ssh")
            write(
                ssh,
                """
                #!/bin/sh
                for last in "\$@"; do :; done
                printf '%s\\n' "\$last" >> '$log'
                last=\$(printf '%s' "\$last" | sed "s|JULIA_LOAD_PATH='@:@stdlib'|JULIA_LOAD_PATH='@:@stdlib:$env'|")
                [ ! -f '$bindir/lacks' ] || unset \$(cat '$bindir/lacks')
                refused=0
                [ ! -f '$bindir/gone' ] || refused=1
                case "\$last" in *write-check*) [ ! -f '$bindir/refused' ] || refused=1 ;; esac
                case "\$last" in *Tar.create*) [ ! -f '$bindir/nocopy' ] || refused=1 ;; esac
                if [ "\$refused" = 1 ]; then
                  echo "ssh: connect to host child-1 port 22: Connection refused" >&2
                  exit 255
                fi
                exec /bin/sh -c "\$last"
                """,
            )
            scp = joinpath(bindir, "scp")
            write(
                scp,
                """
                #!/bin/sh
                src=; dest=
                for a in "\$@"; do src=\$dest; dest=\$a; done
                exec cp "\${src#child-1:}" "\$dest"
                """,
            )
            # The disk is full as long as this file is there.
            dd = joinpath(bindir, "dd")
            write(
                dd,
                """
                #!/bin/sh
                if [ -f '$bindir/full' ]; then
                  echo "dd: f: No space left on device" >&2
                  exit 1
                fi
                PATH=/bin:/usr/bin exec dd "\$@"
                """,
            )
            chmod(ssh, 0o755)
            chmod(scp, 0o755)
            chmod(dd, 0o755)
            return bindir
        end

        # Same Project.toml and Manifest.toml in both, so only the script differs and
        # the check of the environment has nothing to say.
        function ship_project!(dir, says)
            mkpath(dir)
            write(joinpath(dir, "Project.toml"), "name = \"GoShared\"\n")
            write(joinpath(dir, "job.jl"), "println(\"$(says)\")\n")
            _sync_test_project_manifest!(dir)
            return dir
        end

        # What `setup ship-tree` leaves at the deploy root: one complete ship and
        # the record that names it.
        function deploy!(remote, proj)
            pack = DistSSHRun._pack_project_tree(proj)
            try
                leaf = joinpath(remote, "ships", ship_id)
                rm(leaf; recursive = true, force = true)
                mkpath(joinpath(leaf, "src"))
                for (f, _) in pack.content_file_digests
                    mkpath(dirname(joinpath(leaf, "src", f)))
                    cp(joinpath(proj, f), joinpath(leaf, "src", f))
                    chmod(joinpath(leaf, "src", f), 0o444)
                end
                write(
                    joinpath(leaf, "run.toml"),
                    DistSSHRun._ship_run_leaf_complete_toml(pack.content_tree_hash),
                )
                rec = DistSSHRun.build_deploy_record(
                    proj,
                    :ship_tree;
                    deploy_id = ship_id,
                    ship_id = ship_id,
                    content_tree_hash = pack.content_tree_hash,
                    content_file_digests = Any[
                        Dict{String, Any}("path" => p, "blob" => h)
                            for (p, h) in pack.content_file_digests
                    ],
                )
                mkpath(joinpath(remote, ".distssh"))
                open(joinpath(remote, ".distssh", "deploy.toml"), "w") do io
                    DistSSHRun.TOML.print(io, rec)
                end
            finally
                rm(pack.directory; recursive = true, force = true)
            end
            return nothing
        end

        function ship_hash(remote)
            return DistSSHRun.TOML.parsefile(joinpath(remote, "ships", ship_id, "run.toml"))["content_tree_hash"]
        end

        # Same size of the list, other content, and read-only again: only the content tells.
        function change_on_host!(path, text)
            chmod(path, 0o644)
            write(path, text)
            chmod(path, 0o444)
            return nothing
        end

        # One `go!`: its error text, whether a slot started, and what the script printed.
        function go_on_child(proj, remote, state; kwargs...)
            log = joinpath(state, "ssh.log")
            rm(log; force = true)
            bindir = local_ssh!(joinpath(state, "bin"), log)
            said_path = joinpath(state, "said.log")
            err, printed = withenv("PATH" => string(bindir, ":", get(ENV, "PATH", ""))) do
                open(said_path, "w") do said
                    redirect_stdio(; stdout = said, stderr = said) do
                        try
                            res = DistSSHRun.go!(
                                joinpath(proj, "job.jl"), ["1*child-1"];
                                project = proj,
                                remote = remote,
                                julia = joinpath(Sys.BINDIR, Base.julia_exename()),
                                quiet = true,
                                kwargs...
                            )
                            out = joinpath(res.output_dir, "child-1", "julia.stdout.log")
                            (res.ok ? "" : "failed: $(res.failed_step)", isfile(out) ? read(out, String) : "")
                        catch e
                            (sprint(showerror, e), "")
                        finally
                            DistSSHRun.DistSSHBase._clear_remote_posix_shell_cache!()
                            DistSSHRun._clear_active_selection!()
                            DistSSHRun._clear_active_deploy_record!()
                            DistSSHRun._PACKED_SHIP_FILES[] = nothing
                        end
                    end
                end
            end
            sent = isfile(log) ? read(log, String) : ""
            return (; err, printed, said = read(said_path, String), slot = occursin("go.exitcode", sent))
        end

        refusal = "the code on the hosts does not match this project"
        _with_tempdir() do state
            remote = joinpath(state, "remote")
            mine = ship_project!(joinpath(state, "mine"), "mine")
            other = ship_project!(joinpath(state, "other"), "other")
            # From 1.14 each resolve writes its own `environment_id`.
            cp(joinpath(mine, "Manifest.toml"), joinpath(other, "Manifest.toml"); force = true)

            # Both projects were sent to one deploy root and `other` was last.
            deploy!(remote, other)
            r = go_on_child(mine, remote, state)
            @test occursin(refusal, r.err)
            @test occursin("sent from=$(DistSSHRun.canonical_local_path(other))", r.err)
            @test occursin("--deploy-root", r.err)
            @test !r.slot

            # `--ship-id` names the ship, so this comparison does not apply.
            r = go_on_child(mine, remote, state; ship_id = ship_id)
            @test r.err == ""
            @test r.printed == "other\n"

            # A process that the script left running is named. The run does not wait for it.
            write(joinpath(mine, "job.jl"), "p = run(`sleep 64`; wait = false)\nprintln(getpid(p))\n")
            deploy!(remote, mine)
            r = go_on_child(mine, remote, state)
            @test r.err == ""
            @test occursin("child-1: started by the script and still running when it ended:\n    PID $(strip(r.printed)): sleep 64", r.said)
            run(ignorestatus(`kill $(strip(r.printed))`))
            write(joinpath(mine, "job.jl"), "println(\"mine\")\n")

            # Its own tree passes, also with new results inside the project.
            deploy!(remote, mine)
            r = go_on_child(mine, remote, state)
            @test r.err == ""
            @test r.printed == "mine\n"
            r = go_on_child(mine, remote, state; output_dir = joinpath(mine, "out"))
            @test r.err == ""
            @test r.printed == "mine\n"
            # Those results count as code in the next run, and the refusal says which folder.
            r = go_on_child(mine, remote, state; output_dir = joinpath(mine, "out2"))
            @test occursin(refusal, r.err)
            @test occursin("results of an earlier run count as code here: out/. Add them to .gitignore", r.err)
            rm(joinpath(mine, "out2"); recursive = true, force = true)
            rm(joinpath(mine, "out"); recursive = true, force = true)

            # A file that `.gitignore` keeps from the host is named before the run.
            write(joinpath(mine, ".gitignore"), "params.txt\n")
            write(joinpath(mine, "params.txt"), "5")
            write(joinpath(mine, "job.jl"), "println(isfile(\"params.txt\"))\n")
            deploy!(remote, mine)
            r = go_on_child(mine, remote, state)
            @test r.printed == "false\n"
            @test occursin("the code names it: params.txt.", r.said)
            rm(joinpath(mine, ".gitignore"))
            rm(joinpath(mine, "params.txt"))
            write(joinpath(mine, "job.jl"), "println(\"mine\")\n")
            deploy!(remote, mine)

            # An edit after the ship: the hosts still have the old code.
            write(joinpath(mine, "job.jl"), "println(\"edited\")\n")
            r = go_on_child(mine, remote, state)
            @test occursin(refusal, r.err)
            @test !r.slot

            # The same edit with no record on the host: only the local record names the
            # ship, and the hash of the ship itself still shows the old code.
            record = joinpath(remote, ".distssh", "deploy.toml")
            rm(record)
            DistSSHRun.write_last_ship_record!(
                mine, remote, ["child-1"], ship_id;
                content_tree_hash = ship_hash(remote),
            )
            r = go_on_child(mine, remote, state)
            @test occursin(refusal, r.err)
            @test !r.slot

            # Without the edit it runs, and the host is still checked.
            write(joinpath(mine, "job.jl"), "println(\"mine\")\n")
            r = go_on_child(mine, remote, state)
            @test r.err == ""
            @test r.printed == "mine\n"
            on_host = joinpath(remote, "ships", ship_id, "src", "job.jl")
            change_on_host!(on_host, "println(\"changed there\")\n")
            r = go_on_child(mine, remote, state)
            @test occursin("the code on a host is not the code that was sent", r.err)
            @test occursin("child-1", r.err)
            @test !r.slot

            # The same with the record.
            deploy!(remote, mine)
            change_on_host!(on_host, "println(\"changed there\")\n")
            r = go_on_child(mine, remote, state)
            @test occursin("the code on a host is not the code that was sent", r.err)
            @test !r.slot

            # The script edits the project while it runs. With a head slot, two versions of
            # the code may be in one run, so it fails. The remote slot alone used the ship.
            edits = """
            write($(repr(joinpath(mine, "note.jl"))), "edited during the run")
            println("mine")
            """
            write(joinpath(mine, "job.jl"), edits)
            deploy!(remote, mine)
            r = go_on_child(mine, remote, state; head_slots = 1)
            @test r.err == "failed: code"
            @test r.printed == "mine\n"
            @test occursin("this project changed while go was running", r.said)
            rm(joinpath(mine, "note.jl"))
            r = go_on_child(mine, remote, state)
            @test r.err == ""
            rm(joinpath(mine, "note.jl"))
            write(joinpath(mine, "job.jl"), "println(\"mine\")\n")

            # The code reads a variable that is set here and not on the host.
            name = "DSR_TEST_NUM_SAMPLES"
            write(joinpath(mine, "job.jl"), "println(get(ENV, $(repr(name)), \"1000\"))\n")
            deploy!(remote, mine)
            lacks = joinpath(state, "bin", "lacks")
            write(lacks, name)
            r = go_on_child(mine, remote, state)
            @test r.err == ""
            @test r.printed == "1000\n"
            withenv(name => "2500") do
                r = go_on_child(mine, remote, state)
                @test occursin("$(name) (read at job.jl:1); not set on child-1", r.err)
                @test !r.slot
                r = go_on_child(mine, remote, state; forward_env = [name])
                @test r.err == ""
                @test r.printed == "2500\n"
                # The host has it.
                rm(lacks)
                r = go_on_child(mine, remote, state)
                @test r.err == ""
                @test r.printed == "2500\n"
            end

            # A PATH without the system tools does not stop the check on this machine.
            withenv("PATH" => state) do
                @test DistSSHRun._write_problem("here", nothing, state; at_end = false) == (nothing, nothing)
            end

            # The disk fills up while the script runs. Julia does not tell the script.
            full = joinpath(state, "bin", "full")
            write(
                joinpath(mine, "job.jl"),
                """
                out = ENV["DISTSSH_OUTPUT_DIR"]
                write(joinpath(out, "good.txt"), "data")
                write(joinpath(out, "empty.txt"), "")
                write($(repr(full)), "")
                println("mine")
                """,
            )
            deploy!(remote, mine)
            r = go_on_child(mine, remote, state)
            @test r.err == "failed: disk"
            @test occursin("results of this run may be missing or cut off", r.said)
            @test occursin("child-1:", r.said)
            @test occursin("No space left on device", r.said)
            @test occursin("1 of 2 result file(s) are empty (0 bytes): child-1/empty.txt", r.said)
            # What was there is copied.
            @test r.printed == "mine\n"
            @test occursin("what was there is copied", r.said)
            # It is not when the copy fails, or when nothing is to be copied.
            rm(full)
            nocopy = joinpath(state, "bin", "nocopy")
            write(nocopy, "")
            r = go_on_child(mine, remote, state)
            rm(nocopy)
            @test occursin("results of this run may be missing or cut off", r.said)
            @test !occursin("what was there is copied", r.said)
            rm(full)
            r = go_on_child(mine, remote, state; collect_spec = false)
            @test r.err == "failed: disk"
            @test occursin("results of this run may be missing or cut off", r.said)
            @test !occursin("what was there is copied", r.said)

            # The host does not answer the test at the end. The results still come back.
            rm(full)
            refused = joinpath(state, "bin", "refused")
            write(joinpath(mine, "job.jl"), "write($(repr(refused)), \"\")\nprintln(\"mine\")\n")
            deploy!(remote, mine)
            r = go_on_child(mine, remote, state)
            @test r.err == ""
            @test r.printed == "mine\n"
            @test occursin("Could not test whether the results of this run fit on the disk: child-1:", r.said)
            @test occursin("could not connect", r.said)
            @test !occursin("there was no space", r.said)
            # Before the run it stops, and does not name the disk as the cause.
            r = go_on_child(mine, remote, state)
            @test occursin("cannot tell whether results can be written, so the script did not start", r.err)
            @test occursin("could not connect", r.err)
            @test !occursin("free space", r.err)
            @test !r.slot
            rm(refused)
            # No answer to anything any longer: the run ends in its normal way.
            gone = joinpath(state, "bin", "gone")
            write(joinpath(mine, "job.jl"), "write($(repr(gone)), \"\")\nprintln(\"mine\")\n")
            deploy!(remote, mine)
            r = go_on_child(mine, remote, state)
            @test r.err in ("failed: run", "failed: collect")
            @test occursin("Could not test whether the results of this run fit on the disk: child-1:", r.said)
            rm(gone)

            # Still full: the next run does not start.
            write(full, "")
            r = go_on_child(mine, remote, state)
            @test occursin("results cannot be written, so the script did not start", r.err)
            @test !r.slot
            rm(full)
            write(joinpath(mine, "job.jl"), "println(\"mine\")\n")

            # `--ship-id` of a ship that the record does not describe: it runs and says
            # that the host was not checked.
            deploy!(remote, mine)
            rec = DistSSHRun.TOML.parsefile(record)
            rec["ship_id"] = rec["deploy_id"] = "20260102T000000Z-bbbbbb"
            open(io -> DistSSHRun.TOML.print(io, rec), record, "w")
            r = go_on_child(mine, remote, state; ship_id = ship_id)
            @test r.err == ""
            @test r.printed == "mine\n"
            @test occursin("Code on the hosts not checked", r.said)
        end

        @testset "declared inputs are compared before the run" begin
            _with_tempdir() do state
                remote = joinpath(state, "remote")
                proj = ship_project!(joinpath(state, "proj"), "ran")
                mkpath(joinpath(proj, ".distssh"))
                declare!(more = "") = write(
                    joinpath(proj, ".distssh", "inputs.toml"),
                    "[[inputs]]\nname = \"params\"\npath = \"data/p.csv\"\n$(more)\n",
                )
                here = joinpath(proj, "data", "p.csv")
                there = joinpath(remote, "data", "p.csv")
                for f in (here, there)
                    mkpath(dirname(f))
                    write(f, "a = 1\n")
                end
                declare!()
                deploy!(remote, proj)
                run_go(; kw...) = go_on_child(proj, remote, state; kw...)

                # One copy, and two that are the same.
                for slots in (0, 1)
                    r = run_go(; head_slots = slots)
                    @test r.err == ""
                    @test r.printed == "ran\n"
                end

                # Another value on the host. With only the host in the run, nothing differs.
                write(there, "a = 2\n")
                r = run_go(; head_slots = 1)
                @test occursin("the inputs of this run are not the same everywhere", r.err)
                @test occursin("params (data/p.csv) differs: ", r.err)
                @test occursin(" on child-1; ", r.err) || endswith(split(r.err, '\n')[2], " on child-1")
                @test occursin(" on this machine", r.err)
                @test !r.slot
                @test run_go().err == ""

                # On purpose.
                declare!("per_host = true")
                @test run_go(; head_slots = 1).err == ""
                declare!("hash = false")
                r = run_go(; head_slots = 1)
                @test r.err == ""
                @test occursin("not compared between the hosts (hash = false): params", r.said)
                declare!("per_host = 1")
                @test occursin("per_host must be true or false", run_go().err)

                # What `setup ship-tree` keeps: the copy on the host changes after it.
                declare!("per_host = true")
                # `setup ship-tree` has no run directory. Another caller can have one.
                kept = DistSSHRun._shipped_inputs_path(proj, ship_id)
                for run_dir in (mkpath(joinpath(state, "ship-run")), nothing)
                    rm(kept; force = true)
                    withenv(
                        "PATH" => string(local_ssh!(joinpath(state, "bin"), joinpath(state, "l")), ":", ENV["PATH"]),
                        DistSSHRun.DISTSSH_RUN_DIR_ENV => run_dir,
                    ) do
                        redirect_stdio(; stdout = devnull, stderr = devnull) do
                            DistSSHRun._record_remote_inputs!(
                                "child-1", remote, proj, joinpath(Sys.BINDIR, Base.julia_exename()), ship_id,
                            )
                        end
                        DistSSHRun.DistSSHBase._clear_remote_posix_shell_cache!()
                    end
                    @test isfile(kept)
                end
                @test isfile(joinpath(state, "ship-run", "inputs", "records.toml"))
                @test run_go().err == ""
                # The same content with another time is no change.
                touch(there)
                @test run_go().err == ""
                write(there, "a = 3\n")
                r = run_go()
                @test occursin("params (data/p.csv) changed on child-1 after setup ship-tree", r.err)
                @test !r.slot
                rm(there)
                r = run_go()
                @test occursin("params (data/p.csv) cannot be read on child-1: missing", r.err)
            end
        end

        @testset "results of an earlier run do not come back" begin
            _with_tempdir() do state
                remote = joinpath(state, "remote")
                proj = ship_project!(joinpath(state, "proj"), "mine")
                write(
                    joinpath(proj, "job.jl"),
                    """
                    out = ENV["DISTSSH_OUTPUT_DIR"]
                    println(length(filter(endswith(".txt"), readdir(out))))
                    write(joinpath(out, string(time_ns(), ".txt")), "result")
                    """,
                )
                deploy!(remote, proj)
                # The same folder again after it was removed here, then another
                # folder with the same last name, then one inside the project.
                a = joinpath(state, "a", "out")
                b = joinpath(state, "b", "out")
                inside = joinpath(proj, "out")
                for out in (a, a, b, inside, inside)
                    rm(out; recursive = true, force = true)
                    r = go_on_child(proj, remote, state; output_dir = out)
                    @test r.err == ""
                    @test r.printed == "0\n"
                    slot = joinpath(out, "child-1")
                    @test count(endswith(".txt"), readdir(slot)) == 1
                end
            end
        end
    end
    if saved_proj === nothing
        delete!(ENV, "DISTSSH_PROJECT_ROOT")
    else
        ENV["DISTSSH_PROJECT_ROOT"] = saved_proj
    end
    if saved_done === nothing
        delete!(ENV, "DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE")
    else
        ENV["DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE"] = saved_done
    end
end
