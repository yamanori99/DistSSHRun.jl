using Distributed
using DistSSHRun
using Test

_host_env_message(f) =
try
    f()
    ""
catch e
    sprint(showerror, e)
end

@testset "environment variables that a host does not have" begin
    # Names that no shell and no CI has.
    a, b, c = ("DSR_TEST_$(x)" for x in ("A", "B", "C"))

    @testset "names that the code reads" begin
        mktempdir() do d
            mkpath(joinpath(d, "src"))
            mkpath(joinpath(d, "more"))
            write(
                joinpath(d, "src", "P.jl"),
                """
                module P
                # ENV["COMMENT"]
                one() = parse(Float64, get(ENV, "R_GET", "1.0"))
                two() = haskey(Base.ENV, "R_HASKEY")
                set() = ENV["ONLY_SET"] = ENV["R_REF"]
                text() = "ENV[\\"TEXT\\"]"
                k = "COMPUTED"
                three() = ENV[k]
                end
                """,
            )
            write(joinpath(d, "more", "a.jl"), "\"R_IN\" in keys(ENV)\nget(ENV, \"R_DO\") do\n    1\nend\n")
            write(joinpath(d, "more", "b.jl"), "include(\"a.jl\")\nx = \"v = \$(ENV[\"R_STRING\"])\"\n")
            script = joinpath(d, "job.jl")
            write(script, "include(joinpath(@__DIR__, \"more\", \"b.jl\"))\nget!(ENV, \"R_GET!\", \"1\")\n")
            found = DistSSHRun._env_names_read(d, script)
            @test sort!(collect(keys(found))) ==
                ["R_DO", "R_GET", "R_GET!", "R_HASKEY", "R_IN", "R_REF", "R_STRING"]
            @test found["R_GET"] == joinpath("src", "P.jl") * ":3"
            @test found["R_DO"] == joinpath("more", "a.jl") * ":2"
            # A script that is only on the hosts, and a file that Julia cannot parse.
            @test haskey(DistSSHRun._env_names_read(d, joinpath(d, "none.jl")), "R_GET")
            write(script, "get(ENV, \"R_FIRST\", 1)\nfunction (")
            @test haskey(DistSSHRun._env_names_read(d, script), "R_FIRST")
        end
    end

    @testset "names of --env" begin
        @test DistSSHRun.forward_env_names([a, b, a]) == [a, b]
        for (name, why) in (
                "$(a)=1" => "pass --env $(a)",
                "a b" => "needs the name",
                "HOME" => "cannot send HOME",
                "JULIA_PROJECT" => "cannot send JULIA_PROJECT",
                "DISTSSH_JOB_ID" => "cannot send DISTSSH_JOB_ID",
                "OMP_NUM_THREADS" => "cannot send OMP_NUM_THREADS",
            )
            @test occursin(why, _host_env_message(() -> DistSSHRun.forward_env_names([name])))
        end
        withenv(a => nothing) do
            msg = _host_env_message(() -> DistSSHRun.with_forward_env(() -> nothing, [a]))
            @test occursin("--env $(a): not set here", msg)
        end
        value = "it's 1 \$HOME"
        withenv(a => value) do
            DistSSHRun.with_forward_env([a]) do
                @test DistSSHRun._forward_env_pairs() == [a => value]
                inner = DistSSHRun._go_remote_slot_shell_inner("/r", "slot", "job.jl", String[], "julia", 1)
                # Other users of the host can read a command line.
                @test !occursin(a, inner)
            end
            @test isempty(DistSSHRun._forward_env_pairs())
        end
    end

    @testset "options" begin
        id = ["--env", a, "--env", b]
        @test DistSSHRun.parse_go_args([id; "--head-slots"; "1"; "job.jl"]).forward_env == [a, b]
        @test DistSSHRun.parse_go_args(["--head-slots", "1", "job.jl", "--env", a]).script_args == ["--env", a]
        parsed = DistSSHRun.parse_drive_args([id; "--head-workers"; "1"; "job.jl"])
        @test parsed.forward_env == [a, b]
        for kind in (:go, :drive)
            p = kind === :go ? DistSSHRun.parse_go_args([id; "--head-slots"; "1"; "job.jl"]) : parsed
            @test DistSSHRun.execute_kwargs_from_parsed(p; kind = kind)[:forward_env] == [a, b]
            env = DistSSHRun.execute_envelope(kind, "job.jl", ["1*h"]; forward_env = [a])
            @test DistSSHRun.execute_kwargs_from_envelope(env)[:forward_env] == [a]
        end
        mktempdir() do d
            session = DistSSHRun.DistSSHSession(project = d, workers = String[])
            api = DistSSHRun.drive_parsed_from_session(
                session, "job.jl";
                workers = DistSSHRun.WorkerPlan(1, Dict{String, Int}()), forward_env = [a], isolated = true,
            )
            @test DistSSHRun.parse_drive_args(DistSSHRun.drive_api_isolated_argv(api)).forward_env == [a]
            for kind in (:go, :drive)
                path = DistSSHRun.write_detached_job_blob!(
                    joinpath(d, String(kind)), kind, "job.jl", ["1*h"], String[], d; forward_env = [a],
                )
                blob = DistSSHRun.read_detached_job_blob(path)
                @test DistSSHRun.execute_kwargs_from_job_blob(blob)[:forward_env] == [a]
                back = kind === :go ? DistSSHRun.go_parsed_from_detached_job_blob(blob) :
                    DistSSHRun.drive_parsed_from_detached_job_blob(blob)
                @test back.forward_env == [a]
            end
        end
    end

    @testset "a worker without the variable" begin
        mktempdir() do d
            script = joinpath(d, "job.jl")
            write(script, "x = get(ENV, $(repr(a)), \"1\")\ny = get(ENV, $(repr(b)), \"1\")\n")
            pids = Int[]
            try
                withenv(a => "2", b => nothing) do
                    append!(pids, addprocs(1; exeflags = `--startup-file=no`))
                    # The worker has it: nothing to say. `b` is not set here either.
                    @test DistSSHRun.verify_workers_env!(d, script) === nothing
                    remotecall_fetch(Core.eval, only(pids), Main, :(delete!(ENV, $(a)); nothing))
                    msg = _host_env_message(() -> DistSSHRun.verify_workers_env!(d, script))
                    @test occursin("$(a) (read at job.jl:1)", msg)
                    @test occursin("--env $(a)", msg)
                    @test occursin("unset $(a)", msg)
                    @test !occursin(b, msg)
                end
            finally
                isempty(pids) || rmprocs(pids)
            end
        end
    end

    @testset "the value reaches the worker over its connection" begin
        pids = Int[]
        value = "it's 1\n\$HOME é"
        try
            append!(pids, addprocs(1; exeflags = `--startup-file=no`))
            withenv(a => value) do
                DistSSHRun.with_forward_env(() -> DistSSHRun._send_forward_env!(pids), [a])
            end
            @test remotecall_fetch(Core.eval, only(pids), Main, :(ENV[$(a)])) == value
        finally
            isempty(pids) || rmprocs(pids)
        end
    end

    @testset "a detached run" begin
        mktempdir() do d
            script = joinpath(d, "job.jl")
            write(script, "x = get(ENV, $(repr(a)), \"1\")\n")
            child(; kw...) = DistSSHRun._detached_child_env(
                ENV, Dict{String, String}();
                threads = :inherit, env = nothing, launch_dir = d, source = nothing, kw...,
            )
            withenv(a => "2", c => "3") do
                without = child(; env_allow = nothing)
                @test a in without.dropped
                msg = _host_env_message(
                    () -> DistSSHRun._reject_dropped_env_reads!(without.dropped, d, script),
                )
                @test occursin("a detached run does not get them", msg)
                @test occursin("$(a) (read at job.jl:1)", msg)
                # Dropped, but the code does not read it.
                @test !occursin(c, msg)
                for allow in (nothing, [c], :all)
                    with = child(; env_allow = DistSSHRun._detached_allow_with(allow, [a]))
                    @test with.env[a] == "2"
                    @test DistSSHRun._reject_dropped_env_reads!(with.dropped, d, script) === nothing
                end
            end
        end
    end
end
