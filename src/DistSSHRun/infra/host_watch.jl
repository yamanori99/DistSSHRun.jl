# `ssh` gives up on a silent host after `DISTSSH_WAIT_PEER_SILENT` (10 minutes when not set),
# so that a short break of the network or a sleeping laptop does not end a run. Until then a
# run with a dead network looks like one that computes. This says so earlier.

# Seconds between two test connections to each host. A shorter run makes none.
const _HOST_WATCH_EVERY_S = Ref(120.0)
# A host that did not answer gets a second try after this time, before the warning.
const _HOST_WATCH_AGAIN_S = Ref(15.0)

"""The hosts that did not answer one new `ssh` connection."""
function _hosts_not_answering(hosts::Vector{String})::Vector{String}
    isempty(hosts) && return String[]
    results = _run_ssh_hosts!([host => "true" for host in hosts], _REAP_SSH_PHASE_S)
    return String[r.host for r in results if _ssh_phase_exit_code(r) != 0]
end

function _host_watch_note(host::AbstractString, silent::Bool)::String
    silent || return "$host answers again.\n"
    limit = round(Int, DistSSHBase.wait_seconds(:peer_silent, 600))
    return "$host does not answer new connections. The run waits, and goes on if the network " *
        "comes back. ssh gives up after $limit s without an answer (DISTSSH_WAIT_PEER_SILENT).\n"
end

"""
Print a warning while the script of a `drive` runs. `stdout` belongs to the script then: with a
log file it is a pipe, and what goes into it is shown after the run, or not at all.
"""
function _warn_during_main(msg::AbstractString)
    _progress_release_line!()
    print_warn(msg; io = stderr)
    return nothing
end

"""Test the hosts until `done` is closed. Print a line when a host stops or starts to answer."""
function _watch_hosts!(hosts::Vector{String}, done::Channel{Nothing})
    pause(seconds) = timedwait(() -> !isopen(done), seconds; pollint = min(1.0, seconds / 4)) === :ok
    silent = Set{String}()
    while !pause(_HOST_WATCH_EVERY_S[])
        missed = _hosts_not_answering(hosts)
        fresh = setdiff(missed, silent)
        if !isempty(fresh)
            pause(_HOST_WATCH_AGAIN_S[]) && break
            setdiff!(missed, setdiff(fresh, _hosts_not_answering(fresh)))
        end
        isopen(done) || break
        for host in hosts
            now_silent = host in missed
            now_silent == (host in silent) && continue
            now_silent ? push!(silent, host) : delete!(silent, host)
            _warn_during_main(_host_watch_note(host, now_silent))
        end
    end
    return nothing
end

"""Run `f`, and say while it runs when one of `hosts` stops answering."""
function _with_host_watch(f, hosts::AbstractVector{<:AbstractString})
    watched = unique(String[String(h) for h in hosts])
    isempty(watched) && return f()
    done = Channel{Nothing}(1)
    # Not waited for at the end: a test connection may still be open for some seconds.
    @async try
        _watch_hosts!(watched, done)
    catch e
        _warn_during_main("Hosts are no longer tested for silence: $(sprint(showerror, e))\n")
    end
    return try
        f()
    finally
        close(done)
    end
end
