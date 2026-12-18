# Kuroko's walkthrough steps played on a Makie figure: the same list that
# drives a web app makes a video of a Makie app. A port of Makie's
# docs/fake_interaction.jl (`interaction_record`): the figure's events are fed
# frame by frame on a recording clock, and a cursor image is drawn onto each
# frame afterwards, so it never gets in the way of the figure's own picking.
# Captions are drawn the same way, their text rasterized with FreeType on the
# CPU: rendering it with the backend would take over the recording's screen.
module KurokoMakieExt

using Kuroko
using Kuroko: MouseTo, LeftClick, RightClick, MiddleClick, LeftDown, LeftUp, Click, Drag, Scroll,
              TypeText, KeyPress, KeyDown, KeyUp, Tap, Swipe, Wait, Caption, Do, Lazy
using Makie
using Makie: Keyboard, Mouse, FigureLike, Animations

# ── Targets ──────────────────────────────────────────────────────────────────

Kuroko.relative_pos(block::Makie.Block, rel) =
    Point2f(block.layoutobservables.computedbbox[].origin .+ rel .* block.layoutobservables.computedbbox[].widths)

# Where a target is, in the figure's pixels (from the bottom left).
makie_point(fig, p::Union{Tuple{Real,Real},Makie.VecTypes{2}}) = Point2f(p)
makie_point(fig, block::Makie.Block) = Kuroko.relative_pos(block, (0.5, 0.5))
makie_point(fig, target) =
    throw(ArgumentError("a Makie figure's target is a point (x, y) in its pixels or a block, not $(repr(target))"))

# ── Keys ─────────────────────────────────────────────────────────────────────

const NAMED_KEYS = Dict(
    "Enter" => Keyboard.enter, "Tab" => Keyboard.tab, "Backspace" => Keyboard.backspace,
    "Delete" => Keyboard.delete, "Escape" => Keyboard.escape, "Space" => Keyboard.space, " " => Keyboard.space,
    "ArrowLeft" => Keyboard.left, "ArrowRight" => Keyboard.right, "ArrowUp" => Keyboard.up,
    "ArrowDown" => Keyboard.down, "Home" => Keyboard.home, "End" => Keyboard._end,
    "PageUp" => Keyboard.page_up, "PageDown" => Keyboard.page_down, "Insert" => Keyboard.insert,
    "Shift" => Keyboard.left_shift, "Control" => Keyboard.left_control, "Alt" => Keyboard.left_alt,
    "Meta" => Keyboard.left_super, "-" => Keyboard.minus, "=" => Keyboard.equal, "," => Keyboard.comma,
    "." => Keyboard.period, "/" => Keyboard.slash, ";" => Keyboard.semicolon, "'" => Keyboard.apostrophe,
    "[" => Keyboard.left_bracket, "]" => Keyboard.right_bracket, "\\" => Keyboard.backslash,
    "`" => Keyboard.grave_accent)

# The Makie key a Kuroko key name ("Enter", "a", "F5") stands for.
function makie_key(name::AbstractString)
    haskey(NAMED_KEYS, name) && return NAMED_KEYS[name]
    if length(name) == 1
        c = lowercase(only(name))
        'a' <= c <= 'z' && return getproperty(Keyboard, Symbol(c))
        '0' <= c <= '9' && return getproperty(Keyboard, Symbol('_', c))
    end
    m = match(r"^F(\d{1,2})$", name)
    m === nothing || return getproperty(Keyboard, Symbol("f", m[1]))
    throw(ArgumentError("no Makie key for $(repr(name))"))
end

# ── Steps as Makie events ────────────────────────────────────────────────────
# A step either is one of the primitives below, or expands into them when its
# turn comes (so a `Lazy` or a block's position is read at that moment).

# A move to a point, resolved from a `MouseTo`'s target.
struct MoveTo
    target::Point2f
    duration::Union{Nothing,Float64}
end

# One key pressed and released.
struct Press
    key::Keyboard.Button
end

const BUTTON_CLICKS = Dict(:left => LeftClick(), :right => RightClick(), :middle => MiddleClick())

primitives(fig, s::MouseTo) = [MoveTo(makie_point(fig, s.target), s.duration)]
primitives(fig, s::Click) = [MoveTo(makie_point(fig, s.target), nothing); fill(BUTTON_CLICKS[s.button], s.count)]
primitives(fig, s::Drag) = [MoveTo(makie_point(fig, s.from), nothing), LeftDown(), MoveTo(makie_point(fig, s.to), s.duration), LeftUp()]
function primitives(fig, s::KeyPress)
    parts = endswith(s.keys, "++") ? [split(s.keys[1:end-2], '+'; keepempty = false); "+"] : split(s.keys, '+')
    mods = parts[1:end-1]
    return [[KeyDown(String(m)) for m in mods]; Press(makie_key(parts[end])); [KeyUp(String(m)) for m in reverse(mods)]]
end
primitives(fig, s::Lazy) = (r = s.f(fig); r isa AbstractVector ? collect(Any, r) : Any[r])
primitives(fig, s::Union{Tap,Swipe}) = throw(ArgumentError("a Makie figure has no touch screen: use MouseTo and LeftClick"))
primitives(fig, s) = nothing    # a primitive itself

duration(m::MoveTo, prev_position) = m.duration === nothing ? automatic_duration(m, prev_position) : m.duration
function automatic_duration(m::MoveTo, prev_position)
    dist = sqrt(+(((m.target .- prev_position) .^ 2)...))
    return 0.6 + dist / 1000 * 0.5
end
duration(w::Wait, _) = w.seconds
duration(::Union{LeftClick,RightClick,MiddleClick}, _) = 0.15
duration(::Union{LeftDown,LeftUp,KeyDown,KeyUp,Caption,Do}, _) = 0.0
duration(::Press, _) = 0.08
duration(::Scroll, _) = 0.1
duration(t::TypeText, _) = max(length(t.text) * char_duration(t), 0.05)

char_duration(t::TypeText) = something(t.char_duration, 0.06)

function mousepositions_frame(m::MoveTo, startpos, t)
    dur = duration(m, startpos)
    keyframe_from = Animations.Keyframe(0.0, Point2f(startpos))
    keyframe_to = Animations.Keyframe(dur, m.target)
    return [Animations.interpolate(Animations.saccadic(2), t, keyframe_from, keyframe_to)]
end
mousepositions_end(m::MoveTo, startpos) = [m.target]

mouseevents_start(::LeftClick) = [Makie.MouseButtonEvent(Mouse.left, Mouse.press)]
mouseevents_end(::LeftClick) = [Makie.MouseButtonEvent(Mouse.left, Mouse.release)]
mouseevents_start(::RightClick) = [Makie.MouseButtonEvent(Mouse.right, Mouse.press)]
mouseevents_end(::RightClick) = [Makie.MouseButtonEvent(Mouse.right, Mouse.release)]
mouseevents_start(::MiddleClick) = [Makie.MouseButtonEvent(Mouse.middle, Mouse.press)]
mouseevents_end(::MiddleClick) = [Makie.MouseButtonEvent(Mouse.middle, Mouse.release)]
mouseevents_start(::LeftDown) = [Makie.MouseButtonEvent(Mouse.left, Mouse.press)]
mouseevents_start(::LeftUp) = [Makie.MouseButtonEvent(Mouse.left, Mouse.release)]

keyboardevents_start(k::Press) = [Makie.KeyEvent(k.key, Keyboard.press)]
keyboardevents_end(k::Press) = [Makie.KeyEvent(k.key, Keyboard.release)]
keyboardevents_start(k::KeyDown) = [Makie.KeyEvent(makie_key(k.key), Keyboard.press)]
keyboardevents_start(k::KeyUp) = [Makie.KeyEvent(makie_key(k.key), Keyboard.release)]

# A wheel's notch is 100 pixels to a browser and 1 to Makie, which counts up
# as positive.
scrollevents_start(s::Scroll) = [(s.dx / 100, -s.dy / 100)]

function unicode_inputs_frame(t::TypeText, time, prev_time)
    chars = Char[]
    for (i, c) in enumerate(t.text)
        scheduled = (i - 0.5) * char_duration(t)
        if prev_time < scheduled <= time
            push!(chars, c)
        end
    end
    return chars
end

mouseevents_start(obj) = []
mouseevents_end(obj) = []
mouseevents_frame(obj, t) = []
mousepositions_start(obj, startpos) = []
mousepositions_end(obj, startpos) = []
mousepositions_frame(obj, startpos, t) = []
keyboardevents_start(obj) = []
keyboardevents_end(obj) = []
scrollevents_start(obj) = []
unicode_inputs_frame(obj, time, prev_time) = []

# What a step does once, when it starts, besides input.
start!(state, fig, t, ::Any) = nothing
start!(state, fig, t, d::Do) = (d.f(fig); nothing)
function start!(state, fig, t, c::Caption)
    state.caption = c.text === nothing ? nothing : caption_image(c.text, state.px_per_unit)
    state.caption_until = c.seconds === nothing ? Inf : t + c.seconds
    return nothing
end

# ── Drawing onto the frames ──────────────────────────────────────────────────

mutable struct Overlay
    px_per_unit::Float64
    caption::Union{Nothing,Matrix{Float32}}    # the text's coverage, rows top to bottom
    caption_until::Float64
end

function alpha_blend(fg::Makie.RGBA, bg::Makie.RGB)
    r = (fg.r * fg.alpha + bg.r * (1 - fg.alpha))
    g = (fg.g * fg.alpha + bg.g * (1 - fg.alpha))
    b = (fg.b * fg.alpha + bg.b * (1 - fg.alpha))
    return RGBf(r, g, b)
end

function recordframe_with_overlay!(io, cursor_pos, viewport, cursor_img, cursor_tip_frac, overlay, t)
    # `convert` is a no-op when the backend already hands over a dense Matrix
    # of the buffer's element type (GLMakie), and converts otherwise (CairoMakie).
    glnative = convert(Matrix{eltype(io.buffer)}, Makie.colorbuffer(io.screen, Makie.GLNative))
    # There may be a 1px padding for odd dimensions
    xdim, ydim = size(glnative)
    copy!(view(io.buffer, 1:xdim, 1:ydim), glnative)

    overlay.caption === nothing || t >= overlay.caption_until ||
        render_caption!(io.buffer, (xdim, ydim), overlay.caption, overlay.px_per_unit)
    render_cursor!(io.buffer, (xdim, ydim), cursor_pos, viewport, cursor_img, cursor_tip_frac)
    write(io.io, io.buffer)
    Makie.next_tick!(io.tick_controller)
    return
end

function render_cursor!(buffer, sz, cursor_pos, viewport, cursor_img, cursor_tip_frac)
    cursor_loc_idx = round.(Int, cursor_pos ./ viewport.widths .* sz) .- round.(Int, (1, -1) .* (cursor_tip_frac .* size(cursor_img)))
    for idx in CartesianIndices(cursor_img)
        image_idx = Tuple(idx) .* (1, -1) .+ cursor_loc_idx
        if all((1, 1) .<= image_idx .<= sz)
            px = buffer[image_idx...]
            cursor_px = cursor_img[idx]
            buffer[image_idx...] = alpha_blend(cursor_px, px)
        end
    end
    return
end

# The caption's box, as the browser overlay draws it: white text on a dark
# rounded box, centred near the bottom. `coverage` has its rows top to bottom;
# the frame buffer is x by y from the bottom.
function render_caption!(buffer, sz, coverage, px_per_unit; opacity = 0.88, box = RGBf(0.08, 0.08, 0.08))
    h, w = size(coverage)
    x0 = (sz[1] - w) ÷ 2
    y0 = round(Int, 0.07 * sz[2])
    r = 12 * px_per_unit
    for j in 1:w, i in 1:h
        x, y = x0 + j, y0 + h - i + 1
        (1 <= x <= sz[1] && 1 <= y <= sz[2]) || continue
        # Rounded corners: the distance past the corner's circle.
        cx, cy = clamp(j - 0.5, r, w - r), clamp(i - 0.5, r, h - r)
        a = opacity * clamp(r + 0.5 - hypot(j - 0.5 - cx, i - 0.5 - cy), 0, 1)
        a > 0 || continue
        c = coverage[i, j]
        color = RGBf(box.r + c * (1 - box.r), box.g + c * (1 - box.g), box.b + c * (1 - box.b))
        buffer[x, y] = alpha_blend(Makie.RGBA(color, a), buffer[x, y])
    end
    return
end

# The caption's text laid out on one line, as coverage (0 to 1) of a box with
# `padding` around it.
function caption_image(text::AbstractString, px_per_unit::Real; fontsize = 22, padding = (20, 12))
    font = Makie.to_font(Makie.theme(:fonts)[:regular][])
    glyphs = [Makie.FreeTypeAbstraction.renderface(font, c, round(Int, fontsize * px_per_unit)) for c in text]
    # A glyph's bitmap is x by y from its top; its bearing places it on the
    # baseline, its advance moves the pen.
    top = maximum(((_, e),) -> e.horizontal_bearing[2], glyphs; init = 0.0)
    bottom = maximum(((b, e),) -> size(b, 2) - e.horizontal_bearing[2], glyphs; init = 0.0)
    advance = sum(((_, e),) -> e.advance[1], glyphs; init = 0.0)
    padx, pady = round.(Int, padding .* px_per_unit)
    w, h = ceil(Int, advance) + 2padx, ceil(Int, top + bottom) + 2pady
    coverage = zeros(Float32, h, w)
    pen, baseline = Float64(padx), pady + top
    for (bitmap, e) in glyphs
        left = round(Int, pen + e.horizontal_bearing[1])
        up = round(Int, baseline - e.horizontal_bearing[2])
        for gy in axes(bitmap, 2), gx in axes(bitmap, 1)
            y, x = up + gy, left + gx
            (1 <= y <= h && 1 <= x <= w) || continue
            coverage[y, x] = max(coverage[y, x], bitmap[gx, gy] / 255.0f0)
        end
        pen += e.advance[1]
    end
    return coverage
end

# ── The recording ────────────────────────────────────────────────────────────

"""
    screencast(figlike, path, steps; fps = 60, px_per_unit = 2, update = true, visible = false, kwargs...)
    screencast(func, figlike, path, steps; kwargs...)

Record playing Kuroko's walkthrough `steps` ([`MouseTo`](@ref),
[`LeftClick`](@ref), [`TypeText`](@ref), [`Caption`](@ref), ...) on a Makie
figure to the video `path`, with a cursor and captions drawn on it. Targets
are points in the figure's pixels or blocks (their centre); see
[`relative_pos`](@ref). The video runs on its own clock, so it plays smoothly
however long each frame takes to render. `func(frame, t)` runs before each
frame. `visible = true` shows the window while recording. Other keywords go
to Makie's `record`.
"""
function Kuroko.screencast(func, figlike::FigureLike, filepath::AbstractString, events::AbstractVector;
                           fps = 60, px_per_unit = 2, update = true, visible = false, kwargs...)
    content_scene = Makie.get_scene(figlike)
    sz = content_scene.viewport[].widths
    cursor_position = Observable(sz ./ 2)
    content_scene.events.mouseposition[] = tuple(cursor_position[]...)
    if update
        Makie.update_state_before_display!(figlike)
    end

    if isempty(events)
        error("Event list is empty")
    end

    cursor_img = Makie.loadasset("cursor.png")'
    cursor_pressed_img = Makie.loadasset("cursor_pressed.png")'
    cursor_tip_frac = (0.3, 0.15)
    overlay = Overlay(px_per_unit, nothing, Inf)
    queue = collect(Any, events)

    # Makie's `record` without an iterator shows the window by default; on a
    # headless machine GLMakie refuses that for a figure recorded before.
    record(content_scene, filepath; framerate = fps, px_per_unit, visible, kwargs...) do io
        t = 0.0
        t_event = 0.0
        current_duration = 0.0

        i_frame = 1
        event_startposition = Point2f(content_scene.events.mouseposition[])

        while !isempty(queue)
            event = popfirst!(queue)
            expanded = primitives(figlike, event)
            if expanded !== nothing
                prepend!(queue, expanded)
                continue
            end

            t_event += current_duration # from previous
            event_startposition = Point2f(content_scene.events.mouseposition[])
            current_duration = duration(event, event_startposition)
            start!(overlay, figlike, t_event, event)

            mouseevents = mouseevents_start(event)
            for mouseevent in mouseevents
                content_scene.events.mousebutton[] = mouseevent
            end
            for keyevent in keyboardevents_start(event)
                content_scene.events.keyboardbutton[] = keyevent
            end
            for scroll in scrollevents_start(event)
                content_scene.events.scroll[] = scroll
            end
            mousepositions = mousepositions_start(event, event_startposition)
            for mouseposition in mousepositions
                content_scene.events.mouseposition[] = tuple(mouseposition...)
                cursor_position[] = mouseposition
            end

            prev_t_in_event = 0.0
            while t < t_event + current_duration
                t_in_event = t - t_event
                mouseevents = mouseevents_frame(event, t_in_event)
                for mouseevent in mouseevents
                    content_scene.events.mousebutton[] = mouseevent
                end
                mousepositions = mousepositions_frame(event, event_startposition, t_in_event)
                for mouseposition in mousepositions
                    content_scene.events.mouseposition[] = tuple(mouseposition...)
                    cursor_position[] = mouseposition
                end
                for c in unicode_inputs_frame(event, t_in_event, prev_t_in_event)
                    content_scene.events.unicode_input[] = c
                end
                prev_t_in_event = t_in_event

                func(i_frame, t)

                mouse_pressed = content_scene.events.mousebutton[].action === Makie.Mouse.press

                recordframe_with_overlay!(
                    io,
                    content_scene.events.mouseposition[],
                    content_scene.viewport[],
                    mouse_pressed ? cursor_pressed_img : cursor_img,
                    cursor_tip_frac,
                    overlay,
                    t
                )
                i_frame += 1
                t = i_frame / fps
            end

            mouseevents = mouseevents_end(event)
            for mouseevent in mouseevents
                content_scene.events.mousebutton[] = mouseevent
            end
            for keyevent in keyboardevents_end(event)
                content_scene.events.keyboardbutton[] = keyevent
            end
            mousepositions = mousepositions_end(event, event_startposition)
            for mouseposition in mousepositions
                content_scene.events.mouseposition[] = tuple(mouseposition...)
                cursor_position[] = mouseposition
            end
        end
        return
    end
    return filepath
end

Kuroko.screencast(figlike::FigureLike, filepath::AbstractString, events::AbstractVector; kwargs...) =
    Kuroko.screencast((args...) -> nothing, figlike, filepath, events; kwargs...)

end
