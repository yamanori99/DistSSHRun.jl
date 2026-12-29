# Compare the declared inputs (`.distssh/inputs.toml`) before a run.
#
# An input is not sent with the code, so each host has its own copy. When the
# copies differ, the slots or workers of one run compute from different data.
# `setup ship-tree` keeps the hash of each copy here. `go` and `drive` compare
# the copies with that and with each other before the script starts.

"""What `setup ship-tree` found on the hosts, one file for each ship. Not sent and not hashed."""
_shipped_inputs_path(project::AbstractString, ship_id::AbstractString)::String =
    joinpath(project, DistSSHBase.LOCAL_STATE_DIR, "shipped-inputs", validate_ship_id(ship_id) * ".toml")

function _read_shipped_inputs(project::AbstractString, ship_id::AbstractString)::Vector{Dict{String, Any}}
    file = _shipped_inputs_path(project, ship_id)
    isfile(file) || return Dict{String, Any}[]
    rows = get(TOML.parsefile(file), "inputs", Any[])
    return Dict{String, Any}[Dict{String, Any}(r) for r in rows if r isa AbstractDict]
end

function _keep_shipped_inputs!(project::AbstractString, ship_id::AbstractString, rows::Vector{Dict{String, Any}})
    isempty(rows) && return nothing
    lock(_INPUT_MANIFEST_LOCK) do
        known = _read_shipped_inputs(project, ship_id)
        filter!(old -> !any(r -> r["name"] == old["name"] && r["host"] == old["host"], rows), known)
        file = _shipped_inputs_path(project, ship_id)
        mkpath(dirname(file))
        tmp = file * ".tmp"
        open(tmp, "w") do io
            TOML.print(io, Dict{String, Any}("writer" => run_record_writer(), "inputs" => vcat(known, rows)))
        end
        mv(tmp, file; force = true)
    end
    return nothing
end

_kept_input_row(input::ShipInput, host::String, content_hash::String, stat_digest::String) =
    Dict{String, Any}(
    "name" => input.name, "path" => input.path, "host" => host,
    "content_hash" => content_hash, "stat_digest" => stat_digest,
)

"""Run the input probe on `host`, or here for `nothing`. Error text or output."""
function _probe_input(
        host::Union{Nothing, String},
        path::String,
        do_hash::Bool,
        julia_bin::String;
        on_line = _ -> nothing,
    )::Tuple{Bool, String}
    script = _remote_input_probe_sh(path, do_hash; julia_bin = julia_bin)
    if host === nothing
        out, err = IOBuffer(), IOBuffer()
        proc = run(pipeline(ignorestatus(`/bin/sh -c $script`); stdout = out, stderr = err))
        code, text, detail = DistSSHBase.shell_status(proc), String(take!(out)), String(take!(err))
    else
        code, text, detail = _remote_script_output(on_line, host, script)
    end
    code == 0 && return true, text
    return false, String(strip(detail * text))
end

"""`(content_hash, stat_digest)` of one copy, or `(nothing, problem)`.

`known` is what was found for it before. A copy with the same sizes and times is
not read again, because an input can be large.
"""
function _input_copy_hash(
        host::Union{Nothing, String},
        root::String,
        input::ShipInput,
        known::Union{Nothing, Dict{String, Any}},
        julia_bin::String,
    )::Tuple{Union{Nothing, String}, String}
    path = _posix_join(root, input.path)
    ok, out = _probe_input(host, path, false, julia_bin)
    ok || return nothing, out
    digest = _stat_digest(input, path, out)
    known !== nothing && known["stat_digest"] == digest && return String(known["content_hash"]), digest
    t0, last_pct = time(), Ref(-1)
    ok, listing = _probe_input(
        host, path, true, julia_bin;
        on_line = line -> _show_input_progress!(input.name, line, t0, last_pct),
    )
    ok || return nothing, listing
    row = mktempdir(dir -> _input_row_from_probe(input.name, input.path, "", true, listing, dir))
    return String(row["content_hash"]), digest
end

function _stat_digest(input::ShipInput, path::AbstractString, out::AbstractString)::String
    row = _input_row_from_probe(input.name, path, "", false, out, "")
    return String(row["stat_digest"])
end

"""Where the inputs are below, and the Julia that reads them. `nothing` is this machine."""
function _input_root_and_julia(host::Union{Nothing, String}, deploy_root, project, julia)::Tuple{String, String}
    host === nothing && return String(project), joinpath(Sys.BINDIR, Base.julia_exename())
    pinned = pin_remote_julia(host, julia)
    pinned === nothing && throw(ArgumentError("Julia not found on remote host $(host)"))
    return _expand_remote_root_abs(host, deploy_root), pinned
end

"""
    verify_run_inputs!(hosts, deploy_root, project; julia, here)

Stop when a declared input differs between the hosts of this run, or changed on
a host since the ship. `here`: this machine runs a part of it too.
"""
function verify_run_inputs!(
        hosts::AbstractVector{<:AbstractString},
        deploy_root::AbstractString,
        project::AbstractString;
        julia::Union{Nothing, AbstractString} = nothing,
        here::Bool,
    )
    isempty(hosts) && return nothing
    declared = _load_ship_inputs(project)
    skipped = String[i.name for i in declared if !i.hash]
    isempty(skipped) || print_warn(
        "Input(s) not compared between the hosts (hash = false): $(join(skipped, ", "))\n",
    )
    inputs = filter(i -> i.hash, declared)
    isempty(inputs) && return nothing
    sel = active_source_selection()
    ship_id = sel === nothing ? nothing : sel.ship_id
    shipped = ship_id === nothing ? Dict{String, Any}[] : _read_shipped_inputs(project, ship_id)
    places = Union{Nothing, String}[String(h) for h in unique(hosts)]
    here && push!(places, nothing)
    found = asyncmap(places) do host
        root, bin = _input_root_and_julia(host, deploy_root, project, julia)
        return map(inputs) do input
            i = findfirst(r -> r["name"] == input.name && r["host"] == something(host, ""), shipped)
            old = i === nothing ? nothing : shipped[i]
            hash, detail = _input_copy_hash(host, root, input, old, bin)
            if host === nothing && hash !== nothing && ship_id !== nothing
                # Only to not read a large input again in the next run.
                _keep_shipped_inputs!(project, ship_id, [_kept_input_row(input, "", hash, detail)])
            end
            changed = host !== nothing && hash !== nothing && old !== nothing &&
                hash != old["content_hash"]
            problem = hash === nothing ? detail : nothing
            return (; host = something(host, "this machine"), hash, problem, changed)
        end
    end
    problems = String[]
    for (k, input) in enumerate(inputs)
        append!(problems, _input_problems(input, [f[k] for f in found]))
    end
    isempty(problems) && return nothing
    throw(ErrorException(_run_inputs_error(problems)))
end

function _input_problems(input::ShipInput, copies)::Vector{String}
    out = String[]
    label = "$(input.name) ($(input.path))"
    for c in copies
        c.problem === nothing || push!(out, "$(label) cannot be read on $(c.host): $(c.problem)")
        c.changed && push!(out, "$(label) changed on $(c.host) after setup ship-tree")
    end
    input.per_host && return out
    groups = Dict{String, Vector{String}}()
    for c in copies
        c.hash === nothing || push!(get!(() -> String[], groups, c.hash), c.host)
    end
    if length(groups) > 1
        shown = sort!(["$(first(h, 8)) on $(join(hosts, ", "))" for (h, hosts) in groups])
        push!(out, "$(label) differs: $(join(shown, "; "))")
    end
    return out
end

_run_inputs_error(problems::Vector{String})::String = join(
    [
        "what: the inputs of this run are not the same everywhere, so the script did not start",
        "where: " * join(problems, "; "),
        "why: the parts of one run would compute from different data",
        "fix: copy the right data to the hosts and run setup ship-tree again. If each host has its own data on purpose, " *
            "write `per_host = true` for that input in .distssh/inputs.toml",
    ],
    "\n",
)
