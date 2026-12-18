# Electron as a browser. Kuroko starts Electron_jll's binary on an empty app
# (electron/main.js) with two debugging ports: the Node inspector of the main
# process, through which it opens windows, and the browser's CDP port, through
# which it drives the pages like any Chromium's. Its output goes to the log.

const ELECTRON_MAIN = joinpath(@__DIR__, "electron", "main.js")

function launch(kind::Electron; profile = nothing, headless::Bool = !has_display(),
                args = String[], timeout::Real = 60.0)
    dir, owns = profile_dir(kind, profile)
    flags = String["--inspect=0", "--remote-debugging-port=0", "--user-data-dir=$dir", hidden_automation(),
                   software_webgl()]
    if Sys.islinux()
        # Electron_jll's chrome-sandbox is not setuid root, so Chromium's sandbox
        # can't start. Electron is for driving your own apps; for the open web
        # use an installed browser (`Chromium()`), which keeps its sandbox.
        push!(flags, "--no-sandbox")
        # X11 rather than Wayland: hidden windows stop painting on Wayland after
        # the first screenshot. Without a display, Chromium's headless platform.
        push!(flags, headless ? "--ozone-platform=headless" : "--ozone-platform=x11")
        headless && push!(flags, desktop_pointer())
    end
    append!(flags, args)
    env = Dict{String,String}(ENV)
    headless || merge!(env, window_display())
    delete!(env, "ELECTRON_RUN_AS_NODE")
    env["ELECTRON_DISABLE_SECURITY_WARNINGS"] = "true"
    process, log, urls = start_logged(`$(Electron_jll.electron_path) $flags $ELECTRON_MAIN`, dir; env)
    found = wait_for_urls(urls, (:browser, :node), process, log, timeout)
    b = Browser(kind, Connection(found[:browser]), Connection(found[:node]), process, dir, owns, log, headless, nothing)
    return set_up!(b -> main_eval(b, "electron.app.whenReady().then(() => true)"), b)
end

"""
    main_eval(browser, js) -> value

Run `js` in Electron's main process, where `electron` is the Electron module,
and return its value; a promise is awaited.
"""
function main_eval(b::Browser, js::AbstractString; timeout::Real = 30.0)
    b.main === nothing && throw(ArgumentError("main_eval needs a browser Kuroko started as Electron()"))
    r = cdp(b.main, "Runtime.evaluate", (; expression = js, returnByValue = true, awaitPromise = true); timeout)
    haskey(r, "exceptionDetails") && throw(js_error(r["exceptionDetails"]))
    return get(r["result"], "value", nothing)
end

# A hidden window by default. `offscreen` keeps it painting at 60 fps while
# hidden; a plain hidden window paints about one frame a second, which starves
# `requestAnimationFrame`. A shown window can't be offscreen. Electron would
# answer a page's `alert` with a window of its own, so dialogs are off.
function open_tab(::Electron, b::Browser; show::Bool = false, offscreen::Bool = !show,
                  width::Integer = 1280, height::Integer = 800)
    marker = "kuroko-" * string(rand(UInt64); base = 16)
    prefs = Dict{String,Any}("backgroundThrottling" => false, "disableDialogs" => true)
    offscreen && (prefs["offscreen"] = true)
    options = Dict{String,Any}("show" => show, "width" => width, "height" => height,
                               "paintWhenInitiallyHidden" => true, "webPreferences" => prefs)
    id = main_eval(b, """(async () => {
        const w = new electron.BrowserWindow($(JSON.json(options)));
        await w.loadURL('about:blank#$marker');
        return w.id; })()""")
    open = targets(b)
    i = findfirst(t -> t["url"] == "about:blank#$marker", open)
    i === nothing && error("Electron opened window $id, but its page is not among the browser's targets")
    return (open[i]["targetId"], Int(id))
end

function close_tab(::Electron, p::Tab)
    found = main_eval(p.browser, """(() => {
        const w = electron.BrowserWindow.fromId($(p.window));
        if (w) w.destroy();
        return !!w; })()""")
    found || error("Electron has no window $(p.window) for $p: it was closed already")
    return nothing
end

# Quit on the next tick, so the answer gets out before the process ends. Node
# keeps a quitting process alive while a debugger is attached, so detach too.
function quit!(::Electron, b::Browser)
    main_eval(b, "(setTimeout(() => electron.app.quit(), 0), true)")
    close(b.main)
    return nothing
end
