# Precompile-time component fingerprint.

const _COMPONENT_SRC_DIGEST = src_component_digest(@__DIR__, src_component_files(@__DIR__, ["."]))

const _COMPONENT_PKG_VERSION = begin
    path = joinpath(@__DIR__, "..", "Project.toml")
    if isfile(path)
        string(get(TOML.parsefile(path), "version", "0.0.0"))
    else
        "0.0.0"
    end
end

const COMPONENT_ID = (
    name = "DistSSHBase",
    uuid = Base.UUID("f0a69307-14e5-4272-8c28-20680d05bac8"),
    version = _COMPONENT_PKG_VERSION,
    digest = _COMPONENT_SRC_DIGEST,
)
