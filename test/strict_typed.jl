struct NumberedPhase{N} end
(::NumberedPhase{N})(value) where {N} = (value[]+=N; nothing)
typed_bytes(k, r) = @allocated execute!(k, r)
@testset "Typed phase dispatch reuses the supplied frame" begin
    for n in (0, 1, 6, 16, 32, 64, 128)
        kernel=MS.TypedKernel(ntuple(i->NumberedPhase{i}(), n))
        value=Ref(0)
        typed_bytes(kernel, value)
        value[]=0
        @test typed_bytes(kernel, value)==0
        @test value[]==sum(1:n)
    end
end

@testset "Strict typed realization has real work and explicit admission failures" begin
    calls=Ref(0)
    catalog=PhaseCatalog()
    register_phase!(
        catalog,
        PhaseDefinition(
            :add,
            :add,
            (parameters, context)->begin
                calls[]+=1
                AddPhase(parameters.n)
            end;
            writes = (:value,),
        ),
    )
    profile=StrategyProfile(:strict, "1", Dict(:add=>PhaseChoice(:add; n = 3)))
    ir=resolve_strategy(catalog, profile; roots = (:add,))
    template=strategy_template(ir)
    quota=GenerationBudget(max_variants = 1)
    prepared=@inferred instantiate_strategy(
        template,
        Ref(0),
        Val(:typed);
        budget = quota,
        execution_type = Ref{Int},
    )
    @test prepared.kernel isa MS.TypedKernel
    @test prepared.mode==:typed
    value=Ref(0)
    execute!(prepared.kernel, value)
    @test value[]==3
    @test calls[]==1 && preparation_statistics(quota).variants==1
    same=instantiate_strategy(
        template,
        Ref(0),
        Val(:typed);
        budget = quota,
        execution_type = Ref{Int},
    )
    @test typeof(same)==typeof(prepared) && preparation_statistics(quota).fallbacks==0
    @test_throws ArgumentError instantiate_strategy(
        template,
        Ref(0.0),
        Val(:typed);
        budget = quota,
        execution_type = Ref{Float64},
    )
    @test preparation_statistics(quota).recycle_requested
    exhausted=GenerationBudget(max_variants = 0)
    before=calls[]
    @test_throws ArgumentError instantiate_strategy(
        template,
        Ref(0),
        Val(:typed);
        budget = exhausted,
    )
    @test calls[]==before && preparation_statistics(exhausted).fallbacks==0
    dynamic=MS.StrategyTemplate(
        Any[template.factories...],
        template.semantic_key,
        template.shape_key,
        template.snapshot,
    )
    @test_throws ArgumentError instantiate_strategy(dynamic, Ref(0), Val(:typed))
    @test instantiate_strategy(dynamic, Ref(0); mode = :typed).mode==:reference
    @test preparation_statistics(exhausted).preparations==1
end
