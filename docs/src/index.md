# Kuroko.jl

Kuroko drives real browsers from Julia the way a person does. It is for
end-to-end tests of web apps, for walkthrough videos of web apps and Makie
figures, and for agents that read and use web pages.

It speaks the Chrome DevTools Protocol, in Julia, to Electron (shipped as a
JLL, so it works on any machine, headless where there is no display) or to an
installed Chrome, Brave, Edge or Chromium. Clicks and keys are the browser's
own trusted input: the pointer travels along a curve, hovers, presses and
releases, and text is typed key by key.

## Installation

```julia
using Pkg
Pkg.add(url = "https://github.com/SimonDanisch/Kuroko.jl")
```

## A first session

```@example first
using Kuroko
demo = "file://" * pkgdir(Kuroko, "docs", "src", "assets", "demo.html")

browser = launch()
tab = new_tab(browser; url = demo, viewport = (600, 520))
fill!(tab["#name"], "Ada")
select_option(tab["#topic"], "Web apps")
click(tab["button" => "Sign up"])
inner_text(tab["#result"])
```

A screenshot shows itself wherever Julia shows images:

```@example first
screenshot(tab)
```

```@example first
close(browser)
nothing # hide
```

## Which browser

| | `launch()` (Electron) | `launch(Chromium())` |
|:--|:--|:--|
| Comes with | Kuroko (Electron_jll) | the machine: Chrome, Brave, Edge, Chromium |
| Good for | testing your own apps, CI, videos | the open web, sites that check for bots, logins |
| Console | recorded by default | off by default, since pages can notice it |
| Profiles | fresh, or named | fresh, or named; logins stay in a named one |

`chromium_browsers()` lists the installed browsers it found; `Chromium()` takes
the first.

## Where next

- [Testing web apps](@ref): locators, waiting, the console, phones, passkeys.
- [Agents and the open web](@ref): snapshots with refs, screenshots, sites that
  check for bots, profiles a person logs in to.
- [Walkthrough videos](@ref) and [Makie figures](@ref): step lists recorded to
  video with a drawn pointer, keys and captions.

In the REPL, `?Kuroko` prints a one-page summary of the whole API.
