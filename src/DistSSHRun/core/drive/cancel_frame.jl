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
# Without cancellation, the handler wakes the drive task from the event loop.
# With `CANCEL_TOKEN`, delivery uses the scoped token instead.
const _JULIA_SIGINT_HANDLER = Ref{Ptr{Cvoid}}(C_NULL)
const _MAIN_SIGINT_INSTALLED = Ref(false)
const _MAIN_SIGINT_TASK = Ref{Any}(nothing)
const _MAIN_SIGINT_ASYNC = Ref{Any}(nothing)
const _MAIN_SIGINT_DELIVERED = Ref(false)
# The worker interrupt sent when `main` did not end soon after the first Ctrl-C.
const _WORKER_INTERRUPT_TASK = Ref{Union{Nothing, Task}}(nothing)
const _WORKER_INTERRUPT_SENT = Ref(false)
const _SECOND_WATCH_STARTED = Ref(false)
const _SAVED_SIGINT_EPISODE = Ref{Any}(nothing)

# What the two signal handlers read, 8 bytes each. Addresses first: `uv_async_send`,
# its handle, `kill`, `write`, `_exit`. Then the line that the second Ctrl-C prints (address,
# length), and the processes that it kills (count, then what `kill` takes for each).
const _SECOND_SIGINT_KILL_CAP = 256
const _HANDLER_WORDS = zeros(Int64, 8 + _SECOND_SIGINT_KILL_CAP)
const _WORD_HANDLE = 2
const _WORD_LINE = 6
const _WORD_KILL_COUNT = 8
const _SIGKILL = Cint(9)

# The handlers are LLVM code, because a signal lands anywhere. A `@cfunction` enters Julia
# first: it waits for a running garbage collection, which never ends when the signal
# interrupted the thread that collects, and it makes a thread of Julia of the signal listener,
# which then stops itself when SIGTERM asks all threads for a backtrace.
const _HANDLERS_IR = """
@words = internal global ptr null

define internal void @first_handler(i32 %signum) {
  %words = load ptr, ptr @words
  %handle_at = getelementptr i64, ptr %words, i32 1
  %handle = load ptr, ptr %handle_at
  %closed = icmp eq ptr %handle, null
  br i1 %closed, label %done, label %wake
wake:
  %send = load ptr, ptr %words
  %sent = call i32 %send(ptr %handle)
  br label %done
done:
  ret void
}

define internal void @second_handler(i32 %signum) {
  %words = load ptr, ptr @words
  %kill_at = getelementptr i64, ptr %words, i32 2
  %kill = load ptr, ptr %kill_at
  %write_at = getelementptr i64, ptr %words, i32 3
  %write = load ptr, ptr %write_at
  %exit_at = getelementptr i64, ptr %words, i32 4
  %exit = load ptr, ptr %exit_at
  %line_at = getelementptr i64, ptr %words, i32 5
  %line = load ptr, ptr %line_at
  %length_at = getelementptr i64, ptr %words, i32 6
  %length = load i64, ptr %length_at
  %count_at = getelementptr i64, ptr %words, i32 7
  %count = load i64, ptr %count_at
  br label %check
check:
  %i = phi i64 [ 0, %0 ], [ %next, %one ]
  %more = icmp slt i64 %i, %count
  br i1 %more, label %one, label %leave
one:
  %place = add i64 %i, 8
  %target_at = getelementptr i64, ptr %words, i64 %place
  %target = load i64, ptr %target_at
  %pid = trunc i64 %target to i32
  %killed = call i32 %kill(i32 %pid, i32 9)
  %next = add i64 %i, 1
  br label %check
leave:
  %written = call i64 %write(i32 2, ptr %line, i64 %length)
  call void %exit(i32 130)
  unreachable
}

define ptr @entry(ptr %words, i64 %which) {
  store ptr %words, ptr @words
  %second = icmp eq i64 %which, 2
  %handler = select i1 %second, ptr @second_handler, ptr @first_handler
  ret ptr %handler
}
"""

"""The C function for `signal`: `1` for the first Ctrl-C, `2` for one during the cleanup."""
@noinline function _sigint_handler(which::Int64)::Ptr{Cvoid}
    _HANDLER_WORDS[1] = Int(cglobal(:uv_async_send))
    _HANDLER_WORDS[3:5] .= Int.((cglobal(:kill), cglobal(:write), cglobal(:_exit)))
    return Base.llvmcall((_HANDLERS_IR, "entry"), Ptr{Cvoid}, Tuple{Ptr{Int64}, Int64}, pointer(_HANDLER_WORDS), which)
end

function _clear_second_sigint_kill_list!()
    _HANDLER_WORDS[_WORD_KILL_COUNT] = 0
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
        # A local worker leads a group of its own, with the programs that it started.
        group = Sys.isunix() && ccall(:getpgid, Cint, (Cint,), ospid) == ospid
        n += 1
        _HANDLER_WORDS[_WORD_KILL_COUNT + n] = group ? -ospid : ospid
    end
    _HANDLER_WORDS[_WORD_KILL_COUNT] = n
    return nothing
end

function _kill_second_sigint_local_workers!()
    for i in 1:_HANDLER_WORDS[_WORD_KILL_COUNT]
        ccall(:kill, Cint, (Cint, Cint), _HANDLER_WORDS[_WORD_KILL_COUNT + i], _SIGKILL)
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

# `signal` returns `SIG_ERR` on failure. `C_NULL` is `SIG_DFL`, a real disposition.
const _SIG_ERR = reinterpret(Ptr{Cvoid}, -1)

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
    _fill_second_sigint_local_kill_list!()
    empty!(_SECOND_SIGINT_BYTES)
    append!(_SECOND_SIGINT_BYTES, codeunits(_second_sigint_message()))
    push!(_SECOND_SIGINT_BYTES, UInt8('\n'))
    _HANDLER_WORDS[_WORD_LINE] = Int(pointer(_SECOND_SIGINT_BYTES))
    _HANDLER_WORDS[_WORD_LINE + 1] = length(_SECOND_SIGINT_BYTES)
    # The bytes are published before the press can exit the process.
    _SECOND_SIGINT_ARMED[] = true
    if isdefined(Base, :CANCEL_TOKEN)
        # `exit_on_sigint(true)` takes `jl_exit_thread0`, which deadlocks
        # against cleanup on this thread. Stay on the cancel path.
        Base.exit_on_sigint(false)
    else
        old = ccall(
            :signal, Ptr{Cvoid}, (Cint, Ptr{Cvoid}), Cint(2), _sigint_handler(2),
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
                _term_drive_programs!()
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

function _install_main_task_sigint!()
    if isdefined(Base, :CANCEL_TOKEN)
        return nothing
    end
    _MAIN_SIGINT_INSTALLED[] && return nothing
    _WORKER_INTERRUPT_TASK[] = nothing
    _WORKER_INTERRUPT_SENT[] = false
    _MAIN_SIGINT_DELIVERED[] = false
    _MAIN_SIGINT_TASK[] = current_task()
    cond = Base.AsyncCondition(_deliver_main_sigint)
    _MAIN_SIGINT_ASYNC[] = cond
    _HANDLER_WORDS[_WORD_HANDLE] = Int(cond.handle)
    old = ccall(:signal, Ptr{Cvoid}, (Cint, Ptr{Cvoid}), Cint(2), _sigint_handler(1))
    if old == _SIG_ERR
        _HANDLER_WORDS[_WORD_HANDLE] = 0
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
    _HANDLER_WORDS[_WORD_HANDLE] = 0
    if !_SECOND_SIGINT_ARMED[]
        # `C_NULL` is `SIG_DFL` and must be put back. `SIG_ERR` is never stored.
        ccall(:signal, Ptr{Cvoid}, (Cint, Ptr{Cvoid}), Cint(2), _JULIA_SIGINT_HANDLER[])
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
