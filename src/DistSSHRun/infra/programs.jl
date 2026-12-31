# Programs that a script started, when the run is stopped.
#
# Julia ends neither the program of an interrupted `run` nor the children of a process
# that ends. A stopped run would leave them: they go on computing, and can still write
# into the folder that the next run uses. A script that ends by itself is another
# matter: what it leaves is only named (`left_running.jl`).
#
# A program counts when it has the process group of its worker or slot. One that was
# given a session of its own (`setsid`, `detach`) was meant to stay. The group is all
# there is for a program whose parent has ended, and it tells only where the worker or
# slot does not share it: over ssh, and for a local worker. A local slot is in the group
# of `go` itself, so there only its descendants count.

# The watcher that runs next to a slot or a worker, and what it starts.
const _GO_SLOT_WATCH_NAME = "distssh-go-slot-watch"
const _DRIVE_WATCH_NAME = "distssh-drive-watch"

# How long the programs get between SIGTERM and SIGKILL.
const _PROGRAMS_TERM_S = 3

# Shell functions. A program is a line `PID GROUP`, and is compared before each signal,
# because the number can belong to another process by then.
#
# distssh_programs PIDS MATCH OWN: the programs of the workers or slots PIDS, or of those
# with a command line that matches MATCH. OWN: a group that is theirs alone, also when they
# have ended. With MATCH, that is seen from the leader of the group, which has the mark too.
#
# distssh_own_group PID: the group of PID when sshd started the leader of that group. The
# group is then all of one ssh command. Any other could hold programs of somebody else.
#
# The `ssh` of a remote worker has the mark in its command line and is not a worker.
const _PROGRAMS_SH = """
distssh_programs() {
  ps -A -ww -o pid= -o ppid= -o pgid= -o args= 2> /dev/null |
    DISTSSH_INTERNAL_PIDS="\$1" DISTSSH_INTERNAL_MATCH="\$2" DISTSSH_INTERNAL_OWN="\$3" awk '
      BEGIN {
        n = split(ENVIRON["DISTSSH_INTERNAL_PIDS"], words, " ")
        for (nr = 1; nr <= n; nr++) named[words[nr]] = 1
        match_re = ENVIRON["DISTSSH_INTERNAL_MATCH"]
        if (ENVIRON["DISTSSH_INTERNAL_OWN"] != "") own[ENVIRON["DISTSSH_INTERNAL_OWN"]] = 1
      }
      {
        pid = \$1; up[pid] = \$2; group[pid] = \$3
        line = \$0
        sub(/^ *[0-9]+ +[0-9]+ +[0-9]+ +/, "", line)
        if (index(line, "$(_GO_SLOT_WATCH_NAME)") || index(line, "$(_DRIVE_WATCH_NAME)")) { watch[pid] = 1; next }
        if (line ~ /^([^ ]*\\/)?ssh /) next
        if ((pid in named) || (match_re != "" && line ~ match_re)) root[pid] = 1
      }
      END {
        for (top in root) {
          if (group[top] in root) own[group[top]] = 1
          at = up[top]
          for (n = 0; n < 1000 && (at in up) && !(at in above); n++) { above[at] = 1; at = up[at] }
        }
        for (pid in up) {
          if ((pid in root) || (pid in above)) continue
          keep = (group[pid] in own)
          at = pid
          for (n = 0; n < 1000 && (at in up); n++) {
            if (at in watch) { keep = 0; break }
            if (at in root) { if (group[at] == group[pid]) keep = 1; break }
            at = up[at]
          }
          if (keep) print pid, group[pid]
        }
      }'
}
distssh_own_group() {
  distssh_group=\$(ps -o pgid= -p "\$1" 2> /dev/null | tr -d ' ')
  distssh_up=\$(ps -o ppid= -p "\${distssh_group:-0}" 2> /dev/null | tr -d ' ')
  case "\$(ps -o comm= -p "\${distssh_up:-0}" 2> /dev/null)" in
    *sshd*) echo "\$distssh_group" ;;
  esac
}
distssh_still() {
  ps -A -o pid= -o pgid= -o stat= 2> /dev/null | DISTSSH_INTERNAL_LIST="\$1" awk '
    BEGIN { n = split(ENVIRON["DISTSSH_INTERNAL_LIST"], lines, "\\n"); for (nr = 1; nr <= n; nr++) want[lines[nr]] = 1 }
    ((\$1 " " \$2) in want) && \$3 !~ /^Z/ { print \$1 }'
}
distssh_signal() {
  for distssh_pid in \$(distssh_still "\$1"); do kill "-\$2" "\$distssh_pid" 2> /dev/null; done
}
distssh_kill_after() {
  distssh_n=0
  while [ -n "\$(distssh_still "\$1")" ]; do
    distssh_n=\$((distssh_n + 1))
    [ "\$distssh_n" -gt "\$2" ] && { distssh_signal "\$1" KILL; break; }
    sleep 1
  done
  return 0
}
distssh_end_programs() {
  [ -n "\$1" ] || return 0
  distssh_signal "\$1" TERM
  distssh_kill_after "\$1" $(_PROGRAMS_TERM_S)
}
"""

# `sh -c`: the login shell can be zsh, which splits words in another way. The name keeps
# this shell itself out of the list.
function _programs_argv(body::AbstractString, args::AbstractString...)::Vector{String}
    head = "PATH=\"\$PATH:/usr/bin:/bin\"\n"
    return String["sh", "-c", string(head, _PROGRAMS_SH, body), _DRIVE_WATCH_NAME, String.(args)...]
end

_programs_line(argv::Vector{String})::String = join(posix_quote.(argv), " ")

"""
Run the shell command `kill`, which ends the processes that match `pattern`, and then end their
programs. The exit code is that of `kill`. The programs `before` got SIGTERM earlier: those that
are still there after `seconds` get SIGKILL.
"""
function _kill_with_programs_argv(
        pattern::AbstractString,
        kill::AbstractString;
        before::AbstractString = "",
        seconds::Integer = 0,
    )::Vector{String}
    return _programs_argv(
        """
        programs=\$(distssh_programs "" "\$1" "")
        eval "\$2"
        code=\$?
        distssh_end_programs "\$programs"
        [ -z "\$3" ] || distssh_kill_after "\$3" "\$4"
        exit "\$code"
        """, pattern, kill, before, string(seconds),
    )
end

"""Print the programs of the processes that match `pattern`."""
function _list_programs_argv(pattern::AbstractString)::Vector{String}
    return _programs_argv("distssh_programs \"\" \"\$1\" \"\"", pattern)
end

"""Send SIGTERM to the programs `before`, and to those that the processes that match `pattern` have now. The processes stay. Prints these programs."""
function _term_programs_argv(pattern::AbstractString, before::AbstractString)::Vector{String}
    return _programs_argv(
        """
        programs="\$2
        \$(distssh_programs "" "\$1" "")"
        distssh_signal "\$programs" TERM
        echo "\$programs"
        """, pattern, before,
    )
end

"""End the programs of a list from [`_list_programs_argv`](@ref)."""
_end_listed_argv(programs::AbstractString)::Vector{String} = _programs_argv("distssh_end_programs \"\$1\"", programs)

"""SIGKILL for the programs of a list from [`_term_programs_argv`](@ref) that are still there after `seconds`."""
function _kill_listed_argv(programs::AbstractString, seconds::Integer)::Vector{String}
    return _programs_argv("distssh_kill_after \"\$1\" \"\$2\"", programs, string(seconds))
end

"""Run one of the commands above on this machine. Returns what it printed, `""` when it failed."""
function _run_programs_here(argv::Vector{String})::String
    Sys.isunix() || return ""
    return try
        read(pipeline(ignorestatus(Cmd(argv)); stderr = devnull), String)
    catch e
        e isa InterruptException && rethrow()
        @warn "Could not look for programs that the script started" exception = e
        ""
    end
end
