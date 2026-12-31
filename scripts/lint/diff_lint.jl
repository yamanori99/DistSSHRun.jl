# Docs checks and the removed-names check. JuliaSyntax comes from `.github/runic`
# (a direct dependency). Do not Pkg.add.
#
#   ./scripts/lint/run.sh <docs-static|doc-touch|removed-names [downstream dir]>
#
# docs-static: links to files in this repository, workflow names, and @docs blocks.
# doc-touch: prints `yes` when the branch touches docs/ or a docstring line.
# removed-names: a name on a `Removed:` line of a new changelog fragment is gone.

using JuliaSyntax
import JuliaSyntax: byte_range, numchildren

const SYNTAX_VERSION = v"1.13.0"

function die(msg)
    println(stderr, "lint: ", msg)
    return exit(1)
end

function repo_root()
    root = dirname(dirname(@__DIR__))
    isfile(joinpath(root, "Project.toml")) || die("repo root not found from $(@__FILE__)")
    return root
end

function line_of(src::AbstractString, byte::Int)
    n = 1
    last = min(byte - 1, ncodeunits(src))
    for i in 1:last
        codeunit(src, i) == UInt8('\n') && (n += 1)
    end
    return n
end

function parse_tree(src::AbstractString)
    return parseall(SyntaxNode, src; version = SYNTAX_VERSION, ignore_warnings = true)
end

struct Hunk
    oldstart::Int
    oldlen::Int
    newstart::Int
    newlen::Int
    deleted::Vector{String}
end

added_lines(h::Hunk) = h.newlen == 0 ? Set{Int}() : Set(h.newstart:(h.newstart + h.newlen - 1))

function added_lines(hunks::Vector{Hunk})
    out = Set{Int}()
    for h in hunks
        union!(out, added_lines(h))
    end
    return out
end

function register_diff_header!(files::Dict{String, Vector{Hunk}}, line::AbstractString, path::AbstractString)
    m = match(r"^diff --git a/(.+) b/\1$", line)
    if m !== nothing
        c1 = m.captures[1]
        c1 === nothing && return path
        p = String(c1)
        get!(files, p, Hunk[])
        return p
    end
    m2 = match(r"^diff --git a/(\S+) b/(\S+)$", line)
    m2 === nothing && return path
    c1, c2 = m2.captures[1], m2.captures[2]
    (c1 === nothing || c2 === nothing) && return path
    get!(files, String(c1), Hunk[])
    p = String(c2)
    get!(files, p, Hunk[])
    return p
end

function parse_diff(diff::AbstractString)
    files = Dict{String, Vector{Hunk}}()
    path = ""
    cur = nothing
    for line in eachsplit(diff, '\n')
        if startswith(line, "diff --git ")
            cur = nothing
            path = register_diff_header!(files, line, path)
            continue
        elseif startswith(line, "rename from ")
            get!(files, String(line[13:end]), Hunk[])
        elseif startswith(line, "rename to ")
            path = String(line[11:end])
            get!(files, path, Hunk[])
        elseif startswith(line, "--- a/")
            path = line[7:end]
        elseif startswith(line, "+++ b/")
            path = line[7:end]
            get!(files, path, Hunk[])
        elseif startswith(line, "+++ /dev/null")
            get!(files, path, Hunk[])
        elseif startswith(line, "@@ ")
            m = match(r"-(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))?", line)
            m === nothing && continue
            oldstart = Base.parse(Int, m.captures[1])
            oldlen = m.captures[2] === nothing ? 1 : Base.parse(Int, m.captures[2])
            newstart = Base.parse(Int, m.captures[3])
            newlen = m.captures[4] === nothing ? 1 : Base.parse(Int, m.captures[4])
            cur = Hunk(oldstart, oldlen, newstart, newlen, String[])
            push!(get!(files, path, Hunk[]), cur)
        elseif startswith(line, "-") && !startswith(line, "---") && cur !== nothing
            push!(cur.deleted, line[2:end])
        end
    end
    return files
end

function git_diff(root::AbstractString)
    return read(`git -C $root diff -U0 --no-color origin/main...HEAD`, String)
end

function read_head(root::AbstractString, path::AbstractString)
    full = joinpath(root, path)
    return isfile(full) ? read(full, String) : ""
end

function line_span(start::Int, len::Int)
    return len == 0 ? Set{Int}() : Set(start:(start + len - 1))
end

function doc_line_ranges(src::AbstractString)
    ranges = UnitRange{Int}[]
    isempty(src) && return ranges
    tree = parse_tree(src)
    function walk(node)
        if kind(node) == K"doc"
            for i in 1:numchildren(node)
                child = node[i]
                kind(child) == K"string" || continue
                r = byte_range(child)
                push!(ranges, line_of(src, Int(first(r))):line_of(src, Int(last(r))))
            end
        end
        for i in 1:numchildren(node)
            walk(node[i])
        end
        return
    end
    walk(tree)
    return ranges
end

function lines_hit_doc(src::AbstractString, lines)
    isempty(lines) && return false
    ranges = doc_line_ranges(src)
    return any(line -> any(r -> line in r, ranges), lines)
end

function merge_base_ref(root::AbstractString)
    try
        return strip(read(`git -C $root merge-base origin/main HEAD`, String))
    catch
        return "origin/main"
    end
end

function show_file(root::AbstractString, path::AbstractString; ref::Union{Nothing, AbstractString} = nothing)
    ref = ref === nothing ? merge_base_ref(root) : String(ref)
    try
        return read(`git -C $root show $(ref):$path`, String)
    catch
        return ""
    end
end

function doc_touch_files(files::Dict{String, Vector{Hunk}}, read_new, read_old)
    for path in keys(files)
        startswith(path, "docs/") && return true
    end
    for (path, hunks) in files
        endswith(path, ".jl") || continue
        new_lines = Set{Int}()
        old_lines = Set{Int}()
        for h in hunks
            union!(new_lines, line_span(h.newstart, h.newlen))
            union!(old_lines, line_span(h.oldstart, h.oldlen))
        end
        if lines_hit_doc(read_new(path), new_lines) || lines_hit_doc(read_old(path), old_lines)
            return true
        end
    end
    return false
end

function doc_touch(root::AbstractString)
    base = merge_base_ref(root)
    return doc_touch_files(
        parse_diff(git_diff(root)),
        path -> read_head(root, path),
        path -> show_file(root, path; ref = base),
    )
end

function percent_decode(s::AbstractString)
    bytes = UInt8[]
    i = 1
    while i <= ncodeunits(s)
        if codeunit(s, i) == UInt8('%') && i + 2 <= ncodeunits(s)
            h1, h2 = s[i + 1], s[i + 2]
            if isxdigit(h1) && isxdigit(h2)
                push!(bytes, Base.parse(UInt8, string(h1, h2), base = 16))
                i += 3
                continue
            end
        end
        push!(bytes, codeunit(s, i))
        i += 1
    end
    return String(bytes)
end

function link_target(raw::AbstractString)
    t = strip(raw)
    if startswith(t, "<") && endswith(t, ">")
        t = t[2:(end - 1)]
    end
    m = match(r"^(\S+)(?:\s+[\"'].+[\"'])?\s*$", t)
    t = m === nothing ? t : m.captures[1]
    t = first(split(t, '#'; limit = 2))
    t = first(split(t, '?'; limit = 2))
    return strip(t)
end

function local_link_miss(root::AbstractString, file::AbstractString, target::AbstractString)
    t = link_target(target)
    isempty(t) && return nothing
    startswith(t, "@") && return nothing
    if occursin("://", t)
        m = match(r"^https?://github\.com/yamanori99/DistSSHRun\.jl/(blob|tree)/main/(.+)$", t)
        m === nothing && return nothing
        path = percent_decode(m.captures[2])
        full = joinpath(root, path)
        kind = m.captures[1]
        ok = kind == "blob" ? isfile(full) : (isdir(full) || isfile(full))
        return ok ? nothing : path
    end
    startswith(t, "mailto:") && return nothing
    full = startswith(t, "/") ? joinpath(root, t[2:end]) : normpath(joinpath(root, dirname(file), t))
    return (isfile(full) || isdir(full)) ? nothing : t
end

function docs_static(root::AbstractString)
    n = 0
    for file in readlines(`git -C $root ls-files '*.md'`)
        src = read(joinpath(root, file), String)
        if file != "docs/src/api.md" && startswith(file, "docs/")
            for (i, line) in enumerate(eachsplit(src, '\n'))
                if occursin(r"```@docs|```@autodocs", line)
                    println(stderr, "docs: $(file):$(i): @docs block outside docs/src/api.md")
                    n += 1
                end
            end
        end
        for m in eachmatch(r"(?:\.github/workflows/|actions/workflows/)([A-Za-z0-9_.-]+\.yml)", src)
            name = m.captures[1]
            isfile(joinpath(root, ".github", "workflows", name)) && continue
            println(stderr, "docs: $(file): missing workflow $(name)")
            n += 1
        end
        lines = split(src, '\n'; keepempty = true)
        for (i, line) in enumerate(lines)
            for m in eachmatch(r"\]\(([^)]*)\)", line)
                miss = local_link_miss(root, file, m.captures[1])
                miss === nothing && continue
                println(stderr, "docs: $(file):$(i): missing path $(miss)")
                n += 1
            end
            m = match(r"^\[[^\]]+\]:\s+(\S+)", line)
            m === nothing && continue
            miss = local_link_miss(root, file, m.captures[1])
            miss === nothing && continue
            println(stderr, "docs: $(file):$(i): missing path $(miss)")
            n += 1
        end
    end
    return n
end

function markdown_removed_names(src::AbstractString)
    names = String[]
    for line in eachsplit(src, '\n'; keepempty = false)
        m = match(r"^Removed:\s*(.*)$", strip(line))
        m === nothing && continue
        for mm in eachmatch(r"`([^`]+)`", m.captures[1])
            tok = mm.captures[1]
            occursin(r"^[A-Za-z_][A-Za-z0-9_!]*$", tok) || continue
            push!(names, tok)
        end
    end
    return unique(names)
end

function grep_token(root, tok, dirs)
    hits = String[]
    pat = "(^|[^A-Za-z0-9_])" * replace(tok, r"([\\^$.|?*+()\[\]{}])" => s"\\\1") * raw"(!)?([^A-Za-z0-9_]|$)"
    for dir in dirs
        cmd = Cmd(`git -C $root grep -n -E -- $pat -- $dir`; ignorestatus = true)
        out = IOBuffer()
        err = IOBuffer()
        proc = run(pipeline(cmd; stdout = out, stderr = err); wait = true)
        if proc.exitcode == 2
            msg = strip(String(take!(err)))
            error("git grep failed for $(tok) in $(dir): $(msg)")
        end
        proc.exitcode == 1 && continue
        for line in eachsplit(String(take!(out)), '\n'; keepempty = false)
            push!(hits, line)
        end
    end
    return hits
end

function lint_removed_names(root::AbstractString, extra_root::AbstractString = "")
    n = 0
    diff = read(`git -C $root diff -U0 --no-color origin/main...HEAD -- changelog.d`, String)
    files = parse_diff(diff)
    names = String[]
    for (path, hunks) in files
        full = joinpath(root, path)
        isfile(full) || continue
        src = read(full, String)
        added = added_lines(hunks)
        lines = split(src, '\n'; keepempty = true)
        buf = IOBuffer()
        for i in sort!(collect(added))
            1 <= i <= length(lines) && println(buf, lines[i])
        end
        append!(names, markdown_removed_names(String(take!(buf))))
    end
    names = unique(names)
    for tok in names
        for hit in grep_token(root, tok, ("README.md", "README.ja.md", "docs", "src"))
            println(stderr, "lint: removed name $(tok) still in $(hit)")
            n += 1
        end
        if !isempty(extra_root)
            for hit in grep_token(extra_root, tok, ("src", "test", "README.md", "README.ja.md", "docs"))
                println(stderr, "lint: removed name $(tok) still in downstream $(hit)")
                n += 1
            end
        end
    end
    return n
end

function main(args)
    mode = isempty(args) ? "" : args[1]
    root = repo_root()
    if mode == "removed-names" && length(args) <= 2
        extra = length(args) == 2 ? args[2] : ""
        lint_removed_names(root, extra) == 0 || exit(1)
    elseif mode == "doc-touch" && length(args) == 1
        println(doc_touch(root) ? "yes" : "no")
    elseif mode == "docs-static" && length(args) == 1
        docs_static(root) == 0 || exit(1)
    else
        die("usage: diff_lint.jl <docs-static|doc-touch|removed-names [downstream dir]>")
    end
    return 0
end

if abspath(PROGRAM_FILE) == @__FILE__
    main(ARGS)
end
