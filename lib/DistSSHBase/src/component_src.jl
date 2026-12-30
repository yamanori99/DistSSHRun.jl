# Source-byte digest for COMPONENT_ID, over the files in the given order.

function src_component_digest(pkg_src_dir::AbstractString, files::Union{Tuple{Vararg{AbstractString}}, Vector{String}})::String
    ctx = SHA.SHA256_CTX()
    root = String(pkg_src_dir)
    for rel in files
        path = joinpath(root, rel)
        isfile(path) || throw(ArgumentError("src digest: missing source file $(path)"))
        SHA.update!(ctx, read(path))
    end
    return SHA.bytes2hex(SHA.digest!(ctx))
end

"""
Every `.jl` file below `dirs`, relative to `root`, in an order that does not depend on the machine.

The digest reads the folders and not a list, because a file that is missing from a list
is never compared, and nothing shows it.
"""
function src_component_files(root::AbstractString, dirs::Vector{String})::Vector{String}
    out = String[]
    for top in dirs
        for (dir, _, names) in walkdir(joinpath(root, top)), name in names
            endswith(name, ".jl") || continue
            push!(out, replace(relpath(joinpath(dir, name), root), '\\' => '/'))
        end
    end
    return sort!(out)
end
