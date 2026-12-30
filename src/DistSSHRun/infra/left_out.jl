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

"""
What git, with all its settings, ignores of `rels` in the repository around `dir`:
`path => place of the rule`. A path below an ignored one is not listed. Empty when `dir`
is not in a git work tree.
"""
function _ignored_by_git(dir::AbstractString, rels::Vector{String})::Vector{Pair{String, String}}
    # A git hook sets these for its own repository.
    env = Dict{String, String}(
        k => v for (k, v) in ENV if !(k in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_PREFIX"))
    )
    function ask(args, input)
        answer, complaint = IOBuffer(), IOBuffer()
        cmd = setenv(DistSSHBase._git_cmd(args), env; dir = String(dir))
        proc = run(pipeline(ignorestatus(cmd); stdin = input, stdout = answer, stderr = complaint))
        return proc.exitcode, String(take!(answer)), strip(String(take!(complaint)))
    end
    found = Pair{String, String}[]
    code, inside, _ = ask(["rev-parse", "--is-inside-work-tree"], devnull)
    code == 0 && strip(inside) == "true" || return found
    # `./` keeps a name such as `:!x` from being read as pathspec magic.
    names = IOBuffer(join("./" * rel * "\0" for rel in rels))
    code, out, err = ask(["check-ignore", "-v", "-z", "--stdin"], names)
    code in (0, 1) || throw(ErrorException("git check-ignore failed in $dir: $err"))
    # Four fields for each path: file of the rule, line, pattern, path.
    fields = split(out, '\0')
    for i in 1:4:(length(fields) - 4)
        file, line, _, path = fields[i:(i + 3)]
        push!(found, String(chopprefix(path, "./")) => "$file:$line")
    end
    sort!(found)
    tops = String[]
    return filter(found) do (path, _)
        any(top -> startswith(path, top * "/"), tops) && return false
        push!(tops, path)
        return true
    end
end

"""
Files of `pack` that git ignores: `path in the project => place of the rule`.

A ship reads the `.gitignore` files of the project only, so that every machine, and a project
without git, sends the same files. A rule in `core.excludesFile`, `.git/info/exclude`, or a
`.gitignore` above the project, and upper and lower case on a Mac, do not count there.
"""
function _sent_though_git_ignores(pack::DistSSHShip.Shipment)::Vector{Pair{String, String}}
    # The files that a ship always carries are named by `announce_forced_ignore_ship!`.
    named = Set{String}(vcat(pack.forced_ignore_ship, pack.extra_rels))
    groups = Dict{String, Vector{String}}()
    for (rel, _) in pack.content_file_digests
        rel in named && continue
        # Each repository answers only for its own files.
        repo = dirname(rel)
        while !isempty(repo) && !ispath(joinpath(pack.anchor, repo, ".git"))
            repo = dirname(repo)
        end
        push!(get!(groups, repo, String[]), isempty(repo) ? rel : rel[(ncodeunits(repo) + 2):end])
    end
    found = Pair{String, String}[]
    for (repo, rels) in groups
        for (path, rule) in _ignored_by_git(joinpath(pack.anchor, repo), rels)
            full = isempty(repo) ? path : repo * "/" * path
            _left_out_is_usual(pack.anchor, full) && continue
            push!(found, String(relpath(full, pack.project_rel)) => rule)
        end
    end
    return sort!(found)
end

"""Whether files with this name usually hold a password or a private key."""
function _is_secret_name(name::AbstractString)::Bool
    low = lowercase(name)
    low in (".env", ".netrc", ".pgpass", ".git-credentials") && return true
    startswith(low, ".env.") && return !any(end_ -> endswith(low, end_), (".example", ".sample", ".template"))
    any(ext -> endswith(low, ext), (".pem", ".key", ".p12", ".pfx")) && return true
    # What `ssh-keygen` writes. `id_rsa.pub` is public, and `id_map.jl` is no key.
    return occursin(r"^id_(rsa|dsa|ecdsa|ed25519)(_sk)?$", low)
end

"""Files of `pack` with such a name, as paths in the project."""
function _secret_names_sent(pack::DistSSHShip.Shipment)::Vector{String}
    rels = String[rel for (rel, _) in pack.content_file_digests if _is_secret_name(basename(rel))]
    return sort!(String[relpath(rel, pack.project_rel) for rel in rels])
end

"""Name the files of `pack` that look like a password or a private key. Called before they are sent."""
function warn_secret_names_sent(pack::DistSSHShip.Shipment)
    rels = _secret_names_sent(pack)
    isempty(rels) && return nothing
    print_warn(
        "This ship carries files whose names are usual for passwords or private keys: $(_paths_shown(rels)). " *
            "To keep a file from the hosts, name it in the .gitignore of the project. " *
            "A script gets a single value with `--env NAME`.\n",
    )
    return nothing
end

"""
Name the files that git ignores and the ship carries all the same. Called before they are sent.
[`warn_secret_names_sent`](@ref) has named some of them already.
"""
function warn_sent_though_git_ignores(pack::DistSSHShip.Shipment)
    found = try
        filter(p -> !_is_secret_name(basename(first(p))), _sent_though_git_ignores(pack))
    catch e
        _interruptish(e) && rethrow()
        print_warn("Could not ask git which files of the ship it ignores: $(sprint(showerror, e))\n")
        return nothing
    end
    isempty(found) && return nothing
    shown = _paths_shown(String["$path ($rule)" for (path, rule) in found])
    print_warn(
        "This ship carries files that git ignores here: $shown. " *
            "A ship reads only the .gitignore files in the project, with exact upper and lower case. " *
            "To keep a file from the hosts, name it in one of those.\n",
    )
    return nothing
end

"""Name what a ship cannot carry: a named pipe, a socket, or a device."""
function warn_special_files_left_out(project::AbstractString)
    root = canonical_local_path(project)
    special = filter(rel -> DistSSHShip._unshippable(joinpath(root, rel)), DistSSHShip.gitignore_paths(root))
    isempty(special) && return nothing
    print_warn("Not sent to the hosts, because it is not a regular file: $(_paths_shown(sort!(special)))\n")
    return nothing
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
