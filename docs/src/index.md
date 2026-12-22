```@meta
CurrentModule = MetaStrategist
```

# MetaStrategist

MetaStrategist helps you select compatible solvers and resources, prepare
strategies and record evidence from runs. You can check a proposed configuration
before installing or running a solver.

## Find a compatible resource

Suppose your problem has discrete variables and your solver requires a CPU.
Describe the problem, the available devices and the solver's requirements.
The solver name and version below identify a hypothetical implementation.

```@example resources
using MetaStrategist

problem = ProblemDescriptor("instance-a"; features = (:discrete, :csp))
devices = ResourceInventory((
    ResourceSpec(:cpu0, :cpu; provides = (:cpu, :threads)),
    ResourceSpec(:gpu0, :gpu; provides = (:gpu,)),
))
catalog = SolverCatalog((
    SolverCapability(:search, v"0.1.0"; requires = (:cpu, :discrete)),
))
choices = eligible_bindings(problem, devices, catalog)
@assert choices == [CandidateBinding(:search, :cpu0)]
choices
```

The problem supplies `:discrete` and only `:cpu0` supplies `:cpu`. If you
require a GPU as well, the catalog has no eligible pairing.

```@example resources
gpu_only = UserGuidance(required = (:gpu,))
@assert isempty(eligible_bindings(problem, devices, catalog, gpu_only))
```

An empty result means the declared requirements cannot be met with this
inventory. It says nothing about whether the problem has a solution.

## API reference

```@index
```

```@autodocs
Modules = [MetaStrategist]
```
