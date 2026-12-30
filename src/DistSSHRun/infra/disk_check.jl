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
Why results cannot be written to `dir` on `host` (`nothing`: this machine), or `nothing`.
Also the free KiB there when it holds an empty result.
"""
function _write_problem(
        host::Union{Nothing, String},
        dir::AbstractString;
        at_end::Bool,
    )::Tuple{Union{Nothing, String}, Union{Nothing, Int}}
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
        code, answer, why = _remote_shell_status_parts(
            host, _write_check_sh(_remote_shell_path_word(dir); at_end = at_end),
        )
    end
    free = startswith(answer, "free ") ? tryparse(Int, strip(chopprefix(answer, "free "))) : nothing
    code == 0 && return nothing, free
    reason = _write_check_reason(why)
    return (code == 3 ? reason : "could not check: $(reason) (exit $(code))"), free
end

"""
`host => reason` for each place that takes no test file. `nothing` is this machine.
`free` gets the free KiB of each place with an empty result.
"""
function _write_problems(
        places::AbstractVector{<:Tuple{Union{Nothing, String}, String}};
        at_end::Bool,
        free::Dict{String, Int} = Dict{String, Int}(),
    )::Vector{Pair{String, String}}
    found = asyncmap(p -> _write_problem(p...; at_end = at_end), places)
    problems = Pair{String, String}[]
    for ((host, dir), (why, kib)) in zip(places, found)
        name = something(host, "this machine")
        kib === nothing || (free[name] = min(kib, get(free, name, kib)))
        why === nothing || push!(problems, "$(name):$(dir)" => why)
    end
    return problems
end

function _write_problem_error(problems::Vector{Pair{String, String}}; at_end::Bool, copied::Bool = true)::String
    where_line = "where: " * join(("$(place) ($(why))" for (place, why) in problems), "; ")
    return join(
        at_end ? [
                "what: results of this run may be missing or cut off",
                where_line,
                "why: when the script ended, there was no space for them. Julia does not report a full disk to the script",
                "fix: " * (copied ? "what was there is copied. " : "") * "Free space there and run again",
            ] : [
                "what: results cannot be written, so the script did not start",
                where_line,
                "why: a test file could not be written there",
                "fix: free space there or make the directory writable, then run again",
            ],
        "\n",
    )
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
