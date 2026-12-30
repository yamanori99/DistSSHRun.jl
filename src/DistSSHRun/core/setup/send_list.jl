# Tar pull helpers and the git send list (`git_send_list`).


const _TAR_PULL_ALL = "using Tar; Tar.create(ARGS[1], stdout)"

# NUL-separated relative paths arrive on stdin. Parents of a wanted path stay
# so Tar can reach the file. Unwanted siblings are left out of the archive.
const _TAR_PULL_FILTERED = """
using Tar
root = ARGS[1]
wanted = Set{String}()
for part in split(read(stdin, String), '\\0')
    isempty(part) || push!(wanted, part)
end
parents = Set{String}()
for w in wanted
    parts = split(w, '/')
    for i in 1:(length(parts) - 1)
        push!(parents, join(parts[1:i], '/'))
    end
end
function keep(path)
    rel = replace(relpath(path, root), '\\\\' => '/')
    rel == "." && return true
    return rel in wanted || rel in parents
end
Tar.create(keep, root, stdout)
"""

"""POSIX remote `julia -e` using stdlib Tar only; does not write compiled modules.

A subshell unsets `JULIA_PROJECT`, sets `JULIA_LOAD_PATH=@stdlib`, and sets
`JULIA_DEPOT_PATH` empty so 1.14+ does not write `cache/` under the default
depot. Do not pass the Julia path to `env`: a path that contains `=` would be
an `env` assignment.
"""
function _remote_stdlib_julia_e(
        julia_bin::AbstractString,
        expr::AbstractString;
        args::Vector{String} = String[],
    )::String
    jb = _remote_julia_path_sh(julia_bin)
    parts = String[
        jb,
        "--startup-file=no",
        "--compiled-modules=existing",
        "-e",
        posix_quote(expr),
    ]
    if !isempty(args)
        push!(parts, "--")
        append!(parts, args)
    end
    inner = join(parts, " ")
    return "(unset JULIA_PROJECT; JULIA_DEPOT_PATH= JULIA_LOAD_PATH=@stdlib exec $(inner))"
end

"""Remote Julia that writes a Tar of `remote_dir` to stdout.

`filtered` reads the relative paths from stdin. File modes are not in the
archive: Tar stores `0644`, or `0755` when the file is executable.
"""
function _remote_tar_create_sh(
        julia_bin::AbstractString,
        remote_dir::AbstractString;
        filtered::Bool = false,
    )::String
    q = _remote_shell_path_word(remote_dir)
    body = filtered ? _TAR_PULL_FILTERED : _TAR_PULL_ALL
    return _remote_stdlib_julia_e(julia_bin, body; args = String[q])
end

"""Pinned remote Julia for a Tar pull. `spec` is `--julia` or auto-detect."""
function _pull_remote_julia(
        host::AbstractString,
        spec::Union{Nothing, AbstractString},
    )::String
    found = pin_remote_julia(String(host), spec)
    found === nothing && throw(
        ArgumentError("Julia not found on remote host $(host) (auto-detect failed)"),
    )
    return found
end

function _finish_extracted_tree!(dest::AbstractString; allow_external_symlinks::Bool = false)
    DistSSHShip.assert_extracted_tree_contained!(
        dest; allow_external_symlinks = allow_external_symlinks,
    )
    root = canonical_local_path(dest)
    for (dir, _, files) in walkdir(root)
        for name in files
            path = joinpath(dir, name)
            islink(path) || touch(path)
        end
    end
    return nothing
end

function _extracted_rel_paths(root::AbstractString)::Vector{String}
    rels = String[]
    for (dir, dirs, files) in walkdir(root)
        for name in dirs
            path = joinpath(dir, name)
            islink(path) && push!(rels, relpath(path, root))
        end
        if dir != root && isempty(dirs) && isempty(files) && !islink(dir)
            push!(rels, relpath(dir, root))
        end
        for name in files
            push!(rels, relpath(joinpath(dir, name), root))
        end
    end
    return rels
end

function _collected_is_real_dir(path::AbstractString)::Bool
    return isdir(path) && !islink(path)
end

"""Copy one extracted path. A file must not replace a local directory."""
function _copy_collected_path!(src::AbstractString, dest::AbstractString)
    if ispath(dest) || islink(dest)
        src_dir = _collected_is_real_dir(src)
        dest_dir = _collected_is_real_dir(dest)
        if src_dir != dest_dir
            throw(
                ArgumentError(
                    "collect refuses to replace a local $(dest_dir ? "directory" : "file") with a remote $(src_dir ? "directory" : "file"): $dest",
                ),
            )
        end
    end
    if _collected_is_real_dir(src)
        mkpath(dest)
        return nothing
    end
    parent = dirname(dest)
    parent == dest || mkpath(parent)
    cp(src, dest; force = true, follow_symlinks = false)
    islink(dest) || touch(dest)
    return nothing
end

"""Copy extracted relative paths into `local_root`. A symlink parent that leaves the root is refused.

`place(src, rel)` copies in place of the plain copy, which replaces a local file.
"""
function _copy_pulled_rels!(
        tmp::AbstractString,
        local_root::AbstractString,
        rels::AbstractVector{<:AbstractString};
        place = nothing,
    )
    refused = String[]
    repositories = String[]
    for rel in rels
        src = joinpath(tmp, rel)
        ispath(src) || islink(src) || continue
        _collect_dest_escapes_root(local_root, rel) && throw(
            ArgumentError("collect path escapes $local_root: $rel"),
        )
        repository = _dest_repository(local_root, rel)
        if repository !== nothing
            push!(refused, String(rel))
            push!(repositories, repository)
            continue
        end
        if place === nothing
            _copy_collected_path!(src, joinpath(local_root, rel))
        else
            place(src, rel)
        end
    end
    isempty(refused) || throw(
        ArgumentError(
            "$(length(refused)) file(s) were not copied, such as $(repr(first(refused))): " *
                "$(join(unique!(repositories), ", ")) is a git repository on this machine. Collect into another folder.",
        ),
    )
    return nothing
end

"""Same key for names that some disk can take for one file (letter case, Unicode form)."""
function _one_file_key(name::AbstractString)::String
    isvalid(name) || return String(name)
    return Unicode.normalize(name; casefold = true, compose = true)
end

"""True when the disk of `dir` takes `a` and `b` for one file. Asks the disk with a temporary file."""
function _one_file_on_disk(dir::AbstractString, a::AbstractString, b::AbstractString)::Bool
    a == b && return true
    _one_file_key(a) == _one_file_key(b) || return false
    mkpath(dir)
    probe = mktempdir(dir; prefix = ".distssh-names-")
    try
        mkpath(dirname(joinpath(probe, a)))
        touch(joinpath(probe, a))
        return ispath(joinpath(probe, b))
    finally
        rm(probe; force = true, recursive = true)
    end
end

"""Throw when the disk of `dir` takes two of `names` for one file: the later one would replace the other."""
function _refuse_one_file_names(names::Vector{String}, host::AbstractString, dir::AbstractString)
    seen = Dict{String, String}()
    for name in names
        first_name = get!(seen, _one_file_key(name), name)
        first_name == name && continue
        _one_file_on_disk(dir, first_name, name) || continue
        throw(
            ArgumentError(
                "$(repr(first_name)) and $(repr(name)) on $host are one file on this machine's disk. " *
                    "Nothing was copied, both are still on $host. Write them under names that differ in more than letter case.",
            ),
        )
    end
    return nothing
end

"""Extract the tree of `host` into the empty `dest`. Returns the git repositories that were removed from it."""
function _extract_remote_tar!(
        host::AbstractString,
        remote_dir::AbstractString,
        dest::AbstractString;
        julia_bin::AbstractString,
        rels::Union{Nothing, AbstractVector{<:AbstractString}} = nothing,
        allow_external_symlinks::Bool = false,
    )::Vector{String}
    mkpath(dest)
    isempty(readdir(dest)) || throw(ArgumentError("tar extract dest is not empty: $dest"))
    blob_dir = mktempdir()
    blob = joinpath(blob_dir, "pull.tar")
    try
        filtered = rels !== nothing
        inner = _remote_tar_create_sh(julia_bin, remote_dir; filtered = filtered)
        err = IOBuffer()
        cmd = _host_sync_remote_shell_cmd(String(host), inner; forward_stdin = filtered)
        list = IOBuffer()
        if filtered
            for rel in rels
                occursin('\0', rel) && throw(ArgumentError("collect path contains NUL: $(repr(rel))"))
                write(list, String(rel), '\0')
            end
            seekstart(list)
        end
        proc = run(
            pipeline(ignorestatus(cmd); stdin = filtered ? list : devnull, stdout = blob, stderr = err);
            wait = true,
        )
        DistSSHBase.shell_status(proc) == 0 || throw(
            ArgumentError("tar pull failed on $(host): $(strip(String(take!(err))))"),
        )
        _refuse_one_file_names(String[h.path for h in Tar.list(blob) if h.type !== :directory], host, dest)
        Tar.extract(blob, dest)
        # Here, and not on the host, so that it holds for every way to collect.
        removed = _remove_git_from_results!(dest)
        _finish_extracted_tree!(dest; allow_external_symlinks = allow_external_symlinks)
        return removed
    finally
        rm(blob_dir; force = true, recursive = true)
    end
end

"""Those of `rels` that are not in the folder `dir`."""
function _missing_rels(dir::AbstractString, rels::AbstractVector{<:AbstractString})::Vector{String}
    return String[rel for rel in rels if !ispath(joinpath(dir, rel)) && !islink(joinpath(dir, rel))]
end

"""Throw when files that `host` listed did not arrive. A count of listed files alone would say that all is well."""
function _require_arrived(
        rels::AbstractVector{<:AbstractString},
        missing_rels::Vector{String},
        host::AbstractString,
        remote_dir::AbstractString,
    )
    isempty(missing_rels) && return nothing
    most = 5
    shown = join((repr(rel) for rel in first(missing_rels, most)), ", ")::String
    more = length(missing_rels) > most ? ", and $(length(missing_rels) - most) more" : ""
    throw(
        ArgumentError(
            "$(length(missing_rels)) of $(length(rels)) file(s) listed in $remote_dir on $host did not arrive: $shown$more",
        ),
    )
end

"""Copy `rels` from a remote tree. The archive contains those paths only.

Extract lands in an empty directory. Remote mtimes are not kept. Modes are
`0644`, or `0755` when the remote file is executable. Throws when one of `rels`
did not arrive, after the others are copied. A git repository is not copied; its
paths are added to `left_out`. Returns the number of copied paths.
"""
function _pull_tar_rels!(
        host::AbstractString,
        remote_dir::AbstractString,
        local_root::AbstractString,
        rels::AbstractVector{<:AbstractString};
        julia_bin::AbstractString,
        allow_external_symlinks::Bool = false,
        place = nothing,
        left_out::Vector{String} = String[],
    )::Int
    isempty(rels) && return 0
    tmp = mktempdir()
    try
        removed = _extract_remote_tar!(
            host, remote_dir, tmp;
            julia_bin = julia_bin,
            rels = rels,
            allow_external_symlinks = allow_external_symlinks,
        )
        append!(left_out, removed)
        wanted = _without_removed(rels, removed)
        _refuse_one_file_names(wanted, host, local_root)
        _copy_pulled_rels!(tmp, local_root, wanted; place = place)
        _require_arrived(wanted, _missing_rels(tmp, wanted), host, remote_dir)
        return length(wanted)
    finally
        rm(tmp; force = true, recursive = true)
    end
end

"""Copy the tree `remote_dir`. Returns the copied paths. `left_out` as in [`_pull_tar_rels!`](@ref)."""
function _pull_tar_tree!(
        host::AbstractString,
        remote_dir::AbstractString,
        local_root::AbstractString;
        julia_bin::AbstractString,
        allow_external_symlinks::Bool = false,
        drop_rels::AbstractVector{<:AbstractString} = String[],
        left_out::Vector{String} = String[],
    )
    tmp = mktempdir()
    try
        removed = _extract_remote_tar!(
            host, remote_dir, tmp;
            julia_bin = julia_bin,
            allow_external_symlinks = allow_external_symlinks,
        )
        append!(left_out, removed)
        drop = Set(String.(drop_rels))
        rels = String[r for r in _extracted_rel_paths(tmp) if !(r in drop)]
        _refuse_one_file_names(String.(rels), host, local_root)
        _copy_pulled_rels!(tmp, local_root, rels)
        return rels
    finally
        rm(tmp; force = true, recursive = true)
    end
end

"""Those of `rels` that are not one of `removed` or below one."""
function _without_removed(rels::AbstractVector{<:AbstractString}, removed::Vector{String})::Vector{String}
    return String[rel for rel in rels if !any(r -> rel == r || startswith(rel, r * "/"), removed)]
end

function _join_send_rel(prefix::AbstractString, rel::AbstractString)::String
    p = String(prefix)
    r = String(rel)
    isempty(p) && return r
    return p * "/" * r
end

function _send_rel_excluded(rel::AbstractString)::Bool
    r = replace(String(rel), '\\' => '/')
    parts = split(r, '/')
    return ".git" in parts || any(DistSSHBase.is_local_state_dir_name, parts)
end

"""`git ls-files -z` records. Throws when git fails (after missing-tool checks)."""
function _git_ls_files_z(dir::AbstractString, args::Vector{String})::Vector{String}
    err_buf = IOBuffer()
    try
        raw = read(
            pipeline(_git_cmd(vcat(["-C", String(dir), "ls-files", "-z"], args)); stderr = err_buf),
            String,
        )
        return String[s for s in split(raw, '\0') if !isempty(s)]
    catch e
        _rethrow_missing_host_tool(e)
        detail = strip(String(take!(err_buf)))
        msg = isempty(detail) ? "git ls-files failed in $dir" : "git ls-files failed in $dir:\n$detail"
        error(msg)
    end
end

function _git_submodule_paths(dir::AbstractString)::Set{String}
    found = Set{String}()
    for rec in _git_ls_files_z(dir, ["-s"])
        startswith(rec, "160000 ") || continue
        tab = findfirst('\t', rec)
        tab === nothing && continue
        push!(found, rec[(tab + 1):end])
    end
    return found
end

function _reject_newline_send_path(rel::AbstractString)
    occursin('\n', rel) || return nothing
    throw(
        ArgumentError(
            "cannot ship a path that contains a newline ($(repr(rel))). Rename it and retry.",
        )
    )
end

function _reject_backslash_send_path(rel::AbstractString)
    occursin('\\', rel) || return nothing
    throw(
        ArgumentError(
            "cannot ship a path that contains a backslash ($(repr(rel))). " *
                "DistSSHRun reads '\\' as a path separator, so the file would be dropped or mis-ignored. " *
                "Rename it (for example mv $(repr(rel)) $(repr(replace(rel, '\\' => '_')))) and retry.",
        ),
    )
end

function _throw_broken_gitlink!(
        parent::AbstractString,
        rel::AbstractString,
        sub_dir::AbstractString,
    )
    parent_c = canonical_local_path(parent)
    git_meta = joinpath(sub_dir, ".git")
    meta_line = isfile(git_meta) ? strip(read(git_meta, String)) : ""
    qparent = posix_quote(parent_c)
    throw(
        ArgumentError(
            "submodule '$(rel)' in $parent_c is not initialized or its .git is broken ($meta_line). " *
                "Run: git -C $qparent submodule update --init $(rel)",
        ),
    )
end

function _ensure_gitlink_resolved!(parent::AbstractString, rel::AbstractString)
    sub_dir = joinpath(parent, rel)
    try
        git_work_tree(sub_dir) isa String && return nothing
    catch e
        e isa ArgumentError || rethrow()
        msg = sprint(showerror, e)
        occursin("submodule '", msg) && rethrow()
        occursin("dubious ownership", msg) && rethrow()
        isfile(joinpath(sub_dir, ".git")) || rethrow()
        _throw_broken_gitlink!(parent, rel, sub_dir)
    end
    isfile(joinpath(sub_dir, ".git")) && _throw_broken_gitlink!(parent, rel, sub_dir)
    throw(
        ArgumentError(
            "git work tree for $(repr(rel)) under $(canonical_local_path(parent)) could not be resolved",
        ),
    )
end

"""`git check-ignore -v -z` records: source, line, pattern, pathname."""
function _parse_check_ignore_verbose(
        raw::AbstractString,
    )::Vector{@NamedTuple{source::String, line::String, pattern::String, path::String}}
    parts = split(String(raw), '\0'; keepempty = true)
    if !isempty(parts) && isempty(last(parts))
        pop!(parts)
    end
    recs = @NamedTuple{source::String, line::String, pattern::String, path::String}[]
    i = 1
    n = length(parts)
    while i + 3 <= n
        pattern = String(parts[i + 2])
        path = replace(String(parts[i + 3]), '\\' => '/')
        push!(
            recs,
            (source = String(parts[i]), line = String(parts[i + 1]), pattern = pattern, path = path),
        )
        i += 4
    end
    i <= n && error("git check-ignore returned a truncated record")
    return recs
end

function _info_exclude_source(source::AbstractString)::Bool
    s = replace(String(source), '\\' => '/')
    return s == ".git/info/exclude" || endswith(s, "/.git/info/exclude")
end

"""True when every failed process in `e` exited 1 (`check-ignore`: no match)."""
function _check_ignore_no_match(e)::Bool
    e isa ProcessFailedException || return false
    saw_one = false
    for proc in e.procs
        process_exited(proc) || return false
        code = DistSSHBase.shell_status(proc)
        code == 0 && continue
        code == 1 || return false
        saw_one = true
    end
    return saw_one
end

"""
`check-ignore -v --stdin -z` for `rels`, with `core.excludesFile` cleared.

Paths are checked without a trailing slash so `output/*` does not ignore
`output` while `build/` still ignores `build`. Exit 1 and empty stderr means
no match. Any other failure is an error, even when stderr is empty. `-n`
also prints paths that matched nothing (empty source).
"""
function _git_check_ignore_records(
        dir::AbstractString,
        rels::Vector{String};
        nonmatching::Bool = false,
    )::Vector{@NamedTuple{source::String, line::String, pattern::String, path::String}}
    isempty(rels) && return @NamedTuple{source::String, line::String, pattern::String, path::String}[]
    return mktemp() do path, io
        for rel in rels
            r = replace(String(rel), '\\' => '/')
            r = String(chopsuffix(r, "/"))
            isempty(r) && continue
            write(io, r)
            write(io, UInt8(0))
        end
        close(io)
        out_buf = IOBuffer()
        err_buf = IOBuffer()
        args = String["-C", String(dir), "-c", "core.excludesFile=", "check-ignore", "-v"]
        nonmatching && push!(args, "-n")
        push!(args, "--stdin", "-z")
        try
            run(
                pipeline(
                    _git_cmd(args);
                    stdin = path,
                    stdout = out_buf,
                    stderr = err_buf,
                )
            )
        catch e
            _rethrow_missing_host_tool(e)
            detail = strip(String(take!(err_buf)))
            # Exit 1 is check-ignore's "nothing matched", not a failed command.
            no_match = _check_ignore_no_match(e) && isempty(detail)
            if !no_match
                msg = isempty(detail) ?
                    "git check-ignore failed in $dir" :
                    "git check-ignore failed in $dir:\n$detail"
                error(msg)
            end
        end
        return _parse_check_ignore_verbose(String(take!(out_buf)))
    end
end

"""
Paths in `rels` that a `.gitignore` ignores.

`core.excludesFile` is cleared. A match from `.git/info/exclude` is kept in
the send list, matching `ls-files --exclude-per-directory=.gitignore`.
`check-ignore -v` still prints a path whose last pattern starts with `!`.
That path is not ignored.
"""
function _git_check_ignore_set(dir::AbstractString, rels::Vector{String})::Set{String}
    ignored = Set{String}()
    for rec in _git_check_ignore_records(dir, rels)
        _info_exclude_source(rec.source) && continue
        isempty(rec.source) && continue
        isempty(rec.path) && continue
        startswith(rec.pattern, "!") && continue
        push!(ignored, rec.path)
    end
    return ignored
end

"""True when `source` is a `.gitignore` in a parent of `send_dir`."""
function _gitignore_source_above(
        work_tree::AbstractString,
        send_dir::AbstractString,
        source::AbstractString,
    )::Bool
    src = replace(String(source), '\\' => '/')
    (src == ".gitignore" || endswith(src, "/.gitignore")) || return false
    parent = dirname(src)
    # `dirname(".gitignore")` is `""`, not `"."`.
    ignore_dir = isempty(parent) || parent == "." ? String(work_tree) : joinpath(work_tree, parent)
    _path_under_resolved(send_dir, ignore_dir) || return false
    send = canonical_local_path(send_dir)
    ignore = canonical_local_path(ignore_dir)
    send == ignore && return false
    (ispath(send) && ispath(ignore)) || return true
    return canonical_local_path(realpath(send)) != canonical_local_path(realpath(ignore))
end

"""True when `a` and `b` are the same directory, including via a symlink."""
function _same_resolved_dir(a::AbstractString, b::AbstractString)::Bool
    left = canonical_local_path(a)
    right = canonical_local_path(b)
    left == right && return true
    (ispath(left) && ispath(right)) || return false
    return canonical_local_path(realpath(left)) == canonical_local_path(realpath(right))
end

"""
Paths passed to the first `check-ignore` for the ancestor warning.

A locally ignored directory is one path (`output/`), not each file inside it.
The send root being the work tree returns an empty list: no parent `.gitignore` exists.
"""
function _ancestor_gitignore_probes(send_dir::AbstractString)::Vector{String}
    top = git_work_tree(send_dir)
    top isa String || return String[]
    _same_resolved_dir(top, send_dir) && return String[]
    probes = String[]
    for rel in _git_ls_files_z(
            send_dir,
            ["--others", "--ignored", "--directory", "--exclude-per-directory=.gitignore"],
        )
        r = replace(String(rel), '\\' => '/')
        r = String(chopsuffix(r, "/"))
        isempty(r) && continue
        push!(probes, r)
    end
    return probes
end

"""
One warning when untracked files are missing because a `.gitignore` above
`send_dir` excluded them. The send list itself is unchanged.
"""
function _warn_ancestor_gitignore!(send_dir::AbstractString, listed::Vector{String})
    top = git_work_tree(send_dir)
    top isa String || return nothing
    _same_resolved_dir(top, send_dir) && return nothing
    present = Set{String}(replace(String(rel), '\\' => '/') for rel in listed)
    probes = _ancestor_gitignore_probes(send_dir)
    isempty(probes) && return nothing
    hits = Tuple{String, String, String}[]
    expand = Tuple{String, String, String}[]
    seen_dir = Set{String}()
    for rec in _git_check_ignore_records(send_dir, probes; nonmatching = true)
        isempty(rec.source) && continue
        _info_exclude_source(rec.source) && continue
        startswith(rec.pattern, "!") && continue
        _gitignore_source_above(top, send_dir, rec.source) || continue
        full = joinpath(send_dir, rec.path)
        if isdir(full) && !islink(full)
            rec.path in seen_dir && continue
            push!(seen_dir, rec.path)
            push!(expand, (rec.path, rec.source, rec.line))
        else
            rec.path in present && continue
            (isfile(full) || islink(full)) || continue
            push!(hits, (rec.path, rec.source, rec.line))
        end
    end
    for (dir, source, line) in expand
        for rel in _git_ls_files_z(
                send_dir,
                ["--others", "--ignored", "--exclude-per-directory=.gitignore", "--", dir],
            )
            r = replace(String(rel), '\\' => '/')
            endswith(r, "/") && continue
            r in present && continue
            full = joinpath(send_dir, r)
            (isfile(full) || islink(full)) || continue
            push!(hits, (r, source, line))
        end
    end
    isempty(hits) && return nothing
    n = length(hits)
    show_n = min(3, n)
    buf = IOBuffer()
    noun = n == 1 ? "file" : "files"
    println(buf, "Warning: $n untracked $noun left out by a .gitignore above this directory.")
    for i in 1:show_n
        path, source, line = hits[i]
        println(buf, "  $path ($source:$line)")
    end
    extra = n - show_n
    extra > 0 && println(buf, "  and $extra more.")
    print_warn(String(take!(buf)))
    return nothing
end

function _push_send_rel!(out::Vector{String}, prefix::AbstractString, rel::AbstractString)
    listed = _join_send_rel(prefix, rel)
    _send_rel_excluded(listed) && return nothing
    _reject_backslash_send_path(listed)
    _reject_newline_send_path(listed)
    push!(out, listed)
    return nothing
end

"""
Add files and directories under `dir` (no app `.gitignore`). Skips `.git` /
`.distsshkit`. Directory symlinks are listed as files (the link is sent, not the target).

Uses an explicit stack (not `walkdir` + mutating `dirs`): Julia's `walkdir`
Channel may buffer, so mutating `dirs` does not reliably prune descent.
"""
function _walk_send_files!(out::Vector{String}, dir::AbstractString, prefix::AbstractString)
    isdir(dir) || return nothing
    stack = String[String(dir)]
    while !isempty(stack)
        cur = pop!(stack)
        rel_dir = relpath(cur, dir)
        if rel_dir != "."
            _push_send_rel!(out, prefix, rel_dir)
        end
        for name in readdir(cur; join = false, sort = false)
            name == ".git" && continue
            DistSSHBase.is_local_state_dir_name(name) && continue
            child = joinpath(cur, name)
            if islink(child)
                rel = rel_dir == "." ? name : joinpath(rel_dir, name)
                _push_send_rel!(out, prefix, rel)
                continue
            end
            if isdir(child)
                push!(stack, child)
                continue
            end
            rel = rel_dir == "." ? name : joinpath(rel_dir, name)
            _push_send_rel!(out, prefix, rel)
        end
    end
    return nothing
end

"""
Directories that still exist after `.gitignore` filtering, for `--files-from`
(creates them on the remote without recursing into their contents).
"""
function _append_gitignore_dirs!(
        out::Vector{String},
        dir::AbstractString,
        prefix::AbstractString,
    )
    isdir(dir) || return nothing
    # Collect then classify in one `check-ignore --stdin` (not one git per directory).
    candidates = String[]
    stack = String[String(dir)]
    while !isempty(stack)
        cur = pop!(stack)
        rel_dir = relpath(cur, dir)
        if rel_dir != "."
            push!(candidates, rel_dir)
        end
        for name in readdir(cur; join = false, sort = false)
            name == ".git" && continue
            DistSSHBase.is_local_state_dir_name(name) && continue
            child = joinpath(cur, name)
            islink(child) && continue
            isdir(child) || continue
            # Submodules store `.git` as a file, not a directory.
            ispath(joinpath(child, ".git")) && continue
            push!(stack, child)
        end
    end
    ignored = _git_check_ignore_set(dir, candidates)
    for rel in candidates
        rel in ignored && continue
        _push_send_rel!(out, prefix, rel)
    end
    return nothing
end

"""
Append the git send list for `dir` (paths relative to `dir`, then prefixed).

`--cached` keeps tracked files even when they match `.gitignore`. `--others
--exclude-per-directory=.gitignore` applies negation from each directory's
`.gitignore` only (not `.git/info/exclude` or `core.excludesFile`). A trailing
slash or a gitlink (mode 160000) is expanded in that directory. Directories that
are not themselves ignored are listed so `--files-from` still creates them when
empty (`output/*` keeps `output/`; `build/` does not). A last pattern that
starts with `!` keeps the directory (`*/` then `!keep/` keeps empty `keep/`).
Directory checks use the same two exclusions: `core.excludesFile` is cleared,
and `.git/info/exclude` does not drop a directory.
"""
function _git_worktree_file_list!(
        out::Vector{String},
        dir::AbstractString,
        prefix::AbstractString,
        seen::Set{String},
    )
    c = canonical_local_path(dir)
    c in seen && return nothing
    push!(seen, c)
    if git_work_tree(dir) === nothing
        _walk_send_files!(out, dir, prefix)
        return nothing
    end
    subs = _git_submodule_paths(dir)
    for rel in _git_ls_files_z(
            dir,
            ["--cached", "--others", "--exclude-per-directory=.gitignore"],
        )
        bare = String(chopsuffix(rel, "/"))
        if endswith(rel, "/") || bare in subs
            bare in subs && _ensure_gitlink_resolved!(dir, bare)
            _git_worktree_file_list!(out, joinpath(dir, bare), _join_send_rel(prefix, bare), seen)
            continue
        end
        full_path = joinpath(dir, rel)
        (isfile(full_path) || islink(full_path)) || continue
        _push_send_rel!(out, prefix, rel)
    end
    _append_gitignore_dirs!(out, dir, prefix)
    return nothing
end

function _rsync_path_source_dirs(env, root::AbstractString)::Vector{String}
    root_c = canonical_local_path(root)
    found = String[]
    for project_file in _pkg_env_project_files(env)
        for (_, raw) in _project_path_sources(project_file)
            isabspath(expanduser(raw)) && continue
            loc = canonical_local_path(_resolved_source_path(project_file, raw))
            loc == root_c && continue
            isdir(loc) || continue
            _path_is_under(loc, root_c) || continue
            push!(found, loc)
        end
    end
    return unique(found)
end

function _independent_git_repo(dir::AbstractString)::Bool
    top = git_work_tree(dir)
    top isa String || return false
    d = canonical_local_path(dir)
    top == d && return true
    # `git rev-parse` may spell `/private/var` while `abspath` still has `/var`.
    (ispath(top) && ispath(d)) || return false
    return canonical_local_path(realpath(top)) == canonical_local_path(realpath(d))
end

"""
Send-list paths, relative to `local_root`.

`nothing` when `local_root` is outside a git work tree.
An empty list throws `ArgumentError`.
"""
function _git_send_list(
        local_root::AbstractString,
        env;
        warn::Bool = false,
    )::Union{Nothing, Vector{String}}
    root = canonical_local_path(local_root)
    top = git_work_tree(root)
    top === nothing && return nothing
    DistSSHShip.assert_ship_gitignore_rules!(root)
    sources = _rsync_path_source_dirs(env, root)
    source_rels = String[relpath(s, root) for s in sources]
    out = String[]
    _git_worktree_file_list!(out, root, "", Set{String}())
    function _under_source(rel::AbstractString)::Bool
        r = replace(String(rel), '\\' => '/')
        for src in source_rels
            s = replace(src, '\\' => '/')
            (r == s || startswith(r, s * "/")) && return true
        end
        return false
    end
    filtered = String[rel for rel in out if !_under_source(rel)]
    for (src, rel_src) in zip(sources, source_rels)
        if _independent_git_repo(src)
            _git_worktree_file_list!(filtered, src, rel_src, Set{String}())
        else
            _walk_send_files!(filtered, src, rel_src)
        end
    end
    unique!(filtered)
    warn && _warn_ancestor_gitignore!(root, filtered)
    isempty(filtered) && throw(ArgumentError("nothing to send from $root"))
    return filtered
end

"""
    git_send_list(local_root, env; warn=false) -> Union{Nothing, Vector{String}}

Git send list for a work tree, relative to `local_root`. `setup ship-tree` does
not use it: it walks the
ship root and applies each directory's `.gitignore` there and below.
A gitignored preference file is not added back.

Returns `nothing` outside a git work tree. An empty list throws
`ArgumentError`. `warn=true` prints the ancestor-`.gitignore` warning once
for this git list (files left out). The default does not print it, so a
second call does not repeat the warning.

A 0.x patch does not change the paths this function returns.
"""
function git_send_list(local_root::AbstractString, env; warn::Bool = false)
    return _git_send_list(local_root, env; warn = warn)
end

public git_send_list


"""Remote shell snippet classifying `remote_path` as MISSING / EMPTY / NONEMPTY."""
function _remote_dest_status_script(remote_path::AbstractString)::String
    pq = _remote_shell_path_word(remote_path)
    # Leading marker keeps test doubles and parsers stable.
    return string(
        "echo DISTSSH_INTERNAL_DEST_STATUS; ",
        "if [ ! -e $pq ]; then echo MISSING; ",
        "elif [ ! -d $pq ]; then echo NONEMPTY; ",
        "elif [ -z \"\$(ls -A $pq 2>/dev/null)\" ]; then echo EMPTY; ",
        "else echo NONEMPTY; fi",
    )
end

"""
Classify `remote_path` on `host`.

Returns `(:missing|:empty|:nonempty|:error, detail)`. `:error` keeps the
remote command's stderr (or the exception text) so callers do not describe
an SSH failure as an existing tree.
"""
function _remote_dest_probe(
        host::String,
        remote_path::AbstractString,
    )::Tuple{Symbol, String}
    err_buf = IOBuffer()
    try
        result = read(
            pipeline(
                _host_sync_remote_shell_cmd(host, _remote_dest_status_script(remote_path));
                stderr = err_buf,
            ),
            String,
        )
        for line in eachline(IOBuffer(result))
            s = strip(line)
            s == "MISSING" && return (:missing, "")
            s == "EMPTY" && return (:empty, "")
            s == "NONEMPTY" && return (:nonempty, "")
        end
        return (:nonempty, "remote dest probe returned no status")
    catch e
        _rethrow_missing_host_tool(e)
        detail = strip(String(take!(err_buf)))
        isempty(detail) && (detail = sprint(showerror, e))
        code = DistSSHBase._remote_failure_exit_code(e)
        if code isa Int
            detail = DistSSHBase._append_remote_shell_hint(host, code, detail)
        end
        return (:error, detail)
    end
end

"""
Classify `remote_path` on `host`: `:missing`, `:empty`, or `:nonempty`.

Uses `_host_sync_remote_shell_cmd` (honors an injected test transport).
On SSH/script failure, returns `:nonempty` (fail closed — refuse overwrite).
Callers that can report the failure use [`_remote_dest_probe`](@ref).
"""
function remote_dest_status(host::String, remote_path::AbstractString)::Symbol
    status, _ = _remote_dest_probe(host, remote_path)
    return status === :error ? :nonempty : status
end

function _remote_dir_exists(host::String, remote_path::String)::Bool
    st = remote_dest_status(host, remote_path)
    return st === :empty || st === :nonempty
end

function _ensure_remote_dir(host::String, remote_path::String)::Bool
    pq = _remote_shell_path_word(remote_path)
    try
        run(
            pipeline(
                _host_sync_remote_shell_cmd(host, "mkdir -p $pq");
                stderr = devnull,
                stdout = devnull,
            ),
        )
        return true
    catch e
        _rethrow_missing_host_tool(e)
        DistSSHBase._throw_if_nonposix_shell(host, e)
        return false
    end
end
