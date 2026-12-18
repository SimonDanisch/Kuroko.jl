# The walkthrough steps played on a Makie figure (KurokoMakieExt).
using GLMakie, Kuroko, Test

@testset "Makie" begin
    fig = Figure(size = (640, 400))
    clicks = Observable(0)
    button = GLMakie.Button(fig[1, 1], label = "Click")
    on(_ -> clicks[] += 1, button.clicks)
    box = GLMakie.Textbox(fig[2, 1], placeholder = "Type here", width = 300)
    ax = GLMakie.Axis(fig[1:2, 2])
    lines!(ax, 1:10, 1:10)
    limits = ax.finallimits[]
    path = joinpath(mktempdir(), "makie.mp4")
    steps = [Caption("Hello Makie"), Wait(0.5),
             Click(button), Wait(0.3), LeftClick(),     # closer than 0.2 s is a double click
             Click(box), TypeText("typed"), KeyPress("Control+a"), KeyPress("Delete"),
             TypeText("kept"), KeyPress("Enter"),
             Caption(nothing),
             Lazy(fig -> MouseTo(relative_pos(ax, (0.5, 0.5)))), Scroll(-300), Wait(0.2)]
    @test screencast(fig, path, steps; fps = 30) == path
    @test clicks[] == 2
    @test box.stored_string[] == "kept"        # Control+a selected "typed", Delete removed it
    @test ax.finallimits[] != limits            # the wheel zoomed the axis

    # The caption is drawn into the frames: dark, where the figure is white.
    frame = joinpath(mktempdir(), "frame.png")
    run(`$(Kuroko.FFMPEG_jll.ffmpeg()) -y -loglevel error -ss 0.2 -i $path -frames:v 1 $frame`)
    img = GLMakie.Makie.FileIO.load(frame)
    h, w = size(img)
    caption_row = img[round(Int, 0.87h), round(Int, 0.5w - 40):round(Int, 0.5w + 40)]
    @test count(c -> GLMakie.Makie.Colors.gray(GLMakie.Makie.Colors.Gray(c)) < 0.3, caption_row) > 40

    @test screencast(fig, path, [Wait(0.1)]) == path      # the same figure again, headless too
    @test_throws r"no touch screen" screencast(fig, path, [Tap((10, 10))])
    @test_throws r"a point \(x, y\)" screencast(fig, path, [MouseTo("#css")])
    @test_throws r"no Makie key" screencast(fig, path, [KeyPress("Hyper")])
end
