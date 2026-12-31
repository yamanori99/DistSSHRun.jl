# `setup delete`, `prune`, and `cleanup` with `--dry-run`: the same checks, then a list. Nothing is removed or stopped.

"""Print a line of the list, also with `--quiet`: without the list, a dry run says nothing."""
function _preview_println(line::AbstractString = "")
    println(stdout, line)
    _kit_log_writeln(line)
    return nothing
end

"""One line for each `du -sk` line of `text`."""
function _would_remove_lines(text::AbstractString)::Vector{String}
    lines = String[]
    for line in eachsplit(text, '\n'; keepempty = false)
        kib, path = split(line, '\t'; limit = 2)
        push!(lines, "would remove $(path) ($(Base.format_bytes(1024 * parse(Int, strip(kib)))))")
    end
    return lines
end

"""What a preview script says on `host`: its output, and the reason when it refuses."""
function _preview_on_host(host::String, sh::AbstractString)::Tuple{String, Union{Nothing, String}}
    code, out, err = try
        _remote_shell_status_parts(host, sh)
    catch e
        # The host cannot be reached.
        e isa ArgumentError || rethrow()
        return "", e.msg
    end
    code == 0 && return out, nothing
    reason = strip(err)
    return out, isempty(reason) ? "exit $(code)" : String(reason)
end

function _print_preview!(place::AbstractString, lines::Vector{String}, refused, nothing_text::AbstractString)
    _preview_println("  $(place):")
    for line in lines
        _preview_println("    $(line)")
    end
    isempty(lines) && refused === nothing && _preview_println("    $(nothing_text)")
    if refused !== nothing
        for line in eachsplit(refused, '\n')
            print_err("    $(line)\n")
        end
    end
    return nothing
end

"""Ask each host with `ask(host)`, which gives the lines to print and a reason or `nothing`."""
function _preview_hosts(ask, hosts::Vector{String}, nothing_text::AbstractString)::NamedTuple
    answers = Vector{Tuple{Vector{String}, Union{Nothing, String}}}(undef, length(hosts))
    map_host_jobs(hosts) do i, host
        answers[i] = ask(host)
    end
    results = HostResult[]
    for (host, (lines, refused)) in zip(hosts, answers)
        _print_preview!(host, lines, refused, nothing_text)
        text = refused === nothing ? join(lines, '\n') : join([lines; refused], '\n')
        push!(results, HostResult(host, refused === nothing, text))
    end
    failed = count(r -> !r.ok, results)
    counts = host_op_result(succeeded = length(results) - failed, failed = failed)
    return (; counts..., hosts = results)
end

function preview_delete(hosts::Vector{String}, remote_path::String, deploy_root::AbstractString)::NamedTuple
    _checked_remote_dest(remote_path)
    _checked_remote_dest(String(deploy_root))
    _refuse_depot_target(remote_path)
    sh = _remote_delete_shell(remote_path, deploy_root; dry_run = true)
    return _preview_hosts(hosts, "$(remote_path) does not exist") do host
        out, refused = _preview_on_host(host, sh)
        return _would_remove_lines(out), refused
    end
end

function preview_prune(
        hosts::Vector{String},
        remote_path::AbstractString,
        project::AbstractString;
        older_days::Union{Nothing, Integer} = nothing,
        id::Union{Nothing, AbstractString} = nothing,
        skip_setup::Union{Nothing, AbstractString} = nothing,
    )::NamedTuple
    remote_path = _checked_remote_dest(remote_path)
    _refuse_depot_target(remote_path)
    id = id === nothing ? nothing : _parse_kit_job_id(String(id))
    leaves = _matching_kit_leaf_dirs(
        project; older_days = older_days, id = id, skip_setup = skip_setup,
    )
    blocked = Dict(leaf => _output_lock_prune_block(leaf) for leaf in leaves)
    lines = String[]
    for leaf in leaves
        blocked[leaf] === nothing || continue
        append!(lines, _would_remove_lines(read(`du -sk $leaf`, String)))
    end
    refused = String[reason for reason in values(blocked) if reason !== nothing]
    _print_preview!(
        "localhost", lines, isempty(refused) ? nothing : join(sort!(refused), '\n'), "nothing to remove",
    )
    if !isempty(refused)
        _preview_println("  The hosts are not asked: `prune` stops at the leaf in use on this machine.")
        here = HostResult(PARENT_HOST_NAME, false, join(refused, '\n'))
        return (; host_op_result(succeeded = 0, failed = 1)..., hosts = [here])
    end
    return _preview_hosts(hosts, "nothing to remove") do host
        locks, unread = _preview_on_host(host, _list_locks_shell(remote_path))
        unread === nothing || return String[], unread
        sh = _prune_remote_shell(
            remote_path;
            older_days = older_days, id = id, released = _released_lock_owners(locks),
            dry_run = true,
        )
        out, why = _preview_on_host(host, sh)
        return _would_remove_lines(out), why
    end
end

"""
Lists the processes that `cleanup` would end: those with the mark of the job on their command
line, and the programs that they started.
"""
function _tagged_workers_list_sh(job_id::AbstractString)::String
    argv = _programs_argv(
        """
        _all=\$(ps -A -ww -o pid= -o args=) || exit
        { printf '%s\\n' "\$_all" | grep -E "\$1"; distssh_programs "" "\$1" ""; } |
          while read -r _pid _rest; do ps -o pid=,etime=,comm= -p "\$_pid"; done
        exit 0
        """, _kit_job_pkill_regex(job_id),
    )
    return _programs_line(argv)
end

function _would_stop_lines(text::AbstractString)::Vector{String}
    lines = String[]
    for line in eachsplit(text, '\n'; keepempty = false)
        pid, age, name = split(strip(line), ' '; limit = 3, keepempty = false)
        push!(lines, "would stop PID $(pid), running for $(age): $(strip(name))")
    end
    return lines
end

function preview_cleanup(hosts::Vector{String}, job_id::AbstractString)::NamedTuple
    sh = _tagged_workers_list_sh(job_id)
    none = "no worker of job $(job_id)"
    _print_preview!("localhost", _would_stop_lines(read(`sh -c $sh`, String)), nothing, none)
    return _preview_hosts(hosts, none) do host
        out, refused = _preview_on_host(host, sh)
        return _would_stop_lines(out), refused
    end
end

"""Last line of a preview. Returns whether every host would do it."""
function finish_preview!(result)::Bool
    _preview_println()
    _preview_println("Dry run: nothing was removed or stopped.")
    result.failed == 0 || print_err("$(result.failed) host(s) would refuse, or did not answer.\n")
    return result.failed == 0
end
