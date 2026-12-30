# Fill the disk of a host while the script runs. `go` and `drive` run the same code.
# Julia's `write` does not throw then (JuliaLang/julia#44535).
using Distributed

function leave_result(dir, mode)
    mkpath(dir)
    result = joinpath(dir, "result.bin")
    fill = joinpath(dir, ".fill")
    full = zeros(UInt8, 64 * 1024 * 1024)
    if mode == "full"
        n = write(result, full)
    else
        # Full for a while only. `cut` has some space left for the result, `empty` has none.
        write(fill, full)
        mode == "cut" && truncate(fill, filesize(fill) - 256 * 1024)
        n = write(result, zeros(UInt8, 1024 * 1024))
        rm(fill)
    end
    println("DISK ", mode, ": write returned ", n, ", the file has ", filesize(result), " bytes")
    return nothing
end

# `drive` calls `main` with one argument. `go` gets a second one and runs the last line.
main() = remotecall_fetch(leave_result, first(workers()), joinpath(@__DIR__, "output"), ARGS[1])

length(ARGS) == 2 && leave_result(ENV["DISTSSH_OUTPUT_DIR"], ARGS[1])
