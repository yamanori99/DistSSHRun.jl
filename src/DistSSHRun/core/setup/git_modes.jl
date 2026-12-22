# Errors for the removed git delivery (CLI git-* / API :git_*) and other removed names.

const _REMOVED_GIT_SETUP_SUBCOMMANDS =
    ("git-clone", "git-sync", "git-pull", "clone", "sync", "pull")
const _REMOVED_GIT_SETUP_MODES =
    (:git_clone, :git_sync, :git_pull, :clone, :sync, :pull)

"""Reject a removed `setup` git subcommand or its old `--clone` / `--sync` / `--pull` flag."""
function _throw_setup_removed_git_subcommand!(name::AbstractString)
    bare = startswith(name, "--") ? name[3:end] : String(name)
    bare in _REMOVED_GIT_SETUP_SUBCOMMANDS || return nothing
    throw(
        ArgumentError(
            join_explained_message(
                "setup $(name) was removed; code is sent only with `$(cli_m()) setup ship-tree HOST`.",
                "Then run `$(cli_m()) setup instantiate HOST`.",
            ),
        ),
    )
end

"""Reject a removed git delivery mode of `setup!` or `sync!`."""
function _reject_removed_git_setup_mode!(api::AbstractString, mode::Symbol)
    mode in _REMOVED_GIT_SETUP_MODES || return nothing
    throw(
        ArgumentError(
            join_explained_message(
                "$api $(repr(mode)) was removed; code is sent only with :ship_tree.",
                "Use `setup!(session, :ship_tree, :instantiate)`.",
            ),
        ),
    )
end

function _throw_drive_removed_sync_script_flag!()
    throw(
        ArgumentError(
            join_explained_message(
                "drive --sync-script was removed; use --worker-include",
                "Run `$(cli_m()) help drive` for flags.",
            ),
        ),
    )
end

"""Reject `drive!` `sync_script=` (renamed to `worker_include=`)."""
function _reject_removed_drive_worker_include_kw!(sync_script::Union{Nothing, Bool})
    sync_script === nothing && return
    throw(
        ArgumentError(
            join_explained_message(
                "drive! sync_script= was removed; use worker_include=",
                "CLI: --worker-include.",
            ),
        ),
    )
end
