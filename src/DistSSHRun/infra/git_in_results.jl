# A git repository among the results of a host is not a result. It stays on the host,
# and what was left out is named.

"""
`name` as a disk can take it that folds letter case, drops characters without a
shape, or drops dots and blanks at the end. A name that is not valid Unicode is
returned as it is: only a disk that keeps every byte can hold it.
"""
function _folded_name(name::AbstractString)::String
    isvalid(name) || return String(name)
    folded = Unicode.normalize(name; casefold = true, stripignore = true)
    return String(rstrip(c -> c == '.' || isspace(c), folded))
end

_is_git_name(name::AbstractString)::Bool = _folded_name(name) in (".git", "git~1")

"""`rel` up to its first part that is a `.git`, or `nothing` when there is none."""
function _git_part_of_rel(rel::AbstractString)::Union{Nothing, String}
    parts = split(String(rel), ('/', '\\'))
    i = findfirst(_is_git_name, parts)
    return i === nothing ? nothing : join(parts[1:i], '/')::String
end

"""
True when git takes the file `path` for the `HEAD` of a repository.

A folder with such a file can be a repository whatever its name is, also when
its other files come later.
"""
function _is_git_head(path::AbstractString)::Bool
    _folded_name(basename(path)) == "head" || return false
    islink(path) && return true
    isfile(path) || return false
    start = open(io -> read(io, 40), path)
    lowercase(String(start[1:min(4, end)])) == "ref:" && return true
    return length(start) == 40 && all(b -> isxdigit(Char(b)), start)
end

"""Remove git repositories from the extracted tree `root`. Returns the paths that were removed."""
function _remove_git_from_results!(root::AbstractString)::Vector{String}
    removed = String[]
    todo = [String(root)]
    while !isempty(todo)
        dir = pop!(todo)
        for name in readdir(dir)
            path = joinpath(dir, name)
            if _is_git_name(name) || _is_git_head(path)
                push!(removed, relpath(path, root))
                rm(path; force = true, recursive = true)
            elseif isdir(path) && !islink(path)
                push!(todo, path)
            end
        end
    end
    return removed
end

"""
The git repository of this machine that `rel` below `local_root` would be written into, or `nothing`.

Looks at the real folders, so a symlink that leads into a repository counts.
Folders above `local_root` do not: nothing is written to them.
"""
function _dest_repository(local_root::AbstractString, rel::AbstractString)::Union{Nothing, String}
    ispath(local_root) || return nothing
    root = realpath(local_root)
    cur = root
    for part in vcat("", split(dirname(String(rel)), '/'; keepempty = false))
        next = isempty(part) ? cur : joinpath(cur, part)
        ispath(next) || return nothing
        cur = realpath(next)
        inside = cur == root ? "" : relpath(cur, root)
        (_git_part_of_rel(inside) !== nothing || _is_git_head(joinpath(cur, "HEAD"))) && return cur
    end
    return nothing
end

"""The line that names what stayed on `host`."""
function _git_left_out_line(host::AbstractString, rels::AbstractVector{<:AbstractString})::String
    most = 5
    names = sort!(unique(String.(rels)))
    shown = join((repr(name) for name in first(names, most)), ", ")::String
    more = length(names) > most ? ", and $(length(names) - most) more" : ""
    return "Not copied from $host, because it belongs to a git repository: $shown$more"
end
