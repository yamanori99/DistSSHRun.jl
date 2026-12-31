"""
Sentinel file name for `host`.

ASCII letters, digits, `.`, and `-` are kept. Every other byte (including `_`
and `:`) becomes `+` plus two lowercase hex digits, so `a:b` and `a_b` never
collide when hosts share a collect directory.
"""
function drive_sentinel_for_host(base::AbstractString, host::AbstractString)::String
    buf = IOBuffer()
    for b in codeunits(String(host))
        if (UInt8('A') <= b <= UInt8('Z')) ||
                (UInt8('a') <= b <= UInt8('z')) ||
                (UInt8('0') <= b <= UInt8('9')) ||
                b == UInt8('.') ||
                b == UInt8('-')
            write(buf, Char(b))
        else
            print(buf, '+', string(b; base = 16, pad = 2))
        end
    end
    return string(base, "_", String(take!(buf)))
end

"""
Shell command that writes the sentinel and waits until a new file is newer than it.

File times have steps: whole seconds on some disks, milliseconds on others. A result written in
the same step as the sentinel would not be newer, so it would not be collected. Exit code 75:
no newer file in about 10 seconds.
"""
function _place_sentinel_sh(sentinel::AbstractString)::String
    file = DistSSHRun._remote_shell_path_word(sentinel)
    # Collect leaves out every name that starts with the sentinel's.
    probe = DistSSHRun._remote_shell_path_word(string(sentinel, ".probe"))
    return """
    touch $file || exit 1
    tries=0
    while [ "\$tries" -lt 100 ]; do
      touch $probe || exit 1
      if [ -n "\$(find $probe -newer $file)" ]; then rm -f $probe; exit 0; fi
      tries=\$((tries + 1))
      sleep 0.1
    done
    rm -f $probe
    exit 75
    """
end

function place_drive_sentinels!(
        successful_hosts::Vector{String},
        script_dir::String,
        skip_collect::Bool,
        project_root::AbstractString,
    )::Union{Nothing, String}
    (skip_collect || isempty(successful_hosts)) && return ""
    sentinel_name = ".drive_sentinel_$(getpid())_$(Dates.format(now(), "yyyymmddTHHMMSS"))"
    repo_ra = canonical_local_path(project_root)
    collect_roots_sentinel = distributed_collect_root_dirs(script_dir, repo_ra)
    # The driver script may set `DISTSSH_COLLECT_DIRS` after drive starts
    # and before sentinels. Refuse here, before any remote mkdir.
    for local_rd in collect_roots_sentinel
        _early_local = DistSSHRun.canonical_local_path(local_rd)
        _error_collect_root_overlap(_early_local, repo_ra) && return nothing
    end
    for local_rd in collect_roots_sentinel
        _early_local = DistSSHRun.canonical_local_path(local_rd)
        for host in unique(successful_hosts)
            remote_early_abs = nothing
            try
                snap = let sel = DistSSHRun.active_source_selection()
                    sel === nothing ? nothing : sel.ship_id
                end
                remote_early = DistSSHRun._remote_work_layout_path(
                    _early_local, repo_ra, String[String(host)];
                    ship_id = snap,
                )
                remote_early_abs = ensure_remote_abs_path(host, remote_early)
                if remote_early_abs === nothing
                    print_warn("sentinel: cannot resolve collect root on $host\n")
                    continue
                end
                remote_early_abs = remote_early_abs::String
                pq = DistSSHRun._remote_shell_path_word(remote_early_abs)
                host_sentinel = drive_sentinel_for_host(sentinel_name, host)
                run(
                    pipeline(
                        DistSSHRun._host_sync_remote_shell_cmd(host, "mkdir -p $pq"),
                        stdout = devnull, stderr = devnull
                    )
                )
                held = _hold_host_folder!(host, remote_early_abs)
                if held !== nothing
                    println_fatal(held)
                    return nothing
                end
                placed = run(
                    pipeline(
                        ignorestatus(
                            DistSSHRun._host_sync_remote_shell_cmd(
                                host, _place_sentinel_sh(joinpath(remote_early_abs, host_sentinel)),
                            )
                        ),
                        stdout = devnull, stderr = devnull
                    )
                )
                if placed.exitcode == 75
                    print_warn(
                        "File times on $host do not move forward in $remote_early_abs. " *
                            "Results of this run may not be found and copied.\n",
                    )
                elseif !success(placed)
                    throw(ProcessFailedException(placed))
                end
            catch e
                DistSSHRun._rethrow_missing_host_tool(e)
                # Said when the results are collected.
                remote_early_abs isa String &&
                    _host_lacks_outside_root(host, local_rd, repo_ra, remote_early_abs) && continue
                print_warn("sentinel on $host: $(sprint(showerror, e))\n")
            end
        end
    end
    problems = _drive_write_problems(unique(successful_hosts), collect_roots_sentinel, repo_ra; at_end = false)
    isempty(problems) && return sentinel_name
    println_fatal(DistSSHRun._write_problem_error(problems; at_end = false))
    return nothing
end

"""
Whether `root` is outside the project and `host` does not have it.

Such a root has the same absolute path on a host. `/var/folders/...` of macOS cannot be
created on Linux, for example. A worker cannot have written there, so there is nothing to
collect, and that is not an error. `drive` tried to create it before the script started.
"""
function _host_lacks_outside_root(
        host::AbstractString,
        root::AbstractString,
        repo::AbstractString,
        there::AbstractString,
    )::Bool
    here = DistSSHRun.canonical_local_path(root)
    (here == repo || startswith(here, string(rstrip(repo, '/'), "/"))) && return false
    word = DistSSHRun._remote_shell_path_word(there)
    # 0 there, 1 not there. Anything else is ssh, which the caller has to see.
    return first(DistSSHRun._remote_shell_status_parts(String(host), "test -d $(word)")) == 1
end

"""
Test each collect root on each host and on this machine, see `_write_problems`. A root that a
host cannot name is left to collect.
"""
function _drive_write_problems(
        hosts::Vector{String},
        roots::Vector{String},
        repo::AbstractString;
        at_end::Bool,
        free::Dict{String, Int} = Dict{String, Int}(),
    )::Vector{DistSSHRun._WriteProblem}
    places = Tuple{Union{Nothing, String}, String}[(nothing, root) for root in roots]
    problems = DistSSHRun._WriteProblem[]
    sel = DistSSHRun.active_source_selection()
    ship_id = sel === nothing ? nothing : sel.ship_id
    for host in hosts, root in roots
        try
            there = DistSSHRun._remote_work_layout_path(
                DistSSHRun.canonical_local_path(root), repo, String[host]; ship_id = ship_id,
            )
            abs_there = ensure_remote_abs_path(host, there)
            abs_there === nothing && continue
            _host_lacks_outside_root(host, root, repo, abs_there) && continue
            push!(places, (host, String(abs_there)))
        catch e
            push!(problems, DistSSHRun._no_answer_problem("$(host):$(root)", e))
        end
    end
    return append!(problems, DistSSHRun._write_problems(places; at_end = at_end, free = free))
end

"""Turn SIGINT into an exception for the duration of `f`.

CLI `julia -m` defaults to exit-on-sigint, so Ctrl-C never reaches the
`is_sigint` catch. Restore the script default afterward
unless this is an interactive session (`drive!` from the REPL).
"""
function _with_driver_sigint_exceptions(f)
    Base.exit_on_sigint(false)
    try
        return f()
    finally
        if _SECOND_SIGINT_ARMED[]
            # A second press must cancel the cleanup episode, not
            # `jl_exit_thread0` (that deadlocks mid-cleanup on 1.14).
            Base.exit_on_sigint(false)
        else
            isinteractive() || Base.exit_on_sigint(true)
        end
    end
end

"""
Start the workers and get them ready, ended by Ctrl-C like `main` is.

Without this, Ctrl-C reaches any task, and one inside `addprocs` reports it as
a host that failed.
"""
function _cancellable_launch(f)
    return _with_driver_sigint_exceptions() do
        return _drive_cancellable(f)
    end
end

function run_driver_script!(enable_log::Bool; script_main::Union{Nothing, Method})
    writeln_both("Running script..."; color = :light_black)
    writeln_both("")
    call_main = () -> script_main === nothing ? nothing : _call_drive_script_hook(:main)
    return _with_driver_sigint_exceptions() do
        try
            log_io = LOG_FILE_HANDLE[]
            if enable_log && log_io !== nothing
                orig_stdout = stdout
                linebuf = UInt8[]
                rd, wr = redirect_stdout()
                reader = @async begin
                    shield_sigint() do
                        try
                            while true
                                data = _ignore_interrupt() do
                                    return readavailable(rd)
                                end
                                data isa AbstractVector{UInt8} || continue
                                if !isempty(data)
                                    # `:verbose`: live on the terminal. `:progress`: capture
                                    # and replay after the bar so the TTY stays a single line.
                                    # `:quiet`: kit log only.
                                    if DistSSHRun.kit_output_detail()
                                        write(orig_stdout, data)
                                    elseif DistSSHRun.kit_output_progress()
                                        DistSSHRun._append_job_stdout_capture!(data)
                                    end
                                    for b in data
                                        if b == 0x0d
                                            empty!(linebuf)
                                        elseif b == 0x0a
                                            write(log_io, linebuf)
                                            write(log_io, b)
                                            flush(log_io)
                                            empty!(linebuf)
                                        else
                                            push!(linebuf, b)
                                        end
                                    end
                                end
                                # NOTE: no `yield()` here on an empty read — `readavailable` already
                                # blocks while waiting for data or close, so spin-yielding instead of letting it
                                # block starves libuv's notice of `wr` closing (observed ~30s stalls).
                                isempty(data) && (eof(rd) || !isopen(wr)) && break
                            end
                            if !isempty(linebuf)
                                write(log_io, linebuf)
                                flush(log_io)
                            end
                        catch e
                            is_sigint(e) && return
                            isa(e, Base.IOError) || rethrow()
                        end
                    end
                end
                try
                    call_main()
                catch e
                    # Before `stdout` is put back. A second Ctrl-C that interrupts that leaves a
                    # closed `stdout`, and the cleanup of the run fails at its first line.
                    _interruptish(e) && _accept_drive_sigint!()
                    rethrow()
                finally
                    without_cancel() do
                        flush(stdout)
                        close(wr)
                        # `rd` normally reaches EOF once `wr` closes, but local worker processes
                        # (spawned via `addprocs`) inherit our stdout fd and keep the underlying
                        # pipe open while they run, so EOF may never arrive here. All real script
                        # output is already flushed to `rd` by this point (readavailable drains it
                        # as it's written), so a short grace period is enough before we force-close.
                        wait_ok = @async wait(reader)
                        for _ in 1:20
                            istaskdone(wait_ok) && break
                            sleep(0.05)
                        end
                        if !istaskdone(wait_ok)
                            close(rd)
                            wait(reader)
                        end
                        redirect_stdout(orig_stdout)
                    end
                end
            elseif DistSSHRun.kit_output_progress()
                # `--no-log` + `:progress`: release the live `\r` bar, then let
                # `main` own stdout/stderr on their original destinations.
                # Capturing would hide flushed prompts, merge stderr into the
                # replay buffer, and retain unbounded driver output in memory.
                # `progress_done!` draws the finished bar on a later line.
                DistSSHRun._progress_release_line!()
                try
                    call_main()
                finally
                    # Mid-line driver output (prompt without `\n`) would sit on
                    # the same row as the finished bar's `\r`. Separate them
                    # only when that bar can draw; redirected / `NO_COLOR`
                    # stdout must not gain a stray newline.
                    if DistSSHRun._progress_can_draw()
                        try
                            io = DistSSHRun._progress_io()
                            println(io)
                            flush(io)
                        catch
                        end
                    end
                end
            else
                call_main()
            end
        catch e
            # Arm the second Ctrl-C before this function's `finally` turns
            # exit-on-sigint back on. Cleanup itself runs in the frame.
            if _interruptish(e)
                _accept_drive_sigint!()
            end
            rethrow()
        end
    end
end

function _collect_find_failure(host::AbstractString, e, err_text)::ErrorException
    detail = replace(strip(String(err_text)), '\n' => ' ')
    if length(detail) > 240
        detail = first(detail, 240) * "…"
    end
    extra = isempty(detail) ? "" : ": " * detail
    return ErrorException("collect find -newer on $host: $(sprint(showerror, e))$extra")
end

function _collect_escape_line(rel::AbstractString, local_abs::AbstractString)::String
    return "Warning: skipping $rel; it would write outside $local_abs."
end

"""Claim `rel` for `host`, or say which name already has that file on this machine's disk.

The same name from two hosts is not a clash here ([`_place_result!`](@ref)).
"""
function _collect_one_file_clash!(
        claimed::Dict{Tuple{String, String}, Tuple{String, String}},
        local_abs::AbstractString,
        rel::AbstractString,
        host::AbstractString,
    )::Union{Nothing, String}
    key = (String(local_abs), DistSSHRun._one_file_key(rel))
    first_rel, first_host = get!(claimed, key, (String(rel), String(host)))
    first_rel == rel && return nothing
    DistSSHRun._one_file_on_disk(local_abs, first_rel, rel) || return nothing
    return "$(repr(String(rel))) is one file with $(repr(first_rel)) of $first_host on this machine's disk."
end

function collect_drive_results!(
        successful_hosts::Vector{String},
        script_dir::String,
        sentinel_name::String,
        skip_collect::Bool,
        path_anchor::String,
        project_root::AbstractString;
        julia::Union{Nothing, AbstractString} = nothing,
        guards::Vector{_CollectGuard} = _open_collect_guards(script_dir, project_root),
    )
    results_dir = DistSSHRun.resolve_drive_output_dir(script_dir)

    if isempty(successful_hosts)
        writeln_both("")
        writeln_field("Results", display_path(results_dir, path_anchor))
        return true, DistSSHRun.HostRunResult[]
    end

    writeln_both("")
    if skip_collect
        writeln_both("Results saved locally (no remote collection needed).")
        writeln_field("Results", display_path(results_dir, path_anchor))
        return true, [DistSSHRun.HostRunResult(h, true) for h in unique(successful_hosts)]
    end

    collect_roots = distributed_collect_root_dirs(script_dir, canonical_local_path(project_root))
    for local_rd in collect_roots
        mkpath(local_rd)
    end
    writeln_both("Collecting results from remote hosts..."; color = :light_black)
    repo_ra = canonical_local_path(project_root)
    hosts_u = unique(successful_hosts)
    # Before the copy, which needs space here too.
    free = Dict{String, Int}()
    unwritable = _drive_write_problems(hosts_u, collect_roots, repo_ra; at_end = true, free = free)
    n_hosts = length(hosts_u)
    totals = zeros(Int, n_hosts)
    errs = Vector{Any}(undef, n_hosts)
    fill!(errs, nothing)
    dup_lock = ReentrantLock()
    guard_of = Dict(g.root => g for g in guards)
    escape_warns = String[]
    not_there = String[]
    say_left_out(host, rels) = isempty(rels) || lock(dup_lock) do
        push!(escape_warns, DistSSHRun._git_left_out_line(host, rels))
    end
    claimed = Dict{Tuple{String, String}, Tuple{String, String}}()

    DistSSHRun.map_host_jobs(hosts_u) do i, host
        DistSSHRun._drive_host_span!(host, "collect", :running)
        total_for_host = 0
        host_err = nothing
        try
            for local_rd in collect_roots
                local_abs = DistSSHRun.canonical_local_path(local_rd)
                snap = let sel = DistSSHRun.active_source_selection()
                    sel === nothing ? nothing : sel.ship_id
                end
                remote_rd_collect = DistSSHRun._remote_work_layout_path(
                    local_abs, repo_ra, String[String(host)];
                    ship_id = snap,
                )
                resolved_rd = ensure_remote_abs_path(host, remote_rd_collect)
                if resolved_rd === nothing
                    host_err === nothing && (
                        host_err = ErrorException(
                            "cannot resolve remote collect root on $host",
                        )
                    )
                    continue
                end
                remote_rd_abs = resolved_rd::String
                if _host_lacks_outside_root(host, local_rd, repo_ra, remote_rd_abs)
                    lock(dup_lock) do
                        push!(not_there, "$(host) has no $(remote_rd_abs), so nothing is collected from there")
                    end
                    continue
                end
                host_sentinel = drive_sentinel_for_host(sentinel_name, host)
                remote_sentinel = joinpath(remote_rd_abs, host_sentinel)
                err_buf = IOBuffer()
                left_out = String[]
                try
                    remote_find_raw = try
                        pq = DistSSHRun._remote_shell_path_word(remote_rd_abs)
                        sq = DistSSHRun._remote_shell_path_word(remote_sentinel)
                        # Exclude every host sentinel for this run (`base_*`), not only
                        # this host's file (shared trees otherwise collect others).
                        nq = DistSSHRun._remote_shell_path_word(sentinel_name * "_*")
                        lq = DistSSHRun.posix_quote(DistSSHRun._OUTPUT_LOCK_NAME * "*")
                        # `-cnewer` takes a file that got its old time back (`cp -p`,
                        # `mv`, `tar x`). A `find` without it takes the write time only.
                        read(
                            pipeline(
                                DistSSHRun._host_sync_remote_shell_cmd(
                                    host,
                                    "if find $sq -cnewer $sq >/dev/null 2>&1; then " *
                                        "find $pq -type f \\( -newer $sq -o -cnewer $sq \\) ! -name $nq ! -name $lq -print0; else " *
                                        "find $pq -type f -newer $sq ! -name $nq ! -name $lq -print0; fi",
                                );
                                stderr = err_buf,
                            ),
                            String,
                        )
                    catch e
                        DistSSHRun._rethrow_missing_host_tool(e)
                        throw(_collect_find_failure(host, e, String(take!(err_buf))))
                    end
                    rel_lines = String[]
                    for lp in _find_print0_paths(remote_find_raw)
                        rel = DistSSHRun._rel_below(remote_rd_abs, lp)
                        isempty(rel) && continue
                        startswith(rel, "..") && continue
                        git = DistSSHRun._git_part_of_rel(rel)
                        if git !== nothing
                            push!(left_out, git)
                            continue
                        end
                        push!(rel_lines, rel)
                    end

                    if !isempty(rel_lines)
                        uniq = String[]
                        for rel in unique(rel_lines)
                            if DistSSHRun._collect_dest_escapes_root(local_abs, rel)
                                lock(dup_lock) do
                                    push!(escape_warns, _collect_escape_line(rel, local_abs))
                                end
                                host_err === nothing && (
                                    host_err = ErrorException(
                                        "collect path escapes $local_abs: $rel",
                                    )
                                )
                                continue
                            end
                            clash = lock(dup_lock) do
                                _collect_one_file_clash!(claimed, local_abs, rel, String(host))
                            end
                            if clash !== nothing
                                host_err === nothing && (
                                    host_err = ErrorException("$clash It was not copied and is still in $remote_rd_abs")
                                )
                                continue
                            end
                            push!(uniq, rel)
                        end
                        if isempty(uniq)
                            continue
                        end
                        total_for_host += DistSSHRun._pull_tar_rels!(
                            host, remote_rd_abs, local_abs, uniq;
                            julia_bin = DistSSHRun._pull_remote_julia(host, julia),
                            place = (src, rel) -> _place_result!(guard_of[local_abs], host, src, rel),
                            left_out = left_out,
                        )
                    end
                catch e
                    DistSSHRun.is_sigint(e) && rethrow()
                    host_err === nothing && (host_err = e)
                finally
                    say_left_out(host, left_out)
                    try
                        rq = DistSSHRun._remote_shell_path_word(remote_sentinel)
                        run(
                            pipeline(
                                DistSSHRun._host_sync_remote_shell_cmd(
                                    host, "rm -f $rq; " * _release_host_folder_sh(remote_rd_abs),
                                ),
                                stdout = devnull, stderr = devnull,
                            )
                        )
                    catch e
                        DistSSHRun._rethrow_missing_host_tool(e)
                    end
                end
            end
        catch e
            DistSSHRun.is_sigint(e) && rethrow()
            host_err === nothing && (host_err = e)
        finally
            DistSSHRun._drive_host_span!(
                host, "collect", host_err === nothing ? :ok : :fail,
            )
        end
        totals[i] = total_for_host
        errs[i] = host_err
    end

    foreach(line -> print_warn(line * "\n"), sort!(not_there))
    sort!(unique!(escape_warns))
    for line in escape_warns
        print_warn(line * "\n")
    end

    collect_ok = true
    host_results = Vector{DistSSHRun.HostRunResult}(undef, n_hosts)
    for i in 1:n_hosts
        host = hosts_u[i]
        total_for_host = totals[i]
        host_err = errs[i]
        not_copied = sum(g -> count(k -> k.host == host, g.kept), guards; init = 0)
        if host_err === nothing && not_copied > 0
            host_err = ErrorException("$not_copied result(s) not copied, see below")
        end
        write_both("  $host: ")
        if host_err !== nothing
            collect_ok = false
            print_progress_err("✗ ($host_err)")
        elseif total_for_host == 0
            print_progress_warn("(nothing to collect)")
        else
            print_ok("✓ ($total_for_host file$(total_for_host == 1 ? "" : "s"))")
        end
        writeln_both("")
        host_results[i] = DistSSHRun.HostRunResult(host, host_err === nothing, host_err)
    end
    coll_disp = join(
        (display_path(String(p), path_anchor) for p in collect_roots),
        ", ",
    )
    writeln_field("Results", coll_disp)
    _print_kept_files(guards, path_anchor)
    _note_drive_empty_results(guards, free)
    DistSSHRun._note_write_problems!(unwritable; copied = collect_ok) && (collect_ok = false)
    return collect_ok, host_results
end
