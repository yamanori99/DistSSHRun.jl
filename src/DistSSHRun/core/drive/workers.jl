"""Per-worker project directory for `Pkg.activate` (`myid` → path on that process)."""
const RUNNER_WORKER_PROJECT_DIRS = Dict{Int, String}()
"""Per-worker driver script path for `include` (`myid` → path on that process)."""
const RUNNER_WORKER_SCRIPT_PATHS = Dict{Int, String}()

function _register_drive_workers!(
        before::Set{Int},
        proj_path::String,
        script_path::Union{Nothing, String},
    )
    for w in workers()
        w ∉ before || continue
        RUNNER_WORKER_PROJECT_DIRS[w] = proj_path
        script_path === nothing || (RUNNER_WORKER_SCRIPT_PATHS[w] = String(script_path))
    end
    return nothing
end

function _skip_global_worker_pkill(env::ProcessEnv = invocation_process_env())::Bool
    return DistSSHBase.env_flag(
        string("DISTSSH_", "SKIP_GLOBAL_WORKER_P", "KILL"),
        env;
        default = false,
    )
end

# Pre-run local `pkill -f julia.*--worker` is gone: it is not pid-scoped and
# would reap workers belonging to other Julia processes on the same login
# (parallel tests, another drive). Local teardown is `rmprocs` at atexit.
# Remote untagged `pkill` is the same class (shared SSH host), and so is one by
# job id: two projects can have the same `DISTSSH_JOB_ID`. Drive only `pkill`s
# the tag of one launch. `setup cleanup` needs a job id. Nothing sweeps a machine.
#
# A launch leaves `.distssh/launches/<tag>/` in the project while it runs: a lock
# with its process, and its hosts. The folder goes when every host confirmed
# that no worker is left. A folder without a live lock is a launch that was
# killed or cut off, so the next `drive` ends its workers first: they could
# still write results into the tree that the new run collects from.
const _LAUNCH_HOSTS_NAME = "hosts"

"""One running `drive` or `cluster`: its tag, its SSH hosts, and its folder."""
struct _DriveLaunch{F}
    tag::String
    hosts::Vector{String}
    dir::Union{Nothing, String}
    release::F
    ended::Base.RefValue{Bool}
end

function _launches_dir(project_root::AbstractString)::String
    return joinpath(canonical_local_path(project_root), DistSSHBase.LOCAL_STATE_DIR, "launches")
end

"""Give this launch a new tag and record it. Call before the first worker starts."""
function _begin_drive_launch!(
        project_root::AbstractString,
        hosts::AbstractVector{<:AbstractString},
    )::_DriveLaunch
    tag = "drive-" * DistSSHRun.go_handshake_nonce()
    names = unique(String.(hosts))
    dir = nothing
    release = () -> nothing
    try
        path = joinpath(_launches_dir(project_root), tag)
        release = DistSSHRun.output_dir_lock!(path; id = tag)
        write(joinpath(path, _LAUNCH_HOSTS_NAME), join(string.(names, '\n')))
        dir = path
    catch e
        e isa InterruptException && rethrow()
        print_warn(
            "Could not record this launch in $(_launches_dir(project_root)): $(sprint(showerror, e)). " *
                "If it is cut off, the next drive cannot end its workers.\n",
        )
    end
    DistSSHRun._DRIVE_LAUNCH_TAG[] = tag
    empty!(_DRIVE_PROGRAMS)
    _DRIVE_SCRIPT_RUNS[] = false
    return _DriveLaunch(tag, names, dir, release, Ref(false))
end

"""
End the workers with `tag` on `hosts`, and what is left of `programs`, which got SIGTERM before.
Returns the hosts that did not answer.
"""
function _pkill_launch!(
        tag::AbstractString,
        hosts::AbstractVector{<:AbstractString},
        programs::Dict{String, String} = Dict{String, String}(),
    )::Vector{String}
    DistSSHRun._pkill_local_tagged_workers!(tag)
    seconds() = clamp(ceil(Int, _DRIVE_PROGRAMS_TERM_AT[] + DistSSHRun._PROGRAMS_TERM_S - time()), 0, DistSSHRun._PROGRAMS_TERM_S)
    here = get(programs, PARENT_HOST_NAME, "")
    isempty(strip(here)) || DistSSHRun._run_programs_here(DistSSHRun._kill_listed_argv(here, seconds()))
    isempty(hosts) && return String[]
    cmds = Pair{String, String}[
        String(h) => DistSSHRun._remote_end_tagged_sh(tag; before = get(programs, h, ""), seconds = seconds()) for h in hosts
    ]
    results = try
        DistSSHRun._run_ssh_hosts!(cmds, DistSSHRun._REAP_SSH_PHASE_S)
    catch e
        e isa InterruptException && rethrow()
        @warn "Could not run ssh to end workers" exception = e
        return String.(hosts)
    end
    return String[r.host for r in results if !DistSSHRun._pkill_host_reached(r)]
end

"""End what is left of this launch, here and on its hosts. A second call does nothing."""
function _end_drive_launch!(launch::Union{Nothing, _DriveLaunch})
    (launch === nothing || launch.ended[]) && return nothing
    launch.ended[] = true
    DistSSHRun._DRIVE_LAUNCH_TAG[] == launch.tag && (DistSSHRun._DRIVE_LAUNCH_TAG[] = "")
    programs = copy(_DRIVE_PROGRAMS)
    empty!(_DRIVE_PROGRAMS)
    missed = _pkill_launch!(launch.tag, union(launch.hosts, setdiff(keys(programs), [PARENT_HOST_NAME])), programs)
    launch.release()
    if isempty(missed)
        launch.dir === nothing || rm(launch.dir; force = true, recursive = true)
        return nothing
    end
    for host in missed
        print_warn(DistSSHRun._drive_host_not_reached_message(host, launch.tag, launch.dir !== nothing) * "\n")
    end
    return nothing
end

"""End the workers of launches in this project whose controller is gone."""
function cleanup_stale_workers!(
        project_root::AbstractString;
        env::ProcessEnv = invocation_process_env(),
    )
    _skip_global_worker_pkill(env) && return nothing
    root = _launches_dir(project_root)
    isdir(root) || return nothing
    for dir in readdir(root; join = true)
        isdir(dir) || continue
        DistSSHRun._output_lock_prune_block(dir) === nothing || continue
        tag = basename(dir)
        startswith(tag, "drive-") || continue
        hosts_file = joinpath(dir, _LAUNCH_HOSTS_NAME)
        hosts = isfile(hosts_file) ? filter(!isempty, strip.(readlines(hosts_file))) : SubString{String}[]
        writeln_both("Ending workers of an earlier drive that was cut off..."; color = :light_black)
        missed = _pkill_launch!(tag, hosts)
        for host in hosts
            write_both("  $host: ")
            host in missed ? print_progress_warn("(no answer, will be tried again)") : print_ok("✓")
            writeln_both("")
        end
        isempty(missed) && rm(dir; force = true, recursive = true)
        writeln_both("")
    end
    return nothing
end

# `add_drive_workers!` throws this after the host loop when nothing joined.
# `drive` deletes `kit.hosts` only for this error, not for an interrupt.
const _NO_WORKERS_JOINED = "No workers available. Check SSH connectivity."

"""Fail closed when no Distributed workers joined (master alone)."""
function assert_workers_joined!()
    nprocs() <= 1 && error(_NO_WORKERS_JOINED)
    return nothing
end

function add_drive_workers!(
        hosts::Vector{Tuple{String, Union{Int, Nothing}}},
        head_workers::Int,
        default_workers,
        julia_exe,
        proj_dir::String,
        script_path::Union{Nothing, String},
        project_root::String;
        bind_overrides::AbstractDict{<:AbstractString, <:AbstractString} = Dict{String, String}(),
        launch_plans::Union{Nothing, AbstractVector{HostLaunchPlan}} = nothing,
        ship_id::Union{Nothing, AbstractString} = nothing,
        output_dirs = (),
    )::Tuple{Vector{String}, LaunchReport}
    empty!(RUNNER_WORKER_PROJECT_DIRS)
    empty!(RUNNER_WORKER_SCRIPT_PATHS)
    snap = ship_id === nothing ? nothing : validate_ship_id(ship_id)
    snapshot_run = snap !== nothing
    if snapshot_run
        DistSSHRun.assert_controller_environment_for_shipped_run!(proj_dir)
    else
        DistSSHRun.assert_controller_environment_for_verify!(proj_dir; output_dirs = output_dirs)
    end
    DistSSHRun._require_drive_host_status_idle!()
    DistSSHRun._clear_drive_host_worker_ids!()
    script_abs = script_path === nothing ? nothing : abspath(String(script_path))
    writeln_both("Adding workers..."; color = :light_black)

    remote_ssh = String[h for (h, _) in hosts]
    if launch_plans === nothing
        validate_all_host_launch_plans!(remote_ssh, bind_overrides)
    elseif length(launch_plans) != length(remote_ssh)
        throw(ArgumentError("launch_plans length ($(length(launch_plans))) != SSH hosts ($(length(remote_ssh)))"))
    end

    successful_hosts = String[]
    default_n = something(default_workers, 1)
    plan_ranks = DistSSHRun.build_launch_rank_plan(head_workers, hosts, default_n)
    DistSSHRun.reset_launch_rank_plan!(plan_ranks)
    launch_failures = HostLaunchFailure[]

    before_all = Set(workers())
    DistSSHRun.preserve_task_local_default_rng() do
        DistSSHRun.ensure_run_cluster_cookie!()
        names = DistSSHRun.launch_override_names(ENV)
        notice = DistSSHRun.launch_override_notice(DistSSHRun.PARENT_HOST_NAME, names)
        isempty(notice) || writeln_both(notice)
        local_julia = DistSSHRun.pin_local_julia(nothing)

        if head_workers > 0
            local_line = DistSSHRun.format_kit_head_placement(head_workers, "workers")
            write_both("  $local_line: ")
            DistSSHRun._drive_host_span!(DistSSHRun.PARENT_HOST_NAME, "workers", :running)
            head_ranks = DistSSHRun.reserve_worker_ranks!(head_workers)
            try
                before = Set(workers())
                DistSSHRun._add_local_drive_workers!(
                    head_workers, proj_dir, local_julia;
                    ranks = head_ranks,
                    verify_project = !snapshot_run,
                )
                _register_drive_workers!(before, proj_dir, script_abs)
                added = sort!(Int[w for w in workers() if w ∉ before])
                DistSSHRun._register_drive_host_worker_ids!(
                    DistSSHRun.PARENT_HOST_NAME,
                    added,
                )
                if length(added) < head_workers
                    push!(
                        launch_failures,
                        HostLaunchFailure(
                            DistSSHRun.PARENT_HOST_NAME,
                            head_workers,
                            length(added),
                            FailedToConnect,
                            "wanted $head_workers local workers, got $(length(added))",
                        ),
                    )
                    print_progress_err("✗ (wanted $head_workers local workers, got $(length(added)))")
                    writeln_both("")
                    DistSSHRun._drive_host_span!(DistSSHRun.PARENT_HOST_NAME, "workers", :fail)
                elseif !snapshot_run && !isempty(added) &&
                        !DistSSHRun._precompile_worker_project!(first(added), proj_dir)
                    rmprocs(added; waitfor = 2.0)
                    push!(
                        launch_failures,
                        HostLaunchFailure(
                            DistSSHRun.PARENT_HOST_NAME,
                            head_workers,
                            0,
                            FailedToLoad,
                            "worker project precompile failed",
                        ),
                    )
                    print_progress_err("✗ (worker project precompile failed)")
                    writeln_both("")
                    DistSSHRun._drive_host_span!(DistSSHRun.PARENT_HOST_NAME, "workers", :fail)
                else
                    print_ok("✓")
                    writeln_both("")
                    DistSSHRun._drive_host_span!(DistSSHRun.PARENT_HOST_NAME, "workers", :ok)
                end
            catch e
                DistSSHRun._drive_host_span!(DistSSHRun.PARENT_HOST_NAME, "workers", :fail)
                DistSSHRun._interruptish(e) && rethrow()
                print_progress_err("✗ ($e)")
                writeln_both("")
                push!(
                    launch_failures,
                    HostLaunchFailure(
                        DistSSHRun.PARENT_HOST_NAME,
                        head_workers,
                        0,
                        FailedToConnect,
                        sprint(showerror, e),
                    ),
                )
            end
        else
            writeln_both("  $(DistSSHRun.format_kit_head_placement(0, "workers")) (use --head-workers N)")
        end

        for (host_name, host_workers_spec) in hosts
            DistSSHRun._drive_host_span!(host_name, "workers", :running)
            host_ok = false
            try
                host_workers = something(host_workers_spec, default_workers, 1)
                host_ranks = DistSSHRun.reserve_worker_ranks!(host_workers)

                repo_ra = canonical_local_path(project_root)
                remote_proj = resolve_host_path_abs(host_name, proj_dir, repo_ra)
                remote_script = if script_abs === nothing
                    nothing
                elseif DistSSHRun._script_inside_project(proj_dir, script_abs)
                    resolve_host_path_abs(host_name, script_abs, repo_ra)
                elseif remote_proj === nothing
                    nothing
                else
                    joinpath(remote_proj, DistSSHRun._go_script_relpath(proj_dir, script_abs))
                end
                if remote_proj === nothing || (script_abs !== nothing && remote_script === nothing)
                    write_both("$host_name ($host_workers workers): ")
                    missing = if remote_proj === nothing
                        remote_layout_path(proj_dir, repo_ra)
                    else
                        remote_layout_path(script_abs, repo_ra)
                    end
                    print_progress_err("✗ (remote path not found: $missing)")
                    writeln_both("")
                    writeln_both("    hint: $(cli_m_project()) setup ship-tree $(setup_cli_host_token(host_name))")
                    writeln_both("          $(cli_m_project()) setup instantiate $(setup_cli_host_token(host_name))")
                    writeln_both("          then drive --ship-id ID")
                    writeln_both("           or export DISTSSH_REMOTE_PROJECT_ROOT=<abs path on host>")
                    push!(
                        launch_failures,
                        HostLaunchFailure(
                            host_name,
                            host_workers,
                            0,
                            FailedToConnect,
                            "remote path not found: $missing",
                        ),
                    )
                    continue
                end

                host_julia = try
                    DistSSHRun.pin_remote_julia(host_name, julia_exe)
                catch e
                    e isa ArgumentError || rethrow()
                    write_both("  $host_name: ")
                    print_progress_err("✗ ($(e.msg))")
                    writeln_both("")
                    push!(
                        launch_failures,
                        HostLaunchFailure(
                            host_name,
                            host_workers,
                            0,
                            FailedToConnect,
                            e.msg,
                        ),
                    )
                    continue
                end
                if host_julia === nothing
                    write_both("  $host_name: ")
                    print_progress_err("✗ (Julia not found)")
                    writeln_both("")
                    push!(
                        launch_failures,
                        HostLaunchFailure(
                            host_name,
                            host_workers,
                            0,
                            FailedToConnect,
                            "Julia not found",
                        ),
                    )
                    continue
                end
                write_both("  $host_name: pinned $(host_julia)")
                writeln_both("")
                hn = DistSSHRun.launch_override_notice(host_name, names)
                isempty(hn) || writeln_both("  " * hn)
                write_both("  ")

                deps_err = DistSSHRun.probe_remote_project_deps(
                    host_name,
                    remote_proj;
                    julia_path = String(host_julia),
                    local_project = proj_dir,
                )
                if deps_err !== nothing
                    write_both("$host_name ($host_workers workers): ")
                    print_progress_err("✗ ($deps_err)")
                    writeln_both("")
                    if !DistSSHRun.probe_deps_is_missing_path_message(deps_err)
                        writeln_both(
                            "    hint: $(cli_m_project()) setup instantiate $(setup_cli_host_token(host_name))",
                        )
                    end
                    push!(
                        launch_failures,
                        HostLaunchFailure(
                            host_name,
                            host_workers,
                            0,
                            FailedToConnect,
                            deps_err,
                        ),
                    )
                    continue
                end

                write_both("$host_name ($host_workers workers): ")
                try
                    before = Set(workers())
                    # Default tunnel=true. Set DISTSSH_SSH_TUNNEL=0 to disable.
                    # Machine must be user@host: Distributed prefixes \$USER otherwise and
                    # overrides SSH config User (Host aliases then look like "No free port?").
                    # Bind 127.0.0.1 so the cluster cookie is not reachable on other interfaces.
                    bind = if launch_plans === nothing
                        DistSSHRun.resolved_bind_address(host_name, bind_overrides)
                    else
                        key = DistSSHRun.launch_bind_host_key(host_name)
                        plan = findfirst(p -> p.host == key, launch_plans)
                        plan === nothing &&
                            throw(ArgumentError("no launch plan for host $(repr(host_name))"))
                        launch_plans[plan].bind
                    end
                    machine = DistSSHRun.ssh_addprocs_machine_bind(host_name, bind)
                    sshflags_cmd = Cmd(DistSSHBase.ssh_connection_ssh_opts(host_name))
                    DistSSHRun._add_ssh_drive_workers!(
                        machine,
                        host_workers,
                        host_julia,
                        remote_proj,
                        sshflags_cmd,
                        host_name;
                        ranks = host_ranks,
                    )
                    added = sort!(Int[w for w in workers() if w ∉ before])
                    # `SSHManager.launch` can swallow a failed machine; `addprocs` then
                    # returns with fewer (or zero) workers and no throw.
                    if length(added) < host_workers
                        isempty(added) || rmprocs(added; waitfor = 2.0)
                        print_progress_err("✗ (wanted $host_workers workers, got $(length(added)))")
                        writeln_both("")
                        push!(
                            launch_failures,
                            HostLaunchFailure(
                                host_name,
                                host_workers,
                                length(added),
                                FailedToConnect,
                                "wanted $host_workers workers, got $(length(added))",
                            ),
                        )
                        continue
                    end
                    if !snapshot_run &&
                            !DistSSHRun._precompile_worker_project!(first(added), remote_proj)
                        rmprocs(added; waitfor = 2.0)
                        print_progress_err("✗ (worker project precompile failed)")
                        writeln_both("")
                        push!(
                            launch_failures,
                            HostLaunchFailure(
                                host_name,
                                host_workers,
                                0,
                                FailedToLoad,
                                "worker project precompile failed",
                            ),
                        )
                        continue
                    end
                    _register_drive_workers!(before, remote_proj, remote_script)
                    DistSSHRun._register_drive_host_worker_ids!(host_name, added)
                    print_ok("✓")
                    writeln_both("")
                    push!(successful_hosts, host_name)
                    host_ok = true
                catch e
                    # Ctrl-C ends the drive. It is not a host that failed.
                    DistSSHRun._interruptish(e) && rethrow()
                    print_progress_err("✗")
                    writeln_both("")
                    if e isa CompositeException
                        for (i, ex) in enumerate(e.exceptions)
                            actual_ex = ex isa TaskFailedException ? ex.task.result : ex
                            writeln_both("    Error $i: $(typeof(actual_ex))")
                            msg = sprint(showerror, actual_ex)
                            first_line = first(split(msg, '\n'))
                            writeln_both("    $first_line")
                        end
                    else
                        writeln_both("    $(sprint(showerror, e))")
                    end
                    reason = sprint(showerror, e)
                    push!(
                        launch_failures,
                        HostLaunchFailure(
                            host_name,
                            host_workers,
                            0,
                            FailedToConnect,
                            reason,
                        ),
                    )
                end
            finally
                DistSSHRun._drive_host_span!(host_name, "workers", host_ok ? :ok : :fail)
            end
        end
    end # preserve_task_local_default_rng

    writeln_both("")
    writeln_field("Workers", string(nworkers()))
    writeln_both("")

    joined = length(Int[w for w in workers() if w ∉ before_all])
    report = LaunchReport(length(plan_ranks), joined, launch_failures)
    DistSSHRun.note_launch_provenance!(report)

    assert_workers_joined!()
    try
        if snapshot_run
            DistSSHRun.verify_workers_match_shipped_run!(proj_dir; ship_id = snap)
            DistSSHRun.assert_loaded_verified_worker_set!()
        else
            DistSSHRun.verify_workers_match_job!(proj_dir)
            DistSSHRun.assert_loaded_verified_worker_set!()
        end
    catch
        DistSSHRun._rmprocs_added_since(before_all)
        rethrow()
    end

    return successful_hosts, report
end

function wait_for_worker_connections!(; ssh::Bool = true)
    _init_delay = DistSSHRun._drive_init_delay_sec(; ssh = ssh)
    return if _init_delay > 0
        label = "Waiting for worker connections ($(round(_init_delay; digits = 1))s)... "
        DistSSHRun.kit_spin!(label) do
            sleep(_init_delay)
            return nothing
        end
        print_ok("✓")
        writeln_both("")
    end
end

# A yielding worker task observed `InterruptException` about 2s after the
# signal (Julia 1.13.2, local `remotecall`). With `Base.CANCEL_TOKEN` and
# `exit_on_sigint(false)`, `sleep` throws `Base.CancellationRequest`, and a
# later wait throws again while that request stays raised. Wait so user code
# can `catch` it and save a small amount of state before `rmprocs`.
# Not a public setting. `DistSSHBase.is_sigint` is `public` and not exported.
# The window is fixed. A write here may fail without affecting teardown. Large state belongs in
# an incremental checkpoint (temporary file, then rename) during the run.
const _INTERRUPT_SETTLE_S = 3.0

# Let the heartbeat task leave before `rmprocs`. Not a public setting.
const _HEARTBEAT_STOP_S = 0.5

# `rmprocs` `waitfor` when a drive run stops. Not a public setting.
const _RMPROCS_WAITFOR_S = 5.0

# Wall clock for parallel `kill -INT` ssh. The same number as SSH
# `ConnectTimeout`, so a slow handshake cannot outlive that budget.
const _INTERRUPT_SSH_PHASE_S = Float64(DistSSHBase._SSH_CONNECT_TIMEOUT_S)

"""
    _group_interrupt_targets(rows) -> (local_pids, ssh, fallback)

`rows` is `(pid, endpoint)`. `endpoint` is `:local`, `nothing` (use
`Distributed.interrupt` for that pid), or `(placement_ssh_endpoint, ospid)` for one SSH worker.
SSH workers on the same placement endpoint share one OS signal.
"""
function _group_interrupt_targets(rows)
    local_pids = Int[]
    fallback = Int[]
    ssh = Dict{String, Vector{Int}}()
    for (pid, endpoint) in rows
        if endpoint === :local
            push!(local_pids, Int(pid))
        elseif endpoint === nothing
            push!(fallback, Int(pid))
        else
            ssh_endpoint, ospid = endpoint
            key = String(ssh_endpoint)
            push!(get!(ssh, key, Int[]), Int(ospid))
        end
    end
    return (local_pids = local_pids, ssh = ssh, fallback = fallback)
end

"""`:local`, `(host, ospid)`, or `nothing` when the worker record cannot be used.

`nothing` means the caller must use `Distributed.interrupt` for that pid.
Reads `WorkerConfig.host` and `WorkerConfig.ospid` as documented for
`SSHManager`. A missing or renamed field falls back instead of guessing.
"""
function _interrupt_endpoint(pid::Integer)
    try
        w = Distributed.map_pid_wrkr[Int(pid)]
        w isa Distributed.Worker || return nothing
        if w.manager isa Distributed.LocalManager
            return :local
        end
        if w.manager isa Distributed.SSHManager
            host = w.config.host
            ospid = w.config.ospid
            if host isa AbstractString && !isempty(host) && ospid isa Integer && ospid > 0
                placement = get(DistSSHRun.WORKER_PLACEMENT_SSH_ENDPOINT, Int(pid), nothing)
                if placement !== nothing
                    return (String(placement), Int(ospid))
                end
                endpoint = DistSSHBase.placement_ssh_endpoint_from_worker_host(
                    host,
                    w.config.sshflags,
                )
                endpoint === nothing && return nothing
                return (endpoint, Int(ospid))
            end
        end
    catch
    end
    return nothing
end

# What the workers of this `drive` had started when Ctrl-C reached them, by host. SIGINT can
# end a worker, and then nothing tells whose programs they were.
const _DRIVE_PROGRAMS = Dict{String, String}()
# When they got SIGTERM. The time that the workers take to end counts for them too.
const _DRIVE_PROGRAMS_TERM_AT = Ref(0.0)

# True while the script of a `drive`, or the function of `cluster`, runs.
const _DRIVE_SCRIPT_RUNS = Ref(false)

"""Run `f`, the script of this run. When it does not return, the run counts as stopped."""
function _with_drive_script(f)
    _DRIVE_SCRIPT_RUNS[] = true
    value = f()
    _DRIVE_SCRIPT_RUNS[] = false
    _let_programs_stay()
    return value
end

# Runs on a worker. SIGUSR1 has another number on macOS and the BSDs.
const _LET_PROGRAMS_STAY = quote
    let pid = tryparse(Int, get(ENV, $(DistSSHRun._DRIVE_WATCH_PID_ENV), ""))
        pid === nothing || ccall(:kill, Cint, (Cint, Cint), pid, Sys.isbsd() ? 30 : 10)
        nothing
    end
end

"""Tell the watchers of the SSH workers that the script has ended by itself."""
function _let_programs_stay()
    pids = filter(pid -> _interrupt_endpoint(pid) isa Tuple, intersect(workers(), _drive_owned_worker_ids()))
    calls = Task[_ask_worker(Core.eval, pid, Main, _LET_PROGRAMS_STAY) for pid in pids]
    timedwait(() -> all(istaskdone, calls), 5.0; pollint = 0.02)
    return nothing
end

"""
Send SIGTERM to the programs that the workers of a stopped run started. Call while the workers
are up. [`_end_drive_launch!`](@ref) kills those that stay.

After a script that ended by itself this does nothing: what it left running is only named.
"""
function _term_drive_programs!()
    tag = DistSSHRun._DRIVE_LAUNCH_TAG[]
    isempty(tag) && return nothing
    _drive_was_interrupted() || _DRIVE_SCRIPT_RUNS[] || return nothing
    hosts = Set{String}(keys(_DRIVE_PROGRAMS))
    for pid in intersect(workers(), _drive_owned_worker_ids())
        endpoint = _interrupt_endpoint(pid)
        endpoint === :local && push!(hosts, PARENT_HOST_NAME)
        endpoint isa Tuple && push!(hosts, String(endpoint[1]))
    end
    isempty(hosts) && return nothing
    pattern = DistSSHRun._kit_job_pkill_regex(tag)
    argv(host) = DistSSHRun._term_programs_argv(pattern, get(_DRIVE_PROGRAMS, host, ""))
    if PARENT_HOST_NAME in hosts
        _DRIVE_PROGRAMS[PARENT_HOST_NAME] = DistSSHRun._run_programs_here(argv(PARENT_HOST_NAME))
        delete!(hosts, PARENT_HOST_NAME)
    end
    pairs = Pair{String, String}[host => DistSSHRun._programs_line(argv(host)) for host in sort!(collect(hosts))]
    outs = [IOBuffer() for _ in pairs]
    results = isempty(pairs) ? DistSSHRun._SSHHostResult[] : _run_ssh_hosts!(pairs, _INTERRUPT_SSH_PHASE_S; outs = outs)
    for (result, out) in zip(results, outs)
        # Without an answer the list from before stays, and the end of the launch names the host.
        _ssh_phase_exit_code(result) == 0 && (_DRIVE_PROGRAMS[result.host] = String(take!(out)))
    end
    _DRIVE_PROGRAMS_TERM_AT[] = time()
    return nothing
end

"""Remote `kill -INT` text for julia pids on one host.

`ospids` are `WorkerConfig.ospid`. The worker reports `getpid()` in
`JoinCompleteMsg` after `SSHManager` `exec`s julia, so the signal names
that julia process, not sshd or the login shell.
"""
function _interrupt_kill_shell(ospids::Vector{Int})::String
    return String("kill -INT " * join(string.(ospids), " ") * " || true")
end

"""One bounded `kill -INT` ssh per host. It first notes the programs of the run there. A failure is logged, not thrown."""
function _interrupt_ssh_phase!(
        ssh::AbstractDict{<:AbstractString, <:AbstractVector{Int}},
    )
    tag = DistSSHRun._DRIVE_LAUNCH_TAG[]
    pairs = Pair{String, String}[]
    for (ssh_endpoint, ospids) in ssh
        isempty(ospids) && continue
        shell = _interrupt_kill_shell(Int[Int(pid) for pid in ospids])
        if !isempty(tag)
            list = DistSSHRun._programs_line(DistSSHRun._list_programs_argv(DistSSHRun._kit_job_pkill_regex(tag)))
            shell = string(list, "; ", shell)
        end
        push!(pairs, String(ssh_endpoint) => shell)
    end
    isempty(pairs) && return nothing
    outs = [IOBuffer() for _ in pairs]
    results = _run_ssh_hosts!(pairs, _INTERRUPT_SSH_PHASE_S; outs = outs)
    for (result, out) in zip(results, outs)
        isempty(tag) || (_DRIVE_PROGRAMS[result.host] = String(take!(out)))
        _ssh_phase_exit_code(result) == 0 && continue
        @error "Error sending a Ctrl-C to workers on $(result.host)"
    end
    return nothing
end

# How long a worker may take to answer at all, and to interrupt its items once it has answered.
# The first call of a function is compiled, which takes seconds on a slow host. Not public settings.
const _WORKER_ANSWER_S = 1.0
const _INTERRUPT_ITEMS_S = 5.0

# Runs on a worker. Its items are tasks of Distributed that call a function for another process.
# A worker that was busy runs this after SIGINT: `wanted` is empty then, and an item that is
# saving its state is left alone.
const _INTERRUPT_ITEMS = """
function (wanted)
    isready(wanted) || return 0
    distributed = parentmodule(typeof(wanted))
    count = 0
    for task in ccall(:jl_live_tasks, Any, ())::Vector{Any}
        task isa Task && task !== current_task() && !istaskdone(task) && isdefined(task, :code) || continue
        body = task.code
        parentmodule(typeof(body)) === distributed || continue
        hasfield(typeof(body), :thunk) ||
            hasfield(typeof(body), :msg) && !(getfield(body, :msg) isa distributed.CallWaitMsg) || continue
        schedule(task, InterruptException(); error = true)
        count += 1
    end
    return count
end
"""

"""Start `remotecall_fetch(f, pid, args...)`. The task has `nothing` when the worker ended before it answered."""
function _ask_worker(f, pid::Int, args...)::Task
    return @async try
        remotecall_fetch(f, pid, args...)
    catch e
        e isa Union{Distributed.ProcessExitedException, RemoteException} || rethrow()
        nothing
    end
end

"""
Ask the workers `pids` to interrupt their items. Returns those that need SIGINT, and the calls
that the others still run.

Julia gives SIGINT to the task that runs, or that was the last to wait. When an item waits,
for a program or in `sleep`, that can be a task of Distributed or the heartbeat. Then the
`catch` of the item does not run, and the worker may end. A worker whose item computes does
not answer, and there SIGINT reaches the item. One that answers must not get SIGINT, also when
it is slow: the call that it has just taken makes a task of Distributed the last to wait.
"""
function _interrupt_waiting_items(pids)
    # Julia with task cancellation has its own way.
    isdefined(Base, :CANCEL_TOKEN) && return (signal = Int[Int(pid) for pid in pids], calls = Task[])
    items = Meta.parse(_INTERRUPT_ITEMS)
    rows = map(collect(Int, pids)) do pid
        wanted = RemoteChannel(() -> Channel{Bool}(1))
        put!(wanted, true)
        answer = _ask_worker(myid, pid)
        return (; pid, wanted, answer, call = _ask_worker(Core.eval, pid, Main, Expr(:call, items, wanted)))
    end
    # Send all of it, so that the time to compile this side does not count.
    yield()
    timedwait(() -> all(row -> istaskdone(row.answer), rows), _WORKER_ANSWER_S; pollint = 0.02)
    # Most workers are done by now. One that found no item is idle, or Distributed has changed.
    timedwait(() -> all(row -> istaskdone(row.call) || !istaskdone(row.answer), rows), 0.5; pollint = 0.02)
    signal = Int[]
    calls = Task[]
    for row in rows
        if istaskdone(row.answer) && !(istaskdone(row.call) && fetch(row.call) === 0)
            push!(calls, row.call)
        else
            take!(row.wanted)
            push!(signal, row.pid)
        end
    end
    return (; signal, calls)
end

"""
Interrupt the items on `pids`, then wait [`_INTERRUPT_SETTLE_S`](@ref). Workers that do not
answer [`_interrupt_waiting_items`](@ref) get SIGINT, over one SSH connection per host.

Local workers and any worker whose OS pid is not known use
`Distributed.interrupt`. SSH workers on one host share one `kill -INT`.
That ssh is bounded by [`_INTERRUPT_SSH_PHASE_S`](@ref) and capped at
`_SSH_PHASE_CONCURRENCY` so a slow host cannot hold the rest open.
"""
function _interrupt_workers_grouped(pids)
    start = time()
    tag = DistSSHRun._DRIVE_LAUNCH_TAG[]
    if !isempty(tag) && any(pid -> _interrupt_endpoint(pid) === :local, pids)
        argv = DistSSHRun._list_programs_argv(DistSSHRun._kit_job_pkill_regex(tag))
        _DRIVE_PROGRAMS[PARENT_HOST_NAME] = DistSSHRun._run_programs_here(argv)
    end
    asked = _interrupt_waiting_items(pids)
    rows = [(pid, _interrupt_endpoint(pid)) for pid in asked.signal]
    groups = _group_interrupt_targets(rows)
    local_tasks = Task[]
    if !isempty(groups.local_pids)
        local_pids = groups.local_pids
        push!(
            local_tasks, @async try
                interrupt(local_pids)
            catch
            end
        )
    end
    if !isempty(groups.fallback)
        fallback = groups.fallback
        push!(
            local_tasks, @async try
                interrupt(fallback)
            catch
            end
        )
    end
    _interrupt_ssh_phase!(groups.ssh)
    isempty(local_tasks) ||
        timedwait(() -> all(istaskdone, local_tasks), 1.0; pollint = 0.05)
    timedwait(() -> all(istaskdone, asked.calls), max(0.0, start + _INTERRUPT_ITEMS_S - time()); pollint = 0.02)
    isempty(pids) || sleep(_INTERRUPT_SETTLE_S)
    return nothing
end

"""SIGINT in-flight `pmap` work on workers before `rmprocs`."""
const INTERRUPT_DRIVE_WORKERS = Ref{Function}(_interrupt_workers_grouped)

function _interrupt_drive_workers!(pids = nothing)
    nprocs() <= 1 && return nothing
    targets = pids === nothing ? workers() : collect(pids)
    isempty(targets) && return nothing
    _warn_skipped_foreign_workers!("worker interrupt", targets)
    owned = Set(_drive_owned_worker_ids())
    ids = Int[Int(w) for w in targets if Int(w) ∈ owned]
    isempty(ids) && return nothing
    try
        INTERRUPT_DRIVE_WORKERS[](ids)
    catch
    end
    return nothing
end

function register_worker_cleanup!(launch::Union{Nothing, _DriveLaunch} = nothing)
    cleanup_registered = Ref(false)
    function drive_atexit_cleanup()
        cleanup_registered[] && return
        cleanup_registered[] = true

        # Alone, Julia reports nworkers()==1 and workers()==[1] (the driver).
        # nworkers() > 0 would rmprocs([1]) and warn "process 1 not removed".
        if nprocs() > 1
            owned = Int[Int(w) for w in _drive_owned_worker_ids() if w in workers()]
            if !isempty(owned)
                try
                    stop_heartbeat_on_workers!(owned)
                    sleep(_HEARTBEAT_STOP_S)
                catch
                end
            end
        end

        # Also when no worker is left: SIGINT may have ended them.
        _term_drive_programs!()
        if nprocs() > 1
            _rmprocs_drive_owned_workers!(waitfor = _RMPROCS_WAITFOR_S)
        end

        _end_drive_launch!(launch)
        return
    end
    atexit(drive_atexit_cleanup)
    return drive_atexit_cleanup
end

"""
    _teardown_drive_workers_after_run!(drive_atexit_cleanup)

Interrupt owned workers after Ctrl-C, then `rmprocs` DistSSH-launched workers.
Shared by `run_drive_parsed!` and [`cluster`](@ref).
"""
function _teardown_drive_workers_after_run!(drive_atexit_cleanup)
    _ensure_second_sigint_watch!()
    if _drive_was_interrupted()
        writeln_both("\nInterrupted. Cleaning up workers...")
        flush(stdout)
        # A second SIGINT would hit a worker that is still saving its state.
        _wait_sent_worker_interrupt!() || _interrupt_drive_workers!()
    end
    drive_atexit_cleanup !== nothing && drive_atexit_cleanup()
    _drive_was_interrupted() && _retire_distributed_gc_task!()
    return nothing
end
