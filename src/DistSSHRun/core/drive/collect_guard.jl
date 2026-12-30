# `drive` replaces only files that a run left in a collect root. Everything else there stays.

"""Size and write time of a file. A change of either means that it was written again."""
const _FileMark = Tuple{Int, Float64}

_file_mark(path::AbstractString)::_FileMark = (st = lstat(path); (Int(st.size), Float64(st.mtime)))

"""
What one `drive` may replace under one local collect root.

`known` has the files that earlier runs left there, by relative path. `file` keeps it for
the next run, or is `nothing` for an output directory, which is empty when a run starts.
"""
struct _CollectGuard
    root::String
    file::Union{Nothing, String}
    known::Dict{String, _FileMark}
    # Write time of a file made here when the script starts. The clock of the disk decides.
    started::Float64
    # Results that this run copied, with their host.
    placed::Dict{String, String}
    # New results that found another file in their place go here.
    aside::String
    kept::Vector{NamedTuple{(:rel, :host, :why), Tuple{String, String, String}}}
    guard_lock::ReentrantLock
end

function _collect_known_path(project_root::AbstractString, root::AbstractString)::String
    name = bytes2hex(SHA.sha1(String(root)))
    return joinpath(DistSSHBase.local_state_write_root(project_root), "collected", name)
end

"""Each line is size, write time, and the escaped relative path."""
function _read_collect_known(file::AbstractString)::Dict{String, _FileMark}
    known = Dict{String, _FileMark}()
    isfile(file) || return known
    for line in eachline(file)
        parts = split(line, ' '; limit = 3)
        length(parts) == 3 || continue
        size = tryparse(Int, parts[1])
        time = tryparse(Float64, parts[2])
        (size === nothing || time === nothing) && continue
        known[unescape_string(parts[3])] = (size, time)
    end
    return known
end

function _write_collect_known(file::AbstractString, known::AbstractDict)
    mkpath(dirname(file))
    tmp = string(file, ".tmp.", getpid())
    open(tmp, "w") do io
        for rel in sort!(collect(keys(known)))
            size, time = known[rel]
            println(io, size, ' ', time, ' ', escape_string(rel))
        end
    end
    mv(tmp, file; force = true)
    return nothing
end

function _disk_time_now(dir::AbstractString)::Float64
    mkpath(dir)
    path, io = mktemp(dir; cleanup = false)
    close(io)
    try
        return Float64(lstat(path).mtime)
    finally
        rm(path; force = true)
    end
end

"""One guard for each local collect root, made right before the script starts."""
function _open_collect_guards(
        script_dir::AbstractString,
        project_root::AbstractString,
    )::Vector{_CollectGuard}
    repo = canonical_local_path(project_root)
    # Without this list the root is the output directory of this run.
    lasting = !isempty(strip(get(ENV, "DISTSSH_COLLECT_DIRS", "")))
    stamp = string(Dates.format(Dates.now(Dates.UTC), "yyyymmddTHHMMSS"), "Z-", getpid())
    guards = _CollectGuard[]
    for (i, dir) in enumerate(distributed_collect_root_dirs(script_dir, repo))
        root = DistSSHRun.canonical_local_path(dir)
        file = lasting ? _collect_known_path(repo, root) : nothing
        push!(
            guards,
            _CollectGuard(
                root,
                file,
                file === nothing ? Dict{String, _FileMark}() : _read_collect_known(file),
                _disk_time_now(root),
                Dict{String, String}(),
                joinpath(DistSSHBase.local_state_write_root(repo), "not-copied", stamp, string(i)),
                NamedTuple{(:rel, :host, :why), Tuple{String, String, String}}[],
                ReentrantLock(),
            ),
        )
    end
    return guards
end

"""Results of earlier runs that were changed here since. Files that are gone do not count."""
function _changed_results(guard::_CollectGuard)::Vector{String}
    changed = String[]
    for (rel, mark) in guard.known
        path = joinpath(guard.root, rel)
        (ispath(path) || islink(path)) || continue
        _file_mark(path) == mark || push!(changed, path)
    end
    return sort!(changed)
end

function _path_list(paths::Vector{String}, anchor::AbstractString)::String
    shown = join((display_path(p, anchor) for p in paths[1:min(end, 10)]), ", ")
    return length(paths) > 10 ? "$shown, and $(length(paths) - 10) more" : shown
end

"""Say what stops the run before the script starts. True when something does."""
function _error_changed_results(guards::Vector{_CollectGuard}, anchor::AbstractString)::Bool
    changed = reduce(vcat, (_changed_results(g) for g in guards); init = String[])
    if isempty(changed)
        for guard in guards
            guard.file === nothing && continue
            isfile(guard.file) && continue
            isempty(readdir(guard.root)) && continue
            print_warn(
                "Files already in $(display_path(guard.root, anchor)) stay: " *
                    "a new result with the same name does not replace them.\n",
            )
        end
        return false
    end
    println_fatal("what: results of an earlier run were changed here since")
    println_fatal("where: $(_path_list(changed, anchor))")
    println_fatal("why: this run could replace them. After a drive that was killed, they can also be its own unfinished results")
    println_fatal("fix: move, rename, or delete them, then run again")
    return true
end

"""Same bytes, or links with the same target."""
function _same_content(a::AbstractString, b::AbstractString)::Bool
    (islink(a) || islink(b)) && return islink(a) && islink(b) && readlink(a) == readlink(b)
    (isfile(a) && isfile(b) && filesize(a) == filesize(b)) || return false
    return open(a) do x
        open(b) do y
            while !eof(x)
                read(x, 1 << 20) == read(y, 1 << 20) || return false
            end
            return eof(y)
        end
    end
end

"""Why `rel` must not be replaced, or `nothing`."""
function _keeps_local_file(guard::_CollectGuard, rel::String, dest::String)::Union{Nothing, String}
    host = get(guard.placed, rel, nothing)
    host === nothing || return "$host has another result with this name"
    mark = _file_mark(dest)
    get(guard.known, rel, nothing) == mark && return nothing
    mark[2] >= guard.started && return "a file with this name was written here during the run"
    return "the file here is not a result that a run left"
end

"""Copy one result from `src`, or put it aside when another file has its place."""
function _place_result!(
        guard::_CollectGuard,
        host::AbstractString,
        src::AbstractString,
        rel::AbstractString,
    )
    name = String(rel)
    dest = joinpath(guard.root, name)
    return lock(guard.guard_lock) do
        if DistSSHRun._collected_is_real_dir(src)
            DistSSHRun._copy_collected_path!(src, dest)
            return nothing
        end
        if (isfile(dest) || islink(dest)) && !_same_content(src, dest)
            why = _keeps_local_file(guard, name, dest)
            if why !== nothing
                away = joinpath(guard.aside, drive_sentinel_for_host("from", host), name)
                DistSSHRun._copy_collected_path!(src, away)
                push!(guard.kept, (rel = name, host = String(host), why = why))
                return nothing
            end
        end
        DistSSHRun._copy_collected_path!(src, dest)
        guard.placed[name] = String(host)
        guard.known[name] = _file_mark(dest)
        return nothing
    end
end

"""Name the results that were not copied to their place."""
function _print_kept_files(guards::Vector{_CollectGuard}, anchor::AbstractString)
    for guard in guards
        isempty(guard.kept) && continue
        kept = sort(guard.kept; by = k -> (k.rel, k.host))
        println_fatal("$(length(kept)) result(s) not copied to $(display_path(guard.root, anchor)), because another file is there:")
        for k in kept[1:min(end, 10)]
            println_fatal("  $(k.rel) of $(k.host): $(k.why)")
        end
        length(kept) > 10 && println_fatal("  and $(length(kept) - 10) more")
        println_fatal("They are in $(display_path(guard.aside, anchor))")
    end
    return nothing
end

"""Name the empty files among the results that this run copied."""
function _note_drive_empty_results(guards::Vector{_CollectGuard}, free::Dict{String, Int})
    copied = [(guard, rel) for guard in guards for rel in keys(guard.placed)]
    names = String[
        joinpath(basename(guard.root), rel) for (guard, rel) in copied
            if guard.known[rel][1] == 0
    ]
    return DistSSHRun._note_empty_results(names, length(copied), free)
end

"""Remember what this run left, also what the script wrote here, for the next run."""
function _close_collect_guards!(guards::Vector{_CollectGuard})
    for guard in guards
        file = guard.file
        file === nothing && continue
        for (dir, _, files) in walkdir(guard.root; onerror = _ -> nothing)
            for name in files
                path = joinpath(dir, name)
                mark = _file_mark(path)
                mark[2] >= guard.started || continue
                guard.known[relpath(path, guard.root)] = mark
            end
        end
        filter!(guard.known) do (rel, _)
            path = joinpath(guard.root, rel)
            return ispath(path) || islink(path)
        end
        _write_collect_known(file, guard.known)
    end
    return nothing
end

"""Remember `rels` as results that `collect-missing` or `collect-overwrite` copied to `root`."""
function _remember_collected!(
        project_root::AbstractString,
        root::AbstractString,
        rels::AbstractVector{<:AbstractString},
    )
    file = _collect_known_path(project_root, DistSSHRun.canonical_local_path(root))
    known = _read_collect_known(file)
    for rel in rels
        path = joinpath(root, rel)
        (isfile(path) || islink(path)) && (known[String(rel)] = _file_mark(path))
    end
    _write_collect_known(file, known)
    return nothing
end
