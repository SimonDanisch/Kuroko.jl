# Testing web apps

A test opens the app in a browser, acts like a user and checks what the page
shows. Electron is the default: it ships with Kuroko, runs headless on CI and
records the console.

```@example test
using Kuroko, Test
demo = "file://" * pkgdir(Kuroko, "docs", "src", "assets", "demo.html")

launch() do browser
    new_tab(browser; url = demo) do tab
        click(tab["#name"])
        type_text(tab, "Ada")
        select_option(tab["#topic"], "GPU computing")
        click(tab["#weekly"])
        click(tab["button" => "Sign up"])
        wait_for(tab, "document.getElementById('result').textContent !== ''")
        @test inner_text(tab["#result"]) == "Welcome, Ada! GPU computing news is on its way."
        @test evaluate(tab, "document.getElementById('weekly').checked")
        @test isempty(console_messages(tab; level = :warning))
    end
end
```

## Pointing at elements

A `Locator` names an element; it is looked up each time it is used, so it
follows the page as it changes.

```julia
tab["#save"]                    # a CSS selector
tab["button" => "Save"]         # CSS, and the element's text (a String or a Regex)
tab["li"][2]                    # the second match
tab[ref = "e12"]                # an element a snapshot listed (see Agents)
```

Reading: [`inner_text`](@ref), [`inner_texts`](@ref), [`inner_html`](@ref),
[`input_value`](@ref), [`attribute`](@ref), [`isvisible`](@ref),
[`bounding_box`](@ref), `isempty(locator)`, `length(locator)`.

Acting: [`click`](@ref), [`fill!`](@ref) (sets the text at once),
[`type_text`](@ref) (key by key), [`press`](@ref), [`select_option`](@ref),
[`focus`](@ref), [`scroll_into_view`](@ref), [`drag`](@ref) (a real HTML5
drag, so drop targets get their events), [`drop_files`](@ref) (files from disk,
dropped as from a file manager), [`wheel`](@ref). Points work too: `click(tab, (120, 80))`, and
`click(tab, relative_pos(tab["#slider"], (0.8, 0.5)))` clicks at 80% of a slider.

## Waiting

Nothing in Kuroko sleeps for you. Wait for what the test needs:

```julia
wait_for(tab["#result"])                          # until it is visible
wait_for(tab["#spinner"]; state = :hidden)        # :visible, :hidden, :attached, :detached
wait_for(tab, "window.app?.ready === true")       # until the expression is truthy
click_until(tab, tab["#late"], "window.armed")    # a handler the page wires late
```

A timeout throws a [`WaitTimeout`](@ref) that says what did not happen.

## The console, errors and dialogs

```julia
console_messages(tab; level = :error)             # what the page logged, with sources
console_messages(tab; level = :warning, clear = true)
```

Uncaught exceptions arrive as `:error` messages. A JavaScript error in
[`evaluate`](@ref) throws a [`JSError`](@ref) in Julia. `alert`, `confirm` and
`prompt` are answered at once (`new_tab(browser; dialogs = :accept)`), since
nobody is there to click them.

## Phones, touch and passkeys

```julia
emulate(tab, phone())             # size, pixel ratio, mobile viewport, touch
goto(tab, url)                    # pages test for touch when they load
tap(tab, tab["#menu"])
swipe(tab, (300, 600), (300, 200); fling = true)

id = add_authenticator(tab)       # a passkey device that answers WebAuthn at once
passkeys(tab, id)                 # [(site = "example.org", user = "ada")]
```

[`trace`](@ref) records a performance trace while a function runs.

## On CI

Electron runs headless when there is no display, so a test needs nothing
more than `Pkg.test()`. GitHub's Ubuntu runners have Google Chrome installed,
so tests that use `Chromium()` run there too. A Makie backend such as GLMakie
needs a display, which `xvfb-run` provides.
