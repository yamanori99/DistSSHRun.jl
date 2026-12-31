# Shared worker / go-slot launch: pin the real binary, restrict LOAD_PATH,
# unset JULIA_PROJECT so it cannot override `--project=`, and record overrides.

const _LAUNCH_UNSET_ENV = (
    "JULIA_PROJECT",
    "JULIA_NUM_THREADS",
    "JULIA_NUM_GC_THREADS",
    "OPENBLAS_NUM_THREADS",
    "GOTO_NUM_THREADS",
    "OMP_NUM_THREADS",
    "MKL_NUM_THREADS",
    "VECLIB_MAXIMUM_THREADS",
)
const _LAUNCH_LOAD_PATH = "@:@stdlib"

function worker_load_path(; ssh::Bool = false)::String
    # Remote workers: job packages load via `--project=` only.
    ssh && return _LAUNCH_LOAD_PATH
    extras = String[]
    ap = Base.active_project()
    if ap !== nothing
        pd = dirname(String(ap))
        isempty(pd) || push!(extras, pd)
    end
    d = pkgdir(@__MODULE__)
    if d !== nothing && !isempty(d) && !(d in extras)
        push!(extras, d)
    end
    isempty(extras) && return _LAUNCH_LOAD_PATH
    return string(_LAUNCH_LOAD_PATH, ":", join(extras, ":"))
end

function _env_unset_prefix()::String
    parts = String["env"]
    for k in _LAUNCH_UNSET_ENV
        push!(parts, "-u", String(k))
    end
    push!(parts, "-u", "JULIA_LOAD_PATH")
    return join(parts, " ")
end
const _PINNED_JULIA = Dict{String, String}()

function _launch_thread_spec()::String
    n = Threads.nthreads()
    ni = try
        Threads.nthreads(:interactive)
    catch
        0
    end
    return ni > 0 ? "$(n),$(ni)" : string(n)
end

function _launch_opt_level_flag()::Union{Nothing, String}
    n = try
        Int(Base.JLOptions().opt_level)
    catch
        return nothing
    end
    n < 0 && return nothing
    return "-O$(n)"
end

function _launch_check_bounds_flag()::Union{Nothing, String}
    n = try
        Int(Base.JLOptions().check_bounds)
    catch
        return nothing
    end
    n == 1 && return "--check-bounds=yes"
    n == 2 && return "--check-bounds=no"
    return nothing
end

function _launch_cpu_target()::Union{Nothing, String}
    raw = try
        unsafe_string(Base.JLOptions().cpu_target)
    catch
        return nothing
    end
    s = strip(raw)
    (isempty(s) || s == "native") && return nothing
    return s
end

"""Provenance and mixer schema id for launch ranks and worker streams (frozen at `1` for 0.2.0)."""
const SEED_SCHEME = 1
const DOMAIN_JOB = 0x44535348_4a4f4201
const DOMAIN_WORKER = 0x44535348_574f524b
const DOMAIN_ITEM = 0x44535348_4954454d

const _JOB_SEED = Ref{Union{Nothing, UInt64}}(nothing)
const _PLANNED_RANK_QUEUE = Int[]
const _ASSIGNED_RANKS = Int[]
const _PID_TO_RANK = Dict{Int, Int}()
const _NEXT_PMAP_CALL = Ref(1)
const _ITEM_MAP = Dict{Tuple{Int, Int}, Int}()
const _ITEM_LOCK = ReentrantLock()

"""Splitmix-style mix for reproducible seeds (never `Base.hash`)."""
function seed_mix(domain::UInt64, a::UInt64, b::UInt64)::UInt64
    x = xor(domain, xor(a, b * 0x9E3779B97F4A7C15))
    x = xor(x, x >> 30) * 0xBF58476D1CE4E5B9
    x = xor(x, x >> 27) * 0x94D049BB133111EB
    return xor(x, x >> 31)
end

"""One seed for this run. A non-empty `DISTSSH_JOB_SEED` must parse as `UInt64`."""
function job_seed()::UInt64
    existing = _JOB_SEED[]
    existing !== nothing && return existing
    raw = strip(get(ENV, "DISTSSH_JOB_SEED", ""))
    seed = if isempty(raw)
        rand(UInt64)
    else
        DistSSHBase.parse_env_uint64("DISTSSH_JOB_SEED", raw)
    end
    _JOB_SEED[] = seed
    return seed
end

"""Job-wide stream seed (`SEED_SCHEME` 1)."""
function job_domain_seed(job::Integer)::UInt64
    return seed_mix(DOMAIN_JOB, UInt64(job), UInt64(SEED_SCHEME))
end

"""Stable worker seed from the job seed and a plan rank. Does not read `myid()`."""
function worker_seed(job::Integer, rank::Integer)::UInt64
    rank >= 1 || throw(ArgumentError("worker rank must be ≥ 1, got $rank"))
    return seed_mix(DOMAIN_WORKER, UInt64(job), UInt64(rank))
end

"""Per `worker_pmap` item stream seed (`SEED_SCHEME` 1)."""
function job_item_seed(job::Integer, call::Integer, item::Integer)::UInt64
    tag = xor(UInt64(call), UInt64(item) * 0x9E3779B97F4A7C15)
    return seed_mix(DOMAIN_ITEM, UInt64(job), tag)
end

"""Plan-fixed ranks before launch (local head slots, then each host in order)."""
function build_launch_rank_plan(
        head_workers::Integer,
        hosts::AbstractVector{<:Tuple{<:AbstractString, Union{Integer, Nothing}}},
        default_workers::Integer,
    )::Vector{Int}
    out = Int[]
    hw = Int(head_workers)
    hw > 0 && append!(out, 1:hw)
    def = Int(default_workers)
    for (_, spec) in hosts
        n = spec === nothing ? def : Int(spec)
        n > 0 && append!(out, (length(out) + 1):(length(out) + n))
    end
    return out
end

function reset_launch_rank_plan!(ranks::AbstractVector{<:Integer})
    _JOB_SEED[] = nothing
    empty!(_PLANNED_RANK_QUEUE)
    append!(_PLANNED_RANK_QUEUE, Int.(collect(ranks)))
    empty!(_ASSIGNED_RANKS)
    empty!(_PID_TO_RANK)
    lock(_ITEM_LOCK) do
        _NEXT_PMAP_CALL[] = 1
        empty!(_ITEM_MAP)
    end
    return nothing
end

function reset_worker_seeds!()
    return reset_launch_rank_plan!(Int[])
end

function take_worker_rank()::Int
    isempty(_PLANNED_RANK_QUEUE) && throw(
        ArgumentError("launch rank plan exhausted (internal); call reset_launch_rank_plan! first"),
    )
    rank = popfirst!(_PLANNED_RANK_QUEUE)
    push!(_ASSIGNED_RANKS, rank)
    return rank
end

function reserve_worker_ranks!(n::Integer)::Vector{Int}
    n = Int(n)
    n < 1 && return Int[]
    length(_PLANNED_RANK_QUEUE) >= n ||
        throw(ArgumentError("launch rank plan exhausted (need $n ranks, $(length(_PLANNED_RANK_QUEUE)) left)"))
    return [popfirst!(_PLANNED_RANK_QUEUE) for _ in 1:n]
end

function register_launch_rank!(pid::Integer, rank::Integer)
    pid = Int(pid)
    rank = Int(rank)
    _PID_TO_RANK[pid] = rank
    rank in _ASSIGNED_RANKS || push!(_ASSIGNED_RANKS, rank)
    return nothing
end

function unregister_launch_rank!(pid::Integer)
    pid = Int(pid)
    rank = pop!(_PID_TO_RANK, pid, nothing)
    rank === nothing && return nothing
    any(v -> v == rank, values(_PID_TO_RANK)) && return nothing
    filter!(r -> r != rank, _ASSIGNED_RANKS)
    return nothing
end

"""
Launch plan rank for a worker `pid`, or `nothing` when unknown.

Ranks are fixed before `addprocs` via the launch plan. Provenance lists each
assigned rank under `provenance.seeds.workers`; the 0.2.0 cluster manager reads
the same map.
"""
function launch_rank(pid::Integer)::Union{Nothing, Int}
    return get(_PID_TO_RANK, Int(pid), nothing)
end

"""One id per `worker_pmap` call, taken on process 1 before `pmap` starts."""
function _take_pmap_call()::Int
    return lock(_ITEM_LOCK) do
        call = _NEXT_PMAP_CALL[]
        _NEXT_PMAP_CALL[] = call + 1
        return call
    end
end

function _note_item!(call::Integer, item::Integer, rank::Integer)
    lock(_ITEM_LOCK) do
        _ITEM_MAP[(Int(call), Int(item))] = Int(rank)
    end
    return nothing
end

"""`DISTSSH_BLAS_THREADS` when the operator set it, else `nothing`."""
function _explicit_blas_threads()::Union{Nothing, String}
    raw = strip(get(ENV, "DISTSSH_BLAS_THREADS", ""))
    isempty(raw) && return nothing
    return raw
end

"""Positive `DISTSSH_BLAS_THREADS` when set; else `nothing`."""
function _requested_worker_blas_count()::Union{Nothing, Int}
    raw = _explicit_blas_threads()
    raw === nothing && return nothing
    n = tryparse(Int, raw)
    (n === nothing || n < 1) &&
        throw(ArgumentError("DISTSSH_BLAS_THREADS must be a positive integer, got $(repr(raw))"))
    return n
end

# jetls: expect-next=binding/unused/global -- only tests use it
"""`addprocs` keyword args for BLAS threading on workers."""
function worker_addprocs_blas_kwargs()::NamedTuple
    _requested_worker_blas_count() === nothing && return NamedTuple()
    return (enable_threaded_blas = true,)
end

"""
Run `join`, which calls `addprocs`. Ctrl-C ends only the wait for it.

With task cancellation (Julia 1.15), the tasks that `Distributed` starts here for the messages
of the workers would take the Ctrl-C of the caller too. All connections would end with it, and
an item could not save its state.
"""
function _join_workers(join)::Vector{Int}
    return isdefined(Base, :CANCEL_TOKEN) ? _wait_outside_sigint(join, rmprocs) : join()
end

"""
Run `f` in a task of its own, and wait for it. Ctrl-C of the caller ends `f` only while the
caller waits here. `undo` gets a result that comes in spite of it.

`f` has to end then: `addprocs` holds a lock until the new worker has answered, `rmprocs`
waits for that lock, and the cleanup may have ended the worker already.
"""
function _wait_outside_sigint(f, undo)
    source = isdefined(Base, :CANCEL_TOKEN) ? Base.CancellationTokenSource() : nothing
    token = source === nothing ? nothing : Base.CancellationToken(source)
    task = @async _with_captured_token(f, token)
    try
        wait(task; throw = false)
    catch
        source === nothing || Base.cancel!(source)
        @async _noncancellable() do
            wait(task; throw = false)
            istaskfailed(task) || undo(fetch(task))
        end
        rethrow()
    end
    istaskfailed(task) && throw(task.exception)
    return fetch(task)
end

function _addprocs_one_local(julia_bin, flags, env)
    return _join_workers() do
        _requested_worker_blas_count() === nothing && return addprocs(
            1;
            exename = julia_bin,
            exeflags = flags,
            env = env,
            topology = topology_for_launch(),
        )
        return addprocs(
            1;
            exename = julia_bin,
            exeflags = flags,
            env = env,
            topology = topology_for_launch(),
            enable_threaded_blas = true,
        )
    end
end

function _addprocs_one_ssh(machine, exename, sshflags, project, flags, env)
    return _join_workers() do
        _requested_worker_blas_count() === nothing && return addprocs(
            [(machine, 1)];
            exename = exename,
            sshflags = sshflags,
            dir = project,
            tunnel = ssh_tunnel_enabled(),
            cmdline_cookie = false,
            exeflags = flags,
            env = env,
            topology = topology_for_launch(),
        )
        return addprocs(
            [(machine, 1)];
            exename = exename,
            sshflags = sshflags,
            dir = project,
            tunnel = ssh_tunnel_enabled(),
            cmdline_cookie = false,
            exeflags = flags,
            env = env,
            topology = topology_for_launch(),
            enable_threaded_blas = true,
        )
    end
end

const _WORKER_PKG_UUID = Base.UUID("44cfe95a-1eb2-52ea-b672-e2afdf69b78f")
const _WORKER_PKG_PRECOMPILE_EXPR = :(
    let
        pkg = Base.PkgId($(_WORKER_PKG_UUID), "Pkg")
        mod = Base.invokelatest(Base.require, pkg)
        Base.invokelatest(() -> mod.precompile(; io = devnull))
        nothing
    end
)

function _worker_blas_apply_expr(n::Int)
    return :((using LinearAlgebra; BLAS.set_num_threads($(n)); BLAS.get_num_threads()))
end

function _apply_worker_blas_threads!(wids::AbstractVector{<:Integer})
    want = _requested_worker_blas_count()
    want === nothing && return nothing
    ex_set = _worker_blas_apply_expr(want)
    for wid in wids
        w = Int(wid)
        actual = remotecall_fetch(Core.eval, w, Main, ex_set)
        actual == want && continue
        host = remotecall_fetch(Core.eval, w, Main, :(gethostname()))
        rank_s = remotecall_fetch(
            Core.eval,
            w,
            Main,
            :(get(ENV, "DISTSSH_WORKER_RANK", string(myid()))),
        )
        error(
            "BLAS thread count on $(host) (rank $(rank_s)): requested $(want), got $(actual)",
        )
    end
    return nothing
end

"""Flags every worker / go slot gets (`--project=` plus pin flags)."""
function worker_exeflag_strings(
        project::AbstractString;
        local_cpu::Bool = false,
        job_id::Union{Nothing, AbstractString} = nothing,
        launch_tag::AbstractString = "",
    )::Vector{String}
    flags = String[
        "--project=$(project)",
        "--startup-file=no",
        "--history-file=no",
        "--threads=$(_launch_thread_spec())",
    ]
    opt = _launch_opt_level_flag()
    opt === nothing || push!(flags, opt)
    cb = _launch_check_bounds_flag()
    cb === nothing || push!(flags, cb)
    if local_cpu
        cpu = _launch_cpu_target()
        cpu === nothing || push!(flags, "-C$(cpu)")
    end
    mark = worker_mark_eval_arg(job_id, launch_tag)
    mark === nothing || push!(flags, mark)
    return flags
end

"""Env pairs for workers. `JULIA_PROJECT` matches `--project=` so LocalManager does not copy the parent."""
function worker_env_pairs(
        project::AbstractString;
        ssh::Bool = false,
        extra::AbstractVector{<:Pair{<:AbstractString, <:AbstractString}} = Pair{String, String}[],
        rank::Union{Nothing, Integer} = nothing,
    )
    n = Threads.nthreads()
    pairs = Pair{String, String}[
        "JULIA_PROJECT" => String(project),
        "JULIA_LOAD_PATH" => worker_load_path(; ssh = ssh),
        "JULIA_NUM_THREADS" => string(n),
    ]
    blas = _explicit_blas_threads()
    if blas !== nothing
        push!(pairs, "OPENBLAS_NUM_THREADS" => blas)
        push!(pairs, "OMP_NUM_THREADS" => blas)
    end
    if rank !== nothing
        seed = job_seed()
        r = Int(rank)
        push!(pairs, "DISTSSH_JOB_SEED" => string(seed))
        push!(pairs, "DISTSSH_WORKER_RANK" => string(r))
        push!(pairs, "DISTSSH_WORKER_SEED" => string(worker_seed(seed, r)))
    end
    id = resolved_kit_job_id()
    id === nothing || push!(pairs, "DISTSSH_JOB_ID" => id)
    for p in extra
        push!(pairs, String(first(p)) => String(last(p)))
    end
    return pairs
end

function launch_override_names(ambient)::Vector{String}
    names = String[]
    for k in _LAUNCH_UNSET_ENV
        v = get(ambient, k, nothing)
        (v isa AbstractString && !isempty(strip(v))) && push!(names, k)
    end
    lp = get(ambient, "JULIA_LOAD_PATH", nothing)
    if lp isa AbstractString && !isempty(strip(lp)) && strip(lp) != _LAUNCH_LOAD_PATH
        push!(names, "JULIA_LOAD_PATH")
    end
    return unique!(names)
end

function launch_override_notice(host::AbstractString, names::AbstractVector{<:AbstractString})::String
    isempty(names) && return ""
    return string(host, ": launch overrides ", join(names, ", "))
end

function pin_local_julia(spec::Union{Nothing, AbstractString} = nothing)::String
    starter = resolve_controller_julia(spec)
    key = "local\0$(starter)"
    cached = get(_PINNED_JULIA, key, nothing)
    cached isa String && return cached
    out = strip(read(`$(starter) --startup-file=no -e 'print(joinpath(Sys.BINDIR, "julia"))'`, String))
    isempty(out) && return starter
    _PINNED_JULIA[key] = String(out)
    return String(out)
end

function pin_remote_julia(
        host::AbstractString,
        spec::Union{Nothing, AbstractString} = nothing,
    )::Union{Nothing, String}
    h = String(host)
    starter = resolve_remote_julia(h, spec)
    starter === nothing && return nothing
    key = h * "\0" * starter
    cached = get(_PINNED_JULIA, key, nothing)
    cached isa String && return cached
    pq = _remote_julia_path_sh(starter)
    inner = string(pq, " --startup-file=no -e 'print(joinpath(Sys.BINDIR, \"julia\"))'")
    code, out, err = _remote_shell_status_parts(h, inner)
    if code != 0
        detail = DistSSHBase.shell_status_failure_message(out, err, code)
        throw(ArgumentError("could not resolve the remote Julia executable on $(h): $detail"))
    end
    p = strip(out)
    isempty(p) && throw(
        ArgumentError("could not resolve the remote Julia executable on $(h)"),
    )
    _PINNED_JULIA[key] = String(p)
    return String(p)
end

# Runs next to an SSH worker and ends it when the ssh connection of its launch is
# gone. Without it a worker that computes without a yield goes on, and its result
# can land in the next run. The connection is seen by its sshd process on this
# host: Distributed closes the worker's stdin, and the controller may drop its end
# of that pipe while the run is healthy. No sshd above the worker (another ssh
# server): no watch. The command line is compared before a signal, because the pid
# can belong to another process by then. The programs that the worker started end after it,
# unless SIGUSR1 said that the script had ended by itself.
const _DRIVE_WATCH_PID_ENV = "DISTSSH_INTERNAL_DRIVE_WATCH_PID"
const _DRIVE_WORKER_WATCH_SH = """
$(_PROGRAMS_SH)
tag=\$1
shift
(
  trap '' INT HUP
  stay=
  trap 'stay=1' USR1
  PATH="\$PATH:/usr/bin:/bin"
  up=\$PPID
  while :; do
    case "\$(ps -o comm= -p "\$up" 2> /dev/null)" in
      *sshd*) break ;;
    esac
    up=\$(ps -o ppid= -p "\$up" 2> /dev/null | tr -d ' ')
    [ "\${up:-0}" -gt 1 ] || exit 0
  done
  group=\$(distssh_own_group "\$\$")
  programs=
  end_programs() {
    [ -n "\$stay" ] || distssh_end_programs "\$programs
\$(distssh_programs "\$\$" "" "\$group")"
  }
  kill -0 "\$up" 2> /dev/null || exit 0
  while kill -0 "\$up" 2> /dev/null; do
    kill -0 "\$\$" 2> /dev/null || { end_programs; exit 0; }
    sleep 1
  done
  worker_is_up() {
    case "\$(ps -ww -o args= -p "\$1" 2> /dev/null)" in
      *"\$tag"*) return 0 ;;
    esac
    return 1
  }
  worker_is_up "\$\$" && programs=\$(distssh_programs "\$\$" "" "\$group") && kill -TERM "\$\$"
  n=0
  while worker_is_up "\$\$"; do
    n=\$((n + 1))
    [ "\$n" -gt 5 ] && { kill -KILL "\$\$"; break; }
    sleep 1
  done
  end_programs
) < /dev/null > /dev/null 2>&1 &
export $(_DRIVE_WATCH_PID_ENV)=\$!
exec "\$@"
"""

"""Command in front of the worker flags. With `launch_tag`, a watcher runs next to the worker."""
function ssh_worker_exename(julia_path::AbstractString; launch_tag::AbstractString = "")::Cmd
    argv = isempty(launch_tag) ? String["env"] :
        String["sh", "-c", _DRIVE_WORKER_WATCH_SH, _DRIVE_WATCH_NAME, String(launch_tag), "env"]
    for k in _LAUNCH_UNSET_ENV
        push!(argv, "-u", String(k))
    end
    # Set LOAD_PATH here. `env -u JULIA_LOAD_PATH` would drop the value
    # Distributed exported on the SSH command line.
    push!(argv, "JULIA_LOAD_PATH=$(_LAUNCH_LOAD_PATH)")
    push!(argv, String(julia_path))
    return Cmd(argv)
end

function ssh_addprocs_machine_bind(host::AbstractString, bind::AbstractString)::String
    return string(ssh_addprocs_machine(host), " ", String(strip(bind)))
end

# jetls: expect-next=binding/unused/global -- only tests use it
function ssh_addprocs_bind_localhost(host::AbstractString)::String
    return ssh_addprocs_machine_bind(host, "127.0.0.1")
end

function ssh_tunnel_enabled()::Bool
    return DistSSHBase.env_flag("DISTSSH_SSH_TUNNEL", ENV; default = true)
end

"""
Restore the caller's task-local default RNG after `f` returns (even when `f` throws).

Uses only `Random.default_rng`, `copy`, and `copy!`. Worker launch may call
`Distributed.cluster_cookie` and `addprocs`, which can advance the controller
task's default RNG on some Julia versions; on others they may not. Restoring the
saved RNG makes the outcome the same as if launch had not consumed that stream.
`addprocs` can still spawn internal tasks that advance split RNG state; Julia
does not expose a public API to rewind child-task streams, so only this task's
default RNG is restored. Call `Random.seed!` again once the cluster is up when
you need bit-identical streams to a script that never started workers.

Call this around `ensure_run_cluster_cookie!` and every `addprocs` on the
controller, in the task that calls `addprocs`.
"""
function preserve_task_local_default_rng(f::Function)
    rng = default_rng()
    saved = copy(rng)
    try
        return f()
    finally
        copy!(rng, saved)
    end
end

# Distributed has no public "multiprocessing initialized" API. `inited` matches
# whether `cluster_cookie` / `addprocs` have run on this process. Drop this probe
# when stdlib exposes a stable replacement and update `verify_distributed_init_probe!`.
function _distributed_inited_value()::Bool
    flag = getfield(Distributed, :inited)
    flag isa Ref{Bool} && return flag[]
    flag isa Base.Threads.Atomic{Bool} && return flag[]
    error(
        "Distributed init probe: :inited has type $(typeof(flag)); " *
            "update _distributed_inited_value",
    )
end

function _distributed_multi_initialized()::Bool
    nprocs() > 1 && return true
    return _distributed_inited_value()
end

# jetls: expect-next=binding/unused/global -- only tests use it
"""
Loud check that the Distributed `inited` probe still matches stdlib layout.
Called from cluster-cookie tests so CI fails if the internal layout changes.
"""
function verify_distributed_init_probe!()
    isdefined(Distributed, :inited) ||
        error("Distributed init probe: missing binding :inited; update _distributed_inited_value")
    _distributed_inited_value()
    return nothing
end

"""
Set a per-run cluster cookie before the first worker. Never log the value.

Runs inside [`preserve_task_local_default_rng`](@ref) on the controller. Does
not replace a cookie you already chose: if Distributed is already initialized
(for example after `Distributed.cluster_cookie` or `addprocs` in your script),
the existing cookie is kept. The new cookie uses `RandomDevice`, not the
default RNG.
"""
function ensure_run_cluster_cookie!()::Nothing
    nprocs() > 1 && return nothing
    _distributed_multi_initialized() && return nothing
    Distributed.cluster_cookie(randstring(RandomDevice(), 16))
    return nothing
end

function _worker_precompile_rank(wid::Int)::String
    return try
        string(
            remotecall_fetch(
                Core.eval,
                wid,
                Main,
                :(get(ENV, "DISTSSH_WORKER_RANK", string(myid()))),
            ),
        )
    catch
        string(wid)
    end
end

function _worker_precompile_host(wid::Int)::String
    return try
        string(remotecall_fetch(Core.eval, wid, Main, :(gethostname())))
    catch
        return "worker $wid"
    end
end

function _warn_worker_project_precompile!(
        wid::Int,
        project::AbstractString,
        headline::AbstractString;
        err::Union{Nothing, Exception} = nothing,
    )::Nothing
    host = _worker_precompile_host(wid)
    rank = _worker_precompile_rank(wid)
    proj = String(project)
    msg = "Warning: worker project precompile on $(host) (rank $(rank)), project=$(proj): $(headline)"
    err === nothing || (msg *= "\n$(sprint(showerror, err))")
    print_warn(msg * "\n"; io = stderr)
    return nothing
end

# Evaluated on the worker: the path is one of its machine, not of this one.
_dir_is_writable_expr(p::String) =
    :(isdir($p) && Base.Filesystem.iswritable($p))

function _precompile_worker_project!(wid::Int, project::AbstractString)::Bool
    p = String(project)
    writable = try
        remotecall_fetch(Core.eval, wid, Main, _dir_is_writable_expr(p))::Bool
    catch e
        _warn_worker_project_precompile!(wid, p, "precompile failed"; err = e)
        return false
    end
    if !writable
        _warn_worker_project_precompile!(
            wid,
            p,
            "project directory is not writable; precompile not attempted",
        )
        return true
    end
    try
        remotecall_wait(Core.eval, wid, Main, _WORKER_PKG_PRECOMPILE_EXPR)
        return true
    catch e
        _interruptish(e) && rethrow()
        _warn_worker_project_precompile!(wid, p, "precompile failed"; err = e)
        return false
    end
end

function go_slot_julia_argv(
        julia_bin::AbstractString,
        project::AbstractString,
        script::AbstractString,
        script_args;
        local_cpu::Bool = true,
        extra_L::AbstractVector{<:AbstractString} = String[],
    )::Vector{String}
    argv = String[String(julia_bin)]
    append!(argv, worker_exeflag_strings(project; local_cpu = local_cpu))
    for p in extra_L
        push!(argv, "-L", String(p))
    end
    push!(argv, String(script))
    append!(argv, collect(String, script_args))
    return argv
end

function _rmprocs_added_since(before::AbstractSet{<:Integer})
    leftover = Int[w for w in workers() if w ∉ before]
    for w in leftover
        unregister_launch_rank!(w)
    end
    try
        isempty(leftover) || rmprocs(leftover; waitfor = 30)
    catch
    end
    return nothing
end

function _add_local_drive_workers!(
        n::Int,
        project::AbstractString,
        julia_bin::AbstractString;
        ranks::Union{Nothing, AbstractVector{<:Integer}} = nothing,
        verify_project::Bool = true,
    )
    n < 1 && return nothing
    rank_list = if ranks !== nothing
        length(ranks) == n ||
            throw(ArgumentError("ranks length ($(length(ranks))) != worker count ($n)"))
        Int.(collect(ranks))
    else
        isempty(_PLANNED_RANK_QUEUE) && reset_launch_rank_plan!(collect(1:n))
        reserve_worker_ranks!(n)
    end
    flags = Cmd(
        worker_exeflag_strings(
            project;
            local_cpu = true, job_id = resolved_kit_job_id(), launch_tag = _DRIVE_LAUNCH_TAG[],
        )
    )
    before = Set(workers())
    try
        for (i, rank) in enumerate(rank_list)
            env = worker_env_pairs(project; ssh = false, rank = rank)
            joined = _addprocs_one_local(julia_bin, flags, env)
            just = Int[Int(w) for w in joined]
            for w in just
                register_launch_rank!(w, rank)
            end
            _mark_workers_launched!(just, project)
            _apply_worker_blas_threads!(just)
            i == 1 || continue
            added = sort!(just)
            verify_project ||
                continue
            isempty(added) || _precompile_worker_project!(first(added), project)
        end
    catch
        _rmprocs_added_since(before)
        rethrow()
    end
    return nothing
end

function _add_ssh_drive_workers!(
        machine::AbstractString,
        n::Int,
        julia_bin::AbstractString,
        project::AbstractString,
        sshflags::Cmd,
        placement_ssh_endpoint::AbstractString;
        ranks::Union{Nothing, AbstractVector{<:Integer}} = nothing,
    )
    n < 1 && return nothing
    rank_list = if ranks !== nothing
        length(ranks) == n ||
            throw(ArgumentError("ranks length ($(length(ranks))) != worker count ($n)"))
        Int.(collect(ranks))
    else
        isempty(_PLANNED_RANK_QUEUE) && reset_launch_rank_plan!(collect(1:n))
        reserve_worker_ranks!(n)
    end
    flags = Cmd(
        worker_exeflag_strings(
            project;
            local_cpu = false, job_id = resolved_kit_job_id(), launch_tag = _DRIVE_LAUNCH_TAG[],
        )
    )
    exename = ssh_worker_exename(julia_bin; launch_tag = _DRIVE_LAUNCH_TAG[])
    before = Set(workers())
    try
        for (i, rank) in enumerate(rank_list)
            env = worker_env_pairs(project; ssh = true, rank = rank)
            joined = _addprocs_one_ssh(machine, exename, sshflags, project, flags, env)
            just = Int[Int(w) for w in joined]
            for w in just
                register_launch_rank!(w, rank)
            end
            _send_forward_env!(just)
            _register_worker_placement_ssh_endpoints!(just, placement_ssh_endpoint)
            _mark_workers_launched!(just, project)
            _apply_worker_blas_threads!(just)
            i == 1 || continue
            added = sort!(just)
            isempty(added) && return nothing
            _precompile_worker_project!(first(added), project)
        end
    catch
        _rmprocs_added_since(before)
        rethrow()
    end
    return nothing
end

function go_remote_julia_prefix(
        julia_bin::AbstractString;
        blas::Union{Nothing, AbstractString} = nothing,
    )::String
    jb = _remote_shell_path_word(julia_bin)
    flags = worker_exeflag_strings("."; local_cpu = false)
    flag_s = sprint() do io
        for f in flags
            print(io, ' ', posix_quote(f))
        end
    end
    blas_s = blas === nothing ? "" :
        " OPENBLAS_NUM_THREADS=$(posix_quote(String(blas))) OMP_NUM_THREADS=$(posix_quote(String(blas)))"
    return "$(_env_unset_prefix())$blas_s JULIA_LOAD_PATH=$(posix_quote(_LAUNCH_LOAD_PATH)) $(jb)$(flag_s)"
end
