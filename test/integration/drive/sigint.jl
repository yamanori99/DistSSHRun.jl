using Test

# SIGINT while `main` is in `pmap`: exit 130, process state restored, and
# Distributed's atexit does not report `TaskFailedException`.

# Base has no `SIGUSR1`. The number differs by kernel.
const _SIGUSR1 = Sys.isapple() ? 30 : 10

function _sigint_restore_lines(path)::Dict{String, String}
    lines = Dict{String, String}()
    isfile(path) || return lines
    for line in eachline(path)
        key, value = split(line, "="; limit = 2)
        lines[key] = value
    end
    return lines
end

function _sigint_child(
        proj::AbstractString;
        marker::AbstractString,
        restore::AbstractString,
        items_per_worker::Int = 1,
        item_seconds::Real = 120,
    )
    script = joinpath(proj, "job.jl")
    cp(_fixture("drive_sigint.jl"), script; force = true)
    return _kit_drive_cmd(;
        script, host_root = proj, head_workers = 2,
        extra_env = Dict(
            "DISTSSH_TEST_SIGINT_MARKER" => marker,
            "DISTSSH_TEST_RESTORE_FILE" => restore,
            "DISTSSH_OUTPUT_DIR" => joinpath(proj, "keep-output"),
            "DISTSSH_REMOTE_PROJECT_ROOT" => "keep-remote",
            "DISTSSH_TEST_ITEMS_PER_WORKER" => string(items_per_worker),
            "DISTSSH_TEST_ITEM_SECONDS" => string(item_seconds)
        )
    )
end

@testset "drive SIGINT" begin
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveSigint")
        marker = joinpath(proj, "main_started")
        restore = joinpath(proj, "restored.txt")
        cmd = _sigint_child(proj; marker = marker, restore = restore)
        proc, reader = _start_subprocess(cmd)
        started = timedwait(() -> isfile(marker) || !process_running(proc), 300.0; pollint = 0.5)
        @test started === :ok && isfile(marker)
        sleep(2)
        kill(proc, Base.SIGINT)
        stopped = timedwait(() -> !process_running(proc), 60.0; pollint = 0.5)
        if stopped !== :ok && process_running(proc)
            kill(proc, _SIGUSR1)
            timedwait(() -> !process_running(proc), 2.0; pollint = 0.05)
            process_running(proc) && kill(proc, Base.SIGKILL)
        end
        wait(proc)
        combined = fetch(reader)
        if proc.exitcode != 130 || occursin("TaskFailedException", combined) || !isfile(restore)
            println(stderr, "──── drive SIGINT (exit=$(proc.exitcode)) ────")
            println(stderr, combined)
            println(stderr, "──── end drive SIGINT output ────")
        end
        @test stopped === :ok
        @test proc.exitcode == 130
        @test occursin("Interrupted. Cleaning up workers...", combined)
        @test !occursin("TaskFailedException", combined)
        lines = _sigint_restore_lines(restore)
        @test lines["active"] == repr(Base.active_project())
        @test lines["DISTSSH_PROJECT_ROOT"] == repr(abspath(proj))
        @test lines["DISTSSH_REMOTE_PROJECT_ROOT"] == repr("keep-remote")
        @test lines["DISTSSH_OUTPUT_DIR"] == repr(joinpath(proj, "keep-output"))
        @test lines["DISTSSH_INTERNAL_RUNNER"] == "absent"
    end
end

# The second one arrives while `drive` puts `stdout` back after the script. Either the cleanup
# runs, or it is skipped with a message and the local workers are killed.
@testset "two quick SIGINT" begin
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveSigintTwice")
        script = joinpath(proj, "job.jl")
        write(
            script, """
            function main()
                write(joinpath(@__DIR__, "started"), "")
                try
                    sleep(120)
                finally
                    write(joinpath(@__DIR__, "left"), "")
                end
            end
            """
        )
        # With a log file, as is the default: `stdout` is a pipe while the script runs.
        cmd = _kit_drive_cmd(; script, host_root = proj, head_workers = 2, log_dir = joinpath(proj, "logs"))
        proc, reader = _start_subprocess(cmd)
        there(name) = timedwait(() -> isfile(joinpath(proj, name)) || !process_running(proc), 300.0; pollint = 0.02)
        @test there("started") === :ok
        sleep(1)
        kill(proc, Base.SIGINT)
        @test there("left") === :ok
        # The workers hold the pipe of `stdout`, so putting it back takes a second.
        sleep(0.3)
        kill(proc, Base.SIGINT)
        stopped = timedwait(() -> !process_running(proc), 60.0; pollint = 0.25)
        stopped === :ok || kill(proc, Base.SIGKILL)
        wait(proc)
        combined = fetch(reader)
        said = occursin("Interrupted. Cleaning up workers...", combined) ||
            occursin("Cleanup skipped after a second interrupt.", combined)
        said || println(stderr, combined)
        @test stopped === :ok
        @test proc.exitcode == 130
        @test said
        _assert_no_leaked_processes(_leak_guard_tag("integration/drive/sigint.jl"); label = "two quick SIGINT")
    end
end

# The workers start one by one. Ctrl-C there is not a worker that failed to start.
@testset "drive SIGINT while the workers start" begin
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveSigintStart")
        write(joinpath(proj, "job.jl"), "main() = println(\"main ran\")\n")
        cmd = _kit_drive_cmd(; script = joinpath(proj, "job.jl"), host_root = proj, head_workers = 8)
        out = joinpath(proj, "out.txt")
        proc = run(pipeline(ignorestatus(cmd); stdin = devnull, stdout = out, stderr = out); wait = false)
        # The checks of the project come first. Base drops a Ctrl-C that arrives while Pkg
        # removes a temporary folder there, so wait for the first worker process.
        pid = getpid(proc)
        begun = timedwait(300.0; pollint = 0.05) do
            return success(`pgrep -P $pid -f -- --worker`) || !process_running(proc)
        end
        @test begun === :ok && process_running(proc)
        kill(proc, Base.SIGINT)
        stopped = timedwait(() -> !process_running(proc), 60.0; pollint = 0.25)
        stopped === :ok || kill(proc, Base.SIGKILL)
        wait(proc)
        combined = read(out, String)
        proc.exitcode == 130 || println(stderr, combined)
        @test stopped === :ok
        @test proc.exitcode == 130
        @test occursin("Interrupted. Cleaning up workers...", combined)
        @test !occursin("Launch incomplete", combined)
        @test !occursin("main ran", combined)
        _assert_no_leaked_processes(
            _leak_guard_tag("integration/drive/sigint.jl");
            label = "SIGINT while the workers start",
        )
    end
end

# `pmap` is still handing out items here. Base then waits for the running items
# before `main` sees the interrupt. Items of 120 s have to be interrupted. Items of
# 0.5 s end normally, and Base then waits for a next item that never comes.
@testset "one SIGINT stops pmap with more items than workers ($(item_seconds) s each)" for (
        items_per_worker, item_seconds,
    ) in ((10, 120), (1000, 0.5))
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveSigintMany")
        marker = joinpath(proj, "main_started")
        in_pmap = joinpath(proj, "pmap_entered")
        restore = joinpath(proj, "restored.txt")
        cmd = _sigint_child(proj; marker = marker, restore = restore, items_per_worker, item_seconds)
        proc, reader = _start_subprocess(cmd)
        entered = timedwait(() -> isfile(in_pmap) || !process_running(proc), 300.0; pollint = 0.25)
        @test entered === :ok && isfile(in_pmap)
        kill(proc, Base.SIGINT)
        stopped = timedwait(() -> !process_running(proc), 60.0; pollint = 0.25)
        stopped === :ok || kill(proc, Base.SIGKILL)
        wait(proc)
        combined = fetch(reader)
        if proc.exitcode != 130
            println(stderr, "──── one SIGINT, many items (exit=$(proc.exitcode)) ────")
            println(stderr, combined)
            println(stderr, "──── end one SIGINT, many items output ────")
        end
        @test stopped === :ok
        @test proc.exitcode == 130
        @test occursin("Interrupted. Cleaning up workers...", combined)
        @test isfile(restore)
        _assert_no_leaked_processes(
            _leak_guard_tag("integration/drive/sigint.jl");
            label = "one SIGINT, many items",
        )
    end
end

@testset "drive second SIGINT skips cleanup" begin
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveSigint2")
        marker = joinpath(proj, "main_started")
        restore = joinpath(proj, "restored.txt")
        cmd = _sigint_child(proj; marker = marker, restore = restore)
        out = Pipe()
        proc = run(ignorestatus(cmd), RawFD(0), out, out; wait = false)
        close(out.in)
        # `read` pulls the libuv pipe. A poll of `bytesavailable` alone stays empty.
        acc = UInt8[]
        reader = @async begin
            try
                while !eof(out)
                    append!(acc, readavailable(out))
                end
            catch
            end
            return nothing
        end
        started = timedwait(() -> isfile(marker) || !process_running(proc), 300.0; pollint = 0.5)
        @test started === :ok && isfile(marker)
        sleep(2)
        kill(proc, Base.SIGINT)
        seen = timedwait(90.0; pollint = 0.05) do
            occursin("Cleaning up workers", String(copy(acc)))
        end
        if seen === :ok && process_running(proc)
            kill(proc, Base.SIGINT)
        end
        stopped = timedwait(() -> !process_running(proc), 30.0; pollint = 0.05)
        if stopped !== :ok && process_running(proc)
            # Linux Julia dumps every thread on SIGUSR1. Capture that before
            # SIGKILL so a hung first SIGINT leaves a backtrace in the log.
            kill(proc, _SIGUSR1)
            timedwait(() -> !process_running(proc), 2.0; pollint = 0.05)
            process_running(proc) && kill(proc, Base.SIGKILL)
        end
        wait(proc)
        wait(reader)
        combined = String(acc)
        if proc.exitcode != 130 || !occursin("Cleanup skipped", combined)
            println(
                stderr,
                "──── drive second SIGINT (exit=$(proc.exitcode) signal=$(proc.termsignal) seen=$(seen)) ────"
            )
            println(stderr, combined)
            println(stderr, "──── end drive second SIGINT output ────")
        end
        @test stopped === :ok
        @test proc.exitcode == 130
        @test occursin("Cleanup skipped after a second interrupt.", combined)
        @test occursin("help drive", combined)
        @test !occursin("--help", combined)
        _assert_no_leaked_processes(
            _leak_guard_tag("integration/drive/sigint.jl");
            label = "drive second SIGINT",
        )
    end
end

@testset "pmap cancel stays within interrupt_grace + 11s" begin
    if !isdefined(Base, :CANCEL_TOKEN)
        @test_skip "Julia 1.13: pmap SIGINT budget not exercised here (#123); builds with Base.CANCEL_TOKEN run it"
    else
        grace = DistSSHRun._resolve_interrupt_grace(nothing)
        budget = grace + 11
        _mktemp_host() do proj
            _write_host_project!(proj, "DriveSigintPmap")
            marker = joinpath(proj, "main_started")
            in_pmap = joinpath(proj, "pmap_entered")
            restore = joinpath(proj, "restored.txt")
            cmd = _sigint_child(proj; marker = marker, restore = restore)
            proc, reader = _start_subprocess(cmd)
            started = timedwait(() -> isfile(marker) || !process_running(proc), 300.0; pollint = 0.5)
            @test started === :ok && isfile(marker)
            entered = timedwait(() -> isfile(in_pmap) || !process_running(proc), 120.0; pollint = 0.25)
            @test entered === :ok && isfile(in_pmap)
            t0 = time()
            kill(proc, Base.SIGINT)
            stopped = timedwait(() -> !process_running(proc), budget + 15; pollint = 0.25)
            elapsed = time() - t0
            stopped === :ok || kill(proc, Base.SIGKILL)
            wait(proc)
            fetch(reader)
            @test stopped === :ok
            @test elapsed <= budget
        end
    end
end

# Julia does not end the program of an interrupted `run`. One item waits for its program, the
# other has left one in the background, and its worker is idle.
@testset "SIGINT ends the programs that the script started" begin
    _mktemp_host() do proj
        _write_host_project!(proj, "DriveSigintPrograms")
        script = joinpath(proj, "job.jl")
        write(
            script, """
            using Distributed
            function main()
                dir = @__DIR__
                pmap(1:2) do i
                    sh = "echo \\\$\\\$ > \$dir/program.\$i; exec sleep 100"
                    run(`/bin/sh -c \$sh`; wait = i == 1)
                    nothing
                end
            end
            """
        )
        proc, reader = _start_subprocess(_kit_drive_cmd(; script, host_root = proj, head_workers = 2))
        files = [joinpath(proj, "program.$i") for i in 1:2]
        started() = all(f -> isfile(f) && endswith(read(f, String), "\n"), files)
        @test timedwait(() -> started() || !process_running(proc), 300.0; pollint = 0.1) === :ok
        @test started()
        pids = [parse(Int, read(f, String)) for f in files]
        try
            kill(proc, Base.SIGINT)
            stopped = timedwait(() -> !process_running(proc), 60.0; pollint = 0.25)
            stopped === :ok || kill(proc, Base.SIGKILL)
            wait(proc)
            proc.exitcode == 130 || println(stderr, fetch(reader))
            @test proc.exitcode == 130
            for pid in pids
                @test timedwait(() -> !DistSSHRun.kit_pid_alive(pid), 5.0; pollint = 0.05) === :ok
            end
        finally
            foreach(pid -> ccall(:kill, Cint, (Cint, Cint), pid, 9), pids)
        end
    end
end
