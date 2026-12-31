# While a `drive` runs, a results folder on a host belongs to it. Otherwise two runs take
# each other's results, and `setup prune` can delete the folder before the collect.

"""One process of this run on each host. The lock is dead when that process has ended."""
function _drive_host_pids()::Dict{String, Int}
    pids = Dict{String, Int}()
    for wid in _drive_owned_worker_ids()
        endpoint = _interrupt_endpoint(wid)
        endpoint isa Tuple && get!(pids, String(first(endpoint)), Int(last(endpoint)))
    end
    return pids
end

"""
Lock `dir` on `host` for this run. Returns the error when another run has it, else `nothing`.

The same folder on two hosts (a shared disk), or on a host and here, is one folder of one
run. A host where no worker is known, or that cannot write the lock, only gives a warning.
"""
function _hold_host_folder!(
        host::AbstractString,
        dir::AbstractString;
        pid::Union{Nothing, Int} = get(_drive_host_pids(), String(host), nothing),
    )::Union{Nothing, String}
    pid === nothing && return nothing
    tag = DistSSHRun._DRIVE_LAUNCH_TAG[]
    word = DistSSHRun._remote_shell_path_word(dir)
    script = """
    $(DistSSHRun._output_lock_hold_shell_helpers())
    d=$word
    why=\$(_distssh_hold_lock "\$d" $(DistSSHRun.posix_quote(tag)) $pid 2>&1) && exit 0
    if _distssh_one_blocks "\$d/$(DistSSHRun._OUTPUT_LOCK_NAME)"; then
      cat "\$d/$(DistSSHRun._OUTPUT_LOCK_NAME)"
      exit 4
    fi
    printf '%s\\n' "\$why" >&2
    exit 5
    """
    code, out, err = DistSSHRun._remote_shell_status_parts(String(host), script)
    code == 0 && return nothing
    if code != 4
        print_warn(
            "Could not lock $dir on $host ($(strip(err))). " *
                "Do not start another run into the same folder until this one ends.\n",
        )
        return nothing
    end
    rec = DistSSHRun._parse_output_lock(out)
    if rec !== nothing
        rec.id == tag && return nothing
        rec.host == DistSSHRun._output_lock_host() && rec.pid == getpid() && return nothing
    end
    owner = rec === nothing ? "" : " (process $(rec.pid) on $(rec.host))"
    return "another run uses $dir on $host$owner, so the script did not start. " *
        "Wait until it ends, or choose another results folder (--output-dir, DISTSSH_COLLECT_DIRS)."
end

"""Remove the lock of this run from `dir`."""
function _release_host_folder_sh(dir::AbstractString)::String
    lock = DistSSHRun._remote_shell_path_word(joinpath(dir, DistSSHRun._OUTPUT_LOCK_NAME))
    line = DistSSHRun.posix_quote("id=" * DistSSHRun._DRIVE_LAUNCH_TAG[])
    return "if grep -qxF $line $lock 2>/dev/null; then rm -f $lock; fi"
end
