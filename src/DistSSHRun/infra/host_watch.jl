# `ssh` gives up on a silent host after `DISTSSH_WAIT_PEER_SILENT` (10 minutes when not set),
# so that a short break of the network or a sleeping laptop does not end a run. Until then a
# run with a dead network looks like one that computes. This says so earlier.
#
# The same test connection asks for the processes of the run. A worker or a slot can be gone
# while the `ssh` on this machine that carries its messages stays open. The run would wait
# for its answer without end.

# Seconds between two test connections to each host.
const _HOST_WATCH_EVERY_S = Ref(120.0)
# The first one comes earlier: only a process that was seen once can be missed later.
# A shorter run makes none.
const _HOST_WATCH_FIRST_S = Ref(10.0)
# A host that did not answer, or a process that is missing, gets a second try after this time.
const _HOST_WATCH_AGAIN_S = Ref(15.0)

"""
A process of the run on `host`. `tag` is the mark on its command line. `pid` is `nothing` when
every process with the mark counts. `waits()` says whether the run still waits for it, and
`lose!()` ends that wait.
"""
struct _WatchedProcess{W <: Function, L <: Function}
    host::String
    name::String
    tag::String
    pid::Union{Nothing, Int}
    waits::W
    lose!::L
end

"""Prints, for each tag, a line `tag TAG`, the pids, and a line `exit CODE` with the exit code of `ps`."""
function _watched_pids_sh(tags::Vector{String})::String
    isempty(tags) && return "true"
    # `ssh` runs this without the login shell's PATH.
    parts = String["PATH=\"\${PATH:+\$PATH:}/usr/bin:/bin\"", "all=\$(ps -A -ww -o pid= -o args=)", "code=\$?"]
    for tag in tags
        pattern = posix_quote(_kit_job_pkill_regex(tag))
        # The `ssh` that started the process has the mark too. It is here when `host` is this machine.
        push!(
            parts,
            "echo $(posix_quote("tag " * tag))",
            "printf '%s\\n' \"\$all\" | grep -E $pattern | " *
                "while read -r pid program rest; do case \"\$program\" in ssh|*/ssh) ;; *) echo \"\$pid\" ;; esac; done",
            "echo \"exit \$code\"",
        )
    end
    return join(parts, "; ")
end

"""Tag => pids from the output of [`_watched_pids_sh`](@ref). A tag that could not be looked up is left out."""
function _parse_watched_pids(text::AbstractString)::Dict{String, Vector{Int}}
    found = Dict{String, Vector{Int}}()
    tag, pids = "", Int[]
    for line in eachsplit(text, '\n')
        if startswith(line, "tag ")
            tag, pids = String(chopprefix(line, "tag ")), Int[]
        elseif startswith(line, "exit ")
            line == "exit 0" && !isempty(tag) && (found[tag] = pids)
        else
            pid = tryparse(Int, line)
            pid === nothing || push!(pids, pid)
        end
    end
    return found
end

"""
Ask each host over one new `ssh` connection. `nothing` for a host that did not answer,
else the pids for each tag of `watched` there.
"""
function _ask_hosts(
        hosts::Vector{String},
        watched::Vector{_WatchedProcess} = _WatchedProcess[],
    )::Dict{String, Union{Nothing, Dict{String, Vector{Int}}}}
    answers = Dict{String, Union{Nothing, Dict{String, Vector{Int}}}}()
    isempty(hosts) && return answers
    outs = [IOBuffer() for _ in hosts]
    cmds = Pair{String, String}[
        host => _watched_pids_sh(unique(String[p.tag for p in watched if p.host == host])) for host in hosts
    ]
    for (result, out) in zip(_run_ssh_hosts!(cmds, _REAP_SSH_PHASE_S; outs = outs), outs)
        answers[result.host] = _ssh_phase_exit_code(result) == 0 ? _parse_watched_pids(String(take!(out))) : nothing
    end
    return answers
end

"""True or false: the process is there or not. `nothing`: the host did not say."""
function _process_is_there(process::_WatchedProcess, answers)::Union{Nothing, Bool}
    pids = get(something(get(answers, process.host, nothing), Dict{String, Vector{Int}}()), process.tag, nothing)
    pids === nothing && return nothing
    return process.pid === nothing ? !isempty(pids) : process.pid in pids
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

"""
Test the hosts until `done` is closed. Print a line when a host stops or starts to answer.
`watched()` gives the processes that the run waits for at this moment. One that was there in an
earlier test, and is missing in two tests in a row, is lost.
"""
function _watch_hosts!(hosts::Vector{String}, done::Channel{Nothing}, watched::Function)
    pause(seconds) = timedwait(() -> !isopen(done), seconds; pollint = min(1.0, seconds / 4)) === :ok
    silent = Set{String}()
    seen = Set{Tuple{String, String, Union{Nothing, Int}}}()
    unsure = Set{String}()
    key(p) = (p.host, p.tag, p.pid)
    wait_s = min(_HOST_WATCH_FIRST_S[], _HOST_WATCH_EVERY_S[])
    while !pause(wait_s)
        wait_s = _HOST_WATCH_EVERY_S[]
        processes = watched()::Vector{_WatchedProcess}
        answers = _ask_hosts(hosts, processes)
        fresh = String[h for h in hosts if answers[h] === nothing && !(h in silent)]
        missing_now = _WatchedProcess[p for p in processes if _process_is_there(p, answers) === false && p.waits()]
        if !isempty(fresh) || !isempty(missing_now)
            pause(_HOST_WATCH_AGAIN_S[]) && break
            again = unique!(vcat(fresh, String[p.host for p in missing_now]))
            merge!(answers, _ask_hosts(again, processes))
        end
        isopen(done) || break
        for host in hosts
            now_silent = answers[host] === nothing
            now_silent == (host in silent) && continue
            now_silent ? push!(silent, host) : delete!(silent, host)
            _warn_during_main(_host_watch_note(host, now_silent))
        end
        for process in processes
            there = _process_is_there(process, answers)
            if there === true
                push!(seen, key(process))
            elseif there === nothing
                (process.host in silent || process.host in unsure) && continue
                push!(unsure, process.host)
                _warn_during_main(
                    "Cannot tell whether $(process.name) on $(process.host) still runs: `ps` gave no answer there.\n",
                )
            elseif process in missing_now && process.waits()
                if key(process) in seen
                    _warn_during_main(
                        "$(process.name) on $(process.host) is gone, but its connection is still open. " *
                            "The run does not wait for it any longer.\n",
                    )
                    process.lose!()
                elseif !(process.host in unsure)
                    push!(unsure, process.host)
                    _warn_during_main(
                        "Cannot tell whether $(process.name) on $(process.host) still runs: " *
                            "it was not found there, now or before. The run waits.\n",
                    )
                end
            end
        end
    end
    return nothing
end

"""
Run `f`, and say while it runs when one of `hosts` stops answering. A process of `watched()`
that is gone while the run still waits for it is given up.
"""
function _with_host_watch(
        f,
        hosts::AbstractVector{<:AbstractString};
        watched::Function = () -> _WatchedProcess[],
    )
    names = unique(String[String(h) for h in hosts])
    isempty(names) && return f()
    done = Channel{Nothing}(1)
    # Not waited for at the end: a test connection may still be open for some seconds.
    @async try
        _watch_hosts!(names, done, watched)
    catch e
        _warn_during_main("Hosts are no longer tested for silence: $(sprint(showerror, e))\n")
    end
    return try
        f()
    finally
        close(done)
    end
end
