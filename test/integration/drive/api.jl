using Test

# Same project when the strings match, or when both paths exist and `realpath`
# agrees. `active_project()` sometimes spells the file, sometimes the directory.
function _api_project_same(left, right)::Bool
    left == right && return true
    (left isa AbstractString && right isa AbstractString) || return false
    (ispath(left) && ispath(right)) || return false
    return realpath(left) == realpath(right)
end

# Oracle: `drive!(…; head_workers = 2)` runs the smoke driver in this process.
# CLI child is `local.jl`. Not SSH.
#
# `unit/DistSSHRun/drive.jl` may already have included a driver into `Main`.
# Every in-process `drive!` / `run_drive_parsed!` here uses `reuse_main=true`.
# Later files (e.g. `integration/drive/execute.jl`) share that `Main`.

@testset "drive! l:N" begin
    fixture = _fixture("drive_local_smoke.jl")
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveApiSmoke")
        script = joinpath(proj, "job.jl")
        cp(fixture, script; force = true)
        # `:quiet` sends driver stdout to the kit log only. Use `:verbose` so
        # SMOKE_OK is on the captured stream (same string as CLI `local.jl`).
        prev_v = DistSSHRun.kit_verbosity()
        saved_raw = Base.ACTIVE_PROJECT[]
        saved_project = Base.active_project()
        saved_load = copy(Base.load_path())
        env_keys = (
            "DISTSSH_PROJECT_ROOT",
            "DISTSSH_REMOTE_PROJECT_ROOT",
            "DISTSSH_OUTPUT_DIR",
            "DISTSSH_INTERNAL_RUNNER",
        )
        saved_env = Dict(k => get(ENV, k, nothing) for k in env_keys)
        try
            _forget_driver_main!()
            mktemp() do out_path, out_io
                mktemp() do err_path, err_io
                    result = redirect_stdout(out_io) do
                        redirect_stderr(err_io) do
                            DistSSHRun.drive!(
                                script; head_workers = 2,
                                project = proj,
                                verbosity = :verbose,
                                reuse_main = true
                            )
                        end
                    end
                    flush(out_io)
                    flush(err_io)
                    out = read(out_path, String)
                    err = read(err_path, String)
                    @test result.ok
                    @test result.exit_code == 0
                    @test occursin("DISTSSH_RUNNER_SMOKE_OK nw=2", out)
                    # No explicit output_dir=/log_dir= — still resolved (not the raw `nothing` kwarg).
                    @test result.output_dir !== nothing
                    @test result.log_dir !== nothing
                    # Heartbeat must not redefine master helpers (warn-overwrite).
                    @test !occursin("overwritten", err)
                    @test !isdefined(Main, :stop_heartbeat_monitor)
                    @test !isdefined(Main, :start_heartbeat_monitor)
                end
            end
            @testset "active project unchanged after drive! (Run #184/#185)" begin
                @test Base.ACTIVE_PROJECT[] === saved_raw
                @test _api_project_same(Base.active_project(), saved_project)
            end
            @test Dict(k => get(ENV, k, nothing) for k in env_keys) == saved_env
        finally
            DistSSHRun.set_kit_verbosity!(prev_v)
            # Safety net if the library restore fails. Production writes this
            # slot itself, including `nothing`.
            Base.ACTIVE_PROJECT[] = saved_raw
            for (k, v) in saved_env
                if v === nothing
                    delete!(ENV, k)
                else
                    ENV[k] = v
                end
            end
        end
        @test _api_project_same(Base.active_project(), saved_project)
        @test Base.load_path() == saved_load
    end
end

@testset "drive restores env and active project on error and interrupt (#185)" begin
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveRestore")
        saved_raw = Base.ACTIVE_PROJECT[]
        prev_v = DistSSHRun.kit_verbosity()
        try
            withenv(
                "DISTSSH_PROJECT_ROOT" => "prior-root",
                "DISTSSH_REMOTE_PROJECT_ROOT" => "",
                "DISTSSH_OUTPUT_DIR" => nothing,
                "DISTSSH_INTERNAL_RUNNER" => nothing
            ) do
                Base.ACTIVE_PROJECT[] = nothing
                bad = joinpath(proj, "bad.jl")
                write(bad, "error(\"drive-boom\")\n")
                err = redirect_stdout(devnull) do
                    redirect_stderr(devnull) do
                        try
                            DistSSHRun.drive!(
                                bad;
                                project = proj,
                                verbosity = :quiet,
                                enable_log = false,
                                reuse_main = true
                            )
                            nothing
                        catch e
                            e
                        end
                    end
                end
                @test err isa LoadError
                @test Base.ACTIVE_PROJECT[] === nothing
                @test get(ENV, "DISTSSH_PROJECT_ROOT", "") == "prior-root"
                @test get(ENV, "DISTSSH_REMOTE_PROJECT_ROOT", "missing") == ""
                @test !haskey(ENV, "DISTSSH_OUTPUT_DIR")
                @test !haskey(ENV, "DISTSSH_INTERNAL_RUNNER")

                script = joinpath(proj, "stop.jl")
                write(script, "function main()\n    throw(InterruptException())\nend\n")
                session = DistSSHRun.DistSSHSession(
                    project = proj,
                    workers = String[],
                    quiet = true,
                    verbosity = :quiet
                )
                parsed = DistSSHRun.drive_parsed_from_session(
                    session,
                    script;
                    workers = DistSSHRun.WorkerPlan(1, Dict{String, Int}()),
                    enable_log = false,
                    skip_hash_check = true,
                    reuse_main = true
                )
                got = redirect_stdout(devnull) do
                    redirect_stderr(devnull) do
                        try
                            DistSSHRun.run_drive_parsed!(parsed; project_root = proj)
                            nothing
                        catch e
                            e
                        end
                    end
                end
                @test got isa InterruptException
                @test Base.ACTIVE_PROJECT[] === nothing
                @test get(ENV, "DISTSSH_PROJECT_ROOT", "") == "prior-root"
                @test get(ENV, "DISTSSH_REMOTE_PROJECT_ROOT", "missing") == ""
                @test !haskey(ENV, "DISTSSH_OUTPUT_DIR")
                @test !haskey(ENV, "DISTSSH_INTERNAL_RUNNER")
            end
        finally
            Base.ACTIVE_PROJECT[] = saved_raw
            DistSSHRun.set_kit_verbosity!(prev_v)
        end
    end
end

# A script that defines `init_output_dir!` leaves that function in `Main`.
# The next in-process `drive!` of a script that does not define it must
# allocate its own directory, including when the previous directory now has files.
@testset "drive! ignores a leftover init_output_dir!" begin
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveLeftoverInit")
        filled = joinpath(proj, "output")
        with_init = joinpath(proj, "with_init.jl")
        write(
            with_init, """
            function init_output_dir!(_)
                dest = joinpath(@__DIR__, "output")
                mkpath(dest)
                ENV["DISTSSH_OUTPUT_DIR"] = dest
                return nothing
            end
            function main()
                write(joinpath(ENV["DISTSSH_OUTPUT_DIR"], "filled.txt"), "x")
                println("DISTSSH_INIT_RAN")
                return nothing
            end
            """
        )
        no_init = joinpath(proj, "no_init.jl")
        write(
            no_init, """
            function main()
                println("DISTSSH_NO_INIT_OUTPUT")
                return nothing
            end
            """
        )
        prev_v = DistSSHRun.kit_verbosity()
        try
            first = redirect_stdout(devnull) do
                redirect_stderr(devnull) do
                    DistSSHRun.drive!(
                        with_init; head_workers = 1,
                        project = proj,
                        verbosity = :quiet,
                        enable_log = false,
                        reuse_main = true
                    )
                end
            end
            @test first.ok
            @test first.output_dir == DistSSHRun.canonical_local_path(filled)
            @test isfile(joinpath(filled, "filled.txt"))
            delete!(ENV, "DISTSSH_OUTPUT_DIR")
            second = redirect_stdout(devnull) do
                redirect_stderr(devnull) do
                    DistSSHRun.drive!(
                        no_init; head_workers = 1,
                        project = proj,
                        verbosity = :quiet,
                        enable_log = false,
                        reuse_main = true
                    )
                end
            end
            @test second.ok
            @test second.exit_code == 0
            @test second.output_dir !== nothing
            @test second.output_dir != DistSSHRun.canonical_local_path(filled)
        finally
            DistSSHRun.set_kit_verbosity!(prev_v)
            delete!(ENV, "DISTSSH_OUTPUT_DIR")
        end
    end
end

# Each driver hook stays in `Main` after its script. A later in-process `drive!`
# runs only the hooks its own script defines. A hook added to
# `_drive_script_hook_signatures` needs a definition here.
@testset "drive! runs only this script's hooks" begin
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveLeftoverHooks")
        hooks = keys(DistSSHRun._drive_script_hook_signatures(String[]))
        marker(hook) = joinpath(proj, "RAN_$(hook)")
        args = Dict(:init_output_dir! => "_")
        scripts = Pair{String, Vector{Symbol}}[]
        for hook in hooks
            path = joinpath(proj, "with_$(hook).jl")
            write(
                path, """
                function $(hook)($(get(args, hook, "")))
                    touch($(repr(marker(hook))))
                    return nothing
                end
                $(hook === :main ? "" : "main() = nothing")
                """
            )
            push!(scripts, path => [hook])
        end
        bare = joinpath(proj, "bare.jl")
        write(bare, "main() = nothing\n")
        push!(scripts, bare => Symbol[])
        prev_v = DistSSHRun.kit_verbosity()
        try
            for (script, defined) in scripts
                foreach(h -> rm(marker(h); force = true), hooks)
                res = redirect_stdout(devnull) do
                    redirect_stderr(devnull) do
                        DistSSHRun.drive!(
                            script; head_workers = 1,
                            project = proj,
                            verbosity = :quiet,
                            enable_log = false,
                            reuse_main = true
                        )
                    end
                end
                delete!(ENV, "DISTSSH_OUTPUT_DIR")
                @test res.ok
                @test [h for h in hooks if isfile(marker(h))] == defined
            end
            # Each of these is refused before a worker starts, also while the `main` of an earlier script is loaded.
            other = joinpath(proj, "other.jl")
            for (text, said) in (
                    "x = 1\n" => "defines no `main()`",
                    "if abspath(PROGRAM_FILE) == @__FILE__\n    main() = nothing\nend\n" => "defines no `main()`",
                    "main(args) = nothing\n" => "defines `main`, but not with the arguments",
                    "main() = nothing\ninit_output_dir!(a, b, c, d) = nothing\n" => "`init_output_dir!(args)`",
                    "main() = nothing\nprepare_workers!(a) = nothing\n" => "`prepare_workers!()`",
                )
                foreach(h -> rm(marker(h); force = true), hooks)
                write(other, text)
                err = redirect_stdout(devnull) do
                    redirect_stderr(devnull) do
                        try
                            DistSSHRun.drive!(
                                other; head_workers = 1, project = proj, verbosity = :quiet,
                                enable_log = false, reuse_main = true,
                            )
                            ""
                        catch e
                            sprint(showerror, e)
                        end
                    end
                end
                delete!(ENV, "DISTSSH_OUTPUT_DIR")
                @test occursin(said, err)
                @test !any(h -> isfile(marker(h)), hooks)
                @test DistSSHRun.nprocs() == 1
            end
        finally
            DistSSHRun.set_kit_verbosity!(prev_v)
            delete!(ENV, "DISTSSH_OUTPUT_DIR")
        end
    end
end

# `main = make_main(path)` rebinds a closure whose type, and so `Method`, is unchanged.
@testset "drive hook selection sees a rebound closure" begin
    make_main(path) = () -> path
    a, b = make_main("a"), make_main("b")
    m = first(methods(a, Tuple{}))
    @test first(methods(b, Tuple{})) === m
    before = (main = (a, m),)
    @test DistSSHRun._drive_script_hooks(before, (main = (b, m),)).main === m
    @test DistSSHRun._drive_script_hooks(before, before).main === nothing
    @test DistSSHRun._drive_script_hooks((main = nothing,), (main = nothing,)).main === nothing
end

@testset "init_output_dir! lookup uses the definition world" begin
    # Tracked fixture: JETLS executes this `@testset` as top-level and cannot
    # `include` a path that only exists after `mktempdir` + `write`.
    path = _fixture("drive_init_output.jl")
    args = String[]
    lookup() = DistSSHRun._drive_script_hook_bindings(args).init_output_dir!
    before = lookup()
    redirect_stderr(devnull) do
        Base.include(Main, path)
    end
    mktemp() do err_path, err_io
        after = redirect_stderr(err_io) do
            lookup()
        end
        flush(err_io)
        @test after isa Tuple{Function, Method}
        @test after !== before
        @test !occursin("prior to its definition", read(err_path, String))
    end
end

@testset "a worker that dies during main is named" begin
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveLostWorker")
        script = joinpath(proj, "job.jl")
        write(
            script, """
            using Distributed
            function main()
                w = last(workers())
                pid = remotecall_fetch(getpid, w)
                run(`kill -9 \$pid`)
                return remotecall_fetch(sleep, w, 60)
            end
            """
        )
        out, logs = joinpath(proj, "out"), joinpath(proj, "logs")
        prev = DistSSHRun.kit_verbosity()
        err = Ref{Any}(nothing)
        said, _ = try
            _capture_stderr() do
                try
                    DistSSHRun.drive!(
                        script; head_workers = 2, project = proj, output_dir = out, log_dir = logs,
                        verbosity = :quiet, reuse_main = true
                    )
                catch e
                    err[] = e
                end
            end
        finally
            DistSSHRun.set_kit_verbosity!(prev)
        end
        @test DistSSHRun._is_worker_exit(err[])
        line = r"Worker \d+ on parent is no longer in the run: .* \(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\)"
        @test count(line, said) == 1
        log = only(filter(f -> endswith(f, ".log"), readdir(logs; join = true)))
        @test count(line, read(log, String)) == 1
        row = only(DistSSHRun.drive_host_status(out))
        @test (row.workers, row.lost) == (1, 1)
    end
end

@testset "the log has the error that ended the run" begin
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveLogError")
        script = joinpath(proj, "job.jl")
        write(script, "stop_here() = error(\"no more rows\")\nmain() = stop_here()\n")
        logs = joinpath(proj, "logs")
        prev = DistSSHRun.kit_verbosity()
        try
            redirect_stdio(; stdout = devnull, stderr = devnull) do
                @test_throws "no more rows" DistSSHRun.drive!(
                    script; head_workers = 1, project = proj, log_dir = logs,
                    verbosity = :quiet, reuse_main = true
                )
            end
        finally
            DistSSHRun.set_kit_verbosity!(prev)
        end
        log = read(only(filter(endswith(".log"), readdir(logs; join = true))), String)
        # Once, and with the place in the script.
        @test count("ERROR: no more rows", log) == 1
        @test occursin("stop_here", log)

        # `go`: a script outside of the project.
        batch = joinpath(proj, "batch")
        redirect_stdio(; stdout = devnull, stderr = devnull) do
            @test_throws "script must be inside project" DistSSHRun.go!(
                _fixture("drive_local_smoke.jl"); head_slots = 1, project = proj, output_dir = batch, quiet = true
            )
        end
        log = read(only(filter(endswith(".log"), readdir(batch; join = true))), String)
        @test count(r"ERROR: .*script must be inside project", log) == 1

        # `setup`: every mode runs in here.
        steps = joinpath(proj, "setup-logs")
        redirect_stdio(; stdout = devnull, stderr = devnull) do
            @test_throws "no host answered" DistSSHRun.with_kit_setup_progress(steps, "check") do
                error("no host answered")
            end
        end
        log = read(only(filter(endswith(".log"), readdir(steps; join = true))), String)
        @test count("ERROR: no host answered", log) == 1
    end
end
