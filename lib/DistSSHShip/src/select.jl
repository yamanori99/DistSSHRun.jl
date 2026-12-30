# File selection under one directory. `.gitignore` via `git check-ignore`, plus the
# ship excludes `.git` and state dirs (`.distssh`, legacy `.distsshkit`) by name. The git index is not read,
# so a force-added file that `.gitignore` names is not selected.

const _PROJECTISH_NAMES = (
    "Project.toml",
    "JuliaProject.toml",
    "Manifest.toml",
    "JuliaManifest.toml",
)

const SHIP_MAX_BYTES_DEFAULT = 256 * 1024 * 1024
const SHIP_FILE_WARN_BYTES = 50 * 1024 * 1024
const SHIP_WARN_TOTAL_BYTES_DEFAULT = 100 * 1024 * 1024
const _SHIP_WARN_FILE_ENV = "DISTSSH_SHIP_WARN_FILE_BYTES"
const _SHIP_WARN_TOTAL_ENV = "DISTSSH_SHIP_WARN_TOTAL_BYTES"

function _reject_newline(rel::AbstractString)
    occursin('\n', rel) || return nothing
    throw(
        ArgumentError(
            "cannot ship a path that contains a newline ($(repr(rel))). Rename it and retry.",
        )
    )
end

function _reject_backslash(rel::AbstractString, root_c::AbstractString)
    occursin('\\', rel) || return nothing
    under = canonical_local_path(root_c)
    throw(
        ArgumentError(
            "cannot ship a path that contains a backslash ($(repr(rel)) under $under). " *
                "DistSSHRun reads '\\' as a path separator, so the file would be dropped or mis-ignored. " *
                "Rename it (for example mv $(repr(rel)) $(repr(replace(rel, '\\' => '_')))) and retry.",
        ),
    )
end

function _throw_unreadable_gitignore(path::AbstractString, err::Exception)
    p = canonical_local_path(path)
    detail = sprint(showerror, err)
    fix = if occursin("permission denied", lowercase(detail))
        "Fix the permissions (chmod u+r $(repr(p))) or remove the file, then retry."
    else
        "Replace $(repr(p)) with a regular file containing the rules, then retry."
    end
    throw(
        ArgumentError(
            "cannot read $(repr(p)): $detail. " *
                "A rule file that cannot be read would ship every file it lists. $fix",
        ),
    )
end

function _throw_symlinked_gitignore(path::AbstractString, target::AbstractString)
    p = canonical_local_path(path)
    t = String(target)
    throw(
        ArgumentError(
            "$(repr(p)) is a symlink to $t. git does not apply a symlinked .gitignore, " *
                "so ship-tree and git would send different files. " *
                "Replace it with a regular file (rm $(repr(p)); cp $(repr(joinpath(dirname(p), t))) $(repr(p))).",
        ),
    )
end

"""Refuse a `.gitignore` DistSSH cannot apply the same way git would."""
function _assert_ship_gitignore_rule_file!(path::AbstractString)
    islink(path) && _throw_symlinked_gitignore(path, readlink(path))
    isfile(path) || return nothing
    try
        read(path)
    catch e
        _throw_unreadable_gitignore(path, e)
    end
    return nothing
end

function _assert_gitignore_rules_for_dir!(dir::AbstractString)
    gi = joinpath(dir, ".gitignore")
    (islink(gi) || isfile(gi)) || return nothing
    _assert_ship_gitignore_rule_file!(gi)
    return nothing
end

function _assert_gitignore_rules_for_rel!(root_c::AbstractString, rel::AbstractString)
    _assert_gitignore_rules_for_dir!(root_c)
    d = dirname(rel)
    while !isempty(d) && d != "." && d != "/"
        _assert_gitignore_rules_for_dir!(joinpath(root_c, d))
        d = dirname(d)
    end
    return nothing
end

function assert_ship_gitignore_rules!(root::AbstractString)
    root_c = canonical_local_path(root)
    stack = String[root_c]
    while !isempty(stack)
        cur = pop!(stack)
        _assert_gitignore_rules_for_dir!(cur)
        names = try
            readdir(cur; join = false, sort = false)
        catch
            throw(ArgumentError("ship-tree: cannot read directory $cur"))
        end
        for name in names
            name == ".git" && continue
            DistSSHBase.is_local_state_dir_name(name) && continue
            child = joinpath(cur, name)
            isdir(child) && !islink(child) && push!(stack, child)
        end
    end
    return nothing
end

function _unshippable(path::AbstractString)::Bool
    islink(path) && return false
    isdir(path) && return false
    isfile(path) && return false
    return true
end

function _projectish_name(name::AbstractString)::Bool
    name in _PROJECTISH_NAMES && return true
    if (startswith(name, "Manifest-v") || startswith(name, "JuliaManifest-v")) &&
            endswith(name, ".toml")
        return true
    end
    return false
end

# Drop every `GIT_*` variable, so a caller inside a git hook (`GIT_DIR`,
# `GIT_INDEX_FILE`) or with `GIT_CONFIG_*` set gets the same list.
function _ignore_git_env()::Dict{String, String}
    env = Dict{String, String}(k => v for (k, v) in ENV if !startswith(k, "GIT_"))
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    return env
end

"""
Run `f(git_dir)` with a new, empty git directory.

`git check-ignore` needs a repository. The project's own `.git` is not used:
its `info/exclude` and config would change the list, and a project without
`.git` must give the same one.
"""
function _with_ignore_git_dir(f)
    return mktempdir(; prefix = "distssh_ignore_") do git_dir
        cmd = DistSSHBase._git_cmd(["init", "--quiet", "--bare", "--template=", git_dir])
        err = IOBuffer()
        proc = run(pipeline(ignorestatus(setenv(cmd, _ignore_git_env())); stdout = devnull, stderr = err))
        success(proc) || error("ship-tree: git init failed: $(strip(String(take!(err))))")
        return f(git_dir)
    end
end

"""The entries of `rels` (relative to `root_c`) that a `.gitignore` at `root_c` or below ignores."""
function _git_ignored(
        git_dir::AbstractString,
        root_c::AbstractString,
        rels::Vector{String},
    )::Set{String}
    isempty(rels) && return Set{String}()
    cmd = DistSSHBase._git_cmd(
        [
            "--git-dir=$git_dir", "--work-tree=$root_c",
            "-c", "core.excludesFile=/dev/null", "-c", "core.ignoreCase=false",
            "check-ignore", "--no-index", "-z", "--stdin",
        ],
    )
    out = IOBuffer()
    err = IOBuffer()
    proc = run(
        pipeline(
            ignorestatus(setenv(cmd, _ignore_git_env(); dir = String(root_c)));
            # `./` keeps a name such as `:!x` from being read as pathspec magic.
            stdin = IOBuffer(join(("./" * rel * "\0" for rel in rels))), stdout = out, stderr = err,
        ),
    )
    # 0: at least one path is ignored. 1: none is.
    proc.termsignal == 0 && proc.exitcode in (0, 1) ||
        error("ship-tree: git check-ignore failed in $root_c: $(strip(String(take!(err))))")
    return Set{String}(
        chopprefix(path, "./") for path in split(String(take!(out)), '\0'; keepempty = false)
    )
end

"""Relative paths under `root` that `.gitignore` keeps, not yet sorted."""
gitignore_paths(root::AbstractString)::Vector{String} = _gitignore_walk(root).kept

"""
Relative paths under `root` that `.gitignore` leaves out, sorted. A directory that is
left out is one entry with a trailing `/`, and its contents are not listed.
"""
function gitignore_left_out(root::AbstractString)::Vector{String}
    root_c = canonical_local_path(root)
    return sort!(
        String[
            isdir(joinpath(root_c, rel)) && !islink(joinpath(root_c, rel)) ? rel * "/" : rel
                for rel in _gitignore_walk(root_c).left_out
        ],
    )
end

function _gitignore_walk(root::AbstractString)::@NamedTuple{kept::Vector{String}, left_out::Vector{String}}
    root_c = canonical_local_path(root)
    # When `.shipignore` exists, it will fully replace `.gitignore` for ship here (same syntax).
    return _with_ignore_git_dir() do git_dir
        out = String[]
        left_out = String[]
        level = String[""]
        # One git process per directory level. An ignored directory is not entered.
        while !isempty(level)
            rels = String[]
            for dir in level
                cur = isempty(dir) ? root_c : joinpath(root_c, dir)
                _assert_gitignore_rules_for_dir!(cur)
                names = try
                    readdir(cur; join = false, sort = false)
                catch
                    throw(ArgumentError("ship-tree: cannot read directory $cur"))
                end
                for name in names
                    name == ".git" && continue
                    DistSSHBase.is_local_state_dir_name(name) && continue
                    _reject_backslash(name, root_c)
                    push!(rels, isempty(dir) ? name : string(dir, "/", name))
                end
            end
            ignored = _git_ignored(git_dir, root_c, rels)
            empty!(level)
            for rel in rels
                if rel in ignored
                    push!(left_out, rel)
                    continue
                end
                _reject_newline(rel)
                push!(out, rel)
                child = joinpath(root_c, rel)
                isdir(child) && !islink(child) && push!(level, rel)
            end
        end
        return (kept = out, left_out = left_out)
    end
end

"""The entries of `rels` (relative to `root`) that a `.gitignore` at `root` or below ignores."""
function paths_ignored(root::AbstractString, rels::Vector{String})::Set{String}
    isempty(rels) && return Set{String}()
    root_c = canonical_local_path(root)
    for rel in rels
        _reject_backslash(rel, root_c)
        _assert_gitignore_rules_for_rel!(root_c, rel)
    end
    return _with_ignore_git_dir() do git_dir
        return _git_ignored(git_dir, root_c, rels)
    end
end

"""True when `rel` (relative to `root`) is ignored by a `.gitignore` at `root` or below."""
path_ignored(root::AbstractString, rel::AbstractString)::Bool =
    !isempty(paths_ignored(root, [String(rel)]))

function _with_parents(rels::Vector{String})::Vector{String}
    extras = String[]
    for rel in rels
        d = dirname(rel)
        while !isempty(d) && d != "." && d != "/"
            push!(extras, d)
            d = dirname(d)
        end
    end
    return unique!(vcat(rels, extras))
end

function _selected_paths(
        root::AbstractString;
        omit::Vector{String} = String[],
    )::Vector{String}
    root_c = canonical_local_path(root)
    rels = _with_parents(gitignore_paths(root_c))
    filter!(rel -> !_unshippable(joinpath(root_c, rel)), rels)
    if !isempty(omit)
        covered = Set(replace(String(r), '\\' => '/') for r in omit)
        filter!(rels) do rel
            rel in covered && return false
            any(c -> startswith(rel, c * "/"), covered) && return false
            return true
        end
    end
    sort!(rels)
    return rels
end

"""
Selected paths under `root`, relative to `root`, including ancestor directories.

`omit` paths are relative to `root`. A path equal to an omit entry, or under it,
is dropped. That is how declared inputs stay out of a Run ship.
"""
function selected_paths(
        root::AbstractString;
        omit::Vector{String} = String[],
    )::Vector{String}
    root_c = canonical_local_path(root)
    rels = _selected_paths(root_c; omit = omit)
    isempty(rels) && throw(ArgumentError("nothing to ship from $root_c"))
    return rels
end

"""
    pack_paths(root; omit=String[]) -> Vector{String}

Relative paths under `root` that a ship tar for this directory contains,
sorted. Same rules as [`selected_paths`](@ref): each `.gitignore` under
`root`, ancestor directories of kept paths, state dirs dropped,
unshippable nodes omitted. `omit` drops declared inputs
(Run passes `.distssh/inputs.toml` paths).
"""
pack_paths(root::AbstractString; omit::Vector{String} = String[])::Vector{String} =
    selected_paths(root; omit = omit)

function _warn_limit(name::AbstractString, default::Integer)::Int
    raw = get(ENV, name, nothing)
    raw === nothing && return Int(default)
    n = tryparse(Int, strip(raw))
    if n === nothing || n < 0
        throw(ArgumentError("$name must be a non-negative integer, got $(repr(raw))"))
    end
    return n
end
