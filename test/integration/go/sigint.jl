using Test

# Oracle: one SIGINT to the `go` process alone (a terminal would send it to the
# slots too) ends every local slot, also one that never yields. Exit 130, and the
# result file says that the run failed. Remote slots: unit/DistSSHRun/go.jl.

@testset "go SIGINT stops the slots" begin
    _mktemp_host() do proj
        _write_host_project!(proj, "GoSigint")
        script = joinpath(proj, "job.jl")
        write(
            script, """
            # Bounded, so that a slot left behind does not hold up the test.
            function spin(x)
                t0 = time()
                while time() - t0 < 90
                    x = x * 1.0000001
                    x > 1e300 && (x = 1.0)
                end
            end
            write(joinpath(ENV["DISTSSH_OUTPUT_DIR"], "started"), "")
            sh = "echo \\\$\\\$ > \$(joinpath(ENV["DISTSSH_OUTPUT_DIR"], "program")); exec sleep 100"
            ENV["DISTSSH_WORKER_RANK"] == "1" ? spin(1.0) : run(`/bin/sh -c \$sh`)
            """
        )
        out = joinpath(proj, "out")
        cmd = _kit_cli_cmd(["go", "--output-dir", out, "--head-slots", "2", script])
        proc, reader = _start_subprocess(setenv(cmd, _child_julia_env(Dict("DISTSSH_YES" => "1")); dir = proj))
        started() = isdir(out) && count(d -> isfile(joinpath(out, d, "started")), readdir(out)) == 2
        @test timedwait(() -> started() || !process_running(proc), 300.0; pollint = 0.25) === :ok
        @test started()
        # Julia does not end the program of an interrupted `run`.
        program() = [joinpath(out, d, "program") for d in readdir(out) if isfile(joinpath(out, d, "program"))]
        @test timedwait(() -> length(program()) == 1 && endswith(read(only(program()), String), "\n"), 30.0; pollint = 0.1) === :ok
        pid = parse(Int, read(only(program()), String))
        kill(proc, Base.SIGINT)
        stopped = timedwait(() -> !process_running(proc), 60.0; pollint = 0.25)
        stopped === :ok || kill(proc, Base.SIGKILL)
        wait(proc)
        combined = fetch(reader)
        if proc.exitcode != 130
            println(stderr, "──── go SIGINT (exit=$(proc.exitcode)) ────")
            println(stderr, combined)
            println(stderr, "──── end go SIGINT output ────")
        end
        @test stopped === :ok
        @test proc.exitcode == 130
        @test timedwait(() -> !DistSSHRun.kit_pid_alive(pid), 5.0; pollint = 0.05) === :ok
        ccall(:kill, Cint, (Cint, Cint), pid, 9)
        @test occursin("Interrupted. Stopping the slots...", combined)
        _assert_no_leaked_processes(_leak_guard_tag("integration/go/sigint.jl"); label = "go SIGINT")
    end
end
