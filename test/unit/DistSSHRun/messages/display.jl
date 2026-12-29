using Test

@testset "display" begin
    @testset "progress accent theme" begin
        withenv(
            "DISTSSH_PROGRESS_BG" => "light", "COLORFGBG" => nothing,
        ) do
            @test DistSSHRun._term_light_background()
            rgb, idx = DistSSHRun._progress_accent_pair()
            @test rgb == (3, 105, 161)
            @test idx == 31
        end
        withenv(
            "DISTSSH_PROGRESS_BG" => "dark",
        ) do
            @test !DistSSHRun._term_light_background()
            rgb, idx = DistSSHRun._progress_accent_pair()
            @test rgb == (56, 189, 248)
            @test idx == 81
        end
        withenv(
            "DISTSSH_PROGRESS_BG" => nothing, "COLORFGBG" => "0;15",
        ) do
            @test DistSSHRun._term_light_background()
        end
        withenv(
            "DISTSSH_PROGRESS_BG" => nothing, "COLORFGBG" => "15;0",
        ) do
            @test !DistSSHRun._term_light_background()
        end
    end

    @testset "kit_pid_alive" begin
        @test DistSSHRun.kit_pid_alive(0) === false
        @test DistSSHRun.kit_pid_alive(-1) === false
        if Sys.isunix()
            @test DistSSHRun.kit_pid_alive(getpid()) === true
            @test DistSSHRun.process_start_key(getpid()) isa String
        end
    end

    @testset "project layout" begin
        # Standalone kit vs host-app embedding (the two layouts that matter).
        withenv(
            "DISTSSH_PROJECT_ROOT" => nothing,
        ) do
            _with_tempdir() do tmp
                d = tmp
                write(joinpath(d, "Project.toml"), "name = \"DistSSHRun\"\n")
                src = joinpath(d, "src")
                mkpath(src)
                @test DistSSHRun.kit_project_root(src) == d
                cd(d) do
                    @test DistSSHRun.cli_project_root(src) == realpath(d)
                end
                @test DistSSHRun._cli_job_root(d, d) == d
            end
            withenv(
                "DISTSSH_PROJECT_ROOT" => "/override/root",
            ) do
                @test DistSSHRun.cli_project_root("/unused") == "/override/root"
            end
            _with_tempdir() do tmp
                d = tmp
                app = joinpath(d, "MyApp")
                kit = joinpath(app, "DistSSHRun")
                mkpath(joinpath(kit, "src"))
                write(joinpath(app, "Project.toml"), "name = \"MyApp\"\n")
                write(joinpath(kit, "Project.toml"), "name = \"DistSSHRun\"\n")
                @test DistSSHRun.kit_project_root(joinpath(kit, "src")) == app
                @test DistSSHRun.cli_project_root(joinpath(kit, "src")) == app
            end
            _with_tempdir() do tmp
                d = tmp
                write(joinpath(d, "Project.toml"), "name = \"DistSSHRun\"\n")
                cli = joinpath(d, "src", "cli")
                mkpath(cli)
                @test DistSSHRun.kit_project_root(cli) == d
                @test DistSSHRun.cli_project_disp(d, DistSSHRun.canonical_local_path(d)) ==
                    basename(abspath(d))
            end
            # Loaded DistSSHRun is not the host Project.toml (Pkg.add / apps).
            _with_tempdir() do tmp
                d = tmp
                pkg = joinpath(d, "packages", "DistSSHRun", "XXXX")
                mkpath(joinpath(pkg, "src"))
                write(joinpath(pkg, "Project.toml"), "name = \"DistSSHRun\"\n")
                job = joinpath(d, "MyJob")
                mkpath(job)
                write(joinpath(job, "Project.toml"), "name = \"MyJob\"\n")
                empty = joinpath(d, "scratch")
                mkpath(empty)
                src = joinpath(pkg, "src")
                @test DistSSHRun.kit_project_root(src) == pkg
                @test DistSSHRun._cli_job_root(pkg, job) == job
                @test DistSSHRun._cli_job_root(pkg, empty) == empty
                cd(job) do
                    @test DistSSHRun.cli_project_root(src) == realpath(job)
                end
            end
        end
    end

    @testset "TeeIO drops \\r from secondary" begin
        let primary = IOBuffer(), secondary = IOBuffer()
            tee = DistSSHRun.TeeIO(primary, secondary)
            write(tee, Vector{UInt8}(codeunits("line1\r")))
            write(tee, Vector{UInt8}(codeunits("line2\n")))
            flush(tee)
            @test String(take!(primary)) == "line1\rline2\n"
            @test String(take!(secondary)) == "line2\n"
        end
    end

    @testset "records" begin
        @test DistSSHRun.subcommand_args_record("drive", ["l:2", "script.jl"]) ==
            "drive l:2 script.jl"
        @test "Julia binary" in first.(DistSSHRun.julia_env_record())
    end

    @testset "help chrome" begin
        buf = IOBuffer()
        DistSSHRun.print_cli_error("boom"; io = buf)
        @test occursin("Error:", String(take!(buf)))
    end

    @testset "print_cli_error logs the body" begin
        _with_tempdir() do tmp
            log_path = DistSSHRun.init_log_file(tmp; prefix = "clierror")
            buf = IOBuffer()
            try
                DistSSHRun.print_cli_error("body-message-xyz"; io = buf)
            finally
                DistSSHRun.close_log_file()
            end
            shown = String(take!(buf))
            @test occursin("Error:", shown)
            @test occursin("body-message-xyz", shown)
            logged = read(log_path, String)
            @test occursin("Error: body-message-xyz", logged)
        end
    end

    @testset "verbosity gates" begin
        @testset "writeln_both: verbose terminal, quiet log-only" begin
            _with_tempdir() do tmp
                with_kit_verbosity(:quiet) do
                    out, _ = _capture_stdio() do _, _
                        DistSSHRun.init_log_file(tmp; prefix = "gate_quiet")
                        DistSSHRun.writeln_both("quiet-secret")
                    end
                    DistSSHRun.close_log_file()
                    @test !occursin("quiet-secret", out)
                end
                with_kit_verbosity(:verbose) do
                    out, _ = _capture_stdio() do _, _
                        DistSSHRun.init_log_file(tmp; prefix = "gate_verbose")
                        DistSSHRun.writeln_both("verbose-shown")
                    end
                    DistSSHRun.close_log_file()
                    @test occursin("verbose-shown", out)
                    @test occursin("Log file:", out)
                end
            end
        end

        @testset "quiet keeps kit log" begin
            _with_tempdir() do tmp
                with_kit_verbosity(:quiet) do
                    out, log_path = _capture_stdio() do _, _
                        path = DistSSHRun.init_log_file(tmp; prefix = "quiet_test")
                        DistSSHRun.writeln_both("hello-quiet")
                        DistSSHRun.println_fatal("fatal-line")
                        return path
                    end
                    DistSSHRun.close_log_file()
                    body = read(log_path, String)
                    @test occursin("hello-quiet", body)
                    @test occursin("Log file:", body)
                    @test occursin("fatal-line", body)
                    @test occursin("fatal-line", out)
                    @test !occursin("hello-quiet", out)
                end
            end
        end

        @testset "progress keeps kit log, suppresses detail" begin
            _with_tempdir() do tmp
                with_kit_verbosity(:progress) do
                    @test DistSSHRun.kit_output_progress()
                    @test !DistSSHRun.kit_output_detail()
                    @test !DistSSHRun.kit_output_quiet()

                    log_path = DistSSHRun.init_log_file(tmp; prefix = "progress_test")
                    redirect_stdout(devnull) do
                        DistSSHRun.writeln_both("hello-progress")
                    end
                    DistSSHRun.close_log_file()
                    @test occursin("hello-progress", read(log_path, String))
                end
            end
        end

        @testset "progress bar glyphs" begin
            empty = DistSSHRun._progress_bar_string(0, 1; tick = 0)
            @test length(empty) == DistSSHRun.PROGRESS_BAR_WIDTH
            @test startswith(empty, string(DistSSHRun.PROGRESS_HEAD_CHAR))
            @test count(==(DistSSHRun.PROGRESS_HEAD_CHAR), empty) == 1

            full = DistSSHRun._progress_bar_string(1, 1)
            @test full == string(DistSSHRun.PROGRESS_FILL_CHAR)^DistSSHRun.PROGRESS_BAR_WIDTH
            @test !occursin(string(DistSSHRun.PROGRESS_HEAD_CHAR), full)

            half = DistSSHRun._progress_bar_string(3, 6; tick = 0)
            @test length(half) == DistSSHRun.PROGRESS_BAR_WIDTH
            @test occursin(string(DistSSHRun.PROGRESS_FILL_CHAR), half)
            @test occursin(string(DistSSHRun.PROGRESS_HEAD_CHAR), half)
            @test collect(half)[DistSSHRun._progress_head_index(3, 6, 0)] ==
                DistSSHRun.PROGRESS_HEAD_CHAR

            let st = DistSSHRun.ProgressState("drive", 6, 3, "workers")
                line = DistSSHRun._progress_line(st)
                @test startswith(line, "  ")
                @test occursin("workers", line)
                @test occursin("4/6", line)  # in-progress is done+1
                @test occursin(half, line)
                done_line = DistSSHRun._progress_line(st; finished = true, ok = true)
                @test occursin("drive", done_line)
                @test !occursin(half, done_line)
            end

            with_kit_verbosity(:verbose) do
                @test DistSSHRun._progress_can_draw() == false
            end
            with_kit_verbosity(:quiet) do
                @test DistSSHRun._progress_can_draw() == false
            end
            with_kit_verbosity(:progress) do
                withenv("NO_COLOR" => "1") do
                    @test DistSSHRun._progress_can_draw() == false
                end
            end
            let old = DistSSHRun.KIT_PROGRESS_IO[]
                DistSSHRun.KIT_PROGRESS_IO[] = IOBuffer()
                try
                    @test DistSSHRun.kit_stdout_is_live() ==
                        (stdout isa Base.TTY && !haskey(ENV, "NO_COLOR"))
                finally
                    DistSSHRun.KIT_PROGRESS_IO[] = old
                end
            end

            _with_tempdir() do tmp
                with_kit_verbosity(:progress) do
                    log_path = DistSSHRun.init_log_file(tmp; prefix = "progress_bar")
                    redirect_stdout(devnull) do
                        DistSSHRun.kit_progress_begin!("drive"; steps = 2, kind = :drive)
                        DistSSHRun.kit_progress_step!("sync")
                        DistSSHRun.kit_progress_step!("run")
                        DistSSHRun.progress_done!(; ok = true, footer = "out/batch")
                    end
                    DistSSHRun.close_log_file()
                    body = read(log_path, String)
                    @test occursin("progress: begin kind=drive label=drive total=2", body)
                    @test occursin("progress: step kind=drive label=sync done=0 total=2 cur=1", body)
                    @test occursin("progress: step kind=drive label=run done=1 total=2 cur=2", body)
                    @test occursin("progress: done kind=drive ok=true done=2 total=2", body)
                    @test occursin("out/batch", body)
                    @test !occursin("→", body)
                end
            end

            _with_tempdir() do tmp
                with_kit_verbosity(:progress) do
                    log_path = DistSSHRun.init_log_file(tmp; prefix = "progress_items")
                    redirect_stdout(devnull) do
                        DistSSHRun.kit_progress_begin!(
                            "go";
                            steps = 2,
                            items = ["local-1", "local-2"],
                            kind = :go
                        )
                        DistSSHRun.kit_progress_item!("local-1"; status = :ok)
                        DistSSHRun.kit_progress_item!("local-2"; status = :ok)
                        DistSSHRun.progress_done!(; ok = true, footer = "out/batch")
                    end
                    DistSSHRun.close_log_file()
                    body = read(log_path, String)
                    @test occursin("progress: begin kind=go label=go total=2", body)
                    @test occursin(
                        "progress: item kind=go label=local-1 status=ok done=1 total=2",
                        body
                    )
                    @test occursin(
                        "progress: item kind=go label=local-2 status=ok done=2 total=2",
                        body
                    )
                    st = DistSSHRun.ProgressState("go", 2, 0, "go")
                    push!(st.items, DistSSHRun.ProgressItem("local-1", :running, 0))
                    push!(st.items, DistSSHRun.ProgressItem("local-2", :running, 0))
                    @test DistSSHRun._progress_current(st) == 0
                    st.done = 1
                    @test DistSSHRun._progress_current(st) == 1
                end
            end

            @testset "job_id on progress: lines" begin
                _with_tempdir() do tmp
                    with_kit_verbosity(:progress) do
                        log_path = DistSSHRun.init_log_file(tmp; prefix = "progress_job")
                        redirect_stdout(devnull) do
                            withenv(
                                "DISTSSH_JOB_ID" => nothing,
                            ) do
                                DistSSHRun.kit_progress_begin!(
                                    "drive"; steps = 1, kind = :drive, job_id = "q-42"
                                )
                                DistSSHRun.progress_done!(; ok = true)
                            end
                        end
                        DistSSHRun.close_log_file()
                        body = read(log_path, String)
                        @test occursin(
                            "progress: begin kind=drive job=q-42 label=drive total=1",
                            body
                        )
                        @test occursin(
                            "progress: done kind=drive job=q-42 ok=true done=1 total=1",
                            body
                        )
                    end
                end

                # ENV fallback when `job_id` keyword is omitted.
                _with_tempdir() do tmp
                    with_kit_verbosity(:progress) do
                        log_path = DistSSHRun.init_log_file(tmp; prefix = "progress_job_env")
                        redirect_stdout(devnull) do
                            withenv(
                                "DISTSSH_JOB_ID" => "env-7",
                            ) do
                                DistSSHRun.kit_progress_begin!("go"; steps = 1, kind = :go)
                                DistSSHRun.progress_done!(; ok = true)
                            end
                        end
                        DistSSHRun.close_log_file()
                        body = read(log_path, String)
                        @test occursin("progress: begin kind=go job=env-7", body)
                    end
                end

                # No job_id → format unchanged (no "job=" anywhere).
                _with_tempdir() do tmp
                    with_kit_verbosity(:progress) do
                        log_path = DistSSHRun.init_log_file(tmp; prefix = "progress_no_job")
                        redirect_stdout(devnull) do
                            withenv(
                                "DISTSSH_JOB_ID" => nothing,
                            ) do
                                DistSSHRun.kit_progress_begin!("go"; steps = 1, kind = :go)
                                DistSSHRun.progress_done!(; ok = true)
                            end
                        end
                        DistSSHRun.close_log_file()
                        body = read(log_path, String)
                        @test !occursin("job=", body)
                    end
                end
            end

            _with_tempdir() do tmp
                for v in (:quiet, :verbose)
                    with_kit_verbosity(v) do
                        log_path = redirect_stdout(devnull) do
                            p = DistSSHRun.init_log_file(tmp; prefix = "progress_done_$v")
                            DistSSHRun.kit_progress_begin!("drive"; steps = 2, kind = :drive)
                            DistSSHRun.kit_progress_step!("sync")
                            DistSSHRun.progress_done!(; ok = false)
                            p
                        end
                        DistSSHRun.close_log_file()
                        body = read(log_path, String)
                        @test !occursin("progress: begin", body)
                        @test !occursin("progress: step", body)
                        @test occursin(
                            "progress: done kind=drive ok=false done=2 total=2",
                            body
                        )
                    end
                end
            end
        end

        @testset "parse_progress_line / progress_latest" begin
            @test DistSSHRun.parse_progress_line("not progress") === nothing
            rec = DistSSHRun.parse_progress_line(
                "progress: step kind=drive job=q-1 label=sync done=0 total=2 cur=1"
            )
            @test rec !== nothing
            @test rec isa NamedTuple
            if rec isa NamedTuple
                @test rec.event === :step
                @test rec.kind === :drive
                @test rec.job == "q-1"
                @test rec.label == "sync"
                @test rec.done == 0
                @test rec.total == 2
                @test rec.cur == 1
                @test rec.status === nothing
                @test rec.ok === nothing
                @test rec.t === nothing
            end
            timed = DistSSHRun.parse_progress_line(
                "progress: done kind=drive ok=true done=1 total=1 t=1710000000.5"
            )
            @test timed isa NamedTuple
            if timed isa NamedTuple
                @test timed.t == 1710000000.5
            end
            _with_tempdir() do tmp
                p = joinpath(tmp, "kit.progress")
                write(
                    p,
                    "progress: begin kind=drive label=drive total=2 t=1.0\n" *
                        "progress: step kind=drive label=workers done=0 total=2 cur=1 t=2.5\n" *
                        "progress: done kind=drive ok=true done=2 total=2 t=3.0\n"
                )
                rows = DistSSHRun.kit_progress_phases(tmp)
                @test length(rows) == 2
                @test rows[1].label == "start"
                @test rows[1].seconds == 1.5
                @test rows[2].label == "workers"
                @test rows[2].seconds == 0.5
                open(p, "a") do io
                    write(
                        io,
                        "progress: begin kind=drive label=drive total=2 t=100.0\n" *
                            "progress: step kind=drive label=workers done=0 total=2 cur=1 t=101.0\n" *
                            "progress: done kind=drive ok=true done=2 total=2 t=104.0\n"
                    )
                end
                rows2 = DistSSHRun.kit_progress_phases(tmp)
                @test length(rows2) == 2
                @test rows2[2].seconds == 3.0
                mktemp() do out_path, out_io
                    code = redirect_stdout(out_io) do
                        DistSSHRun.progress([tmp])
                    end
                    flush(out_io)
                    @test code == 0
                    out = read(out_path, String)
                    @test occursin("Time", out)
                    @test occursin("3.00s", out)
                    @test occursin("workers", out)
                    @test occursin("%", out)
                    @test occursin("█", out)
                    @test !occursin("→", out)
                    @test !occursin("latest", out)
                end
                mktemp() do out_path, out_io
                    DistSSHRun._reset_job_stdout_capture!()
                    DistSSHRun._append_job_stdout_capture!(codeunits("param^2: [1, 4]\n"))
                    with_kit_verbosity(:progress) do
                        redirect_stdout(out_io) do
                            DistSSHRun._maybe_print_kit_progress_phases(tmp)
                        end
                    end
                    flush(out_io)
                    out = read(out_path, String)
                    @test occursin("param^2: [1, 4]", out)
                    @test occursin("workers", out)
                    @test occursin("progress  ", out)
                    @test findfirst("param^2", out) < findfirst("Time", out)
                end
                mktemp() do out_path, out_io
                    DistSSHRun._reset_job_stdout_capture!()
                    with_kit_verbosity(:progress) do
                        redirect_stdout(out_io) do
                            DistSSHRun._with_progress_job_stdio_capture!() do
                                println("      From worker 2:\t1,4,9")
                            end
                        end
                    end
                    flush(out_io)
                    leaked = read(out_path, String)
                    @test !occursin("From worker", leaked)
                    captured = String(take!(DistSSHRun.KIT_JOB_STDOUT[]))
                    DistSSHRun.KIT_JOB_STDOUT[] = IOBuffer()
                    @test occursin("From worker", captured)
                end
                mktemp() do out_path, out_io
                    with_kit_verbosity(:progress) do
                        redirect_stdout(out_io) do
                            DistSSHRun._maybe_print_kit_progress_phases(tmp)
                        end
                    end
                    flush(out_io)
                    @test occursin("workers", read(out_path, String))
                    @test occursin("progress  ", read(out_path, String))
                end
                write(
                    p,
                    "progress: begin kind=go label=go total=2 t=1.0\n" *
                        "progress: step kind=go label=sync done=0 total=2 cur=0 t=1.2\n" *
                        "progress: item kind=go label=local-1 status=running done=0 total=2 t=2.0\n" *
                        "progress: item kind=go label=local-1/run status=running done=0 total=2 t=2.0\n" *
                        "progress: item kind=go label=local-2 status=running done=0 total=2 t=2.1\n" *
                        "progress: item kind=go label=local-2/run status=running done=0 total=2 t=2.1\n" *
                        "progress: item kind=go label=local-1/run status=ok done=0 total=2 t=4.5\n" *
                        "progress: item kind=go label=local-1/collect status=running done=0 total=2 t=4.5\n" *
                        "progress: item kind=go label=local-1/collect status=ok done=0 total=2 t=5.0\n" *
                        "progress: item kind=go label=local-1 status=ok done=1 total=2 t=5.0\n" *
                        "progress: item kind=go label=local-2/run status=ok done=1 total=2 t=8.0\n" *
                        "progress: item kind=go label=local-2 status=ok done=2 total=2 t=8.0\n" *
                        "progress: done kind=go ok=true done=2 total=2 t=8.1\n"
                )
                grows = DistSSHRun.kit_progress_phases(tmp)
                labs = [r.label for r in grows]
                @test "sync" in labs
                @test "local-1" in labs
                @test "local-1/run" in labs
                @test "local-1/collect" in labs
                @test "local-2" in labs
                @test grows[findfirst(==("local-1"), labs)].seconds == 3.0
                @test grows[findfirst(==("local-1/run"), labs)].seconds == 2.5
                @test grows[findfirst(==("local-1/collect"), labs)].seconds == 0.5
                @test grows[findfirst(==("local-2"), labs)].seconds == 5.9
                grouped = DistSSHRun._format_kit_progress_phases(grows; wall = 7.1)
                @test occursin("local-1", grouped)
                @test occursin("  run", grouped)
                @test occursin("  collect", grouped)
                @test occursin("script", grouped)
                @test occursin("pull results", grouped)
                @test occursin("slot", grouped)
                write(
                    p,
                    "progress: begin kind=go label=go total=1 t=1.0\n" *
                        "progress: step kind=go label=ready done=0 total=1 cur=0 t=1.1\n" *
                        "progress: step kind=go label=sync done=0 total=1 cur=0 t=1.2\n" *
                        "progress: step kind=go label=run done=0 total=1 cur=0 t=1.3\n" *
                        "progress: item kind=go label=parent/run status=running done=0 total=1 t=1.4\n" *
                        "progress: item kind=go label=parent/run status=ok done=0 total=1 t=5.0\n" *
                        "progress: item kind=go label=parent status=ok done=1 total=1 t=5.0\n" *
                        "progress: step kind=go label=collect done=1 total=1 cur=1 t=5.1\n" *
                        "progress: done kind=go ok=true done=1 total=1 t=5.2\n"
                )
                prows = DistSSHRun.kit_progress_phases(tmp)
                plabs = [r.label for r in prows]
                @test "ready" in plabs
                @test "sync" in plabs
                @test "run" in plabs
                @test "collect" in plabs
                @test prows[findfirst(==("run"), plabs)].seconds == 3.8
                @test prows[findfirst(==("collect"), plabs)].seconds ≈ 0.1
                ptext = DistSSHRun._format_kit_progress_phases(prows)
                @test occursin("script", ptext)
                @test !occursin("driver script", ptext)
                write(
                    p,
                    "progress: begin kind=drive label=drive total=7 t=1.0\n" *
                        "progress: step kind=drive label=workers done=3 total=7 cur=4 t=8.0\n" *
                        "progress: item kind=drive label=parent/workers status=running done=3 total=7 t=8.0\n" *
                        "progress: item kind=drive label=parent/workers status=ok done=3 total=7 t=10.5\n" *
                        "progress: item kind=drive label=parent/init status=running done=5 total=7 t=15.5\n" *
                        "progress: item kind=drive label=parent/init status=ok done=5 total=7 t=16.0\n" *
                        "progress: done kind=drive ok=true done=7 total=7 t=16.0\n"
                )
                drows = DistSSHRun.kit_progress_phases(tmp)
                dtext = DistSSHRun._format_kit_progress_phases(drows)
                @test occursin("parent", dtext)
                @test occursin("  workers", dtext)
                @test occursin("  init", dtext)
                @test occursin("activate project", dtext)
                write(
                    p,
                    "progress: begin kind=setup label=setup total=1 t=1.0\n" *
                        "progress: step kind=setup label=rsync done=0 total=1 cur=1 t=1.0\n" *
                        "progress: item kind=setup label=rsync/h1 status=running done=0 total=1 t=1.1\n" *
                        "progress: item kind=setup label=rsync/h2 status=running done=0 total=1 t=1.1\n" *
                        "progress: item kind=setup label=rsync/h1 status=ok done=0 total=1 t=3.1\n" *
                        "progress: item kind=setup label=rsync/h2 status=ok done=0 total=1 t=4.1\n" *
                        "progress: done kind=setup ok=true done=1 total=1 t=4.2\n"
                )
                srows = DistSSHRun.kit_progress_phases(tmp)
                stext = DistSSHRun._format_kit_progress_phases(srows)
                @test occursin("rsync", stext)
                @test occursin("  h1", stext)
                @test occursin("  h2", stext)
                @test occursin("host", stext)
            end
            done = DistSSHRun.parse_progress_line(
                "progress: done kind=go ok=true done=2 total=2"
            )
            @test done isa NamedTuple
            if done isa NamedTuple
                @test done.event === :done
                @test done.ok === true
                @test done.job === nothing
            end
            _with_tempdir() do tmp
                a = joinpath(tmp, "a.log")
                b = joinpath(tmp, "b.log")
                write(a, "noise\nprogress: begin kind=drive job=old label=drive total=1\n")
                write(b, "progress: done kind=drive job=new ok=true done=1 total=1\n")
                latest = DistSSHRun.progress_latest(tmp)
                @test latest isa NamedTuple
                if latest isa NamedTuple
                    @test latest.event === :done
                    @test latest.job == "new"
                end
                oldrec = DistSSHRun.progress_latest(a)
                @test oldrec isa NamedTuple
                if oldrec isa NamedTuple
                    @test oldrec.event === :begin
                end
                by_job = DistSSHRun.progress_latest(tmp; job_id = "old")
                @test by_job isa NamedTuple
                if by_job isa NamedTuple
                    @test by_job.job == "old"
                end
                @test DistSSHRun.progress_latest(tmp; job_id = "missing") === nothing
            end
            _with_tempdir() do tmp
                DistSSHRun._set_kit_progress_sidecar!(tmp)
                try
                    with_kit_verbosity(:quiet) do
                        DistSSHRun.kit_progress_begin!("drive"; steps = 1, kind = :drive)
                        DistSSHRun.progress_done!(; ok = true)
                    end
                    sidecar = joinpath(tmp, "kit.progress")
                    @test isfile(sidecar)
                    body = read(sidecar, String)
                    @test occursin("progress: begin kind=drive", body)
                    @test occursin("progress: done kind=drive ok=true", body)
                    got = DistSSHRun.progress_latest(tmp)
                    @test got isa NamedTuple
                    if got isa NamedTuple
                        @test got.event === :done
                    end
                    side = DistSSHRun.progress_latest(sidecar)
                    @test side isa NamedTuple
                    if side isa NamedTuple
                        @test side.event === :done
                    end
                finally
                    DistSSHRun._set_kit_progress_sidecar!(nothing)
                end
            end
            _with_tempdir() do tmp
                DistSSHRun._set_kit_progress_sidecar!(tmp)
                try
                    redirect_stdout(devnull) do
                        with_kit_verbosity(:progress) do
                            DistSSHRun.kit_progress_begin!("drive"; steps = 1, kind = :drive)
                            DistSSHRun.progress_done!(; ok = true)
                        end
                    end
                    body = read(joinpath(tmp, "kit.progress"), String)
                    @test occursin("progress: begin kind=drive", body)
                    @test occursin("progress: done kind=drive ok=true", body)
                finally
                    DistSSHRun._set_kit_progress_sidecar!(nothing)
                end
            end
        end

        @testset "output_dir_lock!" begin
            _with_tempdir() do empty_path
                host = withenv("PATH" => empty_path) do
                    DistSSHRun._output_lock_host()
                end
                @test host == DistSSHRun.kit_head_host_label()
                @test !isempty(host)
            end
            _with_tempdir() do tmp
                lock_path = joinpath(tmp, ".distssh.lock")
                release = DistSSHRun.output_dir_lock!(tmp)
                @test isfile(lock_path)
                rec = DistSSHRun._parse_output_lock(read(lock_path, String))
                @test rec !== nothing && rec.pid == getpid()
                release2 = DistSSHRun.output_dir_lock!(tmp)
                @test isfile(lock_path)
                release2()
                @test !isfile(lock_path)
                release()
                release_a = DistSSHRun.output_dir_lock!(tmp)
                release_b = DistSSHRun.output_dir_lock!(tmp)
                release_b()
                release_c = DistSSHRun.output_dir_lock!(tmp)
                @test isfile(lock_path)
                release_a()
                @test isfile(lock_path)
                release_c()
                @test !isfile(lock_path)
                @test !any(name -> startswith(name, ".distssh.lock.hold."), readdir(tmp))
            end
            _with_tempdir() do tmp
                pid_only = joinpath(tmp, ".distssh.lock")
                write(pid_only, "999999999")
                @test_throws ArgumentError DistSSHRun.output_dir_lock!(tmp)
                @test read(pid_only, String) == "999999999"
            end
            _with_tempdir() do tmp
                pid_one = joinpath(tmp, ".distssh.lock")
                host = DistSSHRun._output_lock_host()
                start = DistSSHRun._output_lock_start_hex(1)
                if start === nothing
                    write(pid_one, DistSSHRun._output_lock_text(host, 1, "00", ""))
                else
                    write(pid_one, DistSSHRun._output_lock_text(host, 1, start, ""))
                end
                @test_throws ArgumentError DistSSHRun.output_dir_lock!(tmp)
                @test isfile(pid_one)
            end
            _with_tempdir() do tmp
                dead_rec = joinpath(tmp, ".distssh.lock")
                host = DistSSHRun._output_lock_host()
                write(
                    dead_rec,
                    DistSSHRun._output_lock_text(host, 999999999, "deadbeef", ""),
                )
                release = DistSSHRun.output_dir_lock!(tmp)
                rec = DistSSHRun._parse_output_lock(read(dead_rec, String))
                @test rec.pid == getpid()
                release()
            end
            _with_tempdir() do tmp
                zz = joinpath(tmp, ".distssh.lock")
                host = DistSSHRun._output_lock_host()
                write(zz, "writer=$(DistSSHRun._output_lock_writer())\nhost=$(host)\npid=1\nstart=zz\nid=\n")
                @test DistSSHRun._parse_output_lock(read(zz, String)) === nothing
                @test_throws ArgumentError DistSSHRun.output_dir_lock!(tmp)
            end
            _with_tempdir() do tmp
                bad = joinpath(tmp, ".distssh.lock")
                host = DistSSHRun._output_lock_host()
                write(bad, "writer=$(DistSSHRun._output_lock_writer())\nhost=$(host)\npid=1\nstart=aa\nid=bad=value\n")
                @test DistSSHRun._parse_output_lock(read(bad, String)) === nothing
                @test_throws ArgumentError DistSSHRun.output_dir_lock!(tmp)
                @test isfile(bad)
            end
            _with_tempdir() do tmp
                bad = joinpath(tmp, ".distssh.lock")
                host = DistSSHRun._output_lock_host()
                write(bad, "writer=$(DistSSHRun._output_lock_writer())\nhost=$(host)\npid=1\nstart=aa\nid=bad id\n")
                @test DistSSHRun._parse_output_lock("é=x\n") === nothing
                @test DistSSHRun._parse_output_lock(read(bad, String)) === nothing
                @test_throws ArgumentError DistSSHRun.output_dir_lock!(tmp)
                @test isfile(bad)
            end
            _with_tempdir() do tmp
                @test_throws ArgumentError DistSSHRun.output_dir_lock!(tmp; id = "   ")
                @test_throws ArgumentError DistSSHRun.output_lock_hold_shell("slot", "   ")
                @test !ispath(joinpath(tmp, ".distssh.lock"))
            end
            _with_tempdir() do tmp
                payload = joinpath(tmp, "payload")
                link = joinpath(tmp, ".distssh.lock")
                write(payload, "x")
                symlink(payload, link)
                @test_throws ArgumentError DistSSHRun.output_dir_lock!(tmp)
                @test islink(link)
            end
            _with_tempdir() do tmp
                fifo = joinpath(tmp, ".distssh.lock")
                run(`mkfifo $fifo`)
                err = try
                    DistSSHRun.output_dir_lock!(tmp)
                    nothing
                catch e
                    e
                end
                @test err isa ArgumentError
                @test occursin("malformed lock", err.msg)
                rm(fifo; force = true)
            end
            _with_tempdir() do tmp
                leaf = joinpath(tmp, ".distssh", "go", "job_20200101T000000Z")
                mkpath(leaf)
                write(joinpath(leaf, "keep.txt"), "x")
                fifo = joinpath(leaf, ".distssh.lock")
                run(`mkfifo $fifo`)
                err = try
                    DistSSHRun.prune_kit_leaf_dirs!(tmp)
                    nothing
                catch e
                    e
                end
                @test err isa ArgumentError
                @test isdir(leaf)
                @test isfile(joinpath(leaf, "keep.txt"))
                rm(fifo; force = true)
            end
            _with_tempdir() do tmp
                foreign = joinpath(tmp, ".distssh.lock")
                mine = DistSSHRun._output_lock_start_hex(getpid())
                write(
                    foreign,
                    DistSSHRun._output_lock_text("other-host", getpid(), mine, ""),
                )
                @test_throws ArgumentError DistSSHRun.output_dir_lock!(tmp)
                @test occursin("other-host", read(foreign, String))
            end
            _with_tempdir() do tmp
                reuse = joinpath(tmp, ".distssh.lock")
                mine = DistSSHRun._output_lock_start_hex(getpid())
                other = mine == "00" ? "01" : "00"
                write(
                    reuse,
                    DistSSHRun._output_lock_text(
                        DistSSHRun._output_lock_host(), getpid(), other, "",
                    ),
                )
                release = DistSSHRun.output_dir_lock!(tmp)
                rec = DistSSHRun._parse_output_lock(read(reuse, String))
                @test rec.start != other
                release()
            end
            _with_tempdir() do tmp
                root = pkgdir(DistSSHRun)
                hold = joinpath(tmp, "hold")
                script = "using DistSSHRun\ntry\n    DistSSHRun.output_dir_lock!(ARGS[1])\n    println(\"WIN\")\n    flush(stdout)\n    while !isfile(ARGS[2])\n        sleep(0.02)\n    end\ncatch e\n    if e isa ArgumentError && occursin(\"already holds\", e.msg)\n        println(\"LOSE\")\n        flush(stdout)\n    else\n        rethrow()\n    end\nend\n"
                outs = [tempname() for _ in 1:4]
                for out in outs
                    write(out, "")
                end
                procs = Base.Process[]
                try
                    for out in outs
                        p = run(
                            pipeline(
                                `$(Base.julia_cmd()) --startup-file=no --project=$root -e $script $tmp $hold`,
                                stdout = out,
                            );
                            wait = false,
                        )
                        push!(procs, p)
                    end
                    deadline = time() + 60
                    texts = fill("", 4)
                    while time() < deadline
                        texts = String[strip(read(out, String)) for out in outs]
                        all(!isempty, texts) && break
                        sleep(0.05)
                    end
                    timed_out = !all(!isempty, texts)
                    if timed_out
                        for p in procs
                            process_running(p) && kill(p)
                        end
                    end
                    write(hold, "1")
                    foreach(wait, procs)
                    @test !timed_out
                    @test all(p -> p.exitcode == 0, procs)
                    @test count(==("WIN"), texts) == 1
                    @test count(==("LOSE"), texts) == 3
                finally
                    isfile(hold) || write(hold, "1")
                    for p in procs
                        process_running(p) && kill(p)
                    end
                end
            end
            _with_tempdir() do tmp
                helpers = DistSSHRun._output_lock_hold_shell_helpers()
                dir_q = DistSSHRun.posix_quote(tmp)
                reenter = run(
                    pipeline(
                        `bash -c $(helpers * "_distssh_hold_lock $dir_q '' && _distssh_hold_lock $dir_q ''")`;
                        stderr = devnull,
                    );
                    wait = false,
                )
                wait(reenter)
                @test reenter.exitcode == 0
                @test isfile(joinpath(tmp, ".distssh.lock"))
            end
            _with_tempdir() do tmp
                mkdir(joinpath(tmp, ".distssh.lock"))
                helpers = DistSSHRun._output_lock_hold_shell_helpers()
                dir_q = DistSSHRun.posix_quote(tmp)
                held = run(
                    ignorestatus(
                        pipeline(
                            `bash -c $(helpers * "_distssh_hold_lock $dir_q ''")`;
                            stdout = devnull,
                            stderr = devnull,
                        ),
                    );
                    wait = true,
                )
                @test held.exitcode != 0
                @test isdir(joinpath(tmp, ".distssh.lock"))
            end
            _with_tempdir() do tmp
                helpers = DistSSHRun._output_lock_hold_shell_helpers()
                dir_q = DistSSHRun.posix_quote(tmp)
                first = run(
                    pipeline(
                        `bash -c $(helpers * "_distssh_hold_lock $dir_q '' && exec sleep 30")`;
                        stderr = devnull,
                    );
                    wait = false,
                )
                try
                    deadline = time() + 10
                    while time() < deadline && !isfile(joinpath(tmp, ".distssh.lock"))
                        sleep(0.05)
                    end
                    @test isfile(joinpath(tmp, ".distssh.lock"))
                    second = run(
                        pipeline(
                            `bash -c $(helpers * "_distssh_hold_lock $dir_q ''")`;
                            stderr = devnull,
                        );
                        wait = false,
                    )
                    wait(second)
                    @test second.exitcode != 0
                finally
                    process_running(first) && kill(first)
                    wait(first)
                end
            end
            _with_tempdir() do tmp
                helpers = DistSSHRun._output_lock_hold_shell_helpers()
                dir_q = DistSSHRun.posix_quote(tmp)
                host = strip(read(`hostname`, String))
                write(
                    joinpath(tmp, ".distssh.lock"),
                    DistSSHRun._output_lock_text(host, 999999999, "deadbeef", ""),
                )
                takeover = run(
                    pipeline(
                        `bash -c $(helpers * "_distssh_hold_lock $dir_q ''")`;
                        stderr = devnull,
                    );
                    wait = false,
                )
                wait(takeover)
                @test takeover.exitcode == 0
                rec = DistSSHRun._parse_output_lock(read(joinpath(tmp, ".distssh.lock"), String))
                @test rec !== nothing
                @test rec.pid != 999999999
            end
            _with_tempdir() do tmp
                helpers = DistSSHRun._output_lock_hold_shell_helpers()
                dir_q = DistSSHRun.posix_quote(tmp)
                host = strip(read(`hostname`, String))
                current = DistSSHRun._output_lock_writer()
                m = match(r"^(.*?)(\d+)(\D*)$", current)
                @test m !== nothing
                npatch = parse(Int, m.captures[2])
                old = string(m.captures[1], npatch == 9 ? 8 : npatch + 1, m.captures[3])
                @test old != current
                raw = replace(
                    DistSSHRun._output_lock_text(host, 999999999, "deadbeef", ""),
                    current => old,
                    count = 1,
                )
                write(joinpath(tmp, ".distssh.lock"), raw)
                takeover = run(
                    pipeline(
                        `bash -c $(helpers * "_distssh_hold_lock $dir_q '' && _distssh_hold_lock $dir_q ''")`;
                        stderr = devnull,
                    );
                    wait = false,
                )
                wait(takeover)
                @test takeover.exitcode == 0
                rec = DistSSHRun._parse_output_lock(read(joinpath(tmp, ".distssh.lock"), String))
                @test rec !== nothing
                @test occursin("writer=$current", read(joinpath(tmp, ".distssh.lock"), String))
            end
        end

        @testset "in-process run gate" begin
            DistSSHRun._with_kit_inproc_run!(:go) do
                DistSSHRun._with_kit_inproc_run!(:hostinfo) do
                    @test DistSSHRun._kit_inproc_run_kind() === :go
                end
            end
            held = Channel{Nothing}(1)
            finish = Channel{Nothing}(1)
            t = @async DistSSHRun._with_kit_inproc_run!(:drive) do
                put!(held, nothing)
                take!(finish)
            end
            take!(held)
            @test_throws ArgumentError DistSSHRun._acquire_kit_inproc_run!(:ride)
            put!(finish, nothing)
            wait(t)
            DistSSHRun._with_kit_inproc_run!(:pipeline) do
                DistSSHRun._with_kit_inproc_run!(:sync) do
                    @test DistSSHRun._kit_inproc_run_kind() === :pipeline
                end
            end
        end

        @testset "with_kit_progress_suspended is reentrant" begin
            n = DistSSHRun.with_kit_progress_suspended() do
                DistSSHRun.with_kit_progress_suspended() do
                    2
                end
            end
            @test n == 2
        end

        @testset "with_kit_progress_suspended resets item-bar cursor" begin
            prev = DistSSHRun.CURRENT_PROGRESS[]
            try
                st = DistSSHRun.ProgressState("go", 2, 0, "go")
                push!(st.items, DistSSHRun.ProgressItem("local-1", :running, 0))
                st.drawn = 3
                st.cursor_hidden = true
                DistSSHRun.CURRENT_PROGRESS[] = st
                DistSSHRun.with_kit_progress_suspended() do
                    return nothing
                end
                @test st.drawn == 0
                @test !st.cursor_hidden
            finally
                DistSSHRun.CURRENT_PROGRESS[] = prev
            end
        end

        @testset "kit_spin! skips animation off verbose TTY" begin
            with_kit_verbosity(:quiet) do
                @test DistSSHRun._spinner_can_draw() == false
                @test DistSSHRun.kit_spin!("x: ") do
                    sleep(0.05)
                    42
                end == 42
            end
            with_kit_verbosity(:progress) do
                @test DistSSHRun._spinner_can_draw() == false
                @test DistSSHRun.kit_spin!("x: ") do
                    sleep(0.05)
                    42
                end == 42
            end
            with_kit_verbosity(:verbose) do
                withenv("NO_COLOR" => "1") do
                    @test DistSSHRun._spinner_can_draw() == false
                    @test DistSSHRun.kit_spin!("x: ") do
                        sleep(0.05)
                        42
                    end == 42
                end
            end
        end
    end

    @testset "background loop ignores InterruptException (#371)" begin
        n = Ref(0)
        t = @async begin
            while n[] < 3
                DistSSHRun._ignore_interrupt() do
                    n[] += 1
                    n[] == 1 && sleep(30)
                    return nothing
                end
            end
            :ok
        end
        t0 = time()
        while n[] < 1 && (time() - t0) < 5
            yield()
            sleep(0.01)
        end
        @test n[] >= 1
        sleep(0.05)
        schedule(t, InterruptException(); error = true)
        @test fetch(t) === :ok
        @test n[] >= 3
    end

    @testset "driver sigint as exception helper (#371)" begin
        @test DistSSHRun._with_driver_sigint_exceptions(() -> 7) == 7
    end

    @testset "init_log_file closes previous handle" begin
        _with_tempdir() do dir::String
            p1 = DistSSHRun.init_log_file(dir; prefix = "first")
            io1 = DistSSHRun.LOG_FILE_HANDLE[]
            @test io1 !== nothing && isopen(io1)
            p2 = DistSSHRun.init_log_file(dir; prefix = "second")
            io2 = DistSSHRun.LOG_FILE_HANDLE[]
            @test !isopen(io1)
            @test io2 !== nothing && isopen(io2)
            DistSSHRun.close_log_file()
            @test DistSSHRun.LOG_FILE_HANDLE[] === nothing
            @test isfile(p1) && isfile(p2)
        end
    end

    @testset "progress prints check diagnostics and up payload" begin
        out, _ = with_kit_verbosity(:progress) do
            _capture_stdio() do _, _
                DistSSHRun.fail("ssh not found in PATH")
                DistSSHRun.warn("Julia patch version differs")
                DistSSHRun.kit_payload_println("  parent: status-row")
                DistSSHRun.kit_payload_ok("✓ juliaup update")
                return nothing
            end
        end
        @test occursin("ssh not found in PATH", out)
        @test occursin("Julia patch version differs", out)
        @test occursin("status-row", out)
        @test occursin("juliaup update", out)
        quiet, _ = with_kit_verbosity(:quiet) do
            _capture_stdio() do _, _
                DistSSHRun.fail("ssh not found in PATH")
                DistSSHRun.kit_payload_println("  parent: status-row")
                return nothing
            end
        end
        @test !occursin("ssh not found in PATH", quiet)
        @test !occursin("status-row", quiet)
    end

    @testset "manifest refusal CLI classification" begin
        ship_pack_err = ArgumentError(
            "Manifest.toml file is excluded by ignore rules and will not be shipped. " *
                "Workers would instantiate a different resolution."
        )
        project_pack_err = ArgumentError(
            "Project.toml file is excluded by ignore rules and will not be shipped. " *
                "Workers would instantiate a different resolution."
        )
        buf = IOBuffer()
        @test DistSSHRun._report_manifest_refusal(ship_pack_err; io = buf)
        shown = String(take!(buf))
        @test occursin("excluded by ignore rules", shown)
        buf2 = IOBuffer()
        @test DistSSHRun._report_manifest_refusal(project_pack_err; io = buf2)
        @test occursin("Project.toml", String(take!(buf2)))
        @test !DistSSHRun._report_manifest_refusal(ArgumentError("unrelated failure"))
    end
end

@testset "examples that the help prints are accepted" begin
    parsers = Dict(
        "doctor" => DistSSHRun.parse_doctor_args,
        "up" => DistSSHRun.parse_up_args,
        "go" => DistSSHRun.parse_go_args,
        "drive" => DistSSHRun.parse_drive_args,
        "hostinfo" => DistSSHRun.parse_hostinfo_args,
    )
    pages = DistSSHRun.with_cli_entry(:DistSSHRun) do
        sprint(DistSSHRun.print_kit_root_usage) * sprint(io -> DistSSHRun.show_demo_usage(; io))
    end
    start = "julia --project=. -m DistSSHRun "
    tried = String[]
    for line in eachline(IOBuffer(pages))
        at = findfirst(start, line)
        at === nothing && continue #1
        words = String.(split(line[(last(at) + 1):end]))
        haskey(parsers, words[1]) || continue #1
        # A script here must exist only when the command runs.
        @test parsers[words[1]](words[2:end]) !== nothing
        push!(tried, words[1])
    end
    @test Set(tried) == Set(keys(parsers))

    # The same form in the docstrings and hints. The code that refuses it may name it.
    root = joinpath(pkgdir(DistSSHRun), "src")
    old = String[]
    for (dir, _, files) in walkdir(root), f in filter(endswith(".jl"), files)
        occursin(r"parent:[0-9N]", read(joinpath(dir, f), String)) && push!(old, f)
    end
    @test old == String[]

    # A hint names the package that was started, not another one.
    hints = DistSSHRun.with_cli_entry(() -> DistSSHRun.cli_m_project(), :DistSSHRun)
    @test hints == "julia --project=. -m DistSSHRun"
    for f in ("setup/checks.jl", "drive/workers.jl", "drive/run.jl")
        @test !occursin("-m DistSSHKit", read(joinpath(root, "DistSSHRun", "core", f), String))
    end
end
