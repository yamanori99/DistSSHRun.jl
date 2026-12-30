using Test

# Oracle: which paths belong to a git repository, and where a copy may go. No SSH.
# The ways to collect are in `core/drive/collect_tree.jl`.

@testset "git repositories among results" begin
    sha = "0123456789abcdef0123456789abcdef01234567"

    @testset "names" begin
        for name in (".git", ".GIT", ".Git", ".git.", ".git ", ".git . .", "git~1", "GIT~1", ".g\u200cit", "\ufeff.git")
            @test DistSSHRun._is_git_name(name)
            @test DistSSHRun._git_part_of_rel("a/$name/config") == "a/$name"
            @test DistSSHRun._git_part_of_rel(name) == name
        end
        for name in ("git", ".gitignore", ".github", ".git2", "a.git", "結果", "", ".g\xffit", "\xff")
            @test !DistSSHRun._is_git_name(name)
            @test DistSSHRun._git_part_of_rel("a/$name/config") === nothing
        end
    end

    @testset "HEAD" begin
        _with_tempdir() do dir
            holds(name, text) = (write(joinpath(dir, name), text); DistSSHRun._is_git_head(joinpath(dir, name)))
            for text in ("ref: refs/heads/main\n", "ref:refs/heads/main", "REF: x", sha, uppercase(sha), sha * "0"^24, sha * " more")
                @test holds("HEAD", text)
            end
            for text in ("", "ref", "a table with a head\n", sha[1:39], "1.0,2.0\n"^20)
                @test !holds("HEAD", text)
            end
            @test holds("Head.", sha)
            @test holds("HE\u200cAD", sha)
            @test !holds("HEAD.csv", sha)
            rm(joinpath(dir, "HEAD"); force = true)
            symlink("nowhere", joinpath(dir, "HEAD"))
            @test DistSSHRun._is_git_head(joinpath(dir, "HEAD"))
        end
    end

    @testset "an extracted tree" begin
        _with_tempdir() do dir
            put(rel, text) = (mkpath(dirname(joinpath(dir, rel))); write(joinpath(dir, rel), text))
            put("r.txt", "1")
            put("a/b/r.txt", "2")
            put("a/.git/config", "x")
            put("a/worktree/.git", "gitdir: ../.git")
            put("bare/HEAD", "ref: refs/heads/main\n")
            put("bare/config", "x")
            put("notes/HEAD", "my notes")
            symlink("a/b", joinpath(dir, "link"))
            removed = DistSSHRun._remove_git_from_results!(dir)
            @test sort(removed) == ["a/.git", "a/worktree/.git", "bare/HEAD"]
            @test sort(DistSSHRun._extracted_rel_paths(dir)) ==
                ["a/b/r.txt", "a/worktree", "bare/config", "link", "notes/HEAD", "r.txt"]
            @test DistSSHRun._without_removed(["a/.git/config", "a/.gitx", "r.txt"], removed) == ["a/.gitx", "r.txt"]
        end
    end

    @testset "a repository of this machine is not written to" begin
        _with_tempdir() do top
            root = mkpath(joinpath(top, "out"))
            mkpath(joinpath(root, ".git"))
            mkpath(joinpath(root, "mine", "hooks"))
            write(joinpath(root, "mine", "HEAD"), "ref: refs/heads/main\n")
            mkpath(joinpath(root, "sub"))
            symlink(joinpath("..", ".git"), joinpath(root, "sub", "x"))
            at(rel) = DistSSHRun._dest_repository(root, rel)
            real = realpath(root)
            @test at("sub/x/config") == joinpath(real, ".git")
            @test at("mine/config") == joinpath(real, "mine")
            @test at("mine/hooks/a") == joinpath(real, "mine")
            @test at("r.txt") === nothing
            @test at("sub/new/r.txt") === nothing
            @test DistSSHRun._dest_repository(joinpath(root, "mine"), "r.txt") == joinpath(real, "mine")
            # Nothing is written to a folder above the root.
            inner = mkpath(joinpath(root, "mine", "worktree"))
            @test DistSSHRun._dest_repository(inner, "r.txt") === nothing
            @test DistSSHRun._dest_repository(joinpath(top, "new"), "r.txt") === nothing

            from = mkpath(joinpath(top, "from"))
            for rel in ("sub/x/config", "mine/config", "r.txt")
                mkpath(dirname(joinpath(from, rel)))
                write(joinpath(from, rel), "new")
            end
            err = try
                DistSSHRun._copy_pulled_rels!(from, root, ["sub/x/config", "mine/config", "r.txt"])
                ""
            catch e
                sprint(showerror, e)
            end
            @test occursin("2 file(s) were not copied", err)
            @test occursin("is a git repository on this machine", err)
            @test !ispath(joinpath(root, ".git", "config"))
            @test !ispath(joinpath(root, "mine", "config"))
            @test read(joinpath(root, "r.txt"), String) == "new"
        end
    end

    @testset "the line about what stayed" begin
        line = DistSSHRun._git_left_out_line("host1", ["b/.git", "a/.git", "b/.git"])
        @test line == "Not copied from host1, because it belongs to a git repository: \"a/.git\", \"b/.git\""
        @test endswith(DistSSHRun._git_left_out_line("host1", ["$i/.git" for i in 1:7]), ", and 2 more")
        @test occursin("\\e", DistSSHRun._git_left_out_line("host1", ["\e[2J/.git"]))
    end
end
