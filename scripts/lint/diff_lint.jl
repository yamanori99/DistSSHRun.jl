# Diff lints. JuliaSyntax comes from `.github/runic` (a direct dependency).
# Do not Pkg.add, and do not load a copy from the running process.
#
#   julia --project=.github/runic --startup-file=no scripts/lint/diff_lint.jl <mode>
#   modes: all, safety, other, one lint mode, doc-touch, docs-static, removed-names, self-test

using Dates
using Distributed
using JuliaSyntax
using TOML
import Pkg
import JuliaSyntax: byte_range, numchildren, sourcetext, untokenize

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

function doc_covers(src::AbstractString)
    ranges = UnitRange{Int}[]
    tree = parse_tree(src)
    function walk(node)
        if kind(node) == K"doc"
            for i in 1:numchildren(node)
                child = node[i]
                kind(child) == K"string" || continue
                r = byte_range(child)
                push!(ranges, Int(first(r)):Int(last(r)))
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

function in_doc(ranges, b::Int)
    return any(r -> b in r, ranges)
end

function comment_tokens(src::AbstractString)
    docs = doc_covers(src)
    out = Tuple{Int, Int, String}[]
    for tok in tokenize(src)
        kind(tok) == K"Comment" || continue
        r = Int(first(tok.range)):Int(last(tok.range))
        isempty(r) && continue
        in_doc(docs, first(r)) && continue
        push!(out, (line_of(src, first(r)), line_of(src, last(r)), untokenize(tok, src)))
    end
    return out
end

function comment_body(text::AbstractString)
    s = strip(text)
    if startswith(s, "#=")
        s = chop(s; head = 2, tail = endswith(s, "=#") ? 2 : 0)
    elseif startswith(s, "#")
        s = chop(s; head = 1, tail = 0)
    end
    return strip(s)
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

function git_rev_parse(root::AbstractString, ref::AbstractString)
    obj = string(strip(ref), "^{commit}")
    return success(
        pipeline(
            `git -C $root rev-parse --verify -q $obj`;
            stdout = devnull,
            stderr = devnull,
        ),
    )
end

function resolve_git_diff_range!(root::AbstractString, range::AbstractString)
    range = strip(range)
    if isempty(range)
        return "origin/main...HEAD"
    end
    if occursin("...", range)
        parts = split(range, "...", limit = 2)
        length(parts) == 2 || throw(
            ErrorException(
                "GATE_DIFF_RANGE=$(repr(range)): expected exactly one \"...\" between base and head; " *
                    "unset GATE_DIFF_RANGE for default origin/main...HEAD, or fix the range",
            ),
        )
        base = strip(parts[1])
        head = strip(parts[2])
        !git_rev_parse(root, base) && throw(
            ErrorException(
                "GATE_DIFF_RANGE=$(repr(range)): base ref $(repr(base)) does not resolve under $(root); " *
                    "unset GATE_DIFF_RANGE for default origin/main...HEAD, or fix the base ref",
            ),
        )
        !git_rev_parse(root, head) && throw(
            ErrorException(
                "GATE_DIFF_RANGE=$(repr(range)): head ref $(repr(head)) does not resolve under $(root); " *
                    "unset GATE_DIFF_RANGE for default origin/main...HEAD, or fix the head ref",
            ),
        )
        return range
    end
    git_rev_parse(root, range) || throw(
        ErrorException(
            "GATE_DIFF_RANGE=$(repr(range)): ref does not resolve under $(root); " *
                "unset GATE_DIFF_RANGE for default origin/main...HEAD, or fix the ref",
        ),
    )
    return range
end

function resolve_git_diff_range(root::AbstractString, range::AbstractString)
    try
        return resolve_git_diff_range!(root, range)
    catch e
        if e isa ErrorException
            die(e.msg)
        end
        rethrow()
    end
end

function git_diff(root::AbstractString)
    raw = strip(get(ENV, "GATE_DIFF_RANGE", ""))
    range = resolve_git_diff_range(root, raw)
    return read(`git -C $root diff -U0 --no-color $range`, String)
end

# Reader for the side of `git_diff` that its new line numbers belong to. For
# `base...head` that is `head`, not the checkout: CI checks out the merge of a
# pull request, where the same line can be older code. Any other range is a diff
# against the work tree. A path that is not in that tree reads as "".
function diff_source(root::AbstractString)
    range = resolve_git_diff_range(root, strip(get(ENV, "GATE_DIFF_RANGE", "")))
    if !occursin("...", range)
        return path -> isfile(joinpath(root, path)) ? read(joinpath(root, path), String) : ""
    end
    head = strip(split(range, "..."; limit = 2)[2])
    return path -> begin
        listed = read(`git -C $root ls-tree --full-tree --name-only $head -- $path`, String)
        isempty(listed) && return ""
        return read(`git -C $root show $(head):$path`, String)
    end
end

function skipped_path(path::AbstractString)
    return startswith(path, "scripts/lint/")
end

function ssh_builder_path(path::AbstractString)::Bool
    return replace(String(path), '\\' => '/') == "lib/DistSSHBase/src/ssh/ssh.jl"
end

function ssh_scan_path(path::AbstractString)::Bool
    p = replace(String(path), '\\' => '/')
    endswith(p, ".jl") || return false
    ssh_builder_path(p) && return false
    occursin("/messages/", p) && return false
    occursin("/DistSSHBase/src/hosts/hosts.jl", p) && return false
    occursin("/core/setup/hosts.jl", p) && return false
    startswith(p, "src/") && return true
    return occursin(r"^lib/[^/]+/src/", p)
end

function ssh_argv_hit(line::AbstractString)
    occursin(r"(?i)batchmode", line) && return "BatchMode"
    occursin(r"\[\s*\"ssh\"", line) || return nothing
    occursin("_ssh_cmd", line) && return nothing
    occursin("_host_tool_cmd", line) && return nothing
    occursin("_host_tool_exe", line) && return nothing
    return "raw ssh argv"
end

const SSH_BUILDER_CALLEES = ("_ssh_cmd", "_host_tool_cmd", "_host_tool_exe")

function callee_leaf_name(head)
    if kind(head) == K"."
        numchildren(head) >= 2 || return nothing
        right = head[2]
        kind(right) == K"." && return callee_leaf_name(right)
        return sourcetext(right)
    end
    return sourcetext(head)
end

function ssh_builder_call(node)
    kind(node) == K"call" || return false
    name = callee_leaf_name(node[1])
    name === nothing && return false
    return name in SSH_BUILDER_CALLEES
end

function raw_ssh_argv_node(node)
    k = kind(node)
    if k == K"vect"
        numchildren(node) >= 1 || return false
        return sourcetext(node[1]) == "\"ssh\""
    elseif k == K"ref"
        numchildren(node) >= 2 || return false
        return sourcetext(node[2]) == "\"ssh\""
    end
    return false
end

function node_touches_added(src, node, added)
    isempty(added) && return false
    r = byte_range(node)
    a = line_of(src, Int(first(r)))
    b = line_of(src, Int(last(r)))
    for line in a:b
        line in added && return true
    end
    return false
end

function lint_ssh_argv(root, files, src_for_path)
    n = 0
    for (path, hunks) in files
        ssh_scan_path(path) || continue
        added = added_lines(hunks)
        isempty(added) && continue
        src = src_for_path(path)
        lines = split(src, '\n'; keepempty = true)
        for i in sort!(collect(added))
            1 <= i <= length(lines) || continue
            ssh_argv_hit(lines[i]) == "BatchMode" || continue
            println(stderr, "lint: $(path):$(i): BatchMode")
            n += 1
        end
        tree = parse_tree(src)
        function walk(node, in_builder)
            if in_builder
                for i in 1:numchildren(node)
                    walk(node[i], true)
                end
                return
            end
            if kind(node) == K"call" && ssh_builder_call(node)
                for i in 1:numchildren(node)
                    walk(node[i], true)
                end
                return
            end
            if raw_ssh_argv_node(node) && node_touches_added(src, node, added)
                a = line_of(src, Int(first(byte_range(node))))
                println(stderr, "lint: $(path):$(a): raw ssh argv")
                n += 1
            end
            for i in 1:numchildren(node)
                walk(node[i], false)
            end
            return
        end
        walk(tree, false)
    end
    return n
end

const DRIVE_HOOK_ACCESSORS = (
    "_drive_hook_binding", "_call_drive_script_hook", "_call_drive_script_hook_on_workers",
)

function drive_hooks_scan_path(path::AbstractString)::Bool
    p = replace(String(path), '\\' => '/')
    endswith(p, ".jl") || return false
    return startswith(p, "src/DistSSHRun/core/drive/") || startswith(p, "src/DistSSHRun/drive/")
end

function defined_function_name(node)
    k = kind(node)
    (k == K"function" || k == K"=") || return nothing
    numchildren(node) >= 1 || return nothing
    sig = node[1]
    while (kind(sig) == K"where" || kind(sig) == K"::") && numchildren(sig) >= 1
        sig = sig[1]
    end
    kind(sig) == K"call" || return nothing
    return callee_leaf_name(sig[1])
end

function main_access_node(node)
    k = kind(node)
    if k == K"."
        numchildren(node) >= 2 || return false
        return sourcetext(node[1]) == "Main"
    elseif k == K"call"
        numchildren(node) >= 3 || return false
        callee_leaf_name(node[1]) in ("isdefined", "getfield") || return false
        return sourcetext(node[2]) == "Main"
    end
    return false
end

function lint_drive_hooks(root, files, src_for_path)
    n = 0
    for (path, hunks) in files
        drive_hooks_scan_path(path) || continue
        added = added_lines(hunks)
        isempty(added) && continue
        src = src_for_path(path)
        function walk(node)
            defined_function_name(node) in DRIVE_HOOK_ACCESSORS && return
            if main_access_node(node) && node_touches_added(src, node, added)
                a = line_of(src, Int(first(byte_range(node))))
                println(stderr, "lint: $(path):$(a): driver hook read from Main; use _drive_script_hooks")
                n += 1
                return
            end
            for i in 1:numchildren(node)
                walk(node[i])
            end
            return
        end
        walk(parse_tree(src))
    end
    return n
end

function workflow_job_title(lines, i::Int)
    j = i
    while j >= 1
        m = match(r"^    name:\s*(.+)\s*$", lines[j])
        m === nothing && (j -= 1; continue)
        return strip(m.captures[1], ['"', '\''])
    end
    return nothing
end

function aqua_run_hit(title, line::AbstractString)
    startswith(String(title), "Aqua (") || return nothing
    occursin(r"^\s+run:", line) || return nothing
    occursin("aqua-check.sh", line) && return nothing
    return "Aqua job run is not aqua-check.sh"
end

function lint_aqua_run(files, src_for_path)
    n = 0
    for (path, hunks) in files
        startswith(path, ".github/workflows/") && endswith(path, ".yml") || continue
        added = added_lines(hunks)
        isempty(added) && continue
        lines = split(src_for_path(path), '\n'; keepempty = true)
        for i in sort!(collect(added))
            1 <= i <= length(lines) || continue
            title = workflow_job_title(lines, i)
            title === nothing && continue
            hit = aqua_run_hit(title, lines[i])
            hit === nothing && continue
            println(stderr, "lint: $(path):$(i): $(hit)")
            n += 1
        end
    end
    return n
end

function public_names_in(src::AbstractString)
    names = Set{String}()
    toks = tokenize(src)
    i = 1
    while i <= length(toks)
        if kind(toks[i]) == K"public"
            i += 1
            after_comma = false
            while i <= length(toks)
                k = kind(toks[i])
                if k == K"Identifier"
                    push!(names, untokenize(toks[i], src))
                    after_comma = false
                elseif k == K","
                    after_comma = true
                elseif k == K"NewlineWs"
                    after_comma || break
                elseif k in (K"Whitespace", K"Comment")
                else
                    break
                end
                i += 1
            end
        else
            i += 1
        end
    end
    return names
end

function export_names_in(src::AbstractString)
    names = Set{String}()
    toks = tokenize(src)
    i = 1
    while i <= length(toks)
        if kind(toks[i]) == K"export"
            i += 1
            after_comma = false
            while i <= length(toks)
                k = kind(toks[i])
                if k == K"Identifier"
                    push!(names, untokenize(toks[i], src))
                    after_comma = false
                elseif k == K":"
                    after_comma = false
                elseif k == K","
                    after_comma = true
                elseif k == K"@"
                    i += 1
                    while i <= length(toks)
                        k2 = kind(toks[i])
                        k2 in (K"Identifier", K".", K"Whitespace") || break
                        i += 1
                    end
                    after_comma = false
                elseif k == K"macrocall"
                    i += 1
                    while i <= length(toks)
                        k2 = kind(toks[i])
                        k2 in (K",", K"NewlineWs") && break
                        k2 in (K"Whitespace", K"Comment") || (i += 1; continue)
                        i += 1
                    end
                    after_comma = false
                elseif k == K"NewlineWs"
                    after_comma || break
                elseif k in (K"Whitespace", K"Comment")
                else
                    break
                end
                i += 1
            end
        else
            i += 1
        end
    end
    return names
end

function module_private_names_in(src::AbstractString)
    names = Set{String}()
    for m in eachmatch(r"(?:^|\n)\s*(?:function|const|macro)\s+(_[A-Za-z0-9_]+)", src)
        push!(names, String(m.captures[1]))
    end
    for m in eachmatch(r"(?:^|\n)\s*mutable\s+struct\s+(_[A-Za-z0-9_]+)", src)
        push!(names, String(m.captures[1]))
    end
    return names
end

function has_version(node)
    stack = [node]
    while !isempty(stack)
        n = pop!(stack)
        if kind(n) == K"Identifier" && sourcetext(n) == "VERSION"
            return true
        end
        for i in 1:numchildren(n)
            push!(stack, n[i])
        end
    end
    return false
end

function macro_reason_string(node)
    numchildren(node) < 2 && return false
    arg = node[2]
    return kind(arg) in (K"string", K"String")
end

function node_touches_added(src, node, added)
    isempty(added) && return false
    r = byte_range(node)
    a = line_of(src, Int(first(r)))
    b = line_of(src, Int(last(r)))
    for line in a:b
        line in added && return true
    end
    return false
end

function truthy_skip_kw(val)
    val === nothing && return false
    kind(val) == K"Bool" && sourcetext(val) == "true" && return true
    has_version(val) && return true
    return false
end

function keyword_name(node)
    # `name=expr` is a `=` node whose first child is the name.
    kind(node) == K"=" || return nothing
    numchildren(node) < 1 && return nothing
    child = node[1]
    kind(child) == K"Identifier" || return nothing
    return sourcetext(child)
end

function keyword_value(node)
    numchildren(node) < 2 && return nothing
    return node[2]
end

function issue_numbers(text::AbstractString)
    return [Base.parse(Int, m.captures[1]) for m in eachmatch(r"#(\d+)", text)]
end

function comments_on(src, a, b)
    return [text for (la, lb, text) in comment_tokens(src) if !(lb < a || la > b)]
end

const issue_lookup = Ref(true)

function issue_check_active()
    issue_lookup[] || return false
    return get(ENV, "GITHUB_ACTIONS", "") == "true" ||
        get(ENV, "GATE_ISSUE_CHECK", "") == "1"
end

function issue_is_open(n::Int)
    issue_check_active() || return true
    repo = get(ENV, "GITHUB_REPOSITORY", "")
    isempty(repo) && die("GITHUB_REPOSITORY is unset")
    token = get(ENV, "GH_TOKEN", get(ENV, "GITHUB_TOKEN", ""))
    out = try
        if isempty(token)
            read(`gh api repos/$(repo)/issues/$(n) --jq .state`, String)
        else
            withenv("GH_TOKEN" => token, "GITHUB_TOKEN" => token) do
                read(`gh api repos/$(repo)/issues/$(n) --jq .state`, String)
            end
        end
    catch
        die("could not read issue #$(n) state")
    end
    return strip(out) == "open"
end

function require_open_issues(src, a, b, path)
    nerr = 0
    for text in comments_on(src, a, b)
        for n in issue_numbers(text)
            if !issue_is_open(n)
                println(stderr, "lint: $(path):$(a): #$(n) is missing or closed")
                nerr += 1
            end
        end
    end
    return nerr
end

function test_macro_name(node)
    numchildren(node) < 1 && return nothing
    head = node[1]
    if kind(head) == K"."
        numchildren(head) >= 2 || return nothing
        return sourcetext(head[2])
    end
    return sourcetext(head)
end

function macro_touches_added(src, node, added)
    isempty(added) && return false
    r = byte_range(node)
    a = line_of(src, Int(first(r)))
    b = line_of(src, Int(last(r)))
    for line in a:b
        line in added && return true
    end
    return false
end

function check_skip_macro(node, src, path)
    numchildren(node) < 1 && return 0
    name = test_macro_name(node)
    name === nothing && return 0
    name in ("test", "test_skip", "test_broken") || return 0
    r = byte_range(node)
    a = line_of(src, Int(first(r)))
    b = line_of(src, Int(last(r)))
    notes = join(comments_on(src, a, b), "\n")
    nums = issue_numbers(notes)
    nerr = 0
    for i in 2:numchildren(node)
        kw = keyword_name(node[i])
        kw == "context" || continue
        println(stderr, "lint: $(path):$(a): do not name a reason field context")
        nerr += 1
    end
    # In `@test`, `VERSION` gates the test only inside `skip=` or `broken=`.
    versioned = name != "test" && has_version(node)
    broken = name == "test_broken"
    skip = name == "test_skip"
    if name == "test"
        for i in 2:numchildren(node)
            child = node[i]
            if kind(child) == K"call"
                foreach_call_keyword(
                    child, part -> begin
                        kw = keyword_name(part)
                        kw === nothing && return nothing
                        val = keyword_value(part)
                        if kw == "broken" && val !== nothing && kind(val) == K"Bool" && sourcetext(val) == "true"
                            broken = true
                        elseif kw == "broken" && val !== nothing && has_version(val)
                            versioned = true
                        elseif kw == "skip"
                            skip = true
                            val !== nothing && has_version(val) && (versioned = true)
                        end
                        return nothing
                    end
                )
            else
                kw = keyword_name(child)
                kw === nothing && continue
                val = keyword_value(child)
                if kw == "broken" && val !== nothing && kind(val) == K"Bool" && sourcetext(val) == "true"
                    broken = true
                elseif kw == "broken" && val !== nothing && has_version(val)
                    versioned = true
                elseif kw == "skip"
                    skip = true
                    val !== nothing && has_version(val) && (versioned = true)
                end
            end
        end
    end
    if broken || versioned
        if isempty(nums)
            println(stderr, "lint: $(path):$(a): #N is required")
            nerr += 1
        end
    elseif skip
        if !macro_reason_string(node)
            println(stderr, "lint: $(path):$(a): @test_skip needs a literal reason string in the first argument")
            nerr += 1
        end
    else
        return nerr
    end
    return nerr + require_open_issues(src, a, b, path)
end

function foreach_call_keyword(node, f)
    for i in 2:numchildren(node)
        child = node[i]
        if kind(child) == K"parameters"
            for j in 1:numchildren(child)
                f(child[j])
            end
        else
            f(child)
        end
    end
    return nothing
end

function check_call_test_guard(node, src, path, added)
    node_touches_added(src, node, added) || return 0
    nerr = 0
    broken = false
    skip = false
    versioned = false
    foreach_call_keyword(
        node, part -> begin
            kw = keyword_name(part)
            kw === nothing && return nothing
            val = keyword_value(part)
            if kw == "broken" && val !== nothing && (kind(val) == K"Bool" && sourcetext(val) == "true" || has_version(val))
                broken = true
                versioned = versioned || has_version(val)
            elseif kw == "skip" && truthy_skip_kw(val)
                skip = true
                versioned = versioned || (val !== nothing && has_version(val))
            end
            return nothing
        end
    )
    broken || skip || versioned || return 0
    r = byte_range(node)
    a = line_of(src, Int(first(r)))
    b = line_of(src, Int(last(r)))
    notes = join(comments_on(src, a, b), "\n")
    nums = issue_numbers(notes)
    if broken || versioned
        if isempty(nums)
            println(stderr, "lint: $(path):$(a): broken/skip kwarg guard needs #N")
            nerr += 1
        end
    end
    return nerr + require_open_issues(src, a, b, path)
end

function lint_skips(root, files, src_for_path)
    n = 0
    for (path, hunks) in files
        endswith(path, ".jl") || continue
        skipped_path(path) && continue
        added = added_lines(hunks)
        isempty(added) && continue
        src = src_for_path(path)
        tree = parse_tree(src)
        function walk(node)
            k = kind(node)
            if k == K"macrocall" && macro_touches_added(src, node, added)
                n += check_skip_macro(node, src, path)
            elseif k == K"call" && node_touches_added(src, node, added)
                n += check_call_test_guard(node, src, path, added)
            end
            for i in 1:numchildren(node)
                walk(node[i])
            end
            return
        end
        walk(tree)
    end
    if !isempty(root)
        n += report_hits(collect_loop_skip(root, files, src_for_path; whole = false))
    end
    return n
end

function self_test()
    issue_lookup[] = false
    try
        return self_test_body()
    finally
        issue_lookup[] = true
    end
end

function self_test_body()
    withenv(
        "GITHUB_ACTIONS" => "true",
        "GITHUB_REPOSITORY" => "nobody/no-such-distssh-repo",
        "GH_TOKEN" => "invalid",
        "GITHUB_TOKEN" => "invalid",
    ) do
        issue_is_open(1) || die("self-test: issue lookup ran")
    end
    return self_test_body_inner()
end

function self_test_body_inner()
    return withenv("GATE_DIFF_RANGE" => "", "GATE_DIFF_BASE" => "", "GATE_DIFF_HEAD" => "") do
        self_test_body_main()
    end
end

function self_test_body_main()
    src = """
    # fine for now
    s = \"# fine for now\"
    `# workaround`
    #= delve =#
    \"\"\"
    a docstring # crucial
    \"\"\"
    f
    @test_skip \"git not in PATH\"
    @test_broken \"needs a number\"
    @test g() skip=(VERSION < v\"1.14\")
    function helper()
        @test_broken \"inside helper\"
    end
    """
    comments = comment_tokens(src)
    texts = [t for (_, _, t) in comments]
    any(occursin("fine for now", t) && !occursin("\"", t) for t in texts) || die("self-test: line comment missing")
    any(occursin("workaround", t) for t in texts) && die("self-test: cmdstring was a comment")
    any(occursin("crucial", t) for t in texts) && die("self-test: docstring was a comment")
    tree = parse_tree(src)
    found = String[]
    function walk(node, inside)
        if kind(node) == K"macrocall" && !inside && numchildren(node) >= 1
            push!(found, sourcetext(node[1]))
        end
        next = inside || kind(node) == K"function"
        for i in 1:numchildren(node)
            walk(node[i], next)
        end
        return
    end
    walk(tree, false)
    "test_broken" in found || die("self-test: broken not seen")
    count(==("test_broken"), found) == 1 || die("self-test: helper was counted")
    names = public_names_in("public a, b # note\npublic c\n")
    names == Set(["a", "b", "c"]) || die("self-test: public names $(names)")
    public_names_in("public api\ninternal = 1\n") == Set(["api"]) ||
        die("self-test: public statement boundary")
    skip_src = """
    @test_skip \"git not in PATH\"
    @test_skip f(\"x\")
    @test_broken \"needs a number\"
    @test g() skip=(VERSION < v\"1.14\")
    @test h() skip=true
    Test.@test j() skip=true
    @test i() broken=true #1
    function helper()
        @test_broken \"inside helper\"
    end
    """
    for qsrc in (
            "Test.@test_skip \"git not in PATH\"\n",
            "Main.Test.@test_skip \"git not in PATH\"\n",
            "@Test.test_skip \"git not in PATH\"\n",
        )
        test_macro_name(parse_tree(qsrc)[1]) == "test_skip" ||
            die("self-test: qualified macro name $(qsrc)")
    end
    tree2 = parse_tree(skip_src)
    errs = Ref(0)
    function walk2(node)
        if kind(node) == K"macrocall"
            errs[] += check_skip_macro(node, skip_src, "t.jl")
        elseif kind(node) == K"call"
            errs[] += check_call_test_guard(node, skip_src, "t.jl", Set(1:200))
        end
        for i in 1:numchildren(node)
            walk2(node[i])
        end
        return
    end
    walk2(tree2)
    errs[] == 6 || die("self-test: skip errors $(errs[])")
    version_src = """
    @test v == VERSION
    @test f() broken=(VERSION < v\"1.14\")
    @test_skip VERSION < v\"1.14\"
    """
    version_errs = Ref(0)
    function walk_version(node)
        kind(node) == K"macrocall" && (version_errs[] += check_skip_macro(node, version_src, "t.jl"))
        for i in 1:numchildren(node)
            walk_version(node[i])
        end
        return
    end
    walk_version(parse_tree(version_src))
    version_errs[] == 2 || die("self-test: VERSION outside skip or broken $(version_errs[])")
    ml = """
    @test long() begin
        1
    end skip=true
    """
    h = Hunk(1, 2, 3, 1, String[])
    lint_skips("", Dict("t.jl" => [h]), path -> path == "t.jl" ? ml : "") == 1 ||
        die("self-test: multiline skip on added tail line")
    ml_untouched = ml * "x = 1\n"
    h_after = Hunk(4, 0, 4, 1, String[])
    lint_skips("", Dict("t.jl" => [h_after]), path -> path == "t.jl" ? ml_untouched : "") == 0 ||
        die("self-test: untouched multiline skip flagged")
    docsrc = "\"\"\"\ndoc\n\"\"\"\nf() = 1\n"
    ranges = doc_line_ranges(docsrc)
    length(ranges) == 1 && 1 in ranges[1] && 3 in ranges[1] && !(4 in ranges[1]) || die("self-test: doc lines $(ranges)")
    patch_pin = stdlib_compat_errors(
        Dict("compat" => Dict("julia" => "1.13", "OpenSSL_jll" => "3.5.8"), "deps" => Dict("OpenSSL_jll" => "458c3c95-2e84-50aa-8efc-19380b2a3a95")),
        Dict("OpenSSL_jll" => v"3.5.8"),
    )
    any(occursin("OpenSSL_jll", e) && occursin("patch", e) for e in patch_pin) || die("self-test: stdlib patch pin $(patch_pin)")
    isempty(
        stdlib_compat_errors(
            Dict("compat" => Dict("julia" => "1.13", "OpenSSL_jll" => "3.5"), "deps" => Dict("OpenSSL_jll" => "458c3c95-2e84-50aa-8efc-19380b2a3a95")),
            Dict("OpenSSL_jll" => v"3.5.8"),
        ),
    ) || die("self-test: stdlib two-component")
    percent_decode("a%20b") == "a b" || die("self-test: percent decode")
    for (_, _, text) in comment_tokens("# Use café\n")
    end
    link_target("guide.md \"Read the guide\"") == "guide.md" || die("self-test: link title")
    ssh_argv_hit("-o BatchMode=yes") == "BatchMode" || die("self-test: ssh BatchMode")
    ssh_argv_hit("Cmd([\"ssh\", host])") == "raw ssh argv" || die("self-test: ssh raw argv")
    ssh_argv_hit("_ssh_cmd([\"ssh\", dest])") === nothing || die("self-test: ssh builder argv")
    scan = "src/DistSSHRun/infra/remote.jl"
    raw_ml = """
    Cmd([
        \"ssh\", host,
    ])
    """
    for (h, msg) in (
            (Hunk(1, 0, 1, 1, String[]), "multiline cmd first added line"),
            (Hunk(1, 0, 2, 1, String[]), "multiline cmd ssh added line"),
        )
        lint_ssh_argv("", Dict(scan => [h]), _ -> raw_ml) == 1 ||
            die("self-test: ssh argv $(msg)")
    end
    str_ml = """
    String[
        \"ssh\", host,
    ]
    """
    lint_ssh_argv("", Dict(scan => [Hunk(1, 0, 1, 1, String[])]), _ -> str_ml) == 1 ||
        die("self-test: ssh argv multiline String")
    builder_ml = """
    _ssh_cmd([
        \"ssh\", dest,
    ])
    """
    lint_ssh_argv("", Dict(scan => [Hunk(1, 0, 2, 1, String[])]), _ -> builder_ml) == 0 ||
        die("self-test: ssh argv multiline builder exempt")
    untouched = "x = 1\nCmd([\"ssh\", host])\n"
    lint_ssh_argv("", Dict(scan => [Hunk(1, 0, 1, 1, String[])]), _ -> untouched) == 0 ||
        die("self-test: ssh argv outside added lines")
    drive_src = "src/DistSSHRun/core/drive/run.jl"
    for (code, want, msg) in (
            ("isdefined(Main, :main) || return\n", 1, "isdefined"),
            ("f = getfield(Main, :prepare_workers!)\n", 1, "getfield"),
            ("Main.init_output_dir!(args)\n", 1, "dotted call"),
            ("function _drive_hook_binding(name)\n    isdefined(Main, name)\nend\n", 0, "accessor"),
            ("_call_drive_script_hook(name) = getfield(Main, name)\n", 0, "short accessor"),
            ("Base.include(Main, path)\n", 0, "include into Main"),
        )
        lint_drive_hooks("", Dict(drive_src => [Hunk(1, 0, 1, 1, String[])]), _ -> code) == want ||
            die("self-test: drive hooks $(msg)")
    end
    lint_drive_hooks("", Dict(drive_src => [Hunk(1, 0, 1, 1, String[])]), _ -> "x = 1\nMain.main()\n") == 0 ||
        die("self-test: drive hooks outside added lines")
    lint_drive_hooks("", Dict("src/DistSSHRun.jl" => [Hunk(1, 0, 1, 1, String[])]), _ -> "getfield(Main, sym)()\n") == 0 ||
        die("self-test: drive hooks outside drive sources")
    ssh_scan_path("lib/DistSSHBase/src/ssh/ssh.jl") && die("self-test: ssh builder scanned")
    ssh_scan_path("src/DistSSHRun/infra/remote.jl") || die("self-test: ssh product scanned")
    aqua_lines = [
        "  aqua:",
        "    name: Aqua (1.13, ubuntu-latest, x64)",
        "    steps:",
        "      - name: Aqua.test_all (latest Aqua)",
        "        run: ./.github/aqua-check.sh",
        "      - name: extra",
        "        run: julia extra.jl",
    ]
    workflow_job_title(aqua_lines, 7) == "Aqua (1.13, ubuntu-latest, x64)" ||
        die("self-test: aqua job title")
    aqua_run_hit("Aqua (1.13, ubuntu-latest, x64)", "        run: ./.github/aqua-check.sh") ===
        nothing || die("self-test: aqua-check allowed")
    aqua_run_hit("Aqua (1.13, ubuntu-latest, x64)", "        run: julia extra.jl") ==
        "Aqua job run is not aqua-check.sh" || die("self-test: aqua extra run")
    bin = """
    diff --git a/docs/preview.png b/docs/preview.png
    Binary files a/docs/preview.png and b/docs/preview.png differ
    """
    bin_files = parse_diff(bin)
    doc_touch_files(bin_files, _ -> "", _ -> "") || die("self-test: binary docs path")
    lint_skips("", bin_files, _ -> "") == 0 || die("self-test: binary lint_skips")
    bin_rename = """
    diff --git a/docs/old.png b/other/old.png
    similarity index 100%
    rename from docs/old.png
    rename to other/old.png
    """
    doc_touch_files(parse_diff(bin_rename), _ -> "", _ -> "") || die("self-test: binary docs rename")
    mktempdir() do tmp
        git(args...) = run(
            pipeline(
                `git -C $tmp -c user.name=t -c user.email=t@e -c commit.gpgsign=false $args`;
                stdout = devnull,
                stderr = devnull,
            ),
        )
        git("init", "-b", "main")
        write(joinpath(tmp, "f.jl"), "x = 1\n\"\"\"\ndoc\n\"\"\"\nf() = 2\n")
        git("add", "f.jl")
        git("commit", "-m", "base")
        git("checkout", "-b", "feat")
        write(joinpath(tmp, "f.jl"), "x = 1\nf() = 2\n")
        git("commit", "-am", "drop doc")
        git("checkout", "main")
        write(joinpath(tmp, "f.jl"), "a = 1\nb = 2\nc = 3\nd = 4\nx = 1\n\"\"\"\ndoc\n\"\"\"\nf() = 2\n")
        git("commit", "-am", "advance main")
        main_sha = strip(read(`git -C $tmp rev-parse main`, String))
        git("update-ref", "refs/remotes/origin/main", main_sha)
        git("checkout", "feat")
        lines_hit_doc(show_file(tmp, "f.jl"; ref = "origin/main"), Set(2:4)) &&
            die("self-test: origin/main tip unexpectedly hit doc")
        doc_touch(tmp) || die("self-test: doc_touch merge-base")
    end
    # CI checks out the merge of a pull request, but the range ends at its head.
    mktempdir() do tmp
        git(args...) = run(
            pipeline(
                `git -C $tmp -c user.name=t -c user.email=t@e -c commit.gpgsign=false $args`;
                stdout = devnull,
                stderr = devnull,
            ),
        )
        file = joinpath(tmp, "src", "x.jl")
        mkpath(dirname(file))
        old = "f() = 1\ntry\n    g()\ncatch\nend\nh() = 1\n"
        git("init", "-b", "main")
        write(file, old)
        git("add", ".")
        git("commit", "-m", "base")
        git("branch", "bad")
        git("checkout", "-b", "good")
        write(file, old * "k() = 1\n")
        git("commit", "-am", "add a line at 7")
        git("checkout", "bad")
        write(file, old * "try\n    k()\ncatch\nend\n")
        git("commit", "-am", "add a swallowed catch at 9")
        git("checkout", "main")
        write(file, "a = 1\nb = 2\nc = 3\n" * old)
        git("commit", "-am", "move the old catch to 7")
        swallowed(branch, src_for) = withenv("GATE_DIFF_RANGE" => "main...$(branch)") do
            files = parse_diff(git_diff(tmp))
            return collect_swallowed_catch(tmp, files, src_for === nothing ? diff_source(tmp) : src_for; whole = false)
        end
        git("checkout", "--detach", "main")
        git("merge", "--no-edit", "good")
        length(swallowed("good", _ -> read(file, String))) == 1 ||
            die("self-test: merge checkout does not put an old catch on an added line")
        isempty(swallowed("good", nothing)) || die("self-test: old catch in a merge checkout reported")
        git("checkout", "--detach", "main")
        git("merge", "--no-edit", "bad")
        swallowed("bad", nothing) == [("src/x.jl", 9, "swallowed-catch")] ||
            die("self-test: new catch in a merge checkout missed")
    end
    bogus_range =
        "d56a722ee521eda73e7df5c7bc0b186e9407ab1a...3963089a57e73146e0411104b4be53f4e8847dd8"
    withenv("GATE_DIFF_RANGE" => bogus_range) do
        mktempdir() do tmp
            git(args...) = run(
                pipeline(
                    `git -C $tmp -c user.name=t -c user.email=t@e -c commit.gpgsign=false $args`;
                    stdout = devnull,
                    stderr = devnull,
                ),
            )
            git("init", "-b", "main")
            write(joinpath(tmp, "f.jl"), "x = 1\n")
            git("add", "f.jl")
            git("commit", "-m", "one")
            try
                resolve_git_diff_range!(tmp, bogus_range)
                die("self-test: bogus GATE_DIFF_RANGE must fail closed")
            catch e
                e isa ErrorException || rethrow(e)
                occursin("GATE_DIFF_RANGE", e.msg) || die("self-test: bogus GATE_DIFF_RANGE message $(e.msg)")
            end
        end
    end
    ex_macro = export_names_in("export @reexport, foo, bar\n")
    ex_macro == Set(["foo", "bar"]) || die("self-test: export after macro $ex_macro")
    guard_src = "f(tag; broken=true)\n"
    guard_node = parse_tree(guard_src)[1]
    check_call_test_guard(guard_node, guard_src, "t.jl", Set(1:2)) >= 1 ||
        die("self-test: parameters broken kw without #N")
    guard_ok = "f(tag; broken=true) #3\n"
    guard_node2 = parse_tree(guard_ok)[1]
    check_call_test_guard(guard_node2, guard_ok, "t.jl", Set(1:2)) == 0 ||
        die("self-test: parameters broken kw with #N")
    rt_src = "# _runtest_include(\"ghost.jl\")\n_runtest_include(\"real.jl\")\n"
    rt_inc = runtests_includes(rt_src, "")
    rt_inc == Set(["real.jl"]) || die("self-test: commented runtest include $rt_inc")
    join_src = "include(joinpath(@__DIR__, \"unit\", \"nested.jl\"))\n"
    join_inc = runtests_includes(join_src, "lib/Fake/test/")
    join_inc == Set(["lib/Fake/test/unit/nested.jl"]) ||
        die("self-test: joinpath include $join_inc")
    dynamic_join = "include(joinpath(pkg_root, \"unit\", \"nested.jl\"))\n"
    isempty(runtests_includes(dynamic_join, "lib/Fake/test/")) ||
        die("self-test: joinpath non-literal must not resolve")
    mktempdir() do tmp
        pkg_t = joinpath(tmp, "lib", "Pkg", "test")
        mkpath(joinpath(pkg_t, "suites"))
        write(joinpath(pkg_t, "runtests.jl"), "include(\"suites/a.jl\")\n")
        write(
            joinpath(pkg_t, "suites", "a.jl"),
            "include(joinpath(@__DIR__, \"cases\", \"b.jl\"))\n",
        )
        mkpath(joinpath(pkg_t, "suites", "cases"))
        write(joinpath(pkg_t, "suites", "cases", "b.jl"), "using Test\n@test 1 == 1\n")
        reach = runtests_reachable("lib/Pkg/test/", joinpath(pkg_t, "runtests.jl"), pkg_t)
        "lib/Pkg/test/suites/cases/b.jl" in reach ||
            die("self-test: transitive joinpath include $reach")
        write(
            joinpath(pkg_t, "suites", "a.jl"),
            "include(joinpath(@__DIR__, \"unit\", \"nested.jl\"))\ninclude(\"../shared_case.jl\")\n",
        )
        mkpath(joinpath(pkg_t, "suites", "unit"))
        write(joinpath(pkg_t, "suites", "unit", "nested.jl"), "using Test\n@test true\n")
        write(joinpath(pkg_t, "shared_case.jl"), "using Test\n@test true\n")
        reach2 = runtests_reachable("lib/Pkg/test/", joinpath(pkg_t, "runtests.jl"), pkg_t)
        "lib/Pkg/test/shared_case.jl" in reach2 ||
            die("self-test: parent-relative include $reach2")
    end
    common_src = "function _distsshrun_short_skip_paths()\n    return (\"integration/a.jl\",)\nend\n"
    paths, ok = short_skip_paths_from_common(common_src)
    (ok && paths == ["integration/a.jl"]) || die("self-test: short skip paths $(paths) $(ok)")
    missing_fn = "const x = 1\n"
    _, ok2 = short_skip_paths_from_common(missing_fn)
    ok2 && die("self-test: short skip must fail closed")
    judge_norm = strip(read(`bash -c 'id=test-unit; norm=${id//-/_}; var=RESULT_${norm}; export RESULT_test_unit=success; echo ${!var:-missing}'`, String))
    judge_norm == "success" || die("self-test: judge result normalization $(judge_norm)")
    judge_script = joinpath(@__DIR__, "..", "gate", "judge_self_test.sh")
    judge_buf = IOBuffer()
    judge_proc = run(ignorestatus(pipeline(`$judge_script`, stdout = judge_buf, stderr = judge_buf)))
    judge_self = String(take!(judge_buf))
    if !success(judge_proc)
        for line in split(strip(judge_self), '\n'; keepempty = false)
            println(stderr, line)
        end
        for line in split(strip(judge_self), '\n'; keepempty = false)
            startswith(line, "FAIL  ") && die("self-test: judge_self_test $(line)")
        end
        die("self-test: judge_self_test exit $(judge_proc.exitcode)")
    end
    judge_lines = split(strip(judge_self), '\n'; keepempty = false)
    isempty(judge_lines) && die("self-test: judge_self_test no output")
    for line in judge_lines
        startswith(line, "ok  ") || die("self-test: judge_self_test unexpected line $(line)")
    end
    lint_sh = read(joinpath(@__DIR__, "..", "gate", "lint.sh"), String)
    occursin("run.sh\" \"\${LINT_SET}\"", lint_sh) || die("self-test: lint.sh must run one lint set in one process")
    isempty(intersect(SAFETY_LINT_NAMES, OTHER_LINT_NAMES)) || die("self-test: a lint is in both sets")
    Set(LINT_SETS["all"]) == union(Set(SAFETY_LINT_NAMES), Set(OTHER_LINT_NAMES)) || die("self-test: all is not both sets")
    for name in LINT_SETS["all"]
        name in ("stdlib-compat", "runtests") && continue
        lint_diff_mode(name, "", Dict{String, Vector{Hunk}}(), _ -> "") == 0 || die("self-test: lint $(name) on an empty diff")
    end
    occursin("lint_names=", lint_sh) && die("self-test: lint.sh still loops modes")
    shell_list = strip(read(`bash -c 'git ls-files scripts/*.sh .github/*.sh | LC_ALL=C sort -u'`, String))
    occursin("scripts/check.sh", shell_list) || die("self-test: shellcheck pathspec missing check.sh")
    occursin(".github/jetls-check.sh", strip(read(`bash -c 'git ls-files .github/*.sh'`, String))) ||
        die("self-test: shellcheck pathspec missing jetls-check.sh")
    id_src = "occursin(job_id, name)\nid == token\n"
    id_h = Dict("src/x.jl" => [Hunk(1, 0, 1, 1, String[])])
    length(collect_id_match("", id_h, _ -> id_src; whole = false)) >= 1 || die("self-test: id-match hit")
    id_ok = "id == job_id\n"
    isempty(collect_id_match("", Dict("src/x.jl" => [Hunk(1, 0, 1, 1, String[])]), _ -> id_ok; whole = false)) ||
        die("self-test: id-match exact ==")
    id_rng = "run_id[1:8] == token\n"
    length(collect_id_match("", Dict("src/x.jl" => [Hunk(1, 0, 1, 1, String[])]), _ -> id_rng; whole = false)) >= 1 ||
        die("self-test: id-match range index")
    proc_src = "Cmd([\"pkill\", \"-9\", \"-f\", p])\n"
    length(collect_process_pattern("", Dict("src/x.jl" => [Hunk(1, 0, 1, 1, String[])]), _ -> proc_src; whole = false)) >= 1 ||
        die("self-test: process-pattern hit")
    lock_src = "if isfile(lock_path)\n    write(lock_path, pid)\nend\n"
    length(collect_lock_create("", Dict("src/x.jl" => [Hunk(1, 0, 1, 2, String[])]), _ -> lock_src; whole = false)) >= 1 ||
        die("self-test: lock-create hit")
    mkdir_src = "mkdir(lock_path)\n"
    isempty(collect_lock_create("", Dict("src/x.jl" => [Hunk(1, 0, 1, 1, String[])]), _ -> mkdir_src; whole = false)) ||
        die("self-test: lock-create mkdir")
    lock_other = "if isfile(lock_path)\n    write(lock_path_backup, pid)\nend\n"
    isempty(collect_lock_create("", Dict("src/x.jl" => [Hunk(1, 0, 1, 2, String[])]), _ -> lock_other; whole = false)) ||
        die("self-test: lock-create other path")
    env_src = "get(ENV, \"X\", \"1\")\nget(ENV, \"X\", \"\")\n"
    env_h = Dict("src/x.jl" => [Hunk(1, 0, 1, 1, String[])])
    length(collect_env_default("", env_h, _ -> env_src; whole = false)) == 1 || die("self-test: env-default hit")
    test_src = "withenv(\"DISTSSH_JOBS\" => \"nope\") do\n    @test kit_host_jobs() == 1\nend\n"
    length(collect_env_default_test("", Dict("test/t.jl" => [Hunk(1, 0, 1, 3, String[])]), _ -> test_src; whole = false)) >= 1 ||
        die("self-test: env-default test hit")
    throw_src = "withenv(\"DISTSSH_JOBS\" => \"nope\") do\n    @test_throws ArgumentError kit_host_jobs()\nend\n"
    isempty(collect_env_default_test("", Dict("test/t.jl" => [Hunk(1, 0, 1, 3, String[])]), _ -> throw_src; whole = false)) ||
        die("self-test: env-default test throws")
    catch_src = "try\n    f()\ncatch\nend\n"
    length(collect_swallowed_catch("", Dict("src/x.jl" => [Hunk(3, 0, 3, 2, String[])]), _ -> catch_src; whole = false)) >= 1 ||
        die("self-test: swallowed-catch hit")
    rethrow_src = "try\n    f()\ncatch e\n    e isa InterruptException && rethrow()\n    error(e)\nend\n"
    isempty(collect_swallowed_catch("", Dict("src/x.jl" => [Hunk(3, 0, 3, 4, String[])]), _ -> rethrow_src; whole = false)) ||
        die("self-test: swallowed-catch rethrow")
    swallow_ie = "try\n    f()\ncatch e\n    e isa InterruptException && rethrow()\n    nothing\nend\n"
    length(collect_swallowed_catch("", Dict("src/x.jl" => [Hunk(3, 0, 3, 4, String[])]), _ -> swallow_ie; whole = false)) >= 1 ||
        die("self-test: swallowed-catch interrupt then nothing")
    skip_src2 = "for kind in ks\n    kind == \"x\" && continue\nend\n"
    length(collect_loop_skip("", Dict("test/t.jl" => [Hunk(2, 0, 2, 1, String[])]), _ -> skip_src2; whole = false)) >= 1 ||
        die("self-test: loop skip hit")
    skip_ok = "for kind in ks\n    kind == \"x\" && continue #1\nend\n"
    isempty(collect_loop_skip("", Dict("test/t.jl" => [Hunk(2, 0, 2, 1, String[])]), _ -> skip_ok; whole = false)) ||
        die("self-test: loop skip reason")
    if_src = "for kind in kinds\n    if kind == \"slow\"\n        continue\n    end\nend\n"
    length(collect_loop_skip("", Dict("test/t.jl" => [Hunk(2, 0, 2, 3, String[])]), _ -> if_src; whole = false)) >= 1 ||
        die("self-test: loop skip if continue")
    if_ok = "for kind in kinds\n    if kind == \"slow\" #1\n        continue\n    end\nend\n"
    isempty(collect_loop_skip("", Dict("test/t.jl" => [Hunk(2, 0, 2, 3, String[])]), _ -> if_ok; whole = false)) ||
        die("self-test: loop skip if continue reason")
    if_flag = "for kind in kinds\n    if flag\n        continue\n    end\nend\n"
    isempty(collect_loop_skip("", Dict("test/t.jl" => [Hunk(2, 0, 2, 3, String[])]), _ -> if_flag; whole = false)) ||
        die("self-test: loop skip if flag")
    nest_src = "for k in ks\n    if k == \"slow\"\n        if extra\n            continue\n        end\n    end\nend\n"
    isempty(collect_loop_skip("", Dict("test/t.jl" => [Hunk(2, 0, 2, 5, String[])]), _ -> nest_src; whole = false)) ||
        die("self-test: loop skip nested if")
    markdown_removed_names("Removed: `old_api`") == ["old_api"] || die("self-test: removed names Removed line")
    isempty(markdown_removed_names("removed `old_api` in favor of `new_api`")) ||
        die("self-test: removed names prose ignored")
    verify_addprocs_kw_allowlist!()
    h_cd = Dict("src/x.jl" => [Hunk(1, 0, 1, 1, String[])])
    length(collect_ban_cd("", h_cd, _ -> "cd(pwd())\n"; whole = false)) >= 1 || die("self-test: ban-cd hit")
    isempty(collect_ban_cd("", h_cd, _ -> "chdir(pwd())\n"; whole = false)) || die("self-test: ban-cd negative")
    length(collect_invokelatest("", h_cd, _ -> "Base.invokelatest(f)\n"; whole = false)) >= 1 ||
        die("self-test: invokelatest hit")
    dv_path = "test/fixtures/_lint_dead_version_gate.jl"
    dv_h = Dict(dv_path => [Hunk(1, 0, 1, 2, String[])])
    dead_src = "if VERSION < v\"1.14.0-\"\nend\n"
    length(collect_dead_version("", dv_h, _ -> dead_src; whole = false)) >= 1 ||
        die("self-test: dead-version-gate hit")
    live_src = "if VERSION < v\"1.13.5\"\nend\n"
    isempty(collect_dead_version("", dv_h, _ -> live_src; whole = false)) ||
        die("self-test: dead-version-gate negative")
    addprocs_bad = "addprocs(1; not_a_kw=1)\n"
    bad_a, splat_a = collect_addprocs_bad_kw("", h_cd, _ -> addprocs_bad; whole = false)
    length(bad_a) >= 1 || die("self-test: addprocs-kwargs bad")
    addprocs_splat = "addprocs(1; exename=x, other()...)\n"
    _, splat_b = collect_addprocs_bad_kw("", h_cd, _ -> addprocs_splat; whole = false)
    length(splat_b) >= 1 || die("self-test: addprocs-kwargs-splat")
    weak_path = "test/fixtures/_lint_weak_assertion.jl"
    weak_h = Dict(weak_path => [Hunk(1, 0, 1, 4, String[])])
    weak_bad = "@test true\n@test_throws Exception f()\n@test x == x\n"
    length(collect_weak_assertion("", weak_h, _ -> weak_bad; whole = false)) >= 3 ||
        die("self-test: weak-assertion hit")
    weak_ok = "@test_throws ErrorException f()\n@test 1 + 1 == 2\n"
    isempty(collect_weak_assertion("", weak_h, _ -> weak_ok; whole = false)) ||
        die("self-test: weak-assertion negative")
    println("self-test: passed")
    return 0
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
        diff_source(root),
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

function spec_lower(spec::Pkg.Types.VersionSpec)
    isempty(spec.ranges) && die("empty version spec")
    return minimum(r.lower for r in spec.ranges)
end

function stdlib_compat_errors(proj::AbstractDict, stdlib_versions::Dict{String, VersionNumber})
    errs = String[]
    deps = get(proj, "deps", Dict{String, Any}())
    compat = get(proj, "compat", Dict{String, Any}())
    haskey(compat, "julia") || return ["compat.julia missing"]
    julia_spec = Pkg.Types.semver_spec(String(compat["julia"]))
    julia_lower = spec_lower(julia_spec)
    julia_patch_free = julia_lower.n < 3 || julia_lower.t[3] == 0
    for name in sort!(collect(keys(deps)))
        haskey(stdlib_versions, name) || continue
        haskey(compat, name) || (push!(errs, "$name: stdlib dep has no [compat]"); continue)
        spec = Pkg.Types.semver_spec(String(compat[name]))
        ver = stdlib_versions[name]
        if !(ver in spec)
            push!(errs, "$name: this Julia's stdlib is $ver, outside [compat] $(compat[name])")
        end
        if julia_patch_free && endswith(name, "_jll")
            lower = spec_lower(spec)
            if lower.n >= 3 && lower.t[3] != 0
                push!(
                    errs,
                    "$name: [compat] $(compat[name]) starts at patch $(Int(lower.t[3])). julia $(compat["julia"]) includes $(Int(julia_lower.t[1])).$(Int(julia_lower.t[2])).0, whose stdlib may be older. Use a two-component bound, or raise julia to a patch.",
                )
            end
        end
    end
    return errs
end

function stdlib_compat_errors(root::AbstractString)
    proj = TOML.parsefile(joinpath(root, "Project.toml"))
    versions = Dict{String, VersionNumber}()
    deps = get(proj, "deps", Dict{String, Any}())
    for name in keys(deps)
        p = joinpath(Sys.STDLIB, name, "Project.toml")
        isfile(p) || continue
        versions[name] = VersionNumber(TOML.parsefile(p)["version"])
    end
    return stdlib_compat_errors(proj, versions)
end

function lint_stdlib_compat(root::AbstractString)
    n = 0
    for err in stdlib_compat_errors(root)
        println(stderr, "lint: Project.toml: ", err)
        n += 1
    end
    return n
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

const RUNTESTS_ALLOW = Set(
    [
        "integration/cli/project_child.jl",
        "support.jl",
        "support/leak_guard.jl",
        "support/_common.jl",
        "support/parallel_common.jl",
    ]
)

function runtests_allowlisted(rel::AbstractString, prefix::AbstractString)
    rel in RUNTESTS_ALLOW && return true
    startswith(rel, prefix * "support/") && return true
    return occursin("/fixtures/", "/" * rel)
end

function string_literal_value(node)
    kind(node) == K"string" || return nothing
    txt = sourcetext(node)
    startswith(txt, "\"") && endswith(txt, "\"") || return nothing
    return txt[2:(end - 1)]
end

function join_test_rel(prefix::AbstractString, suffix::AbstractString)
    if isempty(prefix)
        return replace(normpath(suffix), '\\' => '/')
    end
    base = rstrip(replace(prefix, '\\' => '/'), '/')
    return replace(normpath(base * "/" * suffix), '\\' => '/')
end

function runtest_rel_from_joinpath(node, prefix::AbstractString)
    kind(node) == K"call" || return nothing
    numchildren(node) < 2 && return nothing
    head = node[1]
    kind(head) == K"Identifier" && sourcetext(head) == "joinpath" || return nothing
    parts = String[]
    for i in 2:numchildren(node)
        arg = node[i]
        if kind(arg) == K"Identifier" && sourcetext(arg) == "@__DIR__"
            continue
        end
        v = string_literal_value(arg)
        v === nothing && return nothing
        push!(parts, v)
    end
    isempty(parts) && return nothing
    rel = join(parts, '/')
    if !isempty(prefix)
        return join_test_rel(prefix, rel)
    elseif startswith(rel, "unit/") || startswith(rel, "integration/")
        return join_test_rel("", rel)
    end
    return nothing
end

function runtests_reachable(prefix::AbstractString, rt::AbstractString, tdir::AbstractString)
    raw = runtests_includes(read(rt, String), prefix)
    incl = Set(join_test_rel("", rel) for rel in raw)
    queue = collect(incl)
    prefix_norm = join_test_rel("", prefix)
    while !isempty(queue)
        rel = popfirst!(queue)
        startswith(rel, prefix_norm) || continue
        suffix = rel[(length(prefix_norm) + 1):end]
        path = normpath(joinpath(tdir, suffix))
        isfile(path) || continue
        relbase = dirname(suffix)
        sub_prefix =
            prefix_norm * (isempty(relbase) || relbase == "." ? "" : replace(relbase, '\\' => '/') * "/")
        for child in runtests_includes(read(path, String), sub_prefix)
            child_rel = join_test_rel("", child)
            child_rel in incl && continue
            push!(incl, child_rel)
            push!(queue, child_rel)
        end
    end
    return incl
end

function runtests_includes(src::AbstractString, prefix::AbstractString)
    out = Set{String}()
    tree = parse_tree(src)
    function walk(node)
        if kind(node) == K"call"
            if numchildren(node) >= 2
                head = node[1]
                if kind(head) == K"Identifier" && sourcetext(head) == "_runtest_include"
                    rel = string_literal_value(node[2])
                    if rel !== nothing
                        push!(out, isempty(prefix) ? join_test_rel("", rel) : join_test_rel(prefix, rel))
                    end
                elseif kind(head) == K"Identifier" && sourcetext(head) == "include"
                    numchildren(node) >= 2 || return nothing
                    arg = node[2]
                    if kind(arg) == K"call"
                        rel = runtest_rel_from_joinpath(arg, prefix)
                        rel !== nothing && push!(out, rel)
                    elseif (v = string_literal_value(arg)) !== nothing && endswith(v, ".jl")
                        if !isempty(prefix)
                            push!(out, join_test_rel(prefix, v))
                        else
                            push!(out, join_test_rel("", v))
                        end
                    end
                end
            end
        end
        for i in 1:numchildren(node)
            walk(node[i])
        end
        return nothing
    end
    walk(tree)
    for m in eachmatch(r"include\(joinpath\(@__DIR__,\s*((?:\"[^\"]+\",\s*)*\"[^\"]+\")\s*\)", src)
        parts = String[c.captures[1] for c in eachmatch(r"\"([^\"]+)\"", m.captures[1])]
        isempty(parts) && continue
        rel = join(parts, '/')
        if !isempty(prefix)
            push!(out, prefix * rel)
        elseif startswith(rel, "unit/") || startswith(rel, "integration/")
            push!(out, rel)
        end
    end
    for m in eachmatch(r"include\(\"([^\"]+\.jl)\"\)", src)
        rel = String(m.captures[1])
        !isempty(prefix) && push!(out, prefix * rel)
    end
    return out
end

function lint_runtests(root::AbstractString)
    n = 0
    main = read(joinpath(root, "test", "runtests.jl"), String)
    included = runtests_includes(main, "")
    test_root = joinpath(root, "test")
    for (dir, _, files) in walkdir(test_root)
        for file in files
            endswith(file, ".jl") || continue
            rel = replace(relpath(joinpath(dir, file), test_root), '\\' => '/')
            (startswith(rel, "unit/") || startswith(rel, "integration/")) || continue
            runtests_allowlisted(rel, "") && continue
            rel in included && continue
            println(stderr, "lint: test/$(rel) is not listed in test/runtests.jl")
            n += 1
        end
    end
    for pkg in ("DistSSHBase", "DistSSHUp", "DistSSHShip", "DistSSHHeartbeat")
        rt = joinpath(root, "lib", pkg, "test", "runtests.jl")
        isfile(rt) || continue
        prefix = "lib/" * pkg * "/test/"
        tdir = joinpath(root, "lib", pkg, "test")
        incl = runtests_reachable(prefix, rt, tdir)
        for (dir, _, files) in walkdir(tdir)
            for file in files
                endswith(file, ".jl") || continue
                rel = replace(relpath(joinpath(dir, file), tdir), '\\' => '/')
                rel == "runtests.jl" && continue
                full = prefix * rel
                runtests_allowlisted(full, prefix) && continue
                full in incl && continue
                occursin("/fixtures/", full) && continue
                endswith(rel, "support.jl") && continue
                endswith(rel, "helpers.jl") && continue
                rel == "e2e.jl" && continue
                rel == "shared_tempdir.jl" && continue
                println(stderr, "lint: $(full) is not included from lib/$(pkg)/test/runtests.jl")
                n += 1
            end
        end
    end
    short_src = read(joinpath(root, "test", "support", "_common.jl"), String)
    paths, ok = short_skip_paths_from_common(short_src)
    if !ok
        println(stderr, "lint: test/support/_common.jl: _distsshrun_short_skip_paths() not found")
        n += 1
    else
        for path in paths
            for (i, line) in enumerate(split(short_src, '\n'))
                occursin("\"$(path)\"", line) || continue
                if !occursin('#', line)
                    println(stderr, "lint: short-skip entry $(path) needs an end-of-line reason comment (line $(i))")
                    n += 1
                end
                break
            end
        end
    end
    return n
end

function short_skip_paths_from_common(src::AbstractString)
    tree = parse_tree(src)
    found = Ref(false)
    paths = String[]
    function function_def_name(node)
        kind(node) == K"function" || return nothing
        numchildren(node) < 1 && return nothing
        sig = node[1]
        kind(sig) == K"call" || return nothing
        numchildren(sig) < 1 && return nothing
        head = sig[1]
        kind(head) == K"Identifier" || return nothing
        return sourcetext(head)
    end
    function tuple_string_paths(node)
        if kind(node) == K"tuple"
            for i in 1:numchildren(node)
                v = string_literal_value(node[i])
                v === nothing || push!(paths, v)
            end
            return
        end
        for i in 1:numchildren(node)
            tuple_string_paths(node[i])
        end
        return
    end
    function walk(node)
        if function_def_name(node) == "_distsshrun_short_skip_paths"
            found[] = true
            for i in 1:numchildren(node)
                tuple_string_paths(node[i])
            end
        end
        for i in 1:numchildren(node)
            walk(node[i])
        end
        return nothing
    end
    walk(tree)
    return paths, found[]
end

function library_src_path(path::AbstractString)::Bool
    p = replace(String(path), '\\' => '/')
    startswith(p, "src/") && return true
    return occursin(r"^lib/[^/]+/src/", p)
end

const EXIT_SRC_ALLOWLIST = Set{String}(
    [
        "src/cli/_checkout.jl",
        "src/cli/doctor.jl",
        "src/cli/drive.jl",
        "src/cli/go.jl",
        "src/cli/hostinfo.jl",
        "src/cli/pool.jl",
        "src/cli/setup.jl",
        "src/cli/up.jl",
        "src/DistSSHRun/core/drive/cancel_frame.jl",
        "src/DistSSHRun/core/drive/run.jl",
        "src/DistSSHRun/infra/go_handshake.jl",
        "src/DistSSHRun/infra/namespace_sync.jl",
        "src/DistSSHRun/infra/ship.jl",
        "lib/DistSSHHeartbeat/src/worker.jl",
    ]
)

function macro_head_name(node)
    kind(node) == K"macrocall" || return nothing
    numchildren(node) >= 1 || return nothing
    head = node[1]
    kind(head) == K"MacroName" && return sourcetext(head)
    return ident_leaf(head)
end

function call_head_name(node)
    kind(node) == K"call" || return nothing
    numchildren(node) >= 1 || return nothing
    return ident_leaf(node[1])
end

function call_is_meta_dir_macro(node)
    kind(node) != K"macrocall" && return false
    head = macro_head_name(node)
    return head in ("@__DIR__", "@__FILE__", "@__MODULE__")
end

function call_ispkgdir(node)
    name = call_head_name(node)
    name in ("pkgdir", "Pkg.pkgdir") && return true
    kind(node) == K"call" || return false
    numchildren(node) >= 2 || return false
    return kind(node[1]) == K"." && sourcetext(node[1]) == "Base.pkgdir"
end

function rhs_bakes_runtime(node)
    function walk(node)
        call_is_meta_dir_macro(node) && return false
        call_ispkgdir(node) && return false
        kind(node) == K"macrocall" && return true
        if kind(node) == K"call"
            name = call_head_name(node)
            if name in ("homedir", "gethostname", "tempdir", "pwd", "getpid", "CPU_THREADS")
                return true
            end
            if kind(node[1]) == K"."
                right = sourcetext(node[numchildren(node)])
                right == "CPU_THREADS" && occursin("Sys", sourcetext(node[1])) && return true
            end
        end
        if kind(node) == K"ref"
            numchildren(node) >= 1 && sourcetext(node[1]) == "ENV" && return true
        end
        for i in 1:numchildren(node)
            walk(node[i]) && return true
        end
        return false
    end
    return walk(node)
end

const INIT_WORKLOAD_FORBIDDEN_CALLS = Set{String}(
    [
        "run",
        "addprocs",
        "connect",
        "listen",
        "atexit",
        "Timer",
    ]
)

function init_workload_forbidden_node(node)
    if kind(node) == K"macrocall"
        head = macro_head_name(node)
        head == "@async" && return true
        if head == "@spawn"
            return occursin("Threads", sourcetext(node[1]))
        end
        return false
    end
    kind(node) == K"call" || return false
    return call_head_name(node) in INIT_WORKLOAD_FORBIDDEN_CALLS
end

function collect_src_walk(
        root,
        files,
        src_for_path;
        whole::Bool,
        rule::AbstractString,
        walk_fn,
    )
    hits = Tuple{String, Int, String}[]
    paths = whole ? filter(library_src_path, tracked_jl(root)) : collect(keys(files))
    for path in paths
        library_src_path(path) || continue
        skipped_path(path) && continue
        endswith(path, ".jl") || continue
        whole || (isempty(added_lines(get(files, path, Hunk[]))) && continue)
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added = whole ? Set(1:(count(==('\n'), src) + 1)) : added_lines(get(files, path, Hunk[]))
        whole || (isempty(added) && continue)
        walk_fn(parse_tree(src), src, path, added, rule, hits)
    end
    return unique(hits)
end

struct LibraryWalkCtx
    func_depth::Int
    in_init::Bool
    workload_depth::Int
end

function tree_function_name(node)
    k = kind(node)
    (k == K"function" || k == K"=") || return nothing
    numchildren(node) < 1 && return nothing
    sig = node[1]
    while (kind(sig) == K"where" || kind(sig) == K"::") && numchildren(sig) >= 1
        sig = sig[1]
    end
    kind(sig) == K"call" || return nothing
    return ident_leaf(sig[1])
end

function walk_ban_cd!(node, src, path, added, rule, hits)
    if kind(node) == K"call" && call_head_name(node) == "cd" && node_touches_added(src, node, added)
        a = line_of(src, Int(first(byte_range(node))))
        push!(hits, (path, a, rule))
    end
    for i in 1:numchildren(node)
        walk_ban_cd!(node[i], src, path, added, rule, hits)
    end
    return
end

function collect_ban_cd(root, files, src_for_path; whole::Bool)
    return collect_src_walk(root, files, src_for_path; whole, rule = "ban-cd", walk_fn = walk_ban_cd!)
end

function assign_lhs_is_const_container(node)
    kind(node) != K"=" && return false
    numchildren(node) >= 2 || return false
    rhs = node[2]
    if kind(rhs) == K"call"
        return call_head_name(rhs) in ("Ref", "Dict", "Set", "IdDict", "Vector", "Array", "BitSet")
    end
    return kind(rhs) in (K"vect", K"curly")
end

function descend_library_ctx(node, ctx::LibraryWalkCtx)
    fn = tree_function_name(node)
    fn == "__init__" && return LibraryWalkCtx(ctx.func_depth + 1, true, ctx.workload_depth)
    fn !== nothing && return LibraryWalkCtx(ctx.func_depth + 1, false, ctx.workload_depth)
    if kind(node) == K"macrocall"
        head = macro_head_name(node)
        head in ("@setup_workload", "setup_workload", "@compile_workload", "compile_workload") &&
            return LibraryWalkCtx(ctx.func_depth, ctx.in_init, ctx.workload_depth + 1)
    end
    return ctx
end

function module_level_parent(parent)
    return kind(parent) in (K"toplevel", K"module")
end

function walk_ban_global!(node, parent, src, path, added, rule, hits, ctx::LibraryWalkCtx = LibraryWalkCtx(0, false, 0))
    if ctx.func_depth > 0 && kind(node) == K"global" && node_touches_added(src, node, added)
        push!(hits, (path, line_of(src, Int(first(byte_range(node)))), rule))
    end
    if ctx.func_depth == 0 && module_level_parent(parent) && kind(node) == K"=" &&
            tree_function_name(node) === nothing && !assign_lhs_is_const_container(node) &&
            numchildren(node) >= 1 && kind(node[1]) != K"ref" &&
            node_touches_added(src, node, added)
        push!(hits, (path, line_of(src, Int(first(byte_range(node)))), rule))
    end
    child_ctx = descend_library_ctx(node, ctx)
    for i in 1:numchildren(node)
        walk_ban_global!(node[i], node, src, path, added, rule, hits, child_ctx)
    end
    return
end

function collect_ban_global(root, files, src_for_path; whole::Bool)
    hits = Tuple{String, Int, String}[]
    paths = whole ? filter(library_src_path, tracked_jl(root)) : collect(keys(files))
    for path in paths
        library_src_path(path) || continue
        skipped_path(path) && continue
        endswith(path, ".jl") || continue
        whole || (isempty(added_lines(get(files, path, Hunk[]))) && continue)
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added = whole ? Set(1:(count(==('\n'), src) + 1)) : added_lines(get(files, path, Hunk[]))
        whole || (isempty(added) && continue)
        tree = parse_tree(src)
        walk_ban_global!(tree, tree, src, path, added, "ban-global", hits)
    end
    return unique(hits)
end

function walk_ban_const_bake!(node, src, path, added, rule, hits, ctx::LibraryWalkCtx = LibraryWalkCtx(0, false, 0))
    if kind(node) == K"const" && ctx.func_depth == 0 && numchildren(node) >= 2
        rhs_bakes_runtime(node[2]) && node_touches_added(src, node, added) &&
            push!(hits, (path, line_of(src, Int(first(byte_range(node)))), rule))
    end
    child_ctx = descend_library_ctx(node, ctx)
    for i in 1:numchildren(node)
        walk_ban_const_bake!(node[i], src, path, added, rule, hits, child_ctx)
    end
    return
end

function collect_ban_const_bake(root, files, src_for_path; whole::Bool)
    return collect_src_walk(root, files, src_for_path; whole, rule = "ban-const-bake", walk_fn = walk_ban_const_bake!)
end

function in_init_or_workload(ctx::LibraryWalkCtx)
    return ctx.in_init || ctx.workload_depth > 0
end

function walk_ban_init_sidefx!(node, src, path, added, rule, hits, ctx::LibraryWalkCtx = LibraryWalkCtx(0, false, 0))
    if in_init_or_workload(ctx) && init_workload_forbidden_node(node) && node_touches_added(src, node, added)
        push!(hits, (path, line_of(src, Int(first(byte_range(node)))), rule))
    end
    child_ctx = descend_library_ctx(node, ctx)
    for i in 1:numchildren(node)
        walk_ban_init_sidefx!(node[i], src, path, added, rule, hits, child_ctx)
    end
    return
end

function collect_ban_init_sidefx(root, files, src_for_path; whole::Bool)
    return collect_src_walk(root, files, src_for_path; whole, rule = "ban-init-sidefx", walk_fn = walk_ban_init_sidefx!)
end

function walk_ban_assert!(node, src, path, added, rule, hits)
    if kind(node) == K"macrocall" && macro_head_name(node) in ("assert", "@assert") &&
            node_touches_added(src, node, added)
        push!(hits, (path, line_of(src, Int(first(byte_range(node)))), rule))
    end
    for i in 1:numchildren(node)
        walk_ban_assert!(node[i], src, path, added, rule, hits)
    end
    return
end

function collect_ban_assert(root, files, src_for_path; whole::Bool)
    return collect_src_walk(root, files, src_for_path; whole, rule = "ban-assert", walk_fn = walk_ban_assert!)
end

function is_invokelatest_node(node)
    if kind(node) == K"macrocall"
        return macro_head_name(node) == "@invokelatest"
    end
    kind(node) == K"call" || return false
    name = call_head_name(node)
    name in ("invokelatest", "invoke_in_world") && return true
    if kind(node[1]) == K"."
        return ident_leaf(node[1]) == "invokelatest"
    end
    return false
end

function walk_invokelatest!(node, src, path, added, rule, hits)
    is_invokelatest_node(node) && node_touches_added(src, node, added) &&
        push!(hits, (path, line_of(src, Int(first(byte_range(node)))), rule))
    for i in 1:numchildren(node)
        walk_invokelatest!(node[i], src, path, added, rule, hits)
    end
    return
end

function collect_invokelatest(root, files, src_for_path; whole::Bool)
    return collect_src_walk(root, files, src_for_path; whole, rule = "invokelatest", walk_fn = walk_invokelatest!)
end

function is_env_write_node(node)
    if kind(node) == K"="
        numchildren(node) >= 1 || return false
        lhs = node[1]
        return kind(lhs) == K"ref" && numchildren(lhs) >= 1 && sourcetext(lhs[1]) == "ENV"
    end
    if kind(node) == K"call"
        name = call_head_name(node)
        name in ("delete!", "pop!") || return false
        numchildren(node) >= 2 || return false
        return sourcetext(node[2]) == "ENV"
    end
    return false
end

function walk_env_write!(node, src, path, added, rule, hits)
    is_env_write_node(node) && node_touches_added(src, node, added) &&
        push!(hits, (path, line_of(src, Int(first(byte_range(node)))), rule))
    for i in 1:numchildren(node)
        walk_env_write!(node[i], src, path, added, rule, hits)
    end
    return
end

function collect_env_write(root, files, src_for_path; whole::Bool)
    return collect_src_walk(root, files, src_for_path; whole, rule = "env-write", walk_fn = walk_env_write!)
end

function function_has_kwargs_splat(node)
    kind(node) in (K"function", K"=") || return false
    st = sourcetext(node)
    return occursin(r";\s*kwargs\.\.\.", st) || occursin(r",\s*kwargs\.\.\.", st)
end

function walk_kwargs_splat!(node, src, path, added, rule, hits)
    if function_has_kwargs_splat(node) && node_touches_added(src, node, added)
        push!(hits, (path, line_of(src, Int(first(byte_range(node)))), rule))
    end
    for i in 1:numchildren(node)
        walk_kwargs_splat!(node[i], src, path, added, rule, hits)
    end
    return
end

function collect_kwargs_splat(root, files, src_for_path; whole::Bool)
    return collect_src_walk(root, files, src_for_path; whole, rule = "kwargs-splat", walk_fn = walk_kwargs_splat!)
end

function walk_ban_exit!(node, src, path, added, rule, hits)
    if kind(node) == K"call" && call_head_name(node) == "exit" && node_touches_added(src, node, added)
        p = replace(path, '\\' => '/')
        p in EXIT_SRC_ALLOWLIST && return
        push!(hits, (path, line_of(src, Int(first(byte_range(node)))), rule))
    end
    for i in 1:numchildren(node)
        walk_ban_exit!(node[i], src, path, added, rule, hits)
    end
    return
end

function collect_ban_exit(root, files, src_for_path; whole::Bool)
    return collect_src_walk(root, files, src_for_path; whole, rule = "ban-exit", walk_fn = walk_ban_exit!)
end

function catch_stmt_log_only(node)
    k = kind(node)
    if k == K"macrocall"
        head = macro_head_name(node)
        return head in ("@warn", "@error", "@info", "@debug")
    end
    if k == K"call" && call_head_name(node) == "println"
        return occursin("stderr", sourcetext(node))
    end
    return false
end

function catch_body_statement_nodes(node)
    kind(node) == K"catch" || return SyntaxNode[]
    out = SyntaxNode[]
    function walk(node)
        k = kind(node)
        if k == K"macrocall" || k == K"call"
            push!(out, node)
            return
        end
        for i in 1:numchildren(node)
            walk(node[i])
        end
        return
    end
    for i in 1:numchildren(node)
        walk(node[i])
    end
    return out
end

function catch_body_log_only(node)
    stmts = catch_body_statement_nodes(node)
    isempty(stmts) && return false
    for st in stmts
        catch_stmt_log_only(st) || return false
    end
    return true
end

function verify_addprocs_kw_allowlist!()
    lm = Distributed.LocalManager(1, true)
    sm = Distributed.SSHManager(["localhost"])
    live = Set{Symbol}()
    union!(live, keys(Distributed.default_addprocs_params(lm)))
    union!(live, keys(Distributed.default_addprocs_params(sm)))
    live == ADDDROCS_KW_ALLOWLIST || die("self-test: addprocs allowlist $(live)")
    return
end

function version_string_literal(node)
    kind(node) == K"macrocall" || return nothing
    numchildren(node) >= 2 || return nothing
    head_txt = sourcetext(node[1])
    head_txt in ("v", "@v_str", "v_str") || return nothing
    inner = strip(sourcetext(node[2]), '"')
    isempty(inner) && return nothing
    try
        return VersionNumber(inner)
    catch
        return nothing
    end
end

function version_compare_sides(node)
    kind(node) == K"call" || return nothing
    numchildren(node) >= 3 || return nothing
    op = sourcetext(node[2])
    op in ("<", ">", "<=", ">=", "==", "===", "!=", "!==") || return nothing
    a, b = node[1], node[3]
    if sourcetext(a) == "VERSION"
        v = version_string_literal(b)
        v === nothing && return nothing
        return (op, v)
    end
    if sourcetext(b) == "VERSION"
        v = version_string_literal(a)
        v === nothing && return nothing
        return (flip_op(op), v)
    end
    return nothing
end

function flip_op(op::AbstractString)
    op == "<" && return ">"
    op == ">" && return "<"
    op == "<=" && return ">="
    op == ">=" && return "<="
    return op
end

function version_compare_result(op::AbstractString, ver::VersionNumber, v::VersionNumber)
    op == "<" && return ver < v
    op == ">" && return ver > v
    op == "<=" && return ver <= v
    op == ">=" && return ver >= v
    op == "==" && return ver == v
    op == "===" && return ver == v
    op == "!=" && return ver != v
    op == "!==" && return ver != v
    return ver < v
end

function project_julia_compat_bounds(root::AbstractString)
    path = joinpath(root, "Project.toml")
    isfile(path) || return nothing
    data = TOML.parsefile(path)
    compat = get(data, "compat", Dict{String, Any}())
    spec = get(compat, "julia", nothing)
    spec === nothing && return nothing
    s = strip(String(spec))
    isempty(s) && return nothing
    m = match(r"^(\d+)\.(\d+)(?:\.(\d+))?", s)
    m === nothing && return nothing
    major = Base.parse(Int, m.captures[1])
    minor = Base.parse(Int, m.captures[2])
    patch = m.captures[3] === nothing ? 0 : Base.parse(Int, m.captures[3])
    lo = VersionNumber(major, minor, patch)
    hi = VersionNumber(major, minor + 1, 0)
    return (lo, hi)
end

function dead_version_compare(bounds, op::AbstractString, literal::VersionNumber)
    lo, _ = bounds
    probe_hi = VersionNumber(lo.major, lo.minor, 999)
    return version_compare_result(op, lo, literal) == version_compare_result(op, probe_hi, literal)
end

function dead_version_path(path::AbstractString)
    p = replace(String(path), '\\' => '/')
    startswith(p, "src/") && return true
    startswith(p, "test/") && return true
    startswith(p, "lib/") && return true
    return false
end

function walk_dead_version!(node, bounds, src, path, added, hits)
    sides = version_compare_sides(node)
    if sides !== nothing && node_touches_added(src, node, added)
        op, literal = sides
        dead_version_compare(bounds, op, literal) &&
            push!(hits, (path, line_of(src, Int(first(byte_range(node)))), "dead-version-gate"))
    end
    for i in 1:numchildren(node)
        walk_dead_version!(node[i], bounds, src, path, added, hits)
    end
    return
end

function collect_dead_version(root, files, src_for_path; whole::Bool)
    bounds_root = isempty(root) ? repo_root() : root
    bounds = project_julia_compat_bounds(bounds_root)
    bounds === nothing && return [("Project.toml", 1, "dead-version-gate")]
    hits = Tuple{String, Int, String}[]
    paths = whole ? filter(dead_version_path, tracked_jl(root)) : collect(keys(files))
    for path in paths
        dead_version_path(path) || continue
        skipped_path(path) && continue
        endswith(path, ".jl") || continue
        whole || (isempty(added_lines(get(files, path, Hunk[]))) && continue)
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added = whole ? Set(1:(count(==('\n'), src) + 1)) : added_lines(get(files, path, Hunk[]))
        whole || (isempty(added) && continue)
        walk_dead_version!(parse_tree(src), bounds, src, path, added, hits)
    end
    return unique(hits)
end

function addprocs_kw_child_kw(node)
    st = sourcetext(node)
    occursin(r"\)\.\.\.", st) && return :splat
    kind(node) == K"=" || return nothing
    numchildren(node) >= 1 || return nothing
    id = ident_leaf(node[1])
    id === nothing && return nothing
    return Symbol(id)
end

function addprocs_call_kws(node)
    kind(node) == K"call" || return (Symbol[], false)
    call_head_name(node) == "addprocs" || return (Symbol[], false)
    has_splat = false
    keys = Symbol[]
    for i in 1:numchildren(node)
        child = node[i]
        kind(child) == K"parameters" || continue
        for j in 1:numchildren(child)
            kw = addprocs_kw_child_kw(child[j])
            kw === nothing && continue
            kw == :splat && (has_splat = true; continue)
            push!(keys, kw)
        end
    end
    return (keys, has_splat)
end

function walk_addprocs!(node, src, path, added, bad_hits, splat_hits)
    if kind(node) == K"call" && call_head_name(node) == "addprocs"
        keys, has_splat = addprocs_call_kws(node)
        line = line_of(src, Int(first(byte_range(node))))
        if has_splat && node_touches_added(src, node, added)
            push!(splat_hits, (path, line, "addprocs-kwargs-splat"))
        end
        for k in keys
            k in ADDDROCS_KW_ALLOWLIST && continue
            node_touches_added(src, node, added) || continue
            push!(bad_hits, (path, line, "addprocs-kwargs"))
        end
    end
    for i in 1:numchildren(node)
        walk_addprocs!(node[i], src, path, added, bad_hits, splat_hits)
    end
    return
end

function collect_addprocs_bad_kw(root, files, src_for_path; whole::Bool)
    bad = Tuple{String, Int, String}[]
    splat = Tuple{String, Int, String}[]
    paths = whole ? filter(library_src_path, tracked_jl(root)) : collect(keys(files))
    for path in paths
        library_src_path(path) || continue
        skipped_path(path) && continue
        endswith(path, ".jl") || continue
        whole || (isempty(added_lines(get(files, path, Hunk[]))) && continue)
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added = whole ? Set(1:(count(==('\n'), src) + 1)) : added_lines(get(files, path, Hunk[]))
        whole || (isempty(added) && continue)
        walk_addprocs!(parse_tree(src), src, path, added, bad, splat)
    end
    return unique(bad), unique(splat)
end

function collect_addprocs_kwargs_bad(root, files, src_for_path; whole::Bool)
    bad, _ = collect_addprocs_bad_kw(root, files, src_for_path; whole)
    return bad
end

function collect_addprocs_kwargs_splat(root, files, src_for_path; whole::Bool)
    _, splat = collect_addprocs_bad_kw(root, files, src_for_path; whole)
    return splat
end

function weak_assertion_hit(node, src, path, added)
    kind(node) == K"macrocall" || return false
    head = macro_head_name(node)
    head in ("test", "@test") || return false
    node_touches_added(src, node, added) || return false
    numchildren(node) >= 2 || return false
    arg = node[2]
    if sourcetext(arg) == "true" || kind(arg) == K"Bool"
        return true
    end
    if kind(arg) == K"call" && call_head_name(arg) == "isa" && numchildren(arg) >= 3
        tail = ident_leaf(arg[3])
        return tail == "Any"
    end
    if kind(arg) == K"call" && numchildren(arg) >= 3
        op = sourcetext(arg[2])
        op in ("==", "===") && return expr_same(arg[1], arg[3])
    end
    return false
end

function expr_same(node_a, node_b)
    return sourcetext(node_a) == sourcetext(node_b)
end

function weak_assertion_throws_hit(node, src, path, added)
    kind(node) == K"macrocall" || return false
    macro_head_name(node) in ("@test_throws", "test_throws") || return false
    node_touches_added(src, node, added) || return false
    numchildren(node) < 2 && return false
    arg = node[2]
    kind(arg) == K"Identifier" && sourcetext(arg) == "Exception" && return true
    return false
end

function walk_weak_assertion!(node, src, path, added, hits)
    if weak_assertion_hit(node, src, path, added) || weak_assertion_throws_hit(node, src, path, added)
        push!(hits, (path, line_of(src, Int(first(byte_range(node)))), "weak-assertion"))
    end
    for i in 1:numchildren(node)
        walk_weak_assertion!(node[i], src, path, added, hits)
    end
    return
end

function collect_weak_assertion(root, files, src_for_path; whole::Bool)
    whole && die("weak-assertion is diff-only")
    hits = Tuple{String, Int, String}[]
    for path in collect(keys(files))
        test_path(path) || continue
        skipped_path(path) && continue
        endswith(path, ".jl") || continue
        isempty(added_lines(get(files, path, Hunk[]))) && continue
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added = added_lines(get(files, path, Hunk[]))
        walk_weak_assertion!(parse_tree(src), src, path, added, hits)
    end
    return unique(hits)
end

const ADDDROCS_KW_ALLOWLIST = Set{Symbol}(
    [
        :cmdline_cookie,
        :dir,
        :enable_threaded_blas,
        :env,
        :exeflags,
        :exename,
        :lazy,
        :max_parallel,
        :multiplex,
        :shell,
        :ssh,
        :sshflags,
        :topology,
        :tunnel,
    ]
)

function tracked_jl(root::AbstractString)
    return filter(p -> endswith(p, ".jl") && !skipped_path(p), readlines(`git -C $root ls-files '*.jl'`))
end

function id_match_path(path::AbstractString)::Bool
    p = replace(String(path), '\\' => '/')
    startswith(p, "src/") && return true
    occursin(r"^lib/[^/]+/src/", p) && return true
    return occursin("/fixtures/", p)
end

function ident_leaf(node)
    k = kind(node)
    k == K"Identifier" && return sourcetext(node)
    if k == K"." && numchildren(node) >= 2
        return ident_leaf(node[numchildren(node)])
    end
    return nothing
end

function name_is_idish(s::AbstractString)::Bool
    return occursin(r"(?i)id|token|job|run|leaf|stamp|mark", s)
end

function id_match_call(node, src, path, added, hits)
    kind(node) == K"call" || return
    numchildren(node) >= 2 || return
    fname = ident_leaf(node[1])
    fname === nothing && return
    if fname in ("occursin", "startswith", "endswith", "first")
        for i in 2:numchildren(node)
            id = ident_leaf(node[i])
            id === nothing && continue
            name_is_idish(id) || continue
            node_touches_added(src, node, added) || continue
            a = line_of(src, Int(first(byte_range(node))))
            push!(hits, (path, a, "id-match"))
            return
        end
    end
    return
end

function id_match_ref(node, src, path, added, hits)
    kind(node) == K"ref" || return
    numchildren(node) >= 2 || return
    id = ident_leaf(node[1])
    id === nothing && return
    name_is_idish(id) || return
    idx = node[2]
    is_range = kind(idx) == K":" || (kind(idx) == K"call" && numchildren(idx) >= 2 && sourcetext(idx[2]) == ":")
    is_range || return
    node_touches_added(src, node, added) || return
    a = line_of(src, Int(first(byte_range(node))))
    push!(hits, (path, a, "id-match"))
    return
end

function id_match_shell_line(line::AbstractString)::Bool
    return occursin(r"case[[:space:]].*\*\"\$[A-Za-z_][A-Za-z0-9_]*\"\*", line)
end

function walk_id_match!(node, src, path, added, hits)
    id_match_call(node, src, path, added, hits)
    id_match_ref(node, src, path, added, hits)
    for i in 1:numchildren(node)
        walk_id_match!(node[i], src, path, added, hits)
    end
    return
end

function lint_file_src(path, src_for_path)
    src = src_for_path(path)
    return isempty(src) ? nothing : src
end

function collect_id_match(root, files, src_for_path; whole::Bool)
    hits = Tuple{String, Int, String}[]
    paths = whole ? filter(id_match_path, tracked_jl(root)) : collect(keys(files))
    for path in paths
        id_match_path(path) || continue
        whole || (isempty(added_lines(get(files, path, Hunk[]))) && continue)
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added = whole ? Set(1:(count(==('\n'), src) + 1)) : added_lines(get(files, path, Hunk[]))
        whole || (isempty(added) && continue)
        if whole
            for (i, line) in enumerate(split(src, '\n'; keepempty = true))
                id_match_shell_line(line) && push!(hits, (path, i, "id-match"))
            end
        else
            lines = split(src, '\n'; keepempty = true)
            for i in sort!(collect(added))
                1 <= i <= length(lines) || continue
                id_match_shell_line(lines[i]) || continue
                push!(hits, (path, i, "id-match"))
            end
        end
        endswith(path, ".jl") || continue
        walk_id_match!(parse_tree(src), src, path, added, hits)
    end
    return unique(hits)
end

function process_builder_name(node)
    n = defined_function_name(node)
    n === nothing && return false
    return n == "_pkill_pattern!"
end

function walk_process!(node, src, path, added, in_builder, hits)
    if process_builder_name(node)
        for i in 1:numchildren(node)
            walk_process!(node[i], src, path, added, true, hits)
        end
        return
    end
    st = sourcetext(node)
    if !in_builder && kind(node) in (K"vect", K"ref", K"string", K"String")
        if occursin(r"(?i)(?<![A-Za-z])(pkill|pgrep)(?![A-Za-z])", st) && node_touches_added(src, node, added)
            a = line_of(src, Int(first(byte_range(node))))
            push!(hits, (path, a, "process-pattern"))
        end
    end
    if kind(node) in (K"string", K"String") && occursin(r"\[[a-zA-Z]\]", st) &&
            node_touches_added(src, node, added)
        a = line_of(src, Int(first(byte_range(node))))
        push!(hits, (path, a, "process-pattern"))
    end
    for i in 1:numchildren(node)
        walk_process!(node[i], src, path, added, in_builder, hits)
    end
    return
end

function collect_process_pattern(root, files, src_for_path; whole::Bool)
    hits = Tuple{String, Int, String}[]
    paths = whole ? tracked_jl(root) : collect(keys(files))
    for path in paths
        skipped_path(path) && continue
        endswith(path, ".jl") || continue
        p = replace(path, '\\' => '/')
        startswith(p, "src/") || occursin(r"^lib/[^/]+/src/", p) || continue
        whole || (isempty(added_lines(get(files, path, Hunk[]))) && continue)
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added_set = whole ? Set(1:(count(==('\n'), src) + 1)) : added_lines(get(files, path, Hunk[]))
        whole || (isempty(added_set) && continue)
        walk_process!(parse_tree(src), src, path, added_set, false, hits)
    end
    return unique(hits)
end

function lock_create_hits(src::AbstractString, path::AbstractString, added)
    hits = Tuple{String, Int, String}[]
    lines = split(src, '\n'; keepempty = true)
    for (i, line) in enumerate(lines)
        m = match(r"isfile\(([^)]+)\)", line)
        m === nothing && continue
        v = strip(m.captures[1])
        occursin(r"(?i)lock|pid", v) || continue
        last = min(i + 40, length(lines))
        for j in (i + 1):last
            occursin(Regex("write\\(\\s*\\Q" * v * "\\E\\s*,"), lines[j]) || continue
            (i in added || j in added) || continue
            push!(hits, (path, i, "lock-create"))
            break
        end
    end
    return hits
end

function collect_lock_create(root, files, src_for_path; whole::Bool)
    hits = Tuple{String, Int, String}[]
    paths = whole ? tracked_jl(root) : collect(keys(files))
    for path in paths
        skipped_path(path) && continue
        endswith(path, ".jl") || continue
        whole || (isempty(added_lines(get(files, path, Hunk[]))) && continue)
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added = whole ? Set(1:(count(==('\n'), src) + 1)) : added_lines(get(files, path, Hunk[]))
        whole || (isempty(added) && continue)
        append!(hits, lock_create_hits(src, path, added))
    end
    return unique(hits)
end

function env_default_src_path(path::AbstractString)::Bool
    p = replace(String(path), '\\' => '/')
    startswith(p, "src/") && return true
    return occursin(r"^lib/[^/]+/src/", p)
end

function env_default_line_hit(line::AbstractString)::Bool
    occursin(r"something\(\s*tryparse\s*\(", line) && return true
    occursin(r"tryparse\s*\([^\n]*\)\s*===\s*nothing\s*&&\s*return\s+\S", line) && return true
    occursin(r"tryparse\s*\([^\n]*\)\s*===\s*nothing\s*\?\s*\S", line) && return true
    occursin(r"get\(\s*ENV\s*,\s*\"[^\"]+\"\s*,\s*\"[^\"]+\"\s*\)", line) && return true
    return false
end

function collect_env_default(root, files, src_for_path; whole::Bool)
    hits = Tuple{String, Int, String}[]
    paths = whole ? filter(env_default_src_path, tracked_jl(root)) : collect(keys(files))
    for path in paths
        env_default_src_path(path) || continue
        whole || (isempty(added_lines(get(files, path, Hunk[]))) && continue)
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added = whole ? Set(1:(count(==('\n'), src) + 1)) : added_lines(get(files, path, Hunk[]))
        whole || (isempty(added) && continue)
        lines = split(src, '\n'; keepempty = true)
        for i in sort!(collect(added))
            1 <= i <= length(lines) || continue
            env_default_line_hit(lines[i]) || continue
            push!(hits, (path, i, "env-default"))
        end
    end
    return unique(hits)
end

function invalid_env_literal(s::AbstractString)::Bool
    s == "0" && return true
    s == "-1" && return true
    isempty(s) && return false
    return tryparse(Float64, s) === nothing
end

function test_path(path::AbstractString)::Bool
    p = replace(String(path), '\\' => '/')
    startswith(p, "test/") && return true
    return occursin(r"^lib/[^/]+/test/", p)
end

function collect_env_default_test(root, files, src_for_path; whole::Bool)
    hits = Tuple{String, Int, String}[]
    paths = whole ? filter(test_path, tracked_jl(root)) : collect(keys(files))
    for path in paths
        test_path(path) || continue
        endswith(path, ".jl") || continue
        whole || (isempty(added_lines(get(files, path, Hunk[]))) && continue)
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added = whole ? Set(1:(count(==('\n'), src) + 1)) : added_lines(get(files, path, Hunk[]))
        whole || (isempty(added) && continue)
        lines = split(src, '\n'; keepempty = true)
        i = 1
        while i <= length(lines)
            line = lines[i]
            m = match(r"withenv\([^)]*\"([^\"]+)\"\s*=>\s*\"([^\"]*)\"", line)
            if m !== nothing && invalid_env_literal(m.captures[2]) && i in added
                has_throws = false
                has_eq = false
                j = i
                while j <= length(lines)
                    occursin("@test_throws", lines[j]) && (has_throws = true)
                    occursin(r"@test\b[^=]*==", lines[j]) && (has_eq = true)
                    occursin(r"\bend\b", lines[j]) && j > i && break
                    j += 1
                    j - i > 40 && break
                end
                if has_eq && !has_throws
                    push!(hits, (path, i, "env-default"))
                end
            end
            i += 1
        end
    end
    return unique(hits)
end

function swallowed_catch_hit(src::AbstractString, node)::Bool
    kind(node) == K"catch" || return false
    catch_body_log_only(node) && return true
    st = strip(sourcetext(node))
    body = replace(st, r"^catch(?:\s+\w+)?" => "")
    body = strip(body)
    body = replace(body, r"^\w+\s+isa\s+InterruptException\s*&&\s*rethrow\(\)\s*" => "")
    body = strip(body)
    isempty(body) && return true
    body == "nothing" && return true
    occursin(r"^return\s+\S+$", body) && return true
    lines = [strip(l) for l in eachsplit(body, '\n'; keepempty = false)]
    !isempty(lines) && all(l -> isempty(l) || startswith(l, "#"), lines) && return true
    !isempty(lines) && all(
        l ->
        isempty(l) || startswith(l, "#") || occursin(r"^@(warn|error|info|debug)\b", l) ||
            occursin(r"^println\s*\(\s*stderr", l),
        lines,
    ) && return true
    return catch_body_log_only(node)
end

function walk_catch!(node, src, path, added, hits)
    if kind(node) == K"catch" && node_touches_added(src, node, added) && swallowed_catch_hit(src, node)
        a = line_of(src, Int(first(byte_range(node))))
        push!(hits, (path, a, "swallowed-catch"))
    end
    for i in 1:numchildren(node)
        walk_catch!(node[i], src, path, added, hits)
    end
    return
end

function collect_swallowed_catch(root, files, src_for_path; whole::Bool)
    hits = Tuple{String, Int, String}[]
    paths = whole ? tracked_jl(root) : collect(keys(files))
    for path in paths
        skipped_path(path) && continue
        startswith(replace(path, '\\' => '/'), ".github/") && continue
        endswith(path, ".jl") || continue
        whole || (isempty(added_lines(get(files, path, Hunk[]))) && continue)
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added = whole ? Set(1:(count(==('\n'), src) + 1)) : added_lines(get(files, path, Hunk[]))
        whole || (isempty(added) && continue)
        walk_catch!(parse_tree(src), src, path, added, hits)
    end
    return unique(hits)
end

function loop_skip_line(line::AbstractString)::Bool
    return occursin(r"==\s*\"[^\"]+\"\s*&&\s*continue", line)
end

function loop_skip_reason(src, line::Int)::Bool
    notes = join(comments_on(src, line, line), "\n")
    isempty(issue_numbers(notes)) || return true
    return occursin(r"\"[^\"]+\"", notes)
end

function is_string_eq_cond(node)::Bool
    while kind(node) == K"parens" && numchildren(node) >= 1
        node = node[1]
    end
    kind(node) == K"call" || return false
    numchildren(node) >= 3 || return false
    sourcetext(node[2]) in ("==", "===") || return false
    a, b = node[1], node[3]
    return kind(a) in (K"string", K"String") || kind(b) in (K"string", K"String")
end

function scan_then_continues!(node, src, path, added, if_line, hits)
    k = kind(node)
    k in (K"if", K"for", K"while") && return
    if k == K"continue"
        cl = line_of(src, Int(first(byte_range(node))))
        (cl in added || if_line in added) || return
        loop_skip_reason(src, cl) && return
        loop_skip_reason(src, if_line) && return
        push!(hits, (path, cl, "skip-reasons"))
        return
    end
    for i in 1:numchildren(node)
        scan_then_continues!(node[i], src, path, added, if_line, hits)
    end
    return
end

function walk_if_continue!(node, src, path, added, hits)
    if kind(node) == K"if" && numchildren(node) >= 2 && is_string_eq_cond(node[1])
        if_line = line_of(src, Int(first(byte_range(node))))
        scan_then_continues!(node[2], src, path, added, if_line, hits)
    end
    for i in 1:numchildren(node)
        walk_if_continue!(node[i], src, path, added, hits)
    end
    return
end

function collect_loop_skip(root, files, src_for_path; whole::Bool)
    hits = Tuple{String, Int, String}[]
    paths = whole ? filter(test_path, tracked_jl(root)) : collect(keys(files))
    for path in paths
        test_path(path) || continue
        endswith(path, ".jl") || continue
        whole || (isempty(added_lines(get(files, path, Hunk[]))) && continue)
        src = lint_file_src(path, src_for_path)
        src === nothing && continue
        added = whole ? Set(1:(count(==('\n'), src) + 1)) : added_lines(get(files, path, Hunk[]))
        whole || (isempty(added) && continue)
        lines = split(src, '\n'; keepempty = true)
        for i in sort!(collect(added))
            1 <= i <= length(lines) || continue
            loop_skip_line(lines[i]) || continue
            loop_skip_reason(src, i) && continue
            push!(hits, (path, i, "skip-reasons"))
        end
        endswith(path, ".jl") && walk_if_continue!(parse_tree(src), src, path, added, hits)
    end
    return unique(hits)
end

function report_hits(hits)
    reasons = Dict(
        "id-match" => "substring or slice compare on an id-like name",
        "process-pattern" => "pkill or pgrep pattern",
        "lock-create" => "isfile then write on a lock or pid path",
        "env-default" => "fallback for a missing env value",
        "swallowed-catch" => "catch body drops the error",
        "skip-reasons" => "continue without a reason",
        "pr-refs" => "pull request or lockstep reference",
        "ban-cd" => "cd() changes process working directory in library code",
        "ban-global" => "global statement or mutable module-level binding",
        "ban-const-bake" => "const initializer bakes runtime state into precompile",
        "ban-init-sidefx" => "forbidden side effect in __init__ or precompile workload",
        "ban-assert" => "@assert may be disabled at run time",
        "invokelatest" => "invokelatest or invoke_in_world call",
        "env-write" => "mutation of process ENV",
        "kwargs-splat" => "function accepts kwargs... (unknown keywords pass silently)",
        "ban-exit" => "exit() outside CLI entry-point allowlist",
        "dead-version-gate" => "VERSION compare is constant on julia compat",
        "addprocs-kwargs" => "addprocs keyword not in Distributed allowlist",
        "addprocs-kwargs-splat" => "unverifiable kwargs splat passed to addprocs",
        "weak-assertion" => "vague or tautological test assertion",
    )
    n = 0
    for (path, line, rule) in hits
        why = get(reasons, rule, "")
        msg = isempty(why) ? rule : "$(rule): $(why)"
        println(stderr, "lint: $(path):$(line): $(msg)")
        n += 1
    end
    return n
end

function lint_added(root, files, src_for_path, collect_fn)
    return report_hits(collect_fn(root, files, src_for_path; whole = false))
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

function lint_id_match(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_id_match)
end

function lint_process_pattern(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_process_pattern)
end

function lint_lock_create(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_lock_create)
end

function lint_env_default(root, files, src_for_path)
    n = lint_added(root, files, src_for_path, collect_env_default)
    n += lint_added(root, files, src_for_path, collect_env_default_test)
    return n
end

function lint_swallowed_catch(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_swallowed_catch)
end

function lint_ban_cd(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_ban_cd)
end

function lint_ban_global(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_ban_global)
end

function lint_ban_const_bake(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_ban_const_bake)
end

function lint_ban_init_sidefx(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_ban_init_sidefx)
end

function lint_ban_assert(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_ban_assert)
end

function lint_invokelatest(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_invokelatest)
end

function lint_env_write(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_env_write)
end

function lint_kwargs_splat(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_kwargs_splat)
end

function lint_ban_exit(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_ban_exit)
end

function lint_dead_version(root, files, src_for_path)
    return lint_added(root, files, src_for_path, collect_dead_version)
end

function lint_addprocs_kwargs(root, files, src_for_path)
    bad_add, splat_add = collect_addprocs_bad_kw(root, files, src_for_path; whole = false)
    return report_hits(bad_add) + report_hits(splat_add)
end

function lint_weak_assertion(root, files, src_for_path)
    return report_hits(collect_weak_assertion(root, files, src_for_path; whole = false))
end

# Product safety lints. CI runs these in the `safety-lint` job.
const SAFETY_LINT_NAMES = (
    "ssh-argv",
    "id-match",
    "process-pattern",
    "lock-create",
    "env-default",
    "swallowed-catch",
    "ban-cd",
    "ban-global",
    "ban-const-bake",
    "ban-init-sidefx",
    "ban-exit",
    "runtests",
    "weak-assertion",
)

# Other lints. CI runs these in the `gate` job.
const OTHER_LINT_NAMES = (
    "skip-reasons",
    "stdlib-compat",
    "drive-hooks",
    "aqua-run",
    "ban-assert",
    "invokelatest",
    "env-write",
    "kwargs-splat",
    "dead-version-gate",
    "addprocs-kwargs",
)

const LINT_SETS = Dict(
    "safety" => SAFETY_LINT_NAMES,
    "other" => OTHER_LINT_NAMES,
    "all" => (SAFETY_LINT_NAMES..., OTHER_LINT_NAMES...),
)

function lint_diff_mode(mode, root, files, src_for)
    mode == "skip-reasons" && return lint_skips(root, files, src_for)
    mode == "ssh-argv" && return lint_ssh_argv(root, files, src_for)
    mode == "drive-hooks" && return lint_drive_hooks(root, files, src_for)
    mode == "aqua-run" && return lint_aqua_run(files, src_for)
    mode == "id-match" && return lint_id_match(root, files, src_for)
    mode == "process-pattern" && return lint_process_pattern(root, files, src_for)
    mode == "lock-create" && return lint_lock_create(root, files, src_for)
    mode == "env-default" && return lint_env_default(root, files, src_for)
    mode == "swallowed-catch" && return lint_swallowed_catch(root, files, src_for)
    mode == "ban-cd" && return lint_ban_cd(root, files, src_for)
    mode == "ban-global" && return lint_ban_global(root, files, src_for)
    mode == "ban-const-bake" && return lint_ban_const_bake(root, files, src_for)
    mode == "ban-init-sidefx" && return lint_ban_init_sidefx(root, files, src_for)
    mode == "ban-assert" && return lint_ban_assert(root, files, src_for)
    mode == "invokelatest" && return lint_invokelatest(root, files, src_for)
    mode == "env-write" && return lint_env_write(root, files, src_for)
    mode == "kwargs-splat" && return lint_kwargs_splat(root, files, src_for)
    mode == "ban-exit" && return lint_ban_exit(root, files, src_for)
    mode == "dead-version-gate" && return lint_dead_version(root, files, src_for)
    mode == "addprocs-kwargs" && return lint_addprocs_kwargs(root, files, src_for)
    mode == "weak-assertion" && return lint_weak_assertion(root, files, src_for)
    return die("unknown mode $(mode)")
end

function lint_set(root, names)
    files = parse_diff(git_diff(root))
    src_for = diff_source(root)
    n = 0
    for mode in names
        n += if mode == "stdlib-compat"
            lint_stdlib_compat(root)
        elseif mode == "runtests"
            lint_runtests(root)
        else
            lint_diff_mode(mode, root, files, src_for)
        end
    end
    n == 0 || exit(1)
    return 0
end

function main(args)
    if length(args) >= 1 && args[1] == "removed-names"
        extra = length(args) >= 2 ? args[2] : ""
        lint_removed_names(repo_root(), extra) == 0 || exit(1)
        return 0
    end
    if length(args) != 1
        die("usage: diff_lint.jl <all|safety|other|<one mode>|doc-touch|docs-static|self-test|removed-names>")
    end
    mode = args[1]
    mode == "self-test" && return self_test()
    root = repo_root()
    haskey(LINT_SETS, mode) && return lint_set(root, LINT_SETS[mode])
    if mode == "runtests"
        lint_runtests(root) == 0 || exit(1)
        return 0
    elseif mode == "doc-touch"
        println(doc_touch(root) ? "yes" : "no")
        return 0
    elseif mode == "docs-static"
        docs_static(root) == 0 || exit(1)
        return 0
    elseif mode == "stdlib-compat"
        lint_stdlib_compat(root) == 0 || exit(1)
        return 0
    end
    files = parse_diff(git_diff(root))
    src_for = diff_source(root)
    n = lint_diff_mode(mode, root, files, src_for)
    n == 0 || exit(1)
    return 0
end

if abspath(PROGRAM_FILE) == @__FILE__
    main(ARGS)
end
