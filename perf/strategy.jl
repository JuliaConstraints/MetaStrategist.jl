module Strategies

using MetaStrategist

struct Update
    weight::Int
end

function (phase::Update)(ctx)
    ctx.score[] += phase.weight * ctx.input[]
    return nothing
end

function prepare(mode)
    catalog = PhaseCatalog()
    factory = (params, _) -> Update(params.weight)
    register_phase!(catalog, PhaseDefinition(:base, :add, factory))
    register_phase!(catalog, PhaseDefinition(:bonus, :add, factory; dependencies = (:base,)))
    profile = StrategyProfile(:score, "1", (
        :base => PhaseChoice(:add; weight = 2),
        :bonus => PhaseChoice(:add; weight = 3),
    ))
    plan = resolve_strategy(catalog, profile; roots = (:bonus,))
    state = (score = Ref(0), input = Ref(0))
    prepared = prepare_strategy(plan; mode, execution_type = typeof(state))
    prepared.mode == mode || error("Unexpected fallback for $mode")
    return (; prepared.kernel, state)
end

function operation(ctx)
    ctx.state.score[] = 0
    for i in 1:1024
        ctx.state.input[] = i
        execute!(ctx.kernel, ctx.state)
    end
    return ctx.state.score[]
end

verify(ctx, value) = value == 5 * sum(1:1024) && ctx.state.input[] == 1024
function make_case(params)
    mode = Symbol(params["mode"])
    return (; prepare = () -> prepare(mode), operation, verify)
end

end
