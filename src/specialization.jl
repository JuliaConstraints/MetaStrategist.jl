"""
Versioned choice. Parameters are portable values, never captured executable state.
"""
struct PhaseChoice
    implementation::Symbol
    version::String
    parameters::NamedTuple
end
function PhaseChoice(implementation::Symbol, version::AbstractString = "1"; parameters...)
    p = _normalize_strategy_value((; parameters...))
    canonical_value(p) # reject unsupported/mutable parameter values at entry
    return PhaseChoice(implementation, String(version), p)
end

"""
Explicit removal; absence of an override means inheritance instead.
"""
struct SuppressPhase end

"""
Cold registration. A factory receives (parameters, preparation_context) once per unit.
Effects describe resources in the execution context. An ordering must exist for every
read/write conflict; dependencies and before/after declarations establish that order.
"""
struct PhaseDefinition
    category::Symbol
    implementation::Symbol
    version::String
    factory::Any
    dependencies::Tuple
    before::Tuple
    after::Tuple
    reads::Tuple
    writes::Tuple
    invalidates::Tuple
    owns::Tuple
    requires::Tuple
    provides::Tuple
end
function PhaseDefinition(
    category::Symbol,
    implementation::Symbol,
    factory;
    version = "1",
    dependencies = (),
    before = (),
    after = (),
    reads = (),
    writes = (),
    invalidates = (),
    owns = (),
    requires = (),
    provides = (),
)
    lists = map((
        dependencies,
        before,
        after,
        reads,
        writes,
        invalidates,
        owns,
        requires,
        provides,
    )) do xs
        return Tuple(sort!(unique!(Symbol[xs...]); by = string))
    end
    return PhaseDefinition(category, implementation, String(version), factory, lists...)
end

"""
Cold registry mapping exact category, implementation, and version keys to phase definitions; duplicate registration is rejected.
"""
struct PhaseCatalog
    definitions::Dict{Tuple{Symbol,Symbol,String},PhaseDefinition}
end
PhaseCatalog() = PhaseCatalog(Dict{Tuple{Symbol,Symbol,String},PhaseDefinition}())
"""
Insert one exact category/implementation/version definition into a PhaseCatalog and return the catalog; reject duplicate keys.
"""
function register_phase!(catalog::PhaseCatalog, phase::PhaseDefinition)
    key=(phase.category, phase.implementation, phase.version)
    haskey(catalog.definitions, key) &&
        throw(ArgumentError("duplicate phase registration $key"))
    catalog.definitions[key]=phase
    return catalog
end

"""
Versioned defaults mapping phase categories to PhaseChoice values; resolution copies the defaults before applying explicit overrides.
"""
struct StrategyProfile
    id::Symbol
    version::String
    defaults::Dict{Symbol,PhaseChoice}
end
function StrategyProfile(id::Symbol, version::AbstractString, defaults)
    return StrategyProfile(id, String(version), Dict{Symbol,PhaseChoice}(defaults))
end

"""
Resolved pair of the exact registered phase definition and its portable parameter choice.
"""
struct ResolvedPhase
    definition::PhaseDefinition
    choice::PhaseChoice
end
"Cold resolved description. Never pass this object into the hot loop."
struct ExecutionIR
    phases::Vector{ResolvedPhase}
    inputs::Tuple
    capabilities::Tuple
    semantic_key::String
    shape_key::String
end

# Explicit type tags and exact float bits. This is an identity encoding, not Julia display.
"""
Encode supported immutable scalar/tuple values deterministically with explicit type tags and float bits. Reject absolute paths and unsupported mutable or executable parameter state.
"""
function canonical_value(x)
    x===nothing && return "n;"
    x isa Bool && return x ? "b1;" : "b0;"
    x isa Symbol && return "y"*canonical_value(string(x))
    if x isa String
        (startswith(x, "/") || startswith(x, "\\\\") || occursin(r"^[A-Za-z]:[/\\]", x)) &&
            throw(ArgumentError("absolute paths are not portable strategy parameters"))
        return "s$(ncodeunits(x)):"*x
    end
    x isa Integer && isbitstype(typeof(x)) && return "i$(typeof(x)):$(x);"
    x isa Union{Float16,Float32,Float64} && return "f$(sizeof(x)):$(bitstring(x));"
    if x isa NamedTuple
        names=sort!(collect(keys(x)); by = string)
        return "m"*join(canonical_value(name)*canonical_value(x[name]) for name in names)*";"
    end
    x isa Tuple && return "t"*join(canonical_value(value) for value in x)*";"
    throw(
        ArgumentError(
            "non-portable strategy parameter $(typeof(x)); use immutable scalar/tuple values",
        ),
    )
end

canonical_value(x, ::Val{:dynamic}) = canonical_value(x)

"The identical byte grammar for an explicitly prepared built-in scalar/tuple layout."
function canonical_value(x, ::Val{:prepared})
    io=IOBuffer()
    write_canonical_value(io, x)
    return String(take!(io))
end

function write_canonical_integer(io::IOBuffer, prefix::String, value::T) where {T<:Integer}
    write(io, prefix)
    write(io, string(value))
    write(io, ';')
    return nothing
end
function write_canonical_float(
    io::IOBuffer,
    value::T,
) where {T<:Union{Float16,Float32,Float64}}
    write(io, 'f')
    write(io, string(sizeof(value)))
    write(io, ':')
    write(io, bitstring(value))
    write(io, ';')
    return nothing
end

# Preserve the existing byte grammar at a deliberate heterogeneous metadata
# boundary. Recursion no longer creates a new specialization per receipt depth.
Base.@nospecializeinfer function write_canonical_value(io::IOBuffer, @nospecialize(x))
    if x===nothing
        write(io, "n;")
    elseif x isa Bool
        write(io, x ? "b1;" : "b0;")
    elseif x isa Symbol
        write(io, 'y')
        write_canonical_value(io, String(x))
    elseif x isa String
        (startswith(x, "/") || startswith(x, "\\\\") || occursin(r"^[A-Za-z]:[/\\]", x)) &&
            throw(ArgumentError("absolute paths are not portable strategy parameters"))
        write(io, 's')
        write(io, string(ncodeunits(x)))
        write(io, ':')
        write(io, x)
    elseif x isa Int8
        write_canonical_integer(io, "iInt8:", x)
    elseif x isa Int16
        write_canonical_integer(io, "iInt16:", x)
    elseif x isa Int32
        write_canonical_integer(io, "iInt32:", x)
    elseif x isa Int64
        write_canonical_integer(io, "iInt64:", x)
    elseif x isa Int128
        write_canonical_integer(io, "iInt128:", x)
    elseif x isa UInt8
        write_canonical_integer(io, "iUInt8:", x)
    elseif x isa UInt16
        write_canonical_integer(io, "iUInt16:", x)
    elseif x isa UInt32
        write_canonical_integer(io, "iUInt32:", x)
    elseif x isa UInt64
        write_canonical_integer(io, "iUInt64:", x)
    elseif x isa UInt128
        write_canonical_integer(io, "iUInt128:", x)
    elseif x isa Float16
        write_canonical_float(io, x)
    elseif x isa Float32
        write_canonical_float(io, x)
    elseif x isa Float64
        write_canonical_float(io, x)
    elseif x isa NamedTuple{(:path, :sha256),Tuple{String,String}}
        # Source inventories contain hundreds of identically shaped records.
        # Emit their sorted keys directly, retaining validation of both values.
        write(io, "mys4:path")
        write_canonical_value(io, x.path)
        write(io, "ys6:sha256")
        write_canonical_value(io, x.sha256)
        write(io, ';')
    elseif x isa NamedTuple
        names=String[String(name) for name in keys(x)]
        sort!(names)
        write(io, 'm')
        for name in names
            key=Symbol(name)
            write_canonical_value(io, key)
            write_canonical_value(io, Core.getfield(x, key))
        end
        write(io, ';')
    elseif x isa Tuple
        write(io, 't')
        for index = 1:length(x)
            write_canonical_value(io, Core.getfield(x, index))
        end
        write(io, ';')
    else
        throw(
            ArgumentError(
                "unprepared strategy scalar " *
                String(nameof(typeof(x))) *
                "; use the dynamic codec or prepare its representation explicitly",
            ),
        )
    end
    return nothing
end
"""
Replace parameter values by their type descriptions recursively, preserving tuple structure and deterministic named-tuple key order.
"""
function _parameter_shape(x::NamedTuple)
    return NamedTuple{Tuple(sort!(collect(keys(x));by = string))}(
        Tuple(_parameter_shape(x[k]) for k in sort!(collect(keys(x)); by = string)),
    )
end
_parameter_shape(x::Tuple) = map(_parameter_shape, x)
"""
Recursively sort named-tuple keys and normalize nested tuples without changing scalar values; canonical validation separately rejects unsupported values.
"""
_normalize_strategy_value(x::Tuple) = map(_normalize_strategy_value, x)
_normalize_strategy_value(x) = x
function _normalize_strategy_value(x::NamedTuple)
    names=Tuple(sort!(collect(keys(x)); by = string))
    return NamedTuple{names}(Tuple(_normalize_strategy_value(x[k]) for k in names))
end

_parameter_shape(x) = string(typeof(x))
"""
Return a phase's portable identity, parameters, dependency ordering, resource effects, and capabilities; optionally describe only parameter shapes.
"""
function _phase_description(p::ResolvedPhase; shape = false)
    d=p.definition
    return (;
        category = d.category,
        implementation = d.implementation,
        version = d.version,
        parameters = shape ? _parameter_shape(p.choice.parameters) : p.choice.parameters,
        dependencies = d.dependencies,
        before = d.before,
        after = d.after,
        reads = d.reads,
        writes = d.writes,
        invalidates = d.invalidates,
        owns = d.owns,
        requires = d.requires,
        provides = d.provides,
    )
end
"""
Hash a canonical execution-IR description with SHA-256. Shape mode records parameter types rather than values while retaining phase contracts and inputs.
"""
function _ir_key(phases, inputs, capabilities; shape = false)
    return bytes2hex(
        SHA.sha256(
            canonical_value((;
                schema = "strategy-ir/1",
                phases = Tuple(_phase_description(p; shape) for p in phases),
                inputs,
                capabilities,
            )),
        ),
    )
end

"""
Resolve only the roots' closure. Reject suppressed dependencies, cycles, unordered
effects, missing resources/capabilities and multiple owners with actionable phase names.
"""
function resolve_strategy(
    catalog::PhaseCatalog,
    profile::StrategyProfile;
    roots,
    overrides = (),
    inputs = (),
    capabilities = (),
)
    chosen=copy(profile.defaults)
    seen=Set{Symbol}()
    for (role, value) in (
        overrides isa NamedTuple || overrides isa AbstractDict ? pairs(overrides) :
        overrides
    )
        role=Symbol(role)
        role in seen && throw(ArgumentError("duplicate override $role"))
        push!(seen, role)
        any(k->first(k)==role, keys(catalog.definitions)) ||
            throw(ArgumentError("unknown category $role"))
        if value isa SuppressPhase
            delete!(chosen, role)
        elseif value isa PhaseChoice
            chosen[role]=value
        else
            throw(ArgumentError("override $role needs PhaseChoice or SuppressPhase"))
        end
    end
    active=Dict{Symbol,ResolvedPhase}()
    visiting=Symbol[]
    function visit(role)
        role in visiting &&
            throw(ArgumentError("dependency cycle: $(join((visiting...,role), " -> "))"))
        haskey(active, role) && return nothing
        haskey(chosen, role) || throw(
            ArgumentError(
                "missing or suppressed phase $role required by $(join(visiting," -> "))",
            ),
        )
        c=chosen[role]
        key=(role, c.implementation, c.version)
        haskey(catalog.definitions, key) ||
            throw(ArgumentError("unregistered implementation $key"))
        d=catalog.definitions[key]
        push!(visiting, role)
        foreach(visit, d.dependencies)
        pop!(visiting)
        return active[role]=ResolvedPhase(d, c)
    end
    foreach(visit, Symbol.(collect(roots)))
    isempty(active) && throw(ArgumentError("no active phases"))
    roles=sort!(collect(keys(active)); by = string)
    edges=Dict(r=>Set{Symbol}() for r in roles)
    for r in roles
        d=active[r].definition
        for prior in (d.dependencies..., d.after...)
            haskey(active, prior) && push!(edges[prior], r)
        end
        for later in d.before
            haskey(active, later) && push!(edges[r], later)
        end
    end
    order=Symbol[]
    pending=Set(roles)
    while !isempty(pending)
        ready=filter(
            r->all(p->!(r in edges[p]), pending),
            sort!(collect(pending); by = string),
        )
        isempty(ready) && throw(
            ArgumentError(
                "phase ordering cycle among $(sort!(collect(pending);by=string))",
            ),
        )
        append!(order, ready)
        setdiff!(pending, ready)
    end
    # Reuse the DAG closure for every effect pair instead of allocating a DFS
    # traversal per pair. The order above is already proven acyclic.
    reachable=Dict(r=>copy(edges[r]) for r in roles)
    for r in reverse(order)
        for successor in edges[r]
            union!(reachable[r], reachable[successor])
        end
    end
    mutations=Dict(
        r=>Set((active[r].definition.writes..., active[r].definition.invalidates...)) for
        r in roles
    )
    readsets=Dict(r=>Set(active[r].definition.reads) for r in roles)
    accesses=Dict(r=>union(mutations[r], readsets[r]) for r in roles)
    owners=Dict{Symbol,Symbol}()
    for (i, a) in pairs(roles)
        da=active[a].definition
        for owned in da.owns
            haskey(owners, owned) &&
                throw(ArgumentError("resource $owned owned by $(owners[owned]) and $a"))
            owners[owned]=a
        end
        for b in roles[(i+1):end]
            conflict=!isdisjoint(mutations[a], accesses[b]) ||
                     !isdisjoint(mutations[b], readsets[a])
            conflict &&
                !(b in reachable[a]) &&
                !(a in reachable[b]) &&
                throw(
                    ArgumentError(
                        "unordered resource effects between $a and $b; declare before/after",
                    ),
                )
        end
    end
    available=Set{Symbol}(inputs)
    caps=Set{Symbol}(capabilities)
    phases=ResolvedPhase[active[r] for r in order]
    for p in phases
        d=p.definition
        issubset(Set(d.reads), available) || throw(
            ArgumentError(
                "missing/invalid resources for $(d.category): $(setdiff(Set(d.reads),available))",
            ),
        )
        issubset(Set(d.requires), caps) || throw(
            ArgumentError(
                "missing capabilities for $(d.category): $(setdiff(Set(d.requires),caps))",
            ),
        )
        setdiff!(available, d.invalidates)
        union!(available, d.writes)
        union!(caps, d.provides)
    end
    ins=Tuple(sort!(unique!(Symbol[inputs...]); by = string))
    cs=Tuple(sort!(unique!(Symbol[capabilities...]); by = string))
    return ExecutionIR(
        phases,
        ins,
        cs,
        _ir_key(phases, ins, cs),
        _ir_key(phases, ins, cs; shape = true),
    )
end

"Portable immutable snapshot: re-resolve against exact implementation versions on restore."
function strategy_snapshot(ir::ExecutionIR)
    return (;
        schema = "strategy-ir/1",
        key = ir.semantic_key,
        inputs = ir.inputs,
        capabilities = ir.capabilities,
        phases = Tuple(_phase_description(p) for p in ir.phases),
    )
end
"Explain active bindings and explicit suppression without adding work to execution."
function explain_strategy(
    catalog::PhaseCatalog,
    profile::StrategyProfile;
    roots,
    overrides = (),
    kwargs...,
)
    ir=resolve_strategy(catalog, profile; roots, overrides, kwargs...)
    edits=Dict(
        overrides isa NamedTuple || overrides isa AbstractDict ? pairs(overrides) :
        overrides,
    )
    active=Set(p.definition.category for p in ir.phases)
    categories=sort!(
        unique!(Symbol[first(k) for k in keys(catalog.definitions)]);
        by = string,
    )
    return (;
        plan = strategy_snapshot(ir),
        profile = (; name = profile.id, version = profile.version),
        exclusions = Tuple(
            (;
                category = c,
                reason = get(edits, c, nothing) isa SuppressPhase ? :explicitly_suppressed :
                         :outside_active_closure,
            ) for c in categories if !(c in active)
        ),
    )
end
export explain_strategy
"""
Re-resolve a strategy snapshot against exact implementation versions and verify its semantic fingerprint; reject unsupported schemas or changed dependencies/effects.
"""
function restore_strategy(catalog::PhaseCatalog, snapshot)
    snapshot.schema=="strategy-ir/1" || throw(ArgumentError("unsupported strategy schema"))
    defaults=Dict(
        p.category=>PhaseChoice(p.implementation, p.version; p.parameters...) for
        p in snapshot.phases
    )
    ir=resolve_strategy(
        catalog,
        StrategyProfile(:restored, "1", defaults);
        roots = Tuple(p.category for p in snapshot.phases),
        inputs = snapshot.inputs,
        capabilities = snapshot.capabilities,
    )
    ir.semantic_key==snapshot.key ||
        throw(ArgumentError("strategy dependencies/effects changed since snapshot"))
    return ir
end

"""
Concrete tuple of prepared phase callables executed in order by the generated realization.
"""
struct PhaseSegment{P<:Tuple}
    phases::P
end
"""
Tuple of concrete PhaseSegment values executed sequentially without traversing the cold catalog or execution IR.
"""
struct SpecializedKernel{S<:Tuple}
    segments::S
end
"""
Dynamic vector of prepared phase callables used when reference execution is requested or specialization admission is unavailable.
"""
struct ReferenceKernel
    phases::Vector{Any}
end
"Ordinary Julia realization with concrete active phases; no generated functions."
struct TypedKernel{P<:Tuple}
    phases::P
end
# Keep each call concrete even when several kernel layouts share a process.
# A captured foreach closure can box the frame on every solver iteration.
@inline _run_typed_phases!(::Tuple{}, context) = nothing
@inline function _run_typed_phases!(phases::Tuple, context)
    first(phases)(context)
    _run_typed_phases!(Base.tail(phases), context)
end
@inline execute!(k::TypedKernel, context) = _run_typed_phases!(k.phases, context)
"Execute without the cold plan; a phase mutates its explicit context and returns nothing."
function execute!(k::ReferenceKernel, context)
    for phase in k.phases
        phase(context)
    end
    return nothing
end
@inline @generated function execute!(k::PhaseSegment{P}, context) where {P}
    Expr(
        :block,
        [:(getfield(k.phases, $i)(context)) for i = 1:fieldcount(P)]...,
        :(nothing),
    )
end
@inline @generated function execute!(k::SpecializedKernel{S}, context) where {S}
    Expr(
        :block,
        [:(execute!(getfield(k.segments, $i), context)) for i = 1:fieldcount(S)]...,
        :(nothing),
    )
end

"Process-local admission identity; type equality remains exact, without Set{Any}."
struct VariantIdentity
    shape::String
    execution_type::Type
    phase_type::Type
    mode::Symbol
end
Base.isequal(left::VariantIdentity, right::VariantIdentity) =
    left.shape==right.shape &&
    left.execution_type===right.execution_type &&
    left.phase_type===right.phase_type &&
    left.mode===right.mode
Base.:(==)(left::VariantIdentity, right::VariantIdentity) = isequal(left, right)
Base.hash(value::VariantIdentity, seed::UInt) = hash(
    value.shape,
    hash(
        objectid(value.execution_type),
        hash(objectid(value.phase_type), hash(value.mode, seed)),
    ),
)

"Single-coordinator budget. Never reset in a live worker to claim native code was freed."
mutable struct GenerationBudget
    max_variants::Int
    max_phases::Int
    segment_size::Int
    variants::Set{VariantIdentity}
    recycle_requested::Bool
    identity::String
    owner::Int
    lock::ReentrantLock
    admitted_shapes::Set{String}
    preparations::Int
    fallbacks::Int
    factory_ns::UInt64
end
function GenerationBudget(; max_variants = 64, max_phases = 128, segment_size = 16)
    max_variants>=0 && max_phases>0 && 1<=segment_size<=32 ||
        throw(ArgumentError("invalid generation limits"))
    return GenerationBudget(
        max_variants,
        max_phases,
        segment_size,
        Set{VariantIdentity}(),
        false,
        string(getpid(), '-', time_ns()),
        getpid(),
        ReentrantLock(),
        Set{String}(),
        0,
        0,
        0,
    )
end
const _preparation_services = Dict{String,GenerationBudget}()
const _preparation_services_lock = ReentrantLock()
const _default_preparation_service=Ref{Union{Nothing,GenerationBudget}}(nothing)
"""
Return the process-local default GenerationBudget service, creating a new one when absent or inherited from another process.
"""
function default_preparation_service()
    lock(_preparation_services_lock) do
        b=_default_preparation_service[]
        if b===nothing || b.owner!=getpid()
            b=GenerationBudget()
            _default_preparation_service[]=b
        end
        return preparation_service(b)
    end
end
"Copies share admission within a process. Deserialized budgets bind to a fresh local service."
function preparation_service(b::GenerationBudget)
    lock(_preparation_services_lock) do
        haskey(_preparation_services, b.identity) &&
            return _preparation_services[b.identity]
        local_budget =
            b.owner==getpid() ? b :
            GenerationBudget(;
                max_variants = b.max_variants,
                max_phases = b.max_phases,
                segment_size = b.segment_size,
            )
        local_budget.identity=b.identity
        # Admission history lives until process exit, just like compiled methods.
        # GC of a builder must not silently reset a previously spent quota.
        _preparation_services[b.identity]=local_budget
        return local_budget
    end
end
"""
Make a GenerationBudget copy share the process-local admission service, recording that same service in the deepcopy memo.
"""
function Base.deepcopy_internal(b::GenerationBudget, stackdict::IdDict)
    result=preparation_service(b)
    stackdict[b]=result
    return result
end
"""
Return a locked snapshot of the process-local service's variants, preparations, fallbacks, factory nanoseconds, and recycle request.
"""
function preparation_statistics(b::GenerationBudget)
    b=preparation_service(b)
    lock(b.lock) do
        return (;
            process = b.owner,
            service = b.identity,
            variants = length(b.variants),
            preparations = b.preparations,
            fallbacks = b.fallbacks,
            factory_ns = b.factory_ns,
            recycle_requested = b.recycle_requested,
        )
    end
end
"""
Prepared execution kernel with semantic/shape fingerprints, selected realization mode, and a reason explaining explicit selection or fallback.
"""
struct PreparedStrategy{K}
    kernel::K
    semantic_key::String
    shape_key::String
    mode::Symbol
    reason::String
end
"Factories own their captures. Clone the entire resulting graph, never phases separately."
clone_kernel(k) = deepcopy(k)
"""
Callable preparation wrapper that binds immutable phase parameters and invokes the registered factory with those parameters and the preparation context.
"""
struct PhaseFactory{F,P}
    factory::F
    parameters::P
end
(f::PhaseFactory)(context) = f.factory(f.parameters, context)
"A cold reusable factory plan. No catalogue traversal or fingerprinting per trajectory."
struct StrategyTemplate{F,S<:NamedTuple}
    factories::F
    semantic_key::String
    shape_key::String
    snapshot::S
end
"""
Validate that resolved IR has not changed and bind its factories/parameters into a reusable cold template. Large plans retain a dynamic factory vector.
"""
function strategy_template(ir::ExecutionIR)
    _ir_key(ir.phases, ir.inputs, ir.capabilities)==ir.semantic_key ||
        throw(ArgumentError("IR mutated after resolution"))
    factories=Any[
        PhaseFactory(p.definition.factory, p.choice.parameters) for p in ir.phases
    ]
    # Avoid creating a giant typed tuple even when the caller requests a reference path.
    bounded=length(factories)<=128 ? Tuple(factories) : factories
    return StrategyTemplate(bounded, ir.semantic_key, ir.shape_key, strategy_snapshot(ir))
end
"""
Create a checked template from resolved execution IR and instantiate it with the supplied context and preparation options.
"""
function prepare_strategy(ir::ExecutionIR, context = nothing; kwargs...)
    return instantiate_strategy(strategy_template(ir), context; kwargs...)
end
"""
Call a reusable template's factories once and return a PreparedStrategy. Apply process-shared phase/variant admission budgets, fall back to reference execution when necessary, and record timing and recycle requests.
"""
function instantiate_strategy(
    template::StrategyTemplate,
    context = nothing;
    budget = GenerationBudget(),
    mode = :generated,
    execution_type = Nothing,
)
    mode in (:generated, :typed, :reference) ||
        throw(ArgumentError("unknown realization $mode"))
    budget=preparation_service(budget)
    lock(budget.lock) do
        budget.preparations+=1
        selected=mode
        reason="explicit $mode realization"
        if selected!=:reference &&
           (length(template.factories)>budget.max_phases || !(template.factories isa Tuple))
            selected=:reference
            reason="active phase limit exceeded"
        elseif selected!=:reference &&
               !(template.shape_key in budget.admitted_shapes) &&
               length(budget.variants)>=budget.max_variants
            selected=:reference
            reason="process admission quota exhausted before factories; recycle at checkpoint"
            budget.recycle_requested=true
        end
        started=time_ns()
        # Reference still needs its components, but avoids constructing a giant typed tuple.
        phases=try
            selected==:reference ? _reference_phases(template.factories, context) :
            map(f->f(context), template.factories)
        finally
            budget.factory_ns+=time_ns()-started
        end
        # Preparation-only labels are excluded. Supply the actual hot argument type when relevant.
        signature=VariantIdentity(
            template.shape_key,
            execution_type,
            typeof(phases),
            selected,
        )
        if selected!=:reference &&
           !(signature in budget.variants) &&
           length(budget.variants)>=budget.max_variants
            selected=:reference
            reason="actual phase type quota exhausted; recycle at checkpoint"
            budget.recycle_requested=true
        end
        kernel=if selected==:reference
            budget.fallbacks+=mode==:reference ? 0 : 1
            ReferenceKernel(phases isa Vector{Any} ? phases : Any[phases...])
        else
            push!(budget.variants, signature)
            push!(budget.admitted_shapes, template.shape_key)
            selected==:typed ? TypedKernel(phases) :
            SpecializedKernel(
                Tuple(
                    PhaseSegment(phases[i:min(i+budget.segment_size-1, end)]) for
                    i = 1:budget.segment_size:length(phases)
                ),
            )
        end
        return PreparedStrategy(
            kernel,
            template.semantic_key,
            template.shape_key,
            selected,
            reason,
        )
    end
end

"""
    instantiate_strategy(template, context, Val(:typed); budget, execution_type)

Instantiate a previously prepared tuple of factories with a closed kernel type.
Admission checks and process-local budget accounting remain active. A phase/variant
quota or a dynamic factory representation is an explicit preparation error; this
API never silently switches to a reference kernel or generates native methods.
The two-argument API retains its existing fallback behavior.
"""
function instantiate_strategy(
    template::StrategyTemplate{F},
    context,
    ::Val{:typed};
    budget = GenerationBudget(),
    execution_type = Nothing,
) where {F<:Tuple}
    budget=preparation_service(budget)
    return lock(budget.lock) do
        budget.preparations+=1
        length(template.factories)<=budget.max_phases || throw(
            ArgumentError(
                "typed phase quota exceeded; prepare a new explicit execution budget",
            ),
        )
        if !(template.shape_key in budget.admitted_shapes) &&
           length(budget.variants)>=budget.max_variants
            budget.recycle_requested=true
            throw(
                ArgumentError(
                    "typed variant quota exhausted before factories; reprepare at a checkpoint",
                ),
            )
        end
        started=time_ns()
        phases=try
            map(factory->factory(context), template.factories)
        finally
            budget.factory_ns+=time_ns()-started
        end
        signature=VariantIdentity(
            template.shape_key,
            execution_type,
            typeof(phases),
            :typed,
        )
        if !(signature in budget.variants) && length(budget.variants)>=budget.max_variants
            budget.recycle_requested=true
            throw(
                ArgumentError(
                    "typed phase types exceed the admitted variants; reprepare at a checkpoint",
                ),
            )
        end
        push!(budget.variants, signature)
        push!(budget.admitted_shapes, template.shape_key)
        return PreparedStrategy(
            TypedKernel(phases),
            template.semantic_key,
            template.shape_key,
            :typed,
            "explicit strict typed realization",
        )
    end
end
function instantiate_strategy(::StrategyTemplate, context, ::Val{:typed}; kwargs...)
    throw(
        ArgumentError(
            "strict typed execution requires a prepared tuple of concrete factories",
        ),
    )
end
"""
Instantiate each factory into a dynamic vector of phase callables without specializing on the factory collection or context.
"""
function _reference_phases(factories, context)
    Base.@nospecialize factories context
    return Any[f(context) for f in factories]
end
export strategy_template,
    instantiate_strategy,
    TypedKernel,
    preparation_service,
    preparation_statistics,
    default_preparation_service
