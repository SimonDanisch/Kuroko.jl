# The Chrome DevTools Protocol over one websocket. A command goes out with an id
# and its answer comes back with the same id; everything without an id is an
# event. Pages are attached with `flatten = true`, so one socket carries the
# browser and all its pages, each command and event of a page tagged with the
# page's `sessionId`.
#
# Two tasks per connection: the reader hands answers to the command waiting for
# them, and puts events on a queue; the dispatcher calls the listeners. A
# listener that sends a command of its own therefore never blocks the answers.

"A command the browser refused or could not run."
struct CDPError <: Exception
    method::String
    code::Int
    message::String
end
Base.showerror(io::IO, e::CDPError) =
    print(io, "CDPError: ", e.method, " failed (", e.code, "): ", e.message)

"Something did not happen in time: an answer, an event, a page condition."
struct WaitTimeout <: Exception
    what::String
    seconds::Float64
end
Base.showerror(io::IO, e::WaitTimeout) =
    print(io, "WaitTimeout: ", e.what, " did not happen within ", e.seconds, " s")

"The connection to the browser is gone, for `reason`."
struct ConnectionClosed <: Exception
    reason::String
end
Base.showerror(io::IO, e::ConnectionClosed) = print(io, "ConnectionClosed: ", e.reason)

mutable struct Listener
    const method::String
    const session::Union{Nothing,String}   # nothing: events of every session
    const f::Function
    @atomic active::Bool                    # false once closed
end

mutable struct Connection
    url::String
    ws::HTTP.WebSockets.WebSocket
    lock::ReentrantLock              # next_id, pending, listeners, closed
    write_lock::ReentrantLock
    next_id::Int
    pending::Dict{Int,Channel{Any}}
    listeners::Vector{Listener}
    events::Channel{Any}
    closed::Union{Nothing,String}    # why it closed
end

Base.show(io::IO, c::Connection) =
    print(io, "Connection(", repr(c.url), c.closed === nothing ? "" : ", closed: $(c.closed)", ")")

"""
    Connection(url) -> Connection

Connect to a CDP websocket: a browser's (`ws://…/devtools/browser/…`), a
page's, or a Node inspector's.
"""
function Connection(url::AbstractString; max_message = 512 * 2^20)
    # Screenshots and screencast frames come as base64 in one message.
    ws = HTTP.WebSockets.open(String(url); maxframesize = max_message)
    c = Connection(String(url), ws, ReentrantLock(), ReentrantLock(), 0,
                   Dict{Int,Channel{Any}}(), Listener[], Channel{Any}(Inf), nothing)
    errormonitor(Threads.@spawn read_messages(c))
    errormonitor(Threads.@spawn dispatch_events(c))
    return c
end

Base.isopen(c::Connection) = @lock c.lock c.closed === nothing
Base.close(c::Connection) = (isopen(c) && close(c.ws); nothing)

function read_messages(c::Connection)
    reason = "the browser closed the connection"
    try
        while true
            msg = JSON.parse(HTTP.WebSockets.receive(c.ws))
            id = get(msg, "id", nothing)
            if id === nothing
                put!(c.events, msg)
            else
                ch = @lock c.lock pop!(c.pending, Int(id), nothing)
                ch === nothing || deliver!(ch, msg)
            end
        end
    catch e
        # The socket closing is how every connection ends; anything else is
        # kept as the reason and raised by the next command.
        e isa HTTP.WebSockets.WebSocketError || e isa EOFError || e isa Base.IOError ||
            (reason = sprint(showerror, e))
    finally
        pending = @lock c.lock begin
            c.closed = reason
            p = collect(values(c.pending)); empty!(c.pending); p
        end
        foreach(ch -> deliver!(ch, ConnectionClosed(reason)), pending)
        close(c.events)
    end
end

# Put `x` on `ch` unless whoever waited for it gave up: `take_within!` closes
# the channel when its time is up, and the answer may arrive just after.
function deliver!(ch::Channel, x)
    @lock ch isopen(ch) && put!(ch, x)
    return nothing
end

function dispatch_events(c::Connection)
    for msg in c.events
        method = msg["method"]
        session = get(msg, "sessionId", nothing)
        params = get(msg, "params", nothing)
        listeners = @lock c.lock begin
            filter!(l -> @atomic(l.active), c.listeners)
            filter(l -> l.method == method && (l.session === nothing || l.session == session), c.listeners)
        end
        for l in listeners
            # Closed by an earlier listener of the same event.
            @atomic(l.active) || continue
            try
                l.f(params)
            catch e
                @error "a CDP event listener failed" method exception = (e, catch_backtrace())
            end
        end
    end
end

"""
    cdp(target, method, params = nothing; timeout = 30) -> result

Send one CDP command and return its result. `target` is a [`Connection`](@ref),
a [`Browser`](@ref) or a [`Tab`](@ref) (whose session the command goes to).
`params` is anything JSON writes as an object: a `Dict` or a `NamedTuple`.
"""
function cdp(c::Connection, method::AbstractString, params = nothing;
             session::Union{Nothing,AbstractString} = nothing, timeout::Real = 30.0)
    ch = Channel{Any}(1)
    id = @lock c.lock begin
        c.closed === nothing || throw(ConnectionClosed(c.closed))
        c.next_id += 1
        c.pending[c.next_id] = ch
        c.next_id
    end
    msg = Dict{String,Any}("id" => id, "method" => method)
    params === nothing || (msg["params"] = params)
    session === nothing || (msg["sessionId"] = session)
    @lock c.write_lock HTTP.WebSockets.send(c.ws, JSON.json(msg))
    reply = try
        take_within!(ch, timeout, method)
    finally
        @lock c.lock delete!(c.pending, id)
    end
    reply isa ConnectionClosed && throw(reply)
    err = get(reply, "error", nothing)
    err === nothing || throw(CDPError(method, Int(get(err, "code", 0)),
                                      string(get(err, "message", ""), " ", get(err, "data", ""))))
    return get(reply, "result", nothing)
end

# The next value of `ch`, or a `WaitTimeout` after `seconds`.
function take_within!(ch::Channel, seconds::Real, what::AbstractString)
    timer = Timer(_ -> close(ch, WaitTimeout(what, Float64(seconds))), seconds)
    try
        return take!(ch)
    finally
        close(timer)
    end
end

"""
    listen(f, target, method) -> Listener

Call `f(params)` for every `method` event of `target` (a connection, a browser
or a tab) until the returned listener is `close`d. `f` runs on the
connection's event task, one event at a time.
"""
function listen(f::Function, c::Connection, method::AbstractString; session = nothing)
    l = Listener(String(method), session === nothing ? nothing : String(session), f, true)
    @lock c.lock push!(c.listeners, l)
    return l
end

Base.close(l::Listener) = (@atomic l.active = false; nothing)

"""
    EventWaiter(target, method; match = params -> true)

Start collecting `method` events of `target` now, so an event that follows a
command is not missed: create it, send the command, then `wait` on it.
"""
struct EventWaiter
    listener::Listener
    events::Channel{Any}
    method::String
end

function EventWaiter(c::Connection, method::AbstractString; session = nothing, match = params -> true)
    events = Channel{Any}(Inf)
    l = listen(params -> match(params) && deliver!(events, params), c, method; session)
    return EventWaiter(l, events, String(method))
end

"The params of the next matching event, or a `WaitTimeout` after `timeout` seconds."
Base.wait(w::EventWaiter; timeout::Real = 30.0) = take_within!(w.events, timeout, "event $(w.method)")
Base.close(w::EventWaiter) = close(w.listener)
