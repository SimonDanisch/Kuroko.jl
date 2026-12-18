# Makie figures

The same steps play on a Makie figure, through Kuroko's Makie extension: the
figure's events are fed frame by frame on the video's clock, and the pointer
and captions are drawn onto each frame. Targets are points in the figure's
pixels, or blocks (their centre). [`relative_pos`](@ref) aims inside a block.

```@example makie
using GLMakie, Kuroko

fig = Figure(size = (640, 400))
clicks = Observable(0)
button = Makie.Button(fig[1, 1], label = lift(n -> "Clicked $n times", clicks))
on(_ -> clicks[] += 1, button.clicks)
box = Makie.Textbox(fig[2, 1], placeholder = "Type here", width = 300)
ax = Makie.Axis(fig[1:2, 2])
lines!(ax, 1:10, sin.(1:10))

steps = [
    Caption("Kuroko steps, played on a Makie figure"), Wait(0.8),
    Click(button), Wait(0.3), LeftClick(), Wait(0.3),
    Caption("Typing into a Textbox"),
    Click(box), TypeText("Hello Makie"), KeyPress("Enter"), Wait(0.5),
    Caption("The wheel zooms the axis"),
    Lazy(fig -> MouseTo(relative_pos(ax, (0.5, 0.5)))), Scroll(-300), Wait(0.8),
    Caption(nothing), Wait(0.3),
]
screencast(fig, "makie.mp4", steps)
nothing # hide
```

![The steps played on a Makie figure](makie.mp4)

Two clicks closer than Makie's double-click time count as a double click, so
the steps wait between them. `screencast(fig, ...)` records without a window;
`visible = true` shows it.
