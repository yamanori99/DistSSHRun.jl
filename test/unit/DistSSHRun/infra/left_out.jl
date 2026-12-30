using Test

@testset "files that a ship leaves out" begin
    mktempdir() do d
        root = joinpath(d, "proj")
        for dir in ("scripts", "src", "data", joinpath("sub", "deep"), "out", ".distssh", ".vscode")
            mkpath(joinpath(root, dir))
        end
        write(
            joinpath(root, ".gitignore"),
            "params.txt\ndata/\n*.log\nout/\nsub/deep/x.csv\n.distssh/\n.vscode/\nManifest.toml\n*.cov\ninputs.bin\n",
        )
        for name in (
                "params.txt", "a.log", "Manifest.toml", "f.jl.cov", "inputs.bin", "kept.txt",
                joinpath("data", "one.csv"), joinpath("sub", "deep", "x.csv"), joinpath("out", "kit.hosts"),
            )
            write(joinpath(root, name), "1")
        end
        write(joinpath(root, "Project.toml"), "name = \"P\"\n")
        write(joinpath(root, ".distssh", "inputs.toml"), "[[inputs]]\nname = \"i\"\npath = \"inputs.bin\"\n")
        script = joinpath(root, "scripts", "job.jl")
        write(script, "println(1)\n")

        left = DistSSHRun._left_out_of_ship(root)
        @test left == ["a.log", "data/", "params.txt", "sub/deep/x.csv"]
        # Nothing that is named is in the ship, and nothing in the ship is named.
        sent = DistSSHRun.ship_send_list(root)
        @test isempty(intersect(rstrip.(left, '/'), sent))
        @test "kept.txt" in sent

        said(; kw...) = first(_capture_stdio((_, _) -> DistSSHRun.warn_left_out_of_ship(root; kw...)))
        @test said(; script = script) ==
            "Not sent to the hosts, because of .gitignore: a.log, data/, params.txt, sub/deep/x.csv\n"

        # The script, or a file in `src/`, names one.
        write(script, "p = isfile(\"params.txt\") ? read(\"params.txt\", String) : \"1.0\"\n")
        msg = said(; script = script)
        @test occursin("the code names it: params.txt (and 3 that the code does not name).", msg)
        @test occursin(".distssh/inputs.toml", msg)
        write(joinpath(root, "src", "P.jl"), "module P\nf() = readdir(\"data\")\nend\n")
        @test occursin("the code names it: data/ (and 3 ", said())

        # Many files: the first ones and the number.
        for i in 1:9
            write(joinpath(root, "z$(i).log"), "1")
        end
        write(script, "println(1)\n")
        rm(joinpath(root, "src", "P.jl"))
        @test said(; script = script) ==
            "Not sent to the hosts, because of .gitignore: a.log, data/, params.txt, sub/deep/x.csv, z1.log, and 8 more\n"

        write(joinpath(root, ".gitignore"), "")
        @test said(; script = script) == ""
    end
end

@testset "files that git ignores and a ship carries" begin
    mktempdir() do d
        top = realpath(d)
        root = joinpath(top, "proj")
        for dir in (joinpath("src"), "build", "nested")
            mkpath(joinpath(root, dir))
        end
        write(joinpath(root, "Project.toml"), "name = \"Gx\"\nuuid = \"11111111-1111-4111-8111-111111111111\"\nversion = \"0.1.0\"\n")
        _sync_test_project_manifest!(root)
        write(joinpath(root, "src", "Gx.jl"), "module Gx end\n")
        names = (".env", "above.txt", "local.txt", "x.log", "kept.txt", joinpath("build", "o"), joinpath("nested", "above.txt"))
        for name in names
            write(joinpath(root, name), "1")
        end
        write(joinpath(root, ".gitignore"), "Build/\nManifest.toml\n")
        packed(f) = begin
            pack = DistSSHRun._pack_project_tree(root)
            try
                f(pack)
            finally
                rm(pack.directory; recursive = true, force = true)
            end
        end
        said() = first(_capture_stdio((_, _) -> packed(DistSSHRun.warn_sent_though_git_ignores)))
        # No repository: nothing to compare with.
        withenv("GIT_CEILING_DIRECTORIES" => dirname(top)) do
            @test said() == ""
        end

        quiet(cmd) = run(pipeline(cmd; stdout = devnull, stderr = devnull))
        quiet(`git -C $top init -q`)
        quiet(`git -C $(joinpath(root, "nested")) init -q`)
        write(joinpath(top, "global"), ".env\n.DS_Store\n")
        write(joinpath(root, ".DS_Store"), "1")
        quiet(`git -C $top config core.excludesFile $(joinpath(top, "global"))`)
        quiet(`git -C $top config core.ignoreCase true`)
        write(joinpath(top, ".gitignore"), "above.txt\n")
        mkpath(joinpath(top, ".git", "info"))
        write(joinpath(top, ".git", "info", "exclude"), "local.txt\n*.log\n")
        # The rules of the repository around a file count, so not `nested/above.txt`.
        @test packed(DistSSHRun._sent_though_git_ignores) == [
            ".env" => joinpath(top, "global") * ":1",
            "above.txt" => ".gitignore:1",
            "build/o" => "proj/.gitignore:1",
            "local.txt" => ".git/info/exclude:1",
            "x.log" => ".git/info/exclude:2",
        ]
        # `.env` is named once, by the other line.
        @test occursin("carries files that git ignores here: above.txt (.gitignore:1), build/o", said())
        secrets() = first(_capture_stdio((_, _) -> packed(DistSSHRun.warn_secret_names_sent)))
        @test occursin("usual for passwords or private keys: .env. To keep", secrets())
        for name in (".env.local", ".env.example", "server.PEM", "id_ed25519", "id_ed25519.pub", "id_map.jl", "keys.jl")
            write(joinpath(root, "nested", name), "1")
        end
        @test packed(DistSSHRun._secret_names_sent) ==
            [".env", "nested/.env.local", "nested/id_ed25519", "nested/server.PEM"]
        rm.(joinpath.(root, "nested", (".env.local", "server.PEM", "id_ed25519")))
        # A tracked file is not ignored.
        quiet(`git -C $root add -f .env`)
        @test first.(packed(DistSSHRun._sent_though_git_ignores)) == ["above.txt", "build/o", "local.txt", "x.log"]
        # Named in the project, a file is not sent, so there is nothing to say.
        write(joinpath(root, ".gitignore"), "build/\nManifest.toml\nabove.txt\nlocal.txt\n*.log\n.env\n")
        @test said() == ""
        @test secrets() == ""

        special() = first(_capture_stdio((_, _) -> DistSSHRun.warn_special_files_left_out(root)))
        @test special() == ""
        quiet(`mkfifo $(joinpath(root, "pipe"))`)
        @test special() == "Not sent to the hosts, because it is not a regular file: pipe\n"
    end
end
