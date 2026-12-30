# Ask every thread of libuv's pool whether SIGINT is blocked, after `drive` took over Ctrl-C.
# Each visit stays until all are here, so that no thread is asked twice.
using DistSSHRun: DistSSHRun

const SIZE = parse(Int, ENV["UV_THREADPOOL_SIZE"])
const LOCK = Threads.SpinLock()
const THREADS = Dict{UInt, Bool}()
const ARRIVED = Threads.Atomic{Int}(0)
const ENDED = Threads.Atomic{Int}(0)

function visit(::Ptr{Cvoid})::Cvoid
    mask = zeros(UInt8, 128)
    ccall(:pthread_sigmask, Cint, (Cint, Ptr{Cvoid}, Ptr{UInt8}), 1, C_NULL, mask)
    blocked = ccall(:sigismember, Cint, (Ptr{UInt8}, Cint), mask, 2) == 1
    @lock LOCK THREADS[ccall(:pthread_self, UInt, ())] = blocked
    Threads.atomic_add!(ARRIVED, 1)
    for _ in 1:5000
        ARRIVED[] >= SIZE && break
        @ccall gc_safe = true usleep(1000::Cuint)::Cint
    end
    return nothing
end

function ended(::Ptr{Cvoid}, ::Cint)::Cvoid
    Threads.atomic_add!(ENDED, 1)
    return nothing
end

DistSSHRun._install_main_task_sigint!()
# `@threadcall` never runs more than 4 calls at once, and what is below it in Julia changes
# between versions. So this calls libuv.
const UV_WORK = Cint(7)
const REQUEST_SIZE = ccall(:uv_req_size, Csize_t, (Cint,), UV_WORK)
const REQUESTS = [zeros(UInt8, REQUEST_SIZE) for _ in 1:SIZE]
Base.iolock_begin()
for request in REQUESTS
    code = ccall(
        :uv_queue_work, Cint, (Ptr{Cvoid}, Ptr{UInt8}, Ptr{Cvoid}, Ptr{Cvoid}),
        Base.eventloop(), request,
        @cfunction(visit, Cvoid, (Ptr{Cvoid},)), @cfunction(ended, Cvoid, (Ptr{Cvoid}, Cint)),
    )
    code == 0 || error("uv_queue_work failed: $(code)")
end
Base.iolock_end()
timedwait(() -> ENDED[] == SIZE, 30.0; pollint = 0.01)
println("threads ", length(THREADS), " blocked ", count(values(THREADS)))
