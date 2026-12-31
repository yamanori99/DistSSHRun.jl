using Test

# Every ssh command is built in `lib/DistSSHBase/src/ssh/ssh.jl`, which adds the
# options that keep it non-interactive. No other source file writes an
# `["ssh", ...]` argv or sets BatchMode.

@testset "ssh argv is built in one place" begin
    root = normpath(_test_root(), "..")
    builder = joinpath("lib", "DistSSHBase", "src", "ssh", "ssh.jl")
    # Hints that show the user a command to type.
    hints = (joinpath("lib", "DistSSHBase", "src", "hosts", "hosts.jl"),)
    trees = [joinpath(root, "src"); [joinpath(root, "lib", p, "src") for p in readdir(joinpath(root, "lib"))]]
    raw_argv = r"\[\s*\"ssh\""
    scanned = String[]
    for tree in filter(isdir, trees), (dir, _, files) in walkdir(tree)
        for file in filter(endswith(".jl"), files)
            rel = relpath(joinpath(dir, file), root)
            push!(scanned, rel)
            rel == builder && continue
            src = read(joinpath(dir, file), String)
            @test (rel, count(raw_argv, src)) == (rel, 0)
            (rel in hints || "messages" in splitpath(rel)) && continue
            @test (rel, count(r"batchmode"i, src)) == (rel, 0)
        end
    end
    @test builder in scanned
    @test occursin(raw_argv, "x = [\"ssh\", host]")
end
