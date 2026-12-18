# What a page logs: its console calls, its uncaught errors, and what the browser
# itself reports about it (a failed request, a blocked script). Recorded in
# Julia as it happens, so it stays readable after the page reloaded or the tab
# closed. Recording needs the `Runtime` domain on, which a page can notice:
# `new_tab(...; console = false)` leaves it off.

const LEVELS = (:debug, :log, :info, :warning, :error)

"""
    ConsoleMessage

One line of a tab's console: `level` (`:debug`, `:log`, `:info`, `:warning`,
`:error`), `text`, where it came from (`source`, `line`), the page's `url` at
the time, and `kind`: `:console` (a `console.*` call), `:exception` (an
uncaught error or rejection), `:browser` (the browser's own report, such as a
failed request) or `:dialog` (an `alert`, `confirm` or `prompt` Kuroko answered).
"""
struct ConsoleMessage
    level::Symbol
    kind::Symbol
    text::String
    source::String
    line::Int
    url::String
    time::Float64
end

function Base.show(io::IO, m::ConsoleMessage)
    print(io, m.level, ": ", m.text)
    isempty(m.source) || print(io, " (", m.source, ":", m.line, ")")
end

struct ConsoleLog
    lock::ReentrantLock
    messages::Vector{ConsoleMessage}
    url::Base.RefValue{String}     # the page's address, for the messages' `url`
    recording::Bool                # the console itself, or only the dialogs
end
ConsoleLog(recording::Bool) = ConsoleLog(ReentrantLock(), ConsoleMessage[], Ref(""), recording)

Base.push!(log::ConsoleLog, m::ConsoleMessage) = (@lock log.lock push!(log.messages, m); log)

# A console argument as DevTools prints it: a string as is, anything else by
# its value or its description.
function remote_text(arg)
    haskey(arg, "value") && return arg["value"] isa AbstractString ? String(arg["value"]) : JSON.json(arg["value"])
    haskey(arg, "unserializableValue") && return String(arg["unserializableValue"])
    return String(get(arg, "description", get(arg, "type", "")))
end

# The first frame of a stack trace, as (source, line); lines count from 1.
function top_frame(trace)
    trace === nothing && return ("", 0)
    frames = get(trace, "callFrames", [])
    isempty(frames) && return ("", 0)
    return (String(frames[1]["url"]), Int(frames[1]["lineNumber"]) + 1)
end

function console_level(type::AbstractString)
    type in ("error", "assert") && return :error
    type == "warning" && return :warning
    type == "info" && return :info
    type == "debug" && return :debug
    return :log
end

browser_level(level::AbstractString) =
    level == "error" ? :error : level == "warning" ? :warning : level == "info" ? :info : :debug

function record_console!(t)
    log = t.console
    listen(t, "Runtime.consoleAPICalled") do e
        source, line = top_frame(get(e, "stackTrace", nothing))
        text = join((remote_text(a) for a in e["args"]), " ")
        push!(log, ConsoleMessage(console_level(e["type"]), :console, text, source, line, log.url[], time()))
    end
    listen(t, "Runtime.exceptionThrown") do e
        d = e["exceptionDetails"]
        ex = get(d, "exception", nothing)
        text = ex === nothing ? String(d["text"]) : String(get(ex, "description", remote_text(ex)))
        source, line = haskey(d, "stackTrace") ? top_frame(d["stackTrace"]) :
                       (String(get(d, "url", "")), Int(get(d, "lineNumber", -1)) + 1)
        push!(log, ConsoleMessage(:error, :exception, text, source, line, log.url[], time()))
    end
    listen(t, "Log.entryAdded") do e
        entry = e["entry"]
        push!(log, ConsoleMessage(browser_level(entry["level"]), :browser, String(entry["text"]),
                                  String(get(entry, "url", "")), Int(get(entry, "lineNumber", -1)) + 1,
                                  log.url[], time()))
    end
    listen(t, "Page.frameNavigated") do e
        haskey(e["frame"], "parentId") || (log.url[] = String(e["frame"]["url"]))
    end
    cdp(t, "Runtime.enable")
    cdp(t, "Log.enable")
    return t
end

"""
    console_messages(tab; level = :debug, clear = false) -> Vector{ConsoleMessage}

What the tab's pages logged at `level` or above (`:debug`, `:log`, `:info`,
`:warning`, `:error`), oldest first, for a tab that records its console (see
[`attach`](@ref)). `clear = true` also forgets everything
logged so far, so a test can check each step on its own:

    @test isempty(console_messages(tab; level = :warning, clear = true))
"""
function console_messages(t; level::Symbol = :debug, clear::Bool = false)
    level in LEVELS || throw(ArgumentError("level must be one of $(LEVELS)"))
    t.console.recording || error("$t does not record its console: open it with `console = true` ",
                                 "(which its pages can notice)")
    floor = findfirst(==(level), LEVELS)
    log = t.console
    return @lock log.lock begin
        found = filter(m -> findfirst(==(m.level), LEVELS) >= floor, log.messages)
        clear && empty!(log.messages)
        found
    end
end

# A page's `alert`, `confirm` and `prompt` wait for a person; nobody is there,
# so they are answered at once and logged. `check_dialogs` comes first, before
# a tab is opened or attached.
function answer_dialogs!(t, answer::Symbol)
    listen(t, "Page.javascriptDialogOpening") do e
        push!(t.console, ConsoleMessage(:info, :dialog, "$(e["type"]): $(e["message"])", "", 0,
                                        String(e["url"]), time()))
        answer_dialog(t.browser.kind, t, e, answer)
    end
    return t
end

check_dialogs(::Union{Nothing,Chromium}, answer::Symbol) =
    answer in (:accept, :dismiss) || throw(ArgumentError("dialogs must be :accept or :dismiss, not $(repr(answer))"))
# Electron's windows have dialogs off (they would open windows of their own):
# Electron answers each at once, as dismissed.
function check_dialogs(::Electron, answer::Symbol)
    check_dialogs(nothing, answer)
    answer === :dismiss || throw(ArgumentError("Electron dismisses dialogs itself: dialogs = :accept needs Chromium()"))
    return true
end

answer_dialog(::Electron, t, e, answer::Symbol) = nothing
function answer_dialog(::Union{Nothing,Chromium}, t, e, answer::Symbol)
    params = Dict{String,Any}("accept" => answer === :accept)
    answer === :accept && e["type"] == "prompt" && (params["promptText"] = get(e, "defaultPrompt", ""))
    # On a task of its own, so events go on meanwhile.
    errormonitor(Threads.@spawn cdp(t, "Page.handleJavaScriptDialog", params))
    return nothing
end
