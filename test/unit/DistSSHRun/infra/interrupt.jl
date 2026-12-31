using Distributed
using Test

# Ctrl-C is no failure of a host or of a worker. A `catch` that takes it for one
# prints a wrong reason and goes on with the next host, or the run ends with
# exit code 1 in place of 130.

# File scope: a local inside `@testset` is captured and boxed.
"""What `f` ends with when Ctrl-C comes while it waits. `ready` says that it waits."""
function _end_of_interrupted(f::Function, ready::Function)
    task = Task(() -> redirect_stdio(f; stdout = devnull, stderr = devnull))
    schedule(task)
    waits = timedwait(() -> istaskdone(task) || ready(), 20.0; pollint = 0.02) === :ok
    waits && !istaskdone(task) || return "it did not wait"
    schedule(task, InterruptException(); error = true)
    wait(task; throw = false)
    return istaskfailed(task) ? task.exception : "it returned $(repr(fetch(task)))"
end

@testset "Ctrl-C while ssh runs is no failure of the host" begin
    Sys.iswindows() || _with_tempdir() do d
        called = joinpath(d, "called")
        write(joinpath(d, "ssh"), "#!/bin/sh\n: > '$called'\nexec sleep 3\n")
        chmod(joinpath(d, "ssh"), 0o755)
        proj = mkdir(joinpath(d, "proj"))
        write(joinpath(proj, "Project.toml"), "name = \"Tmp\"\n")
        host = "host-a"
        session = DistSSHRun.DistSSHSession(; project = proj, workers = [host], remote = "/srv/x")
        B = DistSSHRun.DistSSHBase
        cases = Pair{String, Function}[
            "resources of a host" => () -> B.collect_host_facts(host),
            "Julia of a host" => () -> B._remote_julia_reports_version(host, "/usr/bin/julia"),
            "commit of a host" => () -> B.get_remote_git_hash(host, "/srv/x"),
            "login shell of a host" => () -> B._remote_shell_capture(host, "true"),
            "ssh of a host" => () -> DistSSHRun.probe_setup_ssh(host),
            "ssh of a host before a cleanup" => () -> DistSSHRun._remote_ssh_ok(host),
            "dependencies of a host" =>
                () -> DistSSHRun.probe_remote_project_deps(
                host, "/srv/x"; julia_path = "/usr/bin/julia", local_project = proj,
            ),
            "folder of a host" => () -> DistSSHRun._remote_dest_probe(host, "/srv/x"),
            "setup prune" => () -> DistSSHRun.prune_kit_leaves(
                [host], "/srv/x", proj; confirm = false, older_days = 1, include_local = false,
            ),
            "setup instantiate" =>
                () -> DistSSHRun._pkg_e_on_remotes(
                [host], "/usr/bin/julia", "/srv/x", proj; pkg_e = "1", spin_label = "x",
            ),
            "collect" => () -> DistSSHRun.collect!(session, joinpath(proj, "out")),
            "results of a drive" =>
                () -> DistSSHRun.collect_drive_results!([host], proj, "sentinel", false, proj, proj),
        ]
        withenv("PATH" => d * ":" * ENV["PATH"]) do
            for (what, f) in cases
                rm(called; force = true)
                @testset "$what" begin
                    @test DistSSHRun.is_sigint(_end_of_interrupted(f, () -> isfile(called)))
                end
            end
        end
    end
end

@testset "Ctrl-C while a worker does not answer is no failure of the worker" begin
    added = addprocs(1; exeflags = "--startup-file=no")
    w = only(added)
    DistSSHRun._register_drive_host_worker_ids!(DistSSHRun.PARENT_HOST_NAME, added)
    try
        cases = Pair{String, Function}[
            "precompile" => () -> DistSSHRun._precompile_worker_project!(w, pwd()),
            "rank" => () -> DistSSHRun._worker_precompile_rank(w),
            "host name" => () -> DistSSHRun._worker_precompile_host(w),
            "snapshot" => () -> DistSSHRun._fetch_process_snapshot(w),
            "first answer" => () -> DistSSHRun.init_drive_workers!(pwd(), nothing, pwd()),
        ]
        for (what, f) in cases
            # Its one thread sleeps, so no answer comes.
            busy = remotecall(Core.eval, w, Main, :(Libc.systemsleep(2)))
            sleep(0.2)
            @testset "$what" begin
                @test DistSSHRun.is_sigint(_end_of_interrupted(f, () -> (sleep(0.5); true)))
            end
            wait(busy)
        end
    finally
        DistSSHRun._clear_drive_host_worker_ids!()
        rmprocs(added; waitfor = 30)
    end
end
