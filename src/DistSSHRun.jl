"""
DistSSHRun — the DistSSHKit execution layer moved into this package.

One SSH run (`setup`, `go`, `drive`, `hostinfo`, `pool`, `demo`, `progress`) and the bang API (`go!`, `pool!`, `drive!`, `pipeline!`).

DistSSHKit depends on DistSSHRun and DistSSHQueue and reexports their public names. Users add DistSSHKit and run `julia -m DistSSHKit`. This package can still be added on its own. The command is then `julia -m DistSSHRun`.

Package entry: exports, version, `include`s, `main` (`@main` on Julia 1.13+).
CLI entries live under `src/cli/`; argv parsers under `src/DistSSHRun/argv/`.
"""
module DistSSHRun

using Dates
using Distributed
using Random: RandomDevice, default_rng, randstring
using Pkg
import OpenSSL_jll
import SHA
using Tar
using TOML
using Unicode

# Public surface. Prefer `julia -m DistSSHKit …` for day-to-day CLI.
#   user — go! / drive! / pool! / setup! / pipeline!
#   placement — WorkerPlan from explicit counts (head workers, N*host)
#   queue — execute!(; detached=true), parsers, paths, help chrome
#   argv wrappers `go` / `drive` stay unexported (`main` / tests)
export worker_pmap
export worker_seed
export LaunchReport
export WorkerLaunchOutcome
export LaunchIncompleteError
export launch_report_planned
export launch_report_joined
export launch_report_failures
export launch_report_usable
export launch_rank
export SEED_SCHEME
export seed_mix
export job_item_seed
export DistSSHSession
export HostResult
export SyncResult
export WorkerPlan
export host_tokens
export is_parent_host_name
export DriveResult
export HostRunResult
export DriveHostStatus
export CollectResult
export DistSSHJobResult
export DetachedProcess
export kit_run_result
export PipelineConfig
export PipelineResult
export sync!
export instantiate!
export setup!
export pool!
export ResourcePool
export HostInventory
export stored_path
export file_sha256
public check_input_manifest
export cache_file
export cache_path
export cache_relpath
export push_cache!
export cache_remote_dir
export drive!
export collect!
export pipeline!
export pipeline_config_from_env
export go!
export GoResult
export LoadedCodeMismatchError
export execute!
export allocate_output_dir
export allocate_run_dir
export kit_run_dir
export read_kit_run_toml
export result_provenance
export execute_detached_accepts
export execute_kwargs_from_parsed
export detached_launch
export kit_pid_file_running
export cancel!
export kit_result_from_dir
export drive_host_status
export parse_go_args
export parse_drive_args
export ProcessEnv, snapshot_process_env
export ssh_opts
export run_on_host
export resolve_controller_julia
export canonical_local_path
export short_path
export resolve_pkg_project_dir
export current_project_file
export local_preferences_path
export julia_sysimage_path
export julia_default_sysimage_path
export julia_sysimage_is_default
export resolve_pkg_env
export explain_script_not_found
public DoctorReport, doctor!, parse_doctor_args
public with_kit_invocation_env!
# Display helpers stay public and are not exported. DistSSHKit 0.11 drops them.
public print_pool
public print_hostinfo
public report_pipeline_errors
public report_run_errors
public report_go_errors
public show_go_usage
public show_drive_usage
public println_kit_version
public print_cli_error
public print_help_chrome
public print_help_section
public print_help_lines
public print_help_blank
public print_colored
public SPINNER_FRAMES
# `_print_colored` remains an alias of `print_colored`.


# Implementation

# Host talking lives in DistSSHBase, the juliaup verbs in DistSSHUp.
# Confirm text and progress stay in setup/juliaup.jl.
# `lib/` sits beside `src/`. A copy of `src/` alone cannot load.
let _base_src = joinpath(@__DIR__, "..", "lib", "DistSSHBase", "src", "DistSSHBase.jl")
    isfile(_base_src) || error(
        "DistSSHRun: $_base_src is missing. Copy the whole DistSSHRun package directory, including lib/, not only src/.",
    )
end
include(joinpath(@__DIR__, "..", "lib", "DistSSHBase", "src", "DistSSHBase.jl"))
include("DistSSHRun/up_module.jl")
using .DistSSHBase
import .DistSSHBase: process_start_key
import .DistSSHBase.CLI:
    CURRENT_PROGRESS,
    PROGRESS_SUSPEND,
    ProgressItem,
    ProgressState,
    cli_confirm,
    cli_println,
    print_header,
    print_warn,
    progress_done!,
    progress_latest,
    writeln_field
import .DistSSHBase: cancel!, join_explained_message, manifest_path
public join_explained_message, manifest_path
import .DistSSHBase:
    current_project_file,
    julia_default_sysimage_path,
    julia_sysimage_is_default,
    julia_sysimage_path,
    local_preferences_path
using .DistSSHBase: CliCursor, HostFacts, HostResult, OUTPUT_WIDTH, PARENT_HOST_NAME, _HOST_TOOL_NAMES,
    _ancestor_dot_git_entry, _checked_remote_dest, _ensure_posix_login_shell!, _git_absent_plain_directory,
    _git_cmd, _git_missing_head, _git_read_local,
    _host_sync_remote_shell_cmd,
    _host_tool_present, _julia_spec_is_auto, _located_project_file,
    _normalize_hint_surface,
    _path_is_under, _path_under_resolved, _print_colored, _remote_julia_path_sh,
    _remote_shell_path_word, _remote_shell_status, _remote_shell_status_parts,
    _rethrow_missing_host_tool, _scp_cmd, _ssh_cmd,
    _ssh_host_connection_args, _test_doubles_on, _throw_if_nonposix_shell,
    _truncate_ssh_message,
    cli_at_end, cli_consume!, cli_current, cli_entry, cli_heading, cli_m, cli_m_project,
    cli_match, cli_take_value!, collect_host_facts, detect_julia_path,
    display_path, ensure_remote_abs_path, explain_bare_placement_tokens,
    explain_git_work_tree_failed,
    explain_host_tool_hint, explain_host_tool_missing, explain_no_hosts, explain_pipeline_driver_missing,
    format_placement_token, get_remote_git_hash,
    get_remote_julia_version_full,
    git_work_tree,
    hosts_file_is_toml,
    is_sigint, join_explained_message, looks_like_path_host,
    parse_placement_token, posix_quote, project_driver_package_name, project_package_name,
    read_hosts_file, read_hosts_file_lines, read_machine_file_lines,
    read_toml_host_entries,
    remote_delete_root, remote_deploy_root, remote_env_project_root,
    remote_layout_path, resolve_host_path_abs,
    resolve_remote_julia, resolve_remote_project_root, rule_line, run_ssh, shield_sigint,
    split_hosts_csv, split_worker_token, ssh_addprocs_machine, summarize_ssh_error,
    throw_legacy_placement_token, throw_removed_local_flag, toml_host_ssh_dest, use_colors, validate_ssh_host,
    with_cli_entry,
    without_cancel
using .DistSSHUp: julia_version_mismatch_kind, juliaup_add_host!, juliaup_align_host!,
    juliaup_channel, juliaup_default_host!, juliaup_parent_behind_channel,
    juliaup_update_host!

include("DistSSHRun/messages/display.jl")
include("DistSSHRun/infra/output_lock.jl")
include("DistSSHRun/messages/errors.jl")
include("DistSSHRun/messages/placement.jl")
include("DistSSHRun/options/process_env.jl")
include("DistSSHRun/options/table.jl")
include("DistSSHRun/options/env_table.jl")
include("DistSSHRun/options/config.jl")
include("DistSSHRun/options/cli_consume.jl")
include("DistSSHRun/options/job_options.jl")
include("DistSSHRun/argv/session.jl")
include("DistSSHRun/infra/run_transfer_removed.jl")
include("DistSSHRun/infra/git_in_results.jl")
include("DistSSHRun/infra/programs.jl")
include("DistSSHRun/infra/remote.jl")
include("DistSSHRun/infra/launch_report.jl")
include("DistSSHRun/infra/launch.jl")
include("DistSSHRun/infra/bind_contract.jl")
include("DistSSHRun/infra/topology.jl")
include("DistSSHRun/infra/component_id.jl")
include("DistSSHRun/infra/mismatch.jl")
include("DistSSHRun/infra/loaded_identity.jl")
include("DistSSHRun/infra/left_running.jl")
include("DistSSHRun/infra/host_watch.jl")
include("DistSSHRun/infra/go_handshake.jl")
include("DistSSHRun/infra/demos.jl")
include("DistSSHRun/infra/distributed.jl")
include("DistSSHRun/infra/worker_plan.jl")
include("DistSSHRun/drive/types.jl")
include("DistSSHRun/infra/run_manifest.jl")
include("DistSSHRun/infra/detached_job_blob.jl")
include("DistSSHRun/setup.jl")
include("DistSSHRun/infra/run_layout.jl")
include("DistSSHRun/ship_module.jl")
include("DistSSHRun/heartbeat_module.jl")
include("DistSSHRun/options/heartbeat.jl")
using .DistSSHShip: EXTERNAL_DIR_NAME
using .DistSSHHeartbeat: install_and_start_heartbeat!, stop_heartbeat_on_workers!
include("DistSSHRun/infra/ship_list.jl")
include("DistSSHRun/infra/ship.jl")
include("DistSSHRun/infra/ship_dest.jl")
include("DistSSHRun/infra/left_out.jl")
include("DistSSHRun/infra/source_selection.jl")
include("DistSSHRun/infra/deploy_record.jl")
include("DistSSHRun/infra/run_inputs.jl")
include("DistSSHRun/infra/shipped_tree.jl")
include("DistSSHRun/infra/host_env.jl")
include("DistSSHRun/infra/disk_check.jl")
include("DistSSHRun/argv/drive_args.jl")
include("DistSSHRun/argv/go_args.jl")
include("DistSSHRun/argv/setup_args.jl")
include("DistSSHRun/argv/up_args.jl")
include("DistSSHRun/argv/hostinfo_args.jl")
include("DistSSHRun/argv/pool_args.jl")
include("DistSSHRun/argv/doctor_args.jl")
include("DistSSHRun/drive.jl")
include("DistSSHRun/core/doctor.jl")
include("DistSSHRun/infra/namespace_sync.jl")
include("DistSSHRun/pool.jl")
include("DistSSHRun/hostinfo.jl")
include("DistSSHRun/core/drive/_common.jl")
include("DistSSHRun/core/drive/cancel_frame.jl")
include("DistSSHRun/core/drive/checks.jl")
include("DistSSHRun/core/drive/collect_guard.jl")
include("DistSSHRun/core/drive/collect_tree.jl")
include("DistSSHRun/core/drive/workers.jl")
include("DistSSHRun/core/drive/init.jl")
include("DistSSHRun/core/drive/folder_lock.jl")
include("DistSSHRun/core/drive/results.jl")
include("DistSSHRun/core/drive/run.jl")
include("DistSSHRun/core/drive/script_hint.jl")
include("DistSSHRun/go.jl")
include("DistSSHRun/execute_envelope.jl")
include("DistSSHRun/execute.jl")
include("DistSSHRun/provenance.jl")
include("DistSSHRun/options/unsafe_runtime.jl")

const _KIT_ROOT = dirname(@__DIR__)

# Kit version (from Project.toml).
# `@__DIR__` is `src/` — keep path resolution here, not in included files.

"""Read `version` from `path` (`Project.toml`); return `nothing` if missing or invalid."""
function _project_toml_version(path::AbstractString)::Union{Nothing, VersionNumber}
    p = String(path)
    isfile(p) || return nothing
    try
        raw = get(TOML.parsefile(p), "version", nothing)
        raw isa AbstractString || return nothing
        return VersionNumber(String(raw))
    catch
        return nothing
    end
end

const _DIST_SSH_KIT_PROJECT_TOML = joinpath(@__DIR__, "..", "Project.toml")

"""Semantic version of this vendored kit (from kit `Project.toml`)."""
const DIST_SSH_KIT_VERSION = something(
    _project_toml_version(_DIST_SSH_KIT_PROJECT_TOML),
    v"0.0.0",
)

dist_ssh_kit_version()::VersionNumber = DIST_SSH_KIT_VERSION
public dist_ssh_kit_version
public parse_pool_args
public show_pool_usage
public resolve_output_dir!

# CLI: load `src/cli/*.jl` into Main and run `*_main`.
#   julia --project=. -m DistSSHKit drive --head-workers 2 script.jl

const _KIT_CLI_LOADED = Set{String}()
const _KIT_CLI_SCRIPTS = ("doctor.jl", "drive.jl", "go.jl", "hostinfo.jl", "pool.jl", "setup.jl", "up.jl")

const _KIT_CLI_MAIN = Dict(
    "doctor.jl" => :doctor_main,
    "drive.jl" => :drive_main,
    "go.jl" => :go_main,
    "hostinfo.jl" => :hostinfo_main,
    "pool.jl" => :pool_main,
    "setup.jl" => :setup_main,
    "up.jl" => :up_main,
)

function _kit_cli_run_entry(script_base::String)::Cint
    sym = get(_KIT_CLI_MAIN, script_base, nothing)
    sym === nothing && return 0
    return Base.invokelatest() do
        result = getfield(Main, sym)()
        return result isa Cint ? result : 0
    end
end

function _append_script_arg_prelude!(args::Vector{String})
    raw = get(ENV, "DISTSSH_INTERNAL_SCRIPT_ARG_PRELUDE", "")
    isempty(raw) && return
    delete!(ENV, "DISTSSH_INTERNAL_SCRIPT_ARG_PRELUDE")
    for line in split(raw, '\n')
        s = strip(String(line))
        !isempty(s) && push!(args, s)
    end
    return
end

function _merge_script_arg_prelude(rest::Vector{String})::Vector{String}
    merged = collect(String, rest)
    _append_script_arg_prelude!(merged)
    return merged
end

function _mark_kit_cli_subcommand_done!()
    return ENV["DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE"] = "1"
end

function _consume_kit_cli_subcommand_done!()::Bool
    if get(ENV, "DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE", "") == "1"
        delete!(ENV, "DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE")
        return true
    end
    return false
end

"""Run a kit CLI script under `src/cli/` (`drive.jl`, `setup.jl`, …) with `ARGS` set."""
function _run_kit_cli_script(script_name::AbstractString, args::Vector{String})::Cint
    prev_proj = get(ENV, "DISTSSH_PROJECT_ROOT", nothing)
    prev_done = get(ENV, "DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE", nothing)
    prev_proj === nothing && (ENV["DISTSSH_PROJECT_ROOT"] = pwd())
    # `args` may alias `ARGS` (the app launcher can pass `ARGS` directly).
    args_snapshot = collect(String, args)
    orig_args = copy(ARGS)
    empty!(ARGS)
    append!(ARGS, args_snapshot)
    script_path::String = if isabspath(script_name)
        String(script_name)
    else
        joinpath(@__DIR__, "cli", String(script_name))
    end
    script_base = basename(script_path)
    prev_include = get(ENV, "DIST_SSH_KIT_CLI_INCLUDE", nothing)
    ENV["DIST_SSH_KIT_CLI_INCLUDE"] = "1"
    mark_nested_main = script_base in ("drive.jl", "go.jl") &&
        any(endswith(String(a), ".jl") for a in args_snapshot)
    try
        mark_nested_main && _mark_kit_cli_subcommand_done!()
        if script_base in _KIT_CLI_SCRIPTS
            if !(script_base in _KIT_CLI_LOADED)
                Core.include(Main, script_path)
                push!(_KIT_CLI_LOADED, script_base)
            end
            return _kit_cli_run_entry(script_base)
        end
        Core.include(Main, script_path)
        return 0
    finally
        empty!(ARGS)
        append!(ARGS, orig_args)
        if prev_proj === nothing
            delete!(ENV, "DISTSSH_PROJECT_ROOT")
        else
            ENV["DISTSSH_PROJECT_ROOT"] = prev_proj
        end
        if prev_include === nothing
            delete!(ENV, "DIST_SSH_KIT_CLI_INCLUDE")
        else
            ENV["DIST_SSH_KIT_CLI_INCLUDE"] = prev_include
        end
        if prev_done === nothing
            delete!(ENV, "DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE")
        else
            ENV["DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE"] = prev_done
        end
    end
end

"""
    drive(args::Vector{String}=copy(ARGS))

Run `drive.jl` with `args` (same as `julia -m DistSSHKit drive …`).
"""
drive(args::Vector{String} = copy(ARGS))::Cint = _run_kit_cli_script("drive.jl", args)

"""
    go(args::Vector{String}=copy(ARGS))

Run `go.jl` with `args` (same as `julia -m DistSSHKit go …`).
"""
go(args::Vector{String} = copy(ARGS))::Cint = _run_kit_cli_script("go.jl", args)

"""
    setup(args::Vector{String}=copy(ARGS))

Run `setup.jl` (ship-tree / instantiate / cleanup) with `args` (same as `julia -m DistSSHKit setup …`).
"""
setup(args::Vector{String} = copy(ARGS))::Cint = _run_kit_cli_script("setup.jl", args)

"""
    run_doctor(args::Vector{String}=copy(ARGS))

Run `doctor.jl` (`julia -m DistSSHKit doctor --deploy …`).
"""
run_doctor(args::Vector{String} = copy(ARGS))::Cint = _run_kit_cli_script("doctor.jl", args)

"""
    up(args::Vector{String}=copy(ARGS))

Run `up.jl` (juliaup align / update) with `args` (same as `julia -m DistSSHKit up …`).
"""
up(args::Vector{String} = copy(ARGS))::Cint = _run_kit_cli_script("up.jl", args)

"""
    run_hostinfo(args::Vector{String}=copy(ARGS))

Run the `hostinfo` CLI (`hostinfo.jl`) with `args`. Prefer `julia -m DistSSHKit hostinfo …`.
"""
run_hostinfo(args::Vector{String} = copy(ARGS))::Cint = _run_kit_cli_script("hostinfo.jl", args)

"""
    run_pool(args::Vector{String}=copy(ARGS))

Run the `pool` CLI (`pool.jl`) with `args`. Prefer `julia -m DistSSHKit pool …`.
"""
run_pool(args::Vector{String} = copy(ARGS))::Cint = _run_kit_cli_script("pool.jl", args)

"""
    main(args::Vector{String}=copy(ARGS))

CLI entry. Prefer Julia 1.13+ and `julia -m DistSSHKit SUBCOMMAND …`:

    julia --project=. -m DistSSHKit setup ship-tree host1 host2
    julia --project=. -m DistSSHKit go SCRIPT.jl
    julia --project=. -m DistSSHKit drive --head-workers 2 script.jl
    julia --project=. -m DistSSHKit hostinfo host1
    julia --project=. -m DistSSHKit pool host1
    julia --project=. -m DistSSHKit progress DIR

`main` remains for wrappers and tests; prefer `-m` day-to-day.
A `.jl` path with no command is not implicit `go`.
"""
function main(args::Vector{String} = copy(ARGS))::Cint
    try
        return with_cli_entry(:DistSSHRun) do
            return DistSSHBase.with_cli_exit(() -> _main(args))
        end
    catch e
        # After the drive frame's `finally` blocks. Translation only.
        _cli_finish_interrupt(e)
        rethrow()
    end
end

public main

# The callable stays in a `Dict{String,Function}` so `_main` infers one call.
# `demo` and `progress` are ordinary functions. The script commands stop in
# `include`, but a static call from `_main` still pulls `demo` and `progress` in.
const _RUN_CALLS = Dict{String, Function}(
    "doctor" => (rest -> run_doctor(rest)::Cint),
    "drive" => (rest -> drive(_merge_script_arg_prelude(rest))::Cint),
    "go" => (rest -> go(_merge_script_arg_prelude(rest))::Cint),
    "demo" => (rest -> demo(rest)::Cint),
    "setup" => (rest -> setup(rest)::Cint),
    "up" => (rest -> up(rest)::Cint),
    "hostinfo" => (rest -> run_hostinfo(rest)::Cint),
    "pool" => (rest -> run_pool(rest)::Cint),
    "progress" => (rest -> progress(rest)::Cint),
)

"""`Unknown subcommand: ` plus `name`. DistSSHKit prints this sentence too."""
function unknown_subcommand_message(name::AbstractString)::String
    return "Unknown subcommand: $(name)"
end

"""The `.jl` rejection sentence. `name` is the word the caller reports."""
function no_command_message(name::AbstractString)::String
    return "No command (got $(repr(String(name)))). Kit does not infer go or drive."
end

"""Three hint lines `print_rejected_command` prints under `no_command_message`."""
const NO_COMMAND_HINT_LINES = (
    "  go SCRIPT.jl      as-is complete job (timing without rewrite)",
    "  drive … SCRIPT.jl Distributed",
)

"""One line after `unknown_subcommand_message` when `name` is `ride`. DistSSHKit prints this too."""
const REMOVED_RIDE_SUBCOMMAND_HINT = "ride was removed; use drive with pmap"

"""Expected-command sentence `print_rejected_command` prints under `unknown_subcommand_message`."""
const RUN_SUBCOMMAND_EXPECTATION =
    "Expected: setup | doctor | up | go | drive | hostinfo | pool | demo | progress"

"""Print the shared rejection lines. The caller prints the usage page.

`script` is the `.jl` sentence and `NO_COMMAND_HINT_LINES`. Otherwise this
prints `unknown_subcommand_message` and `RUN_SUBCOMMAND_EXPECTATION`.
DistSSHKit prints its Queue line after that expectation, then its own page.
"""
function print_rejected_command(name::AbstractString; script::Bool, io::IO = stderr)
    if script
        print_cli_error(no_command_message(name); io = io)
        for line in NO_COMMAND_HINT_LINES
            println(io, line)
        end
        String(name) == "ride" && println(io, REMOVED_RIDE_SUBCOMMAND_HINT)
    else
        print_cli_error(unknown_subcommand_message(name); io = io)
        String(name) == "ride" && println(io, REMOVED_RIDE_SUBCOMMAND_HINT)
        println(io, RUN_SUBCOMMAND_EXPECTATION)
    end
    return nothing
end

public unknown_subcommand_message
public no_command_message
public NO_COMMAND_HINT_LINES
public REMOVED_RIDE_SUBCOMMAND_HINT
public RUN_SUBCOMMAND_EXPECTATION
public print_rejected_command

function _main(args::Vector{String})::Cint
    try
        return _main_dispatch(args)
    finally
        # A second `main` in this process must run. The handshake flag is
        # single-shot: consume clears it, and this deletes it again on every
        # return, including throw and drive interrupt.
        delete!(ENV, "DISTSSH_INTERNAL_CLI_SUBCOMMAND_DONE")
    end
end

function _main_dispatch(args::Vector{String})::Cint
    if _consume_kit_cli_subcommand_done!()
        return 0
    end
    if length(args) == 1 && args[1] in ("--version", "-v", "-V")
        println_kit_version()
        return 0
    end
    # `help`, `-h`, and `--help`, in any number and order, are the root page.
    # `help go --help` is not: `go` is a command, so the rewrite below still runs.
    if !isempty(args) && all(in(("help", "-h", "--help")), args)
        print_kit_root_usage(stdout)
        return 0
    end
    if isempty(args)
        print_kit_root_usage(stderr)
        return Int(DistSSHBase.CLI_EXIT_USAGE)
    end
    # `help <verb> …` is `<verb> --help …`, once. A second word that is not a
    # command stays on the unknown-subcommand path, and that word is the name.
    # An argv of only help words already returned above.
    if length(args) >= 2 && args[1] == "help"
        verb = args[2]
        if haskey(_RUN_CALLS, verb)
            rewritten = String[verb, "--help"]
            append!(rewritten, args[3:end])
            return _main(rewritten)
        end
        args = args[2:end]
    end
    subcommand, rest = args[1], args[2:end]
    if subcommand in ("drive", "go") &&
            any(endswith(String(a), ".jl") for a in rest)
        _mark_kit_cli_subcommand_done!()
    end
    call = get(_RUN_CALLS, subcommand, nothing)
    if call !== nothing
        return call(rest)::Cint
    end
    print_rejected_command(
        subcommand;
        script = endswith(String(subcommand), ".jl"),
    )
    println(stderr)
    print_kit_root_usage(stderr)
    return Int(DistSSHBase.CLI_EXIT_USAGE)
end

if ccall(:jl_generating_output, Cint, ()) == 1
    # A worker may precompile DistSSHRun from LOAD_PATH without this dep.
    try
        Base.require(Base.PkgId(Base.UUID("aea7be01-6a6a-4083-8856-8a6e6704d82a"), "PrecompileTools"))
        include("DistSSHRun/infra/precompile.jl")
    catch
    end
end

Base.eval(@__MODULE__, :(@main))

end # module DistSSHRun
