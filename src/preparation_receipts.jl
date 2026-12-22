function _source_digest(io, buffer)
    context = SHA.SHA2_256_CTX()
    while !eof(io)
        count = readbytes!(io, buffer)
        SHA.update!(context, buffer, count)
    end
    return bytes2hex(SHA.digest!(context))
end

"""Caller-owned cache for repeated local preparation. Use uncached source_inventory
for an independent audit or on filesystems with unreliable change timestamps."""
mutable struct SourceInventoryCache
    lock::ReentrantLock
    stamps::Vector{Tuple{String,Base.Filesystem.StatStruct}}
    modules::Tuple
    inventory::Tuple
end
SourceInventoryCache() = SourceInventoryCache(ReentrantLock(), [], (), ())

function _unchanged_source((path, previous))
    current = stat(path)
    return current.device == previous.device &&
           current.inode == previous.inode &&
           current.size == previous.size &&
           current.ctime == previous.ctime &&
           current.mtime == previous.mtime &&
           current.mode == previous.mode
end

function source_inventory(modules, cache::SourceInventoryCache)
    key = Tuple(modules)
    lock(cache.lock) do
        if key === cache.modules && all(_unchanged_source, cache.stamps)
            return cache.inventory
        end
        stamps = similar(cache.stamps, 0)
        inventory = _source_inventory(key, stamps)
        cache.stamps = stamps
        cache.modules = key
        cache.inventory = inventory
        return inventory
    end
end

"Cold source inventory. Paths are package-relative; this is evidence, not a native cache key."
source_inventory(modules) = _source_inventory(modules, nothing)
function _source_inventory(modules, stamps)
    buffer = Vector{UInt8}(undef, 4096)
    Tuple(
        map(unique(collect(modules))) do m
            root=pkgdir(m)
            if root===nothing
                return (;
                    module_name = string(m),
                    version = nothing,
                    status = :unknown,
                    files = (),
                )
            end
            files=Pair{String,String}[]
            for part in ("src", "ext")
                base = joinpath(root, part)
                isnothing(stamps) || push!(stamps, (base, stat(base)))
                isdir(base) || continue
                for (dir, dirs, names) in walkdir(base)
                    if !isnothing(stamps)
                        for sub in dirs
                            child = joinpath(dir, sub)
                            push!(stamps, (child, stat(child)))
                        end
                    end
                    for name in names
                        endswith(name, ".jl") || continue
                        path=joinpath(dir, name)
                        isnothing(stamps) || push!(stamps, (path, stat(path)))
                        digest = open(io -> _source_digest(io, buffer), path)
                        push!(files, replace(relpath(path, root), '\\'=>'/') => digest)
                    end
                end
            end
            sort!(files; by = first)
            return (;
                module_name = string(m),
                version = string(pkgversion(m)),
                status = :source_inventory,
                files = Tuple((; path = first(p), sha256 = last(p)) for p in files),
            )
        end,
    )
end

"Immutable cold receipt: bound configuration is distinct from observed adaptive events."
struct PreparationReceipt{C<:NamedTuple,E<:NamedTuple,P<:Tuple,R<:NamedTuple}
    schema::String
    unit::String
    component::C
    execution::E
    model_revision::UInt64
    provenance::P
    resources::R
    identity::String
end
"""
Build an immutable preparation receipt and SHA-256 identity from canonical configuration, model revision, provenance, and resource values.
"""
function preparation_receipt(;
    unit,
    component,
    execution,
    model_revision,
    provenance = (),
    resources = (;),
    codec::Union{Val{:dynamic},Val{:prepared}} = Val(:dynamic),
)
    description=(;
        schema = "preparation-receipt/1",
        unit = string(unit),
        component,
        execution,
        model_revision,
        provenance = Tuple(provenance),
        resources,
    )
    identity=bytes2hex(SHA.sha256(canonical_value(description, codec)))
    return PreparationReceipt(
        description.schema,
        string(unit),
        component,
        execution,
        UInt64(model_revision),
        Tuple(provenance),
        resources,
        identity,
    )
end
"""
Return the immutable named-tuple representation of a PreparationReceipt, including its recorded identity.
"""
function receipt_snapshot(r::PreparationReceipt)
    return (;
        schema = r.schema,
        unit = r.unit,
        component = r.component,
        execution = r.execution,
        model_revision = r.model_revision,
        provenance = r.provenance,
        resources = r.resources,
        identity = r.identity,
    )
end
export PreparationReceipt,
    preparation_receipt, receipt_snapshot, source_inventory, SourceInventoryCache

"Archive a receipt without overwriting history; exact scalars use the strategy codec."
function write_preparation_receipt(path::AbstractString, r::PreparationReceipt)
    target=abspath(path)
    length(target)<=240 || throw(ArgumentError("use a shorter receipt root"))
    ispath(target) && throw(ArgumentError("receipt already exists"))
    mkpath(dirname(target))
    tmp, io=mktemp(dirname(target))
    try
        length(tmp)<=240 || throw(ArgumentError("use a shorter temporary root"))
        snapshot=receipt_snapshot(r)
        TOML.print(
            io,
            Dict(
                "schema"=>"preparation-receipt/1",
                "receipt"=>_encode_strategy_value(snapshot),
            );
            sorted = true,
        )
        close(io)
        canonical_value(read_preparation_receipt(tmp))==canonical_value(snapshot) ||
            error("receipt integrity check failed")
        mv(tmp, target; force = false)
    finally
        isopen(io) && close(io)
        isfile(tmp) && rm(tmp)
    end
    return target
end
"""
Read a versioned TOML receipt, decode exact portable values, and recompute its identity; reject schema or integrity mismatches.
"""
function read_preparation_receipt(path::AbstractString)
    record=TOML.parsefile(path)
    record["schema"]=="preparation-receipt/1" ||
        throw(ArgumentError("unknown receipt schema"))
    r=_decode_strategy_value(record["receipt"])
    expected=preparation_receipt(;
        unit = r.unit,
        component = r.component,
        execution = r.execution,
        model_revision = r.model_revision,
        provenance = r.provenance,
        resources = r.resources,
    )
    r.schema==expected.schema && r.identity==expected.identity ||
        throw(ArgumentError("receipt integrity mismatch"))
    return r
end
export write_preparation_receipt, read_preparation_receipt
