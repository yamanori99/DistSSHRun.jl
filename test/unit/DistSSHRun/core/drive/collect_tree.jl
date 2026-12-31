using Test

# Oracle: `collect!` skip / empty / tar-pull wiring via setup SSH fakes.
# Fake `Tar.create` packs the fake tree (exits 1 when
# `DISTSSH_TEST_TAR_PULL_FAIL=1`). Real collect of remote files is ssh-e2e.

# File scope: a local inside `@testset` is captured by `_capture_stdio` and boxed.
function _collect!(
        proj::AbstractString,
        out_dir::AbstractString,
        hosts::Vector{String};
        merge::Bool = false,
        best_effort::Bool = false,
    )
    session = DistSSHRun.DistSSHSession(
        project = proj,
        workers = hosts,
        remote = "/fake/remote/CollectHost"
    )
    return DistSSHRun.collect!(session, out_dir; merge = merge, best_effort = best_effort)
end

@testset "drive collect_tree" begin
    @testset "local symlink cannot leave the collect root" begin
        _with_tempdir() do root
            _with_tempdir() do outside
                symlink(outside, joinpath(root, "out"))
                @test DistSSHRun._collect_dest_escapes_root(root, "out/file.txt")
                @test DistSSHRun._collect_local_symlink_escape(root) == "out"
                @test !DistSSHRun._collect_dest_escapes_root(root, "kept.txt")
                write(joinpath(root, "kept.txt"), "ok\n")
                @test !DistSSHRun._collect_dest_escapes_root(root, "kept.txt")
                if !Sys.iswindows()
                    rm(joinpath(root, "out"))
                    symlink(outside, joinpath(root, "out\\side"))
                    @test DistSSHRun._collect_dest_escapes_root(root, "out\\side/file.txt")
                    @test DistSSHRun._collect_local_symlink_escape(root) == "out\\side"
                end
            end
        end
    end

    @testset "absolute remote paths and a symlinked collect root" begin
        _with_tempdir() do real
            mkdir(joinpath(real, "sub"))
            write(joinpath(real, "sub", "file.txt"), "ok\n")
            _with_tempdir() do holder
                link = joinpath(holder, "link")
                symlink(real, link)
                @test !DistSSHRun._collect_dest_escapes_root(link, "sub/file.txt")
                @test DistSSHRun._collect_local_symlink_escape(link) === nothing
                @test DistSSHRun._collect_dest_escapes_root(link, "/home/user/out/file")
                @test joinpath(link, "/home/user/out/file") == "/home/user/out/file"
            end
        end
    end

    function _seed_tree!(state_dir, host, rel)
        slot = replace(host, r"[@:/]" => "_")
        path = joinpath(state_dir, slot, "tree", rel)
        mkpath(dirname(path))
        write(path, "remote-bytes\n")
        return path
    end

    function _with_collect(f; extra_env = Dict{String, String}())
        _with_tempdir() do state_dir
            _with_tempdir() do proj
                write(joinpath(proj, "Project.toml"), "name = \"CollectHost\"\n")
                remote = "/fake/remote/CollectHost"
                env = merge(
                    _fake_setup_remote_env(state_dir),
                    Dict(
                        "DISTSSH_PROJECT_ROOT" => proj,
                        "DISTSSH_REMOTE_PROJECT_ROOT" => remote,
                        "DISTSSH_TEST_JULIA_WHICH" => "/usr/bin/julia",
                        # Absolute fake remotes are not a real git tree; selection
                        # still requires a Project.toml probe. Force the git path.
                        "DISTSSH_TEST_SNAP_GIT_YES" => "1"
                    ),
                    extra_env
                )
                DistSSHRun.DistSSHBase.clear_detect_julia_path_cache!()
                prev_sel = DistSSHRun.active_source_selection()
                prev_rec = DistSSHRun.active_deploy_record()
                try
                    withenv(env...) do
                        DistSSHRun.apply_shared_cli_flags!(DistSSHRun.CliSharedFlags(quiet = true))
                        return f(state_dir, proj)
                    end
                finally
                    DistSSHRun._set_active_selection!(prev_sel)
                    DistSSHRun._set_active_deploy_record!(prev_rec)
                end
            end
        end
    end

    @testset "skip missing remote dir" begin
        _with_collect() do _, proj
            out_dir = joinpath(proj, "out")
            mkpath(out_dir)
            with_kit_verbosity(:verbose) do
                captured, result = _capture_stdio() do _, _
                    _collect!(proj, out_dir, ["host1"])
                end
                @test !result.ok
                @test occursin("no directory on host", captured)
                @test occursin("Collect skipped hosts", captured)
                @test occursin("--best-effort", captured)
                @test length(result.skipped) == 1
                @test result.skipped[1].first == "host1"
            end
        end
        _with_collect() do _, proj
            out_dir = joinpath(proj, "out")
            mkpath(out_dir)
            with_kit_verbosity(:verbose) do
                captured, result = _capture_stdio() do _, _
                    _collect!(proj, out_dir, ["host1"]; best_effort = true)
                end
                @test !result.ok
                @test occursin("every host was skipped", captured)
            end
        end
    end

    @testset "empty remote" begin
        _with_collect() do state_dir, proj
            mkpath(joinpath(state_dir, "host1", "tree"))
            out_dir = joinpath(proj, "out")
            mkpath(out_dir)
            with_kit_verbosity(:verbose) do
                captured, result = _capture_stdio() do _, _
                    _collect!(proj, out_dir, ["host1"])
                end
                @test result.ok
                @test occursin("no files found", captured)
            end
        end
    end

    @testset "best-effort continues when one host collects" begin
        _with_collect() do state_dir, proj
            _seed_tree!(state_dir, "host2", "a.txt")
            out_dir = joinpath(proj, "out")
            mkpath(out_dir)
            with_kit_verbosity(:verbose) do
                captured, result = _capture_stdio() do _, _
                    _collect!(proj, out_dir, ["host1", "host2"]; best_effort = true)
                end
                @test result.ok
                @test occursin("Collect skipped hosts", captured)
                @test any(p -> p.first == "host1", result.skipped)
                @test occursin("1 file", captured)
            end
        end
    end

    @testset "collect-missing lists files and calls tar pull" begin
        _with_collect() do state_dir, proj
            _seed_tree!(state_dir, "host1", joinpath("data", "a.txt"))
            out_dir = joinpath(proj, "out")
            mkpath(out_dir)
            with_kit_verbosity(:verbose) do
                captured, result = _capture_stdio() do _, _
                    _collect!(proj, out_dir, ["host1"])
                end
                @test result.ok
                @test occursin("1 file", captured)
                @test isfile(joinpath(out_dir, "data", "a.txt"))
            end
        end
    end

    @testset "a listed file that does not arrive is not a success" begin
        for merge in (false, true)
            _with_collect(; extra_env = Dict("DISTSSH_TEST_TAR_PULL_EMPTY" => "1")) do state_dir, proj
                _seed_tree!(state_dir, "host1", joinpath("data", "a.txt"))
                out_dir = joinpath(proj, "out")
                mkpath(out_dir)
                _, result = _capture_stdio() do _, _
                    _collect!(proj, out_dir, ["host1"]; merge = merge)
                end
                @test !result.ok
                said = only(result.skipped).second
                @test occursin("1 of 1 file(s)", said)
                @test occursin("did not arrive", said)
                @test occursin(repr(joinpath("data", "a.txt")), said)
            end
        end
    end

    @testset "the path below a folder" begin
        for root in ("/h/結果", "/h/é/", "/h/plain", "/")
            @test DistSSHRun._rel_below(root, rstrip(root, '/') * "/図/a.txt") == "図/a.txt"
        end
        @test_throws ArgumentError DistSSHRun._rel_below("/h/a", "/h/ab/c")
    end

    @testset "collect-missing skips existing" begin
        _with_collect() do state_dir, proj
            _seed_tree!(state_dir, "host1", "a.txt")
            out_dir = joinpath(proj, "out")
            mkpath(out_dir)
            write(joinpath(out_dir, "a.txt"), "local\n")
            with_kit_verbosity(:verbose) do
                captured, result = _capture_stdio() do _, _
                    _collect!(proj, out_dir, ["host1"])
                end
                @test result.ok
                @test occursin("nothing new", captured)
                @test read(joinpath(out_dir, "a.txt"), String) == "local\n"
            end
        end
    end

    @testset "collect-overwrite calls tar pull" begin
        _with_collect() do state_dir, proj
            _seed_tree!(state_dir, "host1", "a.txt")
            out_dir = joinpath(proj, "out")
            mkpath(out_dir)
            with_kit_verbosity(:verbose) do
                captured, result = _capture_stdio() do _, _
                    _collect!(proj, out_dir, ["host1"]; merge = true)
                end
                @test result.ok
                @test occursin("synced", captured)
                @test isfile(joinpath(out_dir, "a.txt"))
            end
        end
    end

    @testset "tar pull failure" begin
        _with_collect(; extra_env = Dict("DISTSSH_TEST_TAR_PULL_FAIL" => "1")) do state_dir, proj
            _seed_tree!(state_dir, "host1", "a.txt")
            out_dir = joinpath(proj, "out")
            mkpath(out_dir)
            with_kit_verbosity(:verbose) do
                captured, result = _capture_stdio() do _, _
                    _collect!(proj, out_dir, ["host1"]; merge = true)
                end
                @test !result.ok
                @test result.exit_code == 1
                @test occursin("Collect failed", captured)
                @test !isempty(result.skipped)
            end
        end
    end

    @testset "collect-missing find failure is not empty success" begin
        _with_collect(; extra_env = Dict("DISTSSH_TEST_FIND_FAIL" => "1")) do state_dir, proj
            mkpath(joinpath(state_dir, "host1", "tree"))
            write(joinpath(state_dir, "host1", "tree", "a.txt"), "x\n")
            out_dir = joinpath(proj, "out")
            mkpath(out_dir)
            with_kit_verbosity(:verbose) do
                captured, result = _capture_stdio() do _, _
                    _collect!(proj, out_dir, ["host1"])
                end
                @test !result.ok
                @test !occursin("no files found", captured)
                @test occursin("Collect failed", captured)
                @test !isempty(result.skipped)
            end
        end
    end

    @testset "post-run find failure sets HostRunResult" begin
        _with_collect(; extra_env = Dict("DISTSSH_TEST_FIND_FAIL" => "1")) do state_dir, proj
            mkpath(joinpath(state_dir, "host1", "tree"))
            script = joinpath(proj, "job.jl")
            write(script, "true\n")
            out = joinpath(proj, "out")
            mkpath(out)
            withenv(
                "DISTSSH_OUTPUT_DIR" => out,
            ) do
                ok, hrs = DistSSHRun.collect_drive_results!(
                    ["host1"], dirname(script), ".drive_sentinel_x", false, proj, proj
                )
                @test !ok
                @test length(hrs) == 1
                @test !hrs[1].ok
                @test hrs[1].error isa String
                @test occursin("find: failed", something(hrs[1].error, ""))
            end
        end
    end

    @testset "skip_collect does not place sentinels" begin
        _with_collect() do state_dir, proj
            logp = joinpath(state_dir, "ssh.log")
            script = joinpath(proj, "job.jl")
            write(script, "true\n")
            withenv(
                "DISTSSH_TEST_SSH_LOG" => logp,
            ) do
                name = DistSSHRun.place_drive_sentinels!(["host1"], dirname(script), true, proj)
                @test name == ""
            end
            @test !isfile(logp) || !occursin("mkdir", read(logp, String))
        end
    end

    @testset "sentinel per host and shared collect" begin
        @test DistSSHRun.drive_sentinel_for_host("s", "a b") == "s_a+20b"
        @test DistSSHRun.drive_sentinel_for_host("s", "a:b") !=
            DistSSHRun.drive_sentinel_for_host("s", "a_b")
        @test DistSSHRun.drive_sentinel_for_host("s", "a:b") == "s_a+3ab"
        @test DistSSHRun.drive_sentinel_for_host("s", "a_b") == "s_a+5fb"
        @test DistSSHRun.drive_sentinel_for_host("s", "h1") !=
            DistSSHRun.drive_sentinel_for_host("s", "h2")
        _with_collect(; extra_env = Dict("DISTSSH_TEST_SHARED_TREE" => "1")) do state_dir, proj
            script = joinpath(proj, "job.jl")
            write(script, "true\n")
            out = joinpath(proj, "out")
            mkpath(out)
            mkpath(joinpath(state_dir, "shared", "tree"))
            withenv(
                "DISTSSH_OUTPUT_DIR" => out,
            ) do
                base = DistSSHRun.place_drive_sentinels!(
                    ["host1", "host2"], dirname(script), false, proj
                )
                # After sentinels: a real `find -newer` includes this file.
                write(joinpath(state_dir, "shared", "tree", "a.txt"), "x\n")
                @test !isempty(base)
                captured, (ok, hrs) = _capture_stdio() do _, _
                    DistSSHRun.collect_drive_results!(
                        ["host1", "host2"], dirname(script), base, false, proj, proj
                    )
                end
                @test ok
                @test all(h -> h.ok, hrs)
                # Both hosts see one tree, so the second copy has the same bytes.
                @test !occursin("not copied", captured)
                @test !any(
                    f -> startswith(f, ".drive_sentinel_"),
                    Iterators.flatten((files for (_, _, files) in walkdir(out)))
                )
            end
        end
    end

    @testset "no result is lost without a word" begin
        # `ssh HOST CMD` runs CMD here with HOST's own home, so files are really
        # listed, packed, and copied.
        function two_hosts(f; folder = "proj")
            return _with_tempdir() do state
                bindir = mkpath(joinpath(state, "bin"))
                for host in ("child-1", "child-2")
                    mkpath(joinpath(state, host, folder, "out"))
                    write(joinpath(state, host, folder, "Project.toml"), "name = \"CollectHost\"\n")
                end
                ssh = joinpath(bindir, "ssh")
                write(
                    ssh,
                    """
                    #!/bin/sh
                    host=
                    for a in "\$@"; do
                      case "\$a" in child-1|child-2) host=\$a ;; esac
                      last=\$a
                    done
                    if [ -f '$state'/"\$host.gone" ]; then
                      echo "ssh: connect to host \$host port 22: Connection refused" >&2
                      exit 255
                    fi
                    HOME='$state'/\$host; export HOME
                    # A path that a host cannot have.
                    last=\$(printf '%s' "\$last" | sed "s#/[^ ']*/only-here#/dev/null/only-here#g")
                    exec /bin/sh -c "\$last"
                    """,
                )
                chmod(ssh, 0o755)
                # The disk is full as long as `full` is there.
                dd = joinpath(bindir, "dd")
                write(
                    dd,
                    """
                    #!/bin/sh
                    if [ -f '$state/full' ]; then
                      echo "dd: f: No space left on device" >&2
                      exit 1
                    fi
                    PATH=/bin:/usr/bin exec dd "\$@"
                    """,
                )
                chmod(dd, 0o755)
                proj = mkpath(joinpath(state, "proj"))
                write(joinpath(proj, "Project.toml"), "name = \"CollectHost\"\n")
                out = mkpath(joinpath(proj, "out"))
                prev = DistSSHRun.active_source_selection()
                DistSSHRun._clear_active_selection!()
                DistSSHRun.DistSSHBase._clear_remote_posix_shell_cache!()
                try
                    withenv(
                        "PATH" => string(bindir, ":", ENV["PATH"]),
                        "JULIA_DEPOT_PATH" => join(DEPOT_PATH, ":"),
                        "DISTSSH_PROJECT_ROOT" => proj,
                        "DISTSSH_REMOTE_PROJECT_ROOT" => "~/$folder",
                        "DISTSSH_OUTPUT_DIR" => out,
                        "DISTSSH_JOBS" => "1",
                    ) do
                        f(state, proj, out)
                    end
                finally
                    DistSSHRun._set_active_selection!(prev)
                    DistSSHRun.DistSSHBase._clear_remote_posix_shell_cache!()
                end
            end
        end
        julia = joinpath(Sys.BINDIR, Base.julia_exename())
        function collect_after(write_results, proj)
            hosts = ["child-1", "child-2"]
            base = DistSSHRun.place_drive_sentinels!(hosts, proj, false, proj)
            write_results()
            return _capture_stdio() do _, _
                DistSSHRun.collect_drive_results!(hosts, proj, base, false, proj, proj; julia = julia)
            end
        end
        one_file(dir) = DistSSHRun._one_file_on_disk(dir, "Result.txt", "result.txt")

        @testset "the same name from two hosts" begin
            two_hosts() do state, proj, out
                on(host, name) = joinpath(state, host, "proj", "out", name)
                captured, (ok, hrs) = collect_after(proj) do
                    for (host, text) in ("child-1" => "one", "child-2" => "two")
                        write(on(host, "r.txt"), text)
                        write(on(host, "same.txt"), "same")
                    end
                end
                @test !ok
                @test hrs[1].ok
                @test !hrs[2].ok
                @test read(joinpath(out, "r.txt"), String) == "one"
                @test read(joinpath(out, "same.txt"), String) == "same"
                @test occursin("r.txt of child-2: child-1 has another result with this name", captured)
                @test !occursin("same.txt", captured)
                # The other one is not lost.
                kept = String[]
                for (dir, _, files) in walkdir(joinpath(proj, ".distssh", "not-copied")), f in files
                    push!(kept, read(joinpath(dir, f), String))
                end
                @test kept == ["two"]
            end
        end

        @testset "a full disk" begin
            two_hosts() do state, proj, out
                full = joinpath(state, "full")
                captured, (ok, _) = collect_after(proj) do
                    write(joinpath(state, "child-1", "proj", "out", "good.txt"), "data")
                    write(joinpath(state, "child-1", "proj", "out", "cut.txt"), "")
                    write(full, "")
                end
                @test !ok
                captured = join(last.(splice!(DistSSHRun._END_NOTES, eachindex(DistSSHRun._END_NOTES))), "\n")
                @test occursin("results of this run may be missing or cut off", captured)
                @test occursin("child-2:", captured)
                @test occursin("No space left on device", captured)
                @test occursin("1 of 2 result file(s) are empty (0 bytes): out/cut.txt", captured)
                @test occursin("what was there is copied", captured)
                @test read(joinpath(out, "good.txt"), String) == "data"
                captured, placed = _capture_stdio() do _, _
                    DistSSHRun.place_drive_sentinels!(["child-1"], proj, false, proj)
                end
                @test placed === nothing
                @test occursin("the script did not start", captured)
            end
        end

        @testset "a full disk, and a host whose results are not copied" begin
            two_hosts() do state, proj, out
                _, (ok, hrs) = collect_after(proj) do
                    write(joinpath(state, "child-1", "proj", "out", "good.txt"), "data")
                    write(joinpath(state, "full"), "")
                    write(joinpath(state, "child-2.gone"), "")
                end
                notes = join(last.(splice!(DistSSHRun._END_NOTES, eachindex(DistSSHRun._END_NOTES))), "\n")
                @test !ok
                @test [h.ok for h in hrs] == [true, false]
                @test occursin("results of this run may be missing or cut off", notes)
                @test !occursin("copied", notes)
            end
        end

        @testset "the disk test opens few connections at once" begin
            _with_tempdir() do dir
                bin = mkpath(joinpath(dir, "bin"))
                open_now = mkpath(joinpath(dir, "open"))
                seen = joinpath(dir, "seen")
                ssh = joinpath(bin, "ssh")
                write(
                    ssh,
                    """
                    #!/bin/sh
                    : > '$open_now'/\$\$
                    ls '$open_now' | wc -l >> '$seen'
                    sleep 0.3
                    rm -f '$open_now'/\$\$
                    for last in "\$@"; do :; done
                    exec /bin/sh -c "\$last"
                    """,
                )
                chmod(ssh, 0o755)
                places = Tuple{Union{Nothing, String}, String}[("child-1", joinpath(dir, "r$i")) for i in 1:20]
                problems = withenv("PATH" => string(bin, ":", ENV["PATH"])) do
                    try
                        DistSSHRun._write_problems(places; at_end = false)
                    finally
                        DistSSHRun.DistSSHBase._clear_remote_posix_shell_cache!()
                    end
                end
                @test isempty(problems)
                most = maximum(parse.(Int, strip.(readlines(seen))))
                @test 1 < most <= DistSSHRun._SSH_PHASE_CONCURRENCY
            end
        end

        @testset "a host that is gone when the script has ended" begin
            two_hosts() do state, proj, out
                captured, (ok, hrs) = collect_after(proj) do
                    write(joinpath(state, "child-1", "proj", "out", "good.txt"), "data")
                    write(joinpath(state, "child-2.gone"), "")
                end
                notes = join(last.(splice!(DistSSHRun._END_NOTES, eachindex(DistSSHRun._END_NOTES))), "\n")
                # The results of the other host are not lost with it.
                @test read(joinpath(out, "good.txt"), String) == "data"
                @test !ok
                @test [h.ok for h in hrs] == [true, false]
                @test occursin("Could not test whether the results of this run fit on the disk: child-2:", notes)
                @test !occursin("child-1:", notes)
                @test !occursin("there was no space", notes)
            end
        end

        @testset "why results cannot be written" begin
            P = DistSSHRun._WriteProblem
            full = P("child-1:/r", "No space left on device", :space)
            denied = P("child-2:/r", "Permission denied", :write)
            said(problems...; at_end) = DistSSHRun._write_problem_error(P[problems...]; at_end = at_end)
            @test occursin("there was no space for them", said(full; at_end = true))
            for text in (said(denied; at_end = true), said(full, denied; at_end = true))
                @test occursin("child-2:/r (Permission denied)", text)
                @test !occursin("there was no space", text)
                @test occursin("make the folder writable", text)
            end
            @test DistSSHRun._write_problem_kind("Disc quota exceeded") === :space
            @test DistSSHRun._write_problem_kind("Read-only file system") === :write
        end

        @testset "an empty result that alone does not fail the run" begin
            _with_tempdir() do dir
                bin = mkpath(joinpath(dir, "bin"))
                write(joinpath(bin, "df"), "#!/bin/sh\necho h; echo \"x 1 1 20480 1% /\"\n")
                chmod(joinpath(bin, "df"), 0o755)
                # As by default, the results are below a `.distssh`.
                res = mkpath(joinpath(dir, ".distssh", "res"))
                free = Dict{String, Int}()
                function problems(; at_end = true)
                    empty!(free)
                    return withenv("PATH" => string(bin, ":", ENV["PATH"])) do
                        DistSSHRun._write_problems(
                            Tuple{Union{Nothing, String}, String}[(nothing, res)];
                            at_end = at_end, free = free,
                        )
                    end
                end
                write(joinpath(res, "good.bin"), "data")
                write(joinpath(res, "julia.stdout.log"), "")
                @test isempty(problems()) && isempty(free)
                write(joinpath(res, "empty.bin"), "")
                @test isempty(problems(; at_end = false)) && isempty(free)
                @test isempty(problems())
                @test free == Dict("this machine" => 20480)

                DistSSHRun._note_empty_results(["empty.bin"], 2, free)
                said, _ = _capture_stdio((_, _) -> DistSSHRun._print_end_notes!())
                @test occursin("1 of 2 result file(s) are empty (0 bytes): empty.bin", said)
                @test occursin("Free when the script ended: 20 MiB on this machine.", said)
                @test isempty(DistSSHRun._END_NOTES)
            end
        end

        @testset "a results folder that only this machine can have" begin
            two_hosts() do state, proj, out
                here = joinpath(state, "only-here")
                withenv("DISTSSH_OUTPUT_DIR" => here) do
                    said, placed = _capture_stdio() do _, _
                        DistSSHRun.place_drive_sentinels!(["child-1"], proj, false, proj)
                    end
                    @test placed isa String
                    @test !occursin("sentinel on", said)
                    captured, (ok, hrs) = collect_after(proj) do
                        write(joinpath(mkpath(here), "main.txt"), "from main")
                    end
                    @test ok
                    @test all(h -> h.ok, hrs)
                    @test occursin(r"child-1 has no \S*/only-here, so nothing is collected", captured)
                    @test read(joinpath(here, "main.txt"), String) == "from main"
                end
                # Inside the project it is an error.
                captured, (ok, _) = collect_after(proj) do
                    rm(joinpath(state, "child-1", "proj", "out"); recursive = true)
                end
                @test !ok
            end
        end

        @testset "a results folder on a host belongs to one run" begin
            two_hosts() do state, proj, out
                leaf = mkpath(joinpath(state, "child-1", "proj", ".distssh", "drive", "job_1"))
                lock = joinpath(leaf, ".distssh.lock")
                write(joinpath(leaf, "result.txt"), "not collected yet")
                worker = run(`sleep 60`; wait = false)
                other = run(`sleep 60`; wait = false)
                tag = DistSSHRun._DRIVE_LAUNCH_TAG
                prev = tag[]
                hold(proc) = DistSSHRun._hold_host_folder!("child-1", leaf; pid = Int(getpid(proc)))
                prune() = DistSSHRun.prune_kit_leaves(
                    ["child-1"], joinpath(state, "child-1", "proj"), proj;
                    confirm = false, include_local = false,
                )
                try
                    tag[] = "drive-aa"
                    @test hold(worker) === nothing
                    # Again, and by another host that sees the same disk.
                    @test hold(worker) === nothing
                    @test hold(other) === nothing
                    _capture_stdio((_, _) -> @test prune().failed == 1)
                    @test isfile(joinpath(leaf, "result.txt"))

                    tag[] = "drive-bb"
                    why = hold(other)
                    @test occursin("another run uses $(leaf) on child-1 (process $(getpid(worker)) on ", why)
                    kill(worker)
                    wait(worker)
                    @test hold(other) === nothing
                    @test occursin("id=drive-bb", read(lock, String))

                    # Only the run that has it removes it.
                    release() = run(`sh -c $(DistSSHRun._release_host_folder_sh(leaf))`)
                    tag[] = "drive-aa"
                    release()
                    @test isfile(lock)
                    tag[] = "drive-bb"
                    release()
                    @test !isfile(lock)
                    _capture_stdio((_, _) -> @test prune().succeeded == 1)
                    @test !ispath(leaf)
                finally
                    tag[] = prev
                    foreach(p -> process_running(p) && kill(p), (worker, other))
                end
            end
        end

        @testset "a disk with file times in whole seconds" begin
            two_hosts() do state, proj, out
                whole_seconds = "touch -t \"\$(date +%Y%m%d%H%M.%S)\""
                for (name, line) in (
                        "touch" => "exec /usr/bin/$whole_seconds \"\$@\"",
                        # Such a disk also keeps the change time in whole seconds. That cannot be
                        # set here, so this `find` knows the write time only.
                        "find" => "case \" \$* \" in *' -cnewer '*) exit 1 ;; esac\nexec /usr/bin/find \"\$@\"",
                    )
                    path = joinpath(state, "bin", name)
                    write(path, "#!/bin/sh\n$line\n")
                    chmod(path, 0o755)
                end
                hosts = ["child-1", "child-2"]
                base = DistSSHRun.place_drive_sentinels!(hosts, proj, false, proj)
                # Right after it, without a pause.
                for host in hosts
                    result = joinpath(state, host, "proj", "out", "$host.txt")
                    write(result, host)
                    run(`/bin/sh -c "/usr/bin/$whole_seconds '$result'"`)
                end
                captured, (ok, _) = _capture_stdio() do _, _
                    DistSSHRun.collect_drive_results!(hosts, proj, base, false, proj, proj; julia = julia)
                end
                @test ok
                @test sort(readdir(out)) == ["child-1.txt", "child-2.txt"]
                # Nothing that belongs to `drive` stays on the hosts.
                @test readdir(joinpath(state, "child-1", "proj", "out")) == ["child-1.txt"]
            end
        end

        @testset "file times that stand still are named" begin
            two_hosts() do state, proj, out
                for (name, text) in ("touch" => "exec /usr/bin/touch -t 202001010000 \"\$@\"", "sleep" => "exit 0")
                    path = joinpath(state, "bin", name)
                    write(path, "#!/bin/sh\n$text\n")
                    chmod(path, 0o755)
                end
                captured, _ = _capture_stdio() do _, _
                    DistSSHRun.place_drive_sentinels!(["child-1"], proj, false, proj)
                end
                @test occursin("File times on child-1 do not move forward in", captured)
            end
        end

        @testset "a file that no run left stays" begin
            two_hosts() do state, proj, out
                data = mkpath(joinpath(proj, "data"))
                there = mkpath(joinpath(state, "child-1", "proj", "data"))
                mkpath(joinpath(state, "child-2", "proj", "data"))
                here(name) = joinpath(data, name)
                # One `drive`: what the hosts and the script write, and the check before it.
                function run_once(; remote = (), here_too = ())
                    guards = DistSSHRun._open_collect_guards(proj, proj)
                    stopped = Ref(false)
                    said, _ = _capture_stdio() do _, _
                        stopped[] = DistSSHRun._error_changed_results(guards, proj)
                    end
                    stopped[] && return (; ok = false, stopped = true, said)
                    hosts = ["child-1", "child-2"]
                    base = DistSSHRun.place_drive_sentinels!(hosts, proj, false, proj)
                    for (name, text) in remote
                        write(joinpath(there, name), text)
                    end
                    for (name, text) in here_too
                        write(here(name), text)
                    end
                    said2, (ok, _) = _capture_stdio() do _, _
                        DistSSHRun.collect_drive_results!(
                            hosts, proj, base, false, proj, proj; julia = julia, guards = guards,
                        )
                    end
                    DistSSHRun._close_collect_guards!(guards)
                    return (; ok, stopped = false, said = said * said2)
                end
                withenv("DISTSSH_COLLECT_DIRS" => relpath(data, proj)) do
                    write(here("notes.txt"), "by hand")
                    r = run_once(; remote = ["r.txt" => "run 1", "notes.txt" => "from the host"])
                    @test !r.ok
                    @test occursin("Files already in data stay", r.said)
                    @test occursin("notes.txt of child-1: the file here is not a result that a run left", r.said)
                    @test read(here("notes.txt"), String) == "by hand"
                    @test read(here("r.txt"), String) == "run 1"

                    # A result that nobody touched is replaced, as before.
                    r = run_once(; remote = ["r.txt" => "run 2"])
                    @test r.ok
                    @test read(here("r.txt"), String) == "run 2"

                    # The script on this machine made it last time, a host makes it now.
                    r = run_once(; here_too = ["moved.txt" => "here"])
                    @test r.ok
                    r = run_once(; remote = ["moved.txt" => "on the host"])
                    @test r.ok
                    @test read(here("moved.txt"), String) == "on the host"

                    # Both in one run.
                    r = run_once(; remote = ["both.txt" => "host"], here_too = ["both.txt" => "script"])
                    @test !r.ok
                    @test occursin("both.txt of child-1: a file with this name was written here during the run", r.said)
                    @test read(here("both.txt"), String) == "script"

                    # Edited by hand: nothing runs.
                    write(here("r.txt"), "run 2, corrected")
                    r = run_once(; remote = ["r.txt" => "run 3"])
                    @test r.stopped
                    @test occursin("data/r.txt", r.said)
                    @test read(here("r.txt"), String) == "run 2, corrected"
                    mv(here("r.txt"), here("r-corrected.txt"))
                    r = run_once(; remote = ["r.txt" => "run 3"])
                    @test r.ok
                    @test read(here("r.txt"), String) == "run 3"
                    @test read(here("r-corrected.txt"), String) == "run 2, corrected"
                end
            end
        end

        @testset "names that differ in letter case" begin
            two_hosts() do state, proj, out
                r1 = joinpath(state, "child-1", "proj", "out", "Result.txt")
                r2 = joinpath(state, "child-2", "proj", "out", "result.txt")
                _, (ok, hrs) = collect_after(proj) do
                    write(r1, "one")
                    write(r2, "two")
                end
                @test read(joinpath(out, "Result.txt"), String) == "one"
                @test read(r2, String) == "two"
                if one_file(out)
                    @test !ok
                    @test hrs[1].ok
                    @test !hrs[2].ok
                    msg = something(hrs[2].error, "")
                    @test occursin("\"Result.txt\" of child-1", msg)
                    @test occursin("\"result.txt\" is one file", msg)
                else
                    @test ok
                    @test read(joinpath(out, "result.txt"), String) == "two"
                end
                @test all(!startswith(".distssh-names-"), readdir(out))
            end
        end
        @testset "an old file time" begin
            two_hosts() do state, proj, out
                old = joinpath(state, "old.txt")
                write(old, "kept time")
                run(`touch -t 202001010000 $old`)
                before = joinpath(state, "child-1", "proj", "out", "before.txt")
                write(before, "from before the run")
                sleep(0.05)
                _, (ok, _) = collect_after(proj) do
                    cp = joinpath(state, "child-1", "proj", "out", "copied.txt")
                    run(`cp -p $old $cp`)
                    mv(old, joinpath(state, "child-2", "proj", "out", "moved.txt"))
                end
                @test ok
                @test sort(readdir(out)) == ["copied.txt", "moved.txt"]
            end
        end
        @testset "a deploy folder with a name that is not ASCII" begin
            two_hosts(; folder = "結果") do state, proj, out
                _, (ok, _) = collect_after(proj) do
                    for host in ("child-1", "child-2")
                        write(joinpath(state, host, "結果", "out", "$host.txt"), host)
                    end
                    write(joinpath(state, "child-1", "結果", "out", "図é.txt"), "figure")
                end
                @test ok
                @test sort(readdir(out)) == ["child-1.txt", "child-2.txt", "図é.txt"]
                rm(joinpath(out, "図é.txt"))
                session = DistSSHRun.DistSSHSession(
                    project = proj, workers = ["child-1"], remote = "~/結果",
                )
                _, result = _capture_stdio() do _, _
                    DistSSHRun.collect!(session, out)
                end
                @test result.ok
                @test read(joinpath(out, "図é.txt"), String) == "figure"
            end
        end
        @testset "a results folder with a name that is not ASCII" begin
            # "が" as one character and as two.
            for name in ("結果", "\u304c", "\u304b\u3099", "é")
                two_hosts() do state, proj, out
                    here = joinpath(proj, name)
                    withenv("DISTSSH_OUTPUT_DIR" => here) do
                        for host in ("child-1", "child-2")
                            mkpath(joinpath(state, host, "proj", name))
                        end
                        _, (ok, _) = collect_after(proj) do
                            for host in ("child-1", "child-2")
                                write(joinpath(state, host, "proj", name, "$host.txt"), host)
                            end
                        end
                        @test ok
                        @test isdir(here) && sort(readdir(here)) == ["child-1.txt", "child-2.txt"]
                    end
                end
            end
        end
        @testset "a git repository stays on the host" begin
            # A folder with HEAD and the rest is a repository without the name `.git`.
            repository = ("HEAD" => "ref: refs/heads/main\n", "config" => "[core]\n", "objects/a" => "", "refs/a" => "")
            function fill!(dir)
                put(rel, text) = (mkpath(dirname(joinpath(dir, rel))); write(joinpath(dir, rel), text))
                put("r.txt", "result")
                put("sub/r.txt", "result")
                put("tree/.git", "gitdir: ../sub/.git")
                for (rel, text) in repository
                    put("sub/.git/$rel", text)
                    put("bare/$rel", text)
                end
            end
            function check(dir, said)
                @test read(joinpath(dir, "r.txt"), String) == "result"
                @test read(joinpath(dir, "sub", "r.txt"), String) == "result"
                for (root, _, files) in walkdir(dir), name in files
                    @test !(".git" in splitpath(relpath(joinpath(root, name), dir)))
                    @test name != "HEAD"
                end
                for name in ("sub/.git", "tree/.git", "bare/HEAD")
                    @test occursin(repr(name), said)
                end
                Sys.which("git") === nothing && return
                for inner in ("sub", "bare")
                    git = `git -C $(joinpath(dir, inner)) rev-parse --git-dir`
                    @test !success(pipeline(setenv(git, "GIT_CEILING_DIRECTORIES" => dirname(realpath(dir)), "PATH" => ENV["PATH"]); stderr = devnull))
                end
            end
            two_hosts() do state, proj, out
                there = joinpath(state, "child-1", "proj", "out")
                said, (ok, _) = collect_after(() -> fill!(there), proj)
                @test ok
                check(out, said)
            end
            for merge in (false, true)
                two_hosts() do state, proj, out
                    fill!(joinpath(state, "child-1", "proj", "out"))
                    session = DistSSHRun.DistSSHSession(project = proj, workers = ["child-1"], remote = "~/proj")
                    said, result = _capture_stdio() do _, _
                        DistSSHRun.collect!(session, out; merge = merge, julia = julia)
                    end
                    @test result.skipped == []
                    @test result.ok
                    check(out, said)
                end
            end
            two_hosts() do state, proj, out
                fill!(joinpath(state, "child-1", "proj", "slot"))
                slot = joinpath(state, "slot")
                said, copied = _capture_stdio() do _, _
                    DistSSHRun._go_pull_slot!("child-1", joinpath(state, "child-1", "proj"), "slot", slot; julia = julia)
                end
                @test copied
                check(slot, said)
            end
        end
        @testset "names from one host" begin
            _with_tempdir() do dir
                names = ["a/Result.txt", "a/result.txt"]
                if one_file(dir)
                    err = try
                        DistSSHRun._refuse_one_file_names(names, "child-1", dir)
                        ""
                    catch e
                        sprint(showerror, e)
                    end
                    @test all(n -> occursin(repr(n), err), names)
                    @test occursin("child-1", err)
                else
                    @test DistSSHRun._refuse_one_file_names(names, "child-1", dir) === nothing
                end
                @test DistSSHRun._refuse_one_file_names(["a", "b", "\xff"], "child-1", dir) === nothing
                @test isempty(readdir(dir))
            end
        end
    end

    @testset "newline paths are skipped" begin
        captured, paths = _capture_stdio() do _, _
            DistSSHRun._find_print0_paths("plain.txt\0has\nline.txt\0")
        end
        @test paths == ["plain.txt"]
        @test occursin("newline", captured)
    end

    @testset "collect root overlap is an error" begin
        _with_tempdir() do proj
            write(joinpath(proj, "Project.toml"), "name = \"CollectHost\"\n")
            out_ok, refused_inside = _capture_stdio() do _, _
                DistSSHRun._error_collect_root_overlap(joinpath(proj, "out"), proj)
            end
            @test refused_inside == false
            @test !occursin("Error:", out_ok)
            out_proj, refused_proj = _capture_stdio() do _, _
                DistSSHRun._error_collect_root_overlap(proj, proj)
            end
            @test refused_proj
            @test occursin("Error:", out_proj)
            @test occursin("collect root", out_proj)
            @test !occursin("will be an error", out_proj)
            @test !occursin("--help", out_proj)
            out_parent, refused_parent = _capture_stdio() do _, _
                DistSSHRun._error_collect_root_overlap(dirname(proj), proj)
            end
            @test refused_parent
            @test occursin("Error:", out_parent)
            withenv(
                "DISTSSH_COLLECT_DIRS" => ".",
            ) do
                roots = DistSSHRun.distributed_collect_root_dirs(proj, proj)
                @test length(roots) == 1
                @test rstrip(roots[1], '/') ==
                    rstrip(DistSSHRun.canonical_local_path(proj), '/')
            end
        end
        _with_collect() do state_dir, proj
            logp = joinpath(state_dir, "ssh.log")
            script = joinpath(proj, "job.jl")
            write(script, "true\n")
            withenv(
                "DISTSSH_TEST_SSH_LOG" => logp,
                "DISTSSH_COLLECT_DIRS" => "."
            ) do
                captured, name = _capture_stdio() do _, _
                    DistSSHRun.place_drive_sentinels!(
                        ["host1"], dirname(script), false, proj
                    )
                end
                @test name === nothing
                @test occursin("Error:", captured)
                @test occursin("collect root", captured)
                @test !occursin("--help", captured)
            end
            @test !isfile(logp) || !occursin("mkdir", read(logp, String))
            mkpath(joinpath(state_dir, "host1", "tree"))
            with_kit_verbosity(:verbose) do
                captured, result = _capture_stdio() do _, _
                    _collect!(proj, proj, ["host1"])
                end
                @test !result.ok
                @test result.exit_code == 1
                @test count("Error:", captured) == 1
                @test occursin("collect root", captured)
                @test !occursin("will be an error", captured)
                @test !occursin("collect-missing", captured)
            end
        end
    end

    @testset "collect warnings are ordered and find stderr is kept" begin
        e = DistSSHRun._collect_find_failure(
            "host1", ErrorException("fail"), "find: no such file\n"
        )
        @test e.msg == "collect find -newer on host1: fail: find: no such file"
        long = DistSSHRun._collect_find_failure("h", ErrorException("x"), "e"^300)
        @test endswith(long.msg, "…")
        @test length(long.msg) < 400
        @test DistSSHRun._collect_escape_line("out/x", "/tmp/root") ==
            "Warning: skipping out/x; it would write outside /tmp/root."
    end
end
