# Shipped-tree verification: digest list, read-only files, launch and job-end checks.

using Tar

const _WORKER_SHIP_SHA_UUID = Base.UUID("ea8e919c-243c-51af-8825-aaa63cd721ce")
const _WORKER_SHIP_TAR_UUID = Base.UUID("a4e569a6-e804-4fa4-b0f3-eef7a1d5b13e")

function _deploy_executable_ship_rels(rec::Union{Nothing, AbstractDict})::Union{Nothing, Vector{String}}
    rec === nothing && return nothing
    raw = get(rec, "executable_ship_rels", nothing)
    raw isa AbstractVector || return nothing
    return String[string(r) for r in raw]
end

function _deploy_content_file_digests(rec::Union{Nothing, AbstractDict})::Vector{Pair{String, String}}
    rec === nothing && return Pair{String, String}[]
    raw = get(rec, "content_file_digests", nothing)
    raw isa AbstractVector || return Pair{String, String}[]
    rows = Pair{String, String}[]
    for row in raw
        row isa AbstractDict || continue
        p = get(row, "path", nothing)
        h = get(row, "blob", nothing)
        p isa AbstractString && h isa AbstractString || continue
        push!(rows, String(p) => lowercase(strip(String(h))))
    end
    sort!(rows; by = first)
    return rows
end

"""Ship-equivalent `content_tree_hash` for verify on `root` (controller send list vs worker tree)."""
function _verify_content_tree_hash(
        root::AbstractString,
        site::AbstractString;
        omit_rels::Vector{String} = String[],
    )::String
    if site == "controller"
        pack = _pack_project_tree(root; omit_rels = omit_rels)
        try
            return String(pack.content_tree_hash)
        finally
            rm(pack.directory; recursive = true, force = true)
        end
    end
    buf = IOBuffer()
    Tar.create(root, buf)
    seekstart(buf)
    return String(Tar.tree_hash(buf; algorithm = "git-sha1", skip_empty = true))
end

"""True when `rel` is the archive root, a shipped path, or a parent of one.

`.distssh/`, job output, and other files written after extract are not in `allowed`.
"""
function _payload_path_included(rel::AbstractString, allowed)::Bool
    rel == "." && return true
    rel in allowed && return true
    prefix = string(rel, "/")
    for shipped in allowed
        startswith(shipped, prefix) && return true
    end
    return false
end

"""`content_tree_hash` of the shipped paths at `root`, ignoring files added after extract."""
function _payload_tree_hash(root::AbstractString, rels)::String
    allowed = Set(String.(rels))
    buf = IOBuffer()
    Tar.create(root, buf) do path
        rel = replace(relpath(path, root), '\\' => '/')
        return _payload_path_included(rel, allowed)
    end
    seekstart(buf)
    return String(Tar.tree_hash(buf; algorithm = "git-sha1", skip_empty = true))
end

"""Directory levels from the ship root down to the project, from `project_rel` in `rec`.

`0` when the project is the ship root. A path dependency outside the project moves
the ship root to a parent, and the recorded paths start there.
"""
function _project_depth_in_ship(rec::AbstractDict)::Int
    rel = _ship_project_rel(String(get(rec, "project_rel", ".")))
    return rel == "." ? 0 : length(split(rel, '/'))
end

function _ship_root_of_project(project::AbstractString, rec::AbstractDict)::String
    root = String(project)
    for _ in 1:_project_depth_in_ship(rec)
        root = dirname(root)
    end
    return root
end

"""
Fail when the on-disk tree at `root` does not match the ship record in `rec`.

`root` is the project directory for `site = "controller"`, and the extracted
ship root for a worker tree. `omit_rels` are project paths left out of the
controller tree.
"""
function assert_shipped_tree_matches_record!(
        root::AbstractString,
        rec::AbstractDict;
        site::AbstractString = "worker",
        omit_rels::Vector{String} = String[],
    )
    digests = _deploy_content_file_digests(rec)
    expect_hash = get(rec, "content_tree_hash", nothing)
    if expect_hash isa AbstractString && !isempty(strip(String(expect_hash)))
        want = strip(String(expect_hash))
        got = if site == "controller" || isempty(digests)
            _verify_content_tree_hash(root, String(site); omit_rels = omit_rels)
        else
            _payload_tree_hash(root, String[first(p) for p in digests])
        end
        got == want || throw(
            ErrorException(
                "shipped tree content_tree_hash mismatch on $(site): $(got) != $(want)",
            ),
        )
    end
    isempty(digests) && return nothing
    rels = String[first(p) for p in digests]
    # `0444` / `0555` is the extracted tree. The controller source stays writable;
    # execute-bit drift is already in the pack `content_tree_hash`.
    if site != "controller"
        exec_rels = _deploy_executable_ship_rels(rec)
        mode_hits = DistSSHShip.shipped_file_mode_violations(
            root, rels; executable_rels = exec_rels,
        )
        isempty(mode_hits) || throw(
            ErrorException(DistSSHShip.shipped_tree_verify_error(site, "read-only violation", mode_hits)),
        )
    end
    tree_root = site == "controller" ? _ship_root_of_project(root, rec) : root
    digest_hits = DistSSHShip.shipped_file_digest_mismatches(tree_root, digests)
    isempty(digest_hits) || throw(
        ErrorException(DistSSHShip.shipped_tree_verify_error(site, "content digest mismatch", digest_hits)),
    )
    return nothing
end
public assert_shipped_tree_matches_record!

function _active_ship_deploy_record()::Union{Nothing, Dict{String, Any}}
    rec = active_deploy_record()
    rec isa AbstractDict || return nothing
    String(get(rec, "mode", "")) == "ship-tree" || return nothing
    return Dict{String, Any}(rec)
end

# File list of a ship that this process packed itself, for a run whose hosts have no
# deploy record of it: `(ship_id, digests, executable_rels)`.
const _PACKED_SHIP_FILES = Ref{Union{Nothing, Tuple{String, Vector{Pair{String, String}}, Vector{String}}}}(nothing)

"""Project directory inside the selected ship, read from its work root."""
function _selected_ship_project_rel(sel::SourceSelection, ship_id::AbstractString)::String
    src = _ship_run_src_logical(sel.deploy_root, ship_id) * "/"
    return startswith(sel.work_root, src) ? _ship_project_rel(sel.work_root[(ncodeunits(src) + 1):end]) : "."
end

"""
What is known about the ship that this run uses, or `nothing` when it uses none.

The deploy record on the hosts names the last ship there, so it counts only when
that is the selected one. Without it (upload failed, or `--ship-id` names an older
ship) the hash comes from the ship itself, and the file list only from a pack of this
process with the same hash.
"""
function _selected_ship_record()::Union{Nothing, Dict{String, Any}}
    rec = _active_ship_deploy_record()
    sel = active_source_selection()
    sel === nothing && return rec
    ship_id = sel.ship_id
    (sel.source_kind === :ship && ship_id !== nothing) || return nothing
    if rec !== nothing && get(rec, "ship_id", nothing) == ship_id
        return rec
    end
    out = Dict{String, Any}(
        "mode" => "ship-tree",
        "ship_id" => ship_id,
        "project_rel" => _selected_ship_project_rel(sel, ship_id),
    )
    sel.content_tree_hash === nothing || (out["content_tree_hash"] = sel.content_tree_hash)
    packed = _PACKED_SHIP_FILES[]
    if packed !== nothing && packed[1] == ship_id
        out["content_file_digests"] = Any[
            Dict{String, Any}("path" => p, "blob" => h) for (p, h) in packed[2]
        ]
        out["executable_ship_rels"] = packed[3]
    end
    return out
end

function _controller_shipped_tree_error(
        project::AbstractString,
        rec::AbstractDict,
        detail::AbstractString,
        omit_rels::Vector{String} = String[],
    )::String
    ship_id = strip(String(something(get(rec, "ship_id", nothing), "")))
    sent_from = strip(String(something(get(rec, "local_path", nothing), "")))
    where_line = "where: controller project=$(project)"
    isempty(ship_id) || (where_line *= "; deployed ship=$(ship_id)")
    isempty(sent_from) || (where_line *= "; sent from=$(sent_from)")
    results = _results_counted_as_code(project, rec, omit_rels)
    results_note = isempty(results) ? String[] : String[
            "note: results of an earlier run count as code here: $(_paths_shown(results)). " *
            "Add them to .gitignore before the next ship, or move them out of the project",
        ]
    return join(
        [
            "what: the code on the hosts does not match this project",
            where_line,
            "why: another project was sent to the same deploy root, or this project changed after it was sent ($(detail))",
            results_note...,
            "fix: run setup ship-tree and setup instantiate for this project, with its own --deploy-root when projects share hosts",
            "note: --ship-id ID runs that ship without this comparison. --unsafe-skip-env-digests does not waive it",
        ],
        "\n",
    )
end

"""Paths of this run's own results inside the project. They are newer than the ship."""
function _run_output_rels(root::AbstractString, dirs)::Vector{String}
    rels = String[]
    for dir in dirs
        dir === nothing && continue
        rel = replace(relpath(canonical_local_path(dir), root), '\\' => '/')
        rel == "." || rel == ".." || startswith(rel, "../") || push!(rels, rel)
    end
    return rels
end

"""
Fail when this project is not the ship that the run selected.

A no-op until the ship is selected on the hosts. `output_dirs` are the results and log
directories of this run. They are left out when they are inside the project.
"""
function assert_controller_shipped_tree_current!(
        project::AbstractString;
        output_dirs = (),
    )
    rec = _selected_ship_record()
    rec === nothing && return nothing
    root = canonical_local_path(project)
    omit_rels = _run_output_rels(root, output_dirs)
    try
        if isempty(_deploy_content_file_digests(rec))
            _assert_pack_is_selected_ship!(root, rec, omit_rels)
        else
            assert_shipped_tree_matches_record!(
                root, rec; site = "controller", omit_rels = omit_rels,
            )
        end
    catch e
        e isa ErrorException && startswith(e.msg, "shipped tree ") || rethrow()
        throw(ErrorException(_controller_shipped_tree_error(root, rec, e.msg, omit_rels)))
    end
    return nothing
end

"""Compare by hash alone, and keep the file list of the pack for the check on the hosts."""
function _assert_pack_is_selected_ship!(
        root::AbstractString,
        rec::AbstractDict,
        omit_rels::Vector{String},
    )
    want = strip(String(get(rec, "content_tree_hash", "")))
    isempty(want) && return nothing
    pack = _pack_project_tree(root; omit_rels = omit_rels)
    rm(pack.directory; recursive = true, force = true)
    got = String(pack.content_tree_hash)
    got == want || throw(
        ErrorException("shipped tree content_tree_hash mismatch on controller: $(got) != $(want)"),
    )
    ship_id = get(rec, "ship_id", nothing)
    if ship_id isa AbstractString
        _PACKED_SHIP_FILES[] = (
            String(ship_id), copy(pack.content_file_digests), copy(pack.executable_ship_rels),
        )
    end
    return nothing
end
public assert_controller_shipped_tree_current!

"""SSH workers run the extracted tree. Local workers share the controller project."""
function _worker_runs_extracted_tree(pid::Integer)::Bool
    try
        w = Distributed.map_pid_wrkr[Int(pid)]
        return w isa Distributed.Worker && w.manager isa Distributed.SSHManager
    catch
        return false
    end
end

"""
Worker-site check as an expr for `Core.eval`. Names no DistSSHRun binding.

The hash covers the shipped paths only, same rule as `_payload_tree_hash`.
"""
function _worker_shipped_tree_verify_expr(rec::AbstractDict)
    expect_hash = get(rec, "content_tree_hash", nothing)
    want = expect_hash isa AbstractString ? strip(String(expect_hash)) : ""
    rows = _deploy_content_file_digests(rec)
    exec = _deploy_executable_ship_rels(rec)
    exec_payload = exec === nothing ? nothing : String[string(r) for r in exec]
    depth = _project_depth_in_ship(rec)
    return quote
        let want = $(want), rows = $(rows), exec_rels = $(exec_payload), depth = $(depth)
            SHA = Base.require(Base.PkgId($(_WORKER_SHIP_SHA_UUID), "SHA"))
            Tar = Base.require(Base.PkgId($(_WORKER_SHIP_TAR_UUID), "Tar"))
            function blob_hex(data::AbstractVector{UInt8})
                ctx = SHA.SHA1_CTX()
                SHA.update!(ctx, codeunits(string("blob ", length(data), "\0")))
                SHA.update!(ctx, data)
                return SHA.bytes2hex(SHA.digest!(ctx))
            end
            function node_digest(root, rel)
                dest = joinpath(root, split(rel, '/'; keepempty = false)...)
                if islink(dest)
                    return blob_hex(Vector{UInt8}(codeunits(String(readlink(dest)))))
                elseif isfile(dest)
                    return blob_hex(read(dest))
                else
                    error(string("shipped path is not a file or symlink: ", rel))
                end
            end
            function format_paths(paths)
                shown = String[string(p) for p in paths]
                length(shown) <= 12 && return join(shown, ", ")
                return string(join(shown[1:12], ", "), ", … (", length(shown), " total)")
            end
            function payload_included(rel, allowed)
                rel == "." && return true
                rel in allowed && return true
                prefix = string(rel, "/")
                for shipped in allowed
                    startswith(shipped, prefix) && return true
                end
                return false
            end
            proj = Base.active_project()
            proj === nothing && error("worker has no active project for shipped-tree verify")
            root = isfile(proj) ? dirname(String(proj)) : String(proj)
            for _ in 1:depth
                root = dirname(root)
            end
            if !isempty(want)
                allowed = Set{String}(String[first(p) for p in rows])
                buf = IOBuffer()
                Tar.create(root, buf) do path
                    rel = replace(relpath(path, root), '\\' => '/')
                    return payload_included(rel, allowed)
                end
                seekstart(buf)
                got = String(Tar.tree_hash(buf; algorithm = "git-sha1", skip_empty = true))
                got == want ||
                    error(string("shipped tree content_tree_hash mismatch on worker: ", got, " != ", want))
            end
            if !isempty(rows)
                rels = String[first(p) for p in rows]
                mode_hits = String[]
                exec_set = exec_rels === nothing ? nothing : Set(exec_rels)
                for rel in rels
                    dest = joinpath(root, split(rel, '/'; keepempty = false)...)
                    isfile(dest) && !islink(dest) || continue
                    mode = filemode(dest) & 0o777
                    if exec_set !== nothing
                        target = rel in exec_set ? 0o555 : 0o444
                        mode == target || push!(mode_hits, rel)
                    else
                        if (mode & 0o222) != 0
                            push!(mode_hits, rel)
                        elseif mode != 0o444 && mode != 0o555
                            push!(mode_hits, rel)
                        end
                    end
                end
                isempty(mode_hits) || error(
                    string(
                        "shipped tree read-only violation on worker: ",
                        format_paths(mode_hits),
                    ),
                )
                digest_hits = String[]
                for (rel, blob) in rows
                    dest = joinpath(root, split(rel, '/'; keepempty = false)...)
                    if !(isfile(dest) || islink(dest))
                        push!(digest_hits, rel)
                        continue
                    end
                    node_digest(root, rel) == blob || push!(digest_hits, rel)
                end
                isempty(digest_hits) || error(
                    string(
                        "shipped tree content digest mismatch on worker: ",
                        format_paths(digest_hits),
                    ),
                )
            end
            nothing
        end
    end
end

"""
The check of the code on the hosts as an expr, or `nothing` when there is none to run.

Without a list of the shipped files the run says that it did not check.
"""
function _host_tree_check_expr()
    rec = _selected_ship_record()
    rec === nothing && return nothing
    if isempty(_deploy_content_file_digests(rec))
        print_warn(
            "Code on the hosts not checked: the deploy record there does not list the files " *
                "of ship $(get(rec, "ship_id", "?")).\n",
        )
        return nothing
    end
    return _worker_shipped_tree_verify_expr(rec)
end

function _host_shipped_tree_error(site::AbstractString, detail::AbstractString)::String
    return join(
        [
            "what: the code on a host is not the code that was sent",
            "where: $(site)",
            "why: a file of the ship changed there after it was sent ($(detail))",
            "fix: run setup ship-tree and setup instantiate again. They make a new folder",
        ],
        "\n",
    )
end

"""First line of `text` from the check itself, else the whole text."""
function _tree_check_detail(text::AbstractString)::String
    m = match(r"shipped (?:tree|path)[^\n]*", text)
    return m === nothing ? String(strip(text)) : String(m.match)
end

function verify_workers_shipped_trees!()
    pids = filter(_worker_runs_extracted_tree, _live_owned_worker_ids())
    isempty(pids) && return nothing
    expr = _host_tree_check_expr()
    expr === nothing && return nothing
    for pid in pids
        try
            remotecall_fetch(Core.eval, pid, Main, expr)
        catch e
            e isa Distributed.RemoteException || rethrow()
            detail = _tree_check_detail(sprint(showerror, e.captured.ex))
            throw(ErrorException(_host_shipped_tree_error("worker $(pid)", detail)))
        end
    end
    return nothing
end
public verify_workers_shipped_trees!

"""
The same check for `go`, before a slot starts: one Julia for each host.

`project_on_host` is the `--project` of the slots. The expr goes over stdin as text,
because a list of many files does not fit on a command line.
"""
function verify_go_hosts_shipped_trees!(
        hosts::AbstractVector{<:AbstractString},
        project_on_host::AbstractString,
        julia,
    )
    isempty(hosts) && return nothing
    expr = _host_tree_check_expr()
    expr === nothing && return nothing
    payload = string(expr)
    spec = julia isa AbstractString ? String(julia) : nothing
    details = asyncmap(hosts) do host
        return _go_host_tree_problem(String(host), String(strip(project_on_host)), spec, payload)
    end
    bad = String["$(h): $(d)" for (h, d) in zip(hosts, details) if d !== nothing]
    isempty(bad) && return nothing
    where_hosts = join(String[String(h) for (h, d) in zip(hosts, details) if d !== nothing], ", ")
    throw(ErrorException(_host_shipped_tree_error(where_hosts, join(bad, "; "))))
end

"""What is wrong with the tree on `host`, or `nothing`."""
function _go_host_tree_problem(
        host::String,
        project_on_host::String,
        spec::Union{Nothing, String},
        payload::String,
    )::Union{Nothing, String}
    pinned = pin_remote_julia(host, spec)
    pinned === nothing && throw(ArgumentError("Julia not found on remote host $(host)"))
    inner = string(
        "JULIA_LOAD_PATH=", posix_quote(_LAUNCH_LOAD_PATH), " ", _remote_julia_path_sh(pinned),
        " --startup-file=no --project=", _remote_shell_path_word(project_on_host),
        " -e ", posix_quote("include_string(Main, read(stdin, String))"),
    )
    err = IOBuffer()
    cmd = _host_sync_remote_shell_cmd(host, inner; forward_stdin = true)
    proc = run_ssh(
        pipeline(ignorestatus(cmd); stdin = IOBuffer(payload), stdout = devnull, stderr = err);
        wait = true,
    )
    code = DistSSHBase.shell_status(proc)
    code == 0 && return nothing
    text = String(take!(err))
    occursin("shipped ", text) && return _tree_check_detail(text)
    throw(ErrorException("could not check the code on $(host) (exit $(code))\n$(strip(text))"))
end

"""At job end, warn once when this project is no longer the ship of the run. True when it is not."""
function note_controller_shipped_tree_drift!(project::AbstractString; output_dirs = ())::Bool
    rec = _selected_ship_record()
    rec === nothing && return false
    expect_hash = get(rec, "content_tree_hash", nothing)
    expect_hash isa AbstractString || return false
    root = canonical_local_path(project)
    got = _verify_content_tree_hash(
        root, "controller"; omit_rels = _run_output_rels(root, output_dirs),
    )
    want = strip(String(expect_hash))
    got == want && return false
    msg = "controller source tree changed after ship (content_tree_hash $(got) != deployed $(want))"
    _note_provenance_shipped_tree_drift!(got, want)
    cli_println(msg)
    return true
end
public note_controller_shipped_tree_drift!

const _PROVENANCE_SHIPPED_TREE_DRIFT = Ref{Union{Nothing, Dict{String, String}}}(nothing)

function _note_provenance_shipped_tree_drift!(got::AbstractString, want::AbstractString)
    _PROVENANCE_SHIPPED_TREE_DRIFT[] = Dict{String, String}(
        "observed" => String(got),
        "deployed" => String(want),
    )
    return nothing
end

function _shipped_tree_drift_provenance()::Union{Nothing, Dict{String, String}}
    return _PROVENANCE_SHIPPED_TREE_DRIFT[]
end

function announce_forced_ignore_ship!(forced::AbstractVector{<:AbstractString})
    isempty(forced) && return nothing
    rels = sort(String[string(p) for p in forced])
    line = string("ship includes ignore-rule files: ", join(rels, ", "))
    cli_println(line)
    _note_forced_ignore_ship_provenance!(rels)
    return nothing
end
public announce_forced_ignore_ship!

const _PROVENANCE_FORCED_IGNORE = Ref{Union{Nothing, Vector{String}}}(nothing)

function _note_forced_ignore_ship_provenance!(rels::Vector{String})
    _PROVENANCE_FORCED_IGNORE[] = rels
    return nothing
end

function _forced_ignore_ship_provenance()::Union{Nothing, Vector{String}}
    return _PROVENANCE_FORCED_IGNORE[]
end
