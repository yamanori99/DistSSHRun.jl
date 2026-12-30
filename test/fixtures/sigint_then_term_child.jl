# `cancel!` sends SIGTERM when the run is still there some time after SIGINT. It has to end the
# process, `atexit` included, also after the handler of Ctrl-C has run.
using DistSSHRun: DistSSHRun

atexit(() -> println("atexit ran"))
DistSSHRun._install_main_task_sigint!()
ccall(:kill, Cint, (Cint, Cint), getpid(), Base.SIGINT)
try
    sleep(30)
catch e
    println(typeof(e))
end
flush(stdout)
ccall(:kill, Cint, (Cint, Cint), getpid(), Base.SIGTERM)
sleep(60)
println("still here")
