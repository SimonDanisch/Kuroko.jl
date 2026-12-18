# Agents and the open web

An agent that uses the web needs two things: a compact text view of the page
to decide what to do, and a way to act on what it read. Kuroko gives both with
[`snapshot`](@ref) and refs, and makes the browser look like a person's to the
sites it visits.

## Snapshots and refs

`snapshot(tab)` writes the page as an outline of what a person perceives:
headings, links, buttons, fields with their values and states. Every element
one can act on carries a ref.

```@example agent
using Kuroko
demo = "file://" * pkgdir(Kuroko, "docs", "src", "assets", "demo.html")
browser = launch()
tab = new_tab(browser; url = demo, viewport = (600, 520))
snap = snapshot(tab)
```

`tab[ref = "e12"]` is that element, for every function that takes a locator.
An agent reads the ref off the outline; here a regex stands in for it:

```@example agent
ref_of(start) = match(Regex(start * raw"[^\n]*\[ref=(e\d+)\]"), string(snap))[1]
click(tab[ref = ref_of("textbox \"Name\"")]); type_text(tab, "Grace")
select_option(tab[ref = ref_of("combobox \"Topic\"")], "Web apps")
click(tab[ref = ref_of("button \"Sign up\"")])
snapshot(tab)
```

A ref stays valid while its element is in the page. After a navigation or a
re-render it is gone, and using it throws an error that says to take a new
snapshot.

- `snapshot(tab; viewport = true)` lists only what is on screen: a long article
  shrinks from thousands of lines to a screenful. [`wheel`](@ref) scrolls on.
- `snapshot(tab["#sidebar"])` is the outline of one part of the page; for a
  `<select>`, that lists its options.
- [`screenshot`](@ref) is the picture, when layout or images matter:

```@example agent
screenshot(tab)
```

```@example agent
close(browser)
nothing # hide
```

## Out of the page's sight

Kuroko reads the page through the browser's accessibility tree and runs its
own helpers (finding elements, aiming the pointer, waiting) in an isolated
world: the page's scripts can't see those calls, even when they wrap
`querySelector` or `getBoundingClientRect` to watch for them.

`evaluate(tab, js)` runs in the page's own world, since that is where the
page's variables are. `evaluate(tab, js; isolated = true)` runs beside it: the
same DOM, none of the page's globals, invisible to it.

## Sites that check for bots

Use an installed browser for the open web; Electron is easy to tell apart.

```julia
browser = launch(Chromium())                     # headless; Brave, Chrome, Edge or Chromium
tab = new_tab(browser; url = "https://www.amazon.de")
snapshot(tab; viewport = true)
```

What Kuroko changes, so pages see a person's browser:

- trusted input that moves, hovers and types at a person's pace;
- no `navigator.webdriver`;
- headless, the user agent and client hints the same browser has with a
  window (learned from it once per browser version, which costs one extra
  start), in the page and in its workers;
- its own work done in an isolated world, as above;
- the console is not recorded, since turning that on is detectable. Ask for
  it with `new_tab(browser; console = true)` where that does not matter.

Measured with headless Brave in December 2026:

| Detector | Result |
|:--|:--|
| bot.sannysoft.com | every check passes; "transparent pixel" warns |
| bot-detector.rebrowser.net | all green, except `useragent` (Brave says it is Brave, not Google Chrome) and `mainWorldExecution` when code runs in the page's world. `console = true` turns `runtimeEnableLeak` red. |
| CreepJS | 0% headless, 0% stealth, 44% "like headless" (a Brave with a window under Xvfb: 38%) |
| amazon.de | searches work, no captcha |

Known leaks: service workers report the right user agent but no client-hint
brands. Electron shows a 0×0 screen, granted notifications, software WebGL
and "Electron" in its user agent.

## Profiles and handing over to a person

A named profile keeps cookies and logins between runs:

```julia
launch(Chromium(); profile = "shop") do browser
    ...
end
```

Some steps need a person: logging in, a captcha. With `headless = false` the
browser opens a window on the desktop, also from a process outside the
desktop session (a service, an agent's worker). The person logs in there;
later headless runs with the same profile are logged in.

```julia
browser = launch(Chromium(); profile = "shop", headless = false)
```

Profiles live outside any Julia depot: `~/.local/share/kuroko/profiles` on
Linux (in the browser's own folder for a flatpak), `~/Library/Application
Support/Kuroko` on macOS, `%LOCALAPPDATA%\Kuroko` on Windows. A path instead of
a name uses that folder.

## In an agent's Julia session

Kuroko is a plain package: an agent adds it to its project environment and
drives it through its Julia session. `?Kuroko` prints the whole API on one
page, which is the best start for an agent. A loop that works well:

1. `snapshot(tab; viewport = true)` to read,
2. act on a ref: `click`, `type_text`, `press(tab, "Enter")`, `select_option`,
3. `wait_for` what should follow, or take the next snapshot,
4. `screenshot(tab)` when the outline is not enough.
