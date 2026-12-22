# sync! — ship the project via shared DistSSHRun cores (not CLI argv).

"""
    sync!(session::DistSSHSession; mode=:ship_tree)

Send the local project to SSH hosts (call explicitly; go/drive do not call this).

Packs the project (each directory's `.gitignore`) into a tar and extracts it under
`ships/<ship_id>/src/`. `:ship_tree` is the only mode.

API calls do not prompt. The setup CLI prompts unless `--yes`.

Also available as `setup!(session, :ship_tree)`.

Returns [`SyncResult`](@ref). [`result_content_tree_hash`](@ref) and
[`result_ship_id`](@ref) read that ship.
"""
function sync!(
        session::DistSSHSession;
        mode = :ship_tree,
        allow_external_symlinks::Bool = false,
        await_inputs::Bool = true,
        extra_files::Vector{String} = String[],
    )::SyncResult
    # Untyped kw: JETLS treats omitted kwargs as `nothing`, not `Union{Symbol,Bool}`.
    mode === false && throw(ArgumentError("sync!: mode=false means skip sync; do not call sync!"))
    kind = mode
    kind isa Symbol && _reject_removed_git_setup_mode!("sync!", kind)
    kind === :rsync && _throw_rsync_removed()
    kind === :ship_tree || throw(
        ArgumentError(
            "sync! mode must be :ship_tree, got $(repr(kind))",
        )
    )
    check_setup_options!(kind; extra_files = extra_files)
    isempty(session.hosts) && throw(
        ArgumentError(
            explain_no_hosts(; surface = hint_surface(session), kind = :ssh),
        )
    )
    return _with_kit_inproc_run!(:sync) do
        return _with_session_env!(session) do
            warn_project_sshflags(session.project)
            remote_path = remote_deploy_root(
                session.project; cli_override = session.remote,
            )
            raw = ship_tree!(
                session.project,
                session.hosts,
                remote_path;
                confirm = session_confirms(session),
                path_anchor = session.project,
                allow_external_symlinks = allow_external_symlinks,
                await_inputs = await_inputs,
                extra_files = extra_files,
            )
            return _sync_result_from_ship(raw)
        end
    end
end

function _sync_result_from_ship(raw::ShipTreeResult)::SyncResult
    if raw.cancelled
        return SyncResult(
            true, HostResult[];
            ok = false,
            content_tree_hash = raw.content_tree_hash,
            ship_id = raw.ship_id,
        )
    end
    failed = count(hr -> !hr.ok, raw.host_results)
    return SyncResult(
        false, raw.host_results;
        ok = failed == 0,
        content_tree_hash = raw.content_tree_hash,
        ship_id = raw.ship_id,
    )
end
