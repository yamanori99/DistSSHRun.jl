# Ask every thread of libuv's pool whether SIGINT is blocked, after `drive` took over Ctrl-C.
# Each visit stays until all are here, so that no thread is asked twice.
using DistSSHRun: DistSSHRun

const SIZE = parse(Int, ENV["UV_THREADPOOL_SIZE"])
const LOCK = Threads.SpinLock()
const THREADS = Dict{UInt, Bool}()
const ARRIVED = Threads.Atomic{Int}(0)
const ENDED = Threads.Atomic{Int}(0)

function visit(::Ptr{Cvoid}, ::Ptr{Cvoid}, ::Ptr{Cvoid})::Cint
    mask = zeros(UInt8, 128)
    ccall(:pthread_sigmask, Cint, (Cint, Ptr{Cvoid}, Ptr{UInt8}), 1, C_NULL, mask)
    blocked = ccall(:sigismember, Cint, (Ptr{UInt8}, Cint), mask, 2) == 1
    @lock LOCK THREADS[ccall(:pthread_self, UInt, ())] = blocked
    Threads.atomic_add!(ARRIVED, 1)
    for _ in 1:5000
        ARRIVED[] >= SIZE && break
        @ccall gc_safe = true usleep(1000::Cuint)::Cint
    end
    return Cint(0)
end

function ended(::Cint)::Cvoid
    Threads.atomic_add!(ENDED, 1)
    return nothing
end

DistSSHRun._block_helper_sigint!()
DistSSHRun._unblock_this_thread_sigint!()
# `@threadcall` never runs more than 4 calls at once, so this calls what is below it.
for i in 1:SIZE
    ccall(
        :jl_queue_work, Cvoid,
        (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{UInt8}, Ptr{UInt8}, Ptr{Cvoid}, Cint),
        @cfunction(visit, Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid})), C_NULL, C_NULL, C_NULL,
        @cfunction(ended, Cvoid, (Cint,)), i,
    )
end
timedwait(() -> ENDED[] == SIZE, 30.0; pollint = 0.01)
println("threads ", length(THREADS), " blocked ", count(values(THREADS)))
