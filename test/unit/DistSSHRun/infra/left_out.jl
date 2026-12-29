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
