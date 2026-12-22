# Build and reuse a strategy

A strategy specifies which operations to run and how they depend on each other.
The example uses a mutable score owned by the caller. The phase objects only
store the parameters needed to update it.

## Define the phases

```@example score
using MetaStrategist

struct AddScore
    points::Int
end

function (phase::AddScore)(score)
    score[] += phase.points
    return nothing
end

catalog = PhaseCatalog()
builder = (parameters, context) -> AddScore(parameters.points)
register_phase!(catalog, PhaseDefinition(:base, :add, builder;
    reads = (:score,), writes = (:score,)))
register_phase!(catalog, PhaseDefinition(:bonus, :add, builder;
    dependencies = (:base,), reads = (:score,), writes = (:score,)))
nothing # hide
```

## Resolve once

Choosing the bonus phase as a root includes its base dependency. Resolution
checks the required inputs and chooses an execution order.

```@example score
profile = StrategyProfile(:scoring, "1", (
    :base => PhaseChoice(:add; points = 2),
    :bonus => PhaseChoice(:add; points = 3),
))
plan = resolve_strategy(catalog, profile; roots = (:bonus,), inputs = (:score,))
prepared = prepare_strategy(plan)
score = Ref(0)
execute!(prepared.kernel, score)
@assert score[] == 5
score[]
```

## Run again

Use the same kernel when only the input data changes. Here the application
resets the score before each run. Omit the reset to accumulate changes.

```@example score
for initial in 10:20
    score[] = initial
    execute!(prepared.kernel, score)
    @assert score[] == initial + 5
end
score[]
```

The example needs no separate workspace. For array workloads, store reusable
buffers in the execution context and pass it to each phase. Give simultaneous
executions independent mutable state. If phases hold mutable state as well,
use independent kernels and check how external resources are copied.

## Check a strategy before tuning

Compare the result with a reference execution. Time preparation and repeated
execution separately. The first call can include compilation.

```@example score
reference = prepare_strategy(plan; mode = :reference)
other = Ref(20)
execute!(reference.kernel, other)
@assert other[] == score[]
saved = strategy_snapshot(plan)
@assert restore_strategy(catalog, saved).semantic_key == plan.semantic_key
nothing # hide
```

A snapshot records the strategy choices. Keep any application data or
in-progress score separately.

## Bound event storage

Create an `EventBuffer` in the task that will write to it. Its capacity
limits the number of records. Once full, it counts dropped events and
keeps earlier records. Array payloads are copied into tuples, so the
caller can reuse the original array immediately.

```@example telemetry
using MetaStrategist
sink = EventBuffer(capacity=1)
trial = [2, 4]
observe!(sink, :candidate; values=trial)
trial[1] = 7
observe!(sink, :candidate; values=trial)
saved = events(sink)
@assert only(saved).payload.values == (2, 4)
@assert sink.dropped == 1
only(saved).payload
```

Recording a payload and taking a snapshot with `events` can allocate.
Pass `nothing` as the sink to discard observations. Avoid constructing
expensive payloads when recording is disabled.

## Select a constraint representation

Representation selection is an optional cold step before preparing a strategy. It loads no
solver and does not require an execution engine to use MetaStrategist. Candidates and the
context are immutable named tuples; capabilities and requirements are treated as sets.
Provenance strings follow the same portable strategy-parameter rules as preparation receipts;
absolute paths are rejected.

```@example representations
using MetaStrategist

context = (
    semantic_id = :sum,
    version = v"1.0.0",
    capabilities = (:cpu,),
    require_exact = true,
    evaluations = 1000,
)
native = (
    name = :native,
    kind = :native,
    semantic_id = :sum,
    version = v"1.0.0",
    exactness = :exact,
    provenance = "example",
    incremental = false,
    requirements = (),
    preparation_cost = 20.0,
    evaluation_cost = 2.0,
    memory = 8,
    auxiliaries = 0,
)
quadratic = (
    name = :quadratic,
    kind = :quadratic,
    semantic_id = :sum,
    version = v"1.0.0",
    exactness = :exact,
    provenance = "example",
    incremental = true,
    requirements = (:cpu,),
    preparation_cost = 5.0,
    evaluation_cost = 0.25,
    memory = 16,
    auxiliaries = 2,
)
candidates = (native, quadratic)
selection = select_representation(context, candidates)
@assert policy(context, candidates) == selection.name == :quadratic

problem = ProblemDescriptor("representation-example")
plan = StrategyPlan(
    :sum_plan,
    problem,
    :example_solver,
    (selection.component,);
    resources = (:cpu,),
)
@assert only(plan.components).implementation == :quadratic

choose_native = (context, admissible) -> :native
@assert select_representation(context, candidates; policy=choose_native).name == :native
nothing # hide
```

Filtering is exact on `semantic_id` and `version`. Only `exactness == :exact` satisfies
`require_exact`, and every candidate requirement must occur in the backend capabilities.
Filtering finishes before any ranking. A custom policy receives only the admissible
candidates, sorted by name, and must return one of their names as a `Symbol`; this also
provides an explicit choice. An empty admissible set or an invalid policy result is an error.

The default policy minimizes `preparation_cost + evaluations * evaluation_cost`. Ties are
broken by lower evaluation cost, preparation cost, memory and auxiliary count, then by
incremental support, exactness and lexical name. Consequently, `kind == :native` has no
implicit preference and the evaluation count can change the selected representation.

`select_representation` returns the selected `name` and normalized `candidate`, a
`StrategyComponent` named `component` that can be inserted directly into a `StrategyPlan`,
and a deterministic `trace`. The trace records the normalized context, every candidate with
its rejection reasons, eligible names, and the selected identity, version, exactness,
requirements, costs, memory, auxiliaries, incrementality and provenance. Versions are strings
in this portable trace. Its SHA-256 `identity` is unchanged by candidate ordering or by
reordering and duplicating capability and requirement entries. The same normalized inputs and
deterministic policy therefore replay the same selection and trace, without implicit learning.
