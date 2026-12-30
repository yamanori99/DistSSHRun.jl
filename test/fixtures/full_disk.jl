# Fill the disk of a host while the script runs. `go` and `drive` run the same code.
# Julia's `write` does not throw then (JuliaLang/julia#44535).
using Distributed

# In pieces, until no byte is free: on macOS a `write` that does not fit writes nothing at all.
# A small `write` goes to the buffer, and then `close` throws.
function fill_disk(path)
    function fits(piece)
        return try
            open(io -> write(io, zeros(UInt8, piece)), path, "a") == piece
        catch e
            e isa SystemError || rethrow()
            false
        end
    end
    for piece in (1024 * 1024, 4096, 1)
        while fits(piece)
        end
    end
    return filesize(path)
end

function leave_result(dir, mode)
    # A relative `dir` is below the project on the host where this runs.
    dir = abspath(dir)
    mkpath(dir)
    result = joinpath(dir, "result.bin")
    fill = joinpath(dir, ".fill")
    # A full disk can refuse a new file. The empty one is there before.
    touch(result)
    if mode == "full"
        n = fill_disk(result)
    else
        # Full for a while only. `cut` has some space left for the result, `empty` has none.
        fill_disk(fill)
        mode == "cut" && open(io -> truncate(io, filesize(fill) - 256 * 1024), fill, "r+")
        n = write(result, zeros(UInt8, 1024 * 1024))
        rm(fill)
    end
    println("DISK ", mode, ": write returned ", n, ", the file has ", filesize(result), " bytes")
    return nothing
end

# `drive` calls `main` with one argument. `go` gets a second one and runs the last line.
main() = remotecall_fetch(leave_result, first(workers()), "output", ARGS[1])

length(ARGS) == 2 && leave_result(ENV["DISTSSH_OUTPUT_DIR"], ARGS[1])
