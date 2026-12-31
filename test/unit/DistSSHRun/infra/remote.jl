using Test

function _run_sh_script(
        script::AbstractString;
        stdout = devnull,
        stderr = devnull,
    )
    return run(
        ignorestatus(pipeline(Cmd(["sh", "-c", script]); stdout, stderr));
        wait = true,
    )
end

function _remote_delete_fixture(root::String, parts::Vector{String})
    repo = joinpath(root, "Repo")
    proj = joinpath(repo, parts...)
    mkpath(proj)
    write(joinpath(proj, "Project.toml"), "name = \"P\"\n")
    _sync_test_project_manifest!(proj)
    run(pipeline(`git -C $repo init -q`; stdout = devnull, stderr = devnull))
    return proj
end

@testset "remote" begin
    let r = DistSSHRun.DistSSHBase.collect_host_facts("parent")
        @test r.total_memory_bytes !== nothing && r.total_memory_bytes > 0
        @test r.ncpu !== nothing && r.ncpu >= 1
    end

    @testset "local git helpers fail closed" begin
        if Sys.which("git") === nothing
            @test_skip "git not in PATH"
        else
            _with_tempdir() do tmp
                @test DistSSHRun.get_local_git_hash(tmp) === nothing
                @test DistSSHRun.local_git_clean(tmp)
            end
            _with_tempdir() do tmp
                run(Cmd(["git", "-C", tmp, "init", "-q"]))
                run(Cmd(["git", "-C", tmp, "config", "user.email", "test@example.com"]))
                run(Cmd(["git", "-C", tmp, "config", "user.name", "Test"]))
                @test DistSSHRun.get_local_git_hash(tmp) === nothing
                @test DistSSHRun.local_git_clean(tmp)
            end
            _with_tempdir() do tmp
                run(Cmd(["git", "-C", tmp, "init", "-q"]))
                run(Cmd(["git", "-C", tmp, "config", "user.email", "test@example.com"]))
                run(Cmd(["git", "-C", tmp, "config", "user.name", "Test"]))
                write(joinpath(tmp, "f.txt"), "x")
                run(Cmd(["git", "-C", tmp, "add", "f.txt"]))
                run(Cmd(["git", "-C", tmp, "-c", "commit.gpgsign=false", "commit", "-q", "-m", "init"]))
                objects = joinpath(tmp, ".git", "objects")
                chmod(objects, 0o000)
                try
                    for f in (
                            () -> DistSSHRun.get_local_git_hash(tmp),
                            () -> DistSSHRun.local_git_clean(tmp),
                        )
                        err = try
                            f()
                            ""
                        catch e
                            e isa ArgumentError ? e.msg : sprint(showerror, e)
                        end
                        @test occursin("git failed in", err)
                        @test !isempty(err)
                    end
                finally
                    chmod(objects, 0o755)
                end
            end
        end
    end

    _with_tempdir() do tmp
        d = tmp
        @test DistSSHRun.get_local_git_hash(d) === nothing
        @test DistSSHRun.local_git_clean(d)

        if Sys.which("git") === nothing
            @test_skip "git not in PATH"
        else
            mktempdir() do fresh
                # A repository without a commit has no hash, in the short form too.
                run(pipeline(`git -C $fresh init -q`; stdout = devnull, stderr = devnull))
                @test DistSSHRun.get_local_git_hash(fresh) === nothing
                @test DistSSHRun.get_local_git_hash(fresh; short = 8) === nothing
            end
            run(Cmd(["git", "-C", d, "init", "-q"]))
            run(Cmd(["git", "-C", d, "config", "user.email", "test@example.com"]))
            run(Cmd(["git", "-C", d, "config", "user.name", "Test"]))
            @test DistSSHRun.local_git_clean(d)

            write(joinpath(d, "f.txt"), "hi")
            @test !DistSSHRun.local_git_clean(d)

            run(Cmd(["git", "-C", d, "add", "f.txt"]))
            run(Cmd(["git", "-C", d, "commit", "-q", "-m", "init"]))
            @test DistSSHRun.local_git_clean(d)

            write(joinpath(d, "f.txt"), "hi2")
            @test !DistSSHRun.local_git_clean(d)

            run(Cmd(["git", "-C", d, "add", "f.txt"]))
            run(Cmd(["git", "-C", d, "commit", "-q", "-m", "dirty"]))
            @test DistSSHRun.local_git_clean(d)

            mkpath(joinpath(d, ".distssh", "setup"))
            write(joinpath(d, ".distssh", "setup", "kit.progress"), "log\n")
            @test DistSSHRun.local_git_clean(d)

            write(joinpath(d, "user_edit.txt"), "tracked dirty\n")
            @test !DistSSHRun.local_git_clean(d)

            idx = joinpath(d, ".git", "index")
            if isfile(idx)
                backup = read(idx)
                write(idx, "not-a-git-index")
                try
                    @test DistSSHRun.get_local_git_hash(d) isa String
                    err = try
                        DistSSHRun.local_git_clean(d)
                        ""
                    catch e
                        e isa ArgumentError ? e.msg : sprint(showerror, e)
                    end
                    @test occursin("index file smaller than expected", err)
                finally
                    write(idx, backup)
                end
            end

            full = DistSSHRun.get_local_git_hash(d)
            @test full isa String
            full isa String || error("expected full git hash")
            @test length(full) == 40
            short = DistSSHRun.get_local_git_hash(d; short = 8)
            @test short isa String
            short isa String || error("expected short git hash")
            @test length(short) == 8
            @test startswith(full, short)
        end
    end

    @testset "run_on_host remote sh" begin
        withenv("PATH" => "/nonexistent-distsshkit-path") do
            @test_throws ArgumentError DistSSHRun._remote_ssh_ok("no-such-host.invalid")
        end
        if Sys.which("ssh") !== nothing
            @test !DistSSHRun._remote_ssh_ok("no-such-host.invalid")
        end
    end

    @testset "delete root does not climb to home or slash" begin
        if _test_skip_unless_git()
            mktempdir() do root
                proj = _remote_delete_fixture(root, ["proj"])
                @test DistSSHRun.remote_delete_root(proj) == "~/Repo"
            end
            mktempdir() do root
                proj = _remote_delete_fixture(root, ["a", "proj"])
                @test DistSSHRun.remote_delete_root(proj) == "~/a/proj"
                @test DistSSHRun.remote_delete_root(proj; cli_override = "/a/proj") == "/a/proj"
                @test DistSSHRun.remote_delete_root(proj; cli_override = "/var/a/proj") == "/var/a/proj"
                @test_throws ArgumentError DistSSHRun.remote_delete_root(proj; cli_override = "~")
                @test_throws ArgumentError DistSSHRun.delete_remotes(String[], "~")
                @test_throws ArgumentError DistSSHRun.delete_remotes(String[], "~/../u")
            end
            mktempdir() do root
                proj = _remote_delete_fixture(root, ["x", "b", "proj"])
                @test DistSSHRun.remote_delete_root(proj) == "~/b/proj"
            end
        end
    end

    @testset "delete shell stops when the path is ~ or /" begin
        mktempdir() do d
            home = joinpath(d, "home")
            proj = joinpath(d, "proj")
            mkdir(home)
            mkdir(proj)
            fake = joinpath(d, "bin")
            mkdir(fake)
            log = joinpath(d, "rm.log")
            write(joinpath(fake, "rm"), "#!/bin/sh\necho called >> $(repr(log))\n")
            chmod(joinpath(fake, "rm"), 0o755)
            path = fake * ":" * get(ENV, "PATH", "")
            home_script = DistSSHRun._remote_delete_shell(home)
            allowed = DistSSHRun._remote_delete_shell(proj)
            withenv("HOME" => home, "PATH" => path) do
                refused = run(
                    ignorestatus(pipeline(`sh -c $home_script`; stdout = devnull, stderr = devnull));
                    wait = true
                )
                @test refused.exitcode != 0
                @test !isfile(log)
                ran = run(
                    ignorestatus(pipeline(`sh -c $allowed`; stdout = devnull, stderr = devnull));
                    wait = true
                )
                @test ran.exitcode == 0
                @test isfile(log)
            end
        end
    end

    @testset "delete shell stops when the path holds the home or a depot" begin
        mktempdir() do d
            data = joinpath(d, "data")
            home = joinpath(data, "alice")
            depots = joinpath(d, "depots")
            custom = joinpath(depots, "shared")
            linked = joinpath(d, "linked")
            in_home = joinpath(home, "sub")
            apps = joinpath(d, "apps")
            app = joinpath(apps, "proj")
            foreach(mkpath, (joinpath(home, ".julia"), custom, joinpath(linked, "depot"), joinpath(in_home, "d"), app))
            symlink(joinpath(linked, "depot"), joinpath(d, "depot-link"))
            # Same prefix as `data` and `depots`, and no parent of a kept path.
            siblings = [joinpath(d, "dat"), joinpath(d, "depot"), joinpath(data, "alice2")]
            foreach(mkpath, siblings)
            # `delete` only takes a root that setup made.
            for root in (apps, depots)
                leaf = mkpath(joinpath(root, "ships", "20260101T000000Z-abcd"))
                write(joinpath(leaf, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            end
            fake = joinpath(d, "bin")
            mkdir(fake)
            log = joinpath(d, "rm.log")
            write(joinpath(fake, "rm"), "#!/bin/sh\necho called >> $(repr(log))\n")
            chmod(joinpath(fake, "rm"), 0o755)
            path = fake * ":" * get(ENV, "PATH", "")
            depot_path = join(["", joinpath(d, "missing"), custom, joinpath(d, "depot-link"), "~/sub/d", ""], ":")
            function delete_run(target; depot = depot_path)
                rm(log; force = true)
                err = IOBuffer()
                proc = withenv("HOME" => home, "PATH" => path, "JULIA_DEPOT_PATH" => depot) do
                    _run_sh_script(DistSSHRun._remote_delete_shell(target); stderr = err)
                end
                return (code = proc.exitcode, called = isfile(log), err = String(take!(err)))
            end
            for target in (data, home, joinpath(home, ".julia"), custom, depots, linked, in_home)
                got = delete_run(target)
                @test got.code != 0
                @test !got.called
                @test occursin("refusing to delete", got.err)
            end
            for target in vcat(siblings, [app, apps])
                got = delete_run(target)
                @test got.called
                @test !occursin("refusing to delete", got.err)
            end
            for depot in (nothing, "")
                @test !delete_run(data; depot = depot).called
                @test delete_run(depots; depot = depot).called
            end
        end
    end

    @testset "delete shell takes only an unused root that setup made" begin
        mktempdir() do d
            function mkroot(path)
                leaf = mkpath(joinpath(path, "ships", "20260101T000000Z-abcd"))
                write(joinpath(leaf, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
                return path
            end
            # `find` lists a directory in the order of the disk. Try both orders.
            order = Ref("cat")
            bin = mkpath(joinpath(d, "bin"))
            write(joinpath(bin, "find"), "#!/bin/sh\nPATH=/usr/bin:/bin\nfind \"\$@\" | \$FIND_ORDER\n")
            chmod(joinpath(bin, "find"), 0o755)
            function delete_run(target, deploy = target)
                err = IOBuffer()
                path = bin * ":" * get(ENV, "PATH", "")
                proc = withenv("PATH" => path, "FIND_ORDER" => order[]) do
                    _run_sh_script(DistSSHRun._remote_delete_shell(target, deploy); stderr = err)
                end
                return (code = proc.exitcode, err = String(take!(err)))
            end
            function refused(target, why, deploy = target)
                got = delete_run(target, deploy)
                @test got.code != 0
                @test occursin("refusing to delete", got.err)
                @test occursin(why, got.err)
                @test ispath(target)
                return nothing
            end
            function deleted(target, deploy = target)
                got = delete_run(target, deploy)
                @test got.code == 0
                @test !ispath(target)
                return nothing
            end

            @testset "not made by setup" begin
                plain = mkpath(joinpath(d, "plain"))
                write(joinpath(plain, "notes.txt"), "keep")
                refused(plain, "setup did not make it")
                # A local run leaves `.distssh/` in the user's own checkout.
                mkpath(joinpath(plain, ".distssh", "go"))
                refused(plain, "setup did not make it")
                refused(plain, "setup did not make it", joinpath(plain, "missing"))
                deleted(mkpath(joinpath(d, "empty")))
                recorded = mkpath(joinpath(d, "recorded", ".distsshkit"))
                write(joinpath(recorded, "deploy.toml"), "")
                deleted(dirname(recorded))
            end
            @testset "another deploy root inside" begin
                outer = mkroot(joinpath(d, "outer"))
                inner = mkroot(joinpath(outer, "it's \$(inner)"))
                for by in ("sort", "sort -r")
                    order[] = by
                    refused(outer, "another deploy root")
                end
                order[] = "cat"
                deleted(inner)
                # The shipped project may have a directory named `ships`.
                mkroot(joinpath(outer, "ships", "20260101T000000Z-abcd", "src"))
                deleted(outer)
                repo = joinpath(d, "repo")
                sub = mkroot(joinpath(repo, "sub"))
                write(joinpath(repo, "file"), "")
                deleted(repo, sub)
            end
            @testset "in use" begin
                locked = mkroot(joinpath(d, "locked"))
                slot = mkpath(joinpath(locked, ".distssh", "go", "batch", "slot"))
                release = DistSSHRun.output_dir_lock!(slot)
                refused(locked, "output lock")
                release()
                deleted(locked)
                used = mkroot(joinpath(d, "used"))
                proj = joinpath(used, "ships", "20260101T000000Z-abcd", "src")
                child = open(
                    `$(Base.julia_cmd()) --startup-file=no --project=$proj -e 'println("up"); readline()'`, "r+",
                )
                try
                    @test readline(child) == "up"
                    refused(used, "a Julia process on this host runs from it")
                finally
                    close(child)
                end
                deleted(used)
            end
        end
    end

    @testset "tagged pkill pattern does not match its own command" begin
        raw = DistSSHRun.kit_job_pkill_pattern("job.1")
        safe = DistSSHRun._kit_job_pkill_regex("job.1")
        id_chars = "A-Za-z0-9._:@+-"
        @test safe == "(--eval=#|-L )(.*[^$(id_chars)])?[d]istsshkit-job:job\\.1([^$(id_chars)]|\$)"
        cmd = DistSSHRun._remote_tagged_pkill_sh("job.1")
        @test occursin(safe, cmd)
        @test !occursin(Regex(safe), cmd)
        @test occursin(Regex(safe), "--eval=#$(raw)")
        @test DistSSHRun._REAP_SSH_PHASE_S == 15.0
        @test DistSSHRun._REAP_SSH_PHASE_S >=
            Float64(DistSSHRun.DistSSHBase._SSH_CONNECT_TIMEOUT_S) + 5
        if Sys.which("pkill") !== nothing
            proc = run(
                pipeline(
                    ignorestatus(`pkill -9 -f distsshkit-job:no-such-reap-116`);
                    stdout = devnull,
                    stderr = devnull
                )
            )
            @test Int(proc.exitcode) == 1
        end
    end

    @testset "tagged pkill matches one job id" begin
        drive(id) = "julia --worker --eval=#distsshkit-job:$(id)"
        drive_mid(id) = "$(drive(id)) --bind-to 127.0.0.1"
        go(id) = "julia -L /p/slot/distsshkit-job:$(id) -L /p/slot/x.jl job.jl"
        # The shell of a remote slot, as `go` sends it.
        go_shell(id) = withenv("DISTSSH_JOB_ID" => id) do
            "sh -c " * DistSSHRun._go_remote_slot_shell_inner("/p", "slot", "job.jl", String[], "julia", 1)
        end
        shapes = (drive, drive_mid, go, go_shell)
        cases = (
            ("exp1", ("exp10", "exp1-b", "exp1:x", "exp1.b", "exp1+", "aexp1", "x-exp1")),
            ("exp.b", ("expAb",)),
            ("a+b", ("aab", "ab")),
            ("b", ("distsshkit-job:b", "a:distsshkit-job:b")),
        )
        for (id, others) in cases
            # The pattern `pkill` gets, after the remote shell removes the quotes.
            re = Regex(last(Base.shell_split(DistSSHRun._remote_tagged_pkill_sh(id))))
            for shape in shapes
                @test occursin(re, shape(id))
                for other in others
                    @test !occursin(re, shape(other))
                end
            end
        end
        # A program that has the mark file open is not a process of the job.
        re = Regex(DistSSHRun._kit_job_pkill_regex("exp1"))
        for viewer in ("tail -f", "vim", "less", "cat")
            @test !occursin(re, "$(viewer) /p/slot/distsshkit-job:exp1")
        end
        @test occursin(re, "julia --worker --eval=#distsshkit-job:q7 distsshkit-job:exp1")
        # The delimiter and the id check agree on every ASCII character.
        accepts(c) =
        try
            DistSSHRun._parse_kit_job_id("a$(c)a") == "a$(c)a"
        catch e
            e isa ArgumentError || rethrow()
            false
        end
        ends_id = Regex("^[^$(DistSSHRun._KIT_JOB_ID_CHARS)]\$")
        for c in Char(0x01):Char(0x7f)
            @test accepts(c) != occursin(ends_id, string(c))
        end
        for bad in ("", "a b", "a'b", "a|b", "a*")
            @test_throws ArgumentError DistSSHRun._kit_job_pkill_regex(bad)
            @test_throws ArgumentError DistSSHRun._remote_tagged_pkill_sh(bad)
        end
    end

    # Real processes and the platform's own `pgrep`, because `pkill` reads a
    # POSIX ERE and the cases above use PCRE.
    @testset "tagged pgrep finds only its own job" begin
        if Sys.which("pgrep") !== nothing
            tag = string("t", getpid(), "x")
            procs = Dict{String, Base.Process}()
            try
                for id in ("$(tag)1", "$(tag)10", "$(tag)1-b", "$(tag).b", "$(tag)Ab", "$(tag)a+b")
                    for (shape, args) in (
                            ("drive", ["--eval=#distsshkit-job:$(id)"]),
                            ("go", ["-L", "/p/slot/distsshkit-job:$(id)"]),
                            ("viewer", ["-f", "/p/slot/distsshkit-job:$(id)"]),
                        )
                        cmd = Cmd(["sh", "-c", "read -r _", "sh", args..., "tail"])
                        procs["$(id) $(shape)"] = open(cmd, "w", devnull)
                    end
                end
                for id in ("$(tag)1", "$(tag).b", "$(tag)a+b")
                    want = sort!([Int(getpid(procs["$(id) $(s)"])) for s in ("drive", "go")])
                    pattern = last(Base.shell_split(DistSSHRun._remote_tagged_pkill_sh(id)))
                    found() = sort!(DistSSHRun._pgrep_pattern_pids(pattern))
                    timedwait(() -> found() == want, 10.0; pollint = 0.05)
                    @test found() == want
                end
            finally
                for proc in values(procs)
                    close(proc.in)
                    wait(proc)
                end
            end
        end
    end

    @testset "go slot pkill pattern is rooted and escaped" begin
        _with_tempdir() do parent
            root = joinpath(parent, "out")
            mkpath(root)
            want = string(
                "[-]L ",
                DistSSHRun._pkill_ere_literal(root),
                "/.*",
                DistSSHRun._pkill_ere_literal("go-handshake.jl"),
            )
            @test DistSSHRun._go_slot_pkill_patterns([root]) == [want]
            sibling = joinpath(parent, "out-2")
            mkpath(sibling)
            @test !occursin(DistSSHRun._pkill_ere_literal(sibling), want)
            bracket = joinpath(parent, "run[1]")
            mkpath(bracket)
            br = DistSSHRun._go_slot_pkill_patterns([bracket])[1]
            @test startswith(br, "[-]L " * DistSSHRun._pkill_ere_literal(bracket) * "/")
            @test occursin("\\[", br)
            loader = joinpath(root, "slot", DistSSHRun.DistSSHBase.LOCAL_STATE_DIR)
            mkpath(loader)
            exact = joinpath(loader, "go-handshake.jl")
            write(exact, "")
            exact_pat = "[-]L " * DistSSHRun._pkill_ere_literal(exact)
            @test DistSSHRun._go_slot_pkill_patterns([root]) == [want, exact_pat]
        end
    end

    @testset "reap pkill is parallel, deduped, and bounded" begin
        _with_tempdir() do dir
            script = joinpath(dir, "reap_ssh.jl")
            write(
                script,
                """
                mark = joinpath(ENV["REAP_DIR"], ARGS[1])
                open(mark, "w") do io
                    println(io, "1")
                end
                code = parse(Int, get(ENV, "REAP_EXIT", "1"))
                code == 99 && sleep(60)
                exit(code)
                """
            )
            marks = joinpath(dir, "marks")
            mkpath(marks)
            withenv(
                "DISTSSH_TEST" => "1",
                "DISTSSH_TEST_SSH" => script,
                "REAP_DIR" => marks,
                "REAP_EXIT" => "1"
            ) do
                @test_logs DistSSHRun._reap_tagged_workers!("job.1", ["h", "h", "g"])
            end
            @test sort(readdir(marks)) == ["g", "h"]
            rm(joinpath(marks, "g"); force = true)
            rm(joinpath(marks, "h"); force = true)
            withenv(
                "DISTSSH_TEST" => "1",
                "DISTSSH_TEST_SSH" => script,
                "REAP_DIR" => marks,
                "REAP_EXIT" => "255"
            ) do
                @test_logs (:warn, r"Tagged worker pkill did not reach: a, b") begin
                    DistSSHRun._reap_tagged_workers!("job.1", ["a", "a", "b"])
                end
            end
            withenv(
                "DISTSSH_TEST" => "1",
                "DISTSSH_TEST_SSH" => script,
                "REAP_DIR" => marks,
                "REAP_EXIT" => "99"
            ) do
                t0 = time()
                @test_logs (:warn, r"Tagged worker pkill did not reach: a, b, c") begin
                    DistSSHRun._reap_tagged_workers!("job.1", ["a", "b", "c"])
                end
                @test time() - t0 < DistSSHRun._REAP_SSH_PHASE_S + 8
            end
        end
    end


    @testset "delete shell refuses an unowned run leaf stamp" begin
        script = DistSSHRun._remote_delete_shell("/tmp/app")
        @test occursin("refusing to delete unowned run leaf", script)
        @test occursin("_distssh_assert_run_leaves_owned", script)
        @test occursin("_distssh_first_unowned_stamp", script)
        @test occursin("DistSSHRun ", script)
        owned_sh = DistSSHRun._remote_run_toml_owned_check_sh()
        @test occursin(DistSSHRun._run_toml_writer_awk_ere(), owned_sh)
        @test occursin("/^[ \\t]*\\[/", owned_sh)
        @test occursin("mktemp", owned_sh)
        @test occursin("NR>1", owned_sh)
        @test occursin("-exec sh", owned_sh)
        @test !occursin("-type f", owned_sh)
        @test occursin("-mindepth 1 -maxdepth 1 -type l", owned_sh)
        @test occursin("if ! printf \"%s\\n\" \"\$_f\" > \"\$_mark\"", owned_sh)
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "ships", "20260101T000000Z-abcd")
            mkpath(joinpath(leaf, "src"))
            write(
                joinpath(leaf, "run.toml"),
                "schema = 1\nwriter = \"Other 9.9.9\"\nkind = \"ship\"\n"
            )
            body = DistSSHRun._remote_delete_shell(root)
            err = IOBuffer()
            proc = run(
                ignorestatus(pipeline(`sh -c $body`; stdout = devnull, stderr = err));
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isdir(leaf)
            write(
                joinpath(leaf, "run.toml"),
                "[metadata]\nschema = 1\nwriter = \"DistSSHRun 1\"\nkind = \"ship\"\n"
            )
            err_meta = IOBuffer()
            proc_meta = run(
                ignorestatus(pipeline(`sh -c $(DistSSHRun._remote_delete_shell(root))`; stdout = devnull, stderr = err_meta));
                wait = true
            )
            @test proc_meta.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err_meta)))
            @test isdir(leaf)
            write(
                joinpath(leaf, "run.toml"),
                "schema = 1\nwriter = \"DistSSHRun 1.0\nkind = \"ship\"\n"
            )
            err_open = IOBuffer()
            proc_open = run(
                ignorestatus(pipeline(`sh -c $(DistSSHRun._remote_delete_shell(root))`; stdout = devnull, stderr = err_open));
                wait = true
            )
            @test proc_open.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err_open)))
            @test isdir(leaf)
            write(
                joinpath(leaf, "run.toml"),
                "schema = 1\nwriter = \"DistSSHRun 1.0\"\nkind = \"ship\"\n[bad\n"
            )
            err_hdr = IOBuffer()
            proc_hdr = run(
                ignorestatus(pipeline(`sh -c $(DistSSHRun._remote_delete_shell(root))`; stdout = devnull, stderr = err_hdr));
                wait = true
            )
            @test proc_hdr.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err_hdr)))
            @test isdir(leaf)
            write(
                joinpath(leaf, "run.toml"),
                "schema = 1\nwriter = \"DistSSHRun 1.0\"\nkind = \"ship\"\nkind = \"evil\"\n"
            )
            err_dup = IOBuffer()
            proc_dup = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = err_dup
                    )
                );
                wait = true
            )
            @test proc_dup.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err_dup)))
            @test isdir(leaf)
            write(joinpath(leaf, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            proc2 = run(
                ignorestatus(pipeline(`sh -c $(DistSSHRun._remote_delete_shell(root))`; stdout = devnull, stderr = devnull));
                wait = true
            )
            @test proc2.exitcode == 0
            @test !isdir(root)
        end
    end

    @testset "prune shell refuses a nested unowned stamp" begin
        mktempdir() do d
            root = joinpath(d, "app")
            drive = joinpath(root, ".distssh", "drive")
            nested = joinpath(drive, "nested")
            mkpath(nested)
            write(
                joinpath(nested, "run.toml"),
                "schema = 1\nwriter = \"Other 1.0\"\nkind = \"drive\"\n"
            )
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._prune_remote_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isdir(nested)
            write(joinpath(nested, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            proc2 = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._prune_remote_shell(root))`;
                        stdout = devnull,
                        stderr = devnull
                    )
                );
                wait = true
            )
            @test proc2.exitcode == 0
            @test !isdir(drive)
            @test isdir(root)
        end
    end

    @testset "prune shell accepts a TOML.print run.toml" begin
        mktempdir() do d
            root = joinpath(d, "app")
            go = joinpath(root, ".distssh", "go", "job")
            mkpath(go)
            DistSSHRun.write_kit_run_toml!(
                go;
                kind = :go,
                provenance = Dict{String, Any}(
                    "git" => Dict{String, Any}("commit" => "abc", "dirty" => false),
                    "workers" => Dict{String, Any}(
                        "box" => [Dict{String, Any}("n" => 2)]
                    )
                )
            )
            DistSSHRun._store_input_rows!(
                go,
                [Dict{String, Any}("name" => "a.b", "host" => "h1", "sha256" => "dead")]
            )
            DistSSHRun._merge_inputs_into_run_toml!(go)
            @test occursin("[[inputs]]", read(joinpath(go, "run.toml"), String))
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._prune_remote_shell(root))`;
                        stdout = devnull,
                        stderr = devnull
                    )
                );
                wait = true
            )
            @test proc.exitcode == 0
            @test !isdir(go)
            @test isdir(root)
        end
    end

    @testset "prune shell inspects every victim before rm" begin
        mktempdir() do d
            root = joinpath(d, "app")
            keep = joinpath(root, ".distssh", "go", "job_keep")
            bad = joinpath(root, ".distssh", "go", "job_bad")
            mkpath(keep)
            mkpath(bad)
            write(joinpath(keep, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            write(joinpath(bad, "run.toml"), "name = \"job\"\n")
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._prune_remote_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isdir(keep)
            @test isdir(bad)
        end
    end

    @testset "prune shell keeps a recursive stamp walk" begin
        mktempdir() do d
            root = joinpath(d, "app")
            go = joinpath(root, ".distssh", "go", "job")
            mkpath(go)
            write(
                joinpath(go, "run.toml"),
                "schema = 1\nwriter = \"Other 1.0\"\nkind = \"go\"\n"
            )
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._prune_remote_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isfile(joinpath(go, "run.toml"))
        end
        mktempdir() do d
            root = joinpath(d, "app")
            deep = joinpath(root, ".distssh", "drive", "a", "b")
            mkpath(deep)
            write(
                joinpath(deep, "run.toml"),
                "schema = 1\nwriter = \"Other 1.0\"\nkind = \"drive\"\n"
            )
            mkpath(joinpath(root, "src"))
            write(joinpath(root, "src", "run.toml"), "name = \"job\"\n")
            ship = joinpath(root, "ships", "20260101T000000Z-abcd", "src", "src")
            mkpath(ship)
            write(joinpath(ship, "run.toml"), "name = \"job\"\n")
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._prune_remote_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isfile(joinpath(deep, "run.toml"))
            @test isfile(joinpath(root, "src", "run.toml"))
        end
    end

    @testset "delete shell refuses an unowned runs leaf stamp" begin
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "runs", "20260101T000000Z-abcd")
            mkpath(joinpath(leaf, "src"))
            write(
                joinpath(leaf, "run.toml"),
                "schema = 1\nwriter = \"Other 9.9.9\"\nkind = \"ship\"\n"
            )
            err = IOBuffer()
            proc = run(
                ignorestatus(pipeline(`sh -c $(DistSSHRun._remote_delete_shell(root))`; stdout = devnull, stderr = err));
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isdir(leaf)
        end
    end

    @testset "delete shell refuses a stamp path with a newline" begin
        mktempdir() do d
            root = joinpath(d, "app")
            weird = joinpath(root, "ships", "id\nleaf")
            mkpath(weird)
            write(joinpath(weird, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            err = IOBuffer()
            proc = run(
                ignorestatus(pipeline(`sh -c $(DistSSHRun._remote_delete_shell(root))`; stdout = devnull, stderr = err));
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isdir(weird)
        end
    end

    @testset "delete shell refuses a star-newline leaf even with decoy stamps" begin
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "ships", "*\n*")
            mkpath(leaf)
            write(
                joinpath(leaf, "run.toml"),
                "schema = 1\nwriter = \"Other 1.0\"\nkind = \"ship\"\n"
            )
            # Line-splitting this path yields `<root>/ships/*` and `*/run.toml`.
            write(joinpath(root, "ships", "*"), DistSSHRun._ship_run_leaf_stamp_toml())
            cwd = joinpath(d, "cwd")
            mkpath(joinpath(cwd, "*"))
            write(joinpath(cwd, "*", "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            err = IOBuffer()
            body = DistSSHRun._remote_delete_shell(root)
            proc = run(
                ignorestatus(
                    pipeline(
                        Cmd(`sh -c $body`; dir = cwd);
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isfile(joinpath(leaf, "run.toml"))
        end
    end

    @testset "delete shell rejects unclosed quotes and brackets" begin
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "ships", "20260101T000000Z-abcd")
            mkpath(leaf)
            owned = DistSSHRun._ship_run_leaf_stamp_toml()
            for extra in (
                    "note = \"unterminated\n",
                    "nums = [1, 2\n",
                    "point = { x = 1\n",
                    "note = 'unterminated\n",
                    "[a.\"b]\n",
                )
                write(joinpath(leaf, "run.toml"), owned * extra)
                err = IOBuffer()
                proc = run(
                    ignorestatus(
                        pipeline(
                            `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                            stdout = devnull,
                            stderr = err
                        )
                    );
                    wait = true
                )
                @test proc.exitcode != 0
                @test occursin("unowned run leaf", String(take!(err)))
                @test isfile(joinpath(leaf, "run.toml"))
            end
            write(
                joinpath(leaf, "run.toml"),
                owned * "note = \"a [b]\"\nnums = [1, 2]\npoint = { x = 1 }\n"
            )
            proc_ok = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = devnull
                    )
                );
                wait = true
            )
            @test proc_ok.exitcode == 0
            @test !isdir(root)
        end
    end

    @testset "delete shell refuses a non-regular run.toml" begin
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "ships", "20260101T000000Z-abcd")
            mkpath(leaf)
            mkdir(joinpath(leaf, "run.toml"))
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isdir(joinpath(leaf, "run.toml"))
        end
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "ships", "20260101T000000Z-abcd")
            mkpath(leaf)
            run(`mkfifo $(joinpath(leaf, "run.toml"))`)
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test ispath(joinpath(leaf, "run.toml"))
            @test !isfile(joinpath(leaf, "run.toml"))
            @test isdir(leaf)
        end
    end

    @testset "a finished slot stays until this process has collected it" begin
        mktempdir() do d
            root = joinpath(d, "app")
            slot = joinpath(root, ".distssh", "go", "batch", "launch", "slot")
            mkpath(slot)
            lock_file = joinpath(slot, ".distssh.lock")
            word = DistSSHRun.posix_quote(slot)
            prune(; kwargs...) = begin
                err = IOBuffer()
                cmd = `sh -c $(DistSSHRun._prune_remote_shell(root; kwargs...))`
                proc = run(ignorestatus(pipeline(cmd; stdout = devnull, stderr = err)))
                (proc.exitcode, String(take!(err)))
            end
            slot_script = DistSSHRun._output_lock_hold_shell_helpers() *
                DistSSHRun.output_lock_hold_shell(word) * "\n" *
                DistSSHRun.output_lock_hand_over_shell(word)
            # The shell of the slot has ended after this. This process has the lock now.
            @test success(`sh -c $slot_script`)
            rec = DistSSHRun._parse_output_lock(read(lock_file, String))
            @test rec !== nothing && rec.pid == getpid()
            @test readdir(slot) == [".distssh.lock"]
            @test first(prune()) == 1
            @test ispath(lock_file)
            listed = read(`sh -c $(DistSSHRun._list_locks_shell(root))`, String)
            @test DistSSHRun._released_lock_owners(listed) == ""
            @test success(`sh -c $(DistSSHRun.output_lock_drop_shell(word))`)
            @test !ispath(lock_file)

            # Another machine cannot tell whether the run has ended, and says who can.
            write(lock_file, DistSSHRun._output_lock_text("other-machine", 999999999, "deadbeef", ""))
            @test success(`sh -c $(DistSSHRun.output_lock_drop_shell(word))`)
            @test ispath(lock_file)
            code, err = prune()
            @test code == 1
            @test occursin("a run on other-machine has not collected it", err)
            @test occursin("prune from other-machine", err)
            # That machine tells the host that it has ended.
            @test prune(; released = "other-machine 999999999 deadbeef") == (0, "")
            @test !ispath(joinpath(root, ".distssh", "go", "batch"))
        end
        # Only owners of this machine that have ended.
        text(args...) = DistSSHRun._output_lock_text(args..., "")
        me = DistSSHRun._output_lock_host()
        alive = DistSSHRun._output_lock_start_hex(getpid())
        locks = text(me, 999999999, "deadbeef") * text("other-machine", 999999999, "deadbeef") *
            text(me, getpid(), alive) * text(me, getpid(), "deadbeef")
        @test DistSSHRun._released_lock_owners(locks) ==
            "$me 999999999 deadbeef\n$me $(getpid()) deadbeef"
    end

    @testset "a dead lock that two processes take over" begin
        mktempdir() do d
            lock_file = joinpath(d, ".distssh.lock")
            dead = DistSSHRun._output_lock_text(DistSSHRun._output_lock_host(), 999999999, "deadbeef", "")
            helpers = DistSSHRun._output_lock_hold_shell_helpers()
            q = DistSSHRun.posix_quote(lock_file)
            unlink = "$helpers\n_distssh_unlink_if_same $q \"\$(cat $q)\""
            write(lock_file, dead)
            # Another process is between its check and its `rm`: it has the name.
            name = strip(read(`sh -c "printf '%s' \"\$(cat $q)\" | cksum | tr -cd '0-9'"`, String))
            busy = "$lock_file.stale.$name"
            hardlink(lock_file, busy)
            @test !success(`sh -c $unlink`)
            @test ispath(lock_file)
            rm(busy)
            @test success(`sh -c $unlink`)
            @test isempty(readdir(d))
        end
    end

    @testset "prune shell refuses a non-regular or newline stamp" begin
        mktempdir() do d
            root = joinpath(d, "app")
            drive = joinpath(root, ".distssh", "drive")
            mkpath(drive)
            mkdir(joinpath(drive, "run.toml"))
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._prune_remote_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isdir(joinpath(drive, "run.toml"))
        end
        mktempdir() do d
            root = joinpath(d, "app")
            drive = joinpath(root, ".distssh", "drive")
            mkpath(drive)
            run(`mkfifo $(joinpath(drive, "run.toml"))`)
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._prune_remote_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test ispath(joinpath(drive, "run.toml"))
            @test isdir(drive)
        end
        mktempdir() do d
            root = joinpath(d, "app")
            drive = joinpath(root, ".distssh", "drive")
            weird = joinpath(drive, "*\n*")
            mkpath(weird)
            write(
                joinpath(weird, "run.toml"),
                "schema = 1\nwriter = \"Other 1.0\"\nkind = \"drive\"\n"
            )
            write(joinpath(drive, "*"), DistSSHRun._ship_run_leaf_stamp_toml())
            cwd = joinpath(d, "cwd")
            mkpath(joinpath(cwd, "*"))
            write(joinpath(cwd, "*", "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            err = IOBuffer()
            body = DistSSHRun._prune_remote_shell(root)
            proc = run(
                ignorestatus(
                    pipeline(Cmd(`sh -c $body`; dir = cwd); stdout = devnull, stderr = err)
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isfile(joinpath(weird, "run.toml"))
            @test isdir(drive)
        end
    end

    @testset "prune shell refuses a newline in the path to .distsshkit" begin
        @test occursin("could not scan state directories", DistSSHRun._prune_remote_shell("/tmp/app"))
        mktempdir() do d
            root = joinpath(d, "app")
            keep = joinpath(root, "foo", "drive")
            mkpath(keep)
            write(joinpath(keep, "note"), "keep\n")
            mkpath(joinpath(root, "foo\nbar", ".distssh"))
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._prune_remote_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("newline", String(take!(err)))
            @test isfile(joinpath(keep, "note"))
        end
    end

    @testset "prune shell refuses a newline in a go leaf name" begin
        mktempdir() do d
            root = joinpath(d, "app")
            keep = joinpath(root, ".distssh", "go", "job_ok")
            weird = joinpath(root, ".distssh", "go", "foo\nbar")
            mkpath(keep)
            mkpath(weird)
            write(joinpath(keep, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            write(joinpath(weird, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            cwd = joinpath(d, "cwd")
            decoy = joinpath(cwd, "bar")
            mkpath(decoy)
            write(joinpath(decoy, "note"), "x")
            err = IOBuffer()
            body = DistSSHRun._prune_remote_shell(root)
            proc = run(
                ignorestatus(
                    pipeline(Cmd(`sh -c $body`; dir = cwd); stdout = devnull, stderr = err)
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("newline", String(take!(err)))
            @test isdir(keep)
            @test isdir(weird)
            @test isfile(joinpath(decoy, "note"))
        end
    end

    @testset "prune shell exits before rm when a leaf list write fails" begin
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, ".distssh", "go", "job_ok")
            mkpath(leaf)
            write(joinpath(leaf, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            bin = joinpath(d, "bin")
            mkpath(bin)
            write(
                joinpath(bin, "mktemp"),
                """
                #!/bin/sh
                nfile="\$TMPDIR/distssh-mktemp-n"
                n=0
                [ -f "\$nfile" ] && n=\$(cat "\$nfile")
                n=\$((n + 1))
                printf '%s\\n' "\$n" > "\$nfile"
                f=\$(/usr/bin/mktemp)
                if [ "\$n" = 1 ]; then
                  chmod 444 "\$f"
                fi
                printf '%s\\n' "\$f"
                """,
            )
            chmod(joinpath(bin, "mktemp"), 0o755)
            err = IOBuffer()
            proc = withenv("PATH" => bin * ":" * ENV["PATH"], "TMPDIR" => d) do
                run(
                    ignorestatus(
                        pipeline(
                            `sh -c $(DistSSHRun._prune_remote_shell(root))`;
                            stdout = devnull,
                            stderr = err,
                        ),
                    );
                    wait = true,
                )
            end
            @test proc.exitcode != 0
            @test occursin("could not record a leaf", String(take!(err)))
            @test isdir(leaf)
            @test isfile(joinpath(leaf, "run.toml"))
        end
    end

    @testset "delete shell scans nested deploy runs not the git root" begin
        mktempdir() do d
            gitroot = joinpath(d, "Repo")
            app = joinpath(gitroot, "App")
            leaf = joinpath(app, "ships", "20260101T000000Z-abcd")
            mkpath(leaf)
            write(joinpath(leaf, "run.toml"), "name = \"job\"\n")
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(gitroot, app))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isdir(leaf)
            write(joinpath(leaf, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            mkpath(joinpath(app, "src"))
            write(joinpath(app, "src", "run.toml"), "name = \"job\"\n")
            proc_ok = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(gitroot, app))`;
                        stdout = devnull,
                        stderr = devnull
                    )
                );
                wait = true
            )
            @test proc_ok.exitcode == 0
            @test !isdir(gitroot)
        end
        mktempdir() do d
            gitroot = joinpath(d, "Repo")
            app = joinpath(gitroot, "App")
            decoy = joinpath(gitroot, "ships", "20260101T000000Z-abcd")
            mkpath(decoy)
            write(joinpath(decoy, "run.toml"), "name = \"job\"\n")
            leaf = mkpath(joinpath(app, "ships", "20260101T000000Z-abcd"))
            write(joinpath(leaf, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(gitroot, app))`;
                        stdout = devnull,
                        stderr = devnull
                    )
                );
                wait = true
            )
            @test proc.exitcode == 0
            @test !isdir(gitroot)
        end
        mktempdir() do d
            gitroot = joinpath(d, "Repo")
            app = joinpath(d, "OtherApp")
            mkpath(gitroot)
            leaf = joinpath(app, "ships", "20260101T000000Z-abcd")
            mkpath(leaf)
            write(joinpath(leaf, "run.toml"), "name = \"job\"\n")
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(gitroot, app))`;
                        stdout = devnull,
                        stderr = devnull
                    )
                );
                wait = true
            )
            @test proc.exitcode == 0
            @test !isdir(gitroot)
            @test isdir(leaf)
        end
    end

    @testset "delete shell ignores a project run.toml under the shipped src tree" begin
        delete_sh = DistSSHRun._remote_delete_shell("/tmp/app")
        @test occursin("-mindepth 2 -maxdepth 2", delete_sh)
        @test occursin("""_distssh_first_unowned_stamp "\$_root" "\$_layout\"""", delete_sh)
        @test occursin("for _layout in ships runs", delete_sh)
        prune_sh = DistSSHRun._prune_remote_shell("/tmp/app")
        @test occursin("""_bad=\$(_distssh_first_unowned_stamp "\$_child")""", prune_sh)
        @test !occursin("""_distssh_first_unowned_stamp "\$_child" ships""", prune_sh)
        # The setup SSH double matches `mkdir -p` before DISTSSH_PRUNE_LEAVES and exits 0.
        @test !occursin("mkdir -p", prune_sh)
        # The awk of Debian 12 and Ubuntu 22.04 does not know `{8}` in a pattern.
        @test !occursin(r"\]\{[0-9]", delete_sh * prune_sh)
        mktempdir() do d
            root = joinpath(d, "app")
            hit = joinpath(root, ".distssh", "go", "job_20200101T000000Z_exp1")
            miss = joinpath(root, ".distssh", "go", "job_20200101T000000Z_exp10")
            year = joinpath(root, ".distssh", "go", "job_20260101T000000Z")
            mkpath(hit)
            mkpath(miss)
            mkpath(year)
            proc = _run_sh_script(
                DistSSHRun._prune_remote_shell(root; id = "exp1");
                stdout = devnull,
                stderr = devnull,
            )
            @test proc.exitcode == 0
            @test !isdir(hit)
            @test isdir(miss)
            @test isdir(year)
            spaced = joinpath(root, ".distssh", "go", "job_20200101T000000Z-99_exp1")
            mkpath(spaced)
            proc_sp = _run_sh_script(
                DistSSHRun._prune_remote_shell(
                    root;
                    id = DistSSHRun._parse_kit_job_id(" exp1 "),
                );
                stdout = devnull,
                stderr = devnull,
            )
            @test proc_sp.exitcode == 0
            @test !isdir(spaced)
            outside = joinpath(d, "outside-leaf")
            mkpath(outside)
            linked = joinpath(root, ".distssh", "go", "job_20200101T000000Z_link")
            symlink(outside, linked)
            err_l = IOBuffer()
            proc_l = _run_sh_script(
                DistSSHRun._prune_remote_shell(root; id = "link");
                stdout = devnull,
                stderr = err_l,
            )
            @test proc_l.exitcode != 0
            @test occursin("symlink leaf", String(take!(err_l)))
            @test islink(linked)
            @test isdir(outside)
            @test !isfile(joinpath(outside, ".distssh.lock"))
            rm(linked)
            release = DistSSHRun.output_dir_lock!(miss)
            err = IOBuffer()
            proc2 = _run_sh_script(
                DistSSHRun._prune_remote_shell(root);
                stdout = devnull,
                stderr = err,
            )
            @test proc2.exitcode != 0
            @test occursin("live lock", String(take!(err)))
            @test isdir(miss)
            release()
            untagged = joinpath(
                root, ".distssh", "go", "job_20200101T000000Z_report_20260803T134428Z",
            )
            mkpath(untagged)
            write(joinpath(untagged, "keep.txt"), "x")
            proc_u = _run_sh_script(
                DistSSHRun._prune_remote_shell(root; id = "report_20260803T134428Z");
                stdout = devnull,
                stderr = devnull,
            )
            @test proc_u.exitcode == 0
            @test isdir(untagged)
            @test isfile(joinpath(untagged, "keep.txt"))
            suffix_only = joinpath(
                root, ".distssh", "go", "job_20200101T000000Z_report_20260803T134428Z-99",
            )
            mkpath(suffix_only)
            proc_s = _run_sh_script(
                DistSSHRun._prune_remote_shell(root; id = "report_20260803T134428Z-99");
                stdout = devnull,
                stderr = devnull,
            )
            @test proc_s.exitcode == 0
            @test isdir(suffix_only)
            drive = joinpath(root, ".distssh", "drive")
            mkpath(drive)
            write(joinpath(drive, "keep.txt"), "x")
            release_d = DistSSHRun.output_dir_lock!(drive)
            err_d = IOBuffer()
            proc_d = _run_sh_script(
                DistSSHRun._prune_remote_shell(root);
                stdout = devnull,
                stderr = err_d,
            )
            @test proc_d.exitcode != 0
            @test occursin("live lock", String(take!(err_d)))
            @test isdir(drive)
            @test isfile(joinpath(drive, "keep.txt"))
            release_d()
            stuck = joinpath(root, ".distssh", "go", "job_20200101T000000Z_stuck")
            mkpath(stuck)
            write(joinpath(stuck, "keep.txt"), "x")
            parent = joinpath(root, ".distssh", "go")
            chmod(parent, 0o555)
            err_r = IOBuffer()
            proc_r = _run_sh_script(
                DistSSHRun._prune_remote_shell(root);
                stdout = devnull,
                stderr = err_r,
            )
            chmod(parent, 0o755)
            @test proc_r.exitcode != 0
            @test occursin("could not remove a leaf", String(take!(err_r)))
            @test isdir(stuck)
        end
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "ships", "20260101T000000Z-abcd")
            mkpath(joinpath(leaf, "src", "src"))
            write(joinpath(leaf, "src", "run.toml"), "name = \"job\"\n")
            write(joinpath(leaf, "src", "src", "run.toml"), "name = \"job\"\n")
            write(joinpath(leaf, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = devnull
                    )
                );
                wait = true
            )
            @test proc.exitcode == 0
            @test !isdir(root)
        end
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "ships", "20260101T000000Z-abcd")
            mkpath(joinpath(leaf, "src", "src"))
            write(joinpath(leaf, "src", "src", "run.toml"), "name = \"job\"\n")
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = devnull
                    )
                );
                wait = true
            )
            @test proc.exitcode == 0
            @test !isdir(root)
        end
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "ships", "20260101T000000Z-abcd")
            mkpath(joinpath(leaf, "src"))
            write(joinpath(leaf, "src", "run.toml"), "name = \"job\"\n")
            write(
                joinpath(leaf, "run.toml"),
                "schema = 1\nwriter = \"Other 1.0\"\nkind = \"ship\"\n"
            )
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isfile(joinpath(leaf, "run.toml"))
            @test isfile(joinpath(leaf, "src", "run.toml"))
        end
        mktempdir() do d
            root = joinpath(d, "app")
            mkpath(joinpath(root, "src"))
            write(joinpath(root, "src", "run.toml"), "name = \"job\"\n")
            fake = joinpath(d, "bin")
            mkdir(fake)
            write(joinpath(fake, "find"), "#!/bin/sh\nexit 1\n")
            chmod(joinpath(fake, "find"), 0o755)
            path = fake * ":" * get(ENV, "PATH", "")
            proc = withenv("PATH" => path) do
                run(
                    ignorestatus(
                        pipeline(
                            `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                            stdout = devnull,
                            stderr = devnull
                        )
                    );
                    wait = true
                )
            end
            # Without `find` nothing shows that setup made this tree.
            @test proc.exitcode != 0
            @test isdir(root)
        end
    end

    @testset "delete shell still fails closed when the ship-leaf scan errors" begin
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "ships", "20260101T000000Z-abcd")
            mkpath(leaf)
            write(joinpath(leaf, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            fake = joinpath(d, "bin")
            mkdir(fake)
            write(joinpath(fake, "find"), "#!/bin/sh\nexit 1\n")
            chmod(joinpath(fake, "find"), 0o755)
            path = fake * ":" * get(ENV, "PATH", "")
            err = IOBuffer()
            proc = withenv("PATH" => path) do
                run(
                    ignorestatus(
                        pipeline(
                            `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                            stdout = devnull,
                            stderr = err
                        )
                    );
                    wait = true
                )
            end
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isdir(leaf)
            write(joinpath(fake, "mktemp"), "#!/bin/sh\nexit 1\n")
            chmod(joinpath(fake, "mktemp"), 0o755)
            rm(joinpath(fake, "find"); force = true)
            err_mk = IOBuffer()
            proc_mk = withenv("PATH" => path) do
                run(
                    ignorestatus(
                        pipeline(
                            `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                            stdout = devnull,
                            stderr = err_mk
                        )
                    );
                    wait = true
                )
            end
            @test proc_mk.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err_mk)))
            @test isdir(leaf)
            rm(joinpath(fake, "mktemp"); force = true)
            write(joinpath(fake, "cat"), "#!/bin/sh\nexit 0\n")
            chmod(joinpath(fake, "cat"), 0o755)
            err_cat = IOBuffer()
            proc_cat = withenv("PATH" => path) do
                run(
                    ignorestatus(
                        pipeline(
                            `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                            stdout = devnull,
                            stderr = err_cat
                        )
                    );
                    wait = true
                )
            end
            @test proc_cat.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err_cat)))
            @test isdir(leaf)
        end
    end

    @testset "delete shell refuses a symlink ships directory" begin
        mktempdir() do d
            root = joinpath(d, "app")
            store = joinpath(d, "run_store")
            leaf = joinpath(store, "20260101T000000Z-abcd")
            mkpath(root)
            mkpath(leaf)
            write(joinpath(leaf, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            symlink(store, joinpath(root, "ships"))
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isdir(leaf)
            @test islink(joinpath(root, "ships"))
            @test isfile(joinpath(leaf, "run.toml"))
        end
        mktempdir() do d
            root = joinpath(d, "app")
            mkpath(root)
            symlink(joinpath(d, "missing_store"), joinpath(root, "ships"))
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test islink(joinpath(root, "ships"))
            @test isdir(root)
        end
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "run_store", "20260101T000000Z-abcd")
            mkpath(joinpath(root, "ships"))
            mkpath(leaf)
            write(joinpath(leaf, "run.toml"), "name = \"job\"\n")
            symlink(leaf, joinpath(root, "ships", "20260101T000000Z-abcd"))
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test isdir(leaf)
            @test islink(joinpath(root, "ships", "20260101T000000Z-abcd"))
            @test isfile(joinpath(leaf, "run.toml"))
        end
    end

    @testset "ownership scans refuse a symlinked run.toml" begin
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "ships", "20260101T000000Z-abcd")
            mkpath(joinpath(leaf, "src"))
            outside = joinpath(d, "stamp.toml")
            write(outside, DistSSHRun._ship_run_leaf_stamp_toml())
            symlink(outside, joinpath(leaf, "run.toml"))
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test islink(joinpath(leaf, "run.toml"))
            @test isdir(leaf)
            @test isfile(outside)
        end
        mktempdir() do d
            root = joinpath(d, "app")
            leaf = joinpath(root, "ships", "20260101T000000Z-abcd")
            mkpath(leaf)
            symlink(joinpath(d, "missing.toml"), joinpath(leaf, "run.toml"))
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._remote_delete_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test islink(joinpath(leaf, "run.toml"))
        end
        mktempdir() do d
            root = joinpath(d, "app")
            nested = joinpath(root, ".distssh", "drive", "nested")
            mkpath(nested)
            outside = joinpath(d, "stamp.toml")
            write(outside, DistSSHRun._ship_run_leaf_stamp_toml())
            symlink(outside, joinpath(nested, "run.toml"))
            err = IOBuffer()
            proc = run(
                ignorestatus(
                    pipeline(
                        `sh -c $(DistSSHRun._prune_remote_shell(root))`;
                        stdout = devnull,
                        stderr = err
                    )
                );
                wait = true
            )
            @test proc.exitcode != 0
            @test occursin("unowned run leaf", String(take!(err)))
            @test islink(joinpath(nested, "run.toml"))
            @test !isfile(joinpath(root, ".distssh", "drive", "run.toml"))
        end
    end

    @testset "delete shell refuses a final symlink and quotes odd names" begin
        script = DistSSHRun._remote_delete_shell("~/proj")
        @test occursin("test -L", script)
        @test occursin("cd -P", script)
        @test occursin("pwd -P", script)
        @test occursin("rm -rf", script)
        @test !occursin("--one-file-system", script)
        @test !occursin("--preserve-root", script)
        @test occursin("printf 'refusing to delete symlink %s\\n'", script)
        @test !occursin("echo \"", script)
        mktempdir() do d
            home = joinpath(d, "home")
            mkdir(home)
            nasty = joinpath(d, "a b'c\\d")
            mkdir(nasty)
            touch(joinpath(nasty, "f"))
            target = joinpath(d, "real")
            mkdir(target)
            touch(joinpath(target, "keep"))
            link = joinpath(d, "link name")
            symlink(target, link)
            via = joinpath(d, "via")
            symlink(d, via)
            nested = joinpath(via, "nested")
            mkdir(nested)
            touch(joinpath(nested, "gone"))
            for root in (nasty, nested)
                leaf = mkpath(joinpath(root, "ships", "20260101T000000Z-abcd"))
                write(joinpath(leaf, "run.toml"), DistSSHRun._ship_run_leaf_stamp_toml())
            end
            depot = joinpath(home, ".julia")
            mkdir(depot)
            touch(joinpath(depot, "packages"))
            log = joinpath(d, "rm.log")
            fake = joinpath(d, "bin")
            mkdir(fake)
            real_rm = String(something(Sys.which("rm"), "/bin/rm"))
            write(
                joinpath(fake, "rm"),
                "#!/bin/sh\necho called >> $(repr(log))\nexec $(DistSSHRun.posix_quote(real_rm)) \"\$@\"\n"
            )
            chmod(joinpath(fake, "rm"), 0o755)
            path = fake * ":" * get(ENV, "PATH", "")
            function run_script(target_path)
                body = DistSSHRun._remote_delete_shell(target_path)
                return run(
                    ignorestatus(pipeline(`sh -c $body`; stdout = devnull, stderr = devnull));
                    wait = true
                )
            end
            withenv("HOME" => home, "PATH" => path) do
                rm(log; force = true)
                refused = run_script(link)
                @test refused.exitcode != 0
                @test islink(link)
                @test isfile(joinpath(target, "keep"))
                @test !isfile(log)
                rm(log; force = true)
                depot_refused = run_script(depot)
                @test depot_refused.exitcode != 0
                @test isdir(depot)
                @test !isfile(log)
                removed = run_script(nasty)
                @test removed.exitcode == 0
                @test !isdir(nasty)
                @test isfile(log)
                rm(log; force = true)
                followed = run_script(nested)
                @test followed.exitcode == 0
                @test !isdir(nested)
                @test islink(via)
                @test isfile(log)
            end
        end
    end

    @testset "delete and prune print a nasty path literally" begin
        # `$(...)`, backticks, a quote, and `~` must stay text. Nothing runs.
        # One path component: a slash inside the name would be another directory.
        leaf = "a'b~" * "\$(echo pwned; pwn)" * "`pwn`"
        mktempdir() do d
            home = joinpath(d, "home")
            mkdir(home)
            target = joinpath(d, "real")
            mkdir(target)
            link = joinpath(home, leaf)
            # Julia `symlink` expands `~` anywhere in the link path.
            run(Cmd(["ln", "-s", target, link]))
            fake = joinpath(d, "bin")
            mkdir(fake)
            log = joinpath(d, "ran.log")
            write(joinpath(fake, "pwn"), "#!/bin/sh\necho ran >> $(repr(log))\n")
            chmod(joinpath(fake, "pwn"), 0o755)
            path = fake * ":" * get(ENV, "PATH", "")
            function run_body(body)
                err = IOBuffer()
                proc = run(
                    ignorestatus(pipeline(`sh -c $body`; stdout = devnull, stderr = err));
                    wait = true
                )
                return proc, String(take!(err))
            end
            withenv("HOME" => home, "PATH" => path) do
                rm(log; force = true)
                delete_body = DistSSHRun._remote_delete_shell("~/" * leaf)
                @test occursin("printf 'refusing to delete symlink %s\\n'", delete_body)
                @test !occursin("echo \"", delete_body)
                proc, err = run_body(delete_body)
                @test proc.exitcode != 0
                @test occursin("refusing to delete symlink " * joinpath(home, leaf), err)
                @test occursin(leaf, err)
                @test islink(link)
                @test !isfile(log)
                rm(log; force = true)
                abs_link = joinpath(d, leaf)
                run(Cmd(["ln", "-s", target, abs_link]))
                proc, err = run_body(DistSSHRun._remote_delete_shell(abs_link))
                @test proc.exitcode != 0
                @test occursin("refusing to delete symlink " * abs_link, err)
                @test islink(abs_link)
                @test !isfile(log)
                rm(log; force = true)
                prune_body = DistSSHRun._prune_remote_shell("~/" * leaf)
                @test occursin("printf 'refusing to prune symlink %s\\n'", prune_body)
                @test !occursin("echo \"", prune_body)
                proc, err = run_body(prune_body)
                @test proc.exitcode != 0
                @test occursin("refusing to prune symlink " * joinpath(home, leaf), err)
                @test occursin(leaf, err)
                @test islink(link)
                @test !isfile(log)
            end
        end
    end

    @testset "worker scripts overwrite their own files under noclobber" begin
        # Oracle: the script as it is sent, run by each supported shell with
        # `noclobber` on (`-C`), does the same as with it off. Not covered: ssh itself.
        shells = [["sh"], ["bash"], ["dash"], ["zsh", "-f"]]
        filter!(s -> Sys.which(first(s)) !== nothing, shells)
        ship_id = "20260101T000000Z-abcd"
        if _test_skip_unless_ssh()
            for shell in shells, opts in (String[], ["-C"])
                function run_sent(script::AbstractString)
                    sent = withenv("DISTSSH_TEST" => nothing, "DISTSSH_TEST_SSH" => nothing) do
                        last(DistSSHRun._host_sync_remote_shell_cmd("host.test", String(script)).exec)
                    end
                    err = IOBuffer()
                    cmd = Cmd(vcat(shell, opts, ["-c", sent]))
                    proc = run(ignorestatus(pipeline(cmd; stdout = devnull, stderr = err)); wait = true)
                    return proc.exitcode, String(take!(err))
                end
                @testset "$(join(vcat(shell, opts), ' '))" begin
                    _with_tempdir() do d
                        existing = joinpath(d, "existing")
                        write(existing, "old\n")
                        q = DistSSHRun.posix_quote(existing)
                        @test run_sent("echo new > $q") == (0, "")
                        @test read(existing, String) == "new\n"

                        root = joinpath(d, "app")
                        leaf = joinpath(root, "ships", ship_id)
                        mkpath(leaf)
                        @test run_sent(DistSSHRun._remote_ship_leaf_stamp_sh(leaf)) == (0, "")
                        complete = DistSSHRun._remote_ship_leaf_complete_sh(leaf, "a"^40)
                        @test run_sent(complete) == (0, "")
                        @test occursin("complete = true", read(joinpath(leaf, "run.toml"), String))

                        slot = joinpath(d, "slot")
                        mkpath(slot)
                        hold = DistSSHRun.output_lock_hold_shell(DistSSHRun.posix_quote(slot))
                        @test run_sent(DistSSHRun._output_lock_hold_shell_helpers() * hold) == (0, "")
                        @test isfile(joinpath(slot, ".distssh.lock"))

                        old = joinpath(root, ".distssh", "go", "job_20200101T000000Z_exp1")
                        other = joinpath(root, ".distssh", "go", "job_20200101T000000Z_exp2")
                        mkpath(old)
                        mkpath(other)
                        @test run_sent(DistSSHRun._prune_remote_shell(root; id = "exp1")) == (0, "")
                        @test !ispath(old)
                        @test isdir(other)

                        @test run_sent(DistSSHRun._remote_delete_shell(root)) == (0, "")
                        @test !ispath(root)
                    end
                end
            end
        end
    end
end
