# One drive boundary for Ctrl-C.
#
# The outer dynamic scope does not see the captured cancellation token, so
# cleanup (`finally`) can write, wait, and restore. The driver body re-enters
# that same token, so Ctrl-C still interrupts `pmap`. This does not call
# `without_cancel` around the whole frame, and it does not clear or consume
# the cancellation source.
#
# Task cancellation (`Base.CANCEL_TOKEN`, `CancellationRequest`) exists only on
# Julia builds that define it (e.g. some 1.14 alphas; reverted from 1.14.0-beta1
# through 1.14.x, #64651). Later releases may add it again; paths follow
# `isdefined(Base, :CANCEL_TOKEN)`. Without it, shims are `f()` / `false`.
#
# A second Ctrl-C during cleanup exits 130 and prints one line. Without
# cancellation (no `Base.CANCEL_TOKEN`), that uses `signal` and `_exit(130)`. The
# handler must not call `jl_exit`: not async-signal-safe; on macOS, teardown can
# SIGSEGV after worker cleanup. With cancellation, Julia owns SIGINT in its
# listener; `signal` / `exit_on_sigint` can drop the listener or deadlock in
# `jl_exit_thread0`. A fresh episode and a task bound to it call `jl_exit`.

const _DRIVE_INTERRUPTED = Ref(false)
const _DRIVE_FRAME_DEPTH = Ref(0)
const _FRAME_CANCEL_TOKEN = Ref{Any}(nothing)
const _SECOND_SIGINT_ARMED = Ref(false)
const _SECOND_SIGINT_BYTES = UInt8[]
const _OLD_SIGINT_HANDLER = Ref{Ptr{Cvoid}}(C_NULL)
# Without cancellation, SIGINT hits whichever thread is outside `sigatomic`.
# A libuv helper that runs the Julia handler segfaults. Block SIGINT on those
# helpers and wake the drive task from the event loop. With `CANCEL_TOKEN`,
# delivery uses the scoped token instead.
const _JULIA_SIGINT_HANDLER = Ref{Ptr{Cvoid}}(C_NULL)
const _MAIN_SIGINT_INSTALLED = Ref(false)
const _MAIN_SIGINT_TASK = Ref{Any}(nothing)
const _MAIN_SIGINT_ASYNC = Ref{Any}(nothing)
const _MAIN_HANDLE = Ref{Ptr{Cvoid}}(C_NULL)
const _MAIN_SIGINT_DELIVERED = Ref(false)
# The worker interrupt sent when `main` did not end soon after the first Ctrl-C.
const _WORKER_INTERRUPT_TASK = Ref{Union{Nothing, Task}}(nothing)
const _WORKER_INTERRUPT_SENT = Ref(false)
const _POOL_SIGINT_BLOCKED = Ref(false)
const _SECOND_WATCH_STARTED = Ref(false)
const _SAVED_SIGINT_EPISODE = Ref{Any}(nothing)

# Filled when the second-SIGINT handler is armed. The handler only reads these
# and calls `kill` (async-signal-safe).
const _SECOND_SIGINT_KILL_CAP = 256
const _SECOND_SIGINT_KILL_PIDS = Vector{Cint}(undef, _SECOND_SIGINT_KILL_CAP)
const _SECOND_SIGINT_KILL_GROUP = Vector{UInt8}(undef, _SECOND_SIGINT_KILL_CAP)
const _SECOND_SIGINT_KILL_COUNT = Ref(0)
const _SIGKILL = Cint(9)

function _clear_second_sigint_kill_list!()
    _SECOND_SIGINT_KILL_COUNT[] = 0
    return nothing
end

function _local_drive_worker_ospid(wid::Integer)::Union{Nothing, Cint}
    try
        w = Distributed.map_pid_wrkr[Int(wid)]
        w isa Distributed.Worker || return nothing
        w.manager isa Distributed.LocalManager || return nothing
        ospid = w.config.ospid
        if ospid isa Integer
            ospid_int = Int(ospid)
            ospid_int > 0 && return Cint(ospid_int)
        end
        return nothing
    catch
        return nothing
    end
end

"""Record owned local worker OS pids for a hard exit that skips `rmprocs`."""
function _fill_second_sigint_local_kill_list!()
    _clear_second_sigint_kill_list!()
    n = 0
    for wid in _drive_owned_worker_ids()
        ospid = _local_drive_worker_ospid(wid)
        ospid === nothing && continue
        n >= _SECOND_SIGINT_KILL_CAP && break
        group = UInt8(0)
        if Sys.isunix()
            if ccall(:setpgid, Cint, (Cint, Cint), ospid, ospid) == 0
                group = UInt8(1)
            end
        end
        n += 1
        _SECOND_SIGINT_KILL_PIDS[n] = ospid
        _SECOND_SIGINT_KILL_GROUP[n] = group
    end
    _SECOND_SIGINT_KILL_COUNT[] = n
    return nothing
end

function _kill_second_sigint_local_workers!()
    n = _SECOND_SIGINT_KILL_COUNT[]
    n == 0 && return nothing
    GC.@preserve _SECOND_SIGINT_KILL_PIDS _SECOND_SIGINT_KILL_GROUP begin
        for i in 1:n
            pid = _SECOND_SIGINT_KILL_PIDS[i]
            target = _SECOND_SIGINT_KILL_GROUP[i] != 0 ? -pid : pid
            ccall(:kill, Cint, (Cint, Cint), target, _SIGKILL)
        end
    end
    return nothing
end

# Async-signal-safe twin of [`_kill_second_sigint_local_workers!`](@ref).
function _kill_second_sigint_local_workers_signal_safe!()
    n = _SECOND_SIGINT_KILL_COUNT[]
    i = 1
    while i <= n
        pid = _SECOND_SIGINT_KILL_PIDS[i]
        if _SECOND_SIGINT_KILL_GROUP[i] != 0
            ccall(:kill, Cint, (Cint, Cint), -pid, _SIGKILL)
        else
            ccall(:kill, Cint, (Cint, Cint), pid, _SIGKILL)
        end
        i += 1
    end
    return nothing
end

"""Process-wide: a drive Ctrl-C has been accepted. `main` reads this."""
function _mark_interrupted!()
    _DRIVE_INTERRUPTED[] = true
    return nothing
end

_drive_was_interrupted()::Bool = _DRIVE_INTERRUPTED[]

function _clear_interrupted!()
    _DRIVE_INTERRUPTED[] = false
    return nothing
end

function _noncancellable(f)
    if isdefined(Base, :CANCEL_TOKEN)
        return Base.ScopedValues.with(f, Base.CANCEL_TOKEN => nothing)
    else
        return f()
    end
end

function _capture_cancel_token()
    if isdefined(Base, :CANCEL_TOKEN)
        return Base.CANCEL_TOKEN[]
    else
        return nothing
    end
end

function _with_captured_token(f, token)
    if isdefined(Base, :CANCEL_TOKEN)
        return Base.ScopedValues.with(f, Base.CANCEL_TOKEN => token)
    else
        return f()
    end
end

"""True when this dynamic scope's token is already cancelled."""
function _caller_token_cancelled()::Bool
    if isdefined(Base, :CANCEL_TOKEN) && isdefined(Base, :iscancelled)
        tok = Base.CANCEL_TOKEN[]
        tok isa Base.CancellationToken || return false
        return Base.iscancelled(tok)
    else
        return false
    end
end

"""True from the moment Ctrl-C reached this run, seen from any task. Ctrl-C ends workers too."""
function _run_got_sigint()::Bool
    _MAIN_SIGINT_DELIVERED[] && return true
    _drive_was_interrupted() && return true
    if isdefined(Base, :CANCEL_TOKEN) && isdefined(Base, :iscancelled)
        tok = _FRAME_CANCEL_TOKEN[]
        return tok isa Base.CancellationToken && Base.iscancelled(tok)
    else
        return false
    end
end

"""True when `e` says that a worker process ended, wrappers opened."""
function _is_worker_exit(e)::Bool
    e isa Distributed.ProcessExitedException && return true
    e isa LoadError && return _is_worker_exit(e.error)
    e isa TaskFailedException && return _is_worker_exit(e.task.exception)
    e isa CompositeException && return any(_is_worker_exit, e.exceptions)
    e isa CapturedException && return _is_worker_exit(e.ex)
    e isa RemoteException && return _is_worker_exit(e.captured)
    return false
end

"""
Ctrl-C, including a worker `RemoteException` raised while this task's
token is already cancelled (the worker observed the press first).
Also a worker that ended after `main` got Ctrl-C: SIGINT stops an idle worker.
"""
function _interruptish(e)::Bool
    is_sigint(e) && return true
    _MAIN_SIGINT_DELIVERED[] && _is_worker_exit(e) && return true
    _caller_token_cancelled() || return false
    return isstructtype(typeof(e)) && hasfield(typeof(e), :captured)
end

"""True for `Base.CancellationRequest` (cancellation builds), not `InterruptException`."""
function _is_cancellation_request(e)::Bool
    if isdefined(Base, :CancellationRequest)
        return e isa Base.CancellationRequest
    else
        return false
    end
end

"""`InterruptException` or `CancellationRequest`, wrappers removed."""
function _bare_sigint(e)
    e isa InterruptException && return e
    _is_cancellation_request(e) && return e
    e isa LoadError && return _bare_sigint(e.error)
    e isa TaskFailedException && return _bare_sigint(e.task.exception)
    if e isa CompositeException
        for part in e.exceptions
            is_sigint(part) && return _bare_sigint(part)
        end
    end
    return e
end

function _second_sigint_message()::String
    return "Cleanup skipped after a second interrupt. Run `$(cli_m()) help drive` for flags."
end

# Installed only after the first interrupt. `kill` + `write` + `_exit` (no alloc).
function _second_sigint_handler(_signum::Cint)::Cvoid
    # Not armed: the call from `_second_sigint_cfun` that compiles this.
    _SECOND_SIGINT_ARMED[] || return
    _kill_second_sigint_local_workers_signal_safe!()
    bytes = _SECOND_SIGINT_BYTES
    if !isempty(bytes)
        ccall(:write, Cssize_t, (Cint, Ptr{UInt8}, Csize_t), 2, pointer(bytes), sizeof(bytes))
    end
    return ccall(:_exit, Union{}, (Cint,), Cint(130))
end

# Created at runtime. A top-level `@cfunction` is baked into the package image
# and is not a valid handler after load.
const _SECOND_SIGINT_CFUN = Ref{Ptr{Cvoid}}(C_NULL)

# `signal` returns `SIG_ERR` on failure. `C_NULL` is `SIG_DFL`, a real disposition.
const _SIG_ERR = reinterpret(Ptr{Cvoid}, -1)

function _second_sigint_cfun()::Ptr{Cvoid}
    ptr = _SECOND_SIGINT_CFUN[]
    ptr == C_NULL || return ptr
    ptr = @cfunction(_second_sigint_handler, Cvoid, (Cint,))
    # Julia compiles a `@cfunction` on its first call. Inside a signal that
    # deadlocks when the interrupted thread is compiling, so call it here.
    _SECOND_SIGINT_ARMED[] || ccall(ptr, Cvoid, (Cint,), Cint(2))
    _SECOND_SIGINT_CFUN[] = ptr
    return ptr
end

"""First Ctrl-C: remember it, and make the next Ctrl-C exit 130 immediately."""
function _accept_drive_sigint!()
    _mark_interrupted!()
    _arm_second_sigint!()
    return nothing
end

function _write_second_sigint_line()
    bytes = _SECOND_SIGINT_BYTES
    isempty(bytes) && return nothing
    GC.@preserve bytes begin
        ccall(:write, Cssize_t, (Cint, Ptr{UInt8}, Csize_t), 2, pointer(bytes), sizeof(bytes))
    end
    return nothing
end

function _second_sigint_watch()
    try
        while _SECOND_SIGINT_ARMED[]
            sleep(0.05)
        end
    catch e
        is_sigint(e) || rethrow()
        # The episode token is still cancelled. Leave it before `jl_exit`.
        _noncancellable() do
            _kill_second_sigint_local_workers!()
            _write_second_sigint_line()
            ccall(:jl_exit, Union{}, (Int32,), Int32(130))
        end
    end
    return nothing
end

"""
When `Base.CANCEL_TOKEN` exists, bind one task to a fresh ^C episode so the
next press exits. Cleanup stays non-cancellable. No-op until the first press
and on builds without cancellation.
"""
function _ensure_second_sigint_watch!()
    if isdefined(Base, :CANCEL_TOKEN) &&
            isdefined(Base, :sigint_new_episode!) &&
            isdefined(Base, :_sigint_episode)
        _SECOND_SIGINT_ARMED[] || return nothing
        _SECOND_WATCH_STARTED[] && return nothing
        _SECOND_WATCH_STARTED[] = true
        Base.exit_on_sigint(false)
        _SAVED_SIGINT_EPISODE[] = Base._sigint_episode[]
        tok = Base.sigint_new_episode!()
        @async Base.ScopedValues.with(_second_sigint_watch, Base.CANCEL_TOKEN => tok)
        # Reach `sleep` before cleanup blocks the scheduler in a foreign call.
        yield()
    end
    return nothing
end

function _restore_sigint_episode!()
    saved = _SAVED_SIGINT_EPISODE[]
    _SAVED_SIGINT_EPISODE[] = nothing
    saved isa Tuple || return nothing
    src = saved[1]
    if isdefined(Base, :CancellationTokenSource) &&
            isdefined(Base, :sigint_new_episode!)
        if src isa Base.CancellationTokenSource
            Base.sigint_new_episode!(src)
            return nothing
        end
    end
    if isdefined(Base, :sigint_close_episode!)
        Base.sigint_close_episode!()
    end
    return nothing
end

function _arm_second_sigint!()
    _SECOND_SIGINT_ARMED[] && return nothing
    isdefined(Base, :CANCEL_TOKEN) || _second_sigint_cfun()
    _fill_second_sigint_local_kill_list!()
    empty!(_SECOND_SIGINT_BYTES)
    append!(_SECOND_SIGINT_BYTES, codeunits(_second_sigint_message()))
    push!(_SECOND_SIGINT_BYTES, UInt8('\n'))
    # The bytes are published before the press can exit the process.
    _SECOND_SIGINT_ARMED[] = true
    if isdefined(Base, :CANCEL_TOKEN)
        # `exit_on_sigint(true)` takes `jl_exit_thread0`, which deadlocks
        # against cleanup on this thread. Stay on the cancel path.
        Base.exit_on_sigint(false)
    else
        _block_helper_sigint!()
        # `jl_exit` from this thread deadlocks inside cleanup. Block SIGINT
        # here so the listener's thread runs the hard-exit handler.
        _block_this_thread_sigint!()
        old = ccall(
            :signal, Ptr{Cvoid}, (Cint, Ptr{Cvoid}), Cint(2), _second_sigint_cfun(),
        )
        if old == _SIG_ERR
            _SECOND_SIGINT_ARMED[] = false
            _clear_second_sigint_kill_list!()
            return nothing
        end
        _OLD_SIGINT_HANDLER[] = old
    end
    return nothing
end

function _disarm_second_sigint!()
    _SECOND_SIGINT_ARMED[] || return nothing
    _clear_second_sigint_kill_list!()
    _SECOND_SIGINT_ARMED[] = false
    if isdefined(Base, :CANCEL_TOKEN)
        _SECOND_WATCH_STARTED[] = false
        _restore_sigint_episode!()
        isinteractive() || Base.exit_on_sigint(true)
        return nothing
    end
    # `C_NULL` is `SIG_DFL` and must be put back. `SIG_ERR` is never stored.
    ccall(:signal, Ptr{Cvoid}, (Cint, Ptr{Cvoid}), Cint(2), _OLD_SIGINT_HANDLER[])
    return nothing
end

# Julia blocks SIGINT on its threads, and a new thread starts with the mask of the one that
# makes it. libuv makes all threads of its pool at the first call, so one call here, before
# this thread takes SIGINT, keeps it off all of them, however large the pool is.
function _block_helper_sigint!()
    _POOL_SIGINT_BLOCKED[] && return nothing
    @threadcall(:getpid, Cint, ())
    _POOL_SIGINT_BLOCKED[] = true
    return nothing
end

# How long `main` may take to end after the first Ctrl-C before the workers get
# it too. The exception takes about 1 s to reach the `catch` of the frame when
# that path is compiled for the first time (Julia 1.14.0-rc1). An earlier SIGINT
# reached workers that were not in the item yet, and its `catch` did not run.
# Not a public setting.
const _MAIN_SIGINT_ACCEPT_S = 2.0

"""
Whether `task` waits for the end of the task that owns `done`. Julia 1.13 and 1.14 keep the
queue of the wait in the waiting task. Julia 1.15 keeps an entry that names what it waits for.
"""
function _waits_for_end(task::Task, done::Base.ThreadSynchronizer)::Bool
    hasfield(Task, :waiting_on) || return task.queue === done.waitq
    entry = getfield(task, :waiting_on, :acquire)
    entry === nothing && return false
    return any(slot -> slot.owner === done, getglobal(Base, :slots)(entry))
end

"""
End the wait for items that never come, after `pmap` or `asyncmap` in `main`
got Ctrl-C.

The interrupted `put!` in `iterate(::Base.AsyncCollector)` fetches its item tasks
without closing their channel. An item that ends normally leaves its task waiting
for the next one, so that `fetch` never returns, with or without workers. Closing
the channel ends the tasks, and Base rethrows the interrupt. Base has no public way
to reach the channel, so this reads the task that `main` waits for. Only that
`fetch` waits for an item task while the channel is open: a normal end closes it first.
"""
function _close_interrupted_asyncmap!(main::Task)::Bool
    for t in ccall(:jl_live_tasks, Any, ())::Vector{Any}
        t isa Task && !istaskdone(t) || continue
        done = t.donenotify
        done isa Base.ThreadSynchronizer && _waits_for_end(main, done) || continue
        body = t.code
        parentmodule(typeof(body)) === Base && hasfield(typeof(body), :chnl) || return false
        chnl = getfield(body, :chnl)
        chnl isa Channel && isopen(chnl) || return false
        close(chnl)
        return true
    end
    return false
end

"""
Interrupt the workers when `main` has not ended [`_MAIN_SIGINT_ACCEPT_S`](@ref)
after the first Ctrl-C.

`pmap` hands items out with `put!`. When that `put!` is interrupted, `asyncmap`
in Base fetches every running item before it rethrows, so `main` sees Ctrl-C
only once those items end, and only if [`_close_interrupted_asyncmap!`](@ref)
closed their channel. Interrupting the workers ends long items. A worker can
lose that SIGINT to a task of Distributed instead of the item. When `main`
still waits after the workers had their time to save state, they are removed,
which ends its wait. `main` itself is not interrupted again: it may be saving.
"""
function _interrupt_workers_if_main_waits!(cond)
    _WORKER_INTERRUPT_TASK[] === nothing || return nothing
    main = _MAIN_SIGINT_TASK[]
    main isa Task || return nothing
    waits() = _MAIN_SIGINT_ASYNC[] === cond && !_SECOND_SIGINT_ARMED[]
    _WORKER_INTERRUPT_TASK[] = @async begin
        # `main` reaches the wait only after it has run again.
        timedwait(_MAIN_SIGINT_ACCEPT_S; pollint = 0.1) do
            waits() || return true
            _close_interrupted_asyncmap!(main)
            return false
        end
        if waits()
            _WORKER_INTERRUPT_SENT[] = true
            _interrupt_drive_workers!()
            if waits()
                _rmprocs_drive_owned_workers!(waitfor = _RMPROCS_WAITFOR_S)
            end
        end
    end
    return nothing
end

"""
Wait for the interrupt that [`_interrupt_workers_if_main_waits!`](@ref) sent.
`false` at once when it has sent none, so the caller has to.
"""
function _wait_sent_worker_interrupt!()::Bool
    _WORKER_INTERRUPT_SENT[] || return false
    task = _WORKER_INTERRUPT_TASK[]
    task === nothing || wait(task)
    return true
end

function _deliver_main_sigint(cond)
    task = _MAIN_SIGINT_TASK[]
    task isa Task || return nothing
    istaskdone(task) && return nothing
    _MAIN_SIGINT_DELIVERED[] = true
    try
        schedule(task, InterruptException(); error = true)
    catch
        try
            Base.throwto(task, InterruptException())
        catch
        end
    end
    _interrupt_workers_if_main_waits!(cond)
    return nothing
end

# Linux only. On macOS all threads of Julia keep SIGINT blocked, and its own listener
# (kqueue) runs the handler. Ctrl-C is missed there when this thread takes the signal.
function _change_this_thread_sigint!(how::Cint)
    Sys.isapple() && return nothing
    set = zeros(UInt8, 128)
    GC.@preserve set begin
        ccall(:sigemptyset, Cint, (Ptr{UInt8},), set)
        ccall(:sigaddset, Cint, (Ptr{UInt8}, Cint), set, Cint(2))
        ccall(:pthread_sigmask, Cint, (Cint, Ptr{UInt8}, Ptr{Cvoid}), how, set, C_NULL)
    end
    return nothing
end

# `SIG_BLOCK` is 0 and `SIG_UNBLOCK` is 1 on Linux.
_block_this_thread_sigint!() = _change_this_thread_sigint!(Cint(0))
_unblock_this_thread_sigint!() = _change_this_thread_sigint!(Cint(1))

function _main_sigint_handler(_signum::Cint)::Cvoid
    # Async-signal-safe: wake the event loop only. `jl_throw` from a signal
    # handler is not safe (same class as `jl_exit`); under load the drive task
    # can be in a sigatomic region and a throw leaves cleanup hung. Delivery
    # goes through `_deliver_main_sigint` on the AsyncCondition.
    handle = _MAIN_HANDLE[]
    handle == C_NULL && return
    ccall(:uv_async_send, Cint, (Ptr{Cvoid},), handle)
    return
end

const _MAIN_SIGINT_CFUN = Ref{Ptr{Cvoid}}(C_NULL)

function _main_sigint_cfun()::Ptr{Cvoid}
    ptr = _MAIN_SIGINT_CFUN[]
    ptr == C_NULL || return ptr
    ptr = @cfunction(_main_sigint_handler, Cvoid, (Cint,))
    # Compiled here and not inside the signal, as in `_second_sigint_cfun`.
    probe = Base.AsyncCondition()
    _MAIN_HANDLE[] = probe.handle
    ccall(ptr, Cvoid, (Cint,), Cint(2))
    _MAIN_HANDLE[] = C_NULL
    close(probe)
    _MAIN_SIGINT_CFUN[] = ptr
    return ptr
end

function _install_main_task_sigint!()
    if isdefined(Base, :CANCEL_TOKEN)
        return nothing
    end
    _MAIN_SIGINT_INSTALLED[] && return nothing
    _block_helper_sigint!()
    _unblock_this_thread_sigint!()
    handler = _main_sigint_cfun()
    _second_sigint_cfun()
    _WORKER_INTERRUPT_TASK[] = nothing
    _WORKER_INTERRUPT_SENT[] = false
    _MAIN_SIGINT_DELIVERED[] = false
    _MAIN_SIGINT_TASK[] = current_task()
    cond = Base.AsyncCondition(_deliver_main_sigint)
    _MAIN_SIGINT_ASYNC[] = cond
    _MAIN_HANDLE[] = cond.handle
    old = ccall(:signal, Ptr{Cvoid}, (Cint, Ptr{Cvoid}), Cint(2), handler)
    if old == _SIG_ERR
        _MAIN_HANDLE[] = C_NULL
        _MAIN_SIGINT_TASK[] = nothing
        _MAIN_SIGINT_ASYNC[] = nothing
        close(cond)
        error("signal(SIGINT) failed while installing the drive interrupt handler")
    end
    _JULIA_SIGINT_HANDLER[] = old
    _MAIN_SIGINT_INSTALLED[] = true
    return nothing
end

function _restore_main_task_sigint!()
    _MAIN_SIGINT_INSTALLED[] || return nothing
    _MAIN_SIGINT_INSTALLED[] = false
    _MAIN_HANDLE[] = C_NULL
    if !_SECOND_SIGINT_ARMED[]
        # `C_NULL` is `SIG_DFL` and must be put back. `SIG_ERR` is never stored.
        ccall(:signal, Ptr{Cvoid}, (Cint, Ptr{Cvoid}), Cint(2), _JULIA_SIGINT_HANDLER[])
        # Julia's listener `sigwait`s. Leave SIGINT blocked on this thread.
        _block_this_thread_sigint!()
    end
    cond = _MAIN_SIGINT_ASYNC[]
    _MAIN_SIGINT_ASYNC[] = nothing
    _MAIN_SIGINT_TASK[] = nothing
    cond isa Base.AsyncCondition && close(cond)
    return nothing
end

"""
    _drive_cancellable(f)

Run `f` under the token captured by the enclosing [`_drive_frame`](@ref).
On Ctrl-C, accept it (second-Ctrl-C arm) and rethrow the original exception.
"""
function _drive_cancellable(f)
    _install_main_task_sigint!()
    try
        return _with_captured_token(_FRAME_CANCEL_TOKEN[]) do
            try
                return f()
            catch e
                if _interruptish(e)
                    _accept_drive_sigint!()
                end
                rethrow()
            end
        end
    finally
        # Leave the hard-exit handler in place for cleanup.
        _SECOND_SIGINT_ARMED[] || _restore_main_task_sigint!()
    end
end

"""
    _drive_frame(f; cli=false)

Outer non-cancellable scope for one drive. `f` contains setup and the
`finally` blocks (progress, log, result files, project / env restore,
`rmprocs`). Cancellable work calls [`_drive_cancellable`](@ref).

`cli=true` throws [`_DriveProcessInterrupt`](@ref) after those `finally`
blocks so `main` can `exit(130)`. Otherwise the original `InterruptException`
or `CancellationRequest` propagates. A nested call joins the outer frame.
"""
function _drive_frame(f; cli::Bool = false)
    if _DRIVE_FRAME_DEPTH[] > 0
        return f()
    end
    _DRIVE_FRAME_DEPTH[] += 1
    # A `cli=true` frame leaves the flag set for `main`. The next outermost
    # frame must not treat a later ordinary error as an interrupt.
    _clear_interrupted!()
    token = _capture_cancel_token()
    try
        return _noncancellable() do
            prev = _FRAME_CANCEL_TOKEN[]
            _FRAME_CANCEL_TOKEN[] = token
            try
                return f()
            catch e
                if is_sigint(e) || _drive_was_interrupted()
                    _drive_was_interrupted() || _accept_drive_sigint!()
                    if cli
                        throw(DistSSHBase.CliForegroundInterrupt())
                    elseif is_sigint(e)
                        throw(_bare_sigint(e))
                    else
                        # The worker wrapper is not the caller's interrupt.
                        if isdefined(Base, :CANCEL_REQUEST_SAFE)
                            throw(Base.CANCEL_REQUEST_SAFE)
                        else
                            throw(InterruptException())
                        end
                    end
                end
                rethrow()
            finally
                _FRAME_CANCEL_TOKEN[] = prev
                # In-process callers observe the original exception themselves.
                # The CLI flag stays set so `main` can still map a leaked
                # `CancellationRequest` to exit 130.
                cli || _clear_interrupted!()
                _disarm_second_sigint!()
                _restore_main_task_sigint!()
            end
        end
    finally
        _DRIVE_FRAME_DEPTH[] -= 1
    end
end

"""
Drop Distributed's GC-message task once Ctrl-C has already failed it, so
`atexit` does not `wait` a dead task. A task that is still running is left
for Distributed. Julia 1.13 has no cancellation of that task.
"""
function _retire_distributed_gc_task!()
    if isdefined(Base, :CancellationRequest)
        isdefined(Distributed, :gc_msgs_task) || return nothing
        task = getfield(Distributed, :gc_msgs_task)
        task isa Task || return nothing
        istaskfailed(task) || return nothing
        try
            wait(task)
        catch
        end
        try
            setglobal!(Distributed, :gc_msgs_task, nothing)
        catch
        end
    end
    return nothing
end

"""
CLI translation of a drive interrupt. `exit`s 130 or 1, or returns so the
caller can rethrow. No cleanup here.
"""
function _cli_finish_interrupt(e)
    if e isa DistSSHBase.CliForegroundInterrupt ||
            e isa _DriveProcessInterrupt ||
            (_drive_was_interrupted() && _is_cancellation_request(e))
        exit(130)
    end
    if _is_cancellation_request(e)
        _noncancellable() do
            showerror(stderr, e)
            println(stderr)
        end
        exit(1)
    end
    return nothing
end
