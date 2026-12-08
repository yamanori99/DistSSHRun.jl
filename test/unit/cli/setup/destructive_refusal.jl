using Test

# Oracle: in-process `setup delete` / `setup prune` with the fake ssh double.
# A yes flag or `DISTSSH_YES=1` without `--confirm-path` exits 2 and the
# double logs no ssh call. With a matching `--confirm-path` the same double
# logs calls, so an empty log means the command stopped before SSH.

@testset "setup delete and prune refuse yes without confirm path" begin
    prev_ni = DistSSHRun.kit_noninteractive()
    prev_verb = DistSSHRun.kit_verbosity()
    try
        remote = "~/dsk-refusal/App"

        function _setup_capture(args)
            mktemp() do out_path, out_io
                mktemp() do err_path, err_io
                    code = withenv("DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE" => "") do
                        redirect_stdin(devnull) do
                            redirect_stdout(out_io) do
                                redirect_stderr(err_io) do
                                    DistSSHRun.setup(args)
                                end
                            end
                        end
                    end
                    flush(out_io)
                    flush(err_io)
                    return code, read(out_path, String) * read(err_path, String)
                end
            end
        end

        # `(exit code, output, logged ssh scripts)` for one `setup` run.
        function _run_logged(args; yes_env::Bool)
            _with_tempdir() do proj
                _write_host_project!(proj, "RefusalHost")
                _with_tempdir() do state_dir
                    log = joinpath(state_dir, "ssh.log")
                    env = merge(
                        _fake_setup_remote_env(state_dir),
                        Dict(
                            "DISTSSH_PROJECT_ROOT" => proj,
                            "DISTSSH_TEST_SSH_LOG" => log,
                        ),
                    )
                    env["DISTSSH_YES"] = yes_env ? "1" : ""
                    code, out = withenv(env...) do
                        _setup_capture(args)
                    end
                    logged = isfile(log) ? read(log, String) : ""
                    return code, out, logged
                end
            end
        end

        @testset "refused: $(join(args, ' ')) (DISTSSH_YES=$(yes_env ? 1 : "unset"))" for (args, yes_env) in (
                (["prune", "--yes", "--deploy-root", remote, "host1"], false),
                (["prune", "-y", "--deploy-root", remote, "host1"], false),
                (["delete", "-y", "--deploy-root", remote, "host1"], false),
                (["delete", "--deploy-root", remote, "host1"], true),
                (["prune", "--deploy-root", remote, "host1"], true),
            )
            code, out, logged = _run_logged(args; yes_env)
            @test code == 2
            @test occursin("do not authorize setup delete or setup prune", out)
            @test occursin("--confirm-path", out)
            @test isempty(logged)
            @test !occursin("Delete complete", out)
            @test !occursin("Would remove", out)
        end

        @testset "control: matching confirm path reaches the double ($mode)" for mode in ("delete", "prune")
            args = [mode, "--deploy-root", remote, "--confirm-path", remote, "host1"]
            code, out, logged = _run_logged(args; yes_env = true)
            @test !occursin("do not authorize", out)
            @test !isempty(logged)
        end
    finally
        DistSSHRun.set_kit_noninteractive!(prev_ni)
        DistSSHRun.set_kit_verbosity!(prev_verb)
    end
end
