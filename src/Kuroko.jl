"""
    Kuroko

Drive real browsers from Julia the way a person would: for end-to-end tests of
web apps, for scripted walkthrough videos, and for agents. Kuroko speaks the
Chrome DevTools Protocol to Electron (shipped, headless without a display) or
to an installed Chrome, Brave, Edge or Chromium, and its mouse and keyboard
input is the browser's own trusted input, moving and typing like a person.

    using Kuroko
    launch() do browser
        page = new_tab(browser; url = "https://example.org")
        click(page, "a")
        wait_for(page, "location.host === 'www.iana.org'")
        screenshot(page, "iana.png")
    end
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
include("electron.jl")
include("input.jl")
include("emulation.jl")
include("screencast.jl")
include("interaction.jl")

export launch, Browser, Electron, Chromium, chromium_browsers, has_display
export Tab, new_tab, attach, targets, goto, reload, evaluate, wait_for, screenshot, set_viewport
export add_init_script, remove_init_script
export Locator, inner_text, inner_texts, inner_html, input_value, attribute, bounding_box, isvisible
export focus, scroll_into_view, select_option, click_until, relative_pos
export ConsoleMessage, console_messages
export move_mouse, mouse_down, mouse_up, click, drag, wheel, key_down, key_up, press, type_text
export Device, phone, tablet, emulate, tap, swipe, add_authenticator, passkeys, remove_authenticator, trace
export show_overlay, hide_overlay, caption, Screencast, screencast, pause, resume
export Interaction, MouseTo, LeftClick, RightClick, MiddleClick, LeftDown, LeftUp, Click, Drag, Scroll
export TypeText, KeyPress, KeyDown, KeyUp, Tap, Swipe, Wait, Caption, Do, Lazy, play
export cdp, listen, EventWaiter, main_eval
export CDPError, WaitTimeout, ConnectionClosed, JSError, NavigationError

end
