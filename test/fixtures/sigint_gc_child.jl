# Call the Ctrl-C handler where a signal can land: in the middle of a garbage collection, on the
# thread that collects. A handler that waits for the end of the collection never returns.
using DistSSHRun: DistSSHRun

DistSSHRun._install_main_task_sigint!()
handler = DistSSHRun._sigint_handler(1)
ccall(:jl_gc_set_cb_pre_gc, Cvoid, (Ptr{Cvoid}, Cint), handler, 1)
try
    GC.gc()
    sleep(30)
    println("not interrupted")
catch e
    println(typeof(e))
end
ccall(:jl_gc_set_cb_pre_gc, Cvoid, (Ptr{Cvoid}, Cint), handler, 0)
