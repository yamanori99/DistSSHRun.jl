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
                @test isempty(DistSSHRun._hosts_not_answering(["one", "two"]))
                write(down("two"), "")
                @test DistSSHRun._hosts_not_answering(["one", "two"]) == ["two"]
                said, value = _capture_stdio() do _, _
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
