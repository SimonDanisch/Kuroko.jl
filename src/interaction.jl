# A walkthrough as data: a list of steps that `play` performs on a tab. The
# names follow Makie's FakeInteraction (MouseTo, LeftClick, TypeText, ...), and
# Kuroko's Makie extension plays the same list on a figure, so one script can
# drive a web app and a Makie plot alike.

"""
    Interaction

A step of a walkthrough that [`play`](@ref) performs: [`MouseTo`](@ref),
[`LeftClick`](@ref), [`Click`](@ref), [`Drag`](@ref), [`Scroll`](@ref),
[`TypeText`](@ref), [`KeyPress`](@ref), [`Tap`](@ref), [`Swipe`](@ref),
[`Wait`](@ref), [`Caption`](@ref), [`Do`](@ref) and [`Lazy`](@ref).
"""
abstract type Interaction end

"Move the pointer to `target`, in `duration` seconds or as long as a person takes."
struct MouseTo{T} <: Interaction
    target::T
    duration::Union{Nothing,Float64}
end
MouseTo(target; duration::Union{Nothing,Real} = nothing) =
    MouseTo(target, duration === nothing ? nothing : Float64(duration))

"Click the left button where the pointer is."
struct LeftClick <: Interaction end
"Click the right button where the pointer is."
struct RightClick <: Interaction end
"Click the middle button where the pointer is."
struct MiddleClick <: Interaction end

"Press the left button where the pointer is, until [`LeftUp`](@ref)."
struct LeftDown <: Interaction end
"Release the left button."
struct LeftUp <: Interaction end

"Move to `target` and click it, `count` times in a row (2 for a double click)."
struct Click{T} <: Interaction
    target::T
    button::Symbol
    count::Int
end
Click(target; button::Symbol = :left, count::Integer = 1) = Click(target, button, Int(count))

"Press at `from`, move to `to` with the button held, release."
struct Drag{F,T} <: Interaction
    from::F
    to::T
    duration::Union{Nothing,Float64}
end
Drag(from, to; duration::Union{Nothing,Real} = nothing) =
    Drag(from, to, duration === nothing ? nothing : Float64(duration))

"Turn the mouse wheel by `dy` (and `dx`) pixels where the pointer is."
struct Scroll <: Interaction
    dy::Float64
    dx::Float64
end
Scroll(dy::Real; dx::Real = 0) = Scroll(Float64(dy), Float64(dx))

"Type `text`, `char_duration` seconds a character, or at a typist's pace."
struct TypeText <: Interaction
    text::String
    char_duration::Union{Nothing,Float64}
end
TypeText(text::AbstractString; char_duration::Union{Nothing,Real} = nothing) =
    TypeText(String(text), char_duration === nothing ? nothing : Float64(char_duration))

"Press a key or a combination and let go: `KeyPress(\"Enter\")`, `KeyPress(\"Control+s\")`."
struct KeyPress <: Interaction
    keys::String
end

"Press one key until [`KeyUp`](@ref): to hold a modifier across steps."
struct KeyDown <: Interaction
    key::String
end
"Release a key [`KeyDown`](@ref) pressed."
struct KeyUp <: Interaction
    key::String
end

"A finger's tap on `target`."
struct Tap{T} <: Interaction
    target::T
end

"A finger drawn from `from` to `to` (see [`swipe`](@ref))."
struct Swipe{F,T} <: Interaction
    from::F
    to::T
    fling::Bool
end
Swipe(from, to; fling::Bool = false) = Swipe(from, to, fling)

"Do nothing for `seconds`."
struct Wait <: Interaction
    seconds::Float64
end

"Show `text` as a caption (see [`caption`](@ref)); `Caption(nothing)` takes it away."
struct Caption <: Interaction
    text::Union{Nothing,String}
    seconds::Union{Nothing,Float64}
end
Caption(text::Union{Nothing,AbstractString}; seconds::Union{Nothing,Real} = nothing) =
    Caption(text === nothing ? nothing : String(text), seconds === nothing ? nothing : Float64(seconds))

"Call `f(tab)`: for anything the other steps don't do."
struct Do <: Interaction
    f::Function
end

"A step decided when its turn comes: `f(tab)` returns it (or a list of them), for targets known only then."
struct Lazy <: Interaction
    f::Function
end

"""
    play(tab, steps)

Perform the [`Interaction`](@ref)s in `steps` one after the other, as a person
would. With [`screencast`](@ref) it makes a walkthrough video:

    screencast(tab, "walkthrough.mp4") do
        play(tab, [Caption("Search for a package"), Click("#search"),
                   TypeText("Makie"), KeyPress("Enter"), Wait(1)])
    end
"""
play(t::Tab, steps::AbstractVector) = (foreach(s -> play(t, s), steps); t)

play(t::Tab, s::MouseTo) = move_mouse(t, s.target; duration = s.duration)
play(t::Tab, ::LeftClick) = click(t)
play(t::Tab, ::RightClick) = click(t; button = :right)
play(t::Tab, ::MiddleClick) = click(t; button = :middle)
play(t::Tab, ::LeftDown) = mouse_down(t)
play(t::Tab, ::LeftUp) = mouse_up(t)
play(t::Tab, s::Click) = click(t, s.target; button = s.button, count = s.count)
play(t::Tab, s::Drag) = drag(t, s.from, s.to; duration = s.duration)
play(t::Tab, s::Scroll) = wheel(t, s.dy; dx = s.dx)
play(t::Tab, s::TypeText) = type_text(t, s.text; delay = s.char_duration)
play(t::Tab, s::KeyPress) = press(t, s.keys)
play(t::Tab, s::KeyDown) = key_down(t, s.key)
play(t::Tab, s::KeyUp) = key_up(t, s.key)
play(t::Tab, s::Tap) = tap(t, s.target)
play(t::Tab, s::Swipe) = swipe(t, s.from, s.to; fling = s.fling)
play(t::Tab, s::Wait) = (sleep(s.seconds); t)
play(t::Tab, s::Caption) = caption(t, s.text; seconds = s.seconds)
play(t::Tab, s::Do) = (s.f(t); t)
play(t::Tab, s::Lazy) = play(t, s.f(t))

"""
    screencast(tab, path, steps; kwargs...) -> path

Record [`play`](@ref)ing `steps` on the tab to the video `path`.
"""
screencast(t::Tab, path::AbstractString, steps::AbstractVector; kwargs...) =
    screencast(() -> play(t, steps), t, path; kwargs...)
