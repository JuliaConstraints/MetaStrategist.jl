using MetaStrategist
using Documenter

DocMeta.setdocmeta!(MetaStrategist, :DocTestSetup, :(using MetaStrategist); recursive=true)

makedocs(;
    root=@__DIR__,
    modules=[MetaStrategist],
    authors="Khalil CHRIT",
    repo="https://github.com/JuliaConstraints/MetaStrategist.jl/blob/{commit}{path}#{line}",
    sitename="MetaStrategist.jl",
    format=Documenter.HTML(;
        edit_link="main",
        repolink="https://github.com/JuliaConstraints/MetaStrategist.jl",
        prettyurls=get(ENV, "CI", "false") == "true",
        canonical="https://JuliaConstraints.github.io/MetaStrategist.jl",
        assets=String[],
    ),
    pages=[
        "Home" => "index.md",
        "Strategies" => "strategies.md",
    ],
)

deploydocs(;
    repo="github.com/JuliaConstraints/MetaStrategist.jl",
    devbranch="main",
)
