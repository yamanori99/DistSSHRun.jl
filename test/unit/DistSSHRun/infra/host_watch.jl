using DistSSHRun
using Test

@testset "a host that stops answering during a run" begin
    _with_tempdir() do d
        fake = joinpath(d, "ssh.jl")
        # The host is the first argument. A file with its name means: no answer.
        write(fake, "exit(isfile(joinpath($(repr(d)), ARGS[1] * \".down\")) ? 255 : 0)\n")
        down(host) = joinpath(d, host * ".down")
        every, again = DistSSHRun._HOST_WATCH_EVERY_S[], DistSSHRun._HOST_WATCH_AGAIN_S[]
        # Longer than the runs of the other tests, so those make no test connection.
        @test every >= 60
        try
            DistSSHRun._HOST_WATCH_EVERY_S[] = 0.2
            DistSSHRun._HOST_WATCH_AGAIN_S[] = 0.1
            withenv("DISTSSH_TEST" => "1", "DISTSSH_TEST_SSH" => fake, "DISTSSH_WAIT_PEER_SILENT" => nothing) do
                @test all(!isnothing, values(DistSSHRun._ask_hosts(["one", "two"])))
                write(down("two"), "")
                @test isnothing.(getindex.(Ref(DistSSHRun._ask_hosts(["one", "two"])), ["one", "two"])) == [false, true]
                said, value = _capture_stderr() do
                    DistSSHRun._with_host_watch(["one", "two", "two"]) do
                        sleep(6)
                        rm(down("two"))
                        sleep(6)
                        return :result
                    end
                end
                @test value === :result
                # Once for each change, also when many tests failed in between.
                @test count("two does not answer new connections", said) == 1
                @test occursin("gives up after 600 s", said)
                @test count("two answers again", said) == 1
                @test !occursin("one ", said)
            end
        finally
            DistSSHRun._HOST_WATCH_EVERY_S[] = every
            DistSSHRun._HOST_WATCH_AGAIN_S[] = again
        end
    end
    @test DistSSHRun._with_host_watch(() -> 7, String[]) == 7
    @test_throws ErrorException DistSSHRun._with_host_watch(() -> error("script"), ["one"])
end

@testset "the processes with a mark on a host" begin
    _with_tempdir() do d
        tag = "go-watch$(getpid())"
        # As a worker and a slot carry it.
        mark = "--eval=#$(DistSSHRun.kit_job_pkill_pattern(tag))"
        look(tags...) = DistSSHRun._parse_watched_pids(read(`sh -c $(DistSSHRun._watched_pids_sh(String[tags...]))`, String))
        @test look(tag) == Dict(tag => Int[])
        @test isempty(look())
        # Two commands, so that the shell stays and does not become `sleep`.
        start(sh) = run(pipeline(`$sh -c "sleep 60; true" $mark`; stdout = devnull); wait = false)
        symlink("/bin/sh", joinpath(d, "ssh"))
        slot, client = start("/bin/sh"), start(joinpath(d, "ssh"))
        try
            # Not the `ssh` that has the mark as well.
            @test look(tag, "go-other") == Dict(tag => [getpid(slot)], "go-other" => Int[])
        finally
            for proc in (slot, client)
                run(ignorestatus(`pkill -P $(getpid(proc))`))
                kill(proc)
                wait(proc)
            end
        end
        @test look(tag) == Dict(tag => Int[])
    end
    # `ps` is not there, or failed: no answer, which is not the same as no process.
    @test isempty(DistSSHRun._parse_watched_pids("tag go-a\nexit 127\n"))
    @test DistSSHRun._parse_watched_pids("tag go-a\nexit 1\ntag go-b\n12\n34\nexit 0\n") == Dict("go-b" => [12, 34])
end

@testset "a process that is gone while the run waits for it" begin
    _with_tempdir() do d
        fake = joinpath(d, "ssh.jl")
        # Answers from the file `HOST.pids`: no file, no `ps`.
        write(
            fake, """
            pids = joinpath($(repr(d)), ARGS[1] * ".pids")
            for m in eachmatch(r"tag (go-\\w+)", join(ARGS, ' '))
                println("tag ", m[1])
                isfile(pids) ? print(read(pids, String), "exit 0\\n") : println("exit 127")
            end
            """
        )
        settings = (DistSSHRun._HOST_WATCH_FIRST_S, DistSSHRun._HOST_WATCH_EVERY_S, DistSSHRun._HOST_WATCH_AGAIN_S)
        before = getindex.(settings)
        # The run waits for the workers 11 and 12 on "one", and ends when it has given one up.
        function attempt(change!; seconds)
            lost = Int[]
            process(pid) = DistSSHRun._WatchedProcess(
                "one", "Worker $pid", "go-x", pid, () -> !(pid in lost), () -> push!(lost, pid),
            )
            said, _ = _capture_stderr() do
                DistSSHRun._with_host_watch(["one"]; watched = () -> DistSSHRun._WatchedProcess[process(11), process(12)]) do
                    change!()
                    timedwait(() -> !isempty(lost), seconds)
                end
            end
            return lost, said
        end
        pids(text) = write(joinpath(d, "one.pids"), text)
        try
            setindex!.(settings, (0.1, 0.5, 0.1))
            withenv("DISTSSH_TEST" => "1", "DISTSSH_TEST_SSH" => fake) do
                pids("11\n12\n")
                lost, said = attempt(; seconds = 60) do
                    sleep(6)
                    pids("11\n")
                end
                @test lost == [12]
                @test count("Worker 12 on one is gone, but its connection is still open", said) == 1
                @test !occursin("Worker 11", said)

                # Never seen: the search may not work there. The run goes on.
                pids("11\n")
                lost, said = attempt(() -> nothing; seconds = 8)
                @test isempty(lost)
                @test count("Cannot tell whether Worker 12 on one still runs", said) == 1

                rm(joinpath(d, "one.pids"))
                lost, said = attempt(() -> nothing; seconds = 8)
                @test isempty(lost)
                @test count("Cannot tell whether", said) == 1
            end
        finally
            setindex!.(settings, before)
        end
    end
end
