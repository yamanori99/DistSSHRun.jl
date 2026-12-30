using Test
using Distributed
using TOML

@testset "run layout" begin
    id = DistSSHRun.allocate_remote_ship_id()
    @test occursin(DistSSHRun._SHIP_ID_PATTERN, id)
    @test DistSSHRun.validate_ship_id(id) == id
    @test_throws ArgumentError DistSSHRun.validate_ship_id("not-a-run-id")
    @test DistSSHRun.remote_ship_src("~/jobs/app", id) ==
        joinpath("~/jobs/app", "ships", id, "src")
    @test DistSSHRun.validate_expanded_remote_root("/tmp/jobs", "/home/u") == "/tmp/jobs"
    @test_throws ArgumentError DistSSHRun.validate_expanded_remote_root("/", "/home/u")
    @test_throws ArgumentError DistSSHRun.validate_expanded_remote_root("/home/u", "/home/u")
end

@testset "ship-tree refuses a dangerous deploy root before it packs" begin
    _with_tempdir() do proj
        # Not a project: packing it would give another error.
        for root in ("~", "/", "/var", "/home/u/../app")
            want = try
                DistSSHRun._checked_remote_dest(root)
                nothing
            catch e
                sprint(showerror, e)
            end
            @test want isa String
            @test_throws want DistSSHRun.ship_tree!(proj, ["host1"], root)
            session = DistSSHRun.DistSSHSession(project = proj, workers = ["host1"], remote = root, quiet = true)
            @test_throws want DistSSHRun.sync!(session; mode = :ship_tree)
        end
    end
end

@testset "ship-tree refuses a repeated host" begin
    err = try
        DistSSHRun.ship_tree!("/tmp", ["h", "h"], "/remote/app")
        nothing
    catch e
        e
    end
    @test err isa ArgumentError
    @test occursin("hosts must be unique", sprint(showerror, err))
end

@testset "remote run leaf stamp is DistSSHRun-owned" begin
    stamp = DistSSHRun._ship_run_leaf_stamp_toml()
    @test !occursin("schema = ", stamp)
    @test occursin("kind = \"ship\"", stamp)
    @test occursin("writer = \"DistSSHRun ", stamp)
    @test !occursin("complete = true", stamp)
    raw = TOML.parse(stamp)
    @test DistSSHRun._kit_run_toml_owned(raw)
    complete = DistSSHRun._ship_run_leaf_complete_toml(
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    )
    @test occursin("complete = true", complete)
    @test !occursin("project_rel", complete)
    nested = DistSSHRun._ship_run_leaf_complete_toml(
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        project_rel = "app"
    )
    @test occursin("project_rel = \"app\"", nested)
    @test DistSSHRun._ship_run_project_logical(
        "/srv/app", "20260101T000000Z-abcdef", "app"
    ) == "/srv/app/ships/20260101T000000Z-abcdef/src/app"
    @test_throws ArgumentError DistSSHRun._ship_run_leaf_complete_toml(
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        project_rel = "/app"
    )
    @test DistSSHRun._kit_run_toml_owned(TOML.parse(complete))
    @test !DistSSHRun._kit_run_toml_owned(
        Dict("writer" => "Other 1.0", "kind" => "ship")
    )
    @test !DistSSHRun._kit_run_toml_owned(
        Dict("writer" => "DistSSHRun 1.0", "kind" => "other")
    )
    sh = DistSSHRun._remote_ship_leaf_stamp_sh("/work/app/ships/20260101T000000Z-abcd")
    @test occursin("/work/app/ships/20260101T000000Z-abcd/run.toml", sh)
    @test occursin("kind = \"ship\"", sh)
    csh = DistSSHRun._remote_ship_leaf_complete_sh(
        "/work/app/ships/20260101T000000Z-abcd",
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    )
    @test occursin("complete = true", csh)
end

@testset "remote run leaf still validates an existing root" begin
    sh = DistSSHRun._remote_ship_leaf_script("/work/app", "20260101T000000Z-abcd")
    @test occursin("remote_root does not exist", sh)
    @test occursin("ls -ldL", sh)
    @test occursin("could not read remote_root mode", sh)
    @test occursin("stat -L -c", sh)
    @test occursin("group or world writable", sh)
    @test occursin("owner", sh)
    @test occursin("mkdir '/work/app/ships' || [ -d '/work/app/ships' ]", sh)
    @test !occursin("mkdir -p", sh)
    @test occursin("/work/app/ships/20260101T000000Z-abcd/src", sh)
    @test occursin("/work/app/ships/20260101T000000Z-abcd/out", sh)
    @test occursin("refusing symlinked out dir", sh)
    @test occursin("could not inspect out dir", sh)
    @test occursin("out dir is not empty", sh)
    @test occursin("mkdir '/work/app/ships/20260101T000000Z-abcd/out'", sh)
    parent = mktempdir()
    try
        root = joinpath(parent, "app")
        mkpath(root)
        chmod(root, 0o755)
        script = DistSSHRun._remote_ship_leaf_script(root, "20260101T000000Z-abcd")
        run(`sh -c $("umask 022\n" * script)`)
        leaf = joinpath(root, "ships", "20260101T000000Z-abcd")
        @test filemode(leaf) & 0o777 == 0o700
        dest = joinpath(root, "dest")
        run(`sh -c $("umask 022\n" * DistSSHRun.DistSSHShip._prepare_dest_script(dest))`)
        @test filemode(dest) & 0o777 == 0o700
        out = joinpath(leaf, "out")
        @test isdir(out)
        @test isempty(readdir(out))
    finally
        rm(parent; force = true, recursive = true)
    end
end

@testset "ship ensure creates safe remote roots" begin
    abs_sh = DistSSHRun._remote_root_create_script("/tmp/jobs/app"; report = true)
    @test occursin("__DSR_ENSURE_REMOTE_ROOT__", abs_sh)
    @test occursin("CREATED", abs_sh)
    @test occursin("EXISTED", abs_sh)
    @test occursin("mkdir -m 700 ", abs_sh)
    @test !occursin("mkdir -p", abs_sh)
    home = mktempdir()
    try
        root = joinpath(home, "Parent", "Repo")
        under = DistSSHRun._remote_root_ensure_under_home_script(root, home)
        @test occursin("__DSR_ENSURE_REMOTE_ROOT__", under)
        @test occursin("remote_root is not under home", under)
        out = read(`sh -c $under`, String)
        @test isdir(root)
        @test (filemode(root) & 0o022) == 0
        @test occursin("CREATED", out)
        again = read(`sh -c $under`, String)
        @test occursin("EXISTED", again)
        @test (filemode(root) & 0o022) == 0
        missing_parent = joinpath(home, "nope", "leaf")
        abs_missing = DistSSHRun._remote_root_create_script(missing_parent; report = true)
        bad = run(pipeline(`sh -c $abs_missing`; stdout = devnull, stderr = devnull); wait = false)
        wait(bad)
        @test bad.exitcode == 2
        @test !isdir(missing_parent)
        parent = joinpath(home, "absparent")
        mkpath(parent)
        leaf = joinpath(parent, "leaf")
        abs_ok = DistSSHRun._remote_root_create_script(leaf; report = true)
        @test occursin("CREATED", read(`sh -c $abs_ok`, String))
        @test isdir(leaf)
        @test (filemode(leaf) & 0o022) == 0
        chmod(leaf, 0o755)
        @test occursin("EXISTED", read(`sh -c $abs_ok`, String))
        @test (filemode(leaf) & 0o777) == 0o755
        chmod(leaf, 0o775)
        loose = run(pipeline(`sh -c $abs_ok`; stdout = devnull, stderr = devnull); wait = false)
        wait(loose)
        @test loose.exitcode == 2
        chmod(leaf, 0o755)
        file_path = joinpath(parent, "fileleaf")
        write(file_path, "x")
        file_sh = DistSSHRun._remote_root_create_script(file_path; report = true)
        file_bad = run(pipeline(`sh -c $file_sh`; stdout = devnull, stderr = devnull); wait = false)
        wait(file_bad)
        @test file_bad.exitcode == 2
        if !Sys.iswindows()
            link_parent = joinpath(home, "linkparent")
            mkpath(link_parent)
            real_leaf = joinpath(link_parent, "real")
            mkpath(real_leaf)
            link_leaf = joinpath(link_parent, "link")
            symlink(real_leaf, link_leaf)
            link_sh = DistSSHRun._remote_root_create_script(link_leaf; report = true)
            link_bad = run(pipeline(`sh -c $link_sh`; stdout = devnull, stderr = devnull); wait = false)
            wait(link_bad)
            @test link_bad.exitcode == 2
            trav = DistSSHRun._remote_root_ensure_under_home_script(
                home * "/a/../b", home
            )
            trav_bad = run(pipeline(`sh -c $trav`; stdout = devnull, stderr = devnull); wait = false)
            wait(trav_bad)
            @test trav_bad.exitcode != 0
        end
        @test_throws ArgumentError DistSSHRun._remote_root_ensure_under_home_script("/", home)
        @test_throws ArgumentError DistSSHRun._remote_root_ensure_under_home_script(home, home)
        @test_throws ArgumentError DistSSHRun._remote_root_ensure_under_home_script(
            joinpath("/other", "x"), home
        )
        # Concurrent ensure of the same absolute leaf.
        race_parent = joinpath(home, "race")
        mkpath(race_parent)
        race_leaf = joinpath(race_parent, "app")
        race_sh = DistSSHRun._remote_root_create_script(race_leaf; report = true)
        results = Vector{Int}(undef, 8)
        @sync for i in 1:8
            @async begin
                p = run(pipeline(`sh -c $race_sh`; stdout = devnull, stderr = devnull); wait = false)
                wait(p)
                results[i] = p.exitcode
            end
        end
        @test all(iszero, results)
        @test isdir(race_leaf)
        @test (filemode(race_leaf) & 0o022) == 0
    finally
        rm(home; force = true, recursive = true)
    end
end

@testset "tilde ensure remaps a logical home onto a physical home" begin
    logical = "/Users/dev"
    physical = "/var/home/dev"
    @test DistSSHRun._rehome_logical_under_physical_home(
        "/Users/dev/Parent/Repo", logical, physical
    ) == "/var/home/dev/Parent/Repo"
    @test DistSSHRun._rehome_logical_under_physical_home(
        "/var/home/dev/Parent/Repo", logical, physical
    ) == "/var/home/dev/Parent/Repo"
    @test DistSSHRun._rehome_logical_under_physical_home(
        "/Users/dev/Parent/Repo", logical, logical
    ) == "/Users/dev/Parent/Repo"
    @test_throws ArgumentError DistSSHRun._rehome_logical_under_physical_home(
        "/Users/dev", logical, physical
    )
    @test_throws ArgumentError DistSSHRun._rehome_logical_under_physical_home(
        "/tmp/other", logical, physical
    )
    if !Sys.iswindows()
        _with_tempdir() do base
            physical_home = joinpath(base, "physical")
            logical_home = joinpath(base, "logical")
            mkpath(physical_home)
            symlink(physical_home, logical_home)
            logical_root = joinpath(logical_home, "Parent", "Repo")
            physical_root = DistSSHRun._rehome_logical_under_physical_home(
                logical_root, logical_home, physical_home
            )
            @test physical_root == joinpath(physical_home, "Parent", "Repo")
            under = DistSSHRun._remote_root_ensure_under_home_script(
                physical_root, physical_home
            )
            @test occursin("CREATED", read(`sh -c $under`, String))
            @test isdir(physical_root)
            @test (filemode(physical_root) & 0o022) == 0
            # Without remapping, a logical expansion fails the under-home check.
            @test_throws ArgumentError DistSSHRun._remote_root_ensure_under_home_script(
                logical_root, physical_home
            )
        end
        _with_tempdir() do state_dir
            withenv(
                merge(
                    _fake_setup_remote_env(state_dir),
                    Dict(
                        "DISTSSH_TEST_REMOTE_HOME" => "/var/home/dev",
                        "DISTSSH_TEST_REMOTE_HOME_LOGICAL" => "/Users/dev",
                        "DISTSSH_TEST_REMOTE_EXPAND" => "/Users/dev/Parent/Repo"
                    )
                )...
            ) do
                ensured = DistSSHRun._ensure_ship_remote_root!(
                    "host1", "~/Parent/Repo"
                )
                @test ensured.abs_root == "/var/home/dev/Parent/Repo"
                @test ensured.created
                @test isdir(joinpath(state_dir, "host1", "tree"))
            end
        end
    end
end

@testset "setup --remote-root creates only that directory" begin
    @test_throws ArgumentError DistSSHRun.explicit_remote_root_path("~/jobs/app")
    @test_throws ArgumentError DistSSHRun.explicit_remote_root_path("jobs/app")
    @test_throws ArgumentError DistSSHRun.explicit_remote_root_path("/")
    @test_throws ArgumentError DistSSHRun.explicit_remote_root_path("/tmp/app\n")
    @test_throws ArgumentError DistSSHRun.explicit_remote_root_path("/tmp/app\n ")
    @test DistSSHRun.explicit_remote_root_path("/tmp/jobs/app/") == "/tmp/jobs/app"
    sh = DistSSHRun._remote_root_create_script("/tmp/jobs/app")
    @test occursin("mkdir -m 700 ", sh)
    @test occursin("chmod go-w ", sh)
    @test !occursin("mkdir -p", sh)
    @test occursin("remote_root parent does not exist", sh)
    @test occursin("remote_root is a symlink", sh)
    @test occursin("group or world writable", sh)
    @test !occursin("runs", sh)
    @test !occursin(".distssh", sh)
    session = DistSSHRun.DistSSHSession(; workers = ["host.test"])
    err = try
        _capture_stdio() do _, _
            DistSSHRun.setup!(session, :remote_root)
        end
        nothing
    catch e
        e
    end
    @test err isa ArgumentError
    @test occursin("absolute path", sprint(showerror, err))
    parent = mktempdir()
    root = joinpath(parent, "app")
    try
        script = "umask 022\n" * DistSSHRun._remote_root_create_script(root)
        run(`sh -c $script`)
        @test isdir(root)
        @test (filemode(root) & 0o022) == 0
        loose = joinpath(parent, "loose")
        loose_script = "umask 002\n" * DistSSHRun._remote_root_create_script(loose)
        run(`sh -c $loose_script`)
        @test isdir(loose)
        @test (filemode(loose) & 0o022) == 0
        @test !isdir(joinpath(root, "runs"))
        chmod(root, 0o775)
        bad = run(pipeline(`sh -c $script`; stdout = devnull, stderr = devnull); wait = false)
        wait(bad)
        @test bad.exitcode == 2
        chmod(root, 0o755)
        run(`sh -c $script`)
        @test isdir(root)
        missing = joinpath(parent, "nope", "app")
        miss = DistSSHRun._remote_root_create_script(missing)
        miss_proc = run(pipeline(`sh -c $miss`; stdout = devnull, stderr = devnull); wait = false)
        wait(miss_proc)
        @test miss_proc.exitcode == 2
        @test !isdir(joinpath(parent, "nope"))
        file = joinpath(parent, "file")
        write(file, "x")
        file_script = DistSSHRun._remote_root_create_script(file)
        file_proc = run(pipeline(`sh -c $file_script`; stdout = devnull, stderr = devnull); wait = false)
        wait(file_proc)
        @test file_proc.exitcode == 2
        link = joinpath(parent, "link")
        symlink(root, link)
        link_script = DistSSHRun._remote_root_create_script(link)
        link_proc = run(pipeline(`sh -c $link_script`; stdout = devnull, stderr = devnull); wait = false)
        wait(link_proc)
        @test link_proc.exitcode == 2
        @test islink(link)
    finally
        rm(parent; force = true, recursive = true)
    end
end

@testset "ship tar pack" begin
    if _test_skip_unless_git()
        _with_tempdir() do tmp
            run(`git -C $tmp init --quiet`)
            run(`git -C $tmp config user.email t@t.t`)
            run(`git -C $tmp config user.name t`)
            write(joinpath(tmp, "Project.toml"), "name = \"ShipT\"\n")
            _sync_test_project_manifest!(tmp)
            write(joinpath(tmp, "a.jl"), "1\n")
            mkpath(joinpath(tmp, "sub"))
            write(joinpath(tmp, "sub", "b.txt"), "b\n")
            run(`git -C $tmp add -A`)
            run(`git -C $tmp commit --quiet -m init`)
            packed = DistSSHRun._pack_project_tree(tmp)
            try
                @test isfile(packed.tar_path)
                @test packed.files >= 3
                @test packed.bytes > 0
                @test packed.content_tree_hash isa String
                @test length(packed.content_tree_hash) == 40
                dest = mktempdir()
                DistSSHRun.Tar.extract(packed.tar_path, dest)
                @test isfile(joinpath(dest, "Project.toml"))
                @test isfile(joinpath(dest, "a.jl"))
                @test !isdir(joinpath(dest, ".git"))
            finally
                rm(packed.directory; force = true, recursive = true)
            end
            @test_throws ArgumentError DistSSHRun._pack_project_tree(tmp; ship_max_bytes = 1)
        end
    end
end

@testset "ship-tree size warnings" begin
    _with_tempdir() do tmp
        write(joinpath(tmp, "Project.toml"), "name = \"ShipT\"\n")
        _sync_test_project_manifest!(tmp)
        mkpath(joinpath(tmp, "data"))
        write(joinpath(tmp, "data", "big.bin"), "abcdef")
        write(joinpath(tmp, "a.jl"), "1\n")
        text = mktemp() do _, io
            packed = withenv(
                "DISTSSH_SHIP_WARN_FILE_BYTES" => "1",
                "DISTSSH_SHIP_WARN_TOTAL_BYTES" => "1"
            ) do
                redirect_stdout(io) do
                    redirect_stderr(() -> DistSSHRun._pack_project_tree(tmp), io)
                end
            end
            try
                @test isfile(packed.tar_path)
            finally
                rm(packed.directory; force = true, recursive = true)
            end
            flush(io)
            seekstart(io)
            return read(io, String)
        end
        @test occursin("data/big.bin", text)
        @test occursin("send list is", text)
        @test occursin("Largest directories", text)
        @test occursin("data (", text)
        err = try
            withenv(
                "DISTSSH_SHIP_WARN_TOTAL_BYTES" => "nope",
            ) do
                DistSSHRun._pack_project_tree(tmp)
            end
            nothing
        catch e
            e
        end
        @test err isa ArgumentError
        @test occursin("DISTSSH_SHIP_WARN_TOTAL_BYTES", err.msg)
        warned = mktemp() do _, io
            thrown = redirect_stdout(io) do
                try
                    withenv(
                        "DISTSSH_SHIP_WARN_TOTAL_BYTES" => "0",
                    ) do
                        DistSSHRun._pack_project_tree(tmp; ship_max_bytes = 1)
                    end
                    nothing
                catch e
                    e
                end
            end
            flush(io)
            seekstart(io)
            return thrown, read(io, String)
        end
        @test warned[1] isa ArgumentError
        @test occursin("cap 1", warned[1].msg)
        @test occursin("send list is", warned[2])
    end
end

@testset "gitignored project preferences are forced into the ship" begin
    _with_tempdir() do tmp
        write(joinpath(tmp, ".gitignore"), "LocalPreferences.toml\nJuliaLocalPreferences.toml\n")
        write(joinpath(tmp, "Project.toml"), "name = \"ShipT\"\n")
        _sync_test_project_manifest!(tmp)
        write(joinpath(tmp, "LocalPreferences.toml"), "[ShipT]\nx = 1\n")
        write(joinpath(tmp, "JuliaLocalPreferences.toml"), "[ShipT]\ny = 2\n")
        packed = DistSSHRun._pack_project_tree(tmp)
        try
            dest = mktempdir()
            DistSSHRun.Tar.extract(packed.tar_path, dest)
            @test isfile(joinpath(dest, "LocalPreferences.toml"))
            @test isfile(joinpath(dest, "JuliaLocalPreferences.toml"))
        finally
            rm(packed.directory; force = true, recursive = true)
        end
    end
end

@testset "a project preference symlink ships as a symlink" begin
    _with_tempdir() do tmp
        write(joinpath(tmp, "Project.toml"), "name = \"ShipT\"\n")
        _sync_test_project_manifest!(tmp)
        write(joinpath(tmp, "prefs.toml"), "[ShipT]\nx = 1\n")
        symlink("prefs.toml", joinpath(tmp, "LocalPreferences.toml"))
        packed = DistSSHRun._pack_project_tree(tmp)
        try
            dest = mktempdir()
            DistSSHRun.Tar.extract(packed.tar_path, dest)
            @test islink(joinpath(dest, "LocalPreferences.toml"))
        finally
            rm(packed.directory; force = true, recursive = true)
        end
    end
end

@testset "depot preferences refuse ship" begin
    empty = joinpath(mktempdir(), "empty.toml")
    write(empty, "")
    @test DistSSHRun._refuse_unshipped_depot_prefs!([empty]) === nothing
    hit = joinpath(mktempdir(), "Overrides.toml")
    write(hit, "Example = \"/tmp/example\"\n")
    err = try
        DistSSHRun._refuse_unshipped_depot_prefs!([hit])
        nothing
    catch e
        e
    end
    @test err isa ArgumentError
    @test occursin("not shipped", sprint(showerror, err))
    @test occursin("sha256=", sprint(showerror, err))
end

@testset "legacy .distsshkit inputs.toml is readable" begin
    _with_tempdir() do tmp
        mkpath(joinpath(tmp, ".distsshkit"))
        write(
            joinpath(tmp, ".distsshkit", "inputs.toml"),
            """
            [[inputs]]
            name = "x"
            path = "."
            hash = false
            """
        )
        rows = DistSSHRun._load_ship_inputs(tmp)
        @test length(rows) == 1
        @test rows[1].name == "x"
    end
end

@testset "declared inputs stay out of the ship" begin
    if _test_skip_unless_git()
        _with_tempdir() do tmp
            run(`git -C $tmp init --quiet`)
            run(`git -C $tmp config user.email t@t.t`)
            run(`git -C $tmp config user.name t`)
            write(joinpath(tmp, "Project.toml"), "name = \"ShipT\"\n")
            _sync_test_project_manifest!(tmp)
            mkpath(joinpath(tmp, "data"))
            write(joinpath(tmp, "data", "big.bin"), "payload\n")
            mkpath(joinpath(tmp, ".distssh"))
            write(
                joinpath(tmp, ".distssh", "inputs.toml"),
                """
                [[inputs]]
                name = "big"
                path = "data"
                hash = false
                """
            )
            run(`git -C $tmp add -A`)
            run(`git -C $tmp commit --quiet -m init`)
            packed = DistSSHRun._pack_project_tree(tmp)
            try
                dest = mktempdir()
                DistSSHRun.Tar.extract(packed.tar_path, dest)
                @test !isfile(joinpath(dest, "data", "big.bin"))
                @test isfile(joinpath(dest, "Project.toml"))
            finally
                rm(packed.directory; force = true, recursive = true)
            end
            probe = DistSSHRun._remote_input_probe_sh("/remote/data", false)
            @test occursin("files=", probe)
            @test occursin("input filename contains a newline", probe)
            @test occursin("JULIA_DEPOT_PATH=", probe)
            @test !occursin("sha256sum", probe)
            @test !occursin("shasum", probe)
            hashed = DistSSHRun._remote_input_probe_sh("/remote/data", true)
            @test occursin("sha256_file", hashed)
            @test occursin("PROG ", hashed)
            @test !occursin("sha256sum", hashed)
            @test !occursin("shasum", hashed)
            run_dir = mktempdir()
            DistSSHRun._store_input_rows!(
                run_dir,
                [
                    Dict{String, Any}(
                        "name" => "big",
                        "path" => "data",
                        "host" => "h",
                        "verification" => "stat"
                    ),
                ]
            )
            @test isfile(joinpath(run_dir, "inputs", "records.toml"))
            @test !isfile(joinpath(tmp, "inputs.toml"))
            @test !isfile(joinpath(tmp, "inputs", "records.toml"))
        end
    end
end

@testset "declared input paths and probes" begin
    _with_tempdir() do tmp
        mkpath(joinpath(tmp, ".distssh"))
        write(
            joinpath(tmp, ".distssh", "inputs.toml"),
            """
            [[inputs]]
            name = "big"
            path = "data/"
            """
        )
        inputs = DistSSHRun._load_ship_inputs(tmp)
        @test length(inputs) == 1
        @test inputs[1].path == "data"
        @test DistSSHRun._ship_input_covers("data", inputs)
        @test DistSSHRun._ship_input_covers("data/big.bin", inputs)
        @test !DistSSHRun._ship_input_covers("database", inputs)
        write(
            joinpath(tmp, ".distssh", "inputs.toml"),
            """
            [[inputs]]
            name = "bad"
            path = "data/../secret"
            """
        )
        @test_throws ArgumentError DistSSHRun._load_ship_inputs(tmp)
        write(
            joinpath(tmp, ".distssh", "inputs.toml"),
            """
            [[inputs]]
            name = "bad"
            path = "data/a\\nb"
            """
        )
        @test_throws ArgumentError DistSSHRun._load_ship_inputs(tmp)
    end
    root = mktempdir()
    other = mktempdir()
    link = joinpath(dirname(root), "declared-input-link-" * basename(root))
    try
        mkpath(joinpath(root, "sub"))
        write(joinpath(root, "sub", "a.txt"), "hi\n")
        mkpath(joinpath(other, "sub"))
        write(joinpath(other, "sub", "a.txt"), "hi\n")
        write(joinpath(root, "sub", ".hidden"), "h\n")
        write(joinpath(other, "sub", ".hidden"), "h\n")
        symlink(root, link)
        rec_dir = mktempdir()
        function probe_row(tree, do_hash)
            script = DistSSHRun._remote_input_probe_sh(tree, do_hash)
            out = read(pipeline(`sh -c $script`; stderr = devnull), String)
            return DistSSHRun._input_row_from_probe("n", "p", "h", do_hash, out, rec_dir)
        end
        hashed = probe_row(root, true)
        @test hashed["algorithm"] == "sha256-manifest-v1"
        @test hashed["verification"] == "sha256"
        @test hashed["files"] == 2
        @test haskey(hashed, "content_hash")
        @test !haskey(hashed, "stat_digest")
        @test occursin(r"^[0-9a-f]{64}$", hashed["content_hash"])
        manifest = String(read(joinpath(rec_dir, hashed["manifest"]), String))
        @test occursin(" *sub/a.txt", manifest)
        @test occursin(" *sub/.hidden", manifest)
        @test hashed["content_hash"] == probe_row(other, true)["content_hash"]
        @test hashed["content_hash"] == probe_row(link, true)["content_hash"]
        manifest_path = joinpath(rec_dir, hashed["manifest"])
        DistSSHRun.check_input_manifest(manifest_path, root)
        write(joinpath(root, "sub", "a.txt"), "changed\n")
        @test_throws ArgumentError DistSSHRun.check_input_manifest(manifest_path, root)
        @test hashed["content_hash"] != probe_row(root, true)["content_hash"]
        write(joinpath(root, "sub", "a.txt"), "hi\n")
        symlink("a.txt", joinpath(root, "sub", "via"))
        with_link = probe_row(root, true)
        @test with_link["content_hash"] != hashed["content_hash"]
        @test occursin(" *sub/via", String(read(joinpath(rec_dir, with_link["manifest"]), String)))
        link_manifest = joinpath(rec_dir, with_link["manifest"])
        DistSSHRun.check_input_manifest(link_manifest, root)
        rm(joinpath(root, "sub", "via"))
        symlink("other", joinpath(root, "sub", "via"))
        @test_throws ArgumentError DistSSHRun.check_input_manifest(link_manifest, root)
        rm(joinpath(root, "sub", "via"))
        symlink("a.txt", joinpath(root, "sub", "via"))
        stat_row = probe_row(other, false)
        @test stat_row["verification"] == "stat"
        @test stat_row["algorithm"] == "stat"
        @test !haskey(stat_row, "content_hash")
        @test stat_row["files"] == 2
        @test occursin(r"^[0-9a-f]{64}$", stat_row["stat_digest"])
        @test occursin(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$", stat_row["hashed_at"])
        nfc_dir = mktempdir()
        hex = DistSSHRun._sha256_hex(Vector{UInt8}("hi"))
        nfd = "file\t2\t$(hex)\tcaf\u0065\u0301.txt"
        nfc_row = DistSSHRun._input_row_from_probe("n", "p", "nfc", true, nfd, nfc_dir)
        nfc_body = String(read(joinpath(nfc_dir, nfc_row["manifest"])))
        @test occursin(" *caf\u00e9.txt", nfc_body)
        @test !occursin('\u0301', nfc_body)
        @test DistSSHRun._format_bytes(1536) == "1.5 KB"
        @test DistSSHRun._input_summary_line("sim_input", 1536, 41, false) ==
            "hashed sim_input: 1.5 KB in 41 s"
        toml_dir = mktempdir()
        DistSSHRun._store_input_rows!(toml_dir, [stat_row])
        DistSSHRun.write_kit_run_toml!(toml_dir; kind = :go)
        recorded = something(DistSSHRun.read_kit_run_toml(toml_dir))
        @test recorded["inputs"] isa Vector
        @test recorded["inputs"][1]["verification"] == "stat"
        @test !haskey(recorded["inputs"][1], "content_hash")
        missing = DistSSHRun._remote_input_probe_sh(joinpath(root, "nope"), true)
        proc = run(pipeline(`sh -c $missing`; stdout = devnull, stderr = devnull); wait = false)
        wait(proc)
        @test proc.exitcode == 2
        write(joinpath(root, "sub", "a\nb.txt"), "x\n")
        nl_probe = DistSSHRun._remote_input_probe_sh(root, true)
        nl_out = IOBuffer()
        nl_proc = run(pipeline(`sh -c $nl_probe`; stdout = nl_out, stderr = devnull); wait = false)
        wait(nl_proc)
        @test nl_proc.exitcode == 2
        @test occursin("newline", String(take!(nl_out)))
        rm(joinpath(root, "sub", "a\nb.txt"); force = true)
        symlink("a.txt\n", joinpath(root, "sub", "badlink"))
        link_nl = DistSSHRun._remote_input_probe_sh(root, true)
        link_out = IOBuffer()
        link_proc = run(pipeline(`sh -c $link_nl`; stdout = link_out, stderr = devnull); wait = false)
        wait(link_proc)
        @test link_proc.exitcode == 2
        @test occursin("link target contains a newline", String(take!(link_out)))
        @test_throws ArgumentError DistSSHRun._nfc_input_rel("a\\b")
        @test_throws ArgumentError DistSSHRun._canonical_ship_input_path("data\\file")
        left = DistSSHRun._input_manifest_rel("a--b", "c")
        right = DistSSHRun._input_manifest_rel("a", "b--c")
        @test left != right
        @test occursin(r"^inputs/[0-9a-f]{64}\.manifest$", left)
        @test occursin(r"^inputs/[0-9a-f]{64}\.manifest$", right)
        root_link = joinpath(dirname(root), "declared-root-link-" * basename(root))
        symlink("a.txt\n", root_link)
        try
            root_nl = DistSSHRun._remote_input_probe_sh(root_link, true)
            root_out = IOBuffer()
            root_proc = run(pipeline(`sh -c $root_nl`; stdout = root_out, stderr = devnull); wait = false)
            wait(root_proc)
            @test root_proc.exitcode == 2
            @test occursin("link target contains a newline", String(take!(root_out)))
        finally
            rm(root_link; force = true)
        end
    finally
        rm(link; force = true)
        rm(root; force = true, recursive = true)
        rm(other; force = true, recursive = true)
    end
end

@testset "a file input is one sha256sum line" begin
    parent = mktempdir()
    file = joinpath(parent, "one.bin")
    write(file, "hi\n")
    rec = mktempdir()
    try
        hashed_out = read(
            pipeline(`sh -c $(DistSSHRun._remote_input_probe_sh(file, true))`; stderr = devnull),
            String
        )
        hashed = DistSSHRun._input_row_from_probe("n", "dir/one.bin", "h", true, hashed_out, rec)
        body = String(read(joinpath(rec, hashed["manifest"])))
        @test occursin(" *one.bin", body)
        @test !occursin(" *.", body)
        DistSSHRun.check_input_manifest(joinpath(rec, hashed["manifest"]), parent)
        stat_out = read(
            pipeline(`sh -c $(DistSSHRun._remote_input_probe_sh(file, false))`; stderr = devnull),
            String
        )
        stat_row = DistSSHRun._input_row_from_probe("n", "dir/one.bin", "h", false, stat_out, rec)
        @test stat_row["verification"] == "stat"
        @test stat_row["files"] == 1
        @test stat_row["bytes"] == 3
        @test occursin(r"^[0-9a-f]{64}$", stat_row["stat_digest"])
    finally
        rm(parent; force = true, recursive = true)
        rm(rec; force = true, recursive = true)
    end
end

@testset "a root symlink to a file is a link record" begin
    parent = mktempdir()
    target = joinpath(parent, "payload.bin")
    link = joinpath(parent, "alias.bin")
    write(target, "hi\n")
    symlink("payload.bin", link)
    rec = mktempdir()
    try
        out = read(
            pipeline(`sh -c $(DistSSHRun._remote_input_probe_sh(link, true))`; stderr = devnull),
            String
        )
        @test startswith(out, "link\t")
        row = DistSSHRun._input_row_from_probe("n", "dir/alias.bin", "h", true, out, rec)
        body = String(read(joinpath(rec, row["manifest"])))
        @test occursin(" *alias.bin", body)
        DistSSHRun.check_input_manifest(joinpath(rec, row["manifest"]), parent)
    finally
        rm(parent; force = true, recursive = true)
        rm(rec; force = true, recursive = true)
    end
end

@testset "julia input probe matches the frozen sh probe" begin
    root = mktempdir()
    fixture = normpath(joinpath(@__DIR__, "..", "..", "..", "fixtures", "remote_input_probe.sh"))
    function capture(cmd)
        out = IOBuffer()
        err = IOBuffer()
        proc = run(pipeline(ignorestatus(cmd); stdout = out, stderr = err); wait = true)
        return (Int(something(proc.exitcode, 1)), String(take!(out)), String(take!(err)))
    end
    try
        mkpath(joinpath(root, "sub"))
        write(joinpath(root, "sub", "a.txt"), "hi\n")
        write(joinpath(root, "z.txt"), "yo")
        symlink("a.txt", joinpath(root, "sub", "via"))
        symlink("missing-target", joinpath(root, "broken"))
        file = joinpath(root, "z.txt")
        for (path, flag) in ((root, "1"), (root, "0"), (file, "1"), (file, "0"), (joinpath(root, "broken"), "1"))
            old = capture(`sh $fixture $path $flag`)
            new = capture(`sh -c $(DistSSHRun._remote_input_probe_sh(path, flag == "1"))`)
            @test new[1] == old[1]
            @test new[2] == old[2]
            @test new[3] == old[3]
        end
        hex = DistSSHRun._sha256_file(file)
        summed = if Sys.which("sha256sum") !== nothing
            read(`sha256sum $file`, String)
        else
            read(`shasum -a 256 $file`, String)
        end
        @test startswith(lowercase(summed), hex)
        wide = joinpath(root, "wide.bin")
        open(wide, "w") do io
            write(io, zeros(UInt8, 65536 * 2 + 3))
        end
        @test DistSSHRun._sha256_file(wide) == DistSSHRun._sha256_hex(read(wide))
    finally
        rm(root; force = true, recursive = true)
    end
end

@testset "check_input_manifest matches NFC to an NFD name" begin
    root = mktempdir()
    try
        nfd = "cafe\u0301.txt"
        nfc = DistSSHRun.Unicode.normalize(nfd, :NFC)
        write(joinpath(root, nfd), "hi\n")
        names = readdir(root)
        stored = only(filter(!=("."), names))
        if DistSSHRun.Unicode.normalize(stored, :NFC) != nfc
            @test_skip "filesystem name does not normalize to expected NFC"
        elseif stored == nfc
            @test_skip "filename stored as NFC; NFD-on-disk case not exercised"
        else
            hex = DistSSHRun._sha256_hex(Vector{UInt8}("hi\n"))
            man = joinpath(root, "m.manifest")
            write(man, "$hex *$nfc\n")
            @test DistSSHRun.check_input_manifest(man, root) === nothing
        end
    finally
        rm(root; force = true, recursive = true)
    end
end

@testset "await_inputs defers until await_declared_input_hashes!" begin
    DistSSHRun.await_declared_input_hashes!()
    @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)
    started = Ref(false)
    finished = Ref(false)
    task = @async begin
        started[] = true
        sleep(0.05)
        finished[] = true
        return nothing
    end
    lock(DistSSHRun._PENDING_INPUT_HASH_LOCK) do
        push!(DistSSHRun._PENDING_INPUT_HASH_TASKS, task)
    end
    @test !finished[]
    DistSSHRun.await_declared_input_hashes!()
    @test started[]
    @test finished[]
    @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)
    second_done = Ref(false)
    bad = @async error("hash failed")
    good = @async begin
        sleep(0.05)
        second_done[] = true
        return nothing
    end
    lock(DistSSHRun._PENDING_INPUT_HASH_LOCK) do
        push!(DistSSHRun._PENDING_INPUT_HASH_TASKS, bad, good)
    end
    err = try
        DistSSHRun.await_declared_input_hashes!()
        nothing
    catch e
        e
    end
    @test err isa TaskFailedException
    @test second_done[]
    @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)
    gate = Channel{Bool}(1)
    slow_done = Ref(false)
    slow = @async begin
        take!(gate)
        slow_done[] = true
        return nothing
    end
    lock(DistSSHRun._PENDING_INPUT_HASH_LOCK) do
        push!(DistSSHRun._PENDING_INPUT_HASH_TASKS, slow)
    end
    waiter = @async DistSSHRun.await_declared_input_hashes!()
    for _ in 1:200
        (istaskstarted(waiter) && !istaskdone(waiter)) && break
        sleep(0.01)
    end
    sleep(0.05)
    schedule(waiter, InterruptException(); error = true)
    sleep(0.05)
    @test !slow_done[]
    @test !istaskdone(slow)
    put!(gate, true)
    interrupted = try
        fetch(waiter)
        nothing
    catch e
        e isa TaskFailedException ? e.task.exception : e
    end
    @test interrupted isa InterruptException
    @test slow_done[]
    @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)
    gate2 = Channel{Bool}(1)
    finished2 = Ref(false)
    bad_first = @async error("hash failed first")
    slow2 = @async begin
        take!(gate2)
        finished2[] = true
        return nothing
    end
    lock(DistSSHRun._PENDING_INPUT_HASH_LOCK) do
        push!(DistSSHRun._PENDING_INPUT_HASH_TASKS, bad_first, slow2)
    end
    waiter2 = @async DistSSHRun.await_declared_input_hashes!()
    for _ in 1:200
        (istaskstarted(waiter2) && !istaskdone(waiter2)) && break
        sleep(0.01)
    end
    sleep(0.05)
    schedule(waiter2, InterruptException(); error = true)
    sleep(0.05)
    put!(gate2, true)
    prefer_interrupt = try
        fetch(waiter2)
        nothing
    catch e
        e isa TaskFailedException ? e.task.exception : e
    end
    @test prefer_interrupt isa InterruptException
    @test finished2[]
    @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)
    @test hasmethod(
        DistSSHRun.ship_tree!,
        Tuple{String, Vector{String}, String},
        (:await_inputs,),
    )
end

@testset "init joins overlapped hash after an interrupted fetch" begin
    # Both `init_drive_workers!` exits call `_join_overlapped_input_hash!`.
    # The overlapped task has already drained the in-flight list, so this join
    # is what keeps hashing from outliving the interrupt.
    DistSSHRun.await_declared_input_hashes!()
    try
        gate = Channel{Bool}(1)
        finished = Ref(false)
        slow = @async begin
            take!(gate)
            finished[] = true
            return nothing
        end
        lock(DistSSHRun._PENDING_INPUT_HASH_LOCK) do
            push!(DistSSHRun._PENDING_INPUT_HASH_TASKS, slow)
        end
        hash_task = @async DistSSHRun.await_declared_input_hashes!()
        waiter = @async DistSSHRun._join_overlapped_input_hash!(hash_task)
        for _ in 1:200
            (istaskstarted(waiter) && !istaskdone(waiter) && isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)) &&
                break
            sleep(0.01)
        end
        sleep(0.05)
        schedule(waiter, InterruptException(); error = true)
        sleep(0.05)
        @test !finished[]
        @test !istaskdone(slow)
        @test !istaskdone(hash_task)
        @test !istaskdone(waiter)
        @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)
        put!(gate, true)
        interrupted = try
            fetch(waiter)
            nothing
        catch e
            e isa TaskFailedException ? e.task.exception : e
        end
        @test interrupted isa InterruptException
        @test finished[]
        @test istaskdone(hash_task)
        @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)

        gate_fail = Channel{Bool}(1)
        failed = Ref(false)
        bad = @async begin
            take!(gate_fail)
            failed[] = true
            error("hash failed during init")
        end
        lock(DistSSHRun._PENDING_INPUT_HASH_LOCK) do
            push!(DistSSHRun._PENDING_INPUT_HASH_TASKS, bad)
        end
        hash_fail = @async DistSSHRun.await_declared_input_hashes!()
        waiter_fail = @async DistSSHRun._join_overlapped_input_hash!(hash_fail)
        for _ in 1:200
            (
                istaskstarted(waiter_fail) && !istaskdone(waiter_fail) &&
                    isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)
            ) && break
            sleep(0.01)
        end
        sleep(0.05)
        schedule(waiter_fail, InterruptException(); error = true)
        sleep(0.05)
        @test !failed[]
        @test !istaskdone(waiter_fail)
        put!(gate_fail, true)
        prefer_interrupt = try
            fetch(waiter_fail)
            nothing
        catch e
            e isa TaskFailedException ? e.task.exception : e
        end
        @test prefer_interrupt isa InterruptException
        @test failed[]
        @test istaskfailed(hash_fail)
        @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)

        lock(DistSSHRun._PENDING_INPUT_HASH_LOCK) do
            push!(DistSSHRun._PENDING_INPUT_HASH_TASKS, @async error("hash failed alone"))
        end
        alone_task = @async DistSSHRun.await_declared_input_hashes!()
        alone = try
            DistSSHRun._join_overlapped_input_hash!(alone_task)
            nothing
        catch e
            e
        end
        @test alone isa TaskFailedException
        @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)

        lock(DistSSHRun._PENDING_INPUT_HASH_LOCK) do
            push!(DistSSHRun._PENDING_INPUT_HASH_TASKS, @async error("hash failed after init"))
        end
        after_init = @async DistSSHRun.await_declared_input_hashes!()
        @test_logs (:warn, r"Declared-input hashing failed") DistSSHRun._join_overlapped_input_hash_keep_prior!(
            after_init
        )
        @test istaskfailed(after_init)
        @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)

        gate_keep = Channel{Bool}(1)
        kept_failed = Ref(false)
        bad_keep = @async begin
            take!(gate_keep)
            kept_failed[] = true
            error("hash failed during init catch")
        end
        lock(DistSSHRun._PENDING_INPUT_HASH_LOCK) do
            push!(DistSSHRun._PENDING_INPUT_HASH_TASKS, bad_keep)
        end
        hash_keep = @async DistSSHRun.await_declared_input_hashes!()
        waiter_keep = @async DistSSHRun._join_overlapped_input_hash_keep_prior!(hash_keep)
        for _ in 1:200
            (
                istaskstarted(waiter_keep) && !istaskdone(waiter_keep) &&
                    isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)
            ) && break
            sleep(0.01)
        end
        sleep(0.05)
        schedule(waiter_keep, InterruptException(); error = true)
        sleep(0.05)
        @test !kept_failed[]
        @test !istaskdone(waiter_keep)
        put!(gate_keep, true)
        keep_interrupt = try
            fetch(waiter_keep)
            nothing
        catch e
            e isa TaskFailedException ? e.task.exception : e
        end
        @test keep_interrupt isa InterruptException
        @test kept_failed[]
        @test istaskfailed(hash_keep)
        @test isempty(DistSSHRun._PENDING_INPUT_HASH_TASKS)
    finally
        try
            DistSSHRun.await_declared_input_hashes!()
        catch
        end
    end
end

@testset "declared input rows land in run.toml" begin
    run_dir = mktempdir()
    try
        DistSSHRun.write_kit_run_toml!(run_dir; kind = :go)
        DistSSHRun._commit_declared_input_rows!(
            run_dir,
            [Dict{String, Any}("name" => "a", "host" => "h", "verification" => "stat")]
        )
        DistSSHRun._commit_declared_input_rows!(
            run_dir,
            [Dict{String, Any}("name" => "b", "host" => "h", "verification" => "stat")]
        )
        DistSSHRun._commit_declared_input_rows!(
            run_dir,
            [Dict{String, Any}("name" => "a", "host" => "h", "verification" => "sha256", "content_hash" => "x")]
        )
        stored = DistSSHRun._read_declared_input_rows(run_dir)
        @test length(stored) == 2
        recorded = something(DistSSHRun.read_kit_run_toml(run_dir))
        @test length(recorded["inputs"]) == 2
        @test recorded["inputs"][1]["name"] == "b"
        @test recorded["inputs"][2]["name"] == "a"
        @test recorded["inputs"][2]["verification"] == "sha256"
    finally
        rm(run_dir; force = true, recursive = true)
    end
end

@testset "escaping symlink" begin
    if _test_skip_unless_git()
        _with_tempdir() do tmp
            run(`git -C $tmp init --quiet`)
            run(`git -C $tmp config user.email t@t.t`)
            run(`git -C $tmp config user.name t`)
            write(joinpath(tmp, "Project.toml"), "name = \"ShipT\"\n")
            _sync_test_project_manifest!(tmp)
            outside = joinpath(dirname(tmp), "outside-secret")
            write(outside, "secret\n")
            symlink(outside, joinpath(tmp, "link"))
            run(`git -C $tmp add -A`)
            run(`git -C $tmp commit --quiet -m init`)
            @test_throws ArgumentError DistSSHRun._pack_project_tree(tmp)
            packed = DistSSHRun._pack_project_tree(tmp; allow_external_symlinks = true)
            rm(packed.directory; force = true, recursive = true)
            rm(outside; force = true)
        end
    end
end

@testset "active selection is scoped to hosts and deploy root" begin
    sel = DistSSHRun.SourceSelection(
        :ship,
        "20260101T000000Z-abcdef",
        "/home/dev/app",
        "/home/dev/app/ships/20260101T000000Z-abcdef/src",
        "deadbeef",
        ["child-1"]
    )
    DistSSHRun._clear_last_ship!()
    DistSSHRun._set_active_selection!(sel)
    try
        got = something(DistSSHRun.active_source_selection())
        @test got.work_root == "/home/dev/app/ships/20260101T000000Z-abcdef/src"
        @test DistSSHRun._rehome_under_work_root(
            "/home/dev/app/pkg", "/home/dev/app", got.work_root
        ) == "/home/dev/app/ships/20260101T000000Z-abcdef/src/pkg"
        @test got.hosts == ["child-1"]
        @test got.deploy_root == "/home/dev/app"
    finally
        DistSSHRun._clear_last_ship!()
    end
end

@testset "project work root rehomes workspace member onto selected src" begin
    # Pure rehome mapping (selection itself is covered in source_selection.jl).
    wr = "/home/dev/app/ships/20260101T000000Z-abcdef/src"
    @test DistSSHRun._rehome_under_work_root(
        "/home/dev/app/pkg", "/home/dev/app", wr
    ) == "/home/dev/app/ships/20260101T000000Z-abcdef/src/pkg"
end

@testset "rehome collect path onto work root" begin
    @test DistSSHRun._rehome_under_work_root(
        "/home/dev/app/output",
        "/home/dev/app",
        "/home/dev/app/ships/x/src"
    ) == "/home/dev/app/ships/x/src/output"
    @test DistSSHRun._rehome_under_work_root(
        "/home/dev/app",
        "/home/dev/app",
        "/home/dev/app/ships/x/src"
    ) == "/home/dev/app/ships/x/src"
    @test DistSSHRun._rehome_under_work_root(
        "/tmp/other",
        "/home/dev/app",
        "/home/dev/app/ships/x/src"
    ) == "/tmp/other"
    @test DistSSHRun._rehome_under_work_root(
        "~/app/output",
        "~/app",
        "~/app/ships/x/src"
    ) == "~/app/ships/x/src/output"
    @test DistSSHRun._rehome_under_work_root(
        "/home/dev/app/output",
        "/home/dev/app",
        "/home/dev/app"
    ) == "/home/dev/app/output"
end

@testset "work layout ignores poisoned DISTSSH_REMOTE_PROJECT_ROOT" begin
    _with_tempdir() do proj
        write(joinpath(proj, "Project.toml"), "name = \"LayoutPoison\"\n")
        write(
            joinpath(proj, "Manifest.toml"),
            "julia_version = \"1.13.0\"\nmanifest_format = \"2.0\"\n"
        )
        mkpath(joinpath(proj, "output"))
        deploy = "/home/dev/app"
        work = "/home/dev/app/ships/20260101T000000Z-abcdef/src"
        DistSSHRun._set_active_selection!(
            DistSSHRun.SourceSelection(
                :ship,
                "20260101T000000Z-abcdef",
                deploy,
                work,
                "deadbeef",
                ["child-1"]
            )
        )
        try
            withenv(
                "DISTSSH_REMOTE_PROJECT_ROOT" => work,
            ) do
                got = DistSSHRun._remote_work_layout_path(
                    joinpath(proj, "output"), proj, ["child-1"]
                )
                @test got == "$work/output"
                @test !occursin("/ships/20260101T000000Z-abcdef/src/ships/", got)
            end
        finally
            DistSSHRun._clear_last_ship!()
        end
    end
end

@testset "work layout does not reuse selection for another deploy root" begin
    _with_tempdir() do proj
        write(joinpath(proj, "Project.toml"), "name = \"LayoutOther\"\n")
        write(
            joinpath(proj, "Manifest.toml"),
            "julia_version = \"1.13.0\"\nmanifest_format = \"2.0\"\n"
        )
        mkpath(joinpath(proj, "output"))
        other = "/home/dev/other"
        other_work = "/home/dev/other/ships/20260101T000000Z-abcdef/src"
        DistSSHRun._set_active_selection!(
            DistSSHRun.SourceSelection(
                :ship,
                "20260101T000000Z-abcdef",
                other,
                other_work,
                "deadbeef",
                ["child-1"]
            )
        )
        try
            # Session/ENV points at a different deploy root than the stale selection.
            withenv(
                "DISTSSH_REMOTE_PROJECT_ROOT" => "/home/dev/app",
            ) do
                deploy = DistSSHRun._layout_intended_deploy_root(
                    proj, DistSSHRun.active_source_selection()
                )
                @test deploy == "/home/dev/app"
                @test !DistSSHRun._deploy_roots_equivalent(deploy, other)
            end
        finally
            DistSSHRun._clear_last_ship!()
        end
    end
end

@testset "record host and path" begin
    @test DistSSHRun._record_host_alias("mini") == "mini"
    @test DistSSHRun._record_host_alias("user@mini") == "mini"
    _with_tempdir() do proj
        @test DistSSHRun._record_path(joinpath(proj, "out"), proj) == "out"
        @test DistSSHRun._record_path(proj, proj) == "."
        under_tmp = joinpath(tempdir(), "from_hook")
        @test DistSSHRun._record_path(under_tmp, proj) == "from_hook"
    end
    DistSSHRun._clear_last_ship!()
    @test DistSSHRun.last_ship_result() === nothing
    @test DistSSHRun.active_source_selection() === nothing
end

@testset "--rsync removed" begin
    err = try
        DistSSHRun.parse_setup_args(["--rsync", "h1"])
        error("expected ArgumentError")
    catch e
        e
    end
    @test err isa ArgumentError
    @test err.msg == DistSSHRun.RSYNC_REMOVED_MSG
    err2 = try
        DistSSHRun.parse_go_args(["--rsync", "1*h1", "job.jl"])
        error("expected ArgumentError")
    catch e
        e
    end
    @test err2 isa ArgumentError
    @test err2.msg == DistSSHRun.RSYNC_REMOVED_MSG
    err3 = try
        DistSSHRun.parse_drive_args(["--rsync", "s.jl"])
        error("expected ArgumentError")
    catch e
        e
    end
    @test err3 isa ArgumentError
    @test err3.msg == DistSSHRun.RSYNC_REMOVED_MSG
end

@testset "git_send_list is the git send list" begin
    if _test_skip_unless_git()
        _with_tempdir() do tmp
            run(`git -C $tmp init --quiet`)
            run(`git -C $tmp config user.email t@t.t`)
            run(`git -C $tmp config user.name t`)
            write(joinpath(tmp, "Project.toml"), "name = \"ShipT\"\n")
            _sync_test_project_manifest!(tmp)
            write(joinpath(tmp, "tracked.jl"), "1\n")
            run(`git -C $tmp add -A`)
            run(`git -C $tmp commit --quiet -m init`)
            env = DistSSHRun.resolve_pkg_env(tmp)
            listed = DistSSHRun.git_send_list(tmp, env)
            @test listed isa Vector
            @test "tracked.jl" in listed
            @test !any(startswith(r, ".git") for r in listed)
        end
    end
end

@testset "ship remote status uses shell_status" begin
    double = joinpath(@__DIR__, "..", "..", "..", "..", "lib", "DistSSHBase", "test", "fixtures", "fake_shell_ssh.jl")
    @test isfile(double)
    _with_tempdir() do dir
        logp = joinpath(dir, "ssh.log")
        ready = joinpath(dir, "ready")
        env = Dict{String, String}(
            "DISTSSH_TEST" => "1",
            "DISTSSH_TEST_SSH" => double,
            "SHELL_DOUBLE_LOG" => logp,
            "SHELL_DOUBLE_MODE" => "sleep",
            "SHELL_DOUBLE_READY" => ready,
            "DISTSSH_TEST_POSIX_SHELL" => "1"
        )
        try
            withenv(env...) do
                task = @async DistSSHRun._remote_script_output((_ -> nothing), "ship-sig.test", "sleep")
                _kill_ready_child(ready; signal = Base.SIGTERM)
                code, _, _ = fetch(task)
                @test code == 143
            end

            rm(ready; force = true)
            tar = joinpath(dir, "pull.tar")
            write(tar, "")
            err = withenv(env...) do
                err_task = @async try
                    DistSSHRun._remote_extract_tar!("ship-tar.test", "/remote/src", tar, "julia")
                    nothing
                catch e
                    e
                end
                _kill_ready_child(ready; signal = Base.SIGTERM)
                return fetch(err_task)
            end
            @test err isa ArgumentError
            @test occursin("tar extract failed", err.msg)
        finally
            DistSSHRun.DistSSHBase._clear_remote_posix_shell_cache!()
        end
    end
end

@testset "snapshot is sent without packing again" begin
    function _project!(dir::String)
        write(joinpath(dir, "Project.toml"), "name = \"Snap\"\n")
        _sync_test_project_manifest!(dir)
        write(joinpath(dir, "a.jl"), "1\n")
        return dir
    end
    function _restore_selection!(previous)
        if previous === nothing
            DistSSHRun._clear_last_ship!()
        else
            DistSSHRun._set_active_selection!(previous)
        end
        return nothing
    end
    function _with_saved_project_env(f::Function)
        old_proj = get(ENV, "DISTSSH_PROJECT_ROOT", nothing)
        old_remote = get(ENV, "DISTSSH_REMOTE_PROJECT_ROOT", nothing)
        try
            return f()
        finally
            if old_proj === nothing
                delete!(ENV, "DISTSSH_PROJECT_ROOT")
            else
                ENV["DISTSSH_PROJECT_ROOT"] = old_proj
            end
            if old_remote === nothing
                delete!(ENV, "DISTSSH_REMOTE_PROJECT_ROOT")
            else
                ENV["DISTSSH_REMOTE_PROJECT_ROOT"] = old_remote
            end
        end
    end

    _with_tempdir() do proj
        _project!(proj)
        pack = DistSSHRun._pack_project_tree(proj)
        try
            tar = pack.tar_path
            @test tar == joinpath(pack.directory, "ship.tar")
            @test isfile(tar)
            @test pack.content_tree_hash == DistSSHRun._ship_tar_tree_hash(tar)
            @test pack.content_tree_hash != ""
            write(joinpath(proj, "a.jl"), "2\n")
            other = DistSSHRun._pack_project_tree(proj)
            try
                @test other.content_tree_hash != pack.content_tree_hash
                cp(other.tar_path, tar; force = true)
                err = try
                    DistSSHRun.ship_tree!(
                        pack, ["host1"], "/home/distsshkit/app"; confirm = false
                    )
                    nothing
                catch e
                    e
                end
                @test err isa ArgumentError
                @test occursin("does not match pack", sprint(showerror, err))
                @test isfile(tar)
            finally
                rm(other.directory; force = true, recursive = true)
            end
        finally
            rm(pack.directory; force = true, recursive = true)
        end
    end

    _with_tempdir() do proj
        _project!(proj)
        depot = mktempdir()
        mkpath(joinpath(depot, "artifacts"))
        write(joinpath(depot, "artifacts", "Overrides.toml"), "x = 1\n")
        old = copy(Base.DEPOT_PATH)
        empty!(Base.DEPOT_PATH)
        push!(Base.DEPOT_PATH, depot)
        pack = nothing
        try
            pack = DistSSHRun._pack_project_tree(proj)
            @test isfile(pack.tar_path)
            err = try
                DistSSHRun.ship_tree!(pack, ["host1"], "/home/distsshkit/app")
                nothing
            catch e
                e
            end
            @test err isa ArgumentError
            @test occursin("depot preferences", sprint(showerror, err))
            @test isfile(pack.tar_path)
        finally
            empty!(Base.DEPOT_PATH)
            append!(Base.DEPOT_PATH, old)
            pack === nothing || rm(pack.directory; force = true, recursive = true)
            rm(depot; force = true, recursive = true)
        end
    end

    _with_tempdir() do proj
        _project!(proj)
        previous = DistSSHRun.active_source_selection()
        prev_ni = DistSSHRun.kit_noninteractive()
        DistSSHRun.set_kit_noninteractive!(false)
        try
            _with_saved_project_env() do
                session = DistSSHRun.DistSSHSession(
                    project = proj,
                    workers = ["host1"],
                    remote = "/home/distsshkit/app",
                    quiet = true
                )
                session.cli_session.hint_surface = :cli
                session.cli_session.yes = false
                out, res = _capture_stdio() do stdin_io, _
                    println(stdin_io, "")
                    flush(stdin_io)
                    seekstart(stdin_io)
                    return DistSSHRun.sync!(session; mode = :ship_tree)
                end
                @test res.cancelled
                @test !res.ok
                @test occursin("Cancelled.", out)
                @test DistSSHRun.result_content_tree_hash(res) !== nothing
                @test occursin(DistSSHRun._SHIP_ID_PATTERN, something(DistSSHRun.result_ship_id(res)))
            end
        finally
            DistSSHRun.set_kit_noninteractive!(prev_ni)
            _restore_selection!(previous)
        end
    end

    _with_tempdir() do state_dir
        prev_ni = DistSSHRun.kit_noninteractive()
        prev_verb = DistSSHRun.kit_verbosity()
        try
            _with_saved_project_env() do
                withenv(
                    merge(
                        _fake_setup_remote_env(state_dir),
                        Dict("DISTSSH_TEST_JULIA_WHICH" => "/usr/bin/julia")
                    )...
                ) do
                    _apply_quiet_setup_session!()
                    _with_tempdir() do proj
                        _project!(proj)
                        previous = DistSSHRun.active_source_selection()
                        pack = DistSSHRun._pack_project_tree(proj)
                        try
                            sentinel = DistSSHRun.SourceSelection(
                                :ship,
                                "sentinel-run",
                                "/other",
                                "/other/ships/sentinel-run/src",
                                "sentinel-hash",
                                ["host9"]
                            )
                            DistSSHRun._set_active_selection!(sentinel)
                            quiet = DistSSHRun.ship_tree!(
                                pack, ["host1"], "/home/distsshkit/app";
                                confirm = false, provenance = false
                            )
                            @test quiet isa DistSSHRun.ShipTreeResult
                            @test !quiet.cancelled
                            @test all(hr -> hr.ok, quiet.host_results)
                            @test DistSSHRun.active_source_selection() === sentinel
                            @test isfile(pack.tar_path)
                            @test DistSSHRun.result_content_tree_hash(quiet) == pack.content_tree_hash
                            @test occursin(
                                DistSSHRun._SHIP_ID_PATTERN,
                                something(DistSSHRun.result_ship_id(quiet))
                            )
                            recorded = DistSSHRun.ship_tree!(
                                pack, ["host1"], "/home/distsshkit/app";
                                confirm = false, provenance = true
                            )
                            kept = something(DistSSHRun.active_source_selection())
                            @test kept.content_tree_hash == pack.content_tree_hash
                            @test kept.ship_id ==
                                DistSSHRun.result_ship_id(recorded)
                            @test isfile(pack.tar_path)

                            private_tmp = mktempdir()
                            try
                                withenv("TMPDIR" => private_tmp) do
                                    wrapped = DistSSHRun.ship_tree!(
                                        proj, ["host1"], "/home/distsshkit/app";
                                        confirm = false
                                    )
                                    @test all(hr -> hr.ok, wrapped.host_results)
                                    @test isempty(readdir(private_tmp))
                                end
                            finally
                                rm(private_tmp; force = true, recursive = true)
                            end
                            session = DistSSHRun.DistSSHSession(
                                project = proj,
                                workers = ["host1"],
                                remote = "/home/distsshkit/app",
                                quiet = true
                            )
                            session.cli_session.yes = true
                            synced = DistSSHRun.setup!(session, :ship_tree)
                            @test synced isa DistSSHRun.SyncResult
                            @test synced.ok && !synced.cancelled
                            @test DistSSHRun.result_content_tree_hash(synced) ==
                                pack.content_tree_hash
                            @test DistSSHRun.result_ship_id(synced) !== nothing
                            @test any(hr -> occursin("ship-tree ok", hr.message), synced.hosts)
                            other = DistSSHRun.SyncResult(false, DistSSHRun.HostResult[]; ok = true)
                            @test DistSSHRun.result_content_tree_hash(other) === nothing
                            @test DistSSHRun.result_ship_id(other) === nothing
                        finally
                            rm(pack.directory; force = true, recursive = true)
                            _restore_selection!(previous)
                        end
                    end
                end
            end
        finally
            DistSSHRun.set_kit_noninteractive!(prev_ni)
            DistSSHRun.set_kit_verbosity!(prev_verb)
        end
    end

    # Fresh absolute root: ensure creates it; extract failure leaves the directory.
    _with_tempdir() do state_dir
        prev_ni = DistSSHRun.kit_noninteractive()
        prev_verb = DistSSHRun.kit_verbosity()
        try
            _with_saved_project_env() do
                withenv(
                    merge(
                        _fake_setup_remote_env(state_dir),
                        Dict(
                            "DISTSSH_TEST_JULIA_WHICH" => "/usr/bin/julia",
                            "DISTSSH_TEST_REMOTE_HOME" => "/home/distsshkit"
                        )
                    )...
                ) do
                    _apply_quiet_setup_session!()
                    _with_tempdir() do proj
                        _project!(proj)
                        tree = joinpath(state_dir, "host1", "tree")
                        @test !isdir(tree)
                        previous = DistSSHRun.active_source_selection()
                        try
                            created = DistSSHRun.ship_tree!(
                                proj, ["host1"], "/home/distsshkit/app"; confirm = false
                            )
                            @test all(hr -> hr.ok, created.host_results)
                            @test any(
                                hr -> occursin("created remote_root", hr.message),
                                created.host_results
                            )
                            @test isdir(tree)
                        finally
                            _restore_selection!(previous)
                        end
                    end
                end
                # Transfer failure after ensure must keep the root.
                withenv(
                    merge(
                        _fake_setup_remote_env(state_dir),
                        Dict(
                            "DISTSSH_TEST_JULIA_WHICH" => "/usr/bin/julia",
                            "DISTSSH_TEST_TAR_EXTRACT_FAIL" => "1"
                        )
                    )...
                ) do
                    _apply_quiet_setup_session!()
                    _with_tempdir() do proj
                        _project!(proj)
                        tree = joinpath(state_dir, "host1", "tree")
                        @test isdir(tree)
                        previous = DistSSHRun.active_source_selection()
                        try
                            failed = DistSSHRun.ship_tree!(
                                proj, ["host1"], "/home/distsshkit/app"; confirm = false
                            )
                            @test any(hr -> !hr.ok, failed.host_results)
                            @test isdir(tree)
                        finally
                            _restore_selection!(previous)
                        end
                    end
                end
            end
        finally
            DistSSHRun.set_kit_noninteractive!(prev_ni)
            DistSSHRun.set_kit_verbosity!(prev_verb)
        end
    end
end

@testset "controller verify uses the ship send list" begin
    proj = mktempdir()
    try
        write(joinpath(proj, "Project.toml"), "name = \"Ctl\"\n")
        _sync_test_project_manifest!(proj)
        write(joinpath(proj, "a.jl"), "1\n")
        chmod(joinpath(proj, "a.jl"), 0o644)
        pack = DistSSHRun._pack_project_tree(proj)
        want = pack.content_tree_hash
        rm(pack.directory; recursive = true, force = true)
        rows = Any[
            Dict{String, Any}(
                "path" => "a.jl",
                "blob" => DistSSHRun.DistSSHShip.git_blob_digest(joinpath(proj, "a.jl")),
            ),
        ]
        rec = Dict{String, Any}(
            "mode" => "ship-tree",
            "content_tree_hash" => want,
            "content_file_digests" => rows,
        )
        DistSSHRun._set_active_deploy_record!(rec)
        mkpath(joinpath(proj, ".distssh"))
        write(joinpath(proj, ".distssh", "note"), "local\n")
        DistSSHRun.assert_controller_shipped_tree_current!(proj)
        worker_hash = DistSSHRun._payload_tree_hash(proj, ["a.jl"])
        worker_rec = Dict{String, Any}(
            "mode" => "ship-tree",
            "content_tree_hash" => worker_hash,
            "content_file_digests" => rows,
        )
        err = try
            DistSSHRun.assert_shipped_tree_matches_record!(proj, worker_rec; site = "worker")
            nothing
        catch e
            e
        end
        @test err isa ErrorException
        @test occursin("read-only violation", sprint(showerror, err))
    finally
        DistSSHRun._clear_active_deploy_record!()
        rm(proj; recursive = true, force = true)
    end
end

@testset "worker shipped-tree verify ignores files added after extract" begin
    proj = mktempdir()
    pack = nothing
    wids = Int[]
    try
        write(
            joinpath(proj, "Project.toml"),
            """
            name = "W"

            [deps]
            SHA = "ea8e919c-243c-51af-8825-aaa63cd721ce"
            Tar = "a4e569a6-e804-4fa4-b0f3-eef7a1d5b13e"
            """,
        )
        write(joinpath(proj, "a.jl"), "1\n")
        _sync_test_project_manifest!(proj)
        pack = DistSSHRun._pack_project_tree(proj)
        stage = joinpath(pack.directory, "stage")
        mkpath(joinpath(stage, ".distssh"))
        write(joinpath(stage, ".distssh", "shipment.toml"), "complete = true\n")
        mkpath(joinpath(stage, "output"))
        write(joinpath(stage, "output", "extra.txt"), "later\n")
        rels = String[first(p) for p in pack.content_file_digests]
        @test DistSSHRun._payload_tree_hash(stage, rels) == pack.content_tree_hash
        rows = Any[
            Dict{String, Any}("path" => p, "blob" => h) for (p, h) in pack.content_file_digests
        ]
        rec = Dict{String, Any}(
            "mode" => "ship-tree",
            "content_tree_hash" => pack.content_tree_hash,
            "content_file_digests" => rows,
            "executable_ship_rels" => pack.executable_ship_rels,
        )
        expr = DistSSHRun._worker_shipped_tree_verify_expr(rec)
        wids = Distributed.addprocs(1; exeflags = `--project=$stage --startup-file=no`)
        @test DistSSHRun._worker_runs_extracted_tree(wids[1]) == false
        @test Distributed.remotecall_fetch(Core.eval, wids[1], Main, expr) === nothing
        loaded = Distributed.remotecall_fetch(Core.eval, wids[1], Main, :(isdefined(Main, :DistSSHRun)))
        @test loaded == false
    finally
        isempty(wids) || Distributed.rmprocs(wids)
        pack === nothing || rm(pack.directory; recursive = true, force = true)
        rm(proj; recursive = true, force = true)
    end
end

@testset "shipped-tree verify with a path dependency outside the project" begin
    parent = mktempdir()
    pack = nothing
    wids = Int[]
    try
        app = joinpath(parent, "nested", "app")
        dep = joinpath(parent, "Dep")
        mkpath(app)
        mkpath(joinpath(dep, "src"))
        dep_uuid = "22222222-2222-4222-8222-222222222222"
        write(
            joinpath(dep, "Project.toml"),
            "name = \"Dep\"\nuuid = \"$(dep_uuid)\"\nversion = \"0.1.0\"\n",
        )
        write(joinpath(dep, "src", "Dep.jl"), "module Dep\nend\n")
        write(
            joinpath(app, "Project.toml"),
            """
            [deps]
            Dep = "$(dep_uuid)"

            [sources]
            Dep = {path = "../../Dep"}
            """,
        )
        write(joinpath(app, "a.jl"), "1\n")
        _sync_test_project_manifest!(app)
        pack = DistSSHRun._pack_project_tree(app)
        @test pack.project_rel == "nested/app"
        rec = Dict{String, Any}(
            "mode" => "ship-tree",
            "project_rel" => pack.project_rel,
            "content_tree_hash" => pack.content_tree_hash,
            "content_file_digests" => Any[
                Dict{String, Any}("path" => p, "blob" => h) for (p, h) in pack.content_file_digests
            ],
            "executable_ship_rels" => pack.executable_ship_rels,
        )
        DistSSHRun._set_active_deploy_record!(rec)
        @test DistSSHRun.assert_controller_shipped_tree_current!(app) === nothing

        stage = joinpath(pack.directory, "stage")
        stage_app = joinpath(stage, "nested", "app")
        expr = DistSSHRun._worker_shipped_tree_verify_expr(rec)
        wids = Distributed.addprocs(1; exeflags = `--project=$(stage_app) --startup-file=no`)
        @test Distributed.remotecall_fetch(Core.eval, wids[1], Main, expr) === nothing

        # A change in the dependency is still an error on both sides.
        shipped = joinpath(stage, "Dep", "src", "Dep.jl")
        chmod(shipped, 0o644)
        write(shipped, "module Dep\nx = 1\nend\n")
        chmod(shipped, 0o444)
        @test_throws "mismatch on worker" Distributed.remotecall_fetch(
            Core.eval, wids[1], Main, expr,
        )
        write(joinpath(dep, "src", "Dep.jl"), "module Dep\nx = 1\nend\n")
        @test_throws "mismatch on controller" DistSSHRun.assert_controller_shipped_tree_current!(app)
    finally
        DistSSHRun._clear_active_deploy_record!()
        isempty(wids) || Distributed.rmprocs(wids)
        pack === nothing || rm(pack.directory; recursive = true, force = true)
        rm(parent; recursive = true, force = true)
    end
end

@testset "worker shipped-tree mode tamper names path" begin
    proj = mktempdir()
    pack = nothing
    wids = Int[]
    try
        write(joinpath(proj, "Project.toml"), "name = \"ModeTamper\"\n")
        _sync_test_project_manifest!(proj)
        write(joinpath(proj, "a.jl"), "1\n")
        pack = DistSSHRun._pack_project_tree(proj)
        stage = joinpath(pack.directory, "stage")
        rel = "a.jl"
        chmod(joinpath(stage, rel), 0o644)
        rows = Any[
            Dict{String, Any}("path" => p, "blob" => h) for (p, h) in pack.content_file_digests
        ]
        rec = Dict{String, Any}(
            "mode" => "ship-tree",
            "content_tree_hash" => pack.content_tree_hash,
            "content_file_digests" => rows,
            "executable_ship_rels" => pack.executable_ship_rels,
        )
        expr = DistSSHRun._worker_shipped_tree_verify_expr(rec)
        wids = Distributed.addprocs(1; exeflags = `--project=$stage --startup-file=no`)
        err = try
            Distributed.remotecall_fetch(Core.eval, wids[1], Main, expr)
            ""
        catch e
            sprint(showerror, e)
        end
        @test occursin("read-only violation", err)
        @test occursin(rel, err)
        @test count(rel, err) == 1
        hits = DistSSHRun.DistSSHShip.shipped_file_mode_violations(stage, [rel])
        @test hits == [rel]
        chmod(joinpath(stage, rel), 0o444)
        @test Distributed.remotecall_fetch(Core.eval, wids[1], Main, expr) === nothing
    finally
        isempty(wids) || Distributed.rmprocs(wids)
        pack === nothing || rm(pack.directory; recursive = true, force = true)
        rm(proj; recursive = true, force = true)
    end
end

@testset "controller shipped-tree drift provenance and message" begin
    proj = mktempdir()
    try
        write(joinpath(proj, "Project.toml"), "name = \"Drift\"\n")
        _sync_test_project_manifest!(proj)
        write(joinpath(proj, "a.jl"), "1\n")
        pack = DistSSHRun._pack_project_tree(proj)
        want = pack.content_tree_hash
        rows = Any[
            Dict{String, Any}("path" => p, "blob" => h) for (p, h) in pack.content_file_digests
        ]
        rec = Dict{String, Any}(
            "mode" => "ship-tree",
            "content_tree_hash" => want,
            "content_file_digests" => rows,
        )
        DistSSHRun._set_active_deploy_record!(rec)
        DistSSHRun._reset_run_provenance!(proj)
        write(joinpath(proj, "a.jl"), "2\n")
        out = with_kit_verbosity(:verbose) do
            mktemp() do _, io
                redirect_stdout(io) do
                    DistSSHRun.note_controller_shipped_tree_drift!(proj)
                end
                flush(io)
                seekstart(io)
                read(io, String)
            end
        end
        @test count("controller source tree changed after ship", out) == 1
        prov = DistSSHRun.assemble_provenance(proj)
        drift = prov["shipped_tree_drift"]
        @test drift["deployed"] == want
        @test drift["observed"] != want
        DistSSHRun._PROVENANCE_SHIPPED_TREE_DRIFT[] = nothing
        write(joinpath(proj, "a.jl"), "1\n")
        quiet = with_kit_verbosity(:verbose) do
            mktemp() do _, io
                redirect_stdout(io) do
                    DistSSHRun.note_controller_shipped_tree_drift!(proj)
                end
                flush(io)
                seekstart(io)
                read(io, String)
            end
        end
        @test isempty(quiet)
        prov2 = DistSSHRun.assemble_provenance(proj)
        @test !haskey(prov2, "shipped_tree_drift")
        DistSSHRun._note_provenance_shipped_tree_drift!("aaaa", "bbbb")
        DistSSHRun._reset_run_provenance!(proj)
        prov3 = DistSSHRun.assemble_provenance(proj)
        @test !haskey(prov3, "shipped_tree_drift")
        rm(pack.directory; recursive = true, force = true)
    finally
        DistSSHRun._clear_active_deploy_record!()
        DistSSHRun._PROVENANCE_SHIPPED_TREE_DRIFT[] = nothing
        rm(proj; recursive = true, force = true)
    end
end

@testset "the check uses the ship that the run selected" begin
    proj = mktempdir()
    ship_id = "20260101T000000Z-aaaaaa"
    try
        write(joinpath(proj, "Project.toml"), "name = \"Selected\"\n")
        _sync_test_project_manifest!(proj)
        write(joinpath(proj, "a.jl"), "1\n")
        pack = DistSSHRun._pack_project_tree(proj)
        rm(pack.directory; recursive = true, force = true)
        select!(hash; rel = "") = DistSSHRun._set_active_selection!(
            DistSSHRun.SourceSelection(
                :ship, ship_id, "/srv/app", "/srv/app/ships/$(ship_id)/src$(rel)",
                hash, ["child-1"],
            ),
        )
        # The record on the hosts names a later ship of other code.
        DistSSHRun._set_active_deploy_record!(
            Dict{String, Any}(
                "mode" => "ship-tree",
                "ship_id" => "20260102T000000Z-bbbbbb",
                "content_tree_hash" => "f"^40,
                "content_file_digests" => Any[Dict{String, Any}("path" => "b.jl", "blob" => "0"^40)],
            ),
        )
        select!(pack.content_tree_hash; rel = "/nested/app")
        @test DistSSHRun._selected_ship_record()["project_rel"] == "nested/app"
        select!(pack.content_tree_hash)
        rec = DistSSHRun._selected_ship_record()
        @test rec["ship_id"] == ship_id
        @test rec["content_tree_hash"] == pack.content_tree_hash
        @test rec["project_rel"] == "."
        @test !haskey(rec, "content_file_digests")
        @test DistSSHRun.assert_controller_shipped_tree_current!(proj) === nothing
        # The project is that ship, so its own list serves the check on the hosts.
        rec = DistSSHRun._selected_ship_record()
        @test DistSSHRun._deploy_content_file_digests(rec) == sort(pack.content_file_digests; by = first)

        # Results and logs of this run inside the project are not a change of the code.
        for d in ("out", "logs")
            mkpath(joinpath(proj, d))
            write(joinpath(proj, d, "x.txt"), "new\n")
        end
        dirs = (joinpath(proj, "out"), joinpath(proj, "logs"))
        @test DistSSHRun.assert_controller_shipped_tree_current!(proj; output_dirs = dirs) === nothing
        @test !DistSSHRun.note_controller_shipped_tree_drift!(proj; output_dirs = (dirs..., nothing))
        @test_throws "does not match this project" DistSSHRun.assert_controller_shipped_tree_current!(
            proj; output_dirs = dirs[1:1],
        )
        select!("e"^40)
        @test_throws "does not match this project" DistSSHRun.assert_controller_shipped_tree_current!(
            proj; output_dirs = dirs,
        )
    finally
        DistSSHRun._clear_active_deploy_record!()
        DistSSHRun._clear_active_selection!()
        DistSSHRun._PACKED_SHIP_FILES[] = nothing
        rm(proj; recursive = true, force = true)
    end
end

@testset "controller drift compares project root not path anchor" begin
    parent = mktempdir()
    proj = joinpath(parent, "ships", "rid", "src")
    try
        mkpath(proj)
        write(joinpath(parent, "Project.toml"), "name = \"AnchorKit\"\n")
        _sync_test_project_manifest!(parent)
        write(joinpath(proj, "Project.toml"), "name = \"AnchorDrift\"\n")
        _sync_test_project_manifest!(proj)
        write(joinpath(proj, "a.jl"), "1\n")
        pack = DistSSHRun._pack_project_tree(proj)
        rows = Any[
            Dict{String, Any}("path" => p, "blob" => h) for (p, h) in pack.content_file_digests
        ]
        rec = Dict{String, Any}(
            "mode" => "ship-tree",
            "content_tree_hash" => pack.content_tree_hash,
            "content_file_digests" => rows,
        )
        DistSSHRun._set_active_deploy_record!(rec)
        quiet_proj = with_kit_verbosity(:verbose) do
            mktemp() do _, io
                redirect_stdout(io) do
                    DistSSHRun.note_controller_shipped_tree_drift!(proj)
                end
                flush(io)
                seekstart(io)
                read(io, String)
            end
        end
        false_anchor = with_kit_verbosity(:verbose) do
            mktemp() do _, io
                redirect_stdout(io) do
                    DistSSHRun.note_controller_shipped_tree_drift!(parent)
                end
                flush(io)
                seekstart(io)
                read(io, String)
            end
        end
        @test isempty(quiet_proj)
        @test occursin("controller source tree changed after ship", false_anchor)
        write(joinpath(proj, "a.jl"), "2\n")
        msg_proj = with_kit_verbosity(:verbose) do
            mktemp() do _, io
                redirect_stdout(io) do
                    DistSSHRun.note_controller_shipped_tree_drift!(proj)
                end
                flush(io)
                seekstart(io)
                read(io, String)
            end
        end
        @test occursin("controller source tree changed after ship", msg_proj)
        rm(pack.directory; recursive = true, force = true)
    finally
        DistSSHRun._clear_active_deploy_record!()
        DistSSHRun._PROVENANCE_SHIPPED_TREE_DRIFT[] = nothing
        rm(parent; recursive = true, force = true)
    end
end

@testset "worker shipped-tree mode tamper without executable_ship_rels" begin
    proj = mktempdir()
    pack = nothing
    wids = Int[]
    try
        write(joinpath(proj, "Project.toml"), "name = \"ModeTamperNoExec\"\n")
        _sync_test_project_manifest!(proj)
        write(joinpath(proj, "a.jl"), "1\n")
        pack = DistSSHRun._pack_project_tree(proj)
        stage = joinpath(pack.directory, "stage")
        rel = "a.jl"
        chmod(joinpath(stage, rel), 0o644)
        rows = Any[
            Dict{String, Any}("path" => p, "blob" => h) for (p, h) in pack.content_file_digests
        ]
        rec = Dict{String, Any}(
            "mode" => "ship-tree",
            "content_tree_hash" => pack.content_tree_hash,
            "content_file_digests" => rows,
        )
        expr = DistSSHRun._worker_shipped_tree_verify_expr(rec)
        wids = Distributed.addprocs(1; exeflags = `--project=$stage --startup-file=no`)
        err = try
            Distributed.remotecall_fetch(Core.eval, wids[1], Main, expr)
            ""
        catch e
            sprint(showerror, e)
        end
        @test occursin("read-only violation", err)
        @test occursin(rel, err)
    finally
        isempty(wids) || Distributed.rmprocs(wids)
        pack === nothing || rm(pack.directory; recursive = true, force = true)
        rm(proj; recursive = true, force = true)
    end
end
