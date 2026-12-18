# A tab: one tab or window, attached over the browser's connection with its
# own CDP session. The `Page` domain is on, for load events; the `Runtime`
# domain only to record the console (pages can notice it being on, and
# evaluating scripts does not need it).

"""
    Tab

One tab (or Electron window) of a [`Browser`](@ref), from [`new_tab`](@ref) or
[`attach`](@ref). It remembers where the mouse is, so moves start from there.
"""
mutable struct Tab
    browser::Browser
    target_id::String
    session::String
    window::Union{Nothing,Int}       # Electron's BrowserWindow id
    mouse::Tuple{Float64,Float64}
    buttons::Int                     # pressed mouse buttons, as CDP's bitmask
    modifiers::Int                   # held modifier keys, as CDP's bitmask
    rng::Random.Xoshiro              # human-like motion and timing
    console::ConsoleLog              # what its pages logged
    overlay::Union{Nothing,String}   # the drawn cursor's script, once installed
    world::Int                       # Kuroko's isolated world in the page (0: none yet)
end

Base.show(io::IO, p::Tab) = print(io, "Tab(", p.target_id[1:min(end, 8)], ")")

cdp(p::Tab, method::AbstractString, params = nothing; timeout::Real = 30.0) =
    cdp(p.browser.connection, method, params; session = p.session, timeout)
listen(f::Function, p::Tab, method::AbstractString) = listen(f, p.browser.connection, method; session = p.session)
EventWaiter(p::Tab, method::AbstractString; match = params -> true) =
    EventWaiter(p.browser.connection, method; session = p.session, match)

"""
    targets(browser; type = "page") -> Vector

What the browser has open, as CDP `TargetInfo`s (`targetId`, `url`, `title`).
"""
targets(b::Browser; type = "page") =
    [t for t in cdp(b, "Target.getTargets")["targetInfos"] if type === nothing || t["type"] == type]

"""
    attach(browser, target_id; console, dialogs = :dismiss, seed = rand(UInt)) -> Tab

Drive a tab that is already open (see [`targets`](@ref)). `console` records
what its pages log ([`console_messages`](@ref)); `dialogs` answers their
`alert`, `confirm` and `prompt` (`:accept` or `:dismiss`), which would
otherwise wait for a person.

A page can tell that its console is being recorded (the browser reads what it
logs). So `console` is on by default in Electron, which is for testing your
own apps, and off in an installed browser, which is for the open web.
"""
function attach(b::Browser, target_id::AbstractString; window = nothing, seed = rand(UInt),
                console::Bool = records_console(b.kind), dialogs::Symbol = :dismiss)
    check_dialogs(b.kind, dialogs)
    session = cdp(b, "Target.attachToTarget", (; targetId = target_id, flatten = true))["sessionId"]
    t = Tab(b, String(target_id), String(session), window, (0.0, 0.0), 0, 0, Random.Xoshiro(seed),
            ConsoleLog(console), nothing, 0)
    answer_dialogs!(t, dialogs)
    b.user_agent === nothing || restore_user_agent(t)
    cdp(t, "Page.enable")
    console && record_console!(t)
    return t
end

# Whether a new tab records its console by default: where the pages are your
# own, not where they could hold it against the browser.
records_console(::Electron) = true
records_console(::Union{Nothing,Chromium}) = false

# The user agent the browser gives its tabs: its own, or the one of
# `b.user_agent` (a headless browser's name with a window).
restore_user_agent(t::Tab) =
    cdp(t, "Emulation.setUserAgentOverride", something(t.browser.user_agent, (; userAgent = "")))

"""
    new_tab(browser; url = "about:blank", viewport = nothing, console,
            dialogs = :dismiss, seed = rand(UInt)) -> Tab
    new_tab(f, browser; kwargs...)

Open a new tab (a new window in Electron) and load `url`. `viewport = (w, h)`
emulates that size. `seed` makes the human-like motion repeat exactly. For
`console` and `dialogs` see [`attach`](@ref). With `f`, the tab is closed when
`f(tab)` returns.
"""
function new_tab(f::Function, b::Browser; kwargs...)
    p = new_tab(b; kwargs...)
    try
        return f(p)
    finally
        close(p)
    end
end

function new_tab(b::Browser; url::AbstractString = "about:blank", viewport = nothing,
                 seed = rand(UInt), console::Bool = records_console(b.kind), dialogs::Symbol = :dismiss, kwargs...)
    check_dialogs(b.kind, dialogs)    # before a window opens that nobody would close
    target, window = open_tab(b.kind, b; kwargs...)
    t = attach(b, target; window, seed, console, dialogs)
    try
        viewport === nothing || set_viewport(t, viewport...)
        url == "about:blank" || goto(t, url)
    catch
        close(t)    # the caller never gets the tab to close
        rethrow()
    end
    return t
end

# A new blank tab: its target id and Electron's window id.
open_tab(::Union{Nothing,Chromium}, b::Browser) =
    (cdp(b, "Target.createTarget", (; url = "about:blank"))["targetId"], nothing)

"""
    close(tab)

Close the tab (the window in Electron).
"""
function Base.close(p::Tab; timeout::Real = 10.0)
    # The browser answers before the target is gone; the detach is the end.
    detached = EventWaiter(p.browser, "Target.detachedFromTarget"; match = e -> e["sessionId"] == p.session)
    try
        close_tab(p.browser.kind, p)
        wait(detached; timeout)
    catch e
        e isa WaitTimeout || rethrow()
        listed = any(t -> t["targetId"] == p.target_id, targets(p.browser; type = nothing))
        error("$p was closed, but the browser did not detach from it within $timeout s; ",
              "its target is ", listed ? "still open" : "gone")
    finally
        close(detached)
    end
    return nothing
end
close_tab(::Union{Nothing,Chromium}, p::Tab) = cdp(p.browser, "Target.closeTarget", (; targetId = p.target_id))

"The navigation to `url` failed: `reason` is the browser's, e.g. `net::ERR_NAME_NOT_RESOLVED`."
struct NavigationError <: Exception
    url::String
    reason::String
end
Base.showerror(io::IO, e::NavigationError) = print(io, "NavigationError: ", e.url, ": ", e.reason)

"""
    goto(tab, url; wait = :load, timeout = 30)

Load `url` and wait for its `load` event (`wait = :domcontentloaded` for the
DOM only, `:none` to not wait). A jump within the page (`#anchor`) has no load
to wait for.
"""
function goto(p::Tab, url::AbstractString; wait::Symbol = :load, timeout::Real = 30.0)
    waiter = wait === :none ? nothing : EventWaiter(p, load_event(wait))
    try
        r = cdp(p, "Page.navigate", (; url); timeout)
        haskey(r, "errorText") && throw(NavigationError(String(url), String(r["errorText"])))
        # Without a loader nothing loads: the same document, another anchor.
        waiter === nothing || !haskey(r, "loaderId") || Base.wait(waiter; timeout)
    finally
        waiter === nothing || close(waiter)
    end
    return p
end

"""
    reload(tab; wait = :load, timeout = 30)

Load the page again, and wait as [`goto`](@ref) does.
"""
function reload(t::Tab; wait::Symbol = :load, timeout::Real = 30.0)
    waiter = EventWaiter(t, load_event(wait))
    try
        cdp(t, "Page.reload"; timeout)
        Base.wait(waiter; timeout)
    finally
        close(waiter)
    end
    return t
end

load_event(wait::Symbol) =
    wait === :load ? "Page.loadEventFired" : wait === :domcontentloaded ? "Page.domContentEventFired" :
    throw(ArgumentError("wait must be :load or :domcontentloaded"))

"A script threw: `message` is its error, with the stack when there is one."
struct JSError <: Exception
    message::String
end
Base.showerror(io::IO, e::JSError) = print(io, "JSError: ", e.message)

function js_error(details)
    ex = get(details, "exception", nothing)
    ex === nothing || return JSError(String(get(ex, "description", get(details, "text", ""))))
    return JSError(String(get(details, "text", "")))
end

# A page can watch what runs in its own JavaScript world: it can wrap the DOM
# functions a script calls and look at who called them. Kuroko's own work in
# the page (finding elements, aiming, checking visibility) runs in an isolated
# world instead, which shares the DOM but none of the page's JavaScript. A
# navigation takes the world along with the document; it is made again then.

# Run `f(context)`: in the page's world (`context === nothing`), or in Kuroko's.
function in_world(f::Function, t::Tab, isolated::Bool)
    isolated || return f(nothing)
    t.world == 0 && (t.world = new_world(t))
    try
        return f(t.world)
    catch e
        e isa CDPError && occursin("Cannot find context with specified id", e.message) || rethrow()
        t.world = new_world(t)
        return f(t.world)
    end
end

function new_world(t::Tab)
    frame = cdp(t, "Page.getFrameTree")["frameTree"]["frame"]["id"]
    return Int(cdp(t, "Page.createIsolatedWorld", (; frameId = frame, worldName = "kuroko"))["executionContextId"])
end

"""
    evaluate(tab, js; isolated = false, await = true, gesture = false, timeout = 30) -> value

Run the JavaScript expression `js` in the page and return its value as JSON
gives it (`nothing` for `undefined`). A promise is awaited. `gesture = true`
runs it as if the user had just clicked, for APIs that require that. A thrown
error comes back as a [`JSError`](@ref).

The page's own scripts could notice `js` running (they can wrap the DOM
functions it calls). `isolated = true` runs it where they can't: it sees the
same DOM, but none of the page's JavaScript variables. Kuroko's element
functions run that way.
"""
function evaluate(p::Tab, js::AbstractString; isolated::Bool = false, await::Bool = true,
                  gesture::Bool = false, timeout::Real = 30.0)
    params = Dict{String,Any}("expression" => js, "returnByValue" => true, "awaitPromise" => await,
                              "userGesture" => gesture)
    r = in_world(p, isolated) do context
        context === nothing || (params["contextId"] = context)
        cdp(p, "Runtime.evaluate", params; timeout)
    end
    haskey(r, "exceptionDetails") && throw(js_error(r["exceptionDetails"]))
    return get(r["result"], "value", nothing)
end

# A script that waits in the page until `predicate` (an expression) is truthy,
# for at most `ms`. It answers {ok, value} or {ok: false, error}: the last
# error the predicate threw, if it threw.
wait_js(predicate::AbstractString, ms::Integer) = """
new Promise(resolve => {
    const t0 = performance.now(); let last = null;
    const tick = () => {
        let v;
        try { v = ($predicate); last = null; } catch (e) { v = undefined; last = String(e && e.stack || e); }
        if (v) {
            let value = true;
            try { value = JSON.parse(JSON.stringify(v)); } catch (e) {}
            return resolve({ok: true, value: value === undefined ? true : value});
        }
        if (performance.now() - t0 > $ms) return resolve({ok: false, error: last});
        setTimeout(tick, 20);
    };
    tick();
})"""

"""
    wait_for(tab, predicate; timeout = 10, isolated = false, what = predicate) -> value

Wait until the JavaScript expression `predicate` is truthy in the page, and
return its value. The check runs in the page every 20 ms, and starts over in
the new document when the page navigates meanwhile. `what` says in the
[`WaitTimeout`](@ref) what did not happen. For `isolated` see [`evaluate`](@ref).
"""
function wait_for(p::Tab, predicate::AbstractString; timeout::Real = 10.0, isolated::Bool = false,
                  what::AbstractString = repr(predicate))
    deadline = time() + timeout
    while true
        left = deadline - time()
        r = try
            evaluate(p, wait_js(predicate, max(0, round(Int, left * 1000))); isolated, timeout = left + 5)
        catch e
            # A navigation destroyed the document the check ran in.
            e isa CDPError && occursin(r"context|navigat"i, e.message) && time() < deadline || rethrow()
            continue
        end
        r["ok"] && return r["value"]
        err = r["error"]
        throw(WaitTimeout("wait_for($what)" *
                          (err === nothing ? "" : " (it threw: $(first(err, 300)))"), Float64(timeout)))
    end
end

"""
    Screenshot

An image the browser took, encoded (`data`) as `format` ("png", "jpeg" or
"webp"). It displays as the image where Julia shows images (a notebook, an
agent's eval); `write(path, shot)` saves it.
"""
struct Screenshot
    data::Vector{UInt8}
    format::String
end

Base.show(io::IO, s::Screenshot) = print(io, "Screenshot(", s.format, ", ", length(s.data), " bytes)")
Base.write(io::IO, s::Screenshot) = write(io, s.data)
Base.show(io::IO, ::MIME"image/png", s::Screenshot) = write(io, s.data)
Base.show(io::IO, ::MIME"image/jpeg", s::Screenshot) = write(io, s.data)
Base.showable(::MIME"image/png", s::Screenshot) = s.format == "png"
Base.showable(::MIME"image/jpeg", s::Screenshot) = s.format == "jpeg"

"""
    screenshot(tab; format = "png", quality = nothing, full_page = false) -> Screenshot
    screenshot(tab, path; kwargs...) -> path

The page as an image: what the viewport shows, or the whole page with
`full_page = true`. With `path`, written there, the format from its extension.
"""
function screenshot(p::Tab; format::AbstractString = "png", quality = nothing, full_page::Bool = false,
                    clip = nothing)
    params = Dict{String,Any}("format" => format)
    quality === nothing || (params["quality"] = quality)
    if full_page
        size = cdp(p, "Page.getLayoutMetrics")["cssContentSize"]
        clip = Dict("x" => 0, "y" => 0, "width" => size["width"], "height" => size["height"], "scale" => 1)
    end
    if clip !== nothing
        params["clip"] = clip
        params["captureBeyondViewport"] = true
    end
    return Screenshot(base64decode(cdp(p, "Page.captureScreenshot", params)["data"]), String(format))
end

screenshot(p::Tab, path::AbstractString; kwargs...) = write_image(path, (; format) -> screenshot(p; format, kwargs...))

# Write the image `shoot(; format)` takes to `path`, in the format its
# extension names.
function write_image(path::AbstractString, shoot)
    ext = lowercase(lstrip(splitext(path)[2], '.'))
    format = ext in ("jpg", "jpeg") ? "jpeg" : ext == "webp" ? "webp" : ext == "png" ? "png" :
             throw(ArgumentError("can't tell the image format from $(repr(path)): use .png, .jpg or .webp"))
    write(path, shoot(; format))
    return path
end

"""
    add_init_script(tab, js) -> String

Run the JavaScript `js` in every page the tab loads from now on, before the
page's own scripts. Returns an id for [`remove_init_script`](@ref).
"""
add_init_script(t::Tab, js::AbstractString) =
    String(cdp(t, "Page.addScriptToEvaluateOnNewDocument", (; source = js))["identifier"])

"Stop running the script that [`add_init_script`](@ref) returned `id` for, in pages loaded from now on."
remove_init_script(t::Tab, id::AbstractString) =
    (cdp(t, "Page.removeScriptToEvaluateOnNewDocument", (; identifier = id)); nothing)

"""
    set_viewport(tab, width, height; scale = 1, mobile = false)

Emulate a viewport of `width × height` CSS pixels at `scale` device pixels each.
"""
set_viewport(p::Tab, width::Integer, height::Integer; scale::Real = 1, mobile::Bool = false) =
    (cdp(p, "Emulation.setDeviceMetricsOverride",
         (; width, height, deviceScaleFactor = scale, mobile)); p)
