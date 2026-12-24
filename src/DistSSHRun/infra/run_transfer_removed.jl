# Run commands no longer transfer code (#386). Reject removed CLI flags and API kwargs.

function _run_transfer_m()::String
    return _kit_user_cli_m()
end

function _hint_setup_ship_tree(command::AbstractString)::String
    m = _run_transfer_m()
    return string(
        "Run `$m setup ship-tree HOST`, then `$m setup instantiate HOST`, ",
        "then `$m $command --ship-id ID`.",
    )
end

"""Reject a removed transfer flag on `go` / `drive` CLI."""
function _reject_run_transfer_cli!(command::AbstractString, flag::AbstractString)
    m = _run_transfer_m()
    if flag in ("--git-sync", "--sync")
        throw(
            ArgumentError(
                join_explained_message(
                    "$(command): $(flag) was removed; $m no longer transfers code on run.",
                    _hint_setup_ship_tree(command),
                ),
            ),
        )
    elseif flag == "--ship-tree"
        throw(
            ArgumentError(
                join_explained_message(
                    "$(command): --ship-tree was removed; $m no longer transfers code on run.",
                    _hint_setup_ship_tree(command),
                ),
            ),
        )
    elseif flag in ("--skip-git-sync", "--skip-sync")
        throw(
            ArgumentError(
                join_explained_message(
                    "$(command): $(flag) was removed.",
                    "Default is already no pre-run sync; use setup to deploy.",
                ),
            ),
        )
    elseif flag == "--skip-git-guard"
        throw(
            ArgumentError(
                join_explained_message(
                    "$(command): --skip-git-guard was removed from run.",
                    "`setup ship-tree` sends the working tree as it is.",
                ),
            ),
        )
    elseif flag == "--allow-external-symlinks"
        throw(
            ArgumentError(
                join_explained_message(
                    "$(command): --allow-external-symlinks was removed; pass it to `$(m) setup ship-tree`.",
                    "Run `$(m) help setup`.",
                ),
            ),
        )
    else
        throw(
            ArgumentError(
                join_explained_message(
                    "$(command): $(flag) was removed; $m no longer transfers code on run.",
                    "Run `$(m) help setup`.",
                ),
            ),
        )
    end
end

"""Reject `sync=` / `sync_mode` on run APIs (`go!`, `drive!`, `pipeline!`, `execute!`)."""
function _reject_run_transfer_kw!(
        api::AbstractString,
        sync::Union{Symbol, Bool, Nothing};
        surface::Symbol = :api,
    )
    surface = _normalize_hint_surface(surface)
    if sync === nothing || sync === false
        return nothing
    end
    sym = sync isa Symbol ? sync : nothing
    m = _run_transfer_m()
    if sym === :rsync
        _throw_rsync_removed()
    elseif sym === :sync
        throw(
            ArgumentError(
                join_explained_message(
                    "$api: sync=:sync was removed; $m no longer transfers on run.",
                    "Use `setup!(session, :ship_tree)` or CLI `setup ship-tree`.",
                ),
            ),
        )
    elseif sym === :git_sync
        throw(
            ArgumentError(
                join_explained_message(
                    "$api: sync=:git_sync was removed; $m no longer transfers on run.",
                    _hint_setup_ship_tree(startswith(api, "drive") ? "drive" : "go"),
                ),
            ),
        )
    elseif sym === :ship_tree
        cmd = startswith(api, "drive") ? "drive" : "go"
        throw(
            ArgumentError(
                join_explained_message(
                    "$api: sync=:ship_tree was removed; $m no longer transfers on run.",
                    _hint_setup_ship_tree(cmd),
                ),
            ),
        )
    else
        throw(
            ArgumentError(
                join_explained_message(
                    "$api: sync=$(repr(sync)) was removed; $m no longer transfers on run.",
                    "Run `$(m) help setup`.",
                ),
            ),
        )
    end
end

"""Script outside `project` cannot run without setup ship-tree (and optional extra file)."""
function _reject_script_outside_project_run!(
        command::AbstractString,
        project::AbstractString,
        script_path::AbstractString;
        ship_id::Union{Nothing, AbstractString} = nothing,
        remote_argv::Bool = false,
    )
    remote_argv && return nothing
    _script_inside_project(project, script_path) && return nothing
    ship_id !== nothing && return nothing
    m = _run_transfer_m()
    throw(
        ArgumentError(
            join_explained_message(
                "$(command): script must be inside project ($(canonical_local_path(project))): $(canonical_local_path(script_path))",
                string(
                    "Ship it with `$(m) setup ship-tree HOST` (extra files supported), ",
                    "then run with `--ship-id ID`.",
                ),
            ),
        ),
    )
end
