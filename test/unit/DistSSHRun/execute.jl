using Test

function _must_run_toml(path::AbstractString)::AbstractDict
    raw = DistSSHRun.read_kit_run_toml(path)
    raw isa AbstractDict || error("run.toml missing at $(path)")
    return raw::AbstractDict
end

function _log_kw(record, key)
    for (k, v) in record.kwargs
        k === key && return v
    end
    return nothing
end

function _tagged_go_handshake_rows()
    tag = get(ENV, "DISTSSH_TEST_LEAK_TAG", "")
    isempty(tag) && return DistSSHRun.DistSSHBase.ProcessRow[]
    rows = DistSSHRun.DistSSHBase.processes_with_env("DISTSSH_TEST_LEAK_TAG", tag)
    return filter(row -> occursin("go-handshake.jl", row.command), rows)
end

function _wait_tagged_go_handshake_rows(; timeout::Real = 60.0)
    t0 = time()
    rows = DistSSHRun.DistSSHBase.ProcessRow[]
    while (time() - t0) < timeout
        rows = _tagged_go_handshake_rows()
        isempty(rows) || return rows
        sleep(0.1)
    end
    return rows
end

function _proc_stat_diag(pid::Integer)::String
    if Sys.islinux()
        diag = DistSSHRun._linux_proc_stat_diag(pid)
        diag !== nothing && return diag
    end
    return "kit_pid_alive=$(DistSSHRun.kit_pid_alive(pid))"
end

function _wait_kit_pids_gone!(pids; timeout::Real = 5.0)
    deadline = time() + Float64(timeout)
    while time() < deadline
        alive = [p for p in pids if DistSSHRun.kit_pid_alive(p)]
        isempty(alive) && return
        sleep(0.1)
    end
    alive = [p for p in pids if DistSSHRun.kit_pid_alive(p)]
    for p in alive
        println(stderr, "/proc/$p/stat: ", _proc_stat_diag(p))
    end
    return @test isempty(alive)
end

# Oracle: dispatcher only (plus detached `:go`, which is out-of-process).
# `execute!(:drive, …)` includes a driver into `Main` and lives in
# `integration/drive/execute.jl` (after `api.jl`, which is the first
# in-process `drive!` and owns the warn-overwrite check).

@testset "execute!" begin
    @testset "_detached_julia_project" begin
        _with_tempdir() do proj
            write(joinpath(proj, "Project.toml"), "name = \"NoKitHere\"\n")
            @test !DistSSHRun._project_tree_has_distsshkit(proj)
            err = try
                DistSSHRun._detached_julia_project(proj)
                nothing
            catch e
                e
            end
            @test err isa ArgumentError
            @test occursin("does not list DistSSHKit or DistSSHRun", err.msg)
            write(
                joinpath(proj, "Project.toml"),
                """
                name = "BogusTopLevel"
                DistSSHRun = "not-a-dep"
                """
            )
            @test !DistSSHRun._project_tree_has_distsshkit(proj)
            @test_throws ArgumentError DistSSHRun._detached_julia_project(proj)
            write(
                joinpath(proj, "Project.toml"),
                """
                name = "HasKitDep"
                [deps]
                DistSSHRun = "b568025c-2759-4ef1-8b14-17d00e2cd000"
                """
            )
            @test DistSSHRun._project_tree_has_distsshkit(proj)
            @test DistSSHRun._detached_julia_project(proj) == proj
            @test DistSSHRun._detached_m_package(proj) == "DistSSHRun"
            write(
                joinpath(proj, "Project.toml"),
                """
                name = "HasMetaDep"
                [deps]
                DistSSHKit = "ceec0504-c968-4be5-b215-667cae0e8f81"
                """
            )
            @test DistSSHRun._project_tree_has_distsshkit(proj)
            @test DistSSHRun._detached_julia_project(proj) == proj
            @test DistSSHRun._detached_m_package(proj) == "DistSSHKit"
            write(joinpath(proj, "Project.toml"), "name = \"DistSSHRun\"\n")
            @test DistSSHRun._project_tree_has_distsshkit(proj)
            @test DistSSHRun._detached_julia_project(proj) == proj
            @test DistSSHRun._detached_m_package(proj) == "DistSSHRun"
            write(joinpath(proj, "Project.toml"), "name = \"DistSSHKit\"\n")
            @test DistSSHRun._project_tree_has_distsshkit(proj)
            @test DistSSHRun._detached_julia_project(proj) == proj
            @test DistSSHRun._detached_m_package(proj) == "DistSSHKit"
        end
        _with_tempdir() do proj
            write(joinpath(proj, "Project.toml"), "name = \"QueueOnly\"\n")
            write(
                joinpath(proj, "Manifest.toml"),
                """
                manifest_format = "2.0"
                [deps.DistSSHRun]
                uuid = "b568025c-2759-4ef1-8b14-17d00e2cd000"
                """
            )
            @test !DistSSHRun._project_tree_has_distsshkit(proj)
            @test_throws ArgumentError DistSSHRun._detached_julia_project(proj)
        end
        _with_tempdir() do empty
            @test_throws ArgumentError DistSSHRun._detached_julia_project(empty)
        end
        _with_tempdir() do root
            job = joinpath(root, "job")
            mkpath(job)
            write(joinpath(job, "Project.toml"), "name = \"NoKitHere\"\n")
            @test DistSSHRun._detached_m_package(job) == "DistSSHRun"
            @test_throws ArgumentError DistSSHRun._detached_julia_project(job)
        end
    end

    @testset "_remove_kit_pid_file" begin
        _with_tempdir() do d
            pid_path = joinpath(d, "kit.pid")
            write(pid_path, "4242")
            DistSSHRun._remove_kit_pid_file(99, d, nothing)
            @test read(pid_path, String) == "4242"
            DistSSHRun._remove_kit_pid_file(4242, d, nothing)
            write(pid_path, "4242\nold-start\n")
            DistSSHRun._remove_kit_pid_file(4242, d, nothing)
            @test !isfile(pid_path)
        end
        _with_tempdir() do d
            proc = run(
                pipeline(
                    ignorestatus(`$(Base.julia_cmd()) --startup-file=no -e nothing`);
                    stdout = devnull,
                    stderr = devnull
                );
                wait = false
            )
            wait(proc)
            DistSSHRun._write_detached_kit_pid_file!(proc, d, nothing; run_dir = d)
            @test !isfile(joinpath(d, "kit.pid"))
        end
    end

    @testset "kit_pid_file_running" begin
        _with_tempdir() do d
            @test DistSSHRun.kit_pid_file_running(d) === false
            me = getpid()
            write(joinpath(d, "kit.pid"), string(me, '\n'))
            @test_throws "cannot tell whether process $(me) belongs to this run" DistSSHRun.kit_pid_file_running(d)
            st = DistSSHRun.process_start_key(me)
            if st !== nothing
                write(joinpath(d, "kit.pid"), string(me, '\n', st, '\n'))
                @test DistSSHRun.kit_pid_file_running(d) === true
                write(joinpath(d, "kit.pid"), string(me, '\n', "not-this-start", '\n'))
                @test DistSSHRun.kit_pid_file_running(d) === false
            end
            rec = DistSSHRun._parse_kit_pid_text("7\nboot\n")
            @test rec !== nothing
            @test rec.pid == 7
            @test rec.start == "boot"
        end
    end

    @testset "kit_result_from_dir" begin
        _with_tempdir() do d
            @test DistSSHRun.kit_result_from_dir(d) === nothing
            DistSSHRun._write_kit_result_file(
                DistSSHRun.DistSSHJobResult(
                    false, :drive, d, nothing, "drive", 42
                )
            )
            got = DistSSHRun.kit_result_from_dir(d)
            @test got isa DistSSHRun.DistSSHJobResult
            @test got.ok === false
            @test got.kind === :drive
            @test got.failed_step == "drive"
            @test got.exit_code == 42
            @test got.output_dir == d
            @test got.log_dir === nothing
            @test got.hosts == DistSSHRun.HostRunResult[]
            @test got.stop === nothing
            DistSSHRun._write_kit_result_file(
                DistSSHRun.DistSSHJobResult(
                    false, :drive, d, nothing, "drive", 1,
                    [
                        DistSSHRun.HostRunResult("h1", true),
                        DistSSHRun.HostRunResult("h2", false, ErrorException("boom")),
                    ]
                )
            )
            with_hosts = DistSSHRun.kit_result_from_dir(d)
            @test with_hosts !== nothing
            @test length(with_hosts.hosts) == 2
            @test with_hosts.hosts[1] == DistSSHRun.HostRunResult("h1", true, nothing)
            @test with_hosts.hosts[2].host == "h2"
            @test with_hosts.hosts[2].ok === false
            @test with_hosts.hosts[2].error == "boom"
            @test DistSSHRun.HostRunResult("h2", false, "boom").error == "boom"
            DistSSHRun._write_kit_result_file(
                DistSSHRun.DistSSHJobResult(
                    true, :ride, d, nothing, nothing, 0
                )
            )
            ride_got = DistSSHRun.kit_result_from_dir(d)
            @test ride_got !== nothing
            @test ride_got.kind === :ride
            @test ride_got.ok
            write(joinpath(d, "kit.result"), "not toml {")
            @test DistSSHRun.kit_result_from_dir(d) === nothing
            stopped = DistSSHRun.DistSSHJobResult(
                false, :go, d, nothing, "go", 1,
                DistSSHRun.HostRunResult[], String[], :within_grace
            )
            @test stopped.stop === :within_grace
            @test_throws ArgumentError DistSSHRun.DistSSHJobResult(
                false, :go, d, nothing, "go", 1,
                DistSSHRun.HostRunResult[], String[], :later
            )
            DistSSHRun._write_kit_result_file(stopped; run_dir = nothing)
            again = DistSSHRun.kit_result_from_dir(d)
            @test again !== nothing
            @test again.stop === :within_grace
            @test occursin("within_grace", read(joinpath(d, "kit.result"), String))
            write(
                joinpath(d, "kit.result"),
                """
                ok = false
                kind = "go"
                exit_code = 1
                stop = "nope"
                """
            )
            unknown = DistSSHRun.kit_result_from_dir(d)
            @test unknown !== nothing
            @test unknown.stop === nothing
            DistSSHRun.write_kit_run_toml!(
                d;
                kind = :go,
                result = DistSSHRun.DistSSHJobResult(true, :go, d, nothing, nothing, 0)
            )
            before = DistSSHRun.read_kit_run_toml(d)
            @test before isa AbstractDict
            if before isa AbstractDict
                @test !haskey(before, "schema")
                @test DistSSHRun.DistSSHBase.record_writer_minor_match(
                    before["writer"],
                    "DistSSHRun",
                    DistSSHRun.dist_ssh_kit_version(),
                ) == :ok
                @test !haskey(before, "stop")
            end
            DistSSHRun._stamp_run_toml_stop!(d, :sigkill)
            after = DistSSHRun.read_kit_run_toml(d)
            @test after isa AbstractDict
            if after isa AbstractDict
                @test !haskey(after, "schema")
                @test after["kind"] == "go"
                @test after["ok"] === true
                @test after["stop"] == "sigkill"
            end
            other = mktempdir()
            try
                write(joinpath(other, "run.toml"), "name = \"job\"\n")
                DistSSHRun._stamp_run_toml_stop!(other, :sigkill)
                @test read(joinpath(other, "run.toml"), String) == "name = \"job\"\n"
                write(joinpath(other, "run.toml"), "schema = 1\nkind = \"go\"\n")
                DistSSHRun._stamp_run_toml_stop!(other, :sigkill)
                @test !occursin("stop", read(joinpath(other, "run.toml"), String))
                out = joinpath(other, "out")
                mkpath(out)
                write(joinpath(out, "run.toml"), "name = \"artifact\"\n")
                DistSSHRun._persist_stop(
                    DistSSHRun.DistSSHJobResult(false, :go, out, nothing, "go", 1),
                    :sigterm;
                    run_dir = nothing
                )
                @test read(joinpath(out, "run.toml"), String) == "name = \"artifact\"\n"
                run_d = joinpath(other, "run")
                mkpath(run_d)
                DistSSHRun.write_kit_run_toml!(
                    run_d;
                    kind = :go,
                    result = DistSSHRun.DistSSHJobResult(true, :go, out, nothing, nothing, 0)
                )
                DistSSHRun._write_kit_pid_file(getpid(), out, nothing; run_dir = run_d)
                @test DistSSHRun._run_dir_for_stop(out) ==
                    DistSSHRun.canonical_local_path(run_d)
                DistSSHRun._persist_stop(
                    DistSSHRun.DistSSHJobResult(false, :go, out, nothing, "terminated", 1),
                    :sigterm;
                    run_dir = DistSSHRun._run_dir_for_stop(out)
                )
                stamped = DistSSHRun.read_kit_run_toml(run_d)
                @test stamped isa AbstractDict
                if stamped isa AbstractDict
                    @test stamped["stop"] == "sigterm"
                end
                @test read(joinpath(out, "run.toml"), String) == "name = \"artifact\"\n"
                stray = joinpath(other, "caller-run")
                mkpath(stray)
                DistSSHRun.write_kit_run_toml!(
                    stray;
                    kind = :go,
                    result = DistSSHRun.DistSSHJobResult(true, :go, out, nothing, nothing, 0)
                )
                empty_out = joinpath(other, "empty-out")
                mkpath(empty_out)
                withenv(DistSSHRun.DISTSSH_RUN_DIR_ENV => stray) do
                    @test DistSSHRun._run_dir_for_stop(empty_out) === nothing
                    @test DistSSHRun._run_dir_for_stop(run_d) ==
                        DistSSHRun.canonical_local_path(run_d)
                end
                blocked = joinpath(other, "blocked")
                mkpath(blocked)
                mkdir(joinpath(blocked, "kit.run_dir"))
                DistSSHRun._write_kit_pid_file(
                    getpid(),
                    blocked,
                    nothing;
                    run_dir = run_d
                )
                @test !isfile(joinpath(blocked, "kit.pid"))
            finally
                rm(other; recursive = true, force = true)
            end
        end
    end

    @testset "drive_host_status" begin
        @test DistSSHRun._probe_drive_host(Int[]) === :left
        @test DistSSHRun._probe_drive_host([999999]) === :left
        @test DistSSHRun._probe_drive_host([1]) === :alive
        DistSSHRun._clear_drive_host_worker_ids!()
        _with_tempdir() do d
            @test DistSSHRun.drive_host_status(d) == DistSSHRun.DriveHostStatus[]
            DistSSHRun._write_joined_drive_host_status!(["h1", "h2"], d, nothing)
            got = DistSSHRun.drive_host_status(d)
            @test length(got) == 2
            @test got[1].host == "h1"
            @test got[1].state === :joined
            @test got[1].last_seen === nothing
            DistSSHRun._register_drive_host_worker_ids!("h1", [1])
            DistSSHRun._register_drive_host_worker_ids!("h2", [999999])
            DistSSHRun._refresh_drive_host_status_file!(d, nothing; now = 1.5)
            live = DistSSHRun.drive_host_status(d)
            by = Dict(r.host => r for r in live)
            @test by["h1"].state === :alive
            @test by["h1"].last_seen == 1.5
            @test by["h2"].state === :left
            @test (by["h1"].workers, by["h1"].lost) == (1, 0)
            @test (by["h2"].workers, by["h2"].lost) == (0, 1)
            # One of two is gone. The host is still there, and the loss is visible.
            DistSSHRun._register_drive_host_worker_ids!("h1", [1, 999998])
            DistSSHRun._refresh_drive_host_status_file!(d, nothing)
            partly = only(r for r in DistSSHRun.drive_host_status(d) if r.host == "h1")
            @test (partly.state, partly.workers, partly.lost) == (:alive, 1, 1)
            DistSSHRun._mark_drive_hosts_collect_pending!(d, nothing; now = 2.0)
            pending = DistSSHRun.drive_host_status(d)
            by2 = Dict(r.host => r for r in pending)
            @test by2["h1"].state === :collect_pending
            @test by2["h2"].state === :left
            @test DistSSHRun._drive_hosts_that_left() == ["h2"]
        end
        DistSSHRun._clear_drive_host_worker_ids!()
        DistSSHRun._register_drive_host_worker_ids!("h1", [1])
        _with_tempdir() do d
            DistSSHRun._start_drive_host_status_monitor!(d, nothing)
            @test DistSSHRun._drive_host_status_monitor_active()
            @test_throws ArgumentError DistSSHRun._start_drive_host_status_monitor!(d, nothing)
            DistSSHRun._stop_drive_host_status_monitor!()
            DistSSHRun._start_drive_host_status_monitor!(d, nothing)
            DistSSHRun._stop_drive_host_status_monitor!()
            DistSSHRun._start_drive_host_status_monitor!(d, nothing)
            t = DistSSHRun.DRIVE_HOST_STATUS_TASK[]
            @test t isa Task
            sleep(0.05)
            schedule(t::Task, InterruptException(); error = true)
            sleep(0.3)
            @test DistSSHRun._drive_host_status_monitor_active()
            DistSSHRun._stop_drive_host_status_monitor!()
        end
        DistSSHRun._clear_drive_host_worker_ids!()
    end

    @testset "worker placement ssh endpoint registry" begin
        try
            DistSSHRun._register_worker_placement_ssh_endpoints!([100], "alice@h:2222")
            DistSSHRun._register_worker_placement_ssh_endpoints!([200], "bob@h:2222")
            DistSSHRun._register_drive_host_worker_ids!("alice@h:2222", [100])
            @test DistSSHRun._leftover_worker_host(100) == "alice@h:2222"
            DistSSHRun._clear_drive_host_worker_ids!()
            @test !haskey(DistSSHRun.WORKER_PLACEMENT_SSH_ENDPOINT, 100)
            @test get(DistSSHRun.WORKER_PLACEMENT_SSH_ENDPOINT, 200, nothing) == "bob@h:2222"
            DistSSHRun._forget_worker_placement_ssh_endpoints!([200])
            @test isempty(DistSSHRun.WORKER_PLACEMENT_SSH_ENDPOINT)
        finally
            DistSSHRun._clear_drive_host_worker_ids!()
            empty!(DistSSHRun.WORKER_PLACEMENT_SSH_ENDPOINT)
        end
    end

    @testset "allocate_output_dir" begin
        _with_tempdir() do project
            d1 = DistSSHRun.allocate_output_dir(:go, "batch.jl"; project)
            @test isdir(d1)
            @test occursin(joinpath(".distssh", "go"), d1)
            @test startswith(basename(d1), "batch_")
            d2 = DistSSHRun.allocate_output_dir(:drive, "run.jl"; project, job_id = "q1")
            @test isdir(d2)
            @test occursin(joinpath(".distssh", "drive"), d2)
            @test occursin("_q1", basename(d2))
            d3 = DistSSHRun.allocate_output_dir(:go, "batch.jl"; project)
            @test isdir(d3)
            @test d1 != d3
            @test_throws ArgumentError DistSSHRun.allocate_output_dir(:ride, "map.jl"; project)
            err_kind = try
                DistSSHRun.allocate_output_dir(:pipeline, "x.jl"; project)
                nothing
            catch e
                e
            end
            @test err_kind isa ArgumentError
            err_id = try
                DistSSHRun.allocate_output_dir(:go, "x.jl"; project, job_id = "bad id")
                nothing
            catch e
                e
            end
            @test err_id isa ArgumentError
            taken = DistSSHRun.allocate_output_dir(:go, "same.jl"; project)
            again = DistSSHRun._mkdir_unique!(taken)
            @test again != taken
            @test isdir(again)
            @test startswith(basename(again), basename(taken))
            tagged = DistSSHRun.allocate_run_dir(:go, "same.jl"; project, job_id = "exp1")
            bumped = DistSSHRun._mkdir_unique!(tagged)
            @test DistSSHRun._leaf_job_id(basename(tagged)) == "exp1"
            @test DistSSHRun._leaf_job_id(basename(bumped)) == "exp1"
            @test basename(bumped) != basename(tagged)
        end
    end

    @testset "_ensure_drive_output_env!" begin
        _with_tempdir() do project
            script = joinpath(project, "job.jl")
            write(script, "")
            withenv(
                "DISTSSH_OUTPUT_DIR" => nothing,
            ) do
                d = DistSSHRun._ensure_drive_output_env!(script; project = project)
                @test isdir(d)
                @test startswith(basename(d), "job_")
                @test occursin(joinpath(".distssh", "drive"), d)
                @test ENV["DISTSSH_OUTPUT_DIR"] == d
                @test DistSSHRun._ensure_drive_output_env!(script; project = project) == d
            end
            explicit = joinpath(project, "out")
            withenv(
                "DISTSSH_OUTPUT_DIR" => explicit,
            ) do
                got = DistSSHRun._ensure_drive_output_env!(script; project = project)
                @test got == DistSSHRun.canonical_local_path(explicit)
            end
        end
    end

    @testset "allocate_run_dir" begin
        _with_tempdir() do project
            script = joinpath(project, "job.jl")
            write(script, "")
            d1 = DistSSHRun.allocate_run_dir(:drive, script; project)
            @test isdir(d1)
            @test occursin(joinpath(".distssh", "runs", "drive"), d1)
            @test startswith(basename(d1), "job_")
            d2 = DistSSHRun.allocate_run_dir(:go, "batch.jl"; project, job_id = "q1")
            @test occursin(joinpath(".distssh", "runs", "go"), d2)
            @test occursin("_q1", basename(d2))
            @test DistSSHRun.read_kit_run_toml(d1) === nothing
            DistSSHRun.write_kit_run_toml!(
                d1;
                kind = :drive,
                output_dir = joinpath(project, "out"),
                result = DistSSHRun.DistSSHJobResult(true, :drive, joinpath(project, "out"), nothing, nothing, 0)
            )
            raw = DistSSHRun.read_kit_run_toml(d1)
            @test raw isa AbstractDict
            @test raw["kind"] == "drive"
            @test raw["ok"] === true
            @test DistSSHRun.DistSSHBase.record_writer_minor_match(
                raw["writer"],
                "DistSSHRun",
                DistSSHRun.dist_ssh_kit_version(),
            ) == :ok
            @test occursin("out", String(raw["output_dir"]))
            other = mktempdir()
            try
                cd(other) do
                    withenv(
                        "DISTSSH_COLLECT_DIRS" => "rel-out",
                    ) do
                        DistSSHRun.write_kit_run_toml!(
                            d1;
                            kind = :drive,
                            project_root = project
                        )
                        recorded = DistSSHRun.read_kit_run_toml(d1)
                        @test recorded !== nothing
                        @test recorded["collect_dirs"] == ["rel-out"]
                    end
                end
            finally
                rm(other; recursive = true, force = true)
            end
        end

        _with_tempdir() do project
            ro = joinpath(project, "ro")
            mkpath(ro)
            script = joinpath(ro, "job.jl")
            write(script, "")
            chmod(ro, 0o555)
            try
                d = DistSSHRun.allocate_run_dir(:go, script; project)
                @test isdir(d)
                @test occursin(joinpath(".distssh", "runs", "go"), d)
                @test startswith(d, DistSSHRun.canonical_local_path(project))
                @test !startswith(d, DistSSHRun.canonical_local_path(ro))
            finally
                chmod(ro, 0o755)
            end
        end

        # Neither the script's folder nor the project can be written to.
        _with_tempdir() do base
            project = mkpath(joinpath(base, "project"))
            script = joinpath(project, "job.jl")
            write(script, "")
            tmp = mkpath(joinpath(base, "tmp"))
            taken = mkpath(joinpath(tmp, "distssh-runs", "go"))
            chmod(project, 0o555)
            try
                dirs = withenv("TMPDIR" => tmp) do
                    [DistSSHRun.allocate_run_dir(:go, script; project) for _ in 1:2]
                end
                tops = [first(splitpath(relpath(d, realpath(tmp)))) for d in realpath.(dirs)]
                @test allunique(tops)
                @test all(top -> filemode(joinpath(tmp, top)) & 0o777 == 0o700, tops)
                @test all(d -> startswith(basename(d), "job_") && basename(dirname(d)) == "go", dirs)
                @test isempty(readdir(taken))
            finally
                chmod(project, 0o755)
            end
        end
    end

    @testset "_execute_detached_dirs drive unique" begin
        _with_tempdir() do project
            script = joinpath(project, "job.jl")
            write(script, "")
            run_a = DistSSHRun.allocate_run_dir(:drive, script; project)
            run_b = DistSSHRun.allocate_run_dir(:drive, script; project)
            withenv(
                "DISTSSH_OUTPUT_DIR" => nothing,
            ) do
                a, la = DistSSHRun._execute_detached_dirs(
                    :drive, project, script, nothing, nothing, true, run_a
                )
                b, lb = DistSSHRun._execute_detached_dirs(
                    :drive, project, script, nothing, nothing, true, run_b
                )
                @test a === nothing
                @test b === nothing
                @test la == DistSSHRun.canonical_local_path(run_a)
                @test lb == DistSSHRun.canonical_local_path(run_b)
                _, nolog = DistSSHRun._execute_detached_dirs(
                    :drive, project, script, nothing, nothing, false, run_a
                )
                @test nolog === nothing
            end
            custom = joinpath(project, "fixed")
            mkpath(custom)
            c, lc = DistSSHRun._execute_detached_dirs(
                :drive, project, script, custom, nothing, true, run_a
            )
            @test c == DistSSHRun.canonical_local_path(custom)
            @test lc == DistSSHRun.canonical_local_path(run_a)
            inherited = joinpath(project, "from_env")
            withenv(
                "DISTSSH_OUTPUT_DIR" => inherited,
            ) do
                e, le = DistSSHRun._execute_detached_dirs(
                    :drive, project, script, nothing, nothing, true, run_a
                )
                @test e == DistSSHRun.canonical_local_path(inherited)
                @test le == DistSSHRun.canonical_local_path(run_a)
            end
        end
    end

    @testset "execute_detached_accepts" begin
        @test DistSSHRun.execute_detached_accepts(:quiet; kind = :go)
        @test DistSSHRun.execute_detached_accepts(:quiet; kind = :drive)
        @test DistSSHRun.execute_detached_accepts(:job_id; kind = :go)
        @test DistSSHRun.execute_detached_accepts(:job_id; kind = :drive)
        @test DistSSHRun.execute_detached_accepts(:output_dir; kind = :go)
        @test DistSSHRun.execute_detached_accepts(:output_dir; kind = :drive)
        @test DistSSHRun.execute_detached_accepts(:log_dir; kind = :drive)
        @test !DistSSHRun.execute_detached_accepts(:log_dir; kind = :go)
        @test DistSSHRun.execute_detached_accepts(:skip_hash_check; kind = :drive)
        @test !DistSSHRun.execute_detached_accepts(:mem_headroom; kind = :drive)
        @test DistSSHRun.execute_detached_accepts(:repeat; kind = :go)
        @test !DistSSHRun.execute_detached_accepts(:repeat; kind = :drive)
        @test DistSSHRun.execute_detached_accepts(:workers; kind = :drive)
        @test !DistSSHRun.execute_detached_accepts(:mem_headroom; kind = :go)
        @test !DistSSHRun.execute_detached_accepts(:parent_gb; kind = :go)
        @test !DistSSHRun.execute_detached_accepts(:gb_per_worker; kind = :go)
        @test !DistSSHRun.execute_detached_accepts(:workers; kind = :go)
        @test !DistSSHRun.execute_detached_accepts(:plan; kind = :go)
        @test !DistSSHRun.execute_detached_accepts(:plan; kind = :drive)
        @test DistSSHRun.execute_detached_accepts(:allow_external_symlinks; kind = :go)
        @test DistSSHRun.execute_detached_accepts(:allow_external_symlinks; kind = :drive)
        @test DistSSHRun.execute_detached_accepts(:unsafe_skip_env_digests; kind = :go)
        @test DistSSHRun.execute_detached_accepts(:unsafe_skip_env_digests; kind = :drive)
        @test DistSSHRun.execute_detached_accepts(:ship_id; kind = :go)
        @test DistSSHRun.execute_detached_accepts(:ship_id; kind = :drive)
        @test DistSSHRun.execute_detached_accepts(:worker_include; kind = :drive)
        @test !DistSSHRun.execute_detached_accepts(:worker_include; kind = :go)
        @test !DistSSHRun.execute_detached_accepts(:spi_check; kind = :go)
        @test !DistSSHRun.execute_detached_accepts(:spi_check; kind = :drive)
        err = try
            DistSSHRun.execute_detached_accepts(:quiet; kind = :pipeline)
            nothing
        catch e
            e
        end
        @test err isa ArgumentError
        @test occursin(":go or :drive", sprint(showerror, err))
    end

    @testset "detached bootstrap argv" begin
        blob = joinpath(tempdir(), "job-$(tempname()).toml")
        argv = DistSSHRun._execute_detached_bootstrap_argv(:drive; job_blob = blob)
        @test argv == ["drive", "-y", "--job-blob", DistSSHRun.canonical_local_path(blob)]
    end

    @testset "detached drive argv best-effort" begin
        argv = DistSSHRun._execute_detached_argv(
            :drive, "job.jl", String[], String[]; head_workers = 1,
            output_dir = "/tmp/out",
            log_dir = nothing,
            sync = nothing,
            julia = nothing,
            quiet = true,
            verbosity = nothing,
            hosts_file = nothing,
            enable_log = false,
            package = nothing,
            best_effort = true,
            skip_hash_check = true
        )
        @test !("--mem-headroom" in argv)
        @test "--best-effort" in argv
        @test !("--require-all-hosts" in argv)
        @test !("--allow-external-symlinks" in argv)
        err_ship = try
            DistSSHRun._execute_detached_argv(
                :go, "job.jl", ["1*h1"], String[];
                output_dir = nothing,
                log_dir = nothing,
                sync = :ship_tree,
                julia = nothing,
                quiet = true,
                verbosity = nothing,
                hosts_file = nothing,
                enable_log = false,
                package = nothing,
                best_effort = false,
                skip_hash_check = true
            )
            nothing
        catch e
            e
        end
        @test err_ship isa ArgumentError
        @test occursin("sync=:ship_tree was removed", err_ship.msg)
        @test occursin("setup", err_ship.msg)
        err_ext = try
            DistSSHRun._execute_detached_argv(
                :go, "job.jl", ["1*h1"], String[];
                output_dir = nothing,
                log_dir = nothing,
                sync = nothing,
                julia = nothing,
                quiet = true,
                verbosity = nothing,
                hosts_file = nothing,
                enable_log = false,
                package = nothing,
                best_effort = false,
                skip_hash_check = true,
                allow_external_symlinks = true
            )
            nothing
        catch e
            e
        end
        @test err_ext isa ArgumentError
        @test occursin("--allow-external-symlinks was removed", err_ext.msg)
        argv0 = DistSSHRun._execute_detached_argv(
            :drive, "job.jl", String[], String[]; head_workers = 1,
            output_dir = "/tmp/out",
            log_dir = nothing,
            sync = nothing,
            julia = nothing,
            quiet = true,
            verbosity = nothing,
            hosts_file = nothing,
            enable_log = false,
            package = nothing,
            best_effort = true,
            skip_hash_check = true
        )
        @test !("--mem-headroom" in argv0)
        @test !("--parent-gb" in argv0)
        @test "--best-effort" in argv0
        argvw = DistSSHRun._execute_detached_argv(
            :drive, "job.jl", ["host1"], String[];
            output_dir = "/tmp/out",
            log_dir = nothing,
            sync = nothing,
            julia = nothing,
            quiet = true,
            verbosity = nothing,
            hosts_file = nothing,
            enable_log = false,
            package = nothing,
            best_effort = true,
            skip_hash_check = true,
            workers = 4
        )
        @test "--head-workers" in argvw
        @test "4" in argvw
        @test "--best-effort" in argvw
        argv_rep = DistSSHRun._execute_detached_argv(
            :go, "job.jl", String[], String[];
            output_dir = "/tmp/out",
            log_dir = nothing,
            sync = nothing,
            julia = nothing,
            quiet = true,
            verbosity = nothing,
            hosts_file = nothing,
            enable_log = false,
            package = nothing,
            best_effort = nothing,
            skip_hash_check = true,
            repeat = 100
        )
        @test "--repeat" in argv_rep
        @test "100" in argv_rep
        @test !("--mem-headroom" in argv_rep)
        @test !("--gb-per-worker" in argv_rep)
        @test !("--probe" in argv_rep)
        argv_strict = DistSSHRun._execute_detached_argv(
            :drive, "job.jl", ["host1"], String[];
            output_dir = "/tmp/out",
            log_dir = nothing,
            sync = nothing,
            julia = nothing,
            quiet = true,
            verbosity = nothing,
            hosts_file = nothing,
            enable_log = false,
            package = nothing,
            best_effort = false,
            skip_hash_check = true
        )
        @test !("--require-all-hosts" in argv_strict)
        @test !("--best-effort" in argv_strict)
        @test_throws ArgumentError DistSSHRun._execute_detached_argv(
            :drive, "job.jl", ["host1"], String[];
            output_dir = "/tmp/out",
            log_dir = nothing,
            sync = nothing,
            julia = nothing,
            quiet = true,
            verbosity = nothing,
            hosts_file = nothing,
            enable_log = false,
            package = nothing,
            best_effort = 0,
            skip_hash_check = true
        )
        @test_throws ArgumentError DistSSHRun._execute_detached_argv(
            :drive, "job.jl", ["host1"], String[];
            output_dir = "/tmp/out",
            log_dir = nothing,
            sync = nothing,
            julia = nothing,
            quiet = true,
            verbosity = nothing,
            hosts_file = nothing,
            enable_log = false,
            package = nothing,
            best_effort = nothing,
            skip_hash_check = true
        )
        argv_snap = DistSSHRun._execute_detached_argv(
            :go, "job.jl", String[], String[]; head_slots = 1,
            output_dir = "/tmp/out",
            log_dir = nothing,
            sync = nothing,
            julia = nothing,
            quiet = true,
            verbosity = nothing,
            hosts_file = nothing,
            enable_log = false,
            package = nothing,
            best_effort = false,
            skip_hash_check = true,
            ship_id = "20260101T000000Z-aaaaaa"
        )
        @test "--ship-id" in argv_snap
        @test "20260101T000000Z-aaaaaa" in argv_snap
        argv_root = DistSSHRun._execute_detached_argv(
            :go, "job.jl", String[], String[]; head_slots = 1,
            output_dir = "/tmp/out",
            log_dir = nothing,
            sync = nothing,
            julia = nothing,
            quiet = true,
            verbosity = nothing,
            hosts_file = nothing,
            enable_log = false,
            package = nothing,
            best_effort = false,
            skip_hash_check = true,
            remote = "/tmp/App"
        )
        @test "--deploy-root" in argv_root
        @test "/tmp/App" in argv_root
        @test !("--remote-path" in argv_root)
    end

    @testset "execute_kwargs_from_parsed" begin
        go = DistSSHRun.parse_go_args(
            [
                "--progress", "--julia", "/opt/julia/bin/julia",
                "--output-dir", "my_runs", "1*h1", "job.jl", "8",
            ]
        )
        gkw = DistSSHRun.execute_kwargs_from_parsed(go; kind = :go)
        @test !haskey(gkw, :ship_id)
        go_snap = DistSSHRun.parse_go_args(
            ["--ship-id", "20260101T000000Z-aaaaaa", "--head-slots", "1", "job.jl"]
        )
        gsnap = DistSSHRun.execute_kwargs_from_parsed(go_snap; kind = :go)
        @test gsnap[:ship_id] == "20260101T000000Z-aaaaaa"
        drive_snap = DistSSHRun.parse_drive_args(
            ["--ship-id", "20260101T000000Z-aaaaaa", "--head-workers", "1", "s.jl"]
        )
        dsnap = DistSSHRun.execute_kwargs_from_parsed(drive_snap; kind = :drive)
        @test dsnap[:ship_id] == "20260101T000000Z-aaaaaa"
        @test !haskey(dsnap, :sync)
        go_root = DistSSHRun.parse_go_args(
            ["--deploy-root", "/tmp/App", "--head-slots", "1", "job.jl"]
        )
        @test DistSSHRun.execute_kwargs_from_parsed(go_root; kind = :go)[:remote] == "/tmp/App"
        @test gkw[:verbosity] === :progress
        @test gkw[:julia] == "/opt/julia/bin/julia"
        @test gkw[:output_dir] == "my_runs"
        @test gkw[:args] == ["8"]
        @test !haskey(gkw, :hosts_file)
        @test !haskey(gkw, :workers)
        @test !haskey(gkw, :sync)
        @test DistSSHRun.host_tokens(go; kind = :go) == ["1*h1"]
        @test Set(keys(gkw)) == Set(
            [
                :output_dir, :args, :julia, :quiet, :verbosity,
            ]
        )
        err_kw = try
            DistSSHRun.parse_go_args(
                ["--ship-tree", "--allow-external-symlinks", "1*h1", "job.jl"]
            )
            nothing
        catch e
            e
        end
        @test err_kw isa ArgumentError
        @test occursin("go: --ship-tree was removed", err_kw.msg)
        go_plain = DistSSHRun.parse_go_args(["1*h1", "job.jl"])
        gplain = DistSSHRun.execute_kwargs_from_parsed(go_plain; kind = :go)
        @test !haskey(gplain, :sync)
        @test !haskey(gplain, :allow_external_symlinks)
        go_r = DistSSHRun.parse_go_args(["--repeat", "8", "job.jl"])
        @test DistSSHRun.execute_kwargs_from_parsed(go_r; kind = :go)[:repeat] == 8

        hosts_file = _sample_hosts_file()
        drive = DistSSHRun.parse_drive_args(
            [
                "--no-log", "--package", "Foo", "--head-workers", "4",
                "--hosts-file", hosts_file, "s.jl",
            ]
        )
        dkw = DistSSHRun.execute_kwargs_from_parsed(drive; kind = :drive)
        @test dkw[:enable_log] === false
        @test dkw[:package] == "Foo"
        @test dkw[:head_workers] == 4
        @test !haskey(dkw, :hosts_file)
        @test drive.cli_session.head_workers == 4
        @test DistSSHRun.host_tokens(drive; kind = :drive) ==
            ["host-a", "4*host-b"]
        bare = DistSSHRun.parse_drive_args(["1*host1", "s.jl"])
        @test !haskey(DistSSHRun.execute_kwargs_from_parsed(bare; kind = :drive), :head_workers)
        errk = try
            DistSSHRun.execute_kwargs_from_parsed(go; kind = :pipeline)
            nothing
        catch e
            e
        end
        @test errk isa ArgumentError
        @test occursin(":go or :drive", sprint(showerror, errk))
    end

    @testset "Queue submit parse boundary (DistSSHQueue 461e85b9)" begin
        # Queue `submit_kind` (src/client/submit.jl): kit_parse_args then
        # execute_kwargs_from_parsed. Queue `_main` print_cli_error(e.msg).
        function kit_parse_args(kind::Symbol, args::Vector{String})
            kind === :go && return DistSSHRun.parse_go_args(args)
            kind === :drive && return DistSSHRun.parse_drive_args(args)
            throw(ArgumentError("submit: unknown kit command $(repr(kind))"))
        end
        err = try
            kit_parse_args(:go, String["--ship-tree", "--head-slots", "1", "job.jl"])
            nothing
        catch e
            e
        end
        @test err isa ArgumentError
        shown = sprint(io -> DistSSHRun.print_cli_error(err.msg; io = io))
        @test occursin("Error:", shown)
        @test occursin("go: --ship-tree was removed", shown)
        @test occursin("setup ship-tree", shown)
        @test occursin("--ship-id", shown)
        errd = try
            kit_parse_args(:drive, String["--ship-tree", "--head-workers", "1", "s.jl"])
            nothing
        catch e
            e
        end
        @test errd isa ArgumentError
        @test occursin("drive: --ship-tree was removed", errd.msg)
        parsed = kit_parse_args(
            :go, String["--ship-id", "20260101T000000Z-aaaaaa", "--head-slots", "1", "job.jl"]
        )
        bag = DistSSHRun.execute_kwargs_from_parsed(parsed; kind = :go)
        @test bag[:ship_id] == "20260101T000000Z-aaaaaa"
        @test !haskey(bag, :sync)
        err_go_sync = try
            kit_parse_args(:go, String["--sync", "--head-slots", "1", "job.jl"])
            nothing
        catch e
            e
        end
        @test err_go_sync isa ArgumentError
        @test occursin("go: --sync was removed", err_go_sync.msg)
        err_go_git = try
            kit_parse_args(:go, String["--git-sync", "--head-slots", "1", "job.jl"])
            nothing
        catch e
            e
        end
        @test err_go_git isa ArgumentError
        @test occursin("go: --git-sync was removed", err_go_git.msg)
    end

    @testset "kind not :go or :drive" begin
        for bad in (:pipeline, :ride)
            err = try
                DistSSHRun.execute!(bad, "job.jl", String[])
                nothing
            catch e
                e
            end
            @test err isa ArgumentError
            @test occursin(":go or :drive", sprint(showerror, err))
        end
        @test_throws UndefVarError DistSSHRun.ride!("job.jl")
    end

    @testset "detached rejects unknown / yes kwarg" begin
        err = try
            DistSSHRun.execute!(:go, "job.jl", String[]; head_slots = 1, detached = true, plan = nothing)
            nothing
        catch e
            e
        end
        @test err isa MethodError
        @test occursin("unsupported keyword argument \"plan\"", sprint(showerror, err))

        err2 = try
            DistSSHRun.execute!(:go, "job.jl", String[]; head_slots = 1, detached = true, yes = false)
            nothing
        catch e
            e
        end
        @test err2 isa ArgumentError
        @test occursin("does not accept yes=", sprint(showerror, err2))

        err3 = try
            DistSSHRun.execute!(:go, "job.jl", String[]; head_slots = 1, detached = true, log_dir = "x")
            nothing
        catch e
            e
        end
        @test err3 isa ArgumentError
        @test occursin(":log_dir", sprint(showerror, err3))

        err4 = try
            DistSSHRun.execute!(:go, "job.jl", String[]; head_slots = 1, detached = true, skip_hash_check = true)
            nothing
        catch e
            e
        end
        @test err4 isa ArgumentError
        @test occursin(":skip_hash_check", sprint(showerror, err4))

        err5 = try
            DistSSHRun.execute!(:go, "job.jl", String[]; head_slots = 1, detached = true, workers = 4)
            nothing
        catch e
            e
        end
        @test err5 isa ArgumentError
        @test occursin(":workers", sprint(showerror, err5))

        err6 = try
            DistSSHRun.execute!(:drive, "job.jl", String[]; head_workers = 1, detached = true, spi_check = false)
            nothing
        catch e
            e
        end
        @test err6 isa MethodError
        @test occursin("unsupported keyword argument \"spi_check\"", sprint(showerror, err6))

        err_ship = try
            DistSSHRun.execute!(
                :go, "/no/such/job.jl", String[]; head_slots = 1,
                detached = true, sync = :ship_tree
            )
            nothing
        catch e
            e
        end
        @test err_ship isa ArgumentError
        @test occursin("sync=:ship_tree was removed", err_ship.msg)
        @test !occursin("Project.toml", err_ship.msg)
        @test DistSSHRun._go_script_relpath("/local/app", "/local/job.jl") ==
            joinpath("_distsshrun_external", "job.jl")
        @test DistSSHRun._go_script_relpath("/local/app", "/local/app/job.jl") == "job.jl"
        @test DistSSHRun.remote_script_path("/remote/src/app", "/local/app", "/local/job.jl") ==
            "/remote/src/app/_distsshrun_external/job.jl"
        @test DistSSHRun.remote_script_path("/remote/src/app", "/local/app", "/local/app/job.jl") ==
            "/remote/src/app/job.jl"
        argv = DistSSHRun._execute_detached_argv(
            :go,
            "/remote/src/app/_distsshrun_external/job.jl",
            ["1*h"],
            String[];
            output_dir = nothing,
            log_dir = nothing,
            sync = nothing,
            julia = nothing,
            quiet = true,
            verbosity = nothing,
            hosts_file = nothing,
            enable_log = true,
            package = nothing,
            best_effort = false,
            skip_hash_check = true,
            ship_id = "20260101T000000Z-aaaaaa",
            remote = "/remote"
        )
        @test !any(==("--ship-tree"), argv)
        @test "--ship-id" in argv
        @test argv[end] == "/remote/src/app/_distsshrun_external/job.jl"
        err_ext = try
            DistSSHRun.execute!(
                :go, "/no/such/job.jl", String[]; head_slots = 1,
                detached = true, allow_external_symlinks = true
            )
            nothing
        catch e
            e
        end
        @test err_ext isa ArgumentError
        @test occursin("--allow-external-symlinks was removed", err_ext.msg)
        @test !occursin("Project.toml", err_ext.msg)

        mktempdir() do dir
            proj = joinpath(dir, "app")
            mkpath(proj)
            write(joinpath(proj, "Project.toml"), "name = \"Out\"\n")
            write(
                joinpath(proj, "Manifest.toml"),
                "julia_version = \"1.13.0\"\nmanifest_format = \"2.0\"\n"
            )
            script = joinpath(dir, "job.jl")
            write(script, "println(\"OUTSIDE_SCRIPT_OK\")\n")
            fake = abspath(joinpath(@__DIR__, "..", "..", "fixtures", "fake_snapshot_ssh.jl"))
            err_out = try
                withenv(
                    "DISTSSH_TEST" => "1",
                    "DISTSSH_TEST_SSH" => fake,
                    "DISTSSH_TEST_POSIX_SHELL" => "1",
                    "DISTSSH_TEST_REMOTE_HOME" => "/home/distsshkit",
                    "DISTSSH_TEST_SSH_FAIL" => "1"
                ) do
                    DistSSHRun.go!(
                        script, ["1*h"];
                        project = proj,
                        remote = "/home/dev/app",
                        ship_id = "20260101T000000Z-aaaaaa",
                        quiet = true
                    )
                end
                nothing
            catch e
                e
            finally
                DistSSHRun.DistSSHBase._clear_remote_posix_shell_cache!()
            end
            shown = sprint(showerror, err_out)
            @test err_out isa Exception
            @test !occursin("must be inside project", shown)
            @test !occursin("cannot pass --ship-tree", shown)
        end
    end

    @testset "detached go snapshot skips a sibling path source" begin
        _with_tempdir() do root
            app = joinpath(root, "app")
            mkpath(app)
            _write_job_with_distsshrun!(app)
            bar = joinpath(root, "Bar")
            mkpath(joinpath(bar, "src"))
            write(joinpath(bar, "src", "Bar.jl"), "module Bar\nend\n")
            write(
                joinpath(bar, "Project.toml"),
                """
                name = "Bar"
                uuid = "22222222-2222-4222-8222-222222222222"
                version = "0.1.0"
                """
            )
            cmd = setenv(
                `$(_julia_exe()) --project=$app --startup-file=no -e "using Pkg; Pkg.develop(path=$(repr(bar)))"`,
                _child_julia_env()
            )
            proc, combined = _run_subprocess(cmd)
            _assert_proc_ok(proc, combined; label = "Pkg.develop Bar")
            for name in ("Project.toml", "Manifest.toml")
                path = joinpath(app, name)
                write(path, replace(read(path, String), "path = \"$bar\"" => "path = \"../Bar\""))
            end
            _sync_test_project_manifest!(app)
            @test occursin("path = \"../Bar\"", read(joinpath(app, "Project.toml"), String))
            script = joinpath(app, "job.jl")
            marker = joinpath(root, "RAN")
            write(script, "write($(repr(marker)), \"yes\")\n")
            mktemp() do _, out_io
                mktemp() do _, err_io
                    _, detached = _capture_detached_env_log() do
                        DistSSHRun.execute!(
                            :go,
                            script, String[]; head_slots = 1,
                            detached = true,
                            project = app,
                            ship_id = "20260101T000000Z-aaaaaa",
                            quiet = true,
                            stdout = out_io,
                            stderr = err_io
                        )
                    end
                    result = wait(detached)
                    @test result isa DistSSHRun.DistSSHJobResult
                    @test result.ok
                    @test result.exit_code == 0
                    @test isfile(marker)
                end
            end
        end
    end

    @testset ":go dispatch" begin
        _with_tempdir() do proj
            write(joinpath(proj, "Project.toml"), "name = \"ExecuteGo\"\n")
            _sync_test_project_manifest!(proj)
            script = joinpath(proj, "job.jl")
            write(
                script, """
                out = get(ENV, "DISTSSH_OUTPUT_DIR", ".")
                mkpath(out)
                write(joinpath(out, "args.txt"), join(ARGS, ","))
                """
            )
            result = DistSSHRun.execute!(
                :go,
                script, String[]; head_slots = 1,
                project = proj,
                args = ["8"],
                quiet = true
            )
            @test result isa DistSSHRun.DistSSHJobResult
            @test result.kind === :go
            @test result.ok
            @test result.exit_code == 0
            @test result.output_dir !== nothing
            @test read(joinpath(result.output_dir, _go_local_slot_label(), "args.txt"), String) == "8"
        end
    end

    @testset ":go detached" begin
        _with_tempdir() do proj
            _write_job_with_distsshrun!(proj)
            script = joinpath(proj, "job.jl")
            write(
                script, """
                out = get(ENV, "DISTSSH_OUTPUT_DIR", ".")
                mkpath(out)
                write(joinpath(out, "args.txt"), join(ARGS, ","))
                """
            )
            mktemp() do _, out_io
                mktemp() do _, err_io
                    _, detached = _capture_detached_env_log() do
                        DistSSHRun.execute!(
                            :go,
                            script, String[]; head_slots = 1,
                            detached = true,
                            project = proj,
                            args = ["8"],
                            quiet = true,
                            stdout = out_io,
                            stderr = err_io
                        )
                    end
                    out_dir = detached.output_dir
                    @test out_dir !== nothing
                    pid_path = joinpath(out_dir, "kit.pid")
                    if process_running(detached.process)
                        t0 = time()
                        while !isfile(pid_path) && process_running(detached.process) && (time() - t0) < 5
                            sleep(0.05)
                        end
                        if isfile(pid_path)
                            rec = DistSSHRun._read_kit_pid_record(out_dir)
                            @test rec !== nothing
                            @test rec.pid == getpid(detached.process)
                        end
                    end
                    result = wait(detached)
                    flush(out_io)
                    flush(err_io)
                    @test detached isa DistSSHRun.DetachedProcess
                    @test detached.kind === :go
                    @test detached.log_dir === nothing
                    @test detached.output_dir !== nothing
                    @test result isa DistSSHRun.DistSSHJobResult
                    @test result.kind === :go
                    @test result.ok
                    @test result.exit_code == 0
                    @test result.output_dir == detached.output_dir
                    @test result.log_dir === nothing
                    @test read(joinpath(result.output_dir, _go_local_slot_label(), "args.txt"), String) == "8"
                    @test !isfile(pid_path)
                    @test !isfile(joinpath(result.output_dir, "kit.out"))
                    @test !isfile(joinpath(result.output_dir, "kit.err"))
                    recovered = DistSSHRun.kit_result_from_dir(result.output_dir)
                    @test recovered isa DistSSHRun.DistSSHJobResult
                    @test recovered.ok
                    @test recovered.kind === :go
                    @test recovered.exit_code == 0
                    @test recovered.output_dir == result.output_dir
                    @test result.ok == recovered.ok
                    @test result.failed_step === recovered.failed_step
                end
            end
        end
    end

    @testset "a detached run is not in the process group of its caller" begin
        _with_tempdir() do proj
            _write_job_with_distsshrun!(proj)
            script = joinpath(proj, "job.jl")
            write(script, "sleep(60)\n")
            pgid(pid) = ccall(:getpgid, Cint, (Cint,), pid)
            _, detached = _capture_detached_env_log() do
                DistSSHRun.execute!(
                    :go, script, String[];
                    head_slots = 1, detached = true, project = proj, quiet = true,
                    stdout = devnull, stderr = devnull
                )
            end
            pid = getpid(detached.process)
            try
                @test pgid(pid) == pid
                @test pgid(pid) != pgid(getpid())
            finally
                DistSSHRun.cancel!(detached)
            end
            @test !process_running(detached.process)
        end
    end

    @testset ":go detached job_id" begin
        _with_tempdir() do proj
            _write_job_with_distsshrun!(proj)
            script = joinpath(proj, "job.jl")
            ran = joinpath(proj, "RAN")
            write(
                script, """
                out = get(ENV, "DISTSSH_OUTPUT_DIR", ".")
                mkpath(out)
                write($(repr(ran)), "yes")
                """
            )
            mktemp() do _, out_io
                mktemp() do _, err_io
                    _, detached = _capture_detached_env_log() do
                        DistSSHRun.execute!(
                            :go,
                            script, String[]; head_slots = 1,
                            detached = true,
                            project = proj,
                            verbosity = :progress,
                            job_id = "q-1",
                            stdout = out_io,
                            stderr = err_io
                        )
                    end
                    result = wait(detached)
                    @test result.ok
                    out_dir = result.output_dir
                    @test out_dir !== nothing
                    pid_path = joinpath(out_dir, "kit.pid")
                    @test !isfile(pid_path)
                    @test isfile(joinpath(out_dir, "kit.job"))
                    @test strip(read(joinpath(out_dir, "kit.job"), String)) == "q-1"
                    log_files = filter(f -> endswith(f, ".log"), readdir(out_dir))
                    @test !isempty(log_files)
                    log_body = read(joinpath(out_dir, first(log_files)), String)
                    @test occursin("job=q-1", log_body)
                    @test isfile(ran)
                end
            end
        end
    end

    @testset "detached job id without job_id" begin
        child_id(parent, extra) = DistSSHRun._detached_child_env(
            parent, extra;
            threads = 1, env_allow = nothing, env = nothing, launch_dir = pwd(), source = nothing,
        ).env["DISTSSH_JOB_ID"]
        run_a = Dict("DISTSSH_RUN_DIR" => "/tmp/run_a")
        run_b = Dict("DISTSSH_RUN_DIR" => "/tmp/run_b")
        id_a = child_id(Dict{String, String}(), run_a)
        @test DistSSHRun._parse_kit_job_id(id_a) == id_a
        @test id_a == DistSSHRun._auto_job_id("/tmp/run_a")
        @test id_a != child_id(Dict{String, String}(), run_b)
        # A run started inside another one gets its own id, not the outer one.
        inside_a = Dict("DISTSSH_JOB_ID" => id_a, "DISTSSH_RUN_DIR" => "/tmp/run_a")
        @test child_id(inside_a, run_b) == DistSSHRun._auto_job_id("/tmp/run_b")
        @test child_id(Dict("DISTSSH_JOB_ID" => "q-1"), run_b) == "q-1"
        @test child_id(inside_a, merge(run_b, Dict("DISTSSH_JOB_ID" => "q-2"))) == "q-2"
    end

    @testset "cancel! stops a worker that outlives a killed driver" begin
        # SIGKILL leaves the driver no time to remove its worker, and the worker
        # ignores the closed connection for as long as the item does not yield.
        _with_tempdir() do proj
            _write_job_with_distsshrun!(proj)
            script = joinpath(proj, "job.jl")
            worker_pid = joinpath(proj, "worker_pid")
            write(
                script, """
                using Distributed
                function main()
                    pmap(1:1) do _
                        write($(repr(worker_pid * ".tmp")), string(getpid()))
                        mv($(repr(worker_pid * ".tmp")), $(repr(worker_pid)))
                        t0 = time()
                        while time() - t0 < 120
                            GC.safepoint()
                        end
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
            @test timedwait(() -> isfile(worker_pid), 120; pollint = 0.1) === :ok
            pid = parse(Int, read(worker_pid, String))
            kill(detached.process, Base.SIGKILL)
            wait(detached.process)
            @test DistSSHRun.kit_pid_alive(pid)
            DistSSHRun.cancel!(detached; interrupt_grace = 0, grace = 1)
            @test timedwait(() -> !DistSSHRun.kit_pid_alive(pid), 10; pollint = 0.1) === :ok
        end
    end

    @testset ":go detached default stdio files" begin
        _with_tempdir() do proj
            _write_job_with_distsshrun!(proj)
            script = joinpath(proj, "job.jl")
            write(
                script, """
                out = get(ENV, "DISTSSH_OUTPUT_DIR", ".")
                mkpath(out)
                """
            )
            _, detached = _capture_detached_env_log() do
                DistSSHRun.execute!(
                    :go,
                    script, String[]; head_slots = 1,
                    detached = true,
                    project = proj,
                    quiet = true
                )
            end
            result = wait(detached)
            @test result.ok
            @test detached.run_dir !== nothing
            @test isfile(joinpath(detached.run_dir, "kit.out"))
            @test isfile(joinpath(detached.run_dir, "kit.err"))
        end
    end

    @testset "job_id charset / worker_mark_eval_arg" begin
        withenv(
            "DISTSSH_JOB_ID" => nothing,
        ) do
            @test DistSSHRun.resolved_kit_job_id() === nothing
        end
        @test DistSSHRun.worker_mark_eval_arg("q-1", "") == "--eval=#distsshkit-job:q-1"
        @test DistSSHRun.kit_job_mark_comment("q-1") == "#distsshkit-job:q-1"
        @test DistSSHRun.worker_mark_eval_arg(nothing, "") === nothing
        # Both marks are found, each by its own pattern.
        both = DistSSHRun.worker_mark_eval_arg("q-1", "drive-x")
        for id in ("q-1", "drive-x")
            @test occursin(Regex(DistSSHRun._kit_job_pkill_regex(id)), "julia --worker $both")
        end
        @test !occursin("include(", DistSSHRun.worker_mark_eval_arg("q-1", ""))
        @test !occursin("ENV[", DistSSHRun.worker_mark_eval_arg("q-1", ""))
        mktempdir() do d
            p = DistSSHRun.kit_write_job_mark_file(d, "q-1")
            @test basename(p) == "distsshkit-job:q-1"
            @test read(p, String) == "#distsshkit-job:q-1\n"
        end
        err = try
            DistSSHRun._parse_kit_job_id("has space")
            nothing
        catch e
            e
        end
        @test err isa ArgumentError
    end

    @testset "wait timeout hung" begin
        _with_tempdir() do proj
            _write_job_with_distsshrun!(proj)
            script = joinpath(proj, "job.jl")
            write(
                script, """
                out = get(ENV, "DISTSSH_OUTPUT_DIR", ".")
                mkpath(out)
                sleep(60)
                """
            )
            _, detached = _capture_detached_env_log() do
                DistSSHRun.execute!(
                    :go,
                    script, String[]; head_slots = 1,
                    detached = true,
                    project = proj,
                    quiet = true
                )
            end
            hung = wait(detached; timeout = 0.4)
            @test hung.ok === false
            @test hung.failed_step == "hung"
            @test hung.exit_code == 124
            @test process_running(detached.process)
            slots = _wait_tagged_go_handshake_rows()
            @test !isempty(slots)
            pids = Set(row.pid for row in slots)
            killed = DistSSHRun.cancel!(detached; grace = 2)
            @test !process_running(detached.process)
            @test killed isa DistSSHRun.DistSSHJobResult
            gone = DistSSHRun.DistSSHBase.wait_gone(_tagged_go_handshake_rows; timeout = 5.0)
            @test isempty(gone)
            _wait_kit_pids_gone!(pids; timeout = 5.0)
        end
    end

    @testset "cancel! detached go" begin
        _with_tempdir() do proj
            _write_job_with_distsshrun!(proj)
            script = joinpath(proj, "job.jl")
            write(
                script, """
                out = get(ENV, "DISTSSH_OUTPUT_DIR", ".")
                mkpath(out)
                sleep(60)
                """
            )
            mktemp() do _, out_io
                mktemp() do _, err_io
                    _, detached = _capture_detached_env_log() do
                        DistSSHRun.execute!(
                            :go,
                            script, String[]; head_slots = 1,
                            detached = true,
                            project = proj,
                            verbosity = :progress,
                            job_id = "t-1",
                            stdout = out_io,
                            stderr = err_io
                        )
                    end
                    slots = _wait_tagged_go_handshake_rows()
                    @test !isempty(slots)
                    pids = Set(row.pid for row in slots)
                    result = DistSSHRun.cancel!(detached; grace = 2)
                    @test result isa DistSSHRun.DistSSHJobResult
                    @test !process_running(detached.process)
                    @test result.kind === :go
                    gone = DistSSHRun.DistSSHBase.wait_gone(
                        _tagged_go_handshake_rows; timeout = 5.0,
                    )
                    @test isempty(gone)
                    _wait_kit_pids_gone!(pids; timeout = 5.0)
                end
            end
        end
    end

    @testset "cancel! kit sidecars split across run_dir and output_dir" begin
        mktempdir() do run_d
            mktempdir() do out_d
                write(joinpath(run_d, "kit.job"), "j-sidecar\n")
                DistSSHRun._write_kit_hosts_file(["worker-1"], out_d, nothing)
                proc = run(ignorestatus(`sleep 30`); wait = false)
                try
                    detached = DistSSHRun.DetachedProcess(
                        proc;
                        kind = :drive,
                        output_dir = out_d,
                        run_dir = run_d,
                    )
                    @test DistSSHRun._read_kit_job_id_for_reap(detached) == "j-sidecar"
                    @test DistSSHRun._read_kit_hosts_for_reap(detached) == ["worker-1"]
                finally
                    process_running(proc) && kill(proc)
                    wait(proc)
                end
            end
        end
        mktempdir() do log_d
            write(joinpath(log_d, "kit.job"), "j-log\n")
            proc = run(ignorestatus(`sleep 30`); wait = false)
            try
                detached = DistSSHRun.DetachedProcess(proc; kind = :drive, log_dir = log_d)
                @test DistSSHRun._read_kit_job_id_for_reap(detached) == "j-log"
            finally
                process_running(proc) && kill(proc)
                wait(proc)
            end
        end
    end

    @testset "cancel! missing pid" begin
        _with_tempdir() do d
            r = DistSSHRun.cancel!(d; grace = 0)
            @test r isa DistSSHRun.DistSSHJobResult
            @test r.ok === false
            @test r.failed_step == "terminated"
            @test r.kind === :go
            @test r.stop === nothing
            err = try
                DistSSHRun.cancel!(d; interrupt_grace = -1)
                nothing
            catch e
                e
            end
            @test err isa ArgumentError
            err_nan = try
                DistSSHRun.cancel!(d; interrupt_grace = NaN)
                nothing
            catch e
                e
            end
            @test err_nan isa ArgumentError
        end
        _with_tempdir() do tmp
            out = joinpath(tmp, "out")
            run_d = joinpath(tmp, "run")
            mkpath(out)
            mkpath(run_d)
            write(
                joinpath(out, "kit.run_dir"),
                DistSSHRun.canonical_local_path(run_d) * "\n"
            )
            DistSSHRun._write_kit_result_file(
                DistSSHRun.DistSSHJobResult(false, :go, run_d, nothing, "collect", 7);
                run_dir = run_d
            )
            r = DistSSHRun.cancel!(out; grace = 0)
            @test r.failed_step == "collect"
            @test r.exit_code == 7
            @test r.kind === :go
        end
    end

    @testset "cancel! leaves a process alone that it cannot identify" begin
        _with_tempdir() do d
            other = run(ignorestatus(`sleep 60`); wait = false)
            try
                write(joinpath(d, "kit.pid"), "$(getpid(other))\n")
                @test_throws "Nothing was stopped" DistSSHRun.cancel!(d; interrupt_grace = 0, grace = 1)
                @test process_running(other)
                write(joinpath(d, "kit.pid"), "$(getpid(other))\nanother start\n")
                r = DistSSHRun.cancel!(d; interrupt_grace = 0, grace = 1)
                @test r.stop === nothing
                @test process_running(other)
            finally
                kill(other)
                wait(other)
            end
            # A process that is gone needs no comparison.
            write(joinpath(d, "kit.pid"), "$(2^22 + 1)\n")
            @test !DistSSHRun.kit_pid_file_running(d)
        end
    end

    @testset "interrupt_grace default and DISTSSH_WAIT_SIGINT_GRACE" begin
        # Headroom for slow NFS / x86 / WSL2. The 30s default is not computed from this.
        margin = 10.0
        @test DistSSHRun._INTERRUPT_GRACE_DEFAULT_S >=
            Float64(DistSSHRun.DistSSHBase._SSH_CONNECT_TIMEOUT_S) +
            DistSSHRun._WORKER_ANSWER_S +
            DistSSHRun._INTERRUPT_SETTLE_S +
            DistSSHRun._HEARTBEAT_STOP_S +
            # The programs of the script get their time while the workers end.
            max(DistSSHRun._PROGRAMS_TERM_S, DistSSHRun._RMPROCS_WAITFOR_S) +
            margin
        @test DistSSHRun._SIGNAL_KILL_WAIT_S == 1.0
        withenv(
            "DISTSSH_WAIT_SIGINT_GRACE" => nothing,
        ) do
            @test DistSSHRun._resolve_interrupt_grace(nothing) ==
                DistSSHRun._INTERRUPT_GRACE_DEFAULT_S
            @test DistSSHRun._resolve_interrupt_grace(nothing) ==
                DistSSHRun.DistSSHBase.wait_seconds(:sigint_grace, 30.0)
        end
        withenv(
            "DISTSSH_WAIT_SIGINT_GRACE" => "4.5",
        ) do
            @test DistSSHRun._resolve_interrupt_grace(nothing) == 4.5
            @test DistSSHRun._resolve_interrupt_grace(0) == 0.0
            @test DistSSHRun._resolve_interrupt_grace(1) == 1.0
        end
        withenv(
            "DISTSSH_WAIT_SIGINT_GRACE" => "-1",
        ) do
            @test_throws ArgumentError DistSSHRun._resolve_interrupt_grace(nothing)
            @test DistSSHRun._resolve_interrupt_grace(2) == 2.0
        end
        withenv(
            "DISTSSH_WAIT_SIGINT_GRACE" => "NaN",
        ) do
            @test_throws ArgumentError DistSSHRun._resolve_interrupt_grace(nothing)
        end
        withenv(
            "DISTSSH_WAIT_SIGINT_GRACE" => "Inf",
        ) do
            @test_throws ArgumentError DistSSHRun._resolve_interrupt_grace(nothing)
        end
        @test_throws ArgumentError DistSSHRun._resolve_interrupt_grace(-0.1)
        @test_throws ArgumentError DistSSHRun._resolve_interrupt_grace(NaN)
        @test_throws ArgumentError DistSSHRun._resolve_interrupt_grace(Inf)
    end

    @testset "signal ladder stop" begin
        function sh(script)::Base.Process
            proc = run(
                pipeline(`sh -c $script`; stdout = devnull, stderr = devnull);
                wait = false
            )
            if proc isa Base.Process
                return proc
            end
            error("expected one process")
        end
        function ladder(script; interrupt_grace, grace)
            # `touch` runs after `trap`, so the signal is not delivered
            # before the ignore is installed.
            d = mktempdir()
            ready = joinpath(d, "ready")
            quoted = "'" * replace(ready, "'" => "'\\''") * "'"
            p = sh(script * "; touch $quoted; while true; do :; done")
            try
                t0 = time()
                while !isfile(ready) && process_running(p) && (time() - t0) < 5
                    sleep(0.02)
                end
                @assert isfile(ready)
                return DistSSHRun._signal_ladder!(
                    p; interrupt_grace = interrupt_grace, grace = grace
                )
            finally
                process_running(p) && kill(p, Base.SIGKILL)
                try
                    wait(p)
                catch
                end
                rm(d; recursive = true, force = true)
            end
        end
        @test DistSSHRun._signal_ladder!(0; interrupt_grace = 1, grace = 1) === nothing
        dead = sh("exit 0")
        wait(dead)
        @test DistSSHRun._signal_ladder!(dead; interrupt_grace = 1, grace = 1) === nothing
        @test ladder("trap '' INT"; interrupt_grace = 0.3, grace = 1) === :sigterm
        @test ladder("trap '' INT TERM"; interrupt_grace = 0.2, grace = 0.2) === :sigkill
        @test ladder("true"; interrupt_grace = 2, grace = 1) === :within_grace
        @test ladder("true"; interrupt_grace = 0, grace = 1) === :no_sigint
    end

    @testset "cancel! sends one SIGINT" begin
        _with_tempdir() do dir
            ready = joinpath(dir, "ready")
            countp = joinpath(dir, "count")
            script = joinpath(dir, "count.jl")
            # `ready` is created inside the `try`. The parent signals as soon
            # as that file exists. Julia 1.13 turns SIGINT into
            # `InterruptException` at the next safepoint, so a file written
            # before this `try` (and before this toplevel thunk finishes
            # compiling) is killed with count 0. A blocking `sleep` is not
            # that safepoint on macOS; `GC.safepoint` is. With
            # `Base.CANCEL_TOKEN`, `sleep` throws `CancellationRequest` and
            # does not throw at a safepoint. Count that once, then `pause`, or
            # `sleep` throws again and the count runs away.
            write(
                script,
                """
                Base.exit_on_sigint(false)
                const n = Ref(0)
                atexit() do
                    open($(repr(countp)), "w") do io
                        print(io, n[])
                    end
                end
                if isdefined(Base, :CancellationRequest)
                    const CR = getglobal(Base, :CancellationRequest)
                    while true
                        try
                            open($(repr(ready)), "w") do io
                                print(io, "1")
                            end
                            sleep(60)
                        catch e
                            e isa InterruptException || e isa CR || rethrow()
                            n[] += 1
                            e isa CR && break
                        end
                    end
                    while true
                        try
                            ccall(:pause, Cint, ())
                        catch e
                            e isa InterruptException || e isa CR || rethrow()
                            n[] += 1
                        end
                    end
                else
                    while true
                        try
                            open($(repr(ready)), "w") do io
                                print(io, "1")
                            end
                            t0 = time()
                            while time() - t0 < 60
                                GC.safepoint()
                            end
                        catch e
                            e isa InterruptException || rethrow()
                            n[] += 1
                            break
                        end
                    end
                    while true
                        try
                            ccall(:pause, Cint, ())
                        catch e
                            e isa InterruptException || rethrow()
                            n[] += 1
                        end
                    end
                end
                """
            )
            julia = joinpath(Sys.BINDIR, Base.julia_exename())
            proc = run(
                pipeline(
                    `$julia --startup-file=no --compile=min $script`;
                    stdout = devnull,
                    stderr = devnull
                );
                wait = false
            )
            detached = DistSSHRun.DetachedProcess(proc; kind = :go, output_dir = dir)
            try
                t0 = time()
                while !isfile(ready) && (time() - t0) < 60
                    process_running(proc) || break
                    sleep(0.05)
                end
                @test isfile(ready)
                stopped = DistSSHRun.cancel!(detached; interrupt_grace = 0.4, grace = 2)
                @test isfile(countp)
                @test read(countp, String) == "1"
                @test stopped.stop === :sigterm
                recorded = DistSSHRun.kit_result_from_dir(dir)
                @test recorded !== nothing
                @test recorded.stop === :sigterm
            finally
                process_running(proc) && kill(proc, Base.SIGKILL)
            end
        end
    end

    @testset "detached execute! refuses a non-empty output_dir" begin
        _with_tempdir() do project
            script = joinpath(project, "job.jl")
            write(script, "println(\"no\")\n")
            dirty = joinpath(project, "out")
            mkdir(dirty)
            write(joinpath(dirty, "old.txt"), "x\n")
            err = try
                DistSSHRun.execute!(
                    :go, script, String[];
                    detached = true,
                    output_dir = dirty,
                    project = project
                )
                nothing
            catch e
                e
            end
            @test err isa ArgumentError
            err isa ArgumentError || error("expected ArgumentError")
            @test occursin("old.txt", err.msg)
            @test occursin("Omit output_dir or pass an empty directory.", err.msg)
            @test !occursin("--help", err.msg)
            @test !isdir(joinpath(project, ".distssh", "runs"))
        end
    end

    @testset "result_run_dir on DetachedProcess" begin
        julia = joinpath(Sys.BINDIR, Base.julia_exename())
        proc = run(
            pipeline(`$julia --startup-file=no -e nothing`; stdout = devnull, stderr = devnull);
            wait = true
        )
        bare = DistSSHRun.DetachedProcess(proc; kind = :go)
        @test DistSSHRun.result_run_dir(bare) === nothing
        @test_throws MethodError DistSSHRun.result_content_tree_hash(bare)
        @test_throws MethodError DistSSHRun.result_ship_id(bare)
        _with_tempdir() do run_dir
            held = DistSSHRun.DetachedProcess(proc; kind = :drive, run_dir = run_dir)
            @test DistSSHRun.result_run_dir(held) == run_dir
        end
    end

    @testset "wait(::DetachedProcess) uses shell_status" begin
        function _wait_code(proc)
            return _with_tempdir() do dir
                detached = DistSSHRun.DetachedProcess(proc; kind = :go, output_dir = dir)
                result = wait(detached)
                return result
            end
        end
        for (code, ok) in ((0, true), (3, false), (255, false))
            proc = run(ignorestatus(`sh -c "exit $code"`); wait = true)
            result = _wait_code(proc)
            @test result.ok == ok
            @test result.exit_code == code
            ok || @test result.failed_step == "go"
        end
        for (sig, status) in ((Base.SIGTERM, 143), (Base.SIGKILL, 137))
            proc = run(ignorestatus(`sleep 30`); wait = false)
            process_running(proc) || error("sleep exited before $(sig)")
            kill(proc, sig)
            wait(proc)
            result = _wait_code(proc)
            @test result.ok == false
            @test result.exit_code == status
            @test result.failed_step == "go"
        end
    end

    @testset "detached launch policy" begin
        parent = Dict{String, String}(
            "PATH" => "/usr/bin",
            "HOME" => "/home/me",
            "JULIA_DEPOT_PATH" => "/depot",
            "DISTSSH_SSH_TUNNEL" => "0",
            "DISTSSH_OUTPUT_DIR" => "/out",
            "AWS_SECRET_ACCESS_KEY" => "sek",
            "JULIA_PROJECT" => "/queue",
            "JULIA_LOAD_PATH" => "@",
            "EMPTY_SKIP" => "",
            "JULIA_WORKER_COOKIE" => "abc",
            "JULIA_NUM_THREADS" => "8",
            "OPENBLAS_NUM_THREADS" => "8",
            "OPENBLAS_DEFAULT_NUM_THREADS" => "4",
            "CUSTOM_JOB_PATH" => "kept",
            "DISTSSHQUEUE_STORE" => "/q",
            "DISTSSH_FOO_TOKEN" => "t",
            "http_proxy" => "http://user:pass@proxy:8080",
            "https_proxy" => "http://proxy:8080",
            "LC_ALL" => "C",
            "DISTSSH_BLAS_THREADS" => "3"
        )
        built = DistSSHRun._detached_child_env(
            parent, Dict{String, String}();
            threads = 1,
            env_allow = nothing,
            env = nothing,
            launch_dir = "/work",
            source = nothing
        )
        @test built.env["PATH"] == "/usr/bin"
        @test built.env["HOME"] == "/home/me"
        @test built.env["JULIA_DEPOT_PATH"] == "/depot"
        @test built.env["DISTSSH_SSH_TUNNEL"] == "0"
        @test built.env["DISTSSH_OUTPUT_DIR"] == "/out"
        @test built.env["LC_ALL"] == "C"
        @test built.env["https_proxy"] == "http://proxy:8080"
        @test built.env["OPENBLAS_NUM_THREADS"] == "3"
        @test built.env["OMP_NUM_THREADS"] == "3"
        @test built.env["MKL_NUM_THREADS"] == "3"
        @test built.env["GOTO_NUM_THREADS"] == "3"
        @test built.env["VECLIB_MAXIMUM_THREADS"] == "3"
        @test !haskey(built.env, "OPENBLAS_DEFAULT_NUM_THREADS")
        @test !haskey(built.env, "JULIA_NUM_THREADS")
        @test !haskey(built.env, "AWS_SECRET_ACCESS_KEY")
        @test !haskey(built.env, "JULIA_PROJECT")
        @test !haskey(built.env, "JULIA_LOAD_PATH")
        @test !haskey(built.env, "EMPTY_SKIP")
        @test !haskey(built.env, "JULIA_WORKER_COOKIE")
        @test !haskey(built.env, "CUSTOM_JOB_PATH")
        @test !haskey(built.env, "DISTSSHQUEUE_STORE")
        @test !haskey(built.env, "DISTSSH_FOO_TOKEN")
        @test !haskey(built.env, "http_proxy")
        @test built.threads == "1"
        @test built.env["DISTSSH_INTERNAL_LAUNCH_THREADS"] == "1"
        @test built.env["DISTSSH_INTERNAL_LAUNCH_DIR"] == "/work"
        @test !haskey(built.env, "DISTSSH_SKIP_GLOBAL_WORKER_PKILL")
        @test "AWS_SECRET_ACCESS_KEY" in built.dropped
        @test "JULIA_LOAD_PATH" in built.dropped
        @test "JULIA_WORKER_COOKIE" in built.dropped
        @test "http_proxy" in built.dropped
        @test "EMPTY_SKIP" ∉ built.dropped
        @test isempty(built.sensitive)

        allowed = DistSSHRun._detached_child_env(
            parent, Dict{String, String}();
            threads = 1,
            env_allow = ["AWS_SECRET_ACCESS_KEY", "http_proxy"],
            env = nothing,
            launch_dir = "/work",
            source = nothing
        )
        @test allowed.env["AWS_SECRET_ACCESS_KEY"] == "sek"
        @test allowed.env["http_proxy"] == "http://user:pass@proxy:8080"
        @test "AWS_SECRET_ACCESS_KEY" in allowed.sensitive
        @test "AWS_SECRET_ACCESS_KEY" ∉ allowed.dropped
        @test "http_proxy" ∉ allowed.dropped

        wide = DistSSHRun._detached_child_env(
            parent, Dict{String, String}();
            threads = 1,
            env_allow = :all,
            env = nothing,
            launch_dir = "/work",
            source = nothing
        )
        @test wide.env["HOME"] == "/home/me"
        @test wide.env["CUSTOM_JOB_PATH"] == "kept"
        @test !haskey(wide.env, "JULIA_NUM_THREADS")
        @test !haskey(wide.env, "OPENBLAS_NUM_THREADS") || wide.env["OPENBLAS_NUM_THREADS"] == "3"
        @test wide.env["OPENBLAS_NUM_THREADS"] == "3"
        @test !haskey(wide.env, "AWS_SECRET_ACCESS_KEY")
        @test !haskey(wide.env, "JULIA_LOAD_PATH")
        @test !haskey(wide.env, "http_proxy")
        @test "JULIA_NUM_THREADS" in wide.dropped

        legacy = DistSSHRun._detached_child_env(
            parent, Dict{String, String}();
            threads = :unset,
            env_allow = :all,
            env = nothing,
            launch_dir = "/work",
            source = nothing
        )
        @test legacy.threads == "unset"
        @test legacy.env["JULIA_NUM_THREADS"] == "8"
        @test legacy.env["OPENBLAS_NUM_THREADS"] == "8"
        @test !haskey(legacy.env, "OPENBLAS_DEFAULT_NUM_THREADS") ||
            legacy.env["OPENBLAS_DEFAULT_NUM_THREADS"] == "4"
        @test legacy.env["OPENBLAS_DEFAULT_NUM_THREADS"] == "4"
        @test !haskey(legacy.env, "JULIA_LOAD_PATH")
        @test !haskey(legacy.env, "AWS_SECRET_ACCESS_KEY")

        named = DistSSHRun._detached_child_env(
            parent, Dict{String, String}();
            threads = :unset,
            env_allow = ["JULIA_NUM_THREADS", "DISTSSH_FOO_TOKEN"],
            env = Dict("TZ" => "UTC", "HOME" => "", "BRAND_NEW" => "1"),
            launch_dir = "/work",
            source = nothing
        )
        @test named.env["JULIA_NUM_THREADS"] == "8"
        @test named.env["DISTSSH_FOO_TOKEN"] == "t"
        @test "DISTSSH_FOO_TOKEN" in named.sensitive
        @test named.env["TZ"] == "UTC"
        @test named.env["BRAND_NEW"] == "1"
        @test !haskey(named.env, "HOME")
        @test "HOME" in named.dropped

        @test_throws ArgumentError DistSSHRun._detached_child_env(
            parent, Dict{String, String}();
            threads = 1,
            env_allow = ["JULIA_LOAD_PATH"],
            env = nothing,
            launch_dir = "/work",
            source = nothing
        )
        @test_throws ArgumentError DistSSHRun._detached_child_env(
            parent, Dict{String, String}();
            threads = 1,
            env_allow = ["JULIA_NUM_THREADS"],
            env = nothing,
            launch_dir = "/work",
            source = nothing
        )
        @test_throws ArgumentError DistSSHRun._detached_thread_flag(true)
        @test_throws ArgumentError DistSSHRun._detached_thread_flag(0)
        @test_throws ArgumentError DistSSHRun._detached_thread_flag("0,1")
        @test DistSSHRun._detached_thread_flag(4) == "4"
        @test DistSSHRun._detached_thread_flag("auto") == "auto"
        @test DistSSHRun._detached_thread_flag("4,1") == "4,1"
        @test DistSSHRun._detached_thread_flag("1,0") == "1,0"
        @test DistSSHRun._detached_threads_from_counts(1, 0) == "1"
        @test DistSSHRun._detached_threads_from_counts(4, 1) == "4,1"
        @test DistSSHRun._detached_thread_flag(:inherit) == DistSSHRun._launch_thread_spec()
        @test DistSSHRun.execute_detached_accepts(:threads; kind = :go)
        @test DistSSHRun.execute_detached_accepts(:threads; kind = :drive)
        @test DistSSHRun.execute_detached_accepts(:dir; kind = :go)
        @test DistSSHRun.execute_detached_accepts(:env_allow; kind = :drive)
        @test DistSSHRun.execute_detached_accepts(:env; kind = :drive)

        session = (quiet = false, verbosity = nothing, head_workers = nothing)
        parsed = (
            cli_session = session,
            script_args = String[],
            output_dir = nothing,
            julia = nothing,
            unsafe_skip_env_digests = false,
            sync = nothing,
            repeat = nothing,
            allow_external_symlinks = false,
            threads = 4,
            dir = "/work",
            env_allow = ["FOO"],
            env = Dict{String, String}("TZ" => "UTC"),
        )
        kw = DistSSHRun.execute_kwargs_from_parsed(parsed; kind = :go)
        @test kw[:threads] == 4
        @test kw[:dir] == "/work"
        @test kw[:env_allow] == ["FOO"]
        @test kw[:env] == Dict{String, String}("TZ" => "UTC")
        go = DistSSHRun.parse_go_args(["job.jl"])
        @test !haskey(DistSSHRun.execute_kwargs_from_parsed(go; kind = :go), :threads)
        @test !haskey(DistSSHRun.execute_kwargs_from_parsed(go; kind = :go), :dir)
        @test !haskey(DistSSHRun.execute_kwargs_from_parsed(go; kind = :go), :env_allow)
        @test !haskey(DistSSHRun.execute_kwargs_from_parsed(go; kind = :go), :env)

        @test_throws ArgumentError DistSSHRun.execute!(:go, "job.jl"; threads = 4)
        @test_throws ArgumentError DistSSHRun.execute!(:go, "job.jl"; dir = "/tmp")
        @test_throws ArgumentError DistSSHRun.execute!(:go, "job.jl"; env_allow = String[])
        @test_throws ArgumentError DistSSHRun.execute!(
            :go, "job.jl"; env = Dict("A" => "B")
        )

        julia = joinpath(Sys.BINDIR, Base.julia_exename())
        proc = run(
            pipeline(
                `$julia --startup-file=no -e nothing`;
                stdout = devnull,
                stderr = devnull
            );
            wait = true
        )
        bare = DistSSHRun.DetachedProcess(proc; kind = :go)
        bare_launch = DistSSHRun.detached_launch(bare)
        @test bare_launch.dir == ""
        @test bare_launch.threads == "unset"
        @test bare_launch.dropped == String[]
        @test bare_launch.sensitive == String[]

        _with_tempdir() do proj
            here = pwd()
            @test_throws ArgumentError DistSSHRun._detached_launch_dir(
                joinpath(proj, "missing"), proj
            )
            @test DistSSHRun._detached_launch_dir(nothing, proj) ==
                DistSSHRun.canonical_local_path(realpath(proj))
            @test pwd() == here
            DistSSHRun.write_kit_run_toml!(proj; kind = :go, project_root = proj)
            plain = _must_run_toml(proj)
            @test DistSSHRun.DistSSHBase.record_writer_minor_match(
                plain["writer"],
                "DistSSHRun",
                DistSSHRun.dist_ssh_kit_version(),
            ) == :ok
            @test !haskey(plain, "launch")
            withenv(
                "DISTSSH_INTERNAL_LAUNCH_THREADS" => "1",
                "DISTSSH_INTERNAL_LAUNCH_DIR" => proj,
                "DISTSSH_INTERNAL_LAUNCH_DROPPED" => "SECRET_TOKEN,ZZZ"
            ) do
                DistSSHRun.write_kit_run_toml!(proj; kind = :go, project_root = proj)
            end
            stamped = _must_run_toml(proj)
            @test DistSSHRun.DistSSHBase.record_writer_minor_match(
                stamped["writer"],
                "DistSSHRun",
                DistSSHRun.dist_ssh_kit_version(),
            ) == :ok
            launch = stamped["launch"]::AbstractDict
            @test launch["threads"] == "1"
            @test launch["dir"] == "."
            @test String.(launch["dropped"]) == ["SECRET_TOKEN", "ZZZ"]
        end
    end

    @testset "dropped env log" begin
        logs, _ = _capture_detached_env_log(; min_level = Test.Logging.Debug) do
            DistSSHRun._log_detached_dropped!(["SECRET_TOKEN", "ZZZ"])
        end
        infos = filter(r -> r.level == Test.Logging.Info, logs)
        @test length(infos) == 1
        @test occursin(
            "dropped 2 environment variables not on the allowlist",
            infos[1].message
        )
        @test !occursin("SECRET_TOKEN", infos[1].message)
        @test !occursin("ZZZ", infos[1].message)
        debugs = filter(r -> r.level == Test.Logging.Debug, logs)
        @test length(debugs) == 1
        @test _log_kw(debugs[1], :names) == "SECRET_TOKEN, ZZZ"
        empty_logs, _ = _capture_detached_env_log(; min_level = Test.Logging.Debug) do
            DistSSHRun._log_detached_dropped!(String[])
        end
        @test isempty(empty_logs)
    end

    @testset "detached launch spawn" begin
        _with_tempdir() do proj
            _write_job_with_distsshrun!(proj)
            script = joinpath(proj, "job.jl")
            marker = joinpath(proj, "launch.txt")
            write(
                script,
                """
                # Computed names: a literal name that is dropped stops the launch.
                secret, custom = join(["SECRET", "TOKEN"], "_"), join(["CUSTOM", "JOB_PATH"], "_")
                open($(repr(marker)), "w") do io
                    println(io, "pwd=", pwd())
                    println(io, "n=", Threads.nthreads())
                    println(io, "ni=", Threads.nthreads(:interactive))
                    println(io, "secret=", haskey(ENV, secret))
                    println(io, "home=", haskey(ENV, "HOME"))
                    println(io, "custom=", get(ENV, custom, ""))
                end
                """
            )
            parent_pwd = pwd()
            withenv(
                "SECRET_TOKEN" => "nope",
                "CUSTOM_JOB_PATH" => "kept"
            ) do
                logs, detached = _capture_detached_env_log(; min_level = Test.Logging.Debug) do
                    DistSSHRun.execute!(
                        :go,
                        script, String[]; head_slots = 1,
                        detached = true,
                        project = proj,
                        quiet = true,
                        stdout = devnull,
                        stderr = devnull
                    )
                end
                result = wait(detached)
                @test result.ok
                report = DistSSHRun.detached_launch(detached)
                @test report.threads == "1"
                @test report.dir == DistSSHRun._detached_launch_dir(nothing, proj)
                @test "SECRET_TOKEN" in report.dropped
                @test "CUSTOM_JOB_PATH" in report.dropped
                @test "HOME" ∉ report.dropped
                raw = _must_run_toml(detached.run_dir::AbstractString)
                @test DistSSHRun.DistSSHBase.record_writer_minor_match(
                    raw["writer"],
                    "DistSSHRun",
                    DistSSHRun.dist_ssh_kit_version(),
                ) == :ok
                launch = raw["launch"]::AbstractDict
                @test launch["threads"] == "1"
                @test "SECRET_TOKEN" in String.(launch["dropped"])
                infos = filter(r -> r.level == Test.Logging.Info, logs)
                @test length(infos) == 1
                @test occursin(
                    "dropped $(length(report.dropped)) environment variables not on the allowlist",
                    infos[1].message
                )
                @test !occursin("SECRET_TOKEN", infos[1].message)
                @test !occursin("nope", infos[1].message)
                debugs = filter(r -> r.level == Test.Logging.Debug, logs)
                @test length(debugs) == 1
                names = String(_log_kw(debugs[1], :names))
                @test occursin("SECRET_TOKEN", names)
                @test !occursin("nope", names)
            end
            @test pwd() == parent_pwd
            body = read(marker, String)
            @test occursin(
                "pwd=$(DistSSHRun._detached_launch_dir(nothing, proj))",
                body
            )
            @test occursin("n=1", body)
            @test occursin("ni=0", body)
            @test occursin("secret=false", body)
            @test occursin("home=true", body)
            @test occursin("custom=", body)
            @test !occursin("custom=kept", body)

            withenv(
                "SECRET_TOKEN" => "nope",
                "CUSTOM_JOB_PATH" => "kept"
            ) do
                _, detached = _capture_detached_env_log() do
                    DistSSHRun.execute!(
                        :go,
                        script, String[]; head_slots = 1,
                        detached = true,
                        project = proj,
                        quiet = true,
                        stdout = devnull,
                        stderr = devnull,
                        dir = parent_pwd,
                        threads = :unset,
                        env_allow = :all
                    )
                end
                result = wait(detached)
                @test result.ok
                report = DistSSHRun.detached_launch(detached)
                @test report.threads == "unset"
                @test report.dir == DistSSHRun._detached_launch_dir(parent_pwd, proj)
                @test "CUSTOM_JOB_PATH" ∉ report.dropped
                @test "SECRET_TOKEN" in report.dropped
            end
            @test pwd() == parent_pwd
            restored = read(marker, String)
            @test occursin(
                "pwd=$(DistSSHRun._detached_launch_dir(parent_pwd, proj))",
                restored
            )
            @test occursin("custom=kept", restored)
            @test occursin("secret=false", restored)

            marker_snap = joinpath(proj, "launch_snap.txt")
            script_snap = joinpath(proj, "job_snap.jl")
            write(
                script_snap,
                """
                open($(repr(marker_snap)), "w") do io
                    println(io, "ok")
                end
                """
            )
            _, kp_snap = _capture_detached_env_log() do
                DistSSHRun.execute!(
                    :go,
                    script_snap, String[]; head_slots = 1,
                    detached = true,
                    project = proj,
                    quiet = true,
                    ship_id = "20260101T000000Z-aaaaaa",
                    stdout = devnull,
                    stderr = devnull
                )
            end
            result_snap = wait(kp_snap)
            @test result_snap.ok
            @test isfile(marker_snap)
        end
    end

    @testset "writer major.minor owns run.toml (not schema)" begin
        raw = Dict{String, Any}(
            "schema" => 1,
            "writer" => "DistSSHRun 0.1.0",
            "kind" => "ride",
        )
        @test !DistSSHRun._kit_run_toml_owned(raw)
        ok = Dict{String, Any}(
            "writer" => DistSSHRun.run_record_writer(),
            "kind" => "go",
        )
        @test DistSSHRun._kit_run_toml_owned(ok)
    end

end
