# Environment variables that the code of a run reads, and that a host does not have.
#
# A run gets few variables from here (see `worker_env_pairs`). Code that reads
# another one, and has a default for it, would compute something else on a host,
# and nothing would show it. So `go` and `drive` look
# for the names in the code, and stop. `--env NAME` sends the value from here.

const _FORWARD_ENV = Ref{Vector{String}}(String[])

"""Names that differ between machines and do not change a result, or that a launch sets."""
function _env_name_ignored(name::AbstractString)::Bool
    name in ("LANG", "TERM", "DISPLAY") && return true
    any(p -> startswith(name, p), ("LC_", "SSH_", "JULIA_", "DISTSSH_")) && return true
    return name in _LAUNCH_UNSET_ENV
end

"""Names that `--env` does not take: the launch sets them, or they belong to the host."""
function _env_name_reserved(name::AbstractString)::Bool
    any(p -> startswith(name, p), ("JULIA_", "DISTSSH_")) && return true
    return name in _LAUNCH_UNSET_ENV ||
        name in ("HOME", "USER", "LOGNAME", "PATH", "PWD", "SHELL", "TMPDIR")
end

"""Checked, unique names of `--env NAME` / `forward_env=`. Values are read from `ENV` at launch."""
function forward_env_names(names)::Vector{String}
    out = String[]
    for raw in names
        raw isa AbstractString ||
            throw(ArgumentError("forward_env names must be strings, got $(repr(raw))"))
        name = String(raw)
        if occursin('=', name)
            key = first(split(name, '='))
            throw(ArgumentError("--env takes a name and not a value: set $(key) here, then pass --env $(key)"))
        end
        occursin(r"^[A-Za-z_][A-Za-z0-9_]*$", name) ||
            throw(ArgumentError("--env needs the name of an environment variable, got $(repr(name))"))
        _env_name_reserved(name) &&
            throw(ArgumentError("--env cannot send $(name): each host has its own value, or the launch sets it"))
        name in out || push!(out, name)
    end
    return out
end

"""Run `f` with the variables `names` sent to the hosts. All of them must be set here."""
function with_forward_env(f::Function, names)
    checked = forward_env_names(names)
    unset = filter(n -> !haskey(ENV, n), checked)
    isempty(unset) || throw(
        ArgumentError("--env $(join(unset, ", ")): not set here, so there is no value to send"),
    )
    old = _FORWARD_ENV[]
    _FORWARD_ENV[] = checked
    try
        return f()
    finally
        _FORWARD_ENV[] = old
    end
end

"""`NAME => value` to set on a host. A name can be unset while a script runs, so ask again."""
_forward_env_pairs()::Vector{Pair{String, String}} =
    Pair{String, String}[n => ENV[n] for n in _FORWARD_ENV[] if haskey(ENV, n)]

"""
Set the variables of `--env` on workers that just joined, before they load the project.

The values go over the connection to the worker. On its command line, other users
of the host could read them.
"""
function _send_forward_env!(pids::Vector{Int})
    for w in pids, (name, value) in _forward_env_pairs()
        remotecall_wait(setindex!, w, ENV, value, name)
    end
    return nothing
end

_is_env_ref(x)::Bool =
    x === :ENV || (x isa Expr && x.head === :. && x.args[1] === :Base && x.args[2] == QuoteNode(:ENV))

"""The path in `include("a.jl")` or `include(joinpath(@__DIR__, "b", "a.jl"))`, or `nothing`."""
function _literal_include(ex::Expr)::Union{Nothing, String}
    (ex.head === :call && ex.args[1] === :include && length(ex.args) >= 2) || return nothing
    arg = ex.args[end]
    arg isa String && return arg
    (arg isa Expr && arg.head === :call && arg.args[1] === :joinpath) || return nothing
    parts = arg.args[2:end]
    if !isempty(parts) && parts[1] isa Expr && parts[1].head === :macrocall &&
            parts[1].args[1] === Symbol("@__DIR__")
        parts = parts[2:end]
    end
    (isempty(parts) || !all(p -> p isa String, parts)) && return nothing
    return joinpath(String[String(p) for p in parts]...)
end

"""Add the names that `ex` reads (`name => line`) to `names`, and its literal includes to `includes`."""
function _scan_env_reads!(names::Dict{String, Int}, includes::Vector{String}, ex, line::Int)::Int
    ex isa LineNumberNode && return ex.line
    ex isa Expr || return line
    found = nothing
    if ex.head === :ref && length(ex.args) == 2 && _is_env_ref(ex.args[1])
        found = ex.args[2]
    elseif ex.head === :call && ex.args[1] in (:get, :get!, :haskey, :pop!)
        i = findfirst(_is_env_ref, ex.args)
        i !== nothing && i < length(ex.args) && (found = ex.args[i + 1])
    elseif ex.head === :call && ex.args[1] in (:in, :∈) && length(ex.args) == 3
        keys_call = ex.args[3]
        keys_call isa Expr && keys_call.head === :call && length(keys_call.args) == 2 &&
            keys_call.args[1] === :keys && _is_env_ref(keys_call.args[2]) && (found = ex.args[2])
    end
    found isa String && get!(names, found, line)
    path = _literal_include(ex)
    path === nothing || push!(includes, path)
    # `ENV["NAME"] = x` sets the name. Only the right side can read one.
    args = ex.head === :(=) && ex.args[1] isa Expr && ex.args[1].head === :ref &&
        _is_env_ref(ex.args[1].args[1]) ? ex.args[2:end] : ex.args
    for a in args
        line = _scan_env_reads!(names, includes, a, line)
    end
    return line
end

"""
`name => "file:line"` for each environment variable that the code of a run reads by a literal name.

Looks at the script, at the `src/` of the project, and at the files that these
include by a literal path. A computed name (`ENV[name]`) and a read in another
package are not found.
"""
function _env_names_read(
        project::AbstractString,
        script::Union{Nothing, AbstractString},
    )::Dict{String, String}
    todo = String[]
    script !== nothing && isfile(script) && push!(todo, String(script))
    src = joinpath(project, "src")
    if isdir(src)
        for (dir, _, files) in walkdir(src), f in files
            endswith(f, ".jl") && push!(todo, joinpath(dir, f))
        end
    end
    seen = Set{String}()
    out = Dict{String, String}()
    while !isempty(todo)
        file = canonical_local_path(popfirst!(todo))
        (file in seen || !isfile(file)) && continue
        push!(seen, file)
        names = Dict{String, Int}()
        includes = String[]
        _scan_env_reads!(names, includes, Meta.parseall(read(file, String)), 1)
        shown = _path_under_resolved(file, canonical_local_path(project)) ?
            relpath(file, canonical_local_path(project)) : file
        for (name, line) in names
            get!(out, name, "$(shown):$(line)")
        end
        append!(todo, String[joinpath(dirname(file), p) for p in includes])
    end
    return out
end

"""The names that the code reads, that are set here, and that no launch sends to the hosts."""
function _env_names_to_check(
        project::AbstractString,
        script::Union{Nothing, AbstractString},
    )::Dict{String, String}
    return filter(_env_names_read(project, script)) do (name, _)
        return haskey(ENV, name) && !_env_name_ignored(name) && !(name in _FORWARD_ENV[]) &&
            occursin(r"^[A-Za-z_][A-Za-z0-9_]*$", name)
    end
end

function _env_reads_shown(read_at::Dict{String, String}, names)::String
    shown = String[string(name, " (read at ", read_at[name], ")") for name in names]
    return join(shown, ", ")::String
end

"""Error text, or `nothing` when each host has every name. `missing_on`: host => names it lacks."""
function _host_env_error(
        read_at::Dict{String, String},
        missing_on::AbstractVector{<:Pair{String, Vector{String}}},
    )::Union{Nothing, String}
    lacking = filter(p -> !isempty(last(p)), missing_on)
    isempty(lacking) && return nothing
    names = sort!(unique!(reduce(vcat, last.(lacking); init = String[])))
    hosts = join(unique!(sort!(String[first(p) for p in lacking])), ", ")
    flags = join(("--env $(n)" for n in names), " ")
    return join(
        [
            "what: the code reads environment variables that are set here and not on every host",
            "where: " * _env_reads_shown(read_at, names) * "; not set on $(hosts)",
            "why: the code would use its default there, and compute something else than here",
            "fix: pass $(flags) (forward_env=$(repr(names)) in the API) to send the values from here, " *
                "or `unset $(join(names, ' '))` here when this run must not use them",
        ],
        "\n",
    )
end

const _ENV_ABSENT_LINE = "distssh-env-missing:"

_env_probe_sh(names)::String = join(
    ("printenv $(n) >/dev/null 2>&1 || echo $(_ENV_ABSENT_LINE)$(n)" for n in names), "; ",
)

"""The check for `go`, before a slot starts. The shell is started like the one of a slot."""
function verify_go_hosts_env!(
        hosts::AbstractVector{<:AbstractString},
        project::AbstractString,
        script::Union{Nothing, AbstractString},
    )
    isempty(hosts) && return nothing
    read_at = _env_names_to_check(project, script)
    isempty(read_at) && return nothing
    probe = _env_probe_sh(sort!(collect(keys(read_at))))
    missing_on = asyncmap(hosts) do host
        code, out, err = _remote_shell_status_parts(String(host), probe)
        code == 0 || throw(
            ErrorException("could not read the environment of $(host) (exit $(code))\n$(strip(err))"),
        )
        lines = filter(l -> startswith(l, _ENV_ABSENT_LINE), split(out, '\n'))
        return String(host) => String[String(strip(chopprefix(l, _ENV_ABSENT_LINE))) for l in lines]
    end
    msg = _host_env_error(read_at, missing_on)
    msg === nothing || throw(ErrorException(msg))
    return nothing
end

"""The same check for `drive`, on the workers that joined. They have what the script will see."""
function verify_workers_env!(project::AbstractString, script::Union{Nothing, AbstractString})
    read_at = _env_names_to_check(project, script)
    isempty(read_at) && return nothing
    names = sort!(collect(keys(read_at)))
    expr = :(String[n for n in $(names) if !haskey(ENV, n)])
    missing_on = asyncmap(filter(!=(1), workers())) do w
        return _leftover_worker_host(w) => remotecall_fetch(Core.eval, w, Main, expr)::Vector{String}
    end
    msg = _host_env_error(read_at, missing_on)
    msg === nothing || throw(ErrorException(msg))
    return nothing
end
