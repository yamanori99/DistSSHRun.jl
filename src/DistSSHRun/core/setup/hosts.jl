# Setup host validation, SSH preflight, and multi-host result reporting.

"""Outcome of a multi-host setup op (`delete` / `ship_tree` / `instantiate` / …)."""
host_op_result(; cancelled::Bool = false, succeeded::Int = 0, failed::Int = 0) =
    (; cancelled, succeeded, failed)

"""
Validate normalized setup hosts (SSH names after CLI placement parse).

CLI entry uses host names only (`user@host`, config aliases, or `parent`
for juliaup). `N*host` machine counts are rejected (setup runs once per
host). `up` also accepts [`PARENT_HOST_NAME`](@ref) when `allow_parent=true`.
"""
function setup_mode_allows_parent(mode::Symbol)::Bool
    return mode === :juliaup || mode === :juliaup_update
end

"""True when a token uses explicit `N*host` machine placement (forbidden for setup)."""
function setup_token_has_worker_count(spec::AbstractString)::Bool
    return findfirst('*', String(strip(spec))) !== nothing
end

"""
Reject `N*host` on setup (one operation per host; counts belong on drive/go).

Returns `nothing`; throws `ArgumentError` with a plain host hint when `N*` is present.
"""
function reject_setup_worker_count!(spec::AbstractString)::Nothing
    setup_token_has_worker_count(spec) || return nothing
    s = String(strip(spec))
    plain = try
        DistSSHBase.parse_machine_token(s).dest
    catch
        star = findfirst('*', s)
        star === nothing ? s : strip(s[(star + 1):end])
    end
    throw(
        ArgumentError(
            join_explained_message(
                "setup host $(repr(spec)) must not include a worker count (`N*host`)",
                "Hint: name hosts without counts, e.g. setup ship-tree $plain …",
            ),
        ),
    )
end

"""Parse one setup CLI/API host token (no `N*` prefix)."""
function parse_setup_host_token(spec::AbstractString)::String
    reject_setup_worker_count!(spec)
    s = String(strip(spec))
    is_parent_host_name(s) && throw(
        ArgumentError(
            "setup: $(repr(s)) is only for up (kit parent machine). " *
                "SSH targets use a plain host name (no `N*` count).",
        ),
    )
    throw_legacy_placement_token(s)
    p = parse_placement_token(spec)
    p.role === :parent && throw(
        ArgumentError(
            "setup: $(repr(spec)) is only for up (kit parent machine). " *
                "SSH targets use a plain host name (no `N*` count).",
        ),
    )
    return p.name
end

function validate_setup_hosts(
        hosts::AbstractVector{<:AbstractString};
        allow_parent::Bool = false,
    )
    isempty(hosts) && throw(ArgumentError("No hosts specified"))
    for raw in hosts
        host = String(raw)
        throw_legacy_placement_token(host)
        if is_parent_host_name(host)
            allow_parent || throw(
                ArgumentError(
                    "setup: $(repr(host)) is only for up (kit parent machine). " *
                        "SSH targets use a plain host name (no `N*` count).",
                )
            )
            continue
        end
        if looks_like_path_host(host)
            throw(
                ArgumentError(
                    "refusing path-like host $(repr(host)); setup expects `NAME` " *
                        "(SSH host or config alias), not a local script/path. " *
                        "Put SCRIPT.jl after hosts for drive/go, not for setup.",
                )
            )
        end
        isempty(strip(host)) && throw(ArgumentError("empty host name. See help setup."))
        validate_ssh_host(host)
    end
    return nothing
end

"""CLI token for a normalized setup host (Fix / Tip copy-paste)."""
function setup_cli_host_token(host::AbstractString)::String
    h = String(host)
    is_parent_host_name(h) && return PARENT_HOST_NAME
    return format_placement_token(:child, h)
end

"""SSH names from a juliaup target list (drops `parent`)."""
function setup_juliaup_ssh_hosts(hosts::AbstractVector{<:AbstractString})::Vector{String}
    return String[String(h) for h in hosts if !is_parent_host_name(h)]
end

"""
Probe one host via the setup SSH transport (honors an injected test transport).

Returns `nothing` on success, or a short error summary string on failure.
"""
function probe_setup_ssh(host::String)::Union{Nothing, String}
    err_buf = IOBuffer()
    try
        DistSSHBase._ensure_posix_login_shell!(host)
        out = read(
            pipeline(_host_sync_remote_shell_cmd(host, "echo ok"); stderr = err_buf),
            String,
        )
        strip(out) == "ok" && return nothing
        detail = strip(String(take!(err_buf)))
        note = isempty(detail) ? "unexpected SSH output: $(repr(strip(out)))" : detail
        return _truncate_ssh_message(note)
    catch e
        is_sigint(e) && rethrow()
        e isa ArgumentError && return sprint(showerror, e)
        return summarize_ssh_error(e; stderr = String(take!(err_buf)))
    end
end

"""
Probe SSH to each host via the setup SSH transport.

Returns `true` when every host answers. Prints a short summary per failure.
"""
function preflight_setup_ssh(hosts::Vector{String})::Bool
    cli_println("SSH preflight:")
    all_ok = true
    for host in hosts
        if kit_output_detail()
            # `:verbose`: heading on the terminal, then ✓ / ✗ + detail.
            kit_print("  $host: ")
            flush(stdout)
            err = probe_setup_ssh(host)
            if err === nothing
                print_ok("✓")
                cli_println()
            else
                all_ok = false
                print_progress_err("✗")
                cli_println()
                cli_println("    $err")
            end
        else
            # `:progress` / `:quiet`: one complete kit-log line (no advance prefix).
            err = probe_setup_ssh(host)
            if err === nothing
                _kit_log_writeln("  $(String(host)): ✓")
            else
                all_ok = false
                _progress_release_line!()
                text = "  $(String(host)): ✗ $err"
                if kit_payload_visible()
                    print_err(text * "\n")
                else
                    _kit_log_writeln(text)
                end
            end
        end
    end
    cli_println()
    return all_ok
end

"""
Print final status for a multi-host op. Returns `true` on success.

Pass `hosts` when the op did not print its failures itself: the reason of each
failed host is printed before the final status.

Cancelled ops return `true` without printing a success line (caller already said so).
"""
function finish_host_op!(
        label::AbstractString,
        result;
        hosts::Vector{HostResult} = HostResult[],
    )::Bool
    result.cancelled && return true
    _progress_release_line!()
    kit_payload_println()
    for hr in hosts
        hr.ok && continue
        print_err("  $(hr.host): ✗\n")
        for line in eachsplit(strip(hr.message), '\n')
            print_err("    $line\n")
        end
    end
    if result.succeeded == 0
        print_err("$label did not succeed on any host.")
        kit_payload_println()
        kit_payload_println()
        return false
    end
    if result.failed > 0
        print_err("$label failed on $(result.failed) host(s) ($(result.succeeded) ok).")
        kit_payload_println()
        kit_payload_println()
        return false
    end
    kit_payload_ok("$label complete ($(result.succeeded) host(s)).")
    kit_payload_println()
    kit_payload_println()
    return true
end

"""
Print a remote-op failure line using [`summarize_ssh_error`](@ref). Call it in the
`catch` of one host: Ctrl-C is no failure of a host, and is rethrown.
"""
function report_remote_failure(
        err;
        stderr::AbstractString = "",
        host::Union{Nothing, AbstractString} = nothing,
    )
    is_sigint(err) && rethrow(err)
    detail = summarize_ssh_error(err; stderr = stderr)
    # `:verbose` keeps the `kit_spin!` prefix. `:progress` has no prefix.
    mark = if host !== nothing && !kit_output_detail()
        "  $(String(host)): ✗\n"
    else
        "✗\n"
    end
    if kit_payload_visible()
        _progress_release_line!()
        print_err(mark)
    else
        _kit_log_writeln(chomp(mark))
    end
    kit_payload_println("    $detail")
    return nothing
end
