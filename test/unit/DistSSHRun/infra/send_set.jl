using Test

# Oracle: the full file set that DistSSHShip selects for a ship and that
# `git_send_list` returns, for one tree with a negated pattern, a
# directory-only pattern, a nested `.gitignore`, and file names with symbols.
# Both lists are compared as sets; `selected_paths` also includes ancestor
# directories, and so does `git_send_list`.

function _send_set_tree!(root)
    files = [
        "Project.toml" => "name = \"SendSet\"\n",
        ".gitignore" => "*.log\n!keep.log\nbuild/\ndata/*\n!data/keep.csv\ncache\n",
        "src/SendSet.jl" => "module SendSet end\n",
        "run.log" => "x\n",
        "keep.log" => "x\n",
        "build/out.o" => "x\n",
        "src/build/gen.jl" => "x\n",
        "data/a.csv" => "x\n",
        "data/keep.csv" => "x\n",
        "cache" => "x\n",
        "sub/cache/x.txt" => "x\n",
        "sub/.gitignore" => "*.tmp\n!important.tmp\nlocal/\n",
        "sub/a.tmp" => "x\n",
        "sub/important.tmp" => "x\n",
        "sub/local/x.jl" => "x\n",
        "sub/b.jl" => "x\n",
        "sub/deep/c.tmp" => "x\n",
        "sub/deep/d.jl" => "x\n",
        "names/a b.txt" => "x\n",
        "names/weird#\$&(1).jl" => "x\n",
        "names/ü.txt" => "x\n",
        "names/!bang.txt" => "x\n",
        "names/[x].txt" => "x\n",
        "names/-dash.txt" => "x\n",
    ]
    for (rel, text) in files
        path = joinpath(root, rel)
        mkpath(dirname(path))
        write(path, text)
    end
    return nothing
end

@testset "send file set" begin
    expected = Set(
        [
            ".gitignore",
            "Project.toml",
            "data",
            "data/keep.csv",
            "keep.log",
            "names",
            "names/!bang.txt",
            "names/-dash.txt",
            "names/[x].txt",
            "names/a b.txt",
            "names/weird#\$&(1).jl",
            "names/ü.txt",
            "src",
            "src/SendSet.jl",
            "sub",
            "sub/.gitignore",
            "sub/b.jl",
            "sub/deep",
            "sub/deep/d.jl",
            "sub/important.tmp",
        ],
    )
    _with_tempdir() do tmp
        root = realpath(tmp)
        _send_set_tree!(root)
        shipped = DistSSHRun.DistSSHShip.selected_paths(root)
        @test issorted(shipped)
        @test Set(shipped) == expected
        @test length(shipped) == length(expected)

        git = Sys.which("git")
        @test git !== nothing
        run(`$git -C $root init --quiet`)
        run(`$git -C $root -c user.email=t@t.t -c user.name=t add -A`)
        run(`$git -C $root -c user.email=t@t.t -c user.name=t commit --quiet -m init`)
        listed = DistSSHRun.git_send_list(root, DistSSHRun.resolve_pkg_env(root))
        @test Set(listed) == expected
        @test length(listed) == length(expected)
        @test Set(DistSSHRun.DistSSHShip.selected_paths(root)) == expected
    end
end

# Oracle: which rule files and git settings decide the ship list. The tree is
# listed once without `.git` and once as a repository that has a tracked file
# named by `.gitignore`, `.git/info/exclude`, `core.excludesFile`, and
# `core.ignoreCase`. Both lists must be the same.

function _send_rule_tree!(root)
    files = [
        "Project.toml" => "name = \"SendRule\"\n",
        ".gitignore" => join(
            [
                "# comment",
                "",
                "\\#hash",
                "\\!bang",
                "trailing.txt   ",
                "Upper/",
                "/anchored.txt",
                "mid/only.txt",
                "**/deep.txt",
                "gen/**",
                "star/*/x.txt",
                "[ab].dat",
                "[!z].bin",
                "one?.txt",
                "closed/",
                "!closed/keep.txt",
                "linkdir/",
                "linkany",
                "LocalPreferences.toml",
                "tracked.txt",
            ], "\n",
        ) * "\n",
        "#hash" => "x\n",
        "!bang" => "x\n",
        "trailing.txt" => "x\n",
        "upper/case.txt" => "x\n",
        "anchored.txt" => "x\n",
        "sub/anchored.txt" => "x\n",
        "mid/only.txt" => "x\n",
        "sub/mid/only.txt" => "x\n",
        "deep.txt" => "x\n",
        "sub/a/deep.txt" => "x\n",
        "gen/a/b.txt" => "x\n",
        "star/a/x.txt" => "x\n",
        "star/a/b/x.txt" => "x\n",
        "a.dat" => "x\n",
        "c.dat" => "x\n",
        "y.bin" => "x\n",
        "z.bin" => "x\n",
        "one1.txt" => "x\n",
        "one12.txt" => "x\n",
        "closed/keep.txt" => "x\n",
        "LocalPreferences.toml" => "x = 1\n",
        "tracked.txt" => "x\n",
        "excluded.txt" => "x\n",
        "global.txt" => "x\n",
        "above.txt" => "x\n",
        ".hidden" => "x\n",
        ".distssh/go/state.txt" => "x\n",
        "sub/.distsshkit/state.txt" => "x\n",
        "nested/kept.txt" => "x\n",
        "nested/deep.txt" => "x\n",
        "target/file.txt" => "x\n",
        "override/.gitignore" => "!deep.txt\n*.txt\n!deep.txt\n",
        "override/deep.txt" => "x\n",
        "override/other.txt" => "x\n",
    ]
    for (rel, text) in files
        path = joinpath(root, rel)
        mkpath(dirname(path))
        write(path, text)
    end
    mkpath(joinpath(root, "empty"))
    # `linkdir/` matches directories only, and git does not treat a symlink as one.
    symlink("target", joinpath(root, "linkdir"))
    symlink("target", joinpath(root, "linkany"))
    symlink("missing", joinpath(root, "dangling"))
    return nothing
end

@testset "send file set: rule files and git settings" begin
    expected = [
        ".gitignore",
        ".hidden",
        "Project.toml",
        "above.txt",
        "c.dat",
        "dangling",
        "empty",
        "excluded.txt",
        "gen",
        "global.txt",
        "linkdir",
        "mid",
        "nested",
        "nested/kept.txt",
        "one12.txt",
        "override",
        "override/.gitignore",
        "override/deep.txt",
        "star",
        "star/a",
        "star/a/b",
        "star/a/b/x.txt",
        "sub",
        "sub/a",
        "sub/anchored.txt",
        "sub/mid",
        "sub/mid/only.txt",
        "target",
        "target/file.txt",
        "upper",
        "upper/case.txt",
        "z.bin",
    ]
    _with_tempdir() do tmp
        base = realpath(tmp)
        write(joinpath(base, ".gitignore"), "above.txt\n")
        root = joinpath(base, "project")
        mkpath(root)
        _send_rule_tree!(root)
        @test DistSSHRun.DistSSHShip.selected_paths(root) == expected

        git = Sys.which("git")
        @test git !== nothing
        run(`$git -C $root init --quiet`)
        run(`$git -C $(joinpath(root, "nested")) init --quiet`)
        run(`$git -C $root add --force tracked.txt`)
        run(`$git -C $root -c user.email=t@t.t -c user.name=t commit --quiet -m init`)
        mkpath(joinpath(root, ".git", "info"))
        write(joinpath(root, ".git", "info", "exclude"), "excluded.txt\n")
        write(joinpath(base, "global_ignore"), "global.txt\n")
        run(`$git -C $root config core.excludesFile $(joinpath(base, "global_ignore"))`)
        run(`$git -C $root config core.ignoreCase true`)
        @test DistSSHRun.DistSSHShip.selected_paths(root) == expected
    end
end
