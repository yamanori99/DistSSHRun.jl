using Base.CoreLogging: ConsoleLogger, with_logger
using Test
using DistSSHRun

const _EMPTY_HEARTBEAT_ENV = DistSSHRun.ProcessEnv(Dict{String, String}())

@testset "drive heartbeat policy" begin
    @testset "parse_drive_args env opt-in requires deadline at runtime" begin
        parsed = DistSSHRun.parse_drive_args(
            String["--unsafe-master-silence-exit", "--head-workers", "1", "script.jl"]
        )
        @test parsed.unsafe_master_silence_exit
        @test_throws ArgumentError begin
            DistSSHRun.resolve_drive_heartbeat_policy(
                env = _EMPTY_HEARTBEAT_ENV,
                self_exit = parsed.unsafe_master_silence_exit
            )
        end
    end

    @testset "the warning about master silence is printed once" begin
        function said(policy)
            return mktemp() do path, io
                with_kit_verbosity(:verbose) do
                    redirect_stdio(; stdout = io, stderr = io) do
                        with_logger(ConsoleLogger(io)) do
                            DistSSHRun.write_heartbeat_startup_summary!(policy)
                        end
                    end
                end
                flush(io)
                return read(path, String)
            end
        end
        on = DistSSHRun.resolve_drive_heartbeat_policy(
            env = DistSSHRun.ProcessEnv(Dict("DISTSSH_HEARTBEAT_DEADLINE_SEC" => "11")),
            self_exit = true
        )
        line = DistSSHRun._heartbeat_unsafe_summary_line(on.interval, on.deadline)
        @test count(line, said(on)) == 1
    end

    @testset "provenance heartbeat table" begin
        DistSSHRun._reset_run_provenance!(pwd())
        pol = DistSSHRun.resolve_drive_heartbeat_policy(
            env = DistSSHRun.ProcessEnv(
                Dict(
                    "DISTSSH_HEARTBEAT_DEADLINE_SEC" => "11"
                )
            ),
            self_exit = true
        )
        DistSSHRun.record_heartbeat_provenance!(pol)
        prov = DistSSHRun.assemble_provenance()
        @test prov["heartbeat"]["self_exit"] == true
        @test prov["heartbeat"]["deadline_sec"] == 11.0
        pol_off = DistSSHRun.resolve_drive_heartbeat_policy(
            env = _EMPTY_HEARTBEAT_ENV,
            self_exit = false
        )
        DistSSHRun.record_heartbeat_provenance!(pol_off)
        prov2 = DistSSHRun.assemble_provenance()
        @test prov2["heartbeat"]["self_exit"] == false
        @test !haskey(prov2["heartbeat"], "deadline_sec")
    end
end
