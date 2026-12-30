using Test
using Pkg

@testset "setup checks" begin
    DistSSHRun.print_juliaup_align_fix!("user@host"; kind = :missing, channel = "1.12")
    DistSSHRun.print_juliaup_align_fix!("user@host"; kind = :mismatch, channel = "1.12")
    @test DistSSHRun.print_juliaup_parent_patch_note!(
        v"1.12.9"; local_version = v"1.12.6", channel = "1.12"
    )
    @test !DistSSHRun.print_juliaup_parent_patch_note!(
        v"1.12.6"; local_version = v"1.12.6", channel = "1.12"
    )
    tip_out, _ = with_kit_verbosity(:verbose) do
        _capture_stdio() do _, _
            DistSSHRun.print_juliaup_parent_patch_note!(
                v"1.12.9"; local_version = v"1.12.6", channel = "1.12"
            )
        end
    end
    @test occursin("up update 1.12 parent", tip_out)
    @test occursin("up default 1.12 parent", tip_out)
    @test !DistSSHRun.print_juliaup_parent_patch_note!(
        v"1.14.0-alpha1"; local_version = v"1.14.0-alpha1", channel = "1.14.0-alpha1"
    )
    @test !DistSSHRun.print_juliaup_parent_patch_note!(
        v"1.13.2"; local_version = v"1.13.2+0.aarch64", channel = "1.13"
    )
    pinned_out, _ = with_kit_verbosity(:verbose) do
        _capture_stdio() do _, _
            @test DistSSHRun.print_juliaup_parent_patch_note!(
                v"1.14.0"; local_version = v"1.14.0-alpha1", channel = "1.14.0-alpha1"
            )
        end
    end
    @test occursin("may not be installed", pinned_out)
    @test occursin("juliaup add 1.14.0-alpha1", pinned_out)
    @test !occursin("behind", pinned_out)
    @test !occursin("up update", pinned_out)
    nightly_out, _ = with_kit_verbosity(:verbose) do
        _capture_stdio() do _, _
            @test DistSSHRun.print_juliaup_parent_patch_note!(
                v"1.14.0-DEV.2000"; local_version = v"1.14.0-DEV.1000", channel = "1.14-nightly"
            )
        end
    end
    @test occursin("behind", nightly_out)
    @test occursin("up update 1.14-nightly parent", nightly_out)
    pre_warnings = DistSSHRun.SetupWarning[]
    pre_out, pre_ok = with_kit_verbosity(:verbose) do
        _capture_stdio() do _, _
            DistSSHRun._report_remote_julia!(
                "worker",
                "/usr/bin/julia",
                (found = true, version = v"1.14.0-alpha1", mismatch_kind = :prerelease),
                false,
                pre_warnings
            )
        end
    end
    @test !pre_ok
    @test occursin("prerelease", pre_out)
    @test occursin("✗", pre_out)
    @test isempty(pre_warnings)
    pre_ignored = DistSSHRun.SetupWarning[]
    pre_warn, pre_warn_ok = with_kit_verbosity(:verbose) do
        _capture_stdio() do _, _
            DistSSHRun._report_remote_julia!(
                "worker",
                "/usr/bin/julia",
                (found = true, version = v"1.14.0-alpha1", mismatch_kind = :prerelease),
                true,
                pre_ignored
            )
        end
    end
    @test pre_warn_ok
    @test occursin("prerelease", pre_warn)
    @test occursin("--ignore-julia-version", pre_warn)
    @test !occursin("✗", pre_warn)
    @test length(pre_ignored) == 1
    @test pre_ignored[1].kind === :julia_prerelease
    @test pre_ignored[1].host == "worker"
    patch_warnings = DistSSHRun.SetupWarning[]
    patch_out, patch_ok = with_kit_verbosity(:verbose) do
        _capture_stdio() do _, _
            DistSSHRun._report_remote_julia!(
                "worker",
                "/usr/bin/julia",
                (found = true, version = v"1.13.2", mismatch_kind = :patch),
                false,
                patch_warnings
            )
        end
    end
    @test !patch_ok
    @test occursin("patch", patch_out)
    @test occursin("✗", patch_out)
    @test isempty(patch_warnings)
    patch_ignored = DistSSHRun.SetupWarning[]
    patch_warn, patch_warn_ok = with_kit_verbosity(:verbose) do
        _capture_stdio() do _, _
            DistSSHRun._report_remote_julia!(
                "worker",
                "/usr/bin/julia",
                (found = true, version = v"1.13.2", mismatch_kind = :patch),
                true,
                patch_ignored
            )
        end
    end
    @test patch_warn_ok
    @test occursin("patch", patch_warn)
    @test occursin("--ignore-julia-version", patch_warn)
    @test length(patch_ignored) == 1
    @test patch_ignored[1].kind === :julia_patch
    @test patch_ignored[1].host == "worker"
    @test DistSSHRun.julia_version_mismatch_kind(v"1.13.3", v"1.13.0") == :patch
    pair_out, pair_ok = with_kit_verbosity(:verbose) do
        _capture_stdio() do _, _
            DistSSHRun._report_remote_julia!(
                "worker",
                "/usr/bin/julia",
                (found = true, version = v"1.13.0", mismatch_kind = :patch),
                false;
                local_version = v"1.13.3"
            )
        end
    end
    @test !pair_ok
    @test occursin("local 1.13.3", pair_out)
    @test occursin("1.13.0", pair_out)
    id_lines = DistSSHRun.identity_mismatches(
        Dict("version" => "1.13.3", "commit" => "parent-commit"),
        Dict("version" => "1.13.0", "commit" => "worker-commit")
    )
    @test any(line -> occursin("parent=1.13.3", line) && occursin("worker=1.13.0", line), id_lines)
    @test any(line -> occursin("commit", line) && occursin("parent-commit", line), id_lines)
    build_out, build_ok = with_kit_verbosity(:verbose) do
        _capture_stdio() do _, _
            DistSSHRun._report_remote_julia!(
                "worker",
                "/usr/bin/julia",
                (found = true, version = v"1.13.3+0.aarch64.apple.darwin14", mismatch_kind = :none),
                false
            )
        end
    end
    @test build_ok
    @test !occursin("✗", build_out)
    _, minor_fail = with_kit_verbosity(:verbose) do
        _capture_stdio() do _, _
            DistSSHRun._report_remote_julia!(
                "worker",
                "/usr/bin/julia",
                (found = true, version = v"1.12.0", mismatch_kind = :minor),
                false
            )
        end
    end
    @test !minor_fail
    mktempdir() do d
        fake = _write_aligned_fake_juliaup(d)
        withenv("DISTSSH_TEST" => "1", "DISTSSH_TEST_LOCAL_JULIAUP" => fake.ju) do
            out, _ = with_kit_verbosity(:progress) do
                _capture_stdio() do _, _
                    DistSSHRun.juliaup_align_remotes(["parent"]; confirm = false)
                end
            end
            @test !occursin("already on", out)
            @test occursin(fake.ch, out)
            logged = read(fake.log, String)
            @test count(==("update $(fake.ch)"), split(logged, '\n'; keepempty = false)) == 1
        end
    end

    @test begin
        t = withenv("PATH" => "/nonexistent-distsshkit-path") do
            redirect_stdout(devnull) do
                redirect_stderr(devnull) do
                    DistSSHRun._report_local_host_tools!()
                end
            end
        end
        !t.ssh && !t.git
    end

    expr = DistSSHRun._project_deps_probe_expr(Tuple{String, String, String}[])
    @test occursin("locate_package", expr)
    @test occursin("not instantiated", expr)
    @test occursin("missing path", expr)
    @test occursin("JuliaProject.toml", expr)

    _with_tempdir() do dir
        @test DistSSHRun.probe_project_deps(dir) == "Project.toml not found"
        write(joinpath(dir, "Project.toml"), "[deps]\n")
        probed = DistSSHRun.probe_project_deps(dir)
        @test probed !== nothing
        @test occursin("No Manifest for ", probed)
        @test occursin("Pkg.resolve()", probed)
        @test !occursin("--help", probed)
    end

    _with_tempdir() do dir
        write(joinpath(dir, "Project.toml"), "[deps]\n")
        Pkg.activate(dir) do
            Pkg.instantiate(; io = devnull)
        end
        @test DistSSHRun.probe_project_deps(dir) === nothing
    end

    @testset "path dependency probe" begin
        _with_tempdir() do parent
            root = joinpath(parent, "App")
            mkpath(root)
            bar = joinpath(parent, "Bar")
            write(
                joinpath(root, "Project.toml"),
                "[deps]\nBar = \"11111111-1111-1111-1111-111111111111\"\n",
            )
            write(
                joinpath(root, "Manifest.toml"),
                """
                manifest_format = "2.0"

                [deps.Bar]
                uuid = "11111111-1111-1111-1111-111111111111"
                path = "../Bar"
                """,
            )
            probed = DistSSHRun.probe_project_deps(root)
            @test probed !== nothing
            @test occursin("missing ../Bar", probed)
            @test occursin("expected at", probed)
            @test !occursin("setup instantiate", probed)
            specs = DistSSHRun._manifest_path_probe_specs(root)
            @test any(s -> s[2] == "../Bar", specs)
            mkpath(bar)
            write(joinpath(bar, "Project.toml"), "name = \"Bar\"\nuuid = \"11111111-1111-1111-1111-111111111111\"\n")
            after = DistSSHRun.probe_project_deps(root)
            @test after === nothing || !occursin("missing ../Bar", String(after))
        end
        _with_tempdir() do parent
            root = joinpath(parent, "App")
            mkpath(root)
            foo = joinpath(parent, "vendor", "Foo")
            bench = joinpath(parent, "vendor", "BenchOnly")
            mkpath(foo)
            mkpath(bench)
            write(joinpath(foo, "Project.toml"), "name = \"Foo\"\nuuid = \"55555555-5555-5555-5555-555555555555\"\n")
            write(joinpath(bench, "Project.toml"), "name = \"BenchOnly\"\nuuid = \"66666666-6666-6666-6666-666666666666\"\n")
            write(
                joinpath(root, "Project.toml"),
                "[deps]\nFoo = \"55555555-5555-5555-5555-555555555555\"\n",
            )
            write(
                joinpath(root, "Manifest.toml"),
                """
                manifest_format = "2.0"

                [deps.Foo]
                uuid = "55555555-5555-5555-5555-555555555555"
                path = "vendor/Foo"
                """,
            )
            write(
                joinpath(foo, "Manifest.toml"),
                """
                manifest_format = "2.0"

                [deps.BenchOnly]
                uuid = "66666666-6666-6666-6666-666666666666"
                path = "../BenchOnly"
                """,
            )
            specs = DistSSHRun._manifest_path_probe_specs(root)
            @test any(s -> s[1] == "Foo" && s[2] == "vendor/Foo", specs)
            @test !any(s -> s[1] == "BenchOnly", specs)
            @test !any(s -> s[2] == "../BenchOnly", specs)
        end
        _with_tempdir() do root
            mkpath(joinpath(root, "pkg"))
            write(
                joinpath(root, "Project.toml"),
                """
                [workspace]
                projects = ["pkg"]

                [deps]
                """,
            )
            write(
                joinpath(root, "pkg", "Project.toml"),
                """
                [deps]
                Local = "22222222-2222-2222-2222-222222222222"

                [sources.Local]
                path = "../vendor/Local"
                """,
            )
            write(
                joinpath(root, "Manifest.toml"),
                """
                manifest_format = "2.0"

                [deps.Local]
                uuid = "22222222-2222-2222-2222-222222222222"
                path = "vendor/Local"
                """,
            )
            specs = DistSSHRun._manifest_path_probe_specs(joinpath(root, "pkg"))
            @test any(s -> s[2] == "../vendor/Local", specs)
            @test any(s -> s[2] == "vendor/Local", specs)
        end
        _with_tempdir() do dir
            write(
                joinpath(dir, "Project.toml"),
                """
                [deps]
                Abs = "33333333-3333-3333-3333-333333333333"

                [sources.Abs]
                path = "/opt/AbsDep"
                """,
            )
            write(
                joinpath(dir, "Manifest.toml"),
                """
                manifest_format = "2.0"

                [deps.Abs]
                uuid = "33333333-3333-3333-3333-333333333333"
                path = "/opt/AbsDep"
                """,
            )
            specs = DistSSHRun._manifest_path_probe_specs(dir)
            abs_spec = only(s for s in specs if s[1] == "Abs")
            @test abs_spec[3] == "/opt/AbsDep"
            home_probe = joinpath(dir, "tilde")
            mkpath(home_probe)
            write(
                joinpath(home_probe, "Project.toml"),
                """
                [deps]
                Home = "44444444-4444-4444-4444-444444444444"

                [sources.Home]
                path = "~/MissingDep"
                """,
            )
            write(
                joinpath(home_probe, "Manifest.toml"),
                """
                manifest_format = "2.0"

                [deps.Home]
                uuid = "44444444-4444-4444-4444-444444444444"
                path = "~/MissingDep"
                """,
            )
            home_specs = DistSSHRun._manifest_path_probe_specs(home_probe)
            home_spec = only(s for s in home_specs if s[1] == "Home")
            @test home_spec[3] == "~/MissingDep"
            @test home_spec[3] != expanduser("~/MissingDep")
        end
    end

    @testset "check_prerequisites git commit missing is a warning" begin
        _with_tempdir() do dir
            write(joinpath(dir, "Project.toml"), "[deps]\n")
            out, result = with_kit_verbosity(:verbose) do
                _capture_stdio() do _, _
                    DistSSHRun.check_prerequisites(
                        String[], "auto", "~/App.jl", dir
                    )
                end
            end
            @test occursin("Could not get local git commit", out)
            @test occursin("Skip hash check", out)
            @test !occursin("✗ Could not get local git commit", out)
            Sys.which("ssh") === nothing || @test result.ok
        end
    end

    @testset "check_prerequisites dirty tree" begin
        if _test_skip_unless_git()
            _with_tempdir() do dir
                write(joinpath(dir, "Project.toml"), "[deps]\n")
                run(pipeline(`git -C $dir init -q`; stdout = devnull, stderr = devnull))
                run(pipeline(`git -C $dir config user.email "test@example.com"`; stdout = devnull, stderr = devnull))
                run(pipeline(`git -C $dir config user.name "Test"`; stdout = devnull, stderr = devnull))
                run(pipeline(`git -C $dir add Project.toml`; stdout = devnull, stderr = devnull))
                run(pipeline(`git -C $dir -c commit.gpgsign=false commit -q -m init`; stdout = devnull, stderr = devnull))
                if Sys.which("ssh") !== nothing
                    _, result_clean = with_kit_verbosity(:verbose) do
                        _capture_stdio() do _, _
                            DistSSHRun.check_prerequisites(
                                String[], "auto", "~/App.jl", dir
                            )
                        end
                    end
                    @test isempty(result_clean.warnings)
                end
                write(joinpath(dir, "dirty.txt"), "x\n")

                out_warn, result_warn = with_kit_verbosity(:verbose) do
                    _capture_stdio() do _, _
                        DistSSHRun.check_prerequisites(
                            String[], "auto", "~/App.jl", dir
                        )
                    end
                end
                @test occursin("Git has uncommitted changes", out_warn)
                @test !occursin("✗ Git has uncommitted changes", out_warn)
                Sys.which("ssh") === nothing || @test result_warn.ok
                dirty = filter(w -> w.kind === :git_dirty, result_warn.warnings)
                @test length(dirty) == 1
                @test dirty[1].host == DistSSHRun.PARENT_HOST_NAME
                @test dirty[1].message == "Git has uncommitted changes"
            end
        end
    end

    @testset "resolve_pkg_env follows Base.active_manifest" begin
        _with_tempdir() do root
            lab = joinpath(root, "lab")
            member = joinpath(lab, "experiments", "run1")
            mkpath(member)
            write(
                joinpath(lab, "Project.toml"), """
                name = "Lab"
                [workspace]
                projects = ["experiments/run1"]
                """
            )
            _sync_test_project_manifest!(lab)
            write(
                joinpath(member, "Project.toml"), """
                name = "Run1"
                [deps]
                """
            )
            shipped = DistSSHRun.ensure_manifest_ships!(member)
            @test shipped.env_dir == DistSSHRun.canonical_local_path(lab)

            elsewhere = joinpath(root, "elsewhere")
            mkpath(elsewhere)
            outside_manifest = joinpath(root, "side", "Manifest.toml")
            mkpath(dirname(outside_manifest))
            write(outside_manifest, "# x\n")
            write(
                joinpath(elsewhere, "Project.toml"),
                "name = \"Out\"\nmanifest = \"$(outside_manifest)\"\n"
            )
            @test_throws ArgumentError DistSSHRun.ensure_manifest_ships!(elsewhere)
            side = joinpath(root, "sideapp")
            dep = joinpath(root, "shared", "Bar")
            mkpath(side)
            mkpath(dep)
            write(joinpath(dep, "Project.toml"), "name = \"Bar\"\n")
            write(
                joinpath(side, "Project.toml"),
                """
                name = "Side"
                [sources]
                Bar = {path = "../shared/Bar"}
                """
            )
            write(joinpath(side, "Manifest.toml"), "manifest_format = \"2.0\"\n")
            @test_throws ArgumentError DistSSHRun.ensure_manifest_ships!(side)
            DistSSHRun._set_active_selection!(
                DistSSHRun.SourceSelection(
                    :ship,
                    "20260101T000000Z-abcdef",
                    "/remote",
                    "/remote/runs/20260101T000000Z-abcdef/src/sideapp",
                    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                    String["child"]
                )
            )
            try
                @test DistSSHRun._require_manifest_for_instantiate!(side) === nothing
            finally
                DistSSHRun._clear_active_selection!()
            end

            if Sys.which("git") !== nothing
                ignored_ship = joinpath(root, "ignored_ship")
                mkpath(ignored_ship)
                write(joinpath(ignored_ship, "Project.toml"), "name = \"IgnoreShip\"\n")
                _sync_test_project_manifest!(ignored_ship)
                write(joinpath(ignored_ship, ".gitignore"), "Manifest.toml\n")
                run(pipeline(`git -C $ignored_ship init -q`; stdout = devnull, stderr = devnull))
                run(
                    pipeline(
                        `git -C $ignored_ship add Project.toml .gitignore`;
                        stdout = devnull,
                        stderr = devnull
                    )
                )
                run(
                    pipeline(
                        `git -C $ignored_ship -c user.email=t@example.com -c user.name=Test -c commit.gpgsign=false commit -q -m init`;
                        stdout = devnull,
                        stderr = devnull
                    )
                )
                DistSSHRun._set_active_selection!(
                    DistSSHRun.SourceSelection(
                        :ship,
                        "20260101T000001Z-abcdef",
                        "/remote",
                        "/remote/runs/20260101T000001Z-abcdef/src/ignored_ship",
                        "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                        String["child"]
                    )
                )
                try
                    # The ship carries the Manifest although `.gitignore` names it.
                    paths = DistSSHRun.DistSSHShip.pack_entry_paths(ignored_ship)
                    @test "Manifest.toml" in paths
                    @test DistSSHRun._require_manifest_for_instantiate!(ignored_ship) === nothing
                finally
                    DistSSHRun._clear_active_selection!()
                end
            end

            linked = joinpath(root, "linked")
            mkpath(linked)
            write(joinpath(linked, "Project.toml"), "name = \"Linked\"\n[deps]\n")
            write(joinpath(linked, "Manifest-real.toml"), "# in tree\n")
            symlink("Manifest-real.toml", joinpath(linked, "Manifest.toml"))
            linked_env = DistSSHRun.ensure_manifest_ships!(linked)
            @test linked_env.env_dir == DistSSHRun.canonical_local_path(linked)
            rm(joinpath(linked, "Manifest.toml"))
            symlink(outside_manifest, joinpath(linked, "Manifest.toml"))
            @test_throws ArgumentError DistSSHRun.ensure_manifest_ships!(linked)
        end
    end

    @testset "path sources must ship with the lock" begin
        _with_tempdir() do root
            job = joinpath(root, "job")
            foo = joinpath(job, "dev", "Foo")
            mkpath(foo)
            write(joinpath(foo, "Project.toml"), "name = \"Foo\"\n")
            write(
                joinpath(job, "Project.toml"),
                """
                name = "Job"
                [sources]
                Foo = {path = "dev/Foo"}
                Bar = {url = "https://example.invalid/Bar.jl.git"}
                """
            )
            write(joinpath(job, "Manifest.toml"), "manifest_format = \"2.0\"\n")
            shipped = DistSSHRun.ensure_manifest_ships!(job)
            @test shipped.env_dir == DistSSHRun.canonical_local_path(job)

            abs_foo = DistSSHRun.canonical_local_path(foo)
            write(
                joinpath(job, "Project.toml"),
                """
                name = "Job"
                [sources]
                Foo = {path = "$(abs_foo)"}
                """
            )
            @test_throws ArgumentError(
                "Source path $abs_foo for Foo is absolute. Workers resolve it on their own filesystem, so it would not be the staged tree."
            ) DistSSHRun.ensure_manifest_ships!(job)
            write(
                joinpath(job, "Project.toml"),
                """
                name = "Job"
                [sources]
                Foo = {path = "~/nope"}
                """
            )
            @test_throws ArgumentError(
                "Source path ~/nope for Foo is absolute. Workers resolve it on their own filesystem, so it would not be the staged tree."
            ) DistSSHRun.ensure_manifest_ships!(job)

            write(
                joinpath(job, "Project.toml"),
                """
                name = "Job"
                [sources]
                Foo = {path = "dev/Missing"}
                """
            )
            @test_throws ArgumentError("Source path $(DistSSHRun.canonical_local_path(joinpath(job, "dev", "Missing"))) for Foo does not exist. Workers would not see this path.") DistSSHRun.ensure_manifest_ships!(job)
            write(joinpath(job, "dev", "Missing"), "not a directory\n")
            @test_throws ArgumentError("Source path $(DistSSHRun.canonical_local_path(joinpath(job, "dev", "Missing"))) for Foo is not a directory. Workers would not see this path.") DistSSHRun.ensure_manifest_ships!(job)
            rm(joinpath(job, "dev", "Missing"))

            outside = joinpath(root, "ext", "Baz")
            mkpath(outside)
            write(joinpath(outside, "Project.toml"), "name = \"Baz\"\n")
            write(
                joinpath(job, "Project.toml"),
                """
                name = "Job"
                [sources]
                Baz = {path = "../ext/Baz"}
                """
            )
            @test_throws ArgumentError DistSSHRun.ensure_manifest_ships!(job)

            rm(joinpath(job, "Project.toml"))
            write(
                joinpath(job, "Project.toml"),
                """
                name = "Job"
                [sources]
                Baz = {path = "dev/Baz"}
                """
            )
            symlink(outside, joinpath(job, "dev", "Baz"))
            @test_throws ArgumentError DistSSHRun.ensure_manifest_ships!(job)

            lab = joinpath(root, "lab")
            member = joinpath(lab, "experiments", "run1")
            inner = joinpath(lab, "dev", "Foo")
            mkpath(member)
            mkpath(inner)
            write(joinpath(inner, "Project.toml"), "name = \"Foo\"\n")
            write(
                joinpath(lab, "Project.toml"),
                """
                name = "Lab"
                [workspace]
                projects = ["experiments/run1"]
                """
            )
            _sync_test_project_manifest!(lab)
            write(
                joinpath(member, "Project.toml"),
                """
                name = "Run1"
                [sources]
                Foo = {path = "../../dev/Foo"}
                """
            )
            @test DistSSHRun.ensure_manifest_ships!(member).env_dir ==
                DistSSHRun.canonical_local_path(lab)
            write(
                joinpath(member, "Project.toml"),
                """
                name = "Run1"
                [sources]
                Baz = {path = "../../../ext/Baz"}
                """
            )
            @test_throws ArgumentError DistSSHRun.ensure_manifest_ships!(member)
        end
    end

    @testset "path sources the review would have dropped" begin
        _with_tempdir() do base
            job = joinpath(base, "job")
            vendor = joinpath(job, "vendor", "Foo")
            link = joinpath(job, "dev", "Foo")
            mkpath(vendor)
            mkpath(dirname(link))
            write(joinpath(vendor, "Project.toml"), "name = \"Foo\"\n")
            write(
                joinpath(job, "Project.toml"),
                """
                name = "Job"
                [sources]
                Foo = {path = "dev/Foo"}
                """
            )
            write(joinpath(job, "Manifest.toml"), "manifest_format = \"2.0\"\n")
            symlink(joinpath("..", "vendor", "Foo"), link)
            @test DistSSHRun.ensure_manifest_ships!(job).env_dir ==
                DistSSHRun.canonical_local_path(job)
            rm(link)
            abs_vendor = DistSSHRun.canonical_local_path(vendor)
            symlink(abs_vendor, link)
            link_loc = DistSSHRun.canonical_local_path(link)
            @test_throws ArgumentError(
                "Source path $link_loc for Foo is a symlink to $abs_vendor. Ship keeps that absolute target, so workers would not see the staged tree."
            ) DistSSHRun.ensure_manifest_ships!(job)
            rm(link)
            symlink("~/nope", link)
            @test_throws ArgumentError(
                "Source path $link_loc for Foo is a symlink to ~/nope. Ship keeps that absolute target, so workers would not see the staged tree."
            ) DistSSHRun.ensure_manifest_ships!(job)
        end
    end

    @testset "go cwd is the member project" begin
        member = "~/lab/experiments/run1"
        inner = DistSSHRun._go_remote_slot_shell_inner(
            member,
            "slot",
            "job.jl",
            String[],
            "julia",
            1
        )
        @test occursin("experiments/run1", inner)
        @test occursin("--project=.", inner)
        @test !occursin("--project=experiments", inner)
    end

    @testset "manifest and path-source files must be the bytes that ship" begin
        if _test_skip_unless_git()
            _with_tempdir() do tmp
                write(joinpath(tmp, "Project.toml"), "name = \"App\"\n")
                _sync_test_project_manifest!(tmp)
                write(joinpath(tmp, ".gitignore"), "Manifest.toml\n")
                run(pipeline(`git -C $tmp init -q`; stdout = devnull, stderr = devnull))
                run(pipeline(`git -C $tmp config user.email "test@example.com"`; stdout = devnull, stderr = devnull))
                run(pipeline(`git -C $tmp config user.name "Test"`; stdout = devnull, stderr = devnull))
                run(pipeline(`git -C $tmp add Project.toml .gitignore`; stdout = devnull, stderr = devnull))
                run(pipeline(`git -C $tmp -c commit.gpgsign=false commit -q -m init`; stdout = devnull, stderr = devnull))
                rsync_err = try
                    DistSSHRun.ensure_manifest_ships!(tmp)
                    nothing
                catch e
                    e
                end
                @test rsync_err isa ArgumentError
                @test occursin("not in the send list", rsync_err.msg)
                @test !occursin("will be an error", rsync_err.msg)

                rm(joinpath(tmp, ".gitignore"))
                run(pipeline(`git -C $tmp add -A`; stdout = devnull, stderr = devnull))
                run(pipeline(`git -C $tmp -c commit.gpgsign=false commit -q -m track`; stdout = devnull, stderr = devnull))

                foo = joinpath(tmp, "vendor", "Foo")
                mkpath(joinpath(foo, "lib"))
                mkpath(joinpath(foo, "docs", "build"))
                write(joinpath(foo, "Project.toml"), "name = \"Foo\"\n")
                write(joinpath(foo, "docs", "build", "index.html"), "<p></p>\n")
                write(joinpath(foo, "Manifest.toml"), "# dep lock\n")
                write(
                    joinpath(tmp, "Project.toml"), """
                    name = "App"
                    [sources]
                    Foo = {path = "vendor/Foo"}
                    """
                )
                write(joinpath(tmp, ".gitignore"), "lib/\ndocs/build/\nvendor/**/Manifest.toml\n")
                run(pipeline(`git -C $tmp add -A`; stdout = devnull, stderr = devnull))
                run(pipeline(`git -C $tmp -c commit.gpgsign=false commit -q -m foo`; stdout = devnull, stderr = devnull))
                write(joinpath(foo, "lib", "x.jl"), "x = 1\n")
                listed = DistSSHRun._git_send_list(tmp, DistSSHRun.resolve_pkg_env(tmp))
                @test "vendor/Foo/lib/x.jl" in listed
                @test DistSSHRun.ensure_manifest_ships!(tmp).env_dir == DistSSHRun.canonical_local_path(tmp)
            end
        end
    end

    @testset "SetupWarning is public and SyncResult keeps its constructors" begin
        @test Base.ispublic(DistSSHRun, :SetupWarning)
        @test !Base.isexported(DistSSHRun, :SetupWarning)
        positional = DistSSHRun.SyncResult(true, DistSSHRun.HostResult[], false)
        four = DistSSHRun.SyncResult(true, DistSSHRun.HostResult[], false, DistSSHRun.SetupWarning[])
        keyword = DistSSHRun.SyncResult(false, DistSSHRun.HostResult[]; ok = true)
        @test isempty(positional.warnings)
        @test isempty(four.warnings)
        @test isempty(keyword.warnings)
        @test positional.ok
        @test four.ok
        @test keyword.ok
        @test getfield(positional, 1) === true
        @test getfield(positional, 2) isa Vector{DistSSHRun.HostResult}
        @test getfield(positional, 3) === false
        @test getfield(positional, 4) isa Vector{DistSSHRun.SetupWarning}
        @test DistSSHRun.result_content_tree_hash(positional) === nothing
        @test DistSSHRun.result_ship_id(positional) === nothing
        @test DistSSHRun.result_content_tree_hash(keyword) === nothing
        @test DistSSHRun.result_ship_id(keyword) === nothing
        shipped = DistSSHRun.SyncResult(
            false, DistSSHRun.HostResult[];
            ok = true,
            content_tree_hash = "abc",
            ship_id = "20260101T000000Z-abcdef"
        )
        @test DistSSHRun.result_content_tree_hash(shipped) == "abc"
        @test DistSSHRun.result_ship_id(shipped) == "20260101T000000Z-abcdef"
        blank = DistSSHRun.SyncResult(
            false, DistSSHRun.HostResult[];
            ok = true,
            content_tree_hash = "",
            ship_id = ""
        )
        @test DistSSHRun.result_content_tree_hash(blank) === nothing
        @test DistSSHRun.result_ship_id(blank) === nothing
    end
end
