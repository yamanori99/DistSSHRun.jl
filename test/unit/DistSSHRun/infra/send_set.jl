using Test

# Oracle: the full file set that DistSSHShip selects for a ship and that
# `git_send_list` returns, for one tree with a negated pattern, a
# directory-only pattern, a nested `.gitignore`, and file names with symbols.
# Both lists are compared as sets; `selected_paths` also includes ancestor
# directories, and so does `git_send_list`.

function _send_set_tree!(root)
    w(rel, s = "x\n") = (p = joinpath(root, rel); mkpath(dirname(p)); write(p, s))
    w("Project.toml", "name = \"SendSet\"\n")
    w(".gitignore", "*.log\n!keep.log\nbuild/\ndata/*\n!data/keep.csv\ncache\n")
    w("src/SendSet.jl", "module SendSet end\n")
    w("run.log"); w("keep.log")
    w("build/out.o"); w("src/build/gen.jl")
    w("data/a.csv"); w("data/keep.csv")
    w("cache"); w("sub/cache/x.txt")
    w("sub/.gitignore", "*.tmp\n!important.tmp\nlocal/\n")
    w("sub/a.tmp"); w("sub/important.tmp"); w("sub/local/x.jl"); w("sub/b.jl")
    w("sub/deep/c.tmp"); w("sub/deep/d.jl")
    w("names/a b.txt"); w("names/weird#\$&(1).jl"); w("names/ü.txt"); w("names/!bang.txt"); w("names/[x].txt"); w("names/-dash.txt")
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
