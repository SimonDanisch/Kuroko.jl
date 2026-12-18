# Other devices, a finger, passkeys and performance traces: what a test needs
# beyond a desktop browser with a mouse.

"""
    Device(width, height; scale = 1, mobile = false, touch = mobile, user_agent = nothing)

A screen to emulate: `width × height` CSS pixels, `scale` device pixels per
CSS pixel, a phone or tablet layout (`mobile`: the page's mobile viewport, and
`(hover: none)`), a touch screen, and the user agent it reports. [`phone`](@ref)
and [`tablet`](@ref) make the common ones.
"""
struct Device
    width::Int
    height::Int
    scale::Float64
    mobile::Bool
    touch::Bool
    user_agent::Union{Nothing,String}
end

Device(width::Integer, height::Integer; scale::Real = 1, mobile::Bool = false, touch::Bool = mobile,
       user_agent::Union{Nothing,AbstractString} = nothing) =
    Device(width, height, scale, mobile, touch, user_agent === nothing ? nothing : String(user_agent))

"A phone: 390 × 844 at 3 device pixels each (an iPhone 14), with a touch screen."
phone(; width::Integer = 390, height::Integer = 844, scale::Real = 3, user_agent = nothing) =
    Device(width, height; scale, mobile = true, user_agent)

"A tablet: 820 × 1180 at 2 device pixels each (an iPad Air), with a touch screen."
tablet(; width::Integer = 820, height::Integer = 1180, scale::Real = 2, user_agent = nothing) =
    Device(width, height; scale, mobile = true, user_agent)

"""
    emulate(tab, device)
    emulate(tab, nothing)
    emulate(f, tab, device)

Make the tab's page see `device` ([`Device`](@ref), [`phone`](@ref)) until
`emulate(tab, nothing)`, or while `f()` runs. A page tests for touch
(`'ontouchstart' in window`) when it loads: emulate before `goto`. In a
headless browser a tab that had a touch screen keeps reporting no hover
afterwards (the browser itself found no mouse); a new tab is a desktop again.
"""
function emulate(t::Tab, d::Device)
    cdp(t, "Emulation.setDeviceMetricsOverride",
        (; width = d.width, height = d.height, deviceScaleFactor = d.scale, mobile = d.mobile,
           screenWidth = d.width, screenHeight = d.height))
    cdp(t, "Emulation.setTouchEmulationEnabled",
        d.touch ? (; enabled = true, maxTouchPoints = 5) : (; enabled = false))
    d.user_agent === nothing || cdp(t, "Emulation.setUserAgentOverride", (; userAgent = d.user_agent))
    return t
end

function emulate(t::Tab, ::Nothing)
    cdp(t, "Emulation.clearDeviceMetricsOverride")
    cdp(t, "Emulation.setTouchEmulationEnabled", (; enabled = false))
    restore_user_agent(t)
    return t
end

function emulate(f::Function, t::Tab, d::Device)
    emulate(t, d)
    try
        return f()
    finally
        emulate(t, nothing)
    end
end

# ── A finger ─────────────────────────────────────────────────────────────────

touch_event(t::Tab, type::AbstractString, points) =
    cdp(t, "Input.dispatchTouchEvent",
        (; type, modifiers = t.modifiers, touchPoints = Dict{String,Float64}[Dict("x" => x, "y" => y) for (x, y) in points]))

"""
    tap(tab, target; human = true)

A finger's tap on `target` (see [`click`](@ref) for targets). Pages answer
touch only on a touch screen: emulate one first, e.g. `emulate(tab, phone())`.
"""
function tap(t::Tab, target; human::Bool = true)
    xy = point(t, target; human)
    touch_event(t, "touchStart", (xy,))
    human && sleep(0.04 + 0.06 * rand(t.rng))
    touch_event(t, "touchEnd", ())
    return t
end

"""
    swipe(tab, from, to; duration = nothing, fling = false, human = true)

A finger drawn from `from` to `to`. It rests before it lifts, so the page does
not carry on scrolling; `fling = true` lifts it while it still moves, and the
page flings on as it does for a person. `duration` defaults to a quick swipe's.
"""
function swipe(t::Tab, from, to; duration = nothing, fling::Bool = false, human::Bool = true, rate::Real = 60)
    a, b = point(t, from; human), point(t, to; human)
    distance = hypot((b .- a)...)
    T = duration === nothing ? 0.18 + distance / 1500 : Float64(duration)
    # A thumb moves on a slight arc.
    bow = human ? clamp(0.08 * distance * (2rand(t.rng) - 1), -30.0, 30.0) : 0.0
    normal = distance < 1 ? (0.0, 0.0) : (-(b[2] - a[2]), b[1] - a[1]) ./ distance
    c1 = a .+ 0.3 .* (b .- a) .+ bow .* normal
    c2 = a .+ 0.7 .* (b .- a) .+ bow .* normal
    touch_event(t, "touchStart", (a,))
    n = max(2, ceil(Int, T * rate))
    t0 = time()
    for i in 1:n
        # A fling keeps its speed to the end; a swipe that rests slows down.
        s = fling ? i / n : min_jerk(i / n)
        touch_event(t, "touchMove", (Tuple(bezier(a, c1, c2, b, s)),))
        sleep_until(t0 + T * i / n)
    end
    fling || sleep(0.15)
    touch_event(t, "touchEnd", ())
    return t
end

# ── Passkeys ─────────────────────────────────────────────────────────────────

"""
    add_authenticator(tab; transport = "internal", user_verified = true) -> String

Give the tab a passkey device, as a password manager or a security key does:
the browser's virtual authenticator, which keeps discoverable credentials,
verifies its user and answers the page's WebAuthn requests at once. Returns
its id, for [`passkeys`](@ref) and [`remove_authenticator`](@ref).
"""
function add_authenticator(t::Tab; transport::AbstractString = "internal", user_verified::Bool = true)
    cdp(t, "WebAuthn.enable", (; enableUI = false))
    options = (; protocol = "ctap2", transport, hasResidentKey = true, hasUserVerification = true,
                 isUserVerified = user_verified, automaticPresenceSimulation = true)
    return String(cdp(t, "WebAuthn.addVirtualAuthenticator", (; options))["authenticatorId"])
end

"The passkeys authenticator `id` keeps, as `(; site, user)`."
passkeys(t::Tab, id::AbstractString) =
    [(site = String(c["rpId"]), user = String(get(c, "userName", "")))
     for c in cdp(t, "WebAuthn.getCredentials", (; authenticatorId = id))["credentials"]
     if c["isResidentCredential"]]

"Take the passkey device `id` from [`add_authenticator`](@ref) away again, with its passkeys."
remove_authenticator(t::Tab, id::AbstractString) =
    (cdp(t, "WebAuthn.removeVirtualAuthenticator", (; authenticatorId = id)); nothing)

# ── Traces ───────────────────────────────────────────────────────────────────

"""
    trace(f, tab; categories = ["devtools.timeline"]) -> Vector

Run `f()` while the browser records a performance trace, as DevTools'
Performance panel does, and return its events (each a `Dict` with `name`,
`cat`, `ts`, `dur`, `args`, ...).
"""
function trace(f::Function, t::Tab; categories = ["devtools.timeline"], timeout::Real = 60.0)
    events = Any[]
    collector = listen(e -> append!(events, e["value"]), t, "Tracing.dataCollected")
    complete = EventWaiter(t, "Tracing.tracingComplete")
    try
        cdp(t, "Tracing.start", (; transferMode = "ReportEvents",
                                   traceConfig = (; includedCategories = String.(categories))))
        try
            f()
        finally
            cdp(t, "Tracing.end")
            wait(complete; timeout)
        end
    finally
        close(complete)
        close(collector)
    end
    return events
end
