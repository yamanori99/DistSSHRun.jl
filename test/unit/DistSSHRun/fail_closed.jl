using Test

# Oracle: fail-closed paths that had no test at the DistSSHRun layer.
# - `DistSSHRun.juliaup_status_lines` defaults to `strict=true`
#   (DistSSHUp's own default is `strict=false`), and `juliaup_verb_remotes`
#   with verb `status` counts an unreadable host as failed.
# - `pool` CLI exits 1 when a listed host fails the probe.
# Fake ssh only.

@testset "fail closed" begin
    prev_ni = DistSSHRun.kit_noninteractive()
    prev_verb = DistSSHRun.kit_verbosity()
    try
        @testset "juliaup status is strict by default" begin
            _with_tempdir() do state_dir
                env = merge(
                    _fake_setup_remote_env(state_dir),
                    Dict("DISTSSH_TEST_SSH_FAIL" => "1"),
                )
                withenv(env...) do
                    _apply_quiet_setup_session!()
                    err = try
                        DistSSHRun.juliaup_status_lines("status-host")
                        nothing
                    catch e
                        e
                    end
                    @test err isa Exception
                    @test occursin("Permission denied", sprint(showerror, err))
                    @test DistSSHRun.juliaup_status_lines("status-host"; strict = false) == String[]
                    result = redirect_stdout(devnull) do
                        redirect_stderr(devnull) do
                            DistSSHRun.juliaup_verb_remotes(["status-host"]; verb = "status")
                        end
                    end
                    @test result.failed == 1
                    @test result.succeeded == 0
                    @test !result.hosts[1].ok
                end
            end
            _with_tempdir() do d
                withenv(
                    "DISTSSH_TEST" => "1",
                    "DISTSSH_TEST_LOCAL_JULIAUP" => joinpath(d, "missing"),
                ) do
                    err = try
                        DistSSHRun.juliaup_status_lines("parent")
                        nothing
                    catch e
                        e
                    end
                    @test err isa Exception
                    @test occursin("juliaup not found", sprint(showerror, err))
                end
            end
        end

        @testset "pool CLI exits 1 when a host fails" begin
            _with_tempdir() do proj
                write(joinpath(proj, "Project.toml"), "name = \"PoolHost\"\n")
                _with_tempdir() do state_dir
                    env = merge(
                        _fake_setup_remote_env(state_dir),
                        Dict(
                            "DISTSSH_PROJECT_ROOT" => proj,
                            "DISTSSH_REMOTE_PROJECT_ROOT" => "/fake/remote/PoolHost",
                            "DISTSSH_TEST_POOL_MEM" => "8589934592",
                            "DISTSSH_TEST_POOL_NCPU" => "8",
                            "DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE" => "",
                        ),
                    )
                    function run_pool(extra)
                        return withenv(merge(env, extra)...) do
                            mktemp() do out_path, out_io
                                code = redirect_stdin(devnull) do
                                    redirect_stdout(out_io) do
                                        redirect_stderr(out_io) do
                                            DistSSHRun.run_pool(["host1"])
                                        end
                                    end
                                end
                                flush(out_io)
                                return code, read(out_path, String)
                            end
                        end
                    end
                    code_ok, _ = run_pool(Dict{String, String}())
                    @test code_ok == 0
                    code_bad, out_bad = run_pool(Dict("DISTSSH_TEST_SSH_FAIL" => "1"))
                    @test code_bad == 1
                    @test occursin("unreachable", out_bad)
                end
            end
        end
    finally
        DistSSHRun.set_kit_noninteractive!(prev_ni)
        DistSSHRun.set_kit_verbosity!(prev_verb)
    end
end
