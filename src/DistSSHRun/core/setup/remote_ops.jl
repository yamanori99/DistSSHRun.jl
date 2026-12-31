# Delete / instantiate / cleanup / ship CLI ops (shared display + counts).

# jetls: expect-next=binding/unused/global -- only tests use it
remote_dir_exists(host::String, remote_path::String)::Bool =
    _remote_dir_exists(host, remote_path)

# jetls: expect-next=binding/unused/global -- only tests use it
ensure_remote_dir(host::String, remote_path::String)::Bool =
    _ensure_remote_dir(host, remote_path)

# jetls: expect-next=binding/unused/global -- src/cli uses it
"""
    ship_to_remotes(hosts, remote_path, project; path_anchor=project)

Ship the project as a tar into `remote_path/ships/<ship_id>/src/` on each
host (`setup ship-tree`).

Returns `(cancelled, succeeded, failed)`:
- `cancelled=true` when the user did not confirm
- otherwise per-host ship outcomes (`succeeded` / `failed` counts)
"""
function ship_to_remotes(
        hosts::Vector{String},
        remote_path::String,
        project::AbstractString;
        path_anchor::AbstractString = project,
        allow_external_symlinks::Bool = false,
        extra_files::Vector{String} = String[],
    )::NamedTuple
    raw = ship_tree!(
        project,
        hosts,
        remote_path;
        confirm = true,
        report = true,
        path_anchor = path_anchor,
        allow_external_symlinks = allow_external_symlinks,
        extra_files = extra_files,
    )
    ok = count(hr -> hr.ok, raw.host_results)
    failed = count(hr -> !hr.ok, raw.host_results)
    return host_op_result(
        cancelled = raw.cancelled,
        succeeded = ok,
        failed = failed,
    )
end

# Shell helpers: missing run.toml is allowed; a present entry must be owned.
# Delete passes `ship` and scans `<deploy>/ships/<ship_id>/run.toml`. The confirmed
# delete path may be a git-work-tree ancestor of that deploy root. A missing
# `ships/` is not a stamp tree. A symlink `ships/` (including a dangling one)
# or a symlink directly under
# `ships/` is unowned (find would not inspect the target). Prune omits that
# mode and walks its
# candidate recursively, including nested stamps. Top-level `writer` /
# `kind` must match `_kit_run_toml_owned` (legacy `schema` lines are skipped).
# After the first table
# header (`[`, `[[`, optional leading space), only unclosed quotes or
# brackets are refused, so a `TOML.print` tree is owned. Duplicate
# `writer` / `kind` lines are unowned. It is not a TOML parser.
# A newline in a stamp path, a symlink or other
# non-regular `run.toml`, a failed checker write, and a scan error are unowned
# (fail closed), never a
# missing stamp and never ownership proof.
function _remote_run_toml_owned_check_sh()::String
    w_ere = _run_toml_writer_awk_ere()
    return """
            _distssh_find_stamps() {
              _distssh_find_root=\$1
              _distssh_find_ship=\$2
              shift 2
              if [ "\$_distssh_find_ship" = 1 ]; then
                find "\$_distssh_find_root" -mindepth 2 -maxdepth 2 -name run.toml "\$@"
              else
                find "\$_distssh_find_root" -name run.toml "\$@"
              fi
            }
            _distssh_first_unowned_stamp() {
              _root=\$1
              _ship=0
              _scan="\$_root"
              if [ -n "\${2-}" ]; then
                _ship=1
                _scan="\$_root/\$2"
                # find does not inspect a symlink ships/ or runs/ target; rm -rf of the
                # parent would still remove that target's children. A dangling
                # link is not a directory, so this must run before the missing
                # check.
                if [ -L "\$_scan" ]; then
                  printf '%s\\n' "\$_root"
                  return 0
                fi
                # Missing ships/ or runs/ is an unused layout, not a failed scan.
                if [ ! -d "\$_scan" ]; then
                  return 0
                fi
                _link=\$(find "\$_scan" -mindepth 1 -maxdepth 1 -type l) || {
                  printf '%s\\n' "\$_scan"
                  return 0
                }
                if [ -n "\$_link" ]; then
                  printf '%s\\n' "\$_link"
                  return 0
                fi
              fi
              _mark=\$(mktemp) || {
                printf '%s\\n' "\$_root"
                return 0
              }
              _awkf=\$(mktemp) || {
                rm -f "\$_mark"
                printf '%s\\n' "\$_root"
                return 0
              }
              _chk=\$(mktemp) || {
                rm -f "\$_mark" "\$_awkf"
                printf '%s\\n' "\$_root"
                return 0
              }
              if ! cat > "\$_awkf" << 'DSK_AWK'
    function unbalanced(s,    i, n, c, dq, sq, br, cu, esc, sqch) {
      n = length(s)
      dq = 0
      sq = 0
      br = 0
      cu = 0
      esc = 0
      sqch = sprintf("%c", 39)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (esc) { esc = 0; continue }
        if (dq) {
          if (c == "\\\\") { esc = 1; continue }
          if (c == "\\"") { dq = 0; continue }
          continue
        }
        if (sq) {
          if (c == sqch) { sq = 0; continue }
          continue
        }
        if (c == "#") return (br || cu) ? 1 : 0
        if (c == "\\"") {
          if (substr(s, i, 3) == "\\"\\"\\"") return 1
          dq = 1
          continue
        }
        if (c == sqch) {
          if (substr(s, i, 3) == sqch sqch sqch) return 1
          sq = 1
          continue
        }
        if (c == "[") br++
        else if (c == "]") { if (br == 0) return 1; br-- }
        else if (c == "{") cu++
        else if (c == "}") { if (cu == 0) return 1; cu-- }
      }
      if (dq || sq || br || cu || esc) return 1
      return 0
    }
    BEGIN { w = 0; k = 0; top = 1; bad = 0 }
    /^[ \\t]*#/ { next }
    /^[ \\t]*\$/ { next }
    { if (unbalanced(\$0)) { bad = 1; exit } }
    /^[ \\t]*\\[/ {
      top = 0
      next
    }
    top == 1 {
      if (\$0 ~ /^schema = /) { next }
      if (\$0 ~ /^writer = /) {
        if (w || \$0 !~ /$w_ere/) { bad = 1; exit }
        w = 1
        next
      }
      if (\$0 ~ /^kind = /) {
        if (k || \$0 !~ /^kind = "(go|drive|pipeline|ship)"\$/) { bad = 1; exit }
        k = 1
        next
      }
      if (\$0 ~ /^[A-Za-z_][A-Za-z0-9_]* = /) next
      if (\$0 ~ /^"[^"]+" = /) next
      if (\$0 ~ /^'[^']+' = /) next
      bad = 1
      exit
    }
    END { if (bad) exit 1; exit (w && k) ? 0 : 1 }
    DSK_AWK
              then
                rm -f "\$_mark" "\$_awkf" "\$_chk"
                printf '%s\\n' "\$_root"
                return 0
              fi
              if [ ! -s "\$_awkf" ]; then
                rm -f "\$_mark" "\$_awkf" "\$_chk"
                printf '%s\\n' "\$_root"
                return 0
              fi
              if ! cat > "\$_chk" << 'DSK_CHK'
    _mark=\$1
    _awkf=\$2
    _f=\$3
    if printf "%s" "\$_f" | awk "NR>1 { e = 1 } END { exit e ? 0 : 1 }"; then
      if ! printf "%s\\n" "\$_f" > "\$_mark"; then
        printf "%s\\n" "\$_f"
      fi
      exit 0
    fi
    if [ -L "\$_f" ] || [ ! -f "\$_f" ] || ! awk -f "\$_awkf" "\$_f"; then
      if ! printf "%s\\n" "\$_f" > "\$_mark"; then
        printf "%s\\n" "\$_f"
      fi
    fi
    exit 0
    DSK_CHK
              then
                rm -f "\$_mark" "\$_awkf" "\$_chk"
                printf '%s\\n' "\$_root"
                return 0
              fi
              if [ ! -s "\$_chk" ]; then
                rm -f "\$_mark" "\$_awkf" "\$_chk"
                printf '%s\\n' "\$_root"
                return 0
              fi
              # `{}` is last so BSD find accepts it. The child exits 0 when the
              # stamp is bad; find's status stays the scan, and the mark file
              # records the path. A non-regular run.toml is not opened.
              if ! _distssh_find_stamps "\$_scan" "\$_ship" -exec sh "\$_chk" "\$_mark" "\$_awkf" {} \\; 2>/dev/null; then
                if [ ! -s "\$_mark" ]; then
                  if ! printf '%s\\n' "\$_root" > "\$_mark"; then
                    printf '%s\\n' "\$_root"
                  fi
                fi
              fi
              if [ -s "\$_mark" ]; then
                cat "\$_mark"
                rm -f "\$_mark" "\$_awkf" "\$_chk"
                return 0
              fi
              rm -f "\$_mark" "\$_awkf" "\$_chk"
            }
            _distssh_assert_run_leaves_owned() {
              _root=\$1
              for _layout in ships runs; do
                _bad=\$(_distssh_first_unowned_stamp "\$_root" "\$_layout")
                if [ -n "\$_bad" ]; then
                  printf 'refusing to delete unowned run leaf %s\\n' "\$(dirname "\$_bad")" >&2
                  return 1
                fi
              done
              return 0
            }
    """
end

"""Shell that refuses a delete target that setup did not make, that holds another deploy root, or that a run uses.

- Made by setup: the deploy root has a ship stamp or a deploy record. An empty
  directory (`setup remote-root` makes one) needs no mark.
- Another deploy root: a ship stamp or a deploy record below the target that is
  not the one of this deploy root.
- In use: a live output lock (a `go` slot), or a Julia process whose command
  line names a path in the target (a `drive` worker has no lock on the host).
"""
function _remote_delete_refusals_sh()::String
    return raw"""
    _distssh_marks() {
      find "$1" \( -path '*/ships/*/run.toml' -o -path '*/.distssh/deploy.toml' -o -path '*/.distsshkit/deploy.toml' \) 2>/dev/null
    }
    _distssh_command_lines() {
      if [ -r /proc/self/cmdline ]; then
        for _p in /proc/[0-9]*; do
          tr '\000\n' '  ' 2>/dev/null < "$_p/cmdline" && echo
        done 2>/dev/null
        return 0
      fi
      ps -A -ww -o args=
    }
    _distssh_refuse_foreign_or_used() {
      _target=$1
      _deploy=$2
      _given=$3
      [ -d "$_target" ] || return 0
      [ -n "$(ls -A "$_target")" ] || return 0
      _marks=$(_distssh_marks "$_target") || {
        printf 'refusing to delete %s: could not read every directory in it\n' "$_target" >&2
        exit 1
      }
      _own=
      _other=
      while IFS= read -r _f; do
        # `find` has no fixed order, so the own marks can come after a foreign one.
        case "$_f" in
          '') continue ;;
          "$_deploy"/ships/*|"$_deploy"/.distssh/deploy.toml|"$_deploy"/.distsshkit/deploy.toml)
            _own=1
            continue
            ;;
        esac
        [ -z "$_other" ] || continue
        case "$_f" in
          */run.toml)
            grep -q '^writer = "DistSSH' "$_f" 2>/dev/null || continue
            ;;
        esac
        _other=$_f
      done << DSK_MARKS
    $_marks
    DSK_MARKS
      if [ -z "$_own" ]; then
        printf 'refusing to delete %s: it has no ship and no deploy record, so setup did not make it. Remove it by hand if it is yours to remove\n' "$_target" >&2
        exit 1
      fi
      if [ -n "$_other" ]; then
        printf 'refusing to delete %s: it holds another deploy root (%s). Delete that one first\n' "$_target" "$_other" >&2
        exit 1
      fi
      if _distssh_tree_blocks "$_target"; then
        printf 'refusing to delete %s: a run holds an output lock in it. Wait until the run has ended\n' "$_target" >&2
        exit 1
      fi
      # The first word is checked so that this script, whose text has the path, does not match.
      _used=$(_distssh_command_lines | _A="$_target" _B="$_given" awk '
        $1 ~ /julia[^\/]*$/ {
          line = $0 " "
          if (index(line, ENVIRON["_A"] "/") || index(line, ENVIRON["_A"] " ") ||
              index(line, ENVIRON["_B"] "/") || index(line, ENVIRON["_B"] " ")) { print "used"; exit }
        }
      ')
      if [ -n "$_used" ]; then
        printf 'refusing to delete %s: a Julia process on this host runs from it. Wait until the run has ended\n' "$_target" >&2
        exit 1
      fi
    }
    """
end

"""Remote `sh` that removes `remote_path` unless it is `/`, or is or holds that host's home or a depot.

The depots are `~/.julia` and each existing directory in `JULIA_DEPOT_PATH` as
the remote shell sees it. A directory that cannot be resolved stops the script.

The final path component must not be a symlink. Intermediate symlinks stay,
so `cd -P` / `pwd -P` can resolve them. The `test -L` check and `rm` are one
script. Flags are `rm -rf` only (BSD rm on macOS).

With `dry_run`, the script ends before `rm`. It prints the size in KiB and the path,
or nothing when the path does not exist.
"""
function _remote_delete_shell(
        remote_path::AbstractString,
        deploy_root::AbstractString = remote_path;
        dry_run::Bool = false,
    )::String
    pq = _remote_shell_path_word(remote_path)
    dq = _remote_shell_path_word(deploy_root)
    # `$pq` is its own word. A double-quoted echo would treat its quotes as
    # text and run `$(...)` in the path.
    return """
    $(_remote_run_toml_owned_check_sh())
    $(_output_lock_shell_helpers())
    $(_remote_delete_refusals_sh())
    _distssh_refuse_target_holding() {
      _distssh_kept=\$(cd -P "\$1" && pwd -P) || exit 1
      if [ "\$_distssh_target" = "\$_distssh_kept" ] ||
          [ "\$_distssh_kept" != "\${_distssh_kept#"\$_distssh_target"/}" ]; then
        printf 'refusing to delete %s: it is or holds %s\\n' "\$_distssh_target" "\$_distssh_kept" >&2
        exit 1
      fi
    }
    if test -L $pq; then
      printf 'refusing to delete symlink %s\\n' $pq >&2
      exit 1
    fi
    if test -e $pq; then
      _distssh_target=\$(cd -P $pq && pwd -P) || exit 1
      if [ "\$_distssh_target" = / ]; then
        printf 'refusing to delete %s\\n' "\$_distssh_target" >&2
        exit 1
      fi
      _distssh_refuse_target_holding ~
      if test -d ~/.julia; then
        _distssh_refuse_target_holding ~/.julia
      fi
      _distssh_depots="\${JULIA_DEPOT_PATH:-}:"
      while [ -n "\$_distssh_depots" ]; do
        _distssh_entry=\${_distssh_depots%%:*}
        _distssh_depots=\${_distssh_depots#*:}
        case "\$_distssh_entry" in
          '~') _distssh_entry=~ ;;
          '~'/*) _distssh_entry=~/"\${_distssh_entry#??}" ;;
        esac
        if test -d "\$_distssh_entry"; then
          _distssh_refuse_target_holding "\$_distssh_entry"
        fi
      done
      if test -e $dq; then
        _distssh_deploy=\$(cd -P $dq && pwd -P) || exit 1
        # Ship stamps live under the deploy root. Scan only when that path is
        # the confirmed target or a descendant of it.
        if [ "\$_distssh_deploy" = "\$_distssh_target" ] ||
            [ "\$_distssh_deploy" != "\${_distssh_deploy#"\$_distssh_target"/}" ]; then
          _distssh_assert_run_leaves_owned "\$_distssh_deploy" || exit 1
        fi
      fi
      _distssh_refuse_foreign_or_used "\$_distssh_target" "\${_distssh_deploy-}" $pq
    fi
    if [ -n "$(dry_run ? "1" : "")" ]; then
      test ! -e $pq || du -sk "\$_distssh_target"
      exit
    fi
    rm -rf $pq 2>/dev/null
    if test -e $pq; then
      chmod -R u+rwX $pq 2>/dev/null
      rm -rf $pq
    fi
    """
end

"""
Delete remote repositories.

Returns `(cancelled, succeeded, failed, hosts)`. Caller should use
[`finish_host_op!`](@ref) so partial failure is not reported as success.
Pass `confirm=false` to skip the typed `delete` prompt. `-y` /
`DISTSSH_YES` do not skip it. `setup delete` sets `confirm=false`
only after `--confirm-path` matches, or after the typed `delete` prompt.
"""
function delete_remotes(
        hosts::Vector{String},
        remote_path::String;
        confirm::Bool = true,
        deploy_root::AbstractString = remote_path,
    )::NamedTuple
    _checked_remote_dest(remote_path)
    _checked_remote_dest(String(deploy_root))
    _refuse_depot_target(remote_path)
    if confirm
        cancelled = with_kit_progress_suspended() do
            print_err("  This will DELETE repositories on all hosts via SSH.\n")
            println_fatal("  Remote path: $remote_path")
            println_fatal("  Hosts: $(join(hosts, ", "))")
            println_fatal("  Note: pass `NAME` for SSH hosts; `parent` only with up.")
            println_fatal()
            cli_confirm("Type 'delete' to confirm: "; keyword = "delete") || begin
                println_fatal("Cancelled.")
                return true
            end
            println_fatal()
            return false
        end
        cancelled && return (; cancelled = true, succeeded = 0, failed = 0, hosts = HostResult[])
    end

    succeeded = 0
    failed = 0
    host_results = HostResult[]
    for host in hosts
        _setup_host_span!(host, :running)
        err_buf = IOBuffer()
        try
            kit_spin!("  $host: ") do
                read(
                    pipeline(
                        _host_sync_remote_shell_cmd(
                            host, _remote_delete_shell(remote_path, deploy_root),
                        );
                        stderr = err_buf,
                    ),
                    String,
                )
                return nothing
            end
            print_ok("✓")
            cli_println()
            succeeded += 1
            push!(host_results, HostResult(host, true, "deleted"))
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

"""
Kill DistSSH-tagged workers for `job_id` on localhost and remote hosts.

Returns `(cancelled=false, succeeded, failed, hosts)` for the SSH hosts only
(localhost cleanup is always attempted and not counted as a remote failure).
"""
function cleanup_remote_workers(hosts::Vector{String}, job_id::AbstractString)::NamedTuple
    jid = _parse_kit_job_id(job_id)
    kit_spin!("  localhost: ") do
        _pkill_local_tagged_workers!(jid)
        return nothing
    end
    print_ok("✓")
    cli_println()

    n = length(hosts)
    oks = fill(false, n)
    kit_spin!("  Cleaning remotes ($(length(hosts))) ") do
        map_host_jobs(hosts) do i, host
            _setup_host_span!(host, :running)
            okh = _pkill_remote_tagged_workers!(host, jid)
            oks[i] = okh
            _setup_host_span!(host, okh ? :ok : :fail)
        end
        return nothing
    end
    cli_println()

    succeeded = 0
    failed = 0
    host_results = HostResult[]
    for i in 1:n
        host = hosts[i]
        if oks[i]
            ok("$host: done")
            succeeded += 1
            push!(host_results, HostResult(host, true, "cleaned"))
        else
            fail("$host: SSH unreachable")
            failed += 1
            push!(host_results, HostResult(host, false, "SSH unreachable"))
        end
    end
    return (; host_op_result(succeeded = succeeded, failed = failed)..., hosts = host_results)
end

"""
Run `pkg_e` on remote hosts (parallel) with `--project` at `remote_path`.

`pkg_e` is the full `julia -e` program (it loads `Pkg` itself).
Returns `(cancelled=false, succeeded, failed)`.
Private git deps need a deploy key or HTTPS token on the remote. Uses
`JULIA_PKG_USE_CLI_GIT=true` so Pkg prefers the `git` CLI over LibGit2.
"""
function _pkg_e_on_remotes(
        hosts::Vector{String},
        julia_path::String,
        remote_path::String,
        project::AbstractString;
        path_anchor::AbstractString = project,
        pkg_e::AbstractString,
        spin_label::AbstractString,
    )::NamedTuple
    cli_println("  Local project: $(cli_project_disp(project, path_anchor))")
    cli_println("  Remote --project: $remote_path")
    cli_println()

    for host in hosts
        cli_println("  $host: queued")
    end

    pq = _remote_shell_path_word(remote_path)
    n = length(hosts)
    oks = fill(false, n)
    fail_msgs = fill("", n)
    kit_spin!("  $spin_label ($(length(hosts)) hosts) ") do
        map_host_jobs(hosts) do i, host
            _setup_host_span!(host, :running)
            host_julia = nothing
            ssh_msg = nothing
            try
                host_julia = julia_path == "auto" ? detect_julia_path(host) : julia_path
            catch e
                e isa ArgumentError || rethrow()
                ssh_msg = e.msg
            end
            if ssh_msg isa String
                oks[i] = false
                fail_msgs[i] = ssh_msg
            elseif host_julia === nothing
                oks[i] = false
                fail_msgs[i] = "Julia not found"
            else
                jb = _remote_shell_path_word(host_julia)
                # Prefer git CLI (ssh-agent / SSH config) over LibGit2 credentials UI.
                cmd = "JULIA_PKG_USE_CLI_GIT=true $jb --project=$pq --startup-file=no -e " *
                    posix_quote(String(pkg_e))
                out = IOBuffer()
                err = IOBuffer()
                try
                    proc = run(
                        pipeline(
                            ignorestatus(_host_sync_remote_shell_cmd(host, cmd));
                            stdout = out,
                            stderr = err,
                        );
                        wait = true,
                    )
                    code = DistSSHBase.shell_status(proc)
                    if code == 0
                        oks[i] = true
                    else
                        oks[i] = false
                        msg = strip(String(take!(err)))
                        isempty(msg) && (msg = strip(String(take!(out))))
                        shown = isempty(msg) ? "exit $(code)" : first(split(msg, '\n'))
                        fail_msgs[i] = DistSSHBase._append_remote_shell_hint(host, code, shown)
                    end
                catch e
                    oks[i] = false
                    fail_msgs[i] = sprint(showerror, e)
                end
            end
            _setup_host_span!(host, oks[i] ? :ok : :fail)
        end
        return nothing
    end
    cli_println()

    succeeded = 0
    failed = 0
    host_results = HostResult[]
    for i in 1:n
        host = hosts[i]
        if oks[i]
            ok("$host: done")
            succeeded += 1
            push!(host_results, HostResult(host, true, "done"))
        else
            fail("$host: failed")
            msg = fail_msgs[i]
            !isempty(msg) && cli_println("    $msg")
            if occursin("credential", lowercase(msg)) || occursin("Permission denied", msg) ||
                    occursin("failed to clone", lowercase(msg))
                cli_println("    Hint: remote needs a deploy key or HTTPS token for private deps.")
                cli_println("          (JULIA_PKG_USE_CLI_GIT is already set for this step)")
            end
            failed += 1
            push!(host_results, HostResult(host, false, isempty(msg) ? "failed" : msg))
        end
    end
    return (; cancelled = false, succeeded, failed, hosts = host_results)
end

"""
Julia `-e` program for remote instantiate.

The worker stops, and names `help setup`, when no registry is reachable,
when `Pkg.is_manifest_current` is not `true` (no `project_hash` included),
or when Manifest `julia_version` is missing or its minor differs from that
Julia. Otherwise it instantiates the Manifest and does not update registries.
"""
function _instantiate_remote_e()::String
    return join(
        (
            "using Pkg",
            "using TOML",
            "regs = Pkg.Registry.reachable_registries()",
            "if isempty(regs)",
            "    error(\"no reachable package registries. See help setup.\")",
            "end",
            "project = Base.active_project()",
            "if project === nothing",
            "    error(\"no active project. See help setup.\")",
            "end",
            "project_dir = isfile(project) ? dirname(project) : project",
            "if Pkg.is_manifest_current(project_dir) !== true",
            "    error(\"Manifest is not current with the project. See help setup.\")",
            "end",
            "manifest = Base.active_manifest()",
            "parsed = manifest isa AbstractString ? TOML.parsefile(manifest) : Dict{String, Any}()",
            "julia_version = get(parsed, \"julia_version\", nothing)",
            "if !(julia_version isa String)",
            "    error(\"Manifest julia_version is missing. See help setup.\")",
            "end",
            "parsed_version = try",
            "    VersionNumber(julia_version)",
            "catch",
            "    nothing",
            "end",
            "if !(parsed_version isa VersionNumber)",
            "    error(\"Manifest julia_version is not a Julia version. See help setup.\")",
            "end",
            "if Base.thisminor(parsed_version) != Base.thisminor(VERSION)",
            "    error(",
            "        \"Manifest julia_version \" * julia_version *",
            "        \" does not match this Julia \" * string(VERSION) *",
            "        \". See help setup.\",",
            "    )",
            "end",
            "begin",
            "    local deploy_path = \"\"",
            "    local walk = project_dir",
            "    while !isempty(walk)",
            "        cand = joinpath(walk, \".distssh\", \"deploy.toml\")",
            "        if isfile(cand)",
            "            deploy_path = cand",
            "            break",
            "        end",
            "        parent = dirname(walk)",
            "        parent == walk && break",
            "        walk = parent",
            "    end",
            "    if !isempty(deploy_path)",
            "        rec = TOML.parsefile(deploy_path)",
            "        want = get(rec, \"manifest_hash\", nothing)",
            "        if want isa String && !isempty(want) && manifest isa String && isfile(manifest)",
            "            using SHA",
            "            got = lowercase(bytes2hex(sha256(read(manifest))))",
            "            got == want || error(",
            "                \"Manifest bytes do not match deploy record before instantiate (got \" *",
            "                got[1:min(end, 12)] * \"… != \" * want[1:min(end, 12)] * \"…). See help setup.\",",
            "            )",
            "        end",
            "    end",
            "end",
            "Pkg.instantiate(; manifest=true, update_registry=false, julia_version_strict=true)",
        ),
        "\n",
    )
end

"""Manifest must exist. A selected ship already carried path dependencies."""
function _require_manifest_for_instantiate!(project::AbstractString)
    sel = active_source_selection()
    if sel !== nothing && sel.source_kind === :ship
        _require_manifest!(project)
        # A ship also carries a Manifest that `.gitignore` names. What git would send does not count.
        _require_manifest_in_pack_paths!(project)
        return nothing
    end
    return ensure_manifest_ships!(project)
end

function instantiate_remotes(
        hosts::Vector{String},
        julia_path::String,
        remote_path::String,
        project::AbstractString;
        path_anchor::AbstractString = project,
    )::NamedTuple
    _require_manifest_for_instantiate!(project)
    return _pkg_e_on_remotes(
        hosts, julia_path, remote_path, project;
        path_anchor = path_anchor,
        pkg_e = _instantiate_remote_e(),
        spin_label = "Instantiating",
    )
end

"""Run `Pkg.test()` of the **job** project on remote hosts (not DistSSHRun's tests)."""
function runtest_remotes(
        hosts::Vector{String},
        julia_path::String,
        remote_path::String,
        project::AbstractString;
        path_anchor::AbstractString = project,
    )::NamedTuple
    return _pkg_e_on_remotes(
        hosts, julia_path, remote_path, project;
        path_anchor = path_anchor,
        pkg_e = "using Pkg; Pkg.test()",
        spin_label = "Pkg.test",
    )
end
