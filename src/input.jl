# Mouse and keyboard as the browser's own input: CDP's `Input.dispatch*`
# events go through the same path as a real device's, so the page sees trusted
# events (`isTrusted`), hover, focus and default actions included.
#
# By default they also move like a person: the pointer travels on a curve with
# a minimum-jerk speed profile, for as long as Fitts' law says that distance
# takes; keys come at a typist's uneven pace. `human = false` jumps and types
# at once, for tests that only care about the result.

# ── Where ────────────────────────────────────────────────────────────────────

# The viewport point (CSS pixels) to aim at. A target is a point `(x, y)`, a
# CSS selector, a `css => text` pair or a `Locator` (see dom.jl).
point(::Tab, xy::Tuple{Real,Real}; human::Bool = true) = (Float64(xy[1]), Float64(xy[2]))

# ── Mouse ────────────────────────────────────────────────────────────────────

const BUTTONS = (left = 1, right = 2, middle = 4)
button_bit(b::Symbol) = getfield(BUTTONS, b)

# A move with a button held names that button, as a real mouse's does in
# Chromium: without it, holding the button on something `draggable` and moving
# starts no drag.
held_button(p::Tab) = p.buttons & BUTTONS.left != 0 ? :left : p.buttons & BUTTONS.right != 0 ? :right :
                      p.buttons & BUTTONS.middle != 0 ? :middle : :none

function mouse_event(p::Tab, type::AbstractString, xy::Tuple{Float64,Float64};
                     button::Symbol = type == "mouseMoved" ? held_button(p) : :none, count::Integer = 0,
                     dx::Real = 0, dy::Real = 0)
    params = Dict{String,Any}("type" => type, "x" => xy[1], "y" => xy[2], "button" => String(button),
                              "buttons" => p.buttons, "clickCount" => count, "modifiers" => p.modifiers)
    type == "mouseWheel" && (params["deltaX"] = dx; params["deltaY"] = dy)
    cdp(p, "Input.dispatchMouseEvent", params)
    p.mouse = xy
    return p
end

# Fitts' law: the time to reach a target `width` wide at `distance`, in seconds.
fitts(distance::Real, width::Real) = 0.12 + 0.11 * log2(1 + distance / max(width, 4))

# The minimum-jerk speed profile of a reaching movement: slow, fast, slow.
min_jerk(s::Real) = s^3 * (10 - 15s + 6s^2)

function bezier(p0, p1, p2, p3, s)
    u = 1 - s
    return u^3 .* p0 .+ 3u^2 * s .* p1 .+ 3u * s^2 .* p2 .+ s^3 .* p3
end

sleep_until(t::Float64) = (dt = t - time(); dt > 0.001 && sleep(dt); nothing)

"""
    move_mouse(tab, target; human = true, duration = nothing, pace = 1, rate = 60)

Move the pointer to `target`: a point `(x, y)` in the page's CSS pixels, a CSS
selector, a `selector => text` pair or a [`Locator`](@ref), whose element is
aimed at somewhere around its middle (scrolled into view first; an error says
when something covers it). A person's move is a curve
travelled in `duration` seconds (by default what Fitts' law gives the distance,
times `pace`), sent as `rate` moves a second; `human = false` jumps there.
"""
function move_mouse(p::Tab, target; human::Bool = true, duration = nothing, pace::Real = 1.0,
                    rate::Real = 60)
    to = point(p, target; human)
    follow_path(p, mouse_path(p, to; human, duration, pace, rate)) do xy
        mouse_event(p, "mouseMoved", xy)
    end
    return p
end

# The points a move from where the pointer is to `to` passes, each with the
# time after the start it is reached at: a person's curve (see `move_mouse`),
# or one jump.
function mouse_path(p::Tab, to::Tuple{Float64,Float64}; human::Bool = true, duration = nothing,
                    pace::Real = 1.0, rate::Real = 60)
    from = p.mouse
    distance = hypot((to .- from)...)
    (!human || distance < 1) && return [(to, 0.0)]
    T = duration === nothing ? pace * fitts(distance, 40) * (0.85 + 0.3 * rand(p.rng)) : Float64(duration)
    # The curve bows to one side, by up to a fifth of the distance (80 px at most).
    normal = (-(to[2] - from[2]), to[1] - from[1]) ./ distance
    bow() = clamp(0.2 * distance * (2rand(p.rng) - 1), -80.0, 80.0)
    c1 = from .+ 0.3 .* (to .- from) .+ bow() .* normal
    c2 = from .+ 0.7 .* (to .- from) .+ bow() .* normal
    n = max(2, ceil(Int, T * rate))
    return [(i == n ? to : Float64.(Tuple(bezier(from, c1, c2, to, min_jerk(i / n)))), T * i / n) for i in 1:n]
end

# Call `step(xy)` for each point of `path`, at its time.
function follow_path(step, p::Tab, path)
    t0 = time()
    for (xy, t) in path
        step(xy)
        sleep_until(t0 + t)
    end
end

# How long a person holds a button down, and pauses between clicks.
hold_time(p::Tab) = 0.05 + 0.06 * rand(p.rng)

"""
    mouse_down(tab; button = :left, count = 1)

Press a mouse button (`:left`, `:right`, `:middle`) where the pointer is, until
[`mouse_up`](@ref). `count` is the click count: 2 for the second click of a
double click.
"""
function mouse_down(p::Tab; button::Symbol = :left, count::Integer = 1)
    p.buttons |= button_bit(button)
    return mouse_event(p, "mousePressed", p.mouse; button, count)
end

"""
    mouse_up(tab; button = :left, count = 1)

Release the mouse button that [`mouse_down`](@ref) pressed.
"""
function mouse_up(p::Tab; button::Symbol = :left, count::Integer = 1)
    p.buttons &= ~button_bit(button)
    return mouse_event(p, "mouseReleased", p.mouse; button, count)
end

"""
    click(tab, target = nothing; button = :left, count = 1, human = true)

Move to `target` (if given) and click there; `count = 2` double-clicks.
"""
function click(p::Tab, target = nothing; button::Symbol = :left, count::Integer = 1, human::Bool = true)
    target === nothing || move_mouse(p, target; human)
    for i in 1:count
        mouse_down(p; button, count = i)
        human && sleep(hold_time(p))
        mouse_up(p; button, count = i)
        i < count && human && sleep(hold_time(p))
    end
    return p
end

"""
    drag(tab, from, to; human = true, duration = nothing)

Press at `from`, move to `to` with the button held, and release there. A drag
of something `draggable` (HTML drag and drop: files in a list, cards on a
board) is the browser's own, carried to `to` as drag events: the page sees
`dragstart`, `dragenter`, `dragover` along the way and `drop` at `to`. Hold
Control or Shift (with [`key_down`](@ref)) for a copy or move drag.
"""
function drag(p::Tab, from, to; human::Bool = true, duration = nothing)
    move_mouse(p, from; human)
    target = point(p, to; human)
    # Protocol input can't carry on a drag the browser starts itself: with
    # drags intercepted, Chromium hands it over (`Input.dragIntercepted`, with
    # what is dragged) and the rest of the way is sent as drag events.
    cdp(p, "Input.setInterceptDrags", Dict("enabled" => true))
    intercepted = EventWaiter(p, "Input.dragIntercepted")
    try
        mouse_down(p)
        human && sleep(hold_time(p))
        # A drag is slower than a free move: the hand is careful with something held.
        path = mouse_path(p, target; human, duration, pace = 1.6)
        data = nothing
        follow_path(p, path) do xy
            if data === nothing
                mouse_event(p, "mouseMoved", xy)
                isready(intercepted.events) && (data = take!(intercepted.events)["data"]; drag_event(p, "dragEnter", xy, data))
            else
                drag_event(p, "dragOver", xy, data)
            end
        end
        if data === nothing
            # A drag the browser starts at the last step is handed over a
            # moment later; a plain pointer drag never is.
            timedwait(() -> isready(intercepted.events), 0.25; pollint = 0.01) === :ok &&
                (data = take!(intercepted.events)["data"]; drag_event(p, "dragEnter", target, data))
        end
        human && sleep(hold_time(p))
        if data !== nothing
            drag_event(p, "dragOver", target, data)
            drag_event(p, "drop", target, data)
        end
        mouse_up(p)
    finally
        close(intercepted)
        cdp(p, "Input.setInterceptDrags", Dict("enabled" => false))
    end
    return p
end

"""
    drop_files(tab, target, files; human = true)

Drop `files` (paths on this computer) onto `target`, as if dragged there from
the file manager: the page gets `dragenter`, `dragover` along the way and a
`drop` whose `dataTransfer.files` are those files, readable like a picked
file. Holding Control or Shift (with [`key_down`](@ref)) shows in the events.
"""
function drop_files(p::Tab, target, files::AbstractVector{<:AbstractString}; human::Bool = true)
    to = point(p, target; human)
    for f in files
        isfile(f) || throw(ArgumentError("$f is not a file"))
    end
    # A drag from outside the page: no element of it started the drag.
    data = Dict{String,Any}("items" => Any[], "files" => [abspath(f) for f in files],
                            "dragOperationsMask" => 1)    # copy
    entered = false
    follow_path(p, mouse_path(p, to; human, pace = 1.6)) do xy
        drag_event(p, entered ? "dragOver" : "dragEnter", xy, data)
        entered = true
    end
    drag_event(p, "dragOver", to, data)
    drag_event(p, "drop", to, data)
    return p
end

function drag_event(p::Tab, type::AbstractString, xy::Tuple{Float64,Float64}, data)
    cdp(p, "Input.dispatchDragEvent", Dict{String,Any}("type" => type, "x" => xy[1], "y" => xy[2],
                                                       "data" => data, "modifiers" => p.modifiers))
    p.mouse = xy
    return p
end

"""
    wheel(tab, dy; dx = 0, at = nothing, human = true)

Turn the mouse wheel by `dy` (and `dx`) CSS pixels over `at`, or where the
pointer is. A person's wheel turns in notches of 100 px, a few tens of
milliseconds apart; `human = false` sends it as one event.
"""
function wheel(p::Tab, dy::Real; dx::Real = 0, at = nothing, human::Bool = true)
    at === nothing || move_mouse(p, at; human)
    if !human
        return mouse_event(p, "mouseWheel", p.mouse; dx, dy)
    end
    notches = max(1, ceil(Int, max(abs(dy), abs(dx)) / 100))
    for _ in 1:notches
        mouse_event(p, "mouseWheel", p.mouse; dx = dx / notches, dy = dy / notches)
        sleep(0.02 + 0.04 * rand(p.rng))
    end
    return p
end

# ── Keyboard ─────────────────────────────────────────────────────────────────

# A key on a US keyboard: what the browser reports for it.
struct Key
    key::String       # KeyboardEvent.key
    code::String      # KeyboardEvent.code
    keycode::Int      # windowsVirtualKeyCode
    text::String      # what typing it inserts ("" for none)
    shift::Bool       # typed with Shift held
end
Key(key, code, keycode, text = "") = Key(key, code, keycode, text, false)

const MODIFIER_BITS = Dict("Alt" => 1, "Control" => 2, "Meta" => 4, "Shift" => 8)

const NAMED_KEYS = Dict{String,Key}(
    "Enter" => Key("Enter", "Enter", 13, "\r"), "Tab" => Key("Tab", "Tab", 9),
    "Backspace" => Key("Backspace", "Backspace", 8), "Delete" => Key("Delete", "Delete", 46),
    "Escape" => Key("Escape", "Escape", 27), "Space" => Key(" ", "Space", 32, " "),
    "ArrowLeft" => Key("ArrowLeft", "ArrowLeft", 37), "ArrowUp" => Key("ArrowUp", "ArrowUp", 38),
    "ArrowRight" => Key("ArrowRight", "ArrowRight", 39), "ArrowDown" => Key("ArrowDown", "ArrowDown", 40),
    "Home" => Key("Home", "Home", 36), "End" => Key("End", "End", 35),
    "PageUp" => Key("PageUp", "PageUp", 33), "PageDown" => Key("PageDown", "PageDown", 34),
    "Insert" => Key("Insert", "Insert", 45),
    "Shift" => Key("Shift", "ShiftLeft", 16), "Control" => Key("Control", "ControlLeft", 17),
    "Alt" => Key("Alt", "AltLeft", 18), "Meta" => Key("Meta", "MetaLeft", 91),
    ("F$i" => Key("F$i", "F$i", 111 + i) for i in 1:12)...)

# Every character a US keyboard types, and the key that types it.
const CHAR_KEYS = let keys = Dict{Char,Key}()
    for c in 'a':'z'
        code = "Key" * uppercase(c)
        keys[c] = Key(string(c), code, Int(uppercase(c)), string(c), false)
        keys[uppercase(c)] = Key(string(uppercase(c)), code, Int(uppercase(c)), string(uppercase(c)), true)
    end
    for (d, shifted) in zip('0':'9', ")!@#\$%^&*(")
        code = "Digit$d"
        keys[d] = Key(string(d), code, Int(d), string(d), false)
        keys[shifted] = Key(string(shifted), code, Int(d), string(shifted), true)
    end
    for (c, shifted, code, keycode) in (('`', '~', "Backquote", 192), ('-', '_', "Minus", 189),
                                        ('=', '+', "Equal", 187), ('[', '{', "BracketLeft", 219),
                                        (']', '}', "BracketRight", 221), ('\\', '|', "Backslash", 220),
                                        (';', ':', "Semicolon", 186), ('\'', '"', "Quote", 222),
                                        (',', '<', "Comma", 188), ('.', '>', "Period", 190),
                                        ('/', '?', "Slash", 191))
        keys[c] = Key(string(c), code, keycode, string(c), false)
        keys[shifted] = Key(string(shifted), code, keycode, string(shifted), true)
    end
    keys[' '] = NAMED_KEYS["Space"]
    keys['\n'] = NAMED_KEYS["Enter"]
    keys['\t'] = NAMED_KEYS["Tab"]
    keys
end

function key_named(name::AbstractString)
    haskey(NAMED_KEYS, name) && return NAMED_KEYS[name]
    length(name) == 1 && haskey(CHAR_KEYS, only(name)) && return CHAR_KEYS[only(name)]
    throw(ArgumentError("unknown key $(repr(name)): a character, or one of $(join(sort!(collect(keys(NAMED_KEYS))), ", "))"))
end

function key_event(p::Tab, type::AbstractString, k::Key)
    params = Dict{String,Any}("type" => type, "key" => k.key, "code" => k.code,
                              "windowsVirtualKeyCode" => k.keycode, "nativeVirtualKeyCode" => k.keycode,
                              "modifiers" => p.modifiers)
    # With Control, Alt or Meta held a key is a shortcut, not text.
    if type == "keyDown" && !isempty(k.text) && p.modifiers & 7 == 0
        params["text"] = k.text
        params["unmodifiedText"] = k.text
    end
    type == "keyDown" && isempty(get(params, "text", "")) && (params["type"] = "rawKeyDown")
    cdp(p, "Input.dispatchKeyEvent", params)
    return p
end

"""
    key_down(tab, key)

Press one key, until [`key_up`](@ref): a character (`"a"`) or a name
(`"Shift"`, `"Enter"`, `"ArrowLeft"`, ...). A held modifier applies to the keys
and clicks that follow.
"""
function key_down(p::Tab, name::AbstractString)
    k = key_named(name)
    p.modifiers |= get(MODIFIER_BITS, k.key, 0)
    return key_event(p, "keyDown", k)
end

"""
    key_up(tab, key)

Release a key that [`key_down`](@ref) pressed.
"""
function key_up(p::Tab, name::AbstractString)
    k = key_named(name)
    p.modifiers &= ~get(MODIFIER_BITS, k.key, 0)
    return key_event(p, "keyUp", k)
end

"""
    press(tab, keys; human = true)

Press a key or a combination and let go: `"Enter"`, `"Control+a"`,
`"Shift+Tab"`, `"Meta+Shift+p"`.
"""
function press(p::Tab, keys::AbstractString; human::Bool = true)
    parts = endswith(keys, "++") ? [split(keys[1:end-2], '+'; keepempty = false); "+"] : split(keys, '+')
    for m in parts[1:end-1]
        key_down(p, m)
        human && sleep(0.02 + 0.03 * rand(p.rng))
    end
    key_down(p, parts[end])
    human && sleep(hold_time(p))
    key_up(p, parts[end])
    for m in reverse(parts[1:end-1])
        human && sleep(0.01 + 0.02 * rand(p.rng))
        key_up(p, m)
    end
    return p
end

# A typist's pause before the next character: mostly short, now and then a
# longer one after a word.
function typing_pause(p::Tab, c::Char)
    pause = 0.035 + 0.11 * rand(p.rng)^2
    c == ' ' && rand(p.rng) < 0.15 && (pause += 0.15 + 0.25 * rand(p.rng))
    return pause
end

"""
    type_text(tab, text; human = true, delay = nothing)

Type `text` into what has focus, key by key: a character a US keyboard has is
typed with its key (and Shift), any other is inserted as an input method would.
A person types at an uneven pace; `delay` fixes the pause between characters,
`human = false` types without pauses.
"""
function type_text(p::Tab, text::AbstractString; human::Bool = true, delay = nothing)
    for c in text
        k = get(CHAR_KEYS, c, nothing)
        if k === nothing
            cdp(p, "Input.insertText", (; text = string(c)))
        elseif k.shift && p.modifiers & MODIFIER_BITS["Shift"] == 0
            key_down(p, "Shift")
            key_event(p, "keyDown", k)
            key_event(p, "keyUp", k)
            key_up(p, "Shift")
        else
            key_event(p, "keyDown", k)
            key_event(p, "keyUp", k)
        end
        pause = delay !== nothing ? Float64(delay) : human ? typing_pause(p, c) : 0.0
        pause > 0 && sleep(pause)
    end
    return p
end
