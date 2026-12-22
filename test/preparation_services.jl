using MetaStrategist
using SHA

@testset "Source inventory retains exact file digests" begin
    inventory, unknown = source_inventory((MetaStrategist, MetaStrategist, Main))
    root = pkgdir(MetaStrategist)
    @test unknown.status === :unknown && isempty(unknown.files)
    @test inventory.status === :source_inventory && !isempty(inventory.files)
    @test any(row -> filesize(joinpath(root, row.path)) > 4096, inventory.files)
    @test all(
        row -> row.sha256 == bytes2hex(open(SHA.sha256, joinpath(root, row.path))),
        inventory.files,
    )
end

primitive type PortableTestInteger <: Integer 16 end
Base.print(io::IO, value::PortableTestInteger) = print(io, reinterpret(Int16, value))

@testset "Prepared receipt bytes and exact type admission preserve the dynamic contract" begin
    values=(
        nothing,
        true,
        false,
        :mobile,
        "é",
        Int8(-7),
        Int16(-7),
        Int32(-7),
        Int64(-7),
        Int128(-7),
        UInt8(7),
        UInt16(7),
        UInt32(7),
        UInt64(7),
        UInt128(7),
        Float16(-0.0),
        Float32(1.5),
        Float64(NaN),
        Float64(Inf),
        (),
        (1, "é", :typed),
        (b = (x = 1, y = 2.0), a = false),
    )
    for value in values
        @test MS.canonical_value(value, Val(:prepared))==MS.canonical_value(value)
    end
    custom=reinterpret(PortableTestInteger, Int16(7))
    @test MS.canonical_value(custom)=="i$(typeof(custom)):7;"
    @test_throws ArgumentError MS.canonical_value(custom, Val(:prepared))
    @test_throws ArgumentError MS.canonical_value([1, 2], Val(:prepared))
    @test_throws ArgumentError MS.canonical_value("/absolute", Val(:prepared))
    a=MS.VariantIdentity("shape", Int, Tuple{Int}, :typed)
    b=MS.VariantIdentity("shape", Int, Tuple{Int}, :typed)
    c=MS.VariantIdentity("shape", Int, Tuple{Float64}, :typed)
    @test a==b && hash(a)==hash(b) && c!=a
    @test b in Set([a]) && !(c in Set([a]))
    args=(
        unit = "fixture",
        component = (x = 1,),
        execution = (mode = :typed,),
        model_revision = UInt64(2),
        resources = (model = (evaluator_types = ("A", "B"),),),
    )
    @test receipt_snapshot(preparation_receipt(; args..., codec = Val(:prepared))) ==
          receipt_snapshot(preparation_receipt(; args...))
end

@testset "Preparation service and receipt persistence" begin
    b=GenerationBudget(max_variants = 1)
    @test deepcopy(b)===b
    @test default_preparation_service()===default_preparation_service()
    c=PhaseCatalog()
    register_phase!(
        c,
        PhaseDefinition(:a, :add, (p, c)->(f->(f[]+=p.amount)); writes = (:x,)),
    )
    p=StrategyProfile(:test, "1", Dict(:a=>PhaseChoice(:add; amount = 1)))
    ir=resolve_strategy(c, p; roots = (:a,))
    k=prepare_strategy(ir; budget = b, mode = :typed)
    f=Ref(0)
    execute!(k.kernel, f)
    @test f[]==1 && k.mode==:typed
    @test preparation_statistics(b).variants==1
    @test prepare_strategy(ir; budget = b).mode==:reference
    @test preparation_statistics(b).recycle_requested
    r=preparation_receipt(
        unit = "unit-1",
        component = (; key = ir.semantic_key),
        execution = (; mode = :typed),
        model_revision = UInt64(2),
    )
    mktempdir() do dir
        path=joinpath(dir, "r.toml")
        write_preparation_receipt(path, r)
        @test MetaStrategist.canonical_value(read_preparation_receipt(path)) ==
              MetaStrategist.canonical_value(receipt_snapshot(r))
        @test_throws ArgumentError write_preparation_receipt(path, r)
        text=read(path, String)
        write(path, replace(text, r.identity=>repeat("0", 64)))
        @test_throws ArgumentError read_preparation_receipt(path)
    end
end

@testset "Effect ordering agrees with independent transitive closure" begin
    for n in (2, 4, 8, 16), variant = 1:12
        edges=falses(n, n)
        for i = 1:n, j = (i+1):n
            edges[i, j]=iszero(mod(11i+7j+variant, 5)) || (iseven(variant) && j==i+1)
        end
        closure=copy(edges)
        for k = 1:n, i = 1:n, j = 1:n
            closure[i, j] |= closure[i, k] && closure[k, j]
        end
        ordered=all(closure[i, j] || closure[j, i] for i = 1:n for j = (i+1):n)
        catalog=PhaseCatalog()
        defaults=Dict{Symbol,PhaseChoice}()
        for i = 1:n
            role=Symbol("p", i)
            register_phase!(
                catalog,
                PhaseDefinition(
                    role,
                    :test,
                    (p, c)->identity;
                    dependencies = Tuple(Symbol("p", j) for j = 1:n if edges[j, i]),
                    reads = (:shared,),
                    writes = (:shared,),
                ),
            )
            defaults[role]=PhaseChoice(:test)
        end
        profile=StrategyProfile(:dag, "1", defaults)
        if ordered
            ir=resolve_strategy(
                catalog,
                profile;
                roots = Tuple(keys(defaults)),
                inputs = (:shared,),
            )
            @test length(ir.phases)==n
            @test [p.definition.category for p in ir.phases]==[Symbol("p", i) for i = 1:n]
        else
            @test_throws ArgumentError resolve_strategy(
                catalog,
                profile;
                roots = Tuple(keys(defaults)),
                inputs = (:shared,),
            )
        end
    end
end

@testset "Repeated source inventory preserves receipt bytes and refreshes on changes" begin
    cache = SourceInventoryCache()
    modules = (MetaStrategist, Main)
    inventory = source_inventory(modules, cache)
    @test source_inventory(modules) == inventory
    @test source_inventory(modules, cache) === inventory
    @test MS.canonical_value(inventory, Val(:prepared)) == MS.canonical_value(inventory)
    @test_throws ArgumentError MS.canonical_value(
        (path = "/outside", sha256 = "test"),
        Val(:prepared),
    )
    mktempdir() do dir
        file=joinpath(dir, "entry.jl")
        write(file, "before")
        stamp=(file, stat(file))
        @test MS._unchanged_source(stamp)
        write(file, "changed content")
        @test !MS._unchanged_source(stamp)
        push!(cache.stamps, stamp)
        cache.inventory=()
        @test source_inventory(modules, cache)==inventory
    end
    @test source_inventory((Main,), cache)==source_inventory((Main,))
end

import Aqua

@testset "Inventory cache tracks nested source directories" begin
    cache = MS.SourceInventoryCache()
    inventory = source_inventory((Aqua,), cache)
    @test inventory == source_inventory((Aqua,))
    paths = first.(cache.stamps)
    for (dir, children, _) in walkdir(joinpath(pkgdir(Aqua), "src"))
        for child in children
            @test joinpath(dir, child) in paths
        end
    end
    @test source_inventory((Aqua,), cache) === inventory
end
