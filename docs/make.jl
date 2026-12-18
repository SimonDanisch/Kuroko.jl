using Documenter, Kuroko, GLMakie

makedocs(;
    sitename = "Kuroko.jl",
    modules = [Kuroko],
    repo = Remotes.GitHub("SimonDanisch", "Kuroko.jl"),
    format = Documenter.HTML(; prettyurls = get(ENV, "CI", "false") == "true", edit_link = "main"),
    pages = ["Home" => "index.md",
             "Testing web apps" => "testing.md",
             "Agents and the open web" => "agents.md",
             "Walkthrough videos" => "walkthroughs.md",
             "Makie figures" => "makie.md",
             "API" => "api.md"],
    checkdocs = :exports,
)

# The videos the examples record live only in the built site: CI pushes it to gh-pages.
deploydocs(; repo = "github.com/SimonDanisch/Kuroko.jl.git", devbranch = "main", push_preview = true)
