const REPRESENTATION_TRACE_SCHEMA = "constraint-representation-selection/1"

const _REPRESENTATION_CONTEXT_FIELDS =
    (:semantic_id, :version, :capabilities, :require_exact, :evaluations)
const _REPRESENTATION_CANDIDATE_FIELDS = (
    :name,
    :kind,
    :semantic_id,
    :version,
    :exactness,
    :provenance,
    :incremental,
    :requirements,
    :preparation_cost,
    :evaluation_cost,
    :memory,
    :auxiliaries,
)

function _exact_representation_fields(value, fields)
    value isa NamedTuple || return false
    actual = Set(keys(value))
    return length(actual) == length(fields) && all(field -> field in actual, fields)
end

function _normalize_representation_context(context)
    _exact_representation_fields(context, _REPRESENTATION_CONTEXT_FIELDS) || throw(
        ArgumentError(
            "context must have exactly semantic_id, version, capabilities, require_exact and evaluations",
        ),
    )
    valid =
        context.semantic_id isa Symbol &&
        context.version isa VersionNumber &&
        context.capabilities isa Tuple &&
        all(capability -> capability isa Symbol, context.capabilities) &&
        context.require_exact isa Bool &&
        context.evaluations isa Int
    valid || throw(ArgumentError("invalid constraint representation context field types"))
    context.evaluations >= 0 ||
        throw(ArgumentError("context evaluations must be non-negative"))
    capabilities = Tuple(sort!(unique!(Symbol[context.capabilities...]); by = string))
    return (;
        semantic_id = context.semantic_id,
        version = context.version,
        capabilities = capabilities,
        require_exact = context.require_exact,
        evaluations = context.evaluations,
    )
end

function _normalize_representation_candidate(candidate)
    _exact_representation_fields(candidate, _REPRESENTATION_CANDIDATE_FIELDS) || throw(
        ArgumentError(
            "candidate must have exactly the documented constraint representation fields",
        ),
    )
    valid =
        candidate.name isa Symbol &&
        candidate.kind isa Symbol &&
        candidate.semantic_id isa Symbol &&
        candidate.version isa VersionNumber &&
        candidate.exactness isa Symbol &&
        candidate.provenance isa String &&
        candidate.incremental isa Bool &&
        candidate.requirements isa Tuple &&
        all(requirement -> requirement isa Symbol, candidate.requirements) &&
        candidate.preparation_cost isa Float64 &&
        candidate.evaluation_cost isa Float64 &&
        candidate.memory isa Int &&
        candidate.auxiliaries isa Int
    valid || throw(ArgumentError("invalid constraint representation candidate field types"))
    isempty(string(candidate.name)) &&
        throw(ArgumentError("a representation name cannot be empty"))
    for cost in (candidate.preparation_cost, candidate.evaluation_cost)
        isfinite(cost) && cost >= 0 ||
            throw(ArgumentError("representation costs must be finite and non-negative"))
    end
    candidate.memory >= 0 && candidate.auxiliaries >= 0 ||
        throw(ArgumentError("representation memory and auxiliaries must be non-negative"))
    canonical_value(candidate.provenance)
    requirements = Tuple(sort!(unique!(Symbol[candidate.requirements...]); by = string))
    return (;
        name = candidate.name,
        kind = candidate.kind,
        semantic_id = candidate.semantic_id,
        version = candidate.version,
        exactness = candidate.exactness,
        provenance = candidate.provenance,
        incremental = candidate.incremental,
        requirements = requirements,
        preparation_cost = candidate.preparation_cost,
        evaluation_cost = candidate.evaluation_cost,
        memory = candidate.memory,
        auxiliaries = candidate.auxiliaries,
    )
end

function _representation_rejections(candidate, context)
    reasons = Symbol[]
    candidate.semantic_id == context.semantic_id || push!(reasons, :semantic_id)
    candidate.version == context.version || push!(reasons, :version)
    if context.require_exact && candidate.exactness !== :exact
        push!(reasons, :exactness)
    end
    all(requirement -> requirement in context.capabilities, candidate.requirements) ||
        push!(reasons, :capabilities)
    return Tuple(reasons)
end

function _filter_representations(context, candidates)
    normalized_context = _normalize_representation_context(context)
    collected = Tuple(candidates)
    normalized = map(_normalize_representation_candidate, collected)
    names = [candidate.name for candidate in normalized]
    length(unique(names)) == length(names) ||
        throw(ArgumentError("constraint representation names must be unique"))
    rows = map(normalized) do candidate
        return (;
            candidate,
            reasons = _representation_rejections(candidate, normalized_context),
        )
    end
    ordered = Tuple(sort!(collect(rows); by = row -> string(row.candidate.name)))
    eligible = Tuple(row.candidate for row in ordered if isempty(row.reasons))
    isempty(eligible) && throw(ArgumentError("no admissible constraint representation"))
    return normalized_context, ordered, eligible
end

function _estimated_representation_cost(candidate, context)
    return candidate.preparation_cost +
           Float64(context.evaluations) * candidate.evaluation_cost
end

function _representation_rank(candidate, context)
    return (
        _estimated_representation_cost(candidate, context),
        candidate.evaluation_cost,
        candidate.preparation_cost,
        candidate.memory,
        candidate.auxiliaries,
        !candidate.incremental,
        candidate.exactness === :exact ? 0 : 1,
        string(candidate.exactness),
        string(candidate.name),
    )
end

function _default_representation_policy(context, candidates)
    selected = first(candidates)
    selected_rank = _representation_rank(selected, context)
    for index = 2:length(candidates)
        candidate = candidates[index]
        rank = _representation_rank(candidate, context)
        if isless(rank, selected_rank)
            selected = candidate
            selected_rank = rank
        end
    end
    return selected.name
end

"""
    policy(context, candidates) -> Symbol

Filter candidates by exact `semantic_id` and `version`, required exactness, and backend
capabilities, then select the lowest deterministic cost/resource rank. The estimated cost is
`preparation_cost + evaluations * evaluation_cost`; ties prefer lower evaluation and preparation
costs, memory, auxiliaries, incremental support, exactness, and finally lexical name. No solver is
loaded and native kind has no implicit preference. Provenance strings follow the portable
strategy-parameter rules; absolute paths are rejected.
"""
function policy(context, candidates)
    normalized_context, _, eligible = _filter_representations(context, candidates)
    return _default_representation_policy(normalized_context, eligible)
end

function _portable_representation(candidate)
    return (;
        name = candidate.name,
        kind = candidate.kind,
        semantic_id = candidate.semantic_id,
        version = string(candidate.version),
        exactness = candidate.exactness,
        provenance = candidate.provenance,
        incremental = candidate.incremental,
        requirements = candidate.requirements,
        preparation_cost = candidate.preparation_cost,
        evaluation_cost = candidate.evaluation_cost,
        memory = candidate.memory,
        auxiliaries = candidate.auxiliaries,
    )
end

"""
    select_representation(context, candidates; policy=_default) -> NamedTuple

Return `name`, the normalized `candidate`, a `component` suitable for `StrategyPlan`, and a
deterministic `trace`. A custom policy receives the normalized context and only admissible
candidates sorted by name; it must return the `Symbol` name of one of those candidates.
The trace records every candidate and rejection reason, the eligible names, full selected
identity/version/hypotheses/provenance, and a SHA-256 identity. Requirements and capabilities
are treated as sets and sorted, so input ordering does not affect the trace.
"""
function select_representation(context, candidates; policy = _default_representation_policy)
    normalized_context, rows, eligible = _filter_representations(context, candidates)
    name = policy(normalized_context, eligible)
    name isa Symbol || throw(ArgumentError("a representation policy must return a Symbol"))
    index = findfirst(candidate -> candidate.name === name, eligible)
    index === nothing && throw(
        ArgumentError("representation policy selected an inadmissible candidate: $name"),
    )
    selected = eligible[index]
    description = (;
        schema = REPRESENTATION_TRACE_SCHEMA,
        context = (;
            semantic_id = normalized_context.semantic_id,
            version = string(normalized_context.version),
            capabilities = normalized_context.capabilities,
            require_exact = normalized_context.require_exact,
            evaluations = normalized_context.evaluations,
        ),
        candidates = Tuple(
            (;
                candidate = _portable_representation(row.candidate),
                admissible = isempty(row.reasons),
                reasons = row.reasons,
            ) for row in rows
        ),
        eligible = Tuple(row.candidate.name for row in rows if isempty(row.reasons)),
        selected = _portable_representation(selected),
        estimated_cost = _estimated_representation_cost(selected, normalized_context),
    )
    identity = bytes2hex(SHA.sha256(canonical_value(description)))
    trace = merge(description, (; identity))
    parameters = merge(_portable_representation(selected), (; trace))
    component = StrategyComponent(
        :constraint_representation,
        selected.name;
        requires = selected.requirements,
        parameters...,
    )
    return (; name, candidate = selected, component, trace)
end
