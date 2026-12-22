using MetaStrategist
using Test

function _representation_test_candidate(
    name,
    kind;
    semantic_id = :sum,
    version = v"1.0.0",
    exactness = :exact,
    provenance = "test",
    incremental = false,
    requirements = (),
    preparation_cost = 1.0,
    evaluation_cost = 1.0,
    memory = 1,
    auxiliaries = 0,
)
    return (;
        name,
        kind,
        semantic_id,
        version,
        exactness,
        provenance,
        incremental,
        requirements,
        preparation_cost,
        evaluation_cost,
        memory,
        auxiliaries,
    )
end

@testset "Representation filtering and cost policy" begin
    context = (;
        semantic_id = :sum,
        version = v"1.0.0",
        capabilities = (:incremental, :cpu, :cpu),
        require_exact = true,
        evaluations = 100,
    )
    native = _representation_test_candidate(
        :native,
        :native;
        preparation_cost = 50.0,
        evaluation_cost = 2.0,
        memory = 8,
    )
    bridge = _representation_test_candidate(
        :bridge,
        :bridge;
        requirements = (:cpu, :cpu),
        incremental = true,
        preparation_cost = 5.0,
        evaluation_cost = 0.5,
        memory = 16,
        auxiliaries = 2,
    )
    approximate = _representation_test_candidate(
        :approximate,
        :bridge;
        exactness = :approximate,
        preparation_cost = 0.0,
        evaluation_cost = 0.01,
    )
    no_callbacks = _representation_test_candidate(
        :no_callbacks,
        :bridge;
        requirements = (:penalty_callbacks,),
        preparation_cost = 0.0,
        evaluation_cost = 0.01,
    )
    wrong_semantic = _representation_test_candidate(
        :wrong_semantic,
        :native;
        semantic_id = :all_different,
        preparation_cost = 0.0,
    )
    wrong_version = _representation_test_candidate(
        :wrong_version,
        :native;
        version = v"2.0.0",
        preparation_cost = 0.0,
    )
    candidates = (native, bridge, approximate, no_callbacks, wrong_semantic, wrong_version)

    @test policy(context, candidates) === :bridge
    @test policy(context, reverse(candidates)) === :bridge
    selection = select_representation(context, candidates)
    @test selection.trace.eligible == (:bridge, :native)
    @test selection.trace.context.capabilities == (:cpu, :incremental)
    @test selection.trace.selected.requirements == (:cpu,)
    @test selection.trace.selected.provenance == "test"
    @test selection.trace.estimated_cost == 55.0
    rows = Dict(row.candidate.name => row for row in selection.trace.candidates)
    @test rows[:approximate].reasons == (:exactness,)
    @test rows[:no_callbacks].reasons == (:capabilities,)
    @test rows[:wrong_semantic].reasons == (:semantic_id,)
    @test rows[:wrong_version].reasons == (:version,)
end

@testset "Representation cost and resource tie breakers" begin
    context = (;
        semantic_id = :sum,
        version = v"1.0.0",
        capabilities = (:cpu,),
        require_exact = false,
        evaluations = 100,
    )
    low_evaluation = _representation_test_candidate(
        :low_evaluation,
        :bridge;
        preparation_cost = 100.0,
        evaluation_cost = 1.0,
    )
    low_preparation = _representation_test_candidate(
        :low_preparation,
        :native;
        preparation_cost = 0.0,
        evaluation_cost = 10.0,
    )
    pair = (low_evaluation, low_preparation)
    @test policy(context, pair) === :low_evaluation
    @test policy(merge(context, (; evaluations = 0)), pair) === :low_preparation

    small_memory =
        _representation_test_candidate(:small_memory, :native; memory = 1, auxiliaries = 5)
    large_memory = _representation_test_candidate(
        :large_memory,
        :bridge;
        memory = 2,
        incremental = true,
    )
    @test policy(context, (large_memory, small_memory)) === :small_memory

    few_auxiliaries =
        _representation_test_candidate(:few_auxiliaries, :native; auxiliaries = 0)
    many_auxiliaries = _representation_test_candidate(
        :many_auxiliaries,
        :bridge;
        auxiliaries = 1,
        incremental = true,
    )
    @test policy(context, (many_auxiliaries, few_auxiliaries)) === :few_auxiliaries

    incremental = _representation_test_candidate(:incremental, :native; incremental = true)
    nonincremental = _representation_test_candidate(:nonincremental, :native)
    @test policy(context, (nonincremental, incremental)) === :incremental

    exact = _representation_test_candidate(:exact, :native)
    approximate =
        _representation_test_candidate(:approximate, :native; exactness = :approximate)
    @test policy(context, (approximate, exact)) === :exact
end

@testset "Representation component and deterministic trace" begin
    context = (;
        semantic_id = :sum,
        version = v"1.0.0",
        capabilities = (:cpu,),
        require_exact = true,
        evaluations = 100,
    )
    native = _representation_test_candidate(
        :native,
        :native;
        preparation_cost = 50.0,
        evaluation_cost = 2.0,
    )
    bridge = _representation_test_candidate(
        :bridge,
        :bridge;
        requirements = (:cpu,),
        preparation_cost = 5.0,
        evaluation_cost = 0.5,
    )
    candidates = (native, bridge)
    selection = select_representation(context, candidates)

    @test selection.name === :bridge
    @test selection.candidate.name === selection.name
    @test selection.component isa StrategyComponent
    @test selection.component.role === :constraint_representation
    @test selection.component.implementation === :bridge
    @test selection.component.requires == Set((:cpu,))
    @test selection.component.parameters.version == "1.0.0"
    @test selection.component.parameters.trace == selection.trace
    problem = ProblemDescriptor("representation-test")
    plan = StrategyPlan(
        :representation_plan,
        problem,
        :solver,
        (selection.component,);
        resources = (:cpu,),
    )
    @test only(plan.components) === selection.component

    replay_context = merge(context, (; capabilities = (:cpu, :cpu)))
    replay_bridge = merge(bridge, (; requirements = (:cpu, :cpu)))
    replay = select_representation(replay_context, (replay_bridge, native))
    @test replay.trace == selection.trace
    @test replay.trace.identity == selection.trace.identity
    @test occursin(r"^[0-9a-f]{64}$", selection.trace.identity)
    @test MetaStrategist.canonical_value(selection.trace) isa String
    receipt = preparation_receipt(;
        unit = :representation,
        component = selection.component.parameters,
        execution = (; mode = :selected),
        model_revision = 1,
    )
    @test occursin(r"^[0-9a-f]{64}$", receipt.identity)
end

@testset "Explicit representation policy and admission failures" begin
    context = (;
        semantic_id = :sum,
        version = v"1.0.0",
        capabilities = (:cpu,),
        require_exact = true,
        evaluations = 10,
    )
    native = _representation_test_candidate(:native, :native; preparation_cost = 2.0)
    callback = _representation_test_candidate(
        :callback,
        :bridge;
        requirements = (:penalty_callbacks,),
        preparation_cost = 0.0,
        evaluation_cost = 0.0,
    )
    candidates = (callback, native)
    @test policy(context, candidates) === :native

    explicit = function (normalized_context, eligible)
        @test normalized_context.capabilities == (:cpu,)
        @test Tuple(candidate.name for candidate in eligible) == (:native,)
        return :native
    end
    @test select_representation(context, candidates; policy = explicit).name === :native
    @test_throws ArgumentError select_representation(
        context,
        candidates;
        policy = (context, eligible) -> :callback,
    )
    @test_throws ArgumentError select_representation(
        context,
        candidates;
        policy = (context, eligible) -> "native",
    )
    @test_throws ArgumentError policy(context, (callback,))
    @test_throws ArgumentError select_representation(context, (callback,))

    called = Ref(false)
    @test_throws ArgumentError select_representation(
        context,
        (callback,);
        policy = (context, eligible) -> (called[] = true; :native),
    )
    @test !called[]
    @test_throws ArgumentError policy(context, (native, native))
    @test_throws ArgumentError policy(merge(context, (; evaluations = -1)), (native,))
    @test_throws ArgumentError policy(context, (merge(native, (; preparation_cost = NaN)),))
    @test_throws ArgumentError policy(context, (merge(native, (; memory = -1)),))
    @test_throws ArgumentError policy(
        context,
        (merge(native, (; requirements = (:cpu, "cpu"))),),
    )
    @test_throws ArgumentError policy((; semantic_id = :sum), (native,))
end
