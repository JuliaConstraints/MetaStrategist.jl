using Test
using TestItemRunner
using TestItems

@testset "MetaStrategist.jl" begin
    include("Aqua.jl")
    include("TestItemRunner.jl")
    include("specialization.jl")
    include("preparation_services.jl")
    include("representations.jl")
    include("strict_typed.jl")
    include("experiment_grammar.jl")
    include("native_metaheuristics.jl")
end
