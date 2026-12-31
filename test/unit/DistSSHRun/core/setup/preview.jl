using Test
using DistSSHRun: DistSSHRun, DistSSHSession, setup!

# `ssh` runs the command here, so "child-1" is this machine with other folders.
function _with_ssh_here(f)
    return _with_tempdir() do dir
        bin = mkpath(joinpath(dir, "bin"))
        write(joinpath(bin, "ssh"), "#!/bin/sh\nfor last; do :; done\nexec sh -c \"\$last\"\n")
        chmod(joinpath(bin, "ssh"), 0o755)
        return withenv(() -> f(realpath(dir)), "PATH" => bin * ":" * get(ENV, "PATH", ""))
    end
end

# Everything below `dir`, except the log that `setup!` itself writes.
_tree(dir) = sort!(
    String[
        joinpath(d, f) for (d, dirs, files) in walkdir(dir) for f in vcat(dirs, files)
            if !occursin("/.distssh/setup", joinpath(d, f))
    ],
)

@testset "setup dry run (delete, prune, cleanup)" begin
    _with_ssh_here() do dir
        project = mkpath(joinpath(dir, "Here"))
        _write_host_project!(project, "Here")
        deploy = joinpath(dir, "there")
        ship = mkpath(joinpath(deploy, "ships", "20260101T000000Z-abcd"))
        write(joinpath(ship, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
        old(root) = mkpath(joinpath(root, ".distssh", "go", "job_20200101T000000Z_old"))
        used(root) = mkpath(joinpath(root, ".distssh", "go", "job_20200101T000000Z_used"))
        here, there = old(project), old(deploy)
        session = DistSSHSession(project = project, workers = ["child-1"], remote = deploy)
        function preview(mode; kwargs...)
            before = _tree(dir)
            printed, result = _capture_stdio((_, _) -> setup!(session, mode; dry_run = true, kwargs...))
            @test _tree(dir) == before
            return printed, result
        end

        printed, result = preview(:delete)
        @test result.ok
        @test occursin("would remove $(deploy) (", only(result.hosts).message)
        printed, result = preview(:prune)
        @test result.ok
        @test occursin("would remove $(here) (", printed)
        @test occursin("would remove $(there) (", only(result.hosts).message)
        @test preview(:prune; id = "other")[2].hosts[1].message == ""
        # `--quiet` leaves the list.
        verbosity = DistSSHRun.kit_verbosity()
        silent = DistSSHSession(project = project, workers = ["child-1"], remote = deploy, quiet = true)
        try
            printed = first(_capture_stdio((_, _) -> setup!(silent, :prune; dry_run = true)))
            @test occursin("would remove $(here) (", printed)
        finally
            DistSSHRun.set_kit_verbosity!(verbosity)
        end

        # What a run uses is refused, as without `dry_run`.
        release = DistSSHRun.output_dir_lock!(used(deploy))
        result = last(preview(:delete))
        @test !result.ok
        @test occursin("a run holds an output lock", only(result.hosts).message)
        result = last(preview(:prune))
        @test !result.ok
        @test occursin("refusing to prune live lock", only(result.hosts).message)
        @test occursin("would remove $(there) (", only(result.hosts).message)
        release()
        release = DistSSHRun.output_dir_lock!(used(project))
        printed, result = preview(:prune)
        @test !result.ok
        @test occursin("The hosts are not asked", printed)
        release()

        # The list is what the real one removes.
        listed = [m.captures[1] for m in eachmatch(r"would remove (.*) \(", first(preview(:prune)))]
        @test length(listed) == 4
        @test all(isdir, listed)
        setup!(session, :prune; confirm_path = deploy)
        @test !any(ispath, listed)
        @test isdir(ship)

        # A given path is still checked.
        @test_throws DistSSHRun.ConfirmPathMismatch preview(:delete; confirm_path = "/other")
        @test_throws "only applies to delete, prune, and cleanup" preview(:instantiate)

        id = "preview$(getpid())"
        child = open(Cmd(["sh", "-c", "sleep 97 & echo \$! > '$(dir)/program'; read -r _; kill \$!", "sh", "--eval=#distsshkit-job:$(id)"]), "w", devnull)
        try
            @test timedwait(() -> isfile(joinpath(dir, "program")), 10.0; pollint = 0.02) === :ok
            sleep(0.2)
            program = strip(read(joinpath(dir, "program"), String))
            printed, result = preview(:cleanup; job_id = id)
            @test result.ok
            @test occursin("would stop PID $(getpid(child)), running for", only(result.hosts).message)
            # Also what the worker started.
            @test occursin("would stop PID $(program), running for", only(result.hosts).message)
            @test process_running(child)
            @test occursin("no worker of job $(id)0", first(preview(:cleanup; job_id = id * "0")))
        finally
            close(child.in)
            wait(child)
        end
    end
end
