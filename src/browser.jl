# Starting browsers and attaching to them. Every browser Kuroko drives is a
# Chromium: Electron (shipped with Electron_jll, the zero-install default) or
# a Chrome, Brave, Edge or Chromium installed on the machine. Each is started
# with `--remote-debugging-port=0` and announces its CDP websocket on stderr;
# the rest of its output goes to a log file, not into the Julia session.

"Which browser to start: [`Electron`](@ref) or an installed [`Chromium`](@ref)."
abstract type BrowserKind end

"""
    Electron()

The Electron that Electron_jll ships: needs nothing installed, runs without a
display. The default for tests.
"""
struct Electron <: BrowserKind end

"""
    Chromium(name, cmd)
    Chromium(; prefer = ("Chrome", "Brave", "Edge", "Chromium"))

A Chromium-family browser installed on this machine: `cmd` starts it (a binary,
or `flatpak run <id>`). The keyword form picks the first installed one of
`prefer`; [`chromium_browsers`](@ref) lists them all.
"""
struct Chromium <: BrowserKind
    name::String
    cmd::Cmd
    flatpak::String     # the flatpak app id, "" for a binary
end
Chromium(name::AbstractString, cmd::Cmd) = Chromium(String(name), cmd, "")

function Chromium(; prefer = ("Chrome", "Brave", "Edge", "Chromium"))
    found = chromium_browsers()
    isempty(found) && error("no Chrome, Brave, Edge or Chromium found on this machine " *
                            "(looked on PATH, in the usual install folders and among flatpaks)")
    for name in prefer
        i = findfirst(b -> b.name == name, found)
        i === nothing || return found[i]
    end
    return first(found)
end

Base.show(io::IO, b::Chromium) = print(io, "Chromium(", repr(b.name), ", ", b.cmd, ")")

# Executable names on PATH, install paths, flatpak ids: per browser.
const LINUX_BINARIES = ("Chrome" => ("google-chrome", "google-chrome-stable"),
                        "Brave" => ("brave-browser", "brave"),
                        "Edge" => ("microsoft-edge", "microsoft-edge-stable"),
                        "Chromium" => ("chromium", "chromium-browser"))
const FLATPAKS = ("Chrome" => "com.google.Chrome", "Brave" => "com.brave.Browser",
                  "Edge" => "com.microsoft.Edge", "Chromium" => "org.chromium.Chromium")
const MAC_APPS = ("Chrome" => "Google Chrome.app/Contents/MacOS/Google Chrome",
                  "Brave" => "Brave Browser.app/Contents/MacOS/Brave Browser",
                  "Edge" => "Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
                  "Chromium" => "Chromium.app/Contents/MacOS/Chromium")
const WINDOWS_EXES = ("Chrome" => joinpath("Google", "Chrome", "Application", "chrome.exe"),
                      "Brave" => joinpath("BraveSoftware", "Brave-Browser", "Application", "brave.exe"),
                      "Edge" => joinpath("Microsoft", "Edge", "Application", "msedge.exe"),
                      "Chromium" => joinpath("Chromium", "Application", "chrome.exe"))

"""
    chromium_browsers() -> Vector{Chromium}

The Chromium-family browsers installed on this machine.
"""
function chromium_browsers()
    found = Chromium[]
    if Sys.islinux()
        for (name, bins) in LINUX_BINARIES
            i = findfirst(b -> Sys.which(b) !== nothing, bins)
            i === nothing || push!(found, Chromium(name, `$(Sys.which(bins[i]))`))
        end
        if Sys.which("flatpak") !== nothing
            for (name, id) in FLATPAKS
                any(b -> b.name == name, found) && continue
                success(pipeline(`flatpak info $id`; stdout = devnull, stderr = devnull)) &&
                    push!(found, Chromium(name, `flatpak run $id`, id))
            end
        end
    elseif Sys.isapple()
        for (name, app) in MAC_APPS, root in ("/Applications", joinpath(homedir(), "Applications"))
            path = joinpath(root, app)
            isfile(path) && (push!(found, Chromium(name, `$path`)); break)
        end
    elseif Sys.iswindows()
        roots = filter(!isempty, [get(ENV, "ProgramFiles", ""), get(ENV, "ProgramFiles(x86)", ""),
                                  get(ENV, "LOCALAPPDATA", "")])
        for (name, exe) in WINDOWS_EXES
            i = findfirst(r -> isfile(joinpath(r, exe)), roots)
            i === nothing || push!(found, Chromium(name, `$(joinpath(roots[i], exe))`))
        end
    end
    return found
end

"""
    has_display() -> Bool

Whether windows can be shown: always on macOS and Windows, on Linux when an X
server is set (`DISPLAY`). Wayland alone counts as none: Electron's hidden
windows hang there on screenshots.
"""
has_display() = !Sys.islinux() || !isempty(get(ENV, "DISPLAY", ""))

# The display variables of the desktop a person is logged in to on this
# machine, for a process started outside that session (a service, an agent's
# worker): the ones the session gave systemd. Empty when this process has a
# display itself, `nothing` when there is no desktop.
function desktop_display()
    has_display() && return Dict{String,String}()
    Sys.which("systemctl") === nothing && return nothing
    vars = Dict{String,String}()
    for line in eachline(ignorestatus(`systemctl --user show-environment`))
        key, value = split(line, '='; limit = 2)
        key in ("DISPLAY", "WAYLAND_DISPLAY", "XAUTHORITY") && (vars[String(key)] = String(value))
    end
    return haskey(vars, "DISPLAY") ? vars : nothing
end

# What a browser with a window needs added to its environment.
function window_display()
    vars = desktop_display()
    vars === nothing && error("headless = false needs a display, and there is none: no DISPLAY, ",
                              "and no desktop session on this machine that systemd knows of")
    return vars
end

"""
    Browser

A running browser Kuroko drives: started by [`launch`](@ref), or one that was
already running, attached to with `Browser(url)`. Close it with `close`.
"""
mutable struct Browser
    kind::Union{Nothing,BrowserKind}      # nothing: attached to, not started by us
    connection::Connection
    main::Union{Nothing,Connection}       # Electron's main process (Node inspector)
    process::Union{Nothing,Base.Process}
    profile::String
    owns_profile::Bool                    # a temporary profile, deleted on close
    log::String                           # the browser's output
    headless::Bool
    # Every tab's `Emulation.setUserAgentOverride`: the user agent of the
    # browser with a window, for a headless one (see `learn_user_agent`).
    user_agent::Union{Nothing,Dict{String,Any}}
end

Base.show(io::IO, b::Browser) =
    print(io, "Browser(", b.kind === nothing ? "attached" : b.kind, b.headless ? ", headless" : "",
          isopen(b) ? "" : ", closed", ")")

Base.isopen(b::Browser) = isopen(b.connection)

cdp(b::Browser, method::AbstractString, params = nothing; timeout::Real = 30.0) =
    cdp(b.connection, method, params; timeout)
listen(f::Function, b::Browser, method::AbstractString) = listen(f, b.connection, method)
EventWaiter(b::Browser, method::AbstractString; match = params -> true) =
    EventWaiter(b.connection, method; match)

# Where named profiles live: logins and cookies a person put there, so outside
# any Julia depot. A flatpak browser sees only its own folder of the home.
function profile_root(kind::Chromium)
    isempty(kind.flatpak) || return joinpath(homedir(), ".var", "app", kind.flatpak, "kuroko")
    return profile_root()
end
profile_root(::BrowserKind) = profile_root()
function profile_root()
    Sys.isapple() && return joinpath(homedir(), "Library", "Application Support", "Kuroko")
    Sys.iswindows() && return joinpath(get(ENV, "LOCALAPPDATA", homedir()), "Kuroko")
    return joinpath(get(ENV, "XDG_DATA_HOME", joinpath(homedir(), ".local", "share")), "kuroko")
end

# The profile folder: a named one that stays (logins survive), or a fresh
# temporary one.
function profile_dir(kind::BrowserKind, profile::Union{Nothing,AbstractString})
    root = profile_root(kind)
    if profile === nothing
        mkpath(joinpath(root, "tmp"))
        return mktempdir(joinpath(root, "tmp"); prefix = "profile-", cleanup = false), true
    end
    # A path is used as given; a bare name is a profile of Kuroko's own.
    dir = isabspath(profile) ? String(profile) : joinpath(root, "profiles", profile)
    mkpath(dir)
    return dir, false
end

"""
    launch(kind = Electron(); profile = nothing, headless = !has_display(),
           args = String[], timeout = 60) -> Browser
    launch(f, kind; kwargs...)

Start a browser. `profile` names a profile that keeps its cookies and logins
between runs (a name, or a folder); without one the browser gets a fresh
profile that is deleted on `close`. `headless` runs it without any window;
without a display that is the only way. `args` are extra command-line flags.
With `f`, the browser is closed when `f(browser)` returns.

`headless = false` opens windows: on this process's display, or else on the
desktop of the person logged in to this machine (for a process started
outside their session, such as a service or an agent's worker). That is how a
person takes over: logging in once into a kept `profile`, solving a check.

Pages see a person's browser: no `navigator.webdriver`, a mouse that hovers,
and, headless, the user agent the browser has with a window (learned from it
once per version, which takes one extra start).
"""
launch(; kwargs...) = launch(Electron(); kwargs...)

function launch(f::Function, kind::BrowserKind = Electron(); kwargs...)
    b = launch(kind; kwargs...)
    try
        return f(b)
    finally
        close(b)
    end
end

function launch(kind::Chromium; profile = nothing, headless::Bool = !has_display(),
                args = String[], window = (1280, 800), timeout::Real = 60.0)
    start(extra...) = start_chromium(kind, profile, headless, [args; extra...], window, timeout)
    (headless && !any(startswith("--user-agent="), args)) || return start()
    known = known_user_agent(kind)
    if known !== nothing
        b = start("--user-agent=" * known["userAgent"])
        browser_version(b) == known["version"] && return set_up!(b -> b.user_agent = tab_user_agent(known), b)
        close(b)                              # updated since: learn the new version
    end
    b = start()
    learned = try
        learn_user_agent(b)
    finally
        close(b)
    end
    remember_user_agent!(kind, learned)
    b = start("--user-agent=" * learned["userAgent"])
    return set_up!(b -> b.user_agent = tab_user_agent(learned), b)
end

function start_chromium(kind::Chromium, profile, headless::Bool, args, window, timeout::Real)
    dir, owns = profile_dir(kind, profile)
    # No automation switches: what a person's browser runs with, plus the port.
    flags = ["--remote-debugging-port=0", "--user-data-dir=$dir", "--no-first-run",
             "--no-default-browser-check", "--window-size=$(window[1]),$(window[2])", hidden_automation(),
             software_webgl()]
    headless && push!(flags, "--headless", desktop_pointer())
    append!(flags, args)
    push!(flags, "about:blank")
    env = headless ? nothing : merge(Dict{String,String}(ENV), window_display())
    process, log, urls = start_logged(`$(kind.cmd) $flags`, dir; env)
    found = wait_for_urls(urls, (:browser,), process, log, timeout)
    return Browser(kind, Connection(found[:browser]), nothing, process, dir, owns, log, headless, nothing)
end

# Headless, the browser finds no mouse, so its pages see a touch device:
# `(hover: none)`, no fine pointer. They should see the desktop a person uses.
desktop_pointer() = "--blink-settings=primaryHoverType=2,availableHoverTypes=2,primaryPointerType=4,availablePointerTypes=4"

# A browser with a debugging port tells its pages it is automated
# (`navigator.webdriver`); a person's browser does not.
hidden_automation() = "--disable-blink-features=AutomationControlled"

# WebGL where the GPU can't be used (a server, CI, Xvfb): Chromium 137 and later
# no longer fall back to SwiftShader, its CPU renderer, unless allowed. Makie
# and other WebGL apps need it; with a usable GPU it changes nothing.
software_webgl() = "--enable-unsafe-swiftshader"

# Headless, a Chromium calls itself `HeadlessChrome` in its user agent, in
# pages and workers alike, and only its `--user-agent` flag reaches them all.
# That flag also empties the client hints (`navigator.userAgentData`), so
# every tab gets them back with an override (`Browser.user_agent`); service
# and shared workers keep them empty. Name and hints are the browser's own,
# learned from one start without the flag per browser version, and kept in
# Kuroko's data folder.
function learn_user_agent(b::Browser)
    version = cdp(b, "Browser.getVersion")
    # The hints exist only in a secure context, which the browser's start
    # page (about:blank) is not; a page of its own is.
    hints = new_tab(b; url = "chrome://version/", console = false) do t
        evaluate(t, """navigator.userAgentData.getHighEntropyValues(['architecture', 'bitness',
            'brands', 'fullVersionList', 'mobile', 'model', 'platform', 'platformVersion', 'wow64'])""")
    end
    return Dict{String,Any}("version" => product_version(version["product"]),
                            "userAgent" => replace(version["userAgent"], "HeadlessChrome/" => "Chrome/"),
                            "userAgentMetadata" => hints)
end

# "HeadlessChrome/158.0.8127.108", or "Chrome/..." with a `--user-agent`.
product_version(product::AbstractString) = String(last(split(product, '/')))
browser_version(b::Browser) = product_version(cdp(b, "Browser.getVersion")["product"])

tab_user_agent(known) =
    Dict{String,Any}("userAgent" => known["userAgent"], "userAgentMetadata" => known["userAgentMetadata"])

user_agents_file(kind::Chromium) = joinpath(profile_root(kind), "user-agents.json")
user_agent_key(kind::Chromium) = join(kind.cmd.exec, ' ')

function known_user_agent(kind::Chromium)
    file = user_agents_file(kind)
    isfile(file) || return nothing
    return get(JSON.parsefile(file), user_agent_key(kind), nothing)
end

function remember_user_agent!(kind::Chromium, learned::Dict{String,Any})
    file = user_agents_file(kind)
    known = isfile(file) ? Dict{String,Any}(JSON.parsefile(file)) : Dict{String,Any}()
    known[user_agent_key(kind)] = learned
    mkpath(dirname(file))
    # Written whole, then moved into place: a reader never sees half of it.
    part = "$file.$(getpid())"
    write(part, JSON.json(known))
    mv(part, file; force = true)
    return learned
end

# Finish starting `b`; if that fails, the browser is stopped, not left running.
function set_up!(f::Function, b::Browser)
    try
        f(b)
    catch
        close(b)
        rethrow()
    end
    return b
end

# Start `cmd` with its output in `<dir>/kuroko.log`, watching it for the CDP
# websockets it announces (`urls`: :browser and, for Electron, :node).
function start_logged(cmd::Cmd, dir::AbstractString; env = nothing)
    log = joinpath(dir, "kuroko.log")
    out = Pipe()
    cmd = env === nothing ? cmd : setenv(cmd, env)
    process = run(pipeline(cmd; stdout = out, stderr = out); wait = false)
    close(out.in)
    urls = Channel{Pair{Symbol,String}}(Inf)
    errormonitor(Threads.@spawn open(log, "w") do io
        for line in eachline(out)
            println(io, line)
            flush(io)
            m = match(r"^DevTools listening on (ws://\S+)", line)
            m === nothing || put!(urls, :browser => m[1])
            m = match(r"^Debugger listening on (ws://\S+)", line)
            m === nothing || put!(urls, :node => m[1])
        end
        close(urls)
    end)
    return process, log, urls
end

# The websockets `wanted` names, as the browser announces them.
function wait_for_urls(urls::Channel, wanted, process, log, timeout)
    deadline = time() + timeout
    found = Dict{Symbol,String}()
    while !all(w -> haskey(found, w), wanted)
        pair = try
            take_within!(urls, max(0.0, deadline - time()), "the browser's CDP websocket")
        catch e
            e isa InvalidStateException || e isa WaitTimeout || rethrow()
            # The output ended (the browser exited) or nothing came in time.
            error("the browser did not start: ",
                  e isa WaitTimeout ? "no CDP websocket within $timeout s" : "it exited ($(process.exitcode))",
                  ". Its output, $log:\n", log_tail(log), sandbox_hint(log))
        end
        found[pair.first] = pair.second
    end
    return found
end

log_tail(log; lines = 30) = isfile(log) ? join(last(readlines(log), lines), '\n') : "(no log)"

# Chromium's sandbox needs user namespaces, or a setuid helper. Ubuntu 23.10
# and later allow them only to programs with an AppArmor profile, which a
# browser installed by hand or on a CI runner may lack.
sandbox_hint(log) =
    isfile(log) && occursin(r"sandbox|Zygote", read(log, String)) ?
    "\n\nIts sandbox could not start. On Ubuntu 23.10 and later, AppArmor gives the user namespaces " *
    "it needs only to browsers with a profile: allow them with " *
    "`sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`, or pass `args = [\"--no-sandbox\"]` " *
    "where the pages are your own." : ""

"""
    Browser(url) -> Browser

Attach to a browser that is already running with remote debugging on: `url` is
its `http://127.0.0.1:<port>` or its `ws://…/devtools/browser/…` websocket.
`close` then only disconnects; the browser keeps running.
"""
function Browser(url::AbstractString)
    ws = startswith(url, "ws") ? String(url) :
         String(JSON.parse(String(HTTP.get(rstrip(url, '/') * "/json/version").body))["webSocketDebuggerUrl"])
    return Browser(nothing, Connection(ws), nothing, nothing, "", false, "", false, nothing)
end

"""
    close(browser; timeout = 10)

Close the browser and delete its temporary profile. A browser attached to with
`Browser(url)` only loses the connection.
"""
function Base.close(b::Browser; timeout::Real = 10.0)
    if b.process === nothing
        close(b.connection)
        return nothing
    end
    if process_running(b.process)
        quit!(b.kind, b)
        exited = Channel{Nothing}(1)
        errormonitor(Threads.@spawn (wait(b.process); deliver!(exited, nothing)))
        try
            take_within!(exited, timeout, "the browser to exit")
        catch e
            e isa WaitTimeout || rethrow()
            kill(b.process, Base.SIGKILL)
            wait(b.process)
        end
    end
    close(b.connection)
    b.main === nothing || close(b.main)
    b.owns_profile && remove_profile(b.profile)
    return nothing
end

# A killed browser's helper processes notice a moment later and may still write
# into the profile while it is deleted.
function remove_profile(dir; attempts = 10)
    for i in 1:attempts
        try
            rm(dir; recursive = true, force = true)
            return nothing
        catch e
            (e isa Base.IOError && e.code == Base.UV_ENOTEMPTY && i < attempts) || rethrow()
            sleep(0.2)
        end
    end
end

# Ask the browser to quit; `close` waits for the process.
function quit!(::BrowserKind, b::Browser)
    isopen(b.connection) || return nothing
    try
        cdp(b, "Browser.close"; timeout = 5.0)
    catch e
        # Closing tears down the socket the answer would come back on.
        e isa ConnectionClosed || e isa WaitTimeout || rethrow()
    end
    return nothing
end
