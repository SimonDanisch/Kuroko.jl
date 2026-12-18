# Videos of a tab. The browser's screencast sends a frame whenever the page
# changes, and only then; a pump writes the newest frame to ffmpeg at a steady
# rate, so the video runs on the wall clock: a still page stays on screen for
# as long as it stood still. A paused screencast writes nothing, so the pause
# is cut out of the video rather than frozen into it.

# ── The overlay ──────────────────────────────────────────────────────────────

overlay_message(t::Tab, msg) =
    evaluate(t, "document.dispatchEvent(new CustomEvent('kuroko:overlay', {detail: $(JSON.json(msg))})), true")

"""
    show_overlay(tab)

Draw the pointer, a finger, the keys pressed (shortcuts and named keys) and
[`caption`](@ref)s over the tab's page, now and in every page it loads, so a
[`screencast`](@ref) or a screenshot shows what a person would see happen. It
takes no input, so the page works as before. [`hide_overlay`](@ref) takes it off.
"""
function show_overlay(t::Tab)
    t.overlay === nothing || return t
    js = read(joinpath(@__DIR__, "overlay.js"), String)
    t.overlay = add_init_script(t, js)
    evaluate(t, js)
    x, y = t.mouse
    overlay_message(t, (; type = "cursor", x, y))
    return t
end

"""
    hide_overlay(tab)

Take the overlay [`show_overlay`](@ref) drew off the page, and out of the pages
the tab loads next.
"""
function hide_overlay(t::Tab)
    t.overlay === nothing && return t
    remove_init_script(t, t.overlay)
    t.overlay = nothing
    overlay_message(t, (; type = "remove"))
    return t
end

"""
    caption(tab, text; seconds = nothing)
    caption(tab, nothing)

Show `text` at the bottom of the page until the next caption, or for
`seconds`; `nothing` takes it away. Shows the overlay if it isn't yet.
"""
function caption(t::Tab, text::Union{Nothing,AbstractString}; seconds::Union{Nothing,Real} = nothing)
    show_overlay(t)
    overlay_message(t, (; type = "caption", text, seconds))
    return t
end

# ── Screencasts ──────────────────────────────────────────────────────────────

"""
    Screencast

A video of a tab being recorded, from [`screencast`](@ref). [`pause`](@ref)
and [`resume`](@ref) it; `close` finishes the file.
"""
mutable struct Screencast
    const tab::Tab
    const path::String
    const fps::Int
    const lock::ReentrantLock
    const first::Base.Event               # the first frame came
    const log::String                     # ffmpeg's output
    frame::Vector{UInt8}                  # the newest frame
    paused::Bool
    stopped::Bool
    frames::Int                           # written to the video
    listener::Union{Nothing,Listener}
    ffmpeg::Union{Nothing,Base.Process}
    pump::Union{Nothing,Task}
end

Base.show(io::IO, s::Screencast) =
    print(io, "Screencast(", repr(s.path), ", ", s.frames, " frames", s.stopped ? ", done" : s.paused ? ", paused" : "", ")")

# The ffmpeg arguments that write `path`, by its extension.
function encoder_args(path::AbstractString, crf::Integer)
    ext = lowercase(splitext(path)[2])
    if ext in (".mp4", ".mov", ".mkv")
        # x264 wants even sizes and 4:2:0 for players to show it.
        args = ["-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2,format=yuv420p", "-c:v", "libx264",
                "-preset", "medium", "-crf", string(crf)]
        ext == ".mkv" || append!(args, ["-movflags", "+faststart"])
        return args
    elseif ext == ".webm"
        # VP9's quality scale runs to 63; 31 looks as good as x264's 18.
        return ["-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2,format=yuv420p", "-c:v", "libvpx-vp9",
                "-crf", string(crf + 13), "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4"]
    elseif ext == ".gif"
        return ["-vf", "split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle"]
    end
    throw(ArgumentError("can't tell the video format from $(repr(path)): use .mp4, .mov, .mkv, .webm or .gif"))
end

"""
    screencast(tab, path; fps = 30, overlay = true, crf = 18, format = "png") -> Screencast
    screencast(f, tab, path; kwargs...) -> path

Record the tab to the video `path` (`.mp4`, `.mov`, `.mkv`, `.webm` or `.gif`) at `fps`
frames a second, until the `Screencast` is `close`d or `f()` returns.
`overlay` draws the pointer, touches, keys and captions ([`show_overlay`](@ref)).
`crf` is the quality (lower is better; 18 looks lossless), `format` the
frames' (`"png"` keeps text sharp, `"jpeg"` is lighter).

    screencast(tab, "demo.mp4") do
        caption(tab, "Saving a file")
        click(tab["#save"])
        sleep(1)
    end
"""
function screencast(t::Tab, path::AbstractString; fps::Integer = 30, overlay::Bool = true, crf::Integer = 18,
                    format::AbstractString = "png", quality::Integer = 92, timeout::Real = 10.0)
    format in ("png", "jpeg") || throw(ArgumentError("format must be \"png\" or \"jpeg\""))
    path = abspath(path)
    encoder = encoder_args(path, crf)
    mkpath(dirname(path))
    overlay && show_overlay(t)
    s = Screencast(t, path, fps, ReentrantLock(), Base.Event(), tempname() * "-ffmpeg.log",
                   UInt8[], false, false, 0, nothing, nothing, nothing)
    s.listener = listen(t, "Page.screencastFrame") do e
        @lock s.lock begin
            s.stopped && return
            s.frame = base64decode(e["data"])
        end
        notify(s.first)
        # Unanswered, the browser stops sending after a few frames.
        cdp(t, "Page.screencastFrameAck", (; sessionId = e["sessionId"]))
    end
    cdp(t, "Page.startScreencast", format == "png" ? (; format) : (; format, quality))
    # The browser sends the page as it is right away, then every change.
    got = timedwait(() -> s.first.set, timeout)
    if got !== :ok
        cdp(t, "Page.stopScreencast")
        close(s.listener)
        throw(WaitTimeout("the first screencast frame", Float64(timeout)))
    end
    decoder = format == "png" ? "png" : "mjpeg"
    cmd = `$(FFMPEG_jll.ffmpeg()) -y -loglevel error -f image2pipe -framerate $fps -c:v $decoder -i - $encoder $path`
    s.ffmpeg = open(pipeline(cmd; stdout = devnull, stderr = s.log), "w")
    s.pump = errormonitor(Threads.@spawn pump(s))
    return s
end

function screencast(f::Function, t::Tab, path::AbstractString; kwargs...)
    s = screencast(t, path; kwargs...)
    try
        f()
    finally
        close(s)
    end
    return s.path
end

# Write the newest frame every 1/fps seconds of unpaused wall time. Behind
# schedule (ffmpeg was slow to take one), it writes the frames it owes at once,
# so the video stays as long as the time it shows.
function pump(s::Screencast)
    t0 = time()
    n = 0
    while true
        frame, paused, stopped = @lock s.lock (s.frame, s.paused, s.stopped)
        stopped && return
        if paused
            sleep(1 / s.fps)
            t0 = time() - n / s.fps
            continue
        end
        write(s.ffmpeg, frame)
        n += 1
        s.frames = n
        sleep_until(t0 + n / s.fps)
    end
end

"""
    pause(screencast)
    pause(f, screencast)

Stop recording until [`resume`](@ref), or while `f()` runs: that time is cut
out of the video (it jumps from the last frame before to the first after), for
waits nobody wants to watch.
"""
pause(s::Screencast) = (@lock s.lock s.paused = true; s)

"Record again after [`pause`](@ref)."
resume(s::Screencast) = (@lock s.lock s.paused = false; s)

function pause(f::Function, s::Screencast)
    pause(s)
    try
        return f()
    finally
        resume(s)
    end
end

function Base.close(s::Screencast)
    @lock s.lock begin
        s.stopped && return s.path
        s.stopped = true
    end
    try
        wait(s.pump)
        close(s.ffmpeg.in)
        wait(s.ffmpeg)
        success(s.ffmpeg) || error("ffmpeg could not write $(s.path): ", read(s.log, String))
    finally
        close(s.listener)
        isopen(s.tab.browser) && cdp(s.tab, "Page.stopScreencast")
    end
    rm(s.log; force = true)
    return s.path
end
