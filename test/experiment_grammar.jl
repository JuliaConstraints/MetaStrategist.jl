using Test, MetaStrategist

@testset "Conditional search parameters and capability checks" begin
    modes = [:greedy, :restart]
    mode = ParameterSpec(:mode, :categorical, modes)
    empty!(modes)
    budget = ParameterSpec(:budget, :integer, (1, 8); active_if = (; mode = :restart))
    noise = ParameterSpec(
        :noise,
        :real,
        (0.0, 1.0);
        active_if = (; mode = :restart, budget = 8),
    )
    strategy = StrategyDescriptor(
        :search,
        :local_search,
        [mode, budget, noise];
        provides = [:moves],
        requires = [:moves, :cost],
        forbids = [:continuous],
        forbidden = [(; budget = 8, noise = 1.0)],
        provenance = (; source = :local),
    )
    grammar = ExperimentGrammar(1, [strategy]; capabilities = [:cost])
    @test strategy.provenance["source"] == :local
    @test active_parameters(strategy, (; mode = :greedy, budget = 8, noise = 1.0)) ==
          Dict("mode" => :greedy)
    @test isempty(explain_configuration(grammar, :search, (; mode = :restart, budget = 1)))
    full = (; mode = :restart, budget = 8, noise = 0.0)
    @test isempty(explain_configuration(grammar, "search", full))
    @test explain_configuration(grammar, :search, (; full..., noise = 1.0)) ==
          ["forbidden combination 1"]
    @test explain_configuration(grammar, :other, full) ==
          ["strategy absent from this epoch"]
    restricted = ExperimentGrammar(2, [strategy]; capabilities = [:continuous])
    @test explain_configuration(restricted, :search, full) ==
          ["requires capability cost", "forbidden capability continuous"]
    errors = explain_configuration(restricted, :search, (; mode = :restart, budget = 8))
    @test length(errors) == 3
    @test occursin("missing active parameter noise", last(errors))
    for invalid in (
        (; full..., budget = 8.0),
        (; full..., budget = 0),
        (; full..., noise = NaN),
        (; full..., noise = 1.01),
        (; full..., mode = :unknown),
        (; full..., seed = 1),
    )
        @test_throws ArgumentError active_parameters(strategy, invalid)
    end
end

@testset "Malformed strategy catalogs are rejected at construction" begin
    for (kind, domain) in (
        (:unknown, [1]),
        (:categorical, []),
        (:categorical, [:a, :a]),
        (:integer, [1.0, 2.0]),
        (:integer, [2, 1]),
        (:real, [0.0, Inf]),
        (:real, [0, big"1e500"]),
    )
        @test_throws ArgumentError ParameterSpec(:value, kind, domain)
    end
    parent = ParameterSpec(:mode, :categorical, [:greedy])
    child = ParameterSpec(:restarts, :integer, [1, 4]; active_if = (; mode = :restart))
    for params in ([parent, parent], [child, parent], [parent, child])
        @test_throws ArgumentError StrategyDescriptor(:search, :local_search, params)
    end
    @test_throws ArgumentError StrategyDescriptor(
        :search,
        :local_search,
        [parent];
        forbidden = [(; unknown = true)],
    )
    strategy = StrategyDescriptor(:search, :local_search)
    @test_throws ArgumentError ExperimentGrammar(1, StrategyDescriptor[])
    @test_throws ArgumentError ExperimentGrammar(1, [strategy, strategy])
end
