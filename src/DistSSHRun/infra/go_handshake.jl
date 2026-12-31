# Go slot stdin handshake for loaded-component verification (same process as the user script).

using Random: RandomDevice, randstring
import SHA

const _GO_HANDSHAKE_LOADER_NAME = "go-handshake.jl"
const _GO_HANDSHAKE_ABORT_EXIT = 2
const _GO_HANDSHAKE_FRAME_PREFIX = string(
    "DISTSSH-REPORT/",
    _LOADED_IDENTITY_KIT_VERSION.major,
    ".",
    _LOADED_IDENTITY_KIT_VERSION.minor,
)
const _GO_HANDSHAKE_FRAME_PREFIX_S = string(_GO_HANDSHAKE_FRAME_PREFIX)

# Runs next to a go slot, with the slot's stdin and pid. The controller holds
# the other end of that stdin for as long as it waits for the slot, so EOF means
# that the controller or its ssh is gone. This is a process and not a task: a
# task gets no turn while the script computes without a yield. The command line
# is compared before each signal, because the pid can belong to another process
# by then. Ctrl-C also reaches this process on the controller, so INT is ignored.
# The slot's `PATH` may lack `sh`, `ps`, and `cat`. The programs that the slot started
# end after it.
const _GO_SLOT_WATCH_SH = """
$(_PROGRAMS_SH)
trap '' INT HUP
PATH="\$PATH:/usr/bin:/bin"
group=\$(distssh_own_group "\$1")
until cat > /dev/null; do sleep 1; done
slot_is_up() {
  case "\$(ps -ww -o args= -p "\$1" 2> /dev/null)" in
    *$(_GO_HANDSHAKE_LOADER_NAME)*) return 0 ;;
  esac
  return 1
}
programs=
slot_is_up "\$1" && programs=\$(distssh_programs "\$1" "" "\$group") && kill -TERM "\$1"
n=0
while slot_is_up "\$1"; do
  n=\$((n + 1))
  [ "\$n" -gt 5 ] && { kill -KILL "\$1"; break; }
  sleep 1
done
distssh_end_programs "\$programs"
"""

const _GO_HANDSHAKE_LOADER_SRC = let writer = _LOADED_WIRE_WRITER,
        run_uuid = "b568025c-2759-4ef1-8b14-17d00e2cd000",
        base_uuid = "f0a69307-14e5-4272-8c28-20680d05bac8",
        queue_uuid = "24254401-70d8-4a51-8ea4-cfab19f5bc73"

    """
    import SHA
    function __distssh_go_handshake!()
        hello = try
            readline(stdin)
        catch e
            e isa EOFError && exit($(_GO_HANDSHAKE_ABORT_EXIT))
            rethrow(e)
        end
        hello === nothing && exit($(_GO_HANDSHAKE_ABORT_EXIT))
        startswith(hello, "HELLO ") || error("go handshake: expected HELLO on stdin")
        nonce = strip(hello[7:end])
        lines = String["writer=$writer"]
        function __push_slot!(component, state, version, uuid, digest, layout, probe)
            push!(lines, "component=\$(component)")
            push!(lines, "state=\$(state)")
            push!(lines, "version=\$(version)")
            push!(lines, "uuid=\$(uuid)")
            push!(lines, "digest=\$(digest)")
            push!(lines, "layout=\$(layout)")
            push!(lines, probe == "" ? "probe_error=" : "probe_error=\$(probe)")
            push!(lines, "---")
            return nothing
        end
        function __read_id(mod)
            id = getfield(mod, :COMPONENT_ID)
            (
                version = string(getproperty(id, :version)),
                uuid = string(getproperty(id, :uuid)),
                digest = string(getproperty(id, :digest)),
            )
        end
        try
            run_mod = Base.require(Base.PkgId(Base.UUID("$run_uuid"), "DistSSHRun"))
            rid = __read_id(run_mod)
            __push_slot!("DistSSHRun", "Loaded", rid.version, rid.uuid, rid.digest, "top_level", "")
            base_mod = getfield(run_mod, :DistSSHBase)
            bid = __read_id(base_mod)
            __push_slot!("DistSSHBase", "Loaded", bid.version, bid.uuid, bid.digest, "bundled", "")
            top_base = nothing
            for (pkg, mod) in Base.loaded_modules
                pkg == Base.PkgId(Base.UUID("$base_uuid"), "DistSSHBase") || continue
                parentmodule(mod) === Base || continue
                top_base = mod
                break
            end
            if top_base !== nothing && top_base !== base_mod
                __push_slot!(
                    "DistSSHBase", "ProbeFailed", "", "$base_uuid", "", "top_level", "dual DistSSHBase layout",
                )
            end
            queue_mod = nothing
            for (pkg, mod) in Base.loaded_modules
                pkg == Base.PkgId(Base.UUID("$queue_uuid"), "DistSSHQueue") || continue
                queue_mod = mod
                break
            end
            if queue_mod === nothing
                __push_slot!("DistSSHQueue", "NotLoaded", "", "$queue_uuid", "", "top_level", "")
            else
                try
                    qid = __read_id(queue_mod)
                    __push_slot!("DistSSHQueue", "Loaded", qid.version, qid.uuid, qid.digest, "top_level", "")
                catch e
                    __push_slot!(
                        "DistSSHQueue", "ProbeFailed", "", "$queue_uuid", "", "top_level", sprint(showerror, e),
                    )
                end
            end
        catch e
            __push_slot!("DistSSHRun", "ProbeFailed", "", "$run_uuid", "", "top_level", sprint(showerror, e))
        end
        payload = join(lines, '\\n')
        bytes = codeunits(payload)
        plen = length(bytes)
        digest = SHA.bytes2hex(SHA.sha256(bytes))
        hexpay = SHA.bytes2hex(collect(bytes))
        print('\\n', "$(_GO_HANDSHAKE_FRAME_PREFIX_S)", ' ', nonce, ' ', plen, ' ', digest, ' ', hexpay, '\\n')
        flush(stdout)
        cmd = try
            readline(stdin)
        catch e
            e isa EOFError && exit($(_GO_HANDSHAKE_ABORT_EXIT))
            rethrow(e)
        end
        cmd === nothing && exit($(_GO_HANDSHAKE_ABORT_EXIT))
        if startswith(cmd, "ABORT ")
            exit($(_GO_HANDSHAKE_ABORT_EXIT))
        end
        startswith(cmd, "GO ") || error("go handshake: expected GO or ABORT on stdin")
        words = split(cmd[4:end])
        !isempty(words) && words[1] == nonce || error("go handshake: GO nonce mismatch")
        # The variables of `--env`: NAME=<value in hex>. Not on a command line, where others can read it.
        for word in words[2:end]
            name, value = split(word, '=')
            ENV[name] = String(hex2bytes(value))
        end
        redirect_stderr(stdout)
        run(
            pipeline(
                Cmd(["/bin/sh", "-c", $(repr(_GO_SLOT_WATCH_SH)), "$(_GO_SLOT_WATCH_NAME)", string(getpid())]);
                stdin = stdin, stdout = devnull, stderr = devnull,
            );
            wait = false,
        )
        return nothing
    end
    __distssh_go_handshake!()
    $(_LEFT_RUNNING_LOADER_SRC)
    """
end

function go_handshake_nonce()::String
    return randstring(RandomDevice(), 16)
end

function write_go_handshake_loader(slot_dir::AbstractString)::Union{Nothing, String}
    dest = DistSSHBase.resolve_local_state_dir(String(slot_dir))
    mkpath(dest)
    path = joinpath(dest, _GO_HANDSHAKE_LOADER_NAME)
    write(path, _GO_HANDSHAKE_LOADER_SRC)
    return path
end

function _parse_go_handshake_frame(line::AbstractString, nonce::AbstractString)
    s = strip(String(line))
    startswith(s, _GO_HANDSHAKE_FRAME_PREFIX) || return nothing
    parts = split(s)
    length(parts) < 5 && throw(ArgumentError("go handshake frame: too few fields"))
    parts[2] == String(nonce) ||
        throw(LoadedCodeMismatchError(LoadedMismatchKind.probe_failed, "", "go handshake nonce mismatch"))
    plen = parse(Int, parts[3])
    want = lowercase(String(parts[4]))
    hexpay = String(parts[5])
    bytes = UInt8[]
    for i in 1:2:(length(hexpay) - 1)
        push!(bytes, parse(UInt8, hexpay[i:(i + 1)], base = 16))
    end
    length(bytes) == plen || throw(LoadedCodeMismatchError(LoadedMismatchKind.probe_failed, "", "go handshake length mismatch"))
    got = SHA.bytes2hex(SHA.sha256(bytes))
    got == want || throw(LoadedCodeMismatchError(LoadedMismatchKind.component_id, "", "go handshake payload digest mismatch"))
    return String(bytes)
end

function _go_handshake_log_line!(log_io::Union{Nothing, IO}, line::AbstractString)
    log_io === nothing && return nothing
    println(log_io, line)
    flush(log_io)
    return nothing
end

function _go_handshake_frame_line(payload::AbstractString, nonce::AbstractString)::String
    bytes = codeunits(String(payload))
    plen = length(bytes)
    digest = SHA.bytes2hex(SHA.sha256(bytes))
    hexpay = SHA.bytes2hex(collect(bytes))
    return string(_GO_HANDSHAKE_FRAME_PREFIX, ' ', nonce, ' ', plen, ' ', digest, ' ', hexpay)
end

# jetls: expect-next=binding/unused/global -- only tests use it
"""Controller-expected `DISTSSH-REPORT/major.minor` line (test doubles and remote sh helpers)."""
function go_handshake_report_frame(nonce::AbstractString)::String
    slots = _controller_loaded_slots(loaded_launch_mode())
    return _go_handshake_frame_line(encode_loaded_wire_report(slots), nonce)
end

"""
Read `io` up to the slot's report frame and return its payload.

Other lines go to `log_io`. The frame does not: it is not output of the script.
The loader prints a newline before the frame, so an empty line right before it
is left out too.
"""
function _go_handshake_read_frame(
        io::IO,
        nonce::AbstractString,
        log_io::Union{Nothing, IO} = nothing,
    )::String
    held_empty = false
    while !eof(io)
        line = try
            readline(io)
        catch e
            e isa EOFError && break
            rethrow()
        end
        line === nothing && break
        wire = try
            _parse_go_handshake_frame(line, nonce)
        catch
            # A bad frame stays in the log: it is the evidence.
            _go_handshake_log_line!(log_io, line)
            rethrow()
        end
        wire === nothing || return wire
        held_empty && _go_handshake_log_line!(log_io, "")
        held_empty = isempty(line)
        held_empty || _go_handshake_log_line!(log_io, line)
    end
    held_empty && _go_handshake_log_line!(log_io, "")
    throw(LoadedCodeMismatchError(LoadedMismatchKind.probe_failed, "", "go handshake: no report frame before EOF"))
end

function _go_drain_slot_stdout!(io::IO, log_io::IO)
    while !eof(io)
        try
            data = readavailable(io)
            if isempty(data)
                yield()
                continue
            end
            write(log_io, data)
            flush(log_io)
        catch e
            e isa EOFError && break
            rethrow()
        end
    end
    return nothing
end

function verify_go_handshake_wire!(wire::AbstractString, site::AbstractString)
    writer, observed = decode_loaded_wire_report(wire)
    _verify_loaded_wire_writer!(writer, site)
    mode = loaded_launch_mode()
    expected = _controller_loaded_slots(mode)
    verify_loaded_slots_match!(expected, observed, site)
    return nothing
end

function go_slot_controller_handshake!(
        io::IO,
        site::AbstractString,
        log_io::Union{Nothing, IO} = nothing;
        forward_env::Vector{Pair{String, String}} = Pair{String, String}[],
    )
    nonce = go_handshake_nonce()
    println(io, "HELLO ", nonce)
    flush(io)
    wire = _go_handshake_read_frame(io, nonce, log_io)
    verify_go_handshake_wire!(wire, site)
    print(io, "GO ", nonce)
    for (name, value) in forward_env
        print(io, ' ', name, '=', bytes2hex(codeunits(value)))
    end
    println(io)
    flush(io)
    return nothing
end

function _go_handshake_await_drain!(drain_task::Task)
    try
        fetch(drain_task)
    catch
    end
    return nothing
end

function _collect_go_handshake_loader_paths(roots::AbstractVector{<:AbstractString})::Vector{String}
    seen = Set{String}()
    out = String[]
    for root in roots
        r = canonical_local_path(String(root))
        isdir(r) || continue
        for (dir, _, files) in walkdir(r; onerror = Returns(nothing))
            _GO_HANDSHAKE_LOADER_NAME in files || continue
            path = joinpath(dir, _GO_HANDSHAKE_LOADER_NAME)
            path in seen && continue
            push!(seen, path)
            push!(out, path)
        end
    end
    return out
end

# Julia loads the file with this flag. An editor or `tail -f` on the file has none.
# `pkill` would take a pattern that starts with `-` for an option.
const _GO_LOAD_FLAG_ERE = "[-]L "

function _go_slot_pkill_patterns(roots::AbstractVector{<:AbstractString})::Vector{String}
    seen = Set{String}()
    out = String[]
    name = _pkill_ere_literal(_GO_HANDSHAKE_LOADER_NAME)
    for root in roots
        r = canonical_local_path(String(root))
        isempty(r) && continue
        pat = string(_GO_LOAD_FLAG_ERE, _pkill_ere_literal(r), '/', ".*", name)
        pat in seen && continue
        push!(seen, pat)
        push!(out, pat)
    end
    for path in _collect_go_handshake_loader_paths(roots)
        lit = _GO_LOAD_FLAG_ERE * _pkill_ere_literal(path)
        lit in seen && continue
        push!(seen, lit)
        push!(out, lit)
    end
    return out
end

const _GO_SLOT_REAP_WAIT_S = 5.0
const _GO_SLOT_REAP_POLL_S = 0.05
const _GO_SLOT_REAP_KILL_WAIT_S = 1.0
function _pgrep_pattern_pids(pattern::AbstractString)::Vector{Int}
    Sys.isunix() || return Int[]
    pgrep = Sys.which("pgrep")
    pgrep === nothing && return Int[]
    out = try
        read(Cmd([pgrep, "-f", String(pattern)]), String)
    catch
        return Int[]
    end
    pids = Int[]
    for line in split(strip(out), '\n'; keepempty = false)
        parsed = tryparse(Int, strip(line))
        parsed === nothing && continue
        push!(pids, parsed)
    end
    return pids
end

"""`/proc/<pid>/stat` snapshot for diagnostics (`state`, `ppid`, `comm`)."""
function _linux_proc_stat_diag(pid::Integer)::Union{Nothing, String}
    Sys.islinux() || return nothing
    path = string("/proc/", Int(pid), "/stat")
    isfile(path) || return nothing
    line = try
        read(path, String)
    catch
        return nothing
    end
    i = findfirst('(', line)
    j = findfirst(')', line)
    (i === nothing || j === nothing || j < i) && return nothing
    comm = strip(line[(i + 1):prevind(line, j)])
    rest = split(strip(line[(j + 1):end]))
    length(rest) < 2 && return nothing
    return string("state=", rest[1], " ppid=", rest[2], " comm=", comm)
end

function _go_slot_proc_state(pid::Integer)::Union{Nothing, NamedTuple{(:state, :ppid), Tuple{String, Int}}}
    Sys.islinux() || return nothing
    path = string("/proc/", Int(pid), "/stat")
    isfile(path) || return nothing
    line = try
        read(path, String)
    catch
        return nothing
    end
    j = findfirst(')', line)
    j === nothing && return nothing
    rest = split(strip(line[(j + 1):end]))
    length(rest) < 2 && return nothing
    ppid = tryparse(Int, rest[2])
    ppid === nothing && return nothing
    return (state = String(rest[1]), ppid = ppid)
end

function _try_reap_go_slot_zombie!(pid::Integer)
    info = _go_slot_proc_state(pid)
    info === nothing && return nothing
    info.state != "Z" && return nothing
    info.ppid == getpid() || return nothing
    status = Ref{Cint}(0)
    ccall(:waitpid, Cint, (Cint, Ptr{Cint}), Cint(pid), Base.unsafe_convert(Ptr{Cint}, status))
    return nothing
end

function _kill_pid_and_wait!(pid::Integer, signum::Integer, wait_s::Real)
    pid = Int(pid)
    pid < 1 && return nothing
    rc = ccall(:kill, Cint, (Cint, Cint), Cint(pid), Cint(signum))
    rc == 0 || return nothing
    deadline = time() + Float64(wait_s)
    while kit_pid_alive(pid) && time() < deadline
        _try_reap_go_slot_zombie!(pid)
        sleep(_GO_SLOT_REAP_POLL_S)
    end
    return nothing
end

function _wait_go_slot_pid_gone!(pid::Integer)
    pid = Int(pid)
    pid < 1 && return nothing
    deadline = time() + _GO_SLOT_REAP_WAIT_S
    while kit_pid_alive(pid) && time() < deadline
        _try_reap_go_slot_zombie!(pid)
        sleep(_GO_SLOT_REAP_POLL_S)
    end
    kit_pid_alive(pid) || return nothing
    _kill_pid_and_wait!(pid, Base.SIGKILL, _GO_SLOT_REAP_KILL_WAIT_S)
    kit_pid_alive(pid) || return nothing
    diag = _linux_proc_stat_diag(pid)
    extra = diag === nothing ? "" : "\nstat: $diag"
    throw(
        ErrorException(
            "what: local go head slot pid $pid is still alive after cancel! reap\n" *
                "where: _reap_local_go_slots_for_roots!\n" *
                "why: pkill and SIGKILL did not remove the slot from the process table\n" *
                "fix: inspect the slot process and its parent; file an issue if this persists" *
                extra,
        ),
    )
end

function _collect_go_slot_pids_for_patterns(patterns::AbstractVector{String})::Set{Int}
    targets = Set{Int}()
    for pat in patterns
        for pid in _pgrep_pattern_pids(pat)
            push!(targets, pid)
        end
    end
    return targets
end

function _reap_local_go_slots_for_roots!(roots::AbstractVector{<:AbstractString})
    Sys.isunix() || return nothing
    patterns = _go_slot_pkill_patterns(roots)
    targets = _collect_go_slot_pids_for_patterns(patterns)
    for pat in patterns
        _pkill_pattern!(pat)
    end
    union!(targets, _collect_go_slot_pids_for_patterns(patterns))
    for pid in targets
        _wait_go_slot_pid_gone!(pid)
    end
    return nothing
end

"""What a Ctrl-C in `go!` has to stop: the local process of each slot (`ssh` for a
remote one), and the tag of each remote slot by host."""
mutable struct _GoSlotStop
    stopping::Bool
    procs::Vector{Base.Process}
    remote::Vector{Pair{String, String}}
    # The `ssh` of each remote slot that runs now, by its tag.
    ssh::Dict{String, Base.Process}
end
_GoSlotStop() = _GoSlotStop(false, Base.Process[], Pair{String, String}[], Dict{String, Base.Process}())

"""The remote slots that `go` waits for now, for [`_with_host_watch`](@ref)."""
function _go_watched_processes(stop::_GoSlotStop)::Vector{_WatchedProcess}
    return _WatchedProcess[
        _WatchedProcess(
            host, "A slot", tag, nothing,
            () -> haskey(stop.ssh, tag),
            # SIGKILL: it can hang. The exit file then says how the slot ended.
            () -> haskey(stop.ssh, tag) && kill(stop.ssh[tag], Base.SIGKILL),
        ) for (host, tag) in stop.remote if haskey(stop.ssh, tag)
    ]
end

function run_go_slot_with_handshake(
        cmd::Cmd,
        site::AbstractString,
        log_path::AbstractString;
        stop::_GoSlotStop = _GoSlotStop(),
        forward_env::Vector{Pair{String, String}} = Pair{String, String}[],
        tag::Union{Nothing, String} = nothing,
    )
    log_io = open(String(log_path), "w")
    return try
        proc = open(ignorestatus(cmd); write = true, read = true)
        push!(stop.procs, proc)
        tag === nothing || (stop.ssh[tag] = proc)
        try
            stop.stopping && kill(proc)
            try
                go_slot_controller_handshake!(proc, site, log_io; forward_env = forward_env)
            catch e
                try
                    println(proc, "ABORT ", go_handshake_nonce())
                    flush(proc)
                catch
                end
                rethrow(e)
            end
            drain_task = @async _go_drain_slot_stdout!(proc, log_io)
            wait(proc)
            _go_handshake_await_drain!(drain_task)
            return proc
        finally
            if process_running(proc)
                try
                    kill(proc)
                catch
                end
            end
            # EOF for the watcher of a slot on this machine.
            close(proc.in)
            filter!(p -> p !== proc, stop.procs)
            tag === nothing || delete!(stop.ssh, tag)
        end
    finally
        close(log_io)
    end
end
