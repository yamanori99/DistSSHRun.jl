using Test
using Distributed

# Oracle: worker lifecycle helpers in core/drive/workers.jl (DistSSHRun module).
# Do not `include` the runtime sources from this file: JetLS follows top-level
# `include()` from `test/runtests.jl` and would type-check production
# `workers.jl` inside a test module.

const _EMPTY_DRIVE_HOSTS = Tuple{String, Union{Int, Nothing}}[]

@testset "drive workers lifecycle" begin
    _with_tempdir() do tmp
        _write_host_project!(tmp, "DriveWorkersLife")

        @testset "setup_cli_host_token child token" begin
            host_name = "worker-host"
            hint = "hint: julia --project=. -m DistSSHKit setup instantiate $(DistSSHRun.setup_cli_host_token(host_name))"
            @test occursin("worker-host", hint)
        end

        @testset "assert_workers_joined! fails on lone master" begin
            @test nprocs() == 1
            err = try
                DistSSHRun.assert_workers_joined!()
                nothing
            catch e
                e
            end
            @test err isa ErrorException
            @test err.msg == DistSSHRun._NO_WORKERS_JOINED
        end

        @testset "register_worker_cleanup! lone master is a no-op" begin
            @test nprocs() == 1
            @test workers() == [1]
            cleanup = DistSSHRun.register_worker_cleanup!()
            # Must not rmprocs([1]) / warn "process 1 not removed".
            @test cleanup() === nothing
            @test nprocs() == 1
            @test workers() == [1]
            @test cleanup() === nothing
        end

        # A helper thread that runs the handler of Ctrl-C can crash.
        @testset "Ctrl-C stays off the pool of libuv (#592)" begin
            for size in ("4", "32")
                proc, out = _run_subprocess(
                    setenv(
                        `$(_julia_exe()) --startup-file=no --project=$(_kit_root()) $(_fixture("pool_sigint_child.jl"))`,
                        _child_julia_env(Dict("UV_THREADPOOL_SIZE" => size)),
                    ),
                )
                @test success(proc)
                @test occursin("threads $(size) blocked $(size)", out)
            end
        end

        # Where a signal can land, and what comes after it in `cancel!`. With `CANCEL_TOKEN`,
        # Julia has its own handler.
        isdefined(Base, :CANCEL_TOKEN) || @testset "the handler of Ctrl-C does not wait for Julia" begin
            for (fixture, said) in (
                    "sigint_gc_child.jl" => "InterruptException",
                    "sigint_then_term_child.jl" => "InterruptException\natexit ran",
                )
                cmd = setenv(
                    `$(_julia_exe()) --startup-file=no --project=$(_kit_root()) $(_fixture(fixture))`,
                    _child_julia_env(Dict{String, String}()),
                )
                out = IOBuffer()
                proc = run(pipeline(ignorestatus(cmd); stdout = out, stderr = devnull); wait = false)
                ended = timedwait(() -> process_exited(proc), 120.0; pollint = 0.1)
                ended === :ok || kill(proc, Base.SIGKILL)
                wait(proc)
                @test ended === :ok
                @test occursin(said, String(take!(out)))
            end
        end

        @testset "_interrupt_drive_workers! (#371)" begin
            @test nprocs() == 1
            @test DistSSHRun._interrupt_drive_workers!() === nothing
            addprocs(1; topology = :master_worker)
            added = workers()
            DistSSHRun._register_drive_host_worker_ids!(
                DistSSHRun.PARENT_HOST_NAME,
                collect(added)
            )
            seen = Int[]
            prev = DistSSHRun.INTERRUPT_DRIVE_WORKERS[]
            DistSSHRun.INTERRUPT_DRIVE_WORKERS[] = pids -> append!(seen, pids)
            try
                @test DistSSHRun._interrupt_drive_workers!() === nothing
                @test seen == added
                @test workers() == added
            finally
                DistSSHRun.INTERRUPT_DRIVE_WORKERS[] = prev
                DistSSHRun._clear_drive_host_worker_ids!()
                for w in added
                    w in workers() && rmprocs(w; waitfor = 2.0)
                end
            end
            @test nprocs() == 1
        end

        # With `CANCEL_TOKEN`, Julia has its own way.
        isdefined(Base, :CANCEL_TOKEN) || @testset "Ctrl-C reaches an item that waits" begin
            waits, computes = addprocs(2; topology = :master_worker)
            _with_tempdir() do dir
                item(name, body) = quote
                    try
                        write($(joinpath(dir, name)), "started")
                        $body
                    catch e
                        # A state that takes a moment to save.
                        sleep(0.5)
                        write($(joinpath(dir, name)), string(typeof(e)))
                    end
                    nothing
                end
                said(name) = isfile(joinpath(dir, name)) ? read(joinpath(dir, name), String) : ""
                try
                    # A call that waits (`remotecall`) and one inside `pmap` (`remotecall_fetch`).
                    remote_do(Core.eval, waits, Main, item("sleep", :(sleep(100))))
                    # Julia does not end the program of an interrupted `run`, so the item does.
                    program = quote
                        proc = run(`sleep 100`; wait = false)
                        try
                            wait(proc)
                        finally
                            kill(proc)
                        end
                    end
                    remotecall(Core.eval, waits, Main, item("program", program))
                    fetched = @async remotecall_fetch(Core.eval, waits, Main, item("fetch", :(sleep(100))))
                    # `GC.safepoint` is where SIGINT arrives, and nothing here lets another task run.
                    remotecall(
                        Core.eval, computes, Main,
                        item(
                            "compute", :(
                                let t = time_ns()
                                    while time_ns() - t < 100 * 10^9
                                        GC.safepoint()
                                    end
                                end
                            )
                        ),
                    )
                    names = ("sleep", "program", "fetch", "compute")
                    @test timedwait(() -> all(n -> said(n) == "started", names), 60.0; pollint = 0.05) === :ok
                    sleep(0.5)
                    asked = DistSSHRun._interrupt_waiting_items([waits, computes])
                    @test asked.signal == [computes]
                    @test timedwait(() -> all(istaskdone, asked.calls), 60.0; pollint = 0.05) === :ok
                    @test fetch(only(asked.calls)) == 3
                    @test timedwait(() -> istaskdone(fetched), 10.0; pollint = 0.05) === :ok
                    @test timedwait(5.0; pollint = 0.05) do
                        return all(n -> said(n) == "InterruptException", names[1:3])
                    end === :ok
                    @test said("compute") == "started"
                    # The question is still there when SIGINT ends the loop. It comes too late.
                    interrupt([computes])
                    @test timedwait(() -> said("compute") == "InterruptException", 10.0; pollint = 0.05) === :ok
                    @test issubset([waits, computes], workers())
                finally
                    rmprocs(waits, computes; waitfor = 10)
                end
            end
        end

        @testset "foreign worker survives owned worker teardown" begin
            addprocs(1; topology = :master_worker)
            foreign = workers()[end]
            before = Set(workers())
            addprocs(1; topology = :master_worker)
            owned = Int[w for w in workers() if w ∉ before]
            DistSSHRun._register_drive_host_worker_ids!(DistSSHRun.PARENT_HOST_NAME, owned)
            DistSSHRun.RUNNER_WORKER_PROJECT_DIRS[owned[1]] = tmp
            try
                cleanup = DistSSHRun.register_worker_cleanup!()
                cleanup()
                @test foreign in workers()
                @test !(owned[1] in workers())
            finally
                DistSSHRun._clear_drive_host_worker_ids!()
                empty!(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
                for w in setdiff(workers(), [1])
                    rmprocs(w; waitfor = 2.0)
                end
            end
        end

        @testset "_rmprocs_added_since removes join before host registration" begin
            for w in setdiff(workers(), [1])
                rmprocs(w; waitfor = 2.0)
            end
            before = Set(workers())
            addprocs(1; topology = :master_worker)
            joined = Int[w for w in workers() if w ∉ before]
            @test length(joined) == 1
            try
                error("rollback after join")
            catch
                DistSSHRun._rmprocs_added_since(before)
            end
            @test joined[1] ∉ workers()
            @test nprocs() == 1
        end

        @testset "sync_driver_to_workers! skips foreign worker" begin
            for w in setdiff(workers(), [1])
                rmprocs(w; waitfor = 2.0)
            end
            DistSSHRun._clear_drive_host_worker_ids!()
            empty!(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
            empty!(DistSSHRun.RUNNER_WORKER_SCRIPT_PATHS)
            addprocs(1; topology = :master_worker)
            foreign = workers()[end]
            before = Set(workers())
            addprocs(1; topology = :master_worker)
            owned = Int[w for w in workers() if w ∉ before]
            write(
                joinpath(tmp, "Project.toml"),
                """
                uuid = "cccccccc-dddd-eeee-ffff-111111111111"
                version = "0.0.1"
                """
            )
            script = joinpath(tmp, "sync_job.jl")
            write(script, "global _distssh_sync_hit = true\n")
            DistSSHRun._register_drive_host_worker_ids!(DistSSHRun.PARENT_HOST_NAME, owned)
            DistSSHRun.RUNNER_WORKER_PROJECT_DIRS[owned[1]] = tmp
            DistSSHRun.RUNNER_WORKER_SCRIPT_PATHS[owned[1]] = script
            @test foreign in workers()
            @test owned[1] in workers()
            try
                redirect_stdout(devnull) do
                    DistSSHRun.init_drive_workers!(tmp, nothing, tmp)
                    DistSSHRun.sync_driver_to_workers!(script; worker_include = true)
                end
                @test !remotecall_fetch(
                    Core.eval, foreign, Main, :(isdefined(Main, :_distssh_sync_hit))
                )
                @test remotecall_fetch(
                    Core.eval,
                    owned[1],
                    Main,
                    :(isdefined(Main, :_distssh_sync_hit) && Main._distssh_sync_hit),
                )
            finally
                DistSSHRun._clear_drive_host_worker_ids!()
                empty!(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
                empty!(DistSSHRun.RUNNER_WORKER_SCRIPT_PATHS)
                for w in setdiff(workers(), [1])
                    w in workers() && rmprocs(w; waitfor = 2.0)
                end
            end
        end

        @testset "heartbeat install uses owned workers only" begin
            for w in setdiff(workers(), [1])
                rmprocs(w; waitfor = 2.0)
            end
            DistSSHRun._clear_drive_host_worker_ids!()
            empty!(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
            addprocs(1; topology = :master_worker)
            foreign = workers()[end]
            before = Set(workers())
            addprocs(1; topology = :master_worker)
            owned = Int[w for w in workers() if w ∉ before]
            DistSSHRun._register_drive_host_worker_ids!(DistSSHRun.PARENT_HOST_NAME, owned)
            DistSSHRun.RUNNER_WORKER_PROJECT_DIRS[owned[1]] = tmp
            try
                DistSSHRun.install_and_start_heartbeat!(
                    DistSSHRun._live_owned_worker_ids();
                    interval = 5.0,
                    deadline = 120.0
                )
                @test remotecall_fetch(
                    Core.eval, foreign, Main, :(isdefined(Main, :DistSSHHeartbeat))
                ) == false
                @test remotecall_fetch(
                    Core.eval, owned[1], Main, :(isdefined(Main, :DistSSHHeartbeat))
                ) == true
            finally
                DistSSHRun.stop_heartbeat_on_workers!(DistSSHRun._live_owned_worker_ids())
                DistSSHRun._clear_drive_host_worker_ids!()
                empty!(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
                for w in setdiff(workers(), [1])
                    w in workers() && rmprocs(w; waitfor = 2.0)
                end
            end
        end

        @testset "foreign worker survives drive interrupt hook" begin
            for w in setdiff(workers(), [1])
                rmprocs(w; waitfor = 2.0)
            end
            DistSSHRun._clear_drive_host_worker_ids!()
            addprocs(1; topology = :master_worker)
            foreign = workers()[end]
            before = Set(workers())
            addprocs(1; topology = :master_worker)
            owned = Int[w for w in workers() if w ∉ before]
            DistSSHRun._register_drive_host_worker_ids!(DistSSHRun.PARENT_HOST_NAME, owned)
            seen = Int[]
            prev = DistSSHRun.INTERRUPT_DRIVE_WORKERS[]
            DistSSHRun.INTERRUPT_DRIVE_WORKERS[] = pids -> append!(seen, pids)
            try
                DistSSHRun._interrupt_drive_workers!()
                @test seen == owned
                @test foreign in workers()
            finally
                DistSSHRun.INTERRUPT_DRIVE_WORKERS[] = prev
                DistSSHRun._clear_drive_host_worker_ids!()
                for w in setdiff(workers(), [1])
                    rmprocs(w; waitfor = 2.0)
                end
            end
        end

        @testset "_group_interrupt_targets" begin
            rows = [
                (1, :local),
                (2, :local),
                (3, ("dev@child-1", 40)),
                (4, ("dev@child-1", 41)),
                (5, ("child-2:2222", 7)),
                (6, nothing),
            ]
            g = DistSSHRun._group_interrupt_targets(rows)
            @test g.local_pids == [1, 2]
            @test g.fallback == [6]
            @test g.ssh["dev@child-1"] == [40, 41]
            @test g.ssh["child-2:2222"] == [7]
            @test DistSSHRun._group_interrupt_targets(Tuple{Int, Any}[]).local_pids == Int[]
        end

        @testset "WorkerConfig.ospid is the julia pid" begin
            addprocs(1; topology = :master_worker)
            added = workers()
            try
                wpid = added[end]
                wrk = Distributed.map_pid_wrkr[wpid]
                @test wrk isa Distributed.Worker
                if wrk isa Distributed.Worker
                    # Same field `kill -INT` reads. `JoinCompleteMsg` sends `getpid()`.
                    @test wrk.config.ospid == remotecall_fetch(getpid, wpid)
                    @test wrk.config.ospid != getpid()
                end
            finally
                for w in added
                    w in workers() && rmprocs(w; waitfor = 2.0)
                end
            end
        end

        @testset "second SIGINT kill list is pid-scoped" begin
            Sys.isunix() || begin
                @test_skip "local worker SIGKILL list needs Unix"
            end
            before = Set(workers())
            addprocs(1; topology = :master_worker)
            owned = Int[w for w in workers() if w ∉ before]
            DistSSHRun._register_drive_host_worker_ids!(DistSSHRun.PARENT_HOST_NAME, owned)
            DistSSHRun.RUNNER_WORKER_PROJECT_DIRS[owned[1]] = tmp
            other = run(Cmd(`sleep 300`), wait = false)
            try
                DistSSHRun._arm_second_sigint!()
                try
                    DistSSHRun._kill_second_sigint_local_workers!()
                    stopped = timedwait(() -> !(owned[1] in workers()), 5.0; pollint = 0.05)
                    @test stopped === :ok
                    @test process_running(other)
                finally
                    DistSSHRun._disarm_second_sigint!()
                end
            finally
                DistSSHRun._clear_drive_host_worker_ids!()
                delete!(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS, owned[1])
                process_running(other) && kill(other, Base.SIGKILL)
                wait(other)
                for w in setdiff(workers(), [1])
                    w in workers() && rmprocs(w; waitfor = 2.0)
                end
            end
        end

        @testset "_interrupt_kill_shell names those pids" begin
            @test DistSSHRun._interrupt_kill_shell([4242, 4243]) == "kill -INT 4242 4243 || true"
            @test !occursin("pkill", DistSSHRun._interrupt_kill_shell([7]))
        end

        @testset "kill -INT ssh options and deadline" begin
            @test DistSSHRun._INTERRUPT_SSH_PHASE_S ==
                Float64(DistSSHRun.DistSSHBase._SSH_CONNECT_TIMEOUT_S)
            @test DistSSHRun._SSH_PHASE_CONCURRENCY == 8
            withenv("DISTSSH_SSH_OPTS" => nothing) do
                cmd = DistSSHRun._ssh_phase_cmd("child.example", "kill -INT 4242 || true")
                argv = collect(cmd)
                i5 = findfirst(==("ServerAliveInterval=5"), argv)
                i60 = findfirst(==("ServerAliveInterval=60"), argv)
                @test i5 !== nothing && i60 !== nothing && i5 < i60
                @test "ServerAliveCountMax=1" in argv
                @test "BatchMode=yes" in argv
                @test "ConnectTimeout=$(DistSSHRun.DistSSHBase._SSH_CONNECT_TIMEOUT_S)" in argv
                @test any(arg -> occursin("kill -INT 4242", arg), argv)
            end
            cmds = Cmd[`sleep 30`, `sleep 30`, `sleep 30`]
            runs = DistSSHRun._CmdRun[]
            t0 = time()
            try
                runs = DistSSHRun._run_cmds_bounded!(cmds, 0.4)
                @test time() - t0 < 8
                for run in runs
                    proc = run.proc
                    @test proc isa Base.Process
                    if proc isa Base.Process
                        @test !process_running(proc)
                    end
                end
            finally
                for run in runs
                    proc = run.proc
                    if proc isa Base.Process && process_running(proc)
                        kill(proc, Base.SIGKILL)
                    end
                end
            end
            # A concurrency cap of 1 must not run the queued sleeps after the deadline.
            queued = DistSSHRun._CmdRun[]
            t1 = time()
            try
                queued = DistSSHRun._run_cmds_bounded!(cmds, 0.4; ntasks = 1)
                @test time() - t1 < 8
                for run in queued
                    proc = run.proc
                    if proc isa Base.Process
                        @test !process_running(proc)
                    end
                end
            finally
                for run in queued
                    proc = run.proc
                    if proc isa Base.Process && process_running(proc)
                        kill(proc, Base.SIGKILL)
                    end
                end
            end
        end

        @testset "interrupt SSH phase batch and worker endpoint fallback" begin
            @test DistSSHRun.DistSSHBase.placement_ssh_endpoint_from_worker_host("::1") === nothing
            @test DistSSHRun.DistSSHBase.placement_ssh_endpoint_from_worker_host(
                "user@::1",
            ) === nothing
            withenv("DISTSSH_SSH_OPTS" => nothing) do
                cmd = DistSSHRun._ssh_phase_cmd("alice@lab:2222", "kill -INT 1 || true")
                @test "-p" in cmd.exec
                @test "2222" in cmd.exec
            end
            withenv(
                "DISTSSH_TEST" => nothing,
                "DISTSSH_TEST_SSH" => nothing,
            ) do
                results = DistSSHRun._run_ssh_hosts!(
                    Pair{String, String}[
                        "::1" => "true",
                        "alice@lab" => "true",
                    ],
                    0.1,
                )
                @test length(results) == 2
                @test results[1].errkind == :tool
                @test results[1].proc === nothing
                @test results[2].proc !== nothing
            end
        end

        @testset "_interrupt_endpoint local worker" begin
            addprocs(1; topology = :master_worker)
            added = workers()
            try
                @test DistSSHRun._interrupt_endpoint(added[1]) === :local
                @test DistSSHRun._interrupt_endpoint(1) === nothing
            finally
                for w in added
                    w in workers() && rmprocs(w; waitfor = 2.0)
                end
            end
        end

        @testset "register_worker_cleanup! removes added workers" begin
            addprocs(2; topology = :master_worker)
            added = workers()
            @test length(added) == 2
            DistSSHRun._register_drive_host_worker_ids!(
                DistSSHRun.PARENT_HOST_NAME,
                collect(added)
            )
            try
                cleanup = DistSSHRun.register_worker_cleanup!()
                cleanup()
                @test nprocs() == 1
                @test workers() == [1]
                @test cleanup() === nothing
            finally
                DistSSHRun._clear_drive_host_worker_ids!()
                for w in added
                    w in workers() && rmprocs(w; waitfor = 2.0)
                end
            end
        end

        @testset "register_worker_cleanup! guard trips before later workers" begin
            addprocs(1; topology = :master_worker)
            pre = workers()[end]
            DistSSHRun._register_drive_host_worker_ids!(DistSSHRun.PARENT_HOST_NAME, [pre])
            try
                cleanup = DistSSHRun.register_worker_cleanup!()
                cleanup()
                @test pre ∉ workers()
                addprocs(1; topology = :master_worker)
                other = workers()[end]
                try
                    cleanup()
                    @test other in workers()
                finally
                    other in workers() && rmprocs(other; waitfor = 2.0)
                end
            finally
                DistSSHRun._clear_drive_host_worker_ids!()
                pre in workers() && rmprocs(pre; waitfor = 2.0)
            end
        end

        @testset "init_drive_workers! fallback activate skips removed probe failures" begin
            _with_tempdir() do proj
                write(
                    joinpath(proj, "Project.toml"),
                    """
                    uuid = "dddddddd-eeee-ffff-1111-222222222222"
                    version = "0.0.1"
                    """
                )
                for w in setdiff(workers(), [1])
                    rmprocs(w; waitfor = 2.0)
                end
                addprocs(2; topology = :master_worker)
                ws = sort!(Int[w for w in workers()])
                @test length(ws) == 2
                DistSSHRun._register_drive_host_worker_ids!(DistSSHRun.PARENT_HOST_NAME, ws)
                for w in ws
                    DistSSHRun.RUNNER_WORKER_PROJECT_DIRS[w] = proj
                end
                dead = ws[1]
                alive = ws[2]
                wrk = Distributed.map_pid_wrkr[dead]
                ospid = wrk isa Distributed.Worker ? wrk.config.ospid : nothing
                ospid isa Integer && ospid > 0 &&
                    ccall(:kill, Cint, (Cint, Cint), Cint(ospid), Cint(9)) == 0
                sleep(0.5)
                try
                    redirect_stdout(devnull) do
                        DistSSHRun.init_drive_workers!(proj, nothing, proj)
                    end
                    @test alive in workers()
                    @test dead ∉ workers()
                finally
                    DistSSHRun._clear_drive_host_worker_ids!()
                    empty!(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
                    for w in setdiff(workers(), [1])
                        w in workers() && rmprocs(w; waitfor = 2.0)
                    end
                end
            end
        end

        @testset "launch ownership uses addprocs return not workers diff" begin
            for w in setdiff(workers(), [1])
                rmprocs(w; waitfor = 2.0)
            end
            empty!(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
            baseline = Set(workers())
            concurrent = addprocs(1; topology = :master_worker)
            foreign = first(concurrent)
            ours = addprocs(1; topology = :master_worker)
            joined = Int[Int(w) for w in ours]
            DistSSHRun._mark_workers_launched!(joined, tmp)
            wrong = Int[w for w in workers() if w ∉ baseline]
            @test foreign in wrong
            @test length(wrong) >= 2
            @test !(foreign in keys(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS))
            @test only(joined) in keys(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
            DistSSHRun._mark_workers_launched!(wrong, tmp)
            @test foreign in keys(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
            empty!(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
            DistSSHRun._mark_workers_launched!(joined, tmp)
            @test !(foreign in keys(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS))
            @test only(joined) in keys(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
            for w in setdiff(workers(), [1])
                w in workers() && rmprocs(w; waitfor = 2.0)
            end
        end

        @testset "init_drive_workers! skips foreign worker ping teardown" begin
            _with_tempdir() do proj
                write(
                    joinpath(proj, "Project.toml"),
                    """
                    name = "OwnTear"
                    uuid = "bbbbbbbb-cccc-dddd-eeee-ffffffffffff"
                    version = "0.0.1"
                    """
                )
                addprocs(1; topology = :master_worker)
                foreign = workers()[end]
                before = Set(workers())
                addprocs(1; topology = :master_worker)
                owned = Int[w for w in workers() if w ∉ before]
                DistSSHRun._register_drive_host_worker_ids!(DistSSHRun.PARENT_HOST_NAME, owned)
                DistSSHRun.RUNNER_WORKER_PROJECT_DIRS[owned[1]] = proj
                wrk = Distributed.map_pid_wrkr[owned[1]]
                ospid = wrk isa Distributed.Worker ? wrk.config.ospid : nothing
                if ospid isa Integer && ospid > 0
                    @test ccall(:kill, Cint, (Cint, Cint), Cint(ospid), Cint(9)) == 0
                    sleep(0.5)
                end
                try
                    redirect_stdout(devnull) do
                        DistSSHRun.init_drive_workers!(proj, nothing, proj)
                    end
                    @test foreign in workers()
                catch e
                    @test e isa ErrorException
                    @test occursin("No workers responding", sprint(showerror, e))
                    @test foreign in workers()
                finally
                    DistSSHRun._clear_drive_host_worker_ids!()
                    empty!(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS)
                    for w in setdiff(workers(), [1])
                        w in workers() && rmprocs(w; waitfor = 2.0)
                    end
                end
            end
        end

        @testset "a launch ends its own workers and those of dead launches" begin
            # `ssh HOST CMD` logs both and answers like `pkill` without a match.
            # The host `gone` does not answer.
            bindir = mkpath(joinpath(tmp, "bin-launch"))
            log = joinpath(tmp, "ssh-launch.log")
            write(
                joinpath(bindir, "ssh"),
                """
                #!/bin/sh
                for a in "\$@"; do
                  case "\$a" in lab|gone) host=\$a ;; esac
                  last=\$a
                done
                printf '%s %s\\n' "\$host" "\$(printf %s "\$last" | tr '\\n' ' ')" >> '$log'
                [ "\$host" = gone ] && exit 255
                exit 1
                """,
            )
            chmod(joinpath(bindir, "ssh"), 0o755)
            proj = mkpath(joinpath(tmp, "launch-proj"))
            launches = joinpath(proj, ".distssh", "launches")
            killed(host, tag) = isfile(log) &&
                any(l -> startswith(l, host * " ") && occursin(tag, l) && occursin("pkill", l), readlines(log))
            # A launch whose controller is gone: its record without a live lock.
            function dead_launch!(tag, host)
                dir = mkpath(joinpath(launches, tag))
                write(joinpath(dir, "hosts"), host * "\n")
                return dir
            end
            withenv(
                "PATH" => string(bindir, ":", ENV["PATH"]),
                "DISTSSH_SKIP_GLOBAL_WORKER_PKILL" => nothing,
                "DISTSSH_JOB_ID" => "shared-id",
            ) do
                # A running launch is left alone, and its tag is on the workers.
                live = DistSSHRun._begin_drive_launch!(proj, ["lab", "lab"])
                @test live.hosts == ["lab"]
                @test occursin(live.tag, something(DistSSHRun.worker_mark_eval_arg(), ""))
                _capture_stdio((_, _) -> DistSSHRun.cleanup_stale_workers!(proj))
                @test isdir(live.dir)
                @test !isfile(log)

                # Its end asks every host by the tag, not by the job id, and only once.
                DistSSHRun._end_drive_launch!(live)
                @test killed("lab", live.tag)
                @test !occursin("shared-id", read(log, String))
                @test !isdir(live.dir)
                @test DistSSHRun._DRIVE_LAUNCH_TAG[] == ""
                rm(log)
                DistSSHRun._end_drive_launch!(live)
                @test !isfile(log)

                # A host that does not answer keeps the record for the next `drive`.
                cut = DistSSHRun._begin_drive_launch!(proj, ["lab", "gone"])
                out, _ = _capture_stdio((_, _) -> DistSSHRun._end_drive_launch!(cut))
                @test occursin("gone: no answer", out)
                @test occursin("--job-id $(cut.tag) --hosts gone", out)
                @test !occursin("lab: no answer", out)
                @test isdir(cut.dir)
                rm(cut.dir; recursive = true)

                # The next `drive` ends dead launches. Without an answer the record stays.
                done = dead_launch!("drive-aaaa", "lab")
                open_end = dead_launch!("drive-bbbb", "gone")
                rm(log; force = true)
                withenv("DISTSSH_SKIP_GLOBAL_WORKER_PKILL" => "1") do
                    DistSSHRun.cleanup_stale_workers!(proj)
                end
                @test !isfile(log)
                out, _ = with_kit_verbosity(:verbose) do
                    _capture_stdio((_, _) -> DistSSHRun.cleanup_stale_workers!(proj))
                end
                @test killed("lab", "drive-aaaa")
                @test killed("gone", "drive-bbbb")
                @test !isdir(done)
                @test isdir(open_end)
                @test occursin("gone", out)
                @test occursin("tried again", out)
            end
        end

        @testset "a worker ends with its ssh connection" begin
            # The shell named `sshd` stands for the sshd process of the connection.
            sshd = joinpath(tmp, "sshd")
            symlink("/bin/sh", sshd)
            pidfile = joinpath(tmp, "watched.pid")
            tag = "drive-watchtest"
            # It computes without a yield, so nothing inside Julia could end it.
            code = "write($(repr(pidfile * ".tmp")), string(getpid())); mv($(repr(pidfile * ".tmp")), $(repr(pidfile))); " *
                "x = 0.0; while true; global x += 1; end"
            worker = vcat(
                DistSSHRun.ssh_worker_exename(joinpath(Sys.BINDIR, Base.julia_exename()); launch_tag = tag).exec,
                ["--startup-file=no", something(DistSSHRun.worker_mark_eval_arg(nothing, tag), ""), "-e", code],
            )
            script = join(DistSSHRun.posix_quote.(worker), ' ') * "; true"
            conn = run(pipeline(`$sshd -c $script`; stdin = devnull, stdout = devnull, stderr = devnull); wait = false)
            up(pid) = success(pipeline(`ps -p $pid`; stdout = devnull))
            pid = ""
            try
                @test timedwait(() -> isfile(pidfile), 60.0; pollint = 0.1) === :ok
                pid = read(pidfile, String)
                sleep(2.5)
                @test up(pid)
                kill(conn, Base.SIGKILL)
                @test timedwait(() -> !up(pid), 30.0; pollint = 0.1) === :ok
            finally
                process_running(conn) && kill(conn, Base.SIGKILL)
                isempty(pid) || (up(pid) && run(`kill -9 $pid`))
            end
        end

        @testset "add_drive_workers! errors when nothing joins" begin
            for w in workers()
                w == 1 && continue
                rmprocs(w; waitfor = 2.0)
            end
            script = joinpath(tmp, "job.jl")
            write(script, "")
            err = try
                redirect_stdout(devnull) do
                    DistSSHRun.add_drive_workers!(
                        _EMPTY_DRIVE_HOSTS, 0, nothing, nothing, tmp, script, tmp
                    )
                end
                nothing
            catch e
                e
            end
            @test err isa ErrorException
            @test err.msg == DistSSHRun._NO_WORKERS_JOINED
        end

        @testset "add_drive_workers! adds only local workers when requested" begin
            script = joinpath(tmp, "job.jl")
            write(script, "")
            before = Set(workers())
            successful_hosts, = redirect_stdout(devnull) do
                DistSSHRun.add_drive_workers!(
                    _EMPTY_DRIVE_HOSTS, 2, nothing, nothing, tmp, script, tmp
                )
            end
            added = setdiff(Set(workers()), before)
            try
                @test isempty(successful_hosts)
                @test length(added) == 2
                @test nprocs() > 1
                for w in added
                    @test get(DistSSHRun.RUNNER_WORKER_PROJECT_DIRS, w, nothing) == tmp
                end
            finally
                for w in added
                    w in workers() && rmprocs(w; waitfor = 2.0)
                end
            end
        end
    end
end

@testset "drive heartbeat" begin
    @testset "resolve_drive_heartbeat_policy" begin
        empty_env = DistSSHRun.ProcessEnv(Dict{String, String}())
        cfg = DistSSHRun.resolve_drive_heartbeat_policy(
            env = empty_env,
            self_exit = false
        )
        @test !cfg.self_exit
        @test cfg.interval == 30.0
        @test cfg.deadline === nothing
        cfg = DistSSHRun.resolve_drive_heartbeat_policy(
            env = DistSSHRun.ProcessEnv(
                Dict(
                    "DISTSSH_HEARTBEAT_INTERVAL_SEC" => "2",
                    "DISTSSH_HEARTBEAT_DEADLINE_SEC" => "9"
                )
            ),
            self_exit = true
        )
        @test cfg.self_exit
        @test cfg.interval == 2.0
        @test cfg.deadline == 9.0
        @test_throws ArgumentError DistSSHRun.resolve_drive_heartbeat_policy(
            env = empty_env,
            self_exit = true
        )
        @test_throws ArgumentError DistSSHRun.resolve_drive_heartbeat_policy(
            env = DistSSHRun.ProcessEnv(Dict("DISTSSH_UNSAFE_MASTER_SILENCE_EXIT" => "1"))
        )
        pol = DistSSHRun.resolve_drive_heartbeat_policy(
            env = DistSSHRun.ProcessEnv(
                Dict(
                    "DISTSSH_UNSAFE_MASTER_SILENCE_EXIT" => "1",
                    "DISTSSH_HEARTBEAT_DEADLINE_SEC" => "7"
                )
            )
        )
        @test pol.self_exit
        @test pol.deadline == 7.0
    end

    @testset "_master_alive" begin
        @test DistSSHRun.DistSSHHeartbeat._master_alive(0.0, 10.0, 10.0)
        @test DistSSHRun.DistSSHHeartbeat._master_alive(0.0, 10.0, 9.9)
        @test !DistSSHRun.DistSSHHeartbeat._master_alive(0.0, 10.0, 10.1)
    end

    function _wait_flag(flag::Ref{Bool}; timeout::Float64 = 2.0)
        t0 = time()
        while !flag[] && (time() - t0) < timeout
            sleep(0.02)
        end
        return flag[]
    end

    function _wait_ref_gt(ref::Ref{Int}, threshold::Int; timeout::Float64 = 5.0)
        t0 = time()
        while ref[] <= threshold && (time() - t0) < timeout
            sleep(0.02)
        end
        return ref[] > threshold
    end

    @testset "_run_heartbeat! silent stall trips on_dead" begin
        stop = Ref(false)
        dead = Ref(false)
        ch = Channel{Nothing}(0)
        hb = DistSSHRun.DistSSHHeartbeat._run_heartbeat!(
            stop, 0.05, 0.12;
            ping = () -> take!(ch),
            on_dead = () -> (dead[] = true)
        )
        try
            @test _wait_flag(dead)
            @test istaskstarted(hb.prober)
            @test istaskstarted(hb.watchdog)
        finally
            stop[] = true
            close(ch)
        end
    end

    @testset "_run_heartbeat! live ping does not trip" begin
        stop = Ref(false)
        dead = Ref(false)
        DistSSHRun.DistSSHHeartbeat._run_heartbeat!(
            stop, 0.05, 1.0;
            ping = () -> true,
            on_dead = () -> (dead[] = true)
        )
        try
            sleep(1.5)
            @test !dead[]
        finally
            stop[] = true
        end
    end

    @testset "_run_heartbeat! blip then recover" begin
        stop = Ref(false)
        dead = Ref(false)
        n = Ref(0)
        DistSSHRun.DistSSHHeartbeat._run_heartbeat!(
            stop, 0.04, 0.35;
            ping = () -> (n[] += 1; n[] <= 2 && error("blip"); true),
            on_dead = () -> (dead[] = true)
        )
        try
            @test _wait_ref_gt(n, 2)
            @test !dead[]
        finally
            stop[] = true
        end
    end

    @testset "_run_heartbeat! stop ends both tasks" begin
        stop = Ref(false)
        hb = DistSSHRun.DistSSHHeartbeat._run_heartbeat!(
            stop, 0.03, 10.0;
            ping = () -> true,
            on_dead = () -> error("should not die")
        )
        stop[] = true
        wait(hb.prober)
        wait(hb.watchdog)
        @test istaskdone(hb.prober)
        @test istaskdone(hb.watchdog)
    end

    @testset "_run_heartbeat! stall while master is healthy" begin
        stop = Ref(false)
        dead = Ref(false)
        DistSSHRun.DistSSHHeartbeat._run_heartbeat!(
            stop, 0.2, 0.8;
            ping = () -> true,
            on_dead = () -> (dead[] = true)
        )
        try
            sleep(0.3)
            t_end = time() + 1.6
            while time() < t_end
            end
            sleep(0.5)
            @test !dead[]
        finally
            stop[] = true
        end
    end

    @testset "publish defs skip top-level work on workers" begin
        _with_tempdir() do tmp
            p = joinpath(tmp, "plain.jl")
            write(
                p, """
                function work(x)
                    return x * x
                end
                xs = 1:8
                println("SHOULD_NOT_PUBLISH")
                """
            )
            src = DistSSHRun._drive_publish_source(p)
            @test occursin("function work", src)
            @test !occursin("SHOULD_NOT_PUBLISH", src)
            addprocs(1; topology = :master_worker)
            w = workers()[end]
            try
                remotecall_fetch(
                    Core.eval,
                    w,
                    Main,
                    :(include_string(Main, $(QuoteNode(src))); nothing),
                )
                @test remotecall_fetch(
                    Core.eval,
                    w,
                    Main,
                    :(isdefined(Main, :work) && Base.invokelatest(getfield(Main, :work), 3) == 9),
                )
            finally
                w in workers() && rmprocs(w; waitfor = 2.0)
            end
        end
    end

    @testset "sync_driver_to_workers! warns and skips guarded include (#380)" begin
        _with_tempdir() do tmp
            lib = joinpath(tmp, "lib.jl")
            write(lib, "other_loaded() = true\n")
            g = joinpath(tmp, "guarded.jl")
            write(
                g, """
                using Distributed
                function work(x)
                    return x * x
                end
                isdefined(Main, :other_loaded) || include(joinpath(@__DIR__, "lib.jl"))
                """
            )
            addprocs(1; topology = :master_worker)
            w = workers()[end]
            try
                DistSSHRun._register_drive_host_worker_ids!(DistSSHRun.PARENT_HOST_NAME, [w])
                DistSSHRun.RUNNER_WORKER_PROJECT_DIRS[w] = tmp
                DistSSHRun.RUNNER_WORKER_SCRIPT_PATHS[w] = g
                DistSSHRun._drive_include_workers(DistSSHRun._DRIVE_WORKER_BOOTSTRAP)
                out, _ = _capture_stdio() do _, _
                    DistSSHRun.sync_driver_to_workers!(g)
                end
                @test occursin("is not published", out)
                @test occursin("--worker-include", out)
                @test remotecall_fetch(
                    Core.eval,
                    w,
                    Main,
                    :(isdefined(Main, :work) && Base.invokelatest(getfield(Main, :work), 3) == 9),
                )
                # The guarded include never reached the worker.
                @test !remotecall_fetch(
                    Core.eval, w, Main, :(isdefined(Main, :other_loaded))
                )
            finally
                w in workers() && rmprocs(w; waitfor = 2.0)
            end
        end
    end
end
