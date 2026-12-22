using Test

@testset "remote" begin
    @test DistSSHBase.ssh_addprocs_machine("dev@host1") == "dev@host1"
    @test DistSSHBase.ssh_addprocs_machine("  alice@h  ") == "alice@h"

    @test DistSSHBase.normalize_git_clone_url("https://github.com/org/App.jl.git") ==
        "git@github.com:org/App.jl.git"
    @test DistSSHBase.normalize_git_clone_url("git@github.com:org/App.jl.git") ==
        "git@github.com:org/App.jl.git"

    @test DistSSHBase.default_remote_project_path("/Users/z/GitHub/MyApp.jl") ==
        joinpath("~", "GitHub", "MyApp.jl")

    withenv(
        "DISTSSH_REMOTE_PROJECT_ROOT" => nothing,
    ) do
        @test DistSSHBase.resolve_remote_project_root("/Users/z/GitHub/MyApp.jl") ==
            joinpath("~", "GitHub", "MyApp.jl")
    end
    withenv(
        "DISTSSH_REMOTE_PROJECT_ROOT" => "/Volumes/shared/MyApp.jl",
    ) do
        @test DistSSHBase.resolve_remote_project_root("/Users/z/GitHub/MyApp.jl") ==
            "/Volumes/shared/MyApp.jl"
    end
    @test DistSSHBase.resolve_remote_project_root(
        "/Users/z/GitHub/MyApp.jl";
        cli_override = "~/work/MyApp.jl",
    ) == "~/work/MyApp.jl"
    @test DistSSHBase.remote_env_project_root("~/jobs/abc") == "~/jobs/abc"
    @test DistSSHBase.remote_env_project_root("~/.distsshkitqueue/jobs/x") ==
        "~/.distsshkitqueue/jobs/x"
    @test DistSSHBase.remote_env_project_root("/remote/App.jl") ==
        DistSSHBase.canonical_local_path("/remote/App.jl")
    withenv(
        "DISTSSH_REMOTE_PROJECT_ROOT" => "/Volumes/shared/MyApp.jl",
    ) do
        @test DistSSHBase.resolve_remote_project_root(
            "/Users/z/GitHub/MyApp.jl";
            cli_override = "~/work/MyApp.jl",
        ) == "~/work/MyApp.jl"
        @test DistSSHBase.remote_deploy_root(
            "/Users/z/GitHub/MyApp.jl";
            cli_override = "~/work/MyApp.jl",
        ) == "~/work/MyApp.jl"
    end
    # Remote `~` is a layout string; local expanduser must not rewrite it.
    @test DistSSHBase.default_remote_project_path("/Users/z/GitHub/MyApp.jl") ==
        joinpath("~", "GitHub", "MyApp.jl")
    @test !startswith(
        DistSSHBase.default_remote_project_path("/Users/z/GitHub/MyApp.jl"),
        expanduser("~"),
    )

    @test DistSSHBase.local_dir_from_remote_mirror(
        "/Volumes/r/MyRepo/data/sweep/slug/20260101_120000",
        "/Volumes/r/MyRepo",
        "/Users/z/MyRepo",
    ) == joinpath("/Users/z/MyRepo", "data", "sweep", "slug", "20260101_120000") |> abspath
    @test_throws ArgumentError DistSSHBase.local_dir_from_remote_mirror(
        "~/r/MyRepo/data",
        "~/r/MyRepo",
        "/Users/z/MyRepo",
    )
    @test_throws ArgumentError DistSSHBase.local_dir_from_remote_mirror(
        "/Volumes/r/MyRepo/data",
        "~/r/MyRepo",
        "/Users/z/MyRepo",
    )

    @test DistSSHBase.resolve_remote_abs_path_on_host("host", "/data/MyRepo") == "/data/MyRepo"
    let missing = DistSSHBase._remote_abs_path_resolve_shell("~/distsshkit-e2e-tilde/output")
        @test occursin("printf", missing)
        @test !occursin("else exit 1; fi", missing)
    end
    let abs = DistSSHBase._remote_abs_path_resolve_shell("/data/MyRepo/output")
        @test occursin("else exit 1; fi", abs)
        @test !occursin("printf", abs)
    end
    let spaced = "~/Repo With Spaces/output"
        word = DistSSHBase._remote_shell_path_word(spaced)
        @test startswith(word, "~/")
        @test word != Base.shell_escape(spaced)
        @test occursin(Base.shell_escape("Repo With Spaces/output"), word)
        sh = DistSSHBase._remote_abs_path_resolve_shell(spaced)
        @test occursin("printf", sh)
        @test occursin(word, sh)
    end

    @test DistSSHBase.remote_layout_path(
        "/Users/z/MyRepo/data/out",
        "/Users/z/MyRepo",
    ) == joinpath("~", "z", "MyRepo", "data", "out")
    withenv(
        "DISTSSH_REMOTE_PROJECT_ROOT" => "/Volumes/z/clone/MyRepo",
    ) do
        @test DistSSHBase.remote_layout_path(
            "/Users/z/MyRepo/data/sweep/x/ts",
            "/Users/z/MyRepo",
        ) == joinpath("/Volumes/z/clone/MyRepo", "data", "sweep", "x", "ts") |> abspath
    end
    withenv(
        "DISTSSH_REMOTE_PROJECT_ROOT" => "~/work/MyRepo",
    ) do
        @test DistSSHBase.remote_layout_path(
            "/Users/z/MyRepo/demos/with_kit",
            "/Users/z/MyRepo",
        ) == joinpath("~/work/MyRepo", "demos", "with_kit")
    end
    @test DistSSHBase.remote_layout_path(
        "/Users/z/other/file",
        "/Users/z/MyRepo",
    ) == "/Users/z/other/file"

    @testset "ensure_remote_abs_path" begin
        @test DistSSHBase.ensure_remote_abs_path("host", "/home/dev/App") == "/home/dev/App"
        @test DistSSHBase.ensure_remote_abs_path("host", "") === nothing
        @test DistSSHBase.ensure_remote_abs_path("host", "   ") === nothing
    end

    @testset "resolve_host_path_abs" begin
        _with_tempdir() do tmp
            p = DistSSHBase.canonical_local_path(tmp)
            @test DistSSHBase.resolve_host_project_abs("parent", p) == p
            withenv(
                "DISTSSH_REMOTE_PROJECT_ROOT" => "/Volumes/z/clone/MyRepo",
            ) do
                @test DistSSHBase.resolve_host_project_abs("host", p) == "/Volumes/z/clone/MyRepo"
            end
        end
    end

    withenv(
        "DISTSSH_SSH_OPTS" => nothing,
        "DISTSSH_WAIT_SSH_CONNECT" => nothing,
        "DISTSSH_WAIT_PEER_SILENT" => nothing,
    ) do
        opts = DistSSHBase.build_ssh_opts()
        @test "-o" in opts
        @test "BatchMode=yes" in opts
        @test "ExitOnForwardFailure=yes" in opts
        @test "RequestTTY=no" in opts
        @test "ConnectTimeout=10" in opts
        @test "ServerAliveInterval=60" in opts
        @test "ServerAliveCountMax=10" in opts
        @test DistSSHBase.ssh_opts() == String.(opts)
        tty = DistSSHBase.ssh_opts(; request_tty = true)
        @test !("RequestTTY=no" in tty)
        @test "BatchMode=yes" in tty
        @test DistSSHBase.build_ssh_opts(; request_tty = true) == tty
        @test DistSSHBase.ssh_opts(; request_tty = false) == DistSSHBase.ssh_opts()
    end
    withenv(
        "DISTSSH_SSH_OPTS" => nothing,
        "DISTSSH_WAIT_SSH_CONNECT" => "0.4",
        "DISTSSH_WAIT_PEER_SILENT" => "0",
    ) do
        opts = DistSSHBase.build_ssh_opts()
        @test "ConnectTimeout=1" in opts
        @test "ServerAliveInterval=60" in opts
        @test "ServerAliveCountMax=10" in opts
    end
    withenv(
        "DISTSSH_SSH_OPTS" => "-o Foo=bar -o Baz=qux",
    ) do
        opts = DistSSHBase.build_ssh_opts()
        @test "BatchMode=yes" in opts
        @test "Foo=bar" in opts
        @test "Baz=qux" in opts
    end
    withenv(
        "DISTSSH_SSH_OPTS" => "-F /tmp/ssh_config",
    ) do
        opts = DistSSHBase.ssh_opts()
        @test opts[1:2] == ["-F", "/tmp/ssh_config"]
        @test "BatchMode=yes" in opts
    end
    withenv(
        "DISTSSH_SSH_OPTS" => "-o ConnectTimeout=99",
    ) do
        opts = DistSSHBase.build_ssh_opts()
        @test first(opts) == "-o"
        @test opts[2] == "ConnectTimeout=99"
        @test count(kv -> kv == "ConnectTimeout=10", opts) == 0
        @test "BatchMode=yes" in opts
    end
    withenv(
        "DISTSSH_SSH_OPTS" => "-o BatchMode=no",
    ) do
        @test_throws ArgumentError DistSSHBase.build_ssh_opts()
    end

    @testset "DISTSSH_SSH_OPTS stays non-interactive in every spelling" begin
        refused = (
            "-oBatchMode=no", "-o 'BatchMode no'", "-o 'BatchMode = no'", "-o batchmode=no",
            "-o '\"BatchMode\" no'", "-o BatchMode=", "-o BatchMode", "-voBatchMode=no", "-vo BatchMode=no",
            "-o RequestTTY=force", "-oRequestTTY=yes", "-o 'requesttty auto'",
            "-t", "-tt", "-vt", "-tv",
        )
        accepted = (
            "-o BatchMode=yes", "-oBatchMode=yes", "-o 'BatchMode yes'", "-o batchmode=YES",
            "-o RequestTTY=no", "-oRequestTTY=no", "-T", "-v", "-l tt", "-i /tmp/-t", "-J t@jump", "-p 2200",
        )
        # Alone, after one token, and after a flag with a value.
        for before in ("", "-v ", "-l me ", "-v -l me ")
            for opt in refused
                withenv("DISTSSH_SSH_OPTS" => before * opt) do
                    @test_throws "requires non-interactive SSH" DistSSHBase.build_ssh_opts()
                end
            end
            for opt in accepted
                withenv("DISTSSH_SSH_OPTS" => before * opt) do
                    argv = DistSSHBase.build_ssh_opts()
                    options = DistSSHBase._parse_ssh_opts(argv).options
                    @test [lowercase(v) for (k, v) in options if k == "batchmode"] == ["yes"]
                    @test [lowercase(v) for (k, v) in options if k == "requesttty"] == ["no"]
                    if Sys.which("ssh") !== nothing
                        # What OpenSSH itself makes of the argv.
                        shown = readchomp(
                            pipeline(`ssh -F /dev/null $argv -G -- kit-opts.invalid`; stderr = devnull)
                        )
                        @test occursin(r"^batchmode yes$"m, shown)
                        @test occursin(r"^requesttty (no|false)$"m, shown)
                    end
                end
            end
        end
        # A user value replaces the default, whatever its spelling.
        withenv("DISTSSH_SSH_OPTS" => "-v -oConnectTimeout=99") do
            argv = DistSSHBase.build_ssh_opts()
            @test !("ConnectTimeout=10" in argv)
        end
    end

    @testset "git_work_tree" begin
        _with_tempdir() do tmp
            @test DistSSHBase.git_work_tree(tmp) === nothing
        end
        _with_tempdir() do tmp
            stub_bin = joinpath(tmp, "bin")
            mkpath(stub_bin)
            write(joinpath(stub_bin, "git"), "#!/bin/sh\nexit 1\n")
            chmod(joinpath(stub_bin, "git"), 0o755)
            tree = joinpath(tmp, "plain")
            mkpath(tree)
            withenv("PATH" => stub_bin * ":" * get(ENV, "PATH", "")) do
                @test_throws ArgumentError DistSSHBase.git_work_tree(tree)
            end
        end
        _with_tempdir() do tmp
            stub_bin = joinpath(tmp, "bin")
            mkpath(stub_bin)
            write(
                joinpath(stub_bin, "git"),
                "#!/bin/sh\n" *
                    "echo fatal: not a git repository 1>&2\n" *
                    "exit 128\n",
            )
            chmod(joinpath(stub_bin, "git"), 0o755)
            tree = joinpath(tmp, "plain")
            mkpath(tree)
            withenv("PATH" => stub_bin * ":" * get(ENV, "PATH", "")) do
                @test DistSSHBase.git_work_tree(tree) === nothing
            end
        end
        if Sys.which("git") !== nothing
            _with_tempdir() do tmp
                run(Cmd(["git", "-C", tmp, "init", "-q"]))
                @test DistSSHBase.git_work_tree(tmp) isa String
            end
        end
    end

    @testset "clone_url_from_local_origin" begin
        _with_tempdir() do tmp
            @test DistSSHBase.clone_url_from_local_origin(tmp) === nothing
        end
        if Sys.which("git") === nothing
            @test_skip "git not in PATH"
        else
            _with_tempdir() do tmp
                run(Cmd(["git", "-C", tmp, "init", "-q"]))
                @test DistSSHBase.clone_url_from_local_origin(tmp) === nothing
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
                    err = try
                        DistSSHBase.clone_url_from_local_origin(tmp)
                        ""
                    catch e
                        e isa ArgumentError ? e.msg : sprint(showerror, e)
                    end
                    @test occursin("git failed in", err)
                finally
                    chmod(objects, 0o755)
                end
            end
        end
    end

    _with_tempdir() do tmp
        if Sys.which("git") === nothing
            @test_skip "git not in PATH"
        else
            # Isolate this fixture from the runner's global `url.*.insteadOf`
            # (Cloud/CI often rewrites `https://github.com/` to a token URL).
            # Do not rewrite the workspace origin or credentials.
            empty_cfg = joinpath(tmp, "empty.gitconfig")
            write(empty_cfg, "")
            withenv(
                "GIT_CONFIG_GLOBAL" => empty_cfg,
                "GIT_CONFIG_SYSTEM" => empty_cfg,
                "GIT_CONFIG_NOSYSTEM" => "1",
            ) do
                run(Cmd(["git", "-C", tmp, "init", "-q"]))
                run(
                    Cmd(
                        [
                            "git", "-C", tmp, "remote", "add", "origin",
                            "https://github.com/org/App.jl.git",
                        ],
                    ),
                )
                stored = strip(
                    read(Cmd(["git", "-C", tmp, "remote", "get-url", "origin"]), String),
                )
                @test stored == "https://github.com/org/App.jl.git"
                @test DistSSHBase.clone_url_from_local_origin(tmp) ==
                    "git@github.com:org/App.jl.git"
            end
        end
    end

    @test DistSSHBase.parse_julia_version("julia version 1.13.1") == v"1.13.1"
    @test DistSSHBase.parse_julia_version("julia version 1.9.0-DEV") == v"1.9.0"
    @test DistSSHBase.parse_julia_version("julia version 1.13.0-beta1") == v"1.13.0"
    @test DistSSHBase.parse_julia_version_full("julia version 1.14.0-alpha1") == v"1.14.0-alpha1"
    @test DistSSHBase.parse_julia_version_full("julia version 1.14.0-DEV.3787") == v"1.14.0-DEV.3787"
    @test DistSSHBase.parse_julia_version_full("julia version 1.13.1") == v"1.13.1"
    @test DistSSHBase.parse_julia_version_full("julia version 1.13.2+0.aarch64") == v"1.13.2+0.aarch64"
    @test DistSSHBase.parse_julia_version_full("not julia") === nothing
    @test DistSSHBase.parse_julia_version("") === nothing
    @test DistSSHBase.parse_julia_version("not julia at all") === nothing

    @testset "remote_julia_candidates" begin
        darwin = DistSSHBase.remote_julia_candidates("Darwin")
        @test darwin[1] == raw"$HOME/.juliaup/bin/julia"
        @test "/opt/homebrew/bin/julia" in darwin
        @test "/usr/local/bin/julia" in darwin
        linux = DistSSHBase.remote_julia_candidates("Linux")
        @test linux[1] == raw"$HOME/.juliaup/bin/julia"
        @test "/usr/bin/julia" in linux
        @test !("/opt/homebrew/bin/julia" in linux)
    end

    @testset "resolve_controller_julia" begin
        p = DistSSHBase.resolve_controller_julia("auto")
        @test isabspath(p)
        @test isfile(p)
        @test DistSSHBase.resolve_controller_julia(nothing) == p
        @test DistSSHBase.resolve_controller_julia(p) == p
        @test_throws ArgumentError DistSSHBase.resolve_controller_julia("/no/such/julia")
    end

    @testset "_remote_shell_path_word" begin
        @test DistSSHBase._remote_shell_path_word("~/Repo With Spaces/output") ==
            "~/" * Base.shell_escape("Repo With Spaces/output")
        spaced = "/opt/Julia 1.12/bin/julia"
        @test DistSSHBase._remote_shell_path_word(spaced) == Base.shell_escape(spaced)
        meta = "/tmp/j;rm -rf /"
        @test DistSSHBase._remote_shell_path_word(meta) == Base.shell_escape(meta)
        @test DistSSHBase._remote_shell_path_word(meta) != meta
    end

    @testset "detect_julia_path cache" begin
        empty!(DistSSHBase._DETECT_JULIA_PATH_CACHE)
        try
            @test DistSSHBase.detect_julia_path("") === nothing
            @test !haskey(DistSSHBase._DETECT_JULIA_PATH_CACHE, "")
            DistSSHBase._DETECT_JULIA_PATH_CACHE["cache-hit.host"] = "/opt/julia"
            @test DistSSHBase.detect_julia_path("cache-hit.host") == "/opt/julia"
            DistSSHBase.clear_detect_julia_path_cache!("cache-hit.host")
            @test !haskey(DistSSHBase._DETECT_JULIA_PATH_CACHE, "cache-hit.host")
            DistSSHBase._DETECT_JULIA_PATH_CACHE["a"] = "/a"
            DistSSHBase._DETECT_JULIA_PATH_CACHE["b"] = "/b"
            DistSSHBase.clear_detect_julia_path_cache!()
            @test isempty(DistSSHBase._DETECT_JULIA_PATH_CACHE)
        finally
            empty!(DistSSHBase._DETECT_JULIA_PATH_CACHE)
        end
    end

    @testset "run_on_host remote sh" begin
        sh = DistSSHBase._run_on_host_remote_sh(["-e", "1"]; detect = true)
        @test occursin("uname -s", sh)
        @test occursin("exec", sh)
        @test occursin(raw"$HOME/.juliaup/bin/julia", sh)
        @test occursin("/opt/homebrew/bin/julia", sh)
        @test occursin("-e", sh)
        @test DistSSHBase._remote_argv_sh(["-e", "exit(3)"]) == "'-e' 'exit(3)'"
        @test DistSSHBase.posix_quote("a'b") == raw"'a'\''b'"
        @test DistSSHBase._remote_sh_quote("a'b") == DistSSHBase.posix_quote("a'b")
        expl = DistSSHBase._run_on_host_remote_sh(["--version"]; julia = "/opt/julia", detect = false)
        @test occursin("/opt/julia", expl)
        @test occursin("exec", expl)
        @test !occursin("uname", expl)
        @test_throws ArgumentError DistSSHBase._run_on_host_remote_sh(
            String[]; detect = false, julia = nothing,
        )
        @test_throws ArgumentError DistSSHBase.run_on_host("", ["--version"])
        withenv("PATH" => "/nonexistent-distsshkit-path") do
            @test_throws ["ArgumentError:", "ssh not found in PATH"] DistSSHBase.run_on_host(
                "no-such-host.invalid", ["--version"],
            )
            @test_throws ["ArgumentError:", "OpenSSH"] DistSSHBase._host_tool_exe("ssh")
            @test_throws ["ArgumentError:", "host tool must be"] DistSSHBase._host_tool_exe("rsync")
            @test_throws ["ArgumentError:", "git not found"] DistSSHBase._host_tool_exe("git")
            @test_throws ["ArgumentError:", "scp not found"] DistSSHBase._host_tool_exe("scp")
        end
    end
end
