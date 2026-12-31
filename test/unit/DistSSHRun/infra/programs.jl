using Test
using DistSSHRun

# Real processes: a stand-in for a worker leads its own group, has the mark of the run in
# its command line, and has started programs.

const _PROGRAMS_SLEEP = "sleep 97"

"""Start the stand-in. `body` runs in it, and writes the ids of its programs to files in `dir`."""
function _programs_worker(dir::AbstractString, id::AbstractString, body::AbstractString)
    argv = ["/bin/sh", "-c", "cd '$(dir)' || exit 1\n$(body)\necho x > ready\nwait", "worker", "--eval=#distsshkit-job:$(id)"]
    proc = run(pipeline(detach(ignorestatus(Cmd(argv))); stdout = devnull, stderr = devnull); wait = false)
    timedwait(() -> isfile(joinpath(dir, "ready")), 30.0; pollint = 0.02) === :ok || error("the stand-in did not start")
    return proc
end

_programs_pid(dir, name) = parse(Int, read(joinpath(dir, name), String))
# A process of `init` that has ended is gone for `kill`, but maybe not at once.
function _programs_gone(pid)
    return timedwait(() -> !DistSSHRun.kit_pid_alive(pid), 5.0; pollint = 0.02) === :ok
end

@testset "programs of a stopped run" begin
    pattern(id) = DistSSHRun._kit_job_pkill_regex(id)
    id = string("programs", getpid())
    kill9(pid) = ccall(:kill, Cint, (Cint, Cint), pid, 9)

    @testset "ending a worker ends its programs" begin
        _with_tempdir() do dir
            # One that is waited for, one whose shell has ended, and one that ignores SIGTERM.
            worker = _programs_worker(
                dir, id, """
                $(_PROGRAMS_SLEEP) & echo \$! > child
                (  $(_PROGRAMS_SLEEP) & echo \$! > orphan )
                sh -c 'trap "" TERM; while :; do sleep 1; done' & echo \$! > stubborn
                """
            )
            # A run with another mark, and a program of nobody.
            _with_tempdir() do other_dir
                other = _programs_worker(other_dir, id * "0", "$(_PROGRAMS_SLEEP) & echo \$! > child")
                names = ("child", "orphan", "stubborn")
                pids = Dict(name => _programs_pid(dir, name) for name in names)
                kept = _programs_pid(other_dir, "child")
                try
                    listed = DistSSHRun._run_programs_here(DistSSHRun._list_programs_argv(pattern(id)))
                    found = Set(parse(Int, first(split(line))) for line in eachline(IOBuffer(listed)))
                    @test issubset(Set(values(pids)), found)
                    @test getpid(worker) ∉ found
                    @test kept ∉ found
                    DistSSHRun._pkill_pattern!(pattern(id))
                    @test timedwait(() -> !process_running(worker), 5.0) === :ok
                    for name in names
                        @test _programs_gone(pids[name])
                    end
                    @test process_running(other)
                    @test DistSSHRun.kit_pid_alive(kept)
                finally
                    foreach(kill9, values(pids))
                    kill9(kept)
                    process_running(worker) && kill(worker, 9)
                    process_running(other) && kill(other, 9)
                end
            end
        end
    end

    @testset "the worker can stay, and can have ended before" begin
        _with_tempdir() do dir
            worker = _programs_worker(dir, id, "$(_PROGRAMS_SLEEP) & echo \$! > child\n$(_PROGRAMS_SLEEP) & echo \$! > second")
            child, second = _programs_pid(dir, "child"), _programs_pid(dir, "second")
            try
                before = DistSSHRun._run_programs_here(DistSSHRun._list_programs_argv(pattern(id)))
                kill9(child)
                @test _programs_gone(child)
                @test process_running(worker)
                kill(worker, 9)
                @test timedwait(() -> !process_running(worker), 5.0) === :ok
                @test DistSSHRun.kit_pid_alive(second)
                # Nothing tells any more whose program it is, except the list from before.
                DistSSHRun._run_programs_here(DistSSHRun._term_programs_argv(pattern(id), ""))
                sleep(0.2)
                @test DistSSHRun.kit_pid_alive(second)
                DistSSHRun._run_programs_here(DistSSHRun._term_programs_argv(pattern(id), before))
                @test _programs_gone(second)
            finally
                foreach(kill9, (child, second))
            end
        end
    end

    @testset "one that ignores SIGTERM is killed later, by the list" begin
        _with_tempdir() do dir
            worker = _programs_worker(
                dir, id, "sh -c 'trap \"\" TERM; echo x > trapped; while :; do sleep 1; done' & echo \$! > stubborn"
            )
            @test timedwait(() -> isfile(joinpath(dir, "trapped")), 10.0; pollint = 0.02) === :ok
            stubborn = _programs_pid(dir, "stubborn")
            try
                left = DistSSHRun._run_programs_here(DistSSHRun._term_programs_argv(pattern(id), ""))
                @test occursin(Regex("^$(stubborn) ", "m"), left)
                sleep(0.2)
                @test DistSSHRun.kit_pid_alive(stubborn)
                kill(worker, 9)
                command = DistSSHRun._kill_with_programs_argv(pattern(id), "exit_code() { return 1; }; exit_code"; before = left)
                @test DistSSHRun.DistSSHBase.shell_status(run(ignorestatus(Cmd(command)))) == 1
                @test _programs_gone(stubborn)
            finally
                kill9(stubborn)
                process_running(worker) && kill(worker, 9)
            end
        end
    end

    @testset "a program with its own session, and one in another group, stay" begin
        _with_tempdir() do dir
            # `detach` of Julia is `setsid`, which macOS has no command for.
            julia = joinpath(Sys.BINDIR, Base.julia_exename())
            code = "p = run(detach(`$(_PROGRAMS_SLEEP)`); wait = false); write(\"own\", string(getpid(p))); write(\"ready2\", \"\"); sleep(97)"
            worker = _programs_worker(dir, id, "'$(julia)' --startup-file=no -e '$(code)' & echo \$! > child")
            try
                @test timedwait(() -> isfile(joinpath(dir, "ready2")), 60.0; pollint = 0.05) === :ok
                child, own = _programs_pid(dir, "child"), _programs_pid(dir, "own")
                try
                    DistSSHRun._run_programs_here(DistSSHRun._term_programs_argv(pattern(id), ""))
                    @test _programs_gone(child)
                    @test DistSSHRun.kit_pid_alive(own)
                    # The same number with another group is another process.
                    DistSSHRun._run_programs_here(DistSSHRun._term_programs_argv(pattern(id), "$(own) 1"))
                    @test DistSSHRun.kit_pid_alive(own)
                finally
                    foreach(kill9, (child, own))
                end
            finally
                process_running(worker) && kill(worker, 9)
            end
        end
    end
end
