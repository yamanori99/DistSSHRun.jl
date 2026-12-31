using Test

# Oracle: expressions and source strings that DistSSHRun sends to a worker or a
# child process, generated from fixed inputs, equal the files under
# `test/fixtures/child_source/`. Exprs are compared as printed with line
# numbers removed, so a file move does not change them. A golden file ends
# in one newline; whether the source itself ends in a newline is pinned in
# `ends_in_newline`.
#
# Each one must also run without DistSSHRun (see "Design rules" in CONTRIBUTING.md): no
# embedded `Module` or `GlobalRef`, and no free name that is a DistSSHRun
# binding. A name the code binds itself (assignment, argument, loop variable,
# `using` / `import`) is not free.

@testset "child process sources" begin
    R = DistSSHRun
    golden(name) = rstrip(read(_fixture(joinpath("child_source", name)), String), '\n')
    body(text) = rstrip(text, '\n')
    ends_in_newline = Set(
        [
            "go_slot_loader_src.txt",
            "julia_sysimage_identity_eval.txt",
            "project_deps_probe_expr.txt",
            "tar_pull_filtered.txt",
        ],
    )
    expr_text(ex) = string(Base.remove_linenums!(deepcopy(ex)))

    exprs = [
        "worker_pkg_precompile_expr.txt" => R._WORKER_PKG_PRECOMPILE_EXPR,
        "process_snapshot_expr.txt" => R._process_snapshot_expr(),
        "worker_blas_apply_expr_4.txt" => R._worker_blas_apply_expr(4),
    ]
    sources = [
        "julia_sysimage_identity_eval.txt" => R._JULIA_SYSIMAGE_IDENTITY_EVAL,
        "julia_version_commit_eval.txt" => R._JULIA_VERSION_COMMIT_EVAL,
        "instantiate_remote_e.txt" => R._instantiate_remote_e(),
        "project_deps_probe_expr.txt" => R._project_deps_probe_expr(
            [("Dep", "../Dep", "../Dep"), ("Tool", "~/dev/Tool", "~/dev/Tool")],
        ),
        "go_slot_loader_src.txt" => R._GO_SLOT_LOADER_SRC,
        "tar_pull_all.txt" => R._TAR_PULL_ALL,
        "tar_pull_filtered.txt" => R._TAR_PULL_FILTERED,
    ]

    @testset "golden $name" for (name, ex) in exprs
        @test body(expr_text(ex)) == golden(name)
        @test endswith(expr_text(ex), '\n') == (name in ends_in_newline)
    end
    @testset "golden $name" for (name, src) in sources
        @test body(src) == golden(name)
        @test endswith(src, '\n') == (name in ends_in_newline)
    end
    @testset "golden remote_stdlib_julia_e.txt" begin
        sh = R._remote_stdlib_julia_e(
            "/opt/julia-1.13.4/bin/julia",
            "using Tar; print(1)";
            args = ["'~/App'"],
        )
        @test body(sh) == golden("remote_stdlib_julia_e.txt")
        @test !endswith(sh, '\n')
    end

    function bound_names!(acc::Set{Symbol}, x)
        if x isa Symbol
            push!(acc, x)
        elseif x isa Expr
            if x.head === :(::) || x.head === :kw
                bound_names!(acc, x.args[1])
            elseif x.head === :call || x.head === :where
                foreach(a -> bound_names!(acc, a), x.args)
            elseif x.head in (:tuple, :parameters, :(=), :local, :global, :(...))
                foreach(a -> bound_names!(acc, a), x.args)
            end
        end
        return acc
    end

    function locals!(acc::Set{Symbol}, x)
        x isa Expr || return acc
        h = x.head
        if h === :(=) || h === :function || h === :(->)
            bound_names!(acc, x.args[1])
        elseif h === :for || h === :let
            bound_names!(acc, x.args[1])
        elseif h === :try && length(x.args) >= 2 && x.args[2] isa Symbol
            push!(acc, x.args[2])
        elseif h === :using || h === :import
            for a in x.args
                a isa Expr && a.head === :(.) && push!(acc, a.args[end])
                a isa Expr && a.head === :(:) && foreach(b -> push!(acc, b.args[end]), a.args)
            end
        elseif h === :local || h === :global
            foreach(a -> bound_names!(acc, a), x.args)
        end
        foreach(a -> locals!(acc, a), x.args)
        return acc
    end

    # Free names and embedded values. The field after `.` is not a free name.
    function refs!(names::Set{Symbol}, values::Vector{Any}, x)
        if x isa Symbol
            push!(names, x)
        elseif x isa Expr
            if x.head === :(.) && length(x.args) == 2 && x.args[2] isa QuoteNode
                refs!(names, values, x.args[1])
            else
                foreach(a -> refs!(names, values, a), x.args)
            end
        elseif x isa Module || x isa GlobalRef
            push!(values, x)
        end
        return nothing
    end

    function parent_refs(ex)
        names = Set{Symbol}()
        values = Any[]
        refs!(names, values, ex)
        free = setdiff(names, locals!(Set{Symbol}(), ex))
        hits = sort!(
            [s for s in free if isdefined(R, s) && !isdefined(Base, s) && !isdefined(Core, s)],
        )
        return hits, values
    end

    parsed = vcat(
        exprs,
        [name => Meta.parseall(src) for (name, src) in sources],
    )
    @testset "no parent binding in $name" for (name, ex) in parsed
        hits, values = parent_refs(ex)
        @test isempty(hits)
        @test isempty(values)
    end

    @testset "the check sees a parent binding" begin
        hits, values = parent_refs(:(DistSSHRun.posix_quote(x)))
        @test hits == [:DistSSHRun]
        hits, _ = parent_refs(Meta.parseall("y = _remote_stdlib_julia_e(1, 2)"))
        @test hits == [:_remote_stdlib_julia_e]
        _, values = parent_refs(Expr(:call, GlobalRef(R, :posix_quote), "a"))
        @test length(values) == 1
    end

    @testset "Base-only sources run in a bare module" begin
        bare = Module(:ChildSourceBare)
        snap = Core.eval(bare, R._process_snapshot_expr())
        @test snap isa Dict{String, String}
        @test snap["commit"] == string(Base.GIT_VERSION_INFO.commit)
        for src in (R._JULIA_VERSION_COMMIT_EVAL, R._JULIA_SYSIMAGE_IDENTITY_EVAL)
            out = mktemp() do path, io
                redirect_stdout(io) do
                    Core.eval(Module(:ChildSourceBare), Meta.parseall(src))
                end
                flush(io)
                read(path, String)
            end
            @test !isempty(out)
        end
    end
end
