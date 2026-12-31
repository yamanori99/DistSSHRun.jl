# Processes that a script started and did not wait for.
#
# A file that such a process still writes is collected cut off, and nothing shows it.
# Which process to wait for is not visible from outside, and one that never ends would
# keep the run from ending. So the run does not wait. It names them. A run that is
# stopped ends them (`programs.jl`).

const _LEFT_RUNNING_FILE = "left-running.txt"

# Evaluated in the process of the slot or worker, which may not have this package: a
# function of the processes that were there before. It gives one line for each process
# that is left, "?" when the processes could not be listed. With `before`, processes in
# the same process group count too: those that a shell left in the background have no
# parent any more. That needs a group of its own, as a slot over ssh has. A process
# that is about to end gets a second. One that made its own session is not seen.
#
# The watcher of the slot or worker is left out, with what it starts. It is known by its
# name, which the shells above a slot over ssh have in their command lines too: they
# wrote the loader. So a process above this one is not a watcher.
const _LEFT_RUNNING_SRC = """
function (before)
    function left_now()
        rows = Tuple{Int, Int, Int, String}[]
        ps = something(Sys.which("ps"), "/bin/ps")
        for line in eachline(`\$ps -A -ww -o pid= -o ppid= -o pgid= -o args=`)
            part = split(line; limit = 4)
            length(part) == 4 || continue
            endswith(part[4], "ps -A -ww -o pid= -o ppid= -o pgid= -o args=") && continue
            push!(rows, (parse(Int, part[1]), parse(Int, part[2]), parse(Int, part[3]), String(part[4])))
        end
        me = getpid()
        own = Set([me])
        up = Dict(row[1] => row[2] for row in rows)
        above = Set{Int}()
        at = me
        while haskey(up, at) && !(at in above)
            push!(above, at)
            at = up[at]
        end
        watch = Set(
            row[1] for row in rows if !(row[1] in above) &&
                (occursin("$(_GO_SLOT_WATCH_NAME)", row[4]) || occursin("$(_DRIVE_WATCH_NAME)", row[4]))
        )
        for set in (watch, own)
            n = 0
            while n != length(set)
                n = length(set)
                for row in rows
                    row[2] in set && push!(set, row[1])
                end
            end
        end
        group = [row[3] for row in rows if row[1] == me]
        return Dict(
            row[1] => row[4] for row in rows if row[1] != me && !(row[1] in watch) &&
                (row[1] in own || (before !== nothing && row[3] in group && !(row[1] in before)))
        )
    end
    try
        left = left_now()
        for _ in 1:4
            isempty(left) && break
            sleep(0.25)
            again = left_now()
            filter!(pair -> haskey(again, pair.first), left)
        end
        return [string("PID ", pid, ": ", first(left[pid], 120)) for pid in sort!(collect(keys(left)))]
    catch
        return ["?"]
    end
end
"""

# In the loader of a slot. `__distssh_own_group` is defined there for a slot over ssh.
# It is registered before the script runs, so the hooks of the script, and of
# Distributed, which ends its workers, have run by then.
const _LEFT_RUNNING_LOADER_SRC = """
let
    left_running = $(_LEFT_RUNNING_SRC)
    file = joinpath(@__DIR__, $(repr(_LEFT_RUNNING_FILE)))
    before = if isdefined(Main, :__distssh_own_group)
        try
            ps = something(Sys.which("ps"), "/bin/ps")
            Set(parse(Int, line) for line in eachline(`\$ps -A -o pid=`))
        catch
            nothing
        end
    else
        nothing
    end
    atexit() do
        left = left_running(before)
        isempty(left) || write(file, join(left, Char(10)))
    end
end
"""

const _LEFT_RUNNING_CALL = Expr(:call, Meta.parse(_LEFT_RUNNING_SRC), nothing)

function _left_running_message(place::AbstractString, left::Vector{String})::Union{Nothing, String}
    isempty(left) && return nothing
    left == ["?"] && return "$(place): could not check whether the script left a process running (`ps` failed)."
    most = 5
    names = join(("    " * line for line in first(left, most)), "\n")::String
    more = length(left) <= most ? "" : "\n    and $(length(left) - most) more"
    return "$(place): started by the script and still running when it ended:\n$(names)$(more)\n" *
        "  A file that it still writes may be collected cut off. " *
        "Wait for it in the script (`wait(proc)`, or `run` without `wait = false`)."
end

"""Name what the script of a `go` slot left running. `slot_dir`: its folder on this machine."""
function _warn_go_slot_left_running(place::AbstractString, slot_dir::AbstractString)
    file = DistSSHBase.resolve_local_state_item(String(slot_dir), _LEFT_RUNNING_FILE)
    isfile(file) || return nothing
    msg = _left_running_message(place, String[line for line in eachline(file)])
    msg === nothing || print_warn(msg * "\n")
    return nothing
end

"""Name what the workers `wids` of a `drive` left running. A worker that does not answer is not asked twice."""
function warn_workers_left_running(wids::AbstractVector{<:Integer}; timeout::Real = 10.0)
    found = Dict{Int, Vector{String}}()
    for w in wids
        @async begin
            left = try
                remotecall_fetch(Core.eval, w, Main, _LEFT_RUNNING_CALL)::Vector{String}
            catch e
                e isa InterruptException && rethrow()
                ["?"]
            end
            found[w] = left
        end
    end
    timedwait(() -> length(found) == length(wids), Float64(timeout); pollint = 0.02)
    for w in wids
        msg = _left_running_message("worker $(w) on $(_worker_precompile_host(w))", get(found, w, ["?"]))
        msg === nothing || print_warn(msg * "\n")
    end
    return nothing
end
