using Distributed: addprocs, remotecall_fetch, rmprocs


@testset "processes that a script left running" begin
    # The text that the loader of a slot runs, before a script with `body`.
    function left_after(d, body; own_group::Bool = false)
        loader = joinpath(d, "loader.jl")
        write(
            loader,
            (own_group ? "const __distssh_own_group = true\n" : "") * DistSSHRun._LEFT_RUNNING_LOADER_SRC,
        )
        script = joinpath(d, "job.jl")
        write(script, body)
        file = joinpath(d, DistSSHRun._LEFT_RUNNING_FILE)
        rm(file; force = true)
        cmd = addenv(
            `$(Base.julia_cmd()) --startup-file=no -L $loader $script`,
            "JULIA_LOAD_PATH" => "@stdlib", "JULIA_PROJECT" => nothing,
        )
        run(pipeline(cmd; stdin = devnull, stdout = devnull, stderr = stderr))
        left = isfile(file) ? readlines(file) : String[]
        for line in left
            m = match(r"^PID (\d+): ", line)
            m === nothing || run(ignorestatus(`kill $(m[1])`))
        end
        return left
    end

    _with_tempdir() do d
        @test isempty(left_after(d, "run(`sleep 0.01`)\n"))
        left = left_after(d, "run(`sleep 61`; wait = false)\n")
        @test length(left) == 1
        @test endswith(only(left), "sleep 61")
        # One that ends within a second is not named, nor a worker of `addprocs`.
        @test isempty(left_after(d, "run(`sleep 0.4`; wait = false)\n"))
        @test isempty(left_after(d, "using Distributed\naddprocs(1)\n"))
        # A shell started it and is gone. Seen when the group belongs to the slot.
        body = "run(pipeline(`sh -c 'sleep 62 & exit 0'`; stdout = devnull, stderr = devnull))\n"
        left = left_after(d, body; own_group = true)
        @test count(endswith("sleep 62"), left) == 1
        # The watcher of the slot is not of the script, nor is what it starts: here it is
        # started after the list of the processes that were there before.
        for (name, watch) in (
                (DistSSHRun._GO_SLOT_WATCH_NAME, DistSSHRun._GO_SLOT_WATCH_SH),
                (DistSSHRun._DRIVE_WATCH_NAME, DistSSHRun._PROGRAMS_SH * "cat > /dev/null"),
            )
            body = """
            watcher = open(Cmd(["/bin/sh", "-c", $(repr(watch)), "$(name)", string(getpid())]), "w")
            sleep(2)
            run(`sleep 65`; wait = false)
            """
            left = left_after(d, body; own_group = true)
            @test length(left) == 1
            @test endswith(only(left), "sleep 65")
        end
    end

    said = DistSSHRun._left_running_message("host1", ["PID $(i): sleep" for i in 1:7])
    @test startswith(said, "host1: started by the script and still running when it ended:\n    PID 1: sleep\n")
    @test occursin("and 2 more", said)
    @test occursin("could not check", DistSSHRun._left_running_message("host1", ["?"]))
    @test DistSSHRun._left_running_message("host1", String[]) === nothing

    added = addprocs(2; exeflags = `--startup-file=no`)
    try
        warned() = first(_capture_stdio((_, _) -> DistSSHRun.warn_workers_left_running(added)))
        @test warned() == ""
        pid = remotecall_fetch(Core.eval, added[2], Main, :(getpid(run(`sleep 63`; wait = false))))
        text = warned()
        @test occursin("worker $(added[2]) on ", text)
        @test occursin("PID $(pid): sleep 63", text)
        @test !occursin("worker $(added[1]) on ", text)
        run(`kill $pid`)
    finally
        rmprocs(added; waitfor = 30)
    end
end
