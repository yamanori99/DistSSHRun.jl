using Test

# Detached `drive` plus `cancel!`. Child Julia, so this is integration.

@testset "cancel! interrupt_grace" begin
    function wait_file(path, seconds)
        t0 = time()
        while !isfile(path) && (time() - t0) < seconds
            sleep(0.05)
        end
        return isfile(path)
    end
    function catch_script(ready, mark)
        return """
        # macOS keeps SIGINT pending across a blocking wait. DistSSHRun's
        # 1.13 handler wakes through libuv (`sleep`). A `GC.safepoint` spin
        # does not observe that wake. With `Base.CANCEL_TOKEN`, `CancellationRequest`
        # from `sleep`. The worker test below uses the same wait.
        function _interrupt_seen(e)
            DistSSHRun.DistSSHBase.is_sigint(e) && return true
            e isa CapturedException && return _interrupt_seen(e.ex)
            e isa RemoteException && return _interrupt_seen(e.captured.ex)
            e isa TaskFailedException && return _interrupt_seen(e.task.exception)
            return false
        end
        function main()
            # Write `ready` inside the `try`. Julia 1.13 delivers SIGINT at
            # the next safepoint, so a file written before `try` lets
            # `cancel!` land in that gap and this `catch` never runs.
            # DistSSHRun's 1.13 handler wakes through libuv, so the wait
            # must `sleep` (same as the worker test). `GC.safepoint` alone
            # does not observe that wake on macOS.
            try
                write($(repr(ready)), "1")
                t0 = time()
                while time() - t0 < 120
                    GC.safepoint()
                    sleep(0.05)
                end
            catch e
                if _interrupt_seen(e)
                    write($(repr(mark)), "1")
                else
                    rethrow()
                end
            end
            return nothing
        end
        """
    end
    _with_tempdir() do proj
        _write_job_with_distsshrun!(proj)
        script = joinpath(proj, "job.jl")
        ready = joinpath(proj, "ready")
        mark = joinpath(proj, "caught")
        write(script, catch_script(ready, mark))
        _, detached = _capture_detached_env_log() do
            DistSSHRun.execute!(
                :drive,
                script, String[]; head_workers = 1,
                detached = true,
                project = proj,
                quiet = true
            )
        end
        try
            @test wait_file(ready, 90)
            stopped = DistSSHRun.cancel!(detached; interrupt_grace = 5, grace = 2)
            @test isfile(mark)
            @test stopped.stop === :within_grace
        finally
            process_running(detached.process) && DistSSHRun.cancel!(detached; grace = 1)
        end
        rm(ready; force = true)
        rm(mark; force = true)
        _, detached0 = _capture_detached_env_log() do
            DistSSHRun.execute!(
                :drive,
                script, String[]; head_workers = 1,
                detached = true,
                project = proj,
                quiet = true
            )
        end
        try
            @test wait_file(ready, 90)
            skipped = DistSSHRun.cancel!(detached0; interrupt_grace = 0, grace = 2)
            @test !isfile(mark)
            @test skipped.stop === :no_sigint
        finally
            process_running(detached0.process) && DistSSHRun.cancel!(detached0; grace = 1)
        end
    end
end

@testset "cancel! interrupt_grace reaches a drive worker" begin
    # SIGINT reaches the worker `sleep`, so the `catch` runs, and the
    # driver's recorded exit code is 130.
    _with_tempdir() do proj
        _write_job_with_distsshrun!(proj)
        script = joinpath(proj, "job.jl")
        ready = joinpath(proj, "ready")
        caught = joinpath(proj, "worker_caught")
        write(
            script,
            """
            using Distributed
            function main()
                pmap(1:nworkers()) do _
                    try
                        write($(repr(ready)), "1")
                        t0 = time()
                        while time() - t0 < 120
                            GC.safepoint()
                            sleep(0.05)
                        end
                    catch e
                        write($(repr(caught)), "1")
                        rethrow()
                    end
                    return nothing
                end
                return nothing
            end
            """
        )
        _, detached = _capture_detached_env_log() do
            DistSSHRun.execute!(
                :drive,
                script, String[]; head_workers = 1,
                detached = true,
                project = proj,
                quiet = true
            )
        end
        try
            t0 = time()
            while !isfile(ready) && (time() - t0) < 90
                sleep(0.05)
            end
            @test isfile(ready)
            r = DistSSHRun.cancel!(detached; interrupt_grace = 15, grace = 2)
            @test isfile(caught)
            @test r.exit_code == 130
            @test r.stop === :within_grace
        finally
            process_running(detached.process) && DistSSHRun.cancel!(detached; grace = 1)
        end
    end
end
