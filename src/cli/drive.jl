#!/usr/bin/env julia
"""
`julia -m DistSSHKit drive` — run a driver on local/SSH workers, then collect remote outputs.

  julia --project=. -m DistSSHKit drive
  julia --project=. -m DistSSHKit drive --head-workers 9 '10*host1' script.jl
  julia --project=. -m DistSSHKit drive --collect-missing data/out host1 host2

See `--help`.
"""

# `find_package` is nothing when this environment does not provide DistSSHRun.
# Any other import failure (precompile, `__init__`) propagates.
if !isdefined(@__MODULE__, :DistSSHRun)
    if get(ENV, "DIST_SSH_KIT_CLI_INCLUDE", "") == "1"
        import DistSSHRun
    elseif Base.find_package("DistSSHRun") === nothing
        include(joinpath(@__DIR__, "_checkout.jl"))
        try
            _include_checkout_run()
            import DistSSHRun
        catch err
            _checkout_report(err, @__FILE__)
        end
    else
        import DistSSHRun
    end
end
include(joinpath(@__DIR__, "drive", "_using.jl"))

function _restore_drive_args!(original_args::Vector{String})
    empty!(ARGS)
    return append!(ARGS, original_args)
end

function drive_main()::Cint
    return DistSSHRun.DistSSHBase.with_cli_exit() do
        original_args = copy(ARGS)
        try
            # CLI: the frame throws `_DriveProcessInterrupt` after cleanup.
            return DistSSHRun._drive_frame(; cli = true) do
                return _drive_main_body(original_args)
            end
        finally
            _restore_drive_args!(original_args)
        end
    end
end

function _drive_main_body(original_args::Vector{String})::Cint
    try
        parsed = DistSSHRun.DistSSHBase.cli_parse(() -> parse_drive_args(ARGS))
        return run_drive_parsed!(
            parsed;
            original_args = original_args,
            project_root = cli_project_root(@__DIR__),
        )
    catch e
        if e isa ArgumentError
            DistSSHRun._report_manifest_refusal(e) || DistSSHRun.print_cli_error(e.msg)
            return Cint(1)
        end
        rethrow()
    end
end

if get(ENV, "DIST_SSH_KIT_CLI_INCLUDE", "") != "1" &&
        !isempty(PROGRAM_FILE) &&
        abspath(PROGRAM_FILE) == abspath(@__FILE__)
    try
        exit(drive_main())
    catch e
        DistSSHRun._cli_finish_interrupt(e)
        rethrow()
    end
end
