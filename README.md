# Kuroko.jl

[![CI](https://github.com/SimonDanisch/Kuroko.jl/actions/workflows/CI.yml/badge.svg)](https://github.com/SimonDanisch/Kuroko.jl/actions/workflows/CI.yml)
[![Docs](https://img.shields.io/badge/docs-dev-blue.svg)](https://SimonDanisch.github.io/Kuroko.jl/dev/)

Drive real browsers from Julia the way a person does: end-to-end tests of web
apps, walkthrough videos of web apps and Makie figures, and agents that read
and use web pages. Kuroko speaks the Chrome DevTools Protocol to Electron
(shipped, headless where there is no display) or to an installed Chrome,
Brave, Edge or Chromium.

```julia
using Kuroko
launch() do browser
    tab = new_tab(browser; url = "https://example.org")
    snapshot(tab)                      # the page as an outline, with refs
    click(tab["a" => "Learn more"])
    screenshot(tab, "page.png")
end
```

See the [documentation](https://SimonDanisch.github.io/Kuroko.jl/dev/), or
`?Kuroko` in the REPL for the whole API on one page.
