# Julia's `write` drops the error of a full disk, so a script ends well with empty or cut
# results (JuliaLang/julia#44535). A test file before and after the script tells instead.

# A `write` that does not fit can leave the free space as it was (APFS), so the test file
# still fits. Only an empty result shows it, and an empty result can be right. The run then
# says how much space was left. Files that `go` and `drive` make themselves do not count.
const _EMPTY_RESULTS_SH = """
cd "\$d" || exit 1
empty=\$(find . -type f -size 0 ! -name julia.stdout.log ! -name '.drive_sentinel_*' ! -path '*/.distssh/*' 2>/dev/null | head -1)
[ -z "\$empty" ] || df -Pk . 2>/dev/null | awk 'NR == 2 { print "free", \$4 }'
"""

# 1 MiB. Exit 3 means that results may not fit, and stderr says why.
function _write_check_sh(dir_q::AbstractString; at_end::Bool)::String
    # A caller may have a PATH without the system tools.
    return """
    PATH="\${PATH:+\$PATH:}/usr/bin:/bin"
    d=$dir_q
    f="\$d/.distssh-write-check-\$\$"
    if why=\$(mkdir -p "\$d" 2>&1 && dd if=/dev/zero of="\$f" bs=65536 count=16 2>&1); then
      rm -f "\$f"
    else
      rm -f "\$f"
      printf '%s\\n' "\$why" >&2
      exit 3
    fi
    """ * (at_end ? _EMPTY_RESULTS_SH : "")
end

"""The line of `text` that names the cause, without the counts that `dd` adds."""
function _write_check_reason(text::AbstractString)::String
    lines = filter(!isempty, strip.(split(text, '\n')))
    isempty(lines) && return "no reason given"
    return String(last(split(first(lines), ": ")))
end

"""
A place that took no test file, and why. `kind` is `:space` (no space), `:write` (another reason),
or `:unknown` (the test did not run, so nothing is known about the place).
"""
struct _WriteProblem
    place::String
    why::String
    kind::Symbol
end

_write_problem_kind(reason::AbstractString)::Symbol =
    occursin(r"no space left|quota exceeded"i, reason) ? :space : :write

_places_line(problems::Vector{_WriteProblem})::String = join(("$(p.place) ($(p.why))" for p in problems), "; ")

"""For a `catch`: `ssh` itself failed. The other hosts may have results, so the run goes on."""
function _no_answer_problem(place::AbstractString, e)::_WriteProblem
    e isa ArgumentError || rethrow()
    return _WriteProblem(place, first(split(e.msg, '\n')), :unknown)
end

"""
The problem of writing results to `dir` on `host` (`nothing`: this machine), or `nothing`.
Also the free KiB there when it holds an empty result.
"""
function _write_problem(
        name::AbstractString,
        host::Union{Nothing, String},
        dir::AbstractString;
        at_end::Bool,
    )::Tuple{Union{Nothing, _WriteProblem}, Union{Nothing, Int}}
    place = "$(name):$(dir)"
    if host === nothing
        out = IOBuffer()
        err = IOBuffer()
        proc = run(
            pipeline(
                ignorestatus(`/bin/sh -c $(_write_check_sh(posix_quote(String(dir)); at_end = at_end))`);
                stdin = devnull, stdout = out, stderr = err,
            ),
        )
        code, answer, why = proc.exitcode, String(take!(out)), String(take!(err))
    else
        code, answer, why = try
            _remote_shell_status_parts(host, _write_check_sh(_remote_shell_path_word(dir); at_end = at_end))
        catch e
            return _no_answer_problem(place, e), nothing
        end
    end
    free = startswith(answer, "free ") ? tryparse(Int, strip(chopprefix(answer, "free "))) : nothing
    code == 0 && return nothing, free
    reason = _write_check_reason(why)
    code == 3 && return _WriteProblem(place, reason, _write_problem_kind(reason)), free
    return _WriteProblem(place, "exit $(code): $(reason)", :unknown), free
end

"""
The places that take no test file. `nothing` as host is this machine.
`free` gets the free KiB of each place with an empty result.
"""
function _write_problems(
        places::AbstractVector{<:Tuple{Union{Nothing, String}, String}};
        at_end::Bool,
        free::Dict{String, Int} = Dict{String, Int}(),
    )::Vector{_WriteProblem}
    names = String[something(host, "this machine") for (host, _) in places]
    found = asyncmap(
        (name, p) -> _write_problem(name, p...; at_end = at_end), names, places;
        ntasks = _SSH_PHASE_CONCURRENCY,
    )
    problems = _WriteProblem[]
    for (name, (problem, kib)) in zip(names, found)
        kib === nothing || (free[name] = min(kib, get(free, name, kib)))
        problem === nothing || push!(problems, problem)
    end
    return problems
end

function _write_problem_error(problems::Vector{_WriteProblem}; at_end::Bool, copied::Bool = false)::String
    failed = filter(p -> p.kind !== :unknown, problems)
    # Only before the script. At the end, `_note_write_problems!` names these places.
    isempty(failed) && return join(
        [
            "what: cannot tell whether results can be written, so the script did not start",
            "where: " * _places_line(problems),
            "why: the test did not run there",
            "fix: make sure that the host answers, then run again",
        ],
        "\n",
    )
    full = all(p -> p.kind === :space, failed)
    return join(
        at_end ? [
                "what: results of this run may be missing or cut off",
                "where: " * _places_line(failed),
                "why: when the script ended, " *
                (full ? "there was no space for them" : "a test file could not be written there") *
                ". Julia does not report a failed write to the script",
                "fix: " * (copied ? "what was there is copied. " : "") *
                (full ? "Free space there" : "Free space there or make the folder writable") * " and run again",
            ] : [
                "what: results cannot be written, so the script did not start",
                "where: " * _places_line(problems),
                "why: a test file could not be written there",
                "fix: free space there or make the folder writable, then run again",
            ],
        "\n",
    )
end

"""
Name the places at the end of the output. True when the run fails for them.
`copied`: the results of all hosts are on this machine.
"""
function _note_write_problems!(problems::Vector{_WriteProblem}; copied::Bool)::Bool
    unknown = filter(p -> p.kind === :unknown, problems)
    isempty(unknown) || push!(
        _END_NOTES,
        (:warn, "Could not test whether the results of this run fit on the disk: $(_places_line(unknown)). Check the results from there."),
    )
    length(unknown) == length(problems) && return false
    push!(_END_NOTES, (:error, _write_problem_error(problems; at_end = true, copied = copied)))
    return true
end

# Printed after the progress table, where the end of a run is read.
const _END_NOTES = Tuple{Symbol, String}[]

function _print_end_notes!()
    notes = splice!(_END_NOTES, eachindex(_END_NOTES))
    for (kind, text) in notes
        kind === :error ? print_err(text * "\n"; io = stderr) : print_warn(text * "\n")
    end
    return nothing
end

"""Name results with 0 bytes at the end of the run. That can be right, so this is not an error."""
function _note_empty_results(names::Vector{String}, total::Integer, free::Dict{String, Int})
    isempty(names) && return nothing
    sort!(names)
    shown = join(names[1:min(end, 10)], ", ")
    length(names) > 10 && (shown *= ", and $(length(names) - 10) more")
    space = join(("$(kib ÷ 1024) MiB on $(name)" for (name, kib) in sort!(collect(free))), ", ")
    push!(
        _END_NOTES,
        (
            :warn,
            "$(length(names)) of $(total) result file(s) are empty (0 bytes): $(shown)\n" *
                "A result that did not fit on the disk is empty too, without an error from Julia." *
                (isempty(space) ? "" : " Free when the script ended: $(space).") *
                " Check these files if they should not be empty.",
        ),
    )
    return nothing
end
