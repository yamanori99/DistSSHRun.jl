# Prune `.distssh` and legacy `.distsshkit` {go,drive,setup,runs} leaves without wiping the deploy tree.

"""Kit leaf dirs under `root` that match. Throws when one is not made by DistSSHRun."""
function _matching_kit_leaf_dirs(
        root::AbstractString;
        older_days::Union{Nothing, Integer} = nothing,
        id::Union{Nothing, AbstractString} = nothing,
        skip_setup::Union{Nothing, AbstractString} = nothing,
    )::Vector{String}
    isdir(root) || return String[]
    idn = id === nothing ? nothing : _parse_kit_job_id(String(id))
    skip = skip_setup === nothing ? nothing : realpath(String(skip_setup))
    victims = String[]
    for (dir, _, _) in walkdir(String(root); onerror = Returns(nothing))
        DistSSHBase.is_local_state_dir_name(basename(dir)) || continue
        go = joinpath(dir, "go")
        if isdir(go)
            for child in readdir(go; join = true)
                isdir(child) || continue
                _prune_id_ok(basename(child), idn) || continue
                _prune_age_ok(child, older_days) || continue
                push!(victims, child)
            end
        end
        runs = joinpath(dir, "runs")
        if isdir(runs)
            for kind_dir in readdir(runs; join = true)
                isdir(kind_dir) || continue
                for child in readdir(kind_dir; join = true)
                    isdir(child) || continue
                    _prune_id_ok(basename(child), idn) || continue
                    _prune_age_ok(child, older_days) || continue
                    push!(victims, child)
                end
            end
        end
        if idn === nothing
            for kind in ("drive", "setup")
                p = joinpath(dir, kind)
                isdir(p) || continue
                if kind == "setup" && skip !== nothing && isdir(p) &&
                        realpath(p) == skip
                    continue
                end
                _prune_age_ok(p, older_days) || continue
                push!(victims, p)
            end
        end
    end
    for p in victims
        isdir(p) || continue
        _assert_kit_tree_stamps_owned!(p)
    end
    return victims
end

"""Remove matching kit leaf dirs under `root`. Returns the number removed."""
function prune_kit_leaf_dirs!(
        root::AbstractString;
        older_days::Union{Nothing, Integer} = nothing,
        id::Union{Nothing, AbstractString} = nothing,
        skip_setup::Union{Nothing, AbstractString} = nothing,
    )::Int
    victims = _matching_kit_leaf_dirs(
        root; older_days = older_days, id = id, skip_setup = skip_setup,
    )
    refused = String[]
    n = 0
    for p in victims
        isdir(p) || continue
        if islink(p)
            push!(refused, "refusing to prune symlink leaf $p")
            continue
        end
        reason = _output_lock_prune_block(p)
        if reason !== nothing
            push!(refused, reason)
            continue
        end
        born_st = stat(p)
        release = try
            output_dir_lock!(p)
        catch e
            e isa ArgumentError || rethrow()
            push!(refused, e.msg)
            continue
        end
        removed = false
        try
            self = joinpath(p, _OUTPUT_LOCK_NAME)
            reason = _output_lock_prune_block(p; skip = self)
            if reason !== nothing
                push!(refused, reason)
                continue
            end
            stage = mktempdir(dirname(p); prefix = ".prune-")
            aside = joinpath(stage, basename(p))
            try
                mv(p, aside)
                rm(stage; recursive = true, force = true)
            catch err
                if !ispath(p) && isdir(aside)
                    mv(aside, p)
                end
                if isdir(stage) && isempty(readdir(stage))
                    rm(stage)
                end
                rethrow(err)
            end
            removed = true
            n += 1
        finally
            release()
            if !removed && isdir(p) && !islink(p)
                st = stat(p)
                if st.device == born_st.device && st.inode == born_st.inode
                    _restore_dir_mtime(p, born_st.mtime)
                end
            end
        end
    end
    isempty(refused) || throw(ArgumentError(join(unique(refused), "\n")))
    return n
end

"""Refuse prune when any `run.toml` under `root` is present but not DistSSHRun-owned."""
function _assert_kit_tree_stamps_owned!(root::AbstractString)
    for (dir, dirs, files) in walkdir(String(root))
        ("run.toml" in files || "run.toml" in dirs) || continue
        stamp = joinpath(dir, "run.toml")
        # FIFO / directory / symlink / dangling link: do not `open` (a FIFO waits
        # for a writer; `isfile` follows links).
        if islink(stamp) || !isfile(stamp)
            throw(ArgumentError("refusing to prune unowned run leaf $dir"))
        end
        raw = read_kit_run_toml(stamp)
        if raw === nothing || !_kit_run_toml_owned(raw)
            throw(ArgumentError("refusing to prune unowned run leaf $dir"))
        end
    end
    return nothing
end

function _prune_id_ok(name::AbstractString, id::Union{Nothing, String})::Bool
    id === nothing && return true
    job = _leaf_job_id(name)
    job === nothing && return false
    return job == id
end

function _prune_age_ok(path::AbstractString, older_days::Union{Nothing, Integer})::Bool
    older_days === nothing && return true
    return (time() - mtime(path)) >= Float64(older_days) * 86400
end

"""Put the directory mtime back to `stamp` seconds since the epoch."""
function _restore_dir_mtime(path::AbstractString, stamp::Real)
    sec = Clong(floor(Int, Float64(stamp)))
    buf = Clong[sec, sec]
    ccall(:utime, Cint, (Cstring, Ptr{Clong}), path, buf) == 0 ||
        throw(ArgumentError("prune: could not restore mtime $path"))
    return nothing
end

"""
Prune kit run leaves on localhost (`project`) and SSH hosts (`remote_path`).

Does not delete the project tree. Confirm unless `confirm=false`.
"""
function prune_kit_leaves(
        hosts::Vector{String},
        remote_path::AbstractString,
        project::AbstractString;
        confirm::Bool = true,
        older_days::Union{Nothing, Integer} = nothing,
        id::Union{Nothing, AbstractString} = nothing,
        skip_setup::Union{Nothing, AbstractString} = nothing,
        include_local::Bool = true,
    )::NamedTuple
    remote_path = _checked_remote_dest(remote_path)
    _refuse_depot_target(remote_path)
    id = id === nothing ? nothing : _parse_kit_job_id(String(id))
    if confirm
        cancelled = with_kit_progress_suspended() do
            print_err("  This will DELETE .distssh (and legacy .distsshkit) go/drive/setup/runs leaves.\n")
            println_fatal("  Local project: $project")
            println_fatal("  Remote path: $remote_path")
            println_fatal("  Hosts: $(join(hosts, ", "))")
            older_days !== nothing && println_fatal("  older-than: $older_days day(s)")
            id !== nothing && println_fatal("  id: $id")
            println_fatal("  Deploy tree and output/ are left alone.")
            println_fatal()
            cli_confirm("Type 'prune' to confirm: "; keyword = "prune") || begin
                println_fatal("Cancelled.")
                return true
            end
            println_fatal()
            return false
        end
        cancelled && return (; cancelled = true, succeeded = 0, failed = 0, hosts = HostResult[])
    end

    if include_local
        kit_spin!("  localhost: ") do
            prune_kit_leaf_dirs!(
                project;
                older_days = older_days,
                id = id,
                skip_setup = skip_setup,
            )
            return nothing
        end
        print_ok("✓")
        cli_println()
    end

    succeeded = 0
    failed = 0
    host_results = HostResult[]
    for host in hosts
        _setup_host_span!(host, :running)
        err_buf = IOBuffer()
        try
            kit_spin!("  $host: ") do
                locks = read(
                    pipeline(
                        _host_sync_remote_shell_cmd(host, _list_locks_shell(remote_path));
                        stderr = err_buf,
                    ),
                    String,
                )
                cmd = _prune_remote_shell(
                    remote_path;
                    older_days = older_days, id = id, released = _released_lock_owners(locks),
                )
                read(pipeline(_host_sync_remote_shell_cmd(host, cmd); stderr = err_buf), String)
                return nothing
            end
            print_ok("✓")
            cli_println()
            succeeded += 1
            push!(host_results, HostResult(host, true, "pruned"))
            _setup_host_span!(host, :ok)
        catch e
            detail = strip(String(take!(err_buf)))
            report_remote_failure(e; stderr = detail)
            failed += 1
            msg = isempty(detail) ? sprint(showerror, e) : detail
            push!(host_results, HostResult(host, false, msg))
            _setup_host_span!(host, :fail)
        end
    end
    return (; host_op_result(succeeded = succeeded, failed = failed)..., hosts = host_results)
end

"""Shell that prints every lock file under `remote_path`."""
function _list_locks_shell(remote_path::AbstractString)::String
    pq = _remote_shell_path_word(remote_path)
    return "[ ! -d $pq ] || find $pq/ -name $_OUTPUT_LOCK_NAME -type f -exec cat {} + 2>/dev/null || true"
end

"""`released` has the lock owners that ended on this machine ([`_released_lock_owners`](@ref)).

With `dry_run`, nothing is removed. The script prints the size in KiB and the path of each
leaf that would be.
"""
function _prune_remote_shell(
        remote_path::AbstractString;
        released::AbstractString = "",
        older_days::Union{Nothing, Integer} = nothing,
        id::Union{Nothing, AbstractString} = nothing,
        dry_run::Bool = false,
    )::String
    pq = _remote_shell_path_word(remote_path)
    # `$pq` is its own word, same as delete. Do not paste it into double quotes.
    older = older_days === nothing ? "" : string(Int(older_days))
    # Quote the given text. `prune_kit_leaves` parses a job id first.
    # ShellCheck feeds this builder values that are not job ids.
    idn = id === nothing ? "" : String(id)
    idq = posix_quote(idn)
    older_q = posix_quote(older)
    return """
    # DISTSSH_INTERNAL_PRUNE_LEAVES
    $(_remote_run_toml_owned_check_sh())
    $(_output_lock_hold_shell_helpers())
    root=$pq
    older=$older_q
    id=$idq
    dry_run=$(dry_run ? "1" : "")
    _distssh_released=$(posix_quote(released))
    [ -d "\$root" ] || exit 0
    if test -L "\$root"; then
      printf 'refusing to prune symlink %s\\n' $pq >&2
      exit 1
    fi
    _distssh_target=\$(cd -P "\$root" && pwd -P) || exit 1
    _distssh_home=\$(cd -P ~ && pwd -P) || exit 1
    if [ "\$_distssh_target" = "\$_distssh_home" ] || [ "\$_distssh_target" = / ]; then
      printf 'refusing to prune %s\\n' "\$_distssh_target" >&2
      exit 1
    fi
    if test -d "\$_distssh_home/.julia"; then
      _distssh_depot=\$(cd -P "\$_distssh_home/.julia" && pwd -P) || exit 1
      if [ "\$_distssh_target" = "\$_distssh_depot" ]; then
        printf 'refusing to prune %s\\n' "\$_distssh_depot" >&2
        exit 1
      fi
    fi
    _distssh_consider() {
      _child=\$1
      # The victims file is line-oriented. A newline in a go/ or runs/ leaf
      # is not covered by the .distsshkit walk. The walk runs in this shell,
      # so the flag is visible after the loop.
      if printf "%s" "\$_child" | awk "NR>1 { e = 1 } END { exit e ? 0 : 1 }"; then
        _distssh_nlhit=1
        return 0
      fi
      base=\$(basename "\$_child")
      if [ -n "\$id" ]; then
        # Old mawk (Debian 12, Ubuntu 22.04) takes `{8}` in a pattern for plain text.
        _job=\$(printf '%s\\n' "\$base" | awk '
          {
            s = \$0
            t = s
            acc = 0
            pos = 0
            while (match(t, /_[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z/)) {
              pos = acc + RSTART
              acc = acc + RSTART
              t = substr(t, RSTART + 1)
            }
            if (pos == 0) exit 0
            rest = substr(s, pos + 17)
            if (rest ~ /^-[0-9]+\$/) exit 0
            if (rest ~ /^-[0-9]+_/) {
              sub(/^-[0-9]+_/, "", rest)
              printf "%s", rest
              exit 0
            }
            if (substr(rest, 1, 1) == "_") {
              printf "%s", substr(rest, 2)
              exit 0
            }
            exit 0
          }
        ')
        [ -n "\$_job" ] || return 0
        [ "\$_job" = "\$id" ] || return 0
      fi
      if [ -n "\$older" ] && [ "\$older" != 0 ]; then
        # find -mtime +N is > N days; local prune is >= DAYS.
        [ -n "\$(find "\$_child" -maxdepth 0 -mtime +"\$((older - 1))" 2>/dev/null)" ] || return 0
      fi
      if _distssh_tree_blocks "\$_child"; then
        printf '%s\\n' "\$_child" >> "\$_distssh_refused" || return 1
        return 0
      fi
      printf '%s\\n' "\$_child" >> "\$_distssh_victims" || return 1
      return 0
    }
    _distssh_record_fail() {
      rm -f "\$_distssh_victims" "\$_distssh_refused" "\$_distssh_kits"
      printf 'refusing to prune: could not record a leaf\\n' >&2
      exit 1
    }
    # The walk below reads find output by line. A newline in a parent of
    # `.distsshkit` splits that path, and the prefix can be pruned.
    # `{}` is last so BSD find accepts it. The child reports a newline hit
    # on stdout, so a failed disk write cannot hide the hit.
    if ! _distssh_nlhits=\$(find "\$root" \\( -type d -name .distssh -o -type d -name .distsshkit \\) -exec sh -c '
      if printf "%s" "\$1" | awk "NR>1 { e = 1 } END { exit e ? 0 : 1 }"; then
        printf x
      fi
      exit 0
    ' sh {} \\; 2>/dev/null); then
      printf 'refusing to prune: could not scan state directories\\n' >&2
      exit 1
    fi
    if [ -n "\$_distssh_nlhits" ]; then
      printf 'refusing to prune a path that contains a newline\\n' >&2
      exit 1
    fi
    _distssh_victims=\$(mktemp) || {
      printf 'refusing to prune: could not scan state directories\\n' >&2
      exit 1
    }
    _distssh_refused=\$(mktemp) || {
      rm -f "\$_distssh_victims"
      printf 'refusing to prune: could not scan state directories\\n' >&2
      exit 1
    }
    _distssh_kits=\$(mktemp) || {
      rm -f "\$_distssh_victims" "\$_distssh_refused"
      printf 'refusing to prune: could not scan state directories\\n' >&2
      exit 1
    }
    if ! : > "\$_distssh_kits"; then
      rm -f "\$_distssh_victims" "\$_distssh_refused" "\$_distssh_kits"
      printf 'refusing to prune: could not scan state directories\\n' >&2
      exit 1
    fi
    find "\$root" \\( -type d -name .distssh -o -type d -name .distsshkit \\) >> "\$_distssh_kits" 2>/dev/null || true
    _distssh_nlhit=
    while IFS= read -r kit; do
      go="\$kit/go"
      if [ -d "\$go" ]; then
        for child in "\$go"/*; do
          [ -d "\$child" ] || continue
          _distssh_consider "\$child" || _distssh_record_fail
        done
      fi
      runs="\$kit/runs"
      if [ -d "\$runs" ]; then
        for kinddir in "\$runs"/*; do
          [ -d "\$kinddir" ] || continue
          for child in "\$kinddir"/*; do
            [ -d "\$child" ] || continue
            _distssh_consider "\$child" || _distssh_record_fail
          done
        done
      fi
      if [ -z "\$id" ]; then
        for kind in drive setup; do
          p="\$kit/\$kind"
          [ -d "\$p" ] || continue
          _distssh_consider "\$p" || _distssh_record_fail
        done
      fi
    done < "\$_distssh_kits"
    rm -f "\$_distssh_kits"
    if [ -n "\$_distssh_nlhit" ]; then
      rm -f "\$_distssh_victims" "\$_distssh_refused"
      printf 'refusing to prune a path that contains a newline\\n' >&2
      exit 1
    fi
    # Local prune inspects every victim before rm. Do not rm the list
    # while a loop still reads it.
    _distssh_owned=1
    while IFS= read -r _child; do
      _bad=\$(_distssh_first_unowned_stamp "\$_child")
      if [ -n "\$_bad" ]; then
        printf 'refusing to prune unowned run leaf %s\\n' "\$(dirname "\$_bad")" >&2
        _distssh_owned=0
        break
      fi
    done < "\$_distssh_victims"
    if [ "\$_distssh_owned" != 1 ]; then
      rm -f "\$_distssh_victims" "\$_distssh_refused"
      exit 1
    fi
    _distssh_restore_mtime() {
      _path=\$1
      _sec=\$2
      [ -d "\$_path" ] || return 0
      case "\$_sec" in
        ''|*[!0-9]*) return 0 ;;
      esac
      touch -d "@\${_sec}" "\$_path" 2>/dev/null && return 0
      _fmt=\$(date -r "\$_sec" +%Y%m%d%H%M.%S 2>/dev/null) || return 0
      touch -t "\$_fmt" "\$_path" 2>/dev/null || true
    }
    _distssh_release_held() {
      _leaf=\$1
      _obs=\$2
      _when=\$3
      _lk="\$_leaf/.distssh.lock"
      [ -n "\$_obs" ] && [ -f "\$_lk" ] && _distssh_unlink_if_same "\$_lk" "\$_obs"
      _distssh_restore_mtime "\$_leaf" "\$_when"
    }
    # A run that another machine started. Only that machine can tell whether it ended.
    _distssh_foreign_owner() {
      find "\$1" -name .distssh.lock -type f 2>/dev/null | while IFS= read -r _f; do
        _distssh_one_blocks "\$_f" || continue
        _distssh_lock_complete "\$_f" || continue
        [ "\$_rec_host" != "\$(hostname)" ] || continue
        printf ' (a run on %s has not collected it. If that run has ended, prune from %s)' "\$_rec_host" "\$_rec_host"
        break
      done
    }
    _distssh_rm_fail=0
    while IFS= read -r _child; do
      if [ -L "\$_child" ]; then
        printf 'refusing to prune symlink leaf %s\\n' "\$_child" >&2
        _distssh_rm_fail=1
        continue
      fi
      [ -d "\$_child" ] || continue
      if _distssh_tree_blocks "\$_child"; then
        printf '%s\\n' "\$_child" >> "\$_distssh_refused" || _distssh_record_fail
        continue
      fi
      if [ -n "\$dry_run" ]; then
        du -sk "\$_child"
        continue
      fi
      _born=\$(stat -c '%Y' "\$_child" 2>/dev/null || stat -f '%m' "\$_child" 2>/dev/null || true)
      if ! _distssh_hold_lock "\$_child" ""; then
        printf '%s\\n' "\$_child" >> "\$_distssh_refused" || _distssh_record_fail
        continue
      fi
      _self="\$_child/.distssh.lock"
      _mine=\$(cat "\$_self" 2>/dev/null) || _mine=
      if _distssh_tree_blocks "\$_child" "\$_self"; then
        _distssh_release_held "\$_child" "\$_mine" "\$_born"
        printf '%s\\n' "\$_child" >> "\$_distssh_refused" || _distssh_record_fail
        continue
      fi
      _stage=\$(mktemp -d "\$(dirname "\$_child")/.prune-XXXXXX") || {
        _distssh_rm_fail=1
        _distssh_release_held "\$_child" "\$_mine" "\$_born"
        continue
      }
      _aside="\$_stage/\$(basename "\$_child")"
      if ! mv "\$_child" "\$_aside"; then
        _distssh_rm_fail=1
        rmdir "\$_stage"
        _distssh_release_held "\$_child" "\$_mine" "\$_born"
        continue
      fi
      if ! rm -rf "\$_stage"; then
        _distssh_rm_fail=1
        if [ ! -e "\$_child" ]; then
          mv "\$_aside" "\$_child" || true
        fi
        rmdir "\$_stage" 2>/dev/null || true
        _distssh_release_held "\$_child" "\$_mine" "\$_born"
      fi
    done < "\$_distssh_victims"
    rm -f "\$_distssh_victims"
    if [ -s "\$_distssh_refused" ]; then
      while IFS= read -r _child; do
        printf 'refusing to prune live lock %s%s\\n' "\$_child" "\$(_distssh_foreign_owner "\$_child")" >&2
      done < "\$_distssh_refused"
      rm -f "\$_distssh_refused"
      exit 1
    fi
    rm -f "\$_distssh_refused"
    if [ "\$_distssh_rm_fail" = 1 ]; then
      printf 'refusing to prune: could not remove a leaf\\n' >&2
      exit 1
    fi
    """
end
