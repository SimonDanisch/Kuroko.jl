# Walkthrough videos

A walkthrough is a list of steps that [`play`](@ref) performs on a tab. Recorded
with [`screencast`](@ref), the video shows a drawn pointer, the keys pressed
and captions, over the page as it reacts. The video below is recorded while
this page is built.

```@example walk
using Kuroko
demo = "file://" * pkgdir(Kuroko, "docs", "src", "assets", "demo.html")

steps = [
    Caption("Signing up, recorded headless"), Wait(1.0),
    Click("#name"), TypeText("Ada Lovelace"),
    Caption("Tab moves to the next field"),
    KeyPress("Tab"), TypeText("ada@example.org"), Wait(0.4),
    Caption("A list, a checkbox and the button, found by its text"),
    Do(tab -> select_option(tab["#topic"], "Web apps")), Wait(0.4),
    Click("#weekly"), Wait(0.3),
    Click("button" => "Sign up"), Wait(1.2),
    Caption(nothing), Wait(0.5),
]

launch() do browser
    new_tab(browser; url = demo, viewport = (720, 560), seed = 7) do tab
        screencast(tab, "walkthrough.mp4", steps)
    end
end
nothing # hide
```

![A walkthrough of the sign-up form](walkthrough.mp4)

## Steps

| Step | Does |
|:--|:--|
| [`MouseTo`](@ref)`(target)` | moves the pointer, at a person's pace or in `duration` |
| [`Click`](@ref)`(target; count)` | moves there and clicks (`count = 2`: double click) |
| [`LeftClick`](@ref), [`RightClick`](@ref), [`LeftDown`](@ref), [`LeftUp`](@ref) | buttons where the pointer is |
| [`Drag`](@ref)`(from, to)` | presses, moves, releases |
| [`Scroll`](@ref)`(dy)` | turns the wheel |
| [`TypeText`](@ref)`(text)`, [`KeyPress`](@ref)`("Control+s")`, [`KeyDown`](@ref), [`KeyUp`](@ref) | the keyboard |
| [`Tap`](@ref), [`Swipe`](@ref) | a finger, on an emulated phone |
| [`Wait`](@ref)`(seconds)`, [`Caption`](@ref)`(text)` | pacing and narration |
| [`Do`](@ref)`(f)`, [`Lazy`](@ref)`(f)` | any code; a step computed when its turn comes |

A target is a CSS selector, a `selector => text` pair, a [`Locator`](@ref) or a
point. `new_tab(...; seed)` makes the motion repeat exactly, so a video comes
out the same each build.

## Recording code instead of steps

```julia
screencast(tab, "save.mp4") do
    caption(tab, "Saving a file")
    click(tab["#save"])
    wait_for(tab["#saved"])
end
```

[`pause`](@ref) cuts a wait out of the video. `.mp4`, `.webm`, `.mov`, `.mkv`
and `.gif` are written by the ffmpeg that comes with Kuroko.

Videos are made by the docs build, like this one, and published with the
site; they don't belong in the repository.
