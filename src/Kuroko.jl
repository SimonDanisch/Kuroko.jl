"""
    Kuroko

Drive real browsers from Julia the way a person does: end-to-end tests of web
apps, walkthrough videos, and agents that browse. Kuroko speaks the Chrome
DevTools Protocol to Electron (shipped, headless where there is no display)
or to an installed Chrome, Brave, Edge or Chromium. Its mouse and keyboard
input is the browser's own trusted input, moving and typing like a person.

# Start

    using Kuroko
    browser = launch()                    # Electron, for testing your own apps
    browser = launch(Chromium())          # an installed browser, for the open web
    browser = launch(Chromium(); profile = "shop")   # keeps cookies and logins
    tab = new_tab(browser; url = "https://example.org")
    close(browser)                        # or launch(...) do browser ... end

# Read the page

    snapshot(tab)                    # outline: - button "Save" [ref=e12]
    snapshot(tab; viewport = true)   # only what is on screen, for long pages
    screenshot(tab)                  # an image; shows itself where Julia shows images
    inner_text(tab["h1"]), input_value(tab["#email"]), isvisible(tab["#done"])
    console_messages(tab; level = :error)   # a tab that records its console

# Point at elements

    tab[ref = "e12"]                 # an element a snapshot lists
    tab["#save"]                     # CSS selector
    tab["button" => "Save"]          # CSS and its text (a String or a Regex)
    tab["li"][2]                     # the second match

# Act

    click(tab[ref = "e12"])          # moves there, presses, releases, like a hand
    type_text(tab, "hello"); press(tab, "Enter"); press(tab, "Control+a")
    fill!(tab["#email"], "me@example.org"); select_option(tab["select"], "Two")
    wheel(tab, 600); drag(tab, tab["#a"], tab["#b"]); move_mouse(tab, (200, 300))
    goto(tab, url); reload(tab)
    wait_for(tab["#result"])                       # until it is visible
    wait_for(tab, "document.title.includes('Done')")
    evaluate(tab, "document.title")                # JavaScript, in the page's own world
    evaluate(tab, "..."; isolated = true)          # where the page can't see it run

# Sites that check for bots

Pages see a person's browser: trusted input that moves like a hand, no
`navigator.webdriver`, the user agent of a browser with a window even when
headless, and Kuroko's own work in the page out of the page's sight. Use an
installed browser there: Electron is easy to tell apart. Recording a tab's
console is noticeable, so it is off in installed browsers unless
`new_tab(browser; console = true)`. Where a person has to step in (a login, a
check), `launch(Chromium(); profile = "shop", headless = false)` opens a
window on the desktop; the profile keeps the login for later headless runs.

# More

Phones and touch: [`emulate`](@ref), [`tap`](@ref), [`swipe`](@ref).
Videos with a drawn cursor and captions: [`screencast`](@ref), and step lists
([`Click`](@ref), [`TypeText`](@ref), [`Caption`](@ref), ...) that [`play`](@ref)
on a tab or record a Makie figure. The protocol itself: [`cdp`](@ref),
[`listen`](@ref).
"""
module Kuroko

using Base64: base64decode
import HTTP
import JSON
import Random
import Electron_jll
import FFMPEG_jll

include("cdp.jl")
include("browser.jl")
include("console.jl")
include("tab.jl")
include("dom.jl")
include("snapshot.jl")
include("electron.jl")
include("input.jl")
include("emulation.jl")
include("screencast.jl")
include("interaction.jl")

export launch, Browser, Electron, Chromium, chromium_browsers, has_display
export Tab, new_tab, attach, targets, goto, reload, evaluate, wait_for, Screenshot, screenshot, set_viewport
export add_init_script, remove_init_script
export Locator, snapshot, Snapshot, inner_text, inner_texts, inner_html, input_value, attribute, bounding_box, isvisible
export focus, scroll_into_view, select_option, click_until, relative_pos
export ConsoleMessage, console_messages
export move_mouse, mouse_down, mouse_up, click, drag, drop_files, wheel, key_down, key_up, press, type_text
export Device, phone, tablet, emulate, tap, swipe, add_authenticator, passkeys, remove_authenticator, trace
export show_overlay, hide_overlay, caption, Screencast, screencast, pause, resume
export Interaction, MouseTo, LeftClick, RightClick, MiddleClick, LeftDown, LeftUp, Click, Drag, Scroll
export TypeText, KeyPress, KeyDown, KeyUp, Tap, Swipe, Wait, Caption, Do, Lazy, play
export cdp, listen, EventWaiter, main_eval
export CDPError, WaitTimeout, ConnectionClosed, JSError, NavigationError

end
