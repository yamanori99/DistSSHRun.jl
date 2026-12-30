# What `.gitignore` keeps from the hosts, and results that count as code because it does not.
#
# A script that looks for a file and has a default for it computes something else on a
# host without the file, and nothing would show it. So a ship and each run name what
# was left out.

# Files that every run writes next to its results.
const _RUN_RESULT_MARKS = ("kit.hosts", "kit.progress", "go_manifest.txt")

_is_run_result_dir(dir::AbstractString)::Bool =
    any(name -> isfile(joinpath(dir, name)), _RUN_RESULT_MARKS)

"""Left out in nearly every project, or told elsewhere, and not an input of a script."""
function _left_out_is_usual(root::AbstractString, rel::AbstractString)::Bool
    name = basename(rstrip(rel, '/'))
    # `ship-tree` warns about these four, and the Manifest is compared at launch.
    name in ("Project.toml", "JuliaProject.toml", "Manifest.toml", "JuliaManifest.toml") && return true
    name in (".DS_Store", ".vscode", ".idea") && return true
    any(ext -> endswith(name, ext), (".cov", ".mem")) && return true
    return endswith(rel, '/') && _is_run_result_dir(joinpath(root, rel))
end

"""Paths of `project` that a ship leaves out because of `.gitignore`. Declared inputs are compared instead."""
function _left_out_of_ship(project::AbstractString)::Vector{String}
    root = canonical_local_path(project)
    declared = Set{String}(rstrip(input.path, '/') for input in _load_ship_inputs(root))
    return filter(DistSSHShip.gitignore_left_out(root)) do rel
        return !(rstrip(rel, '/') in declared) && !_left_out_is_usual(root, rel)
    end
end

"""The entries of `rels` whose name is in the text of the script or of the project's `src/`."""
function _named_in_code(
        project::AbstractString,
        script::Union{Nothing, AbstractString},
        rels::Vector{String},
    )::Vector{String}
    files = String[]
    script !== nothing && isfile(script) && push!(files, String(script))
    src = joinpath(project, "src")
    if isdir(src)
        for (dir, _, names) in walkdir(src), name in names
            endswith(name, ".jl") && push!(files, joinpath(dir, name))
        end
    end
    text = join((read(file, String) for file in files), "\n")::String
    return filter(rel -> occursin(basename(rstrip(rel, '/')), text), rels)
end

function _paths_shown(rels::Vector{String}; most::Int = 5)::String
    shown = join(first(rels, most), ", ")::String
    return length(rels) <= most ? shown : "$(shown), and $(length(rels) - most) more"
end

"""The line about files that the hosts do not get, or `nothing`. `named`: those that the code names."""
function _left_out_message(rels::Vector{String}, named::Vector{String})::Union{Nothing, String}
    isempty(rels) && return nothing
    if isempty(named)
        return "Not sent to the hosts, because of .gitignore: $(_paths_shown(rels))"
    end
    others = length(rels) - length(named)
    rest = others == 0 ? "" : " (and $(others) that the code does not name)"
    return "Not sent to the hosts, because of .gitignore, and the code names it: $(_paths_shown(named))$(rest). " *
        "Without the file, a script may use a default there. " *
        "Declare it in .distssh/inputs.toml, or take it out of .gitignore."
end

"""Name what the hosts do not get. Called when a ship is packed, and before each run on hosts."""
function warn_left_out_of_ship(project::AbstractString; script::Union{Nothing, AbstractString} = nothing)
    rels = _left_out_of_ship(project)
    msg = _left_out_message(rels, _named_in_code(project, script, rels))
    msg === nothing || print_warn(msg * "\n")
    return nothing
end

"""
Folders with results of earlier runs that count as code, because no `.gitignore` names them.
`omit_rels`: results of this run. `rec`: the ship that the hosts have. A folder in it did not change.
"""
function _results_counted_as_code(
        project::AbstractString,
        rec::AbstractDict,
        omit_rels::Vector{String},
    )::Vector{String}
    root = canonical_local_path(project)
    rel_in_ship = _ship_project_rel(String(get(rec, "project_rel", ".")))
    prefix = rel_in_ship == "." ? "" : rel_in_ship * "/"
    sent = Set{String}(first(p) for p in _deploy_content_file_digests(rec))
    out = String[]
    for rel in ship_send_list(root)
        basename(rel) in _RUN_RESULT_MARKS || continue
        (prefix * rel) in sent && continue
        any(o -> rel == o || startswith(rel, o * "/"), omit_rels) && continue
        push!(out, isempty(dirname(rel)) ? "./" : dirname(rel) * "/")
    end
    return unique!(out)
end
