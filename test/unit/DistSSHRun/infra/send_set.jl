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
