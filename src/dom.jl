# Elements of a page, by selector or by a ref from a snapshot. A `Locator` is a
# query, not a handle: it finds its elements again every time it is used, so it
# stays good when the page re-renders them. A `RefLocator` is one element, by
# the browser's id for its node: it stays good as long as that node is in the
# page.

"An element (or elements) of a tab's page: a [`Locator`](@ref) or a ref from a [`snapshot`](@ref)."
abstract type AbstractLocator end

"""
    Locator

The elements of a tab's page that match a CSS selector, narrowed to those
whose text contains a string (or matches a `Regex`). Index a tab to make one:

    tab["#save"]                 # by CSS selector
    tab["button" => "Save"]      # buttons whose text contains "Save"
    tab["li" => r"^Total"]       # list items whose text starts with "Total"
    tab["li"][2]                 # the second list item

A text match is the innermost element that has the text, not every element
around it. Where one element is needed, a locator means its first visible
match (the first match if none is visible), or the one its index picks. It
finds its elements anew each time, so it stays good when the page re-renders.
Every input function takes one as its target: `click(tab["#save"])`.
"""
struct Locator <: AbstractLocator
    tab::Tab
    css::String
    text::Union{Nothing,String,Regex}
    index::Int                       # 0: the first visible match
end

Locator(t::Tab, css::AbstractString) = Locator(t, String(css), nothing, 0)
Locator(t::Tab, (css, text)::Pair{<:AbstractString,<:Union{AbstractString,Regex}}) =
    Locator(t, String(css), text isa Regex ? text : String(text), 0)

Base.getindex(t::Tab, css::AbstractString) = Locator(t, css)
Base.getindex(t::Tab, query::Pair) = Locator(t, query)
Base.getindex(l::Locator, i::Integer) = (i >= 1 || throw(BoundsError(l, i)); Locator(l.tab, l.css, l.text, Int(i)))

function Base.show(io::IO, l::Locator)
    print(io, "tab[", repr(l.css))
    l.text === nothing || print(io, " => ", repr(l.text))
    print(io, "]")
    l.index == 0 || print(io, "[", l.index, "]")
end

"""
    tab[ref = "e12"]

The element a [`snapshot`](@ref) lists with `[ref=e12]`. It works wherever a
[`Locator`](@ref) does, for as long as the element stays in the page; after
the page changed it (a navigation, a re-render), take a new snapshot.
"""
struct RefLocator <: AbstractLocator
    tab::Tab
    node::Int                        # the browser's backend node id
end

Base.getindex(t::Tab; ref::Union{AbstractString,Integer}) = RefLocator(t, parse_ref(ref))
parse_ref(r::Integer) = Int(r)
function parse_ref(r::AbstractString)
    m = match(r"^(?:\[?ref=)?e(\d+)\]?$", strip(r))
    m === nothing && throw(ArgumentError("a ref is written like \"e12\", as `snapshot` lists it, not $(repr(r))"))
    return parse(Int, m[1])
end

Base.show(io::IO, r::RefLocator) = print(io, "tab[ref = \"e", r.node, "\"]")

# A Julia regex as JavaScript writes it.
function js_regex(r::Regex)
    flags = (r.compile_options & Base.PCRE.CASELESS != 0 ? "i" : "") *
            (r.compile_options & Base.PCRE.MULTILINE != 0 ? "m" : "") *
            (r.compile_options & Base.PCRE.DOTALL != 0 ? "s" : "")
    return Dict("source" => r.pattern, "flags" => flags)
end

query_json(l::Locator) = JSON.json(Dict("css" => l.css, "index" => l.index,
                                        "text" => l.text isa Regex ? js_regex(l.text) : l.text))

# In the page: the matches of a query, and the one element it means.
const FIND_JS = """
(q) => {
    let all = [...document.querySelectorAll(q.css)];
    if (q.text !== null) {
        const has = typeof q.text === 'string' ? (s => s.includes(q.text))
                  : (re => s => re.test(s))(new RegExp(q.text.source, q.text.flags));
        all = all.filter(e => has((e.innerText ?? e.textContent ?? '').trim()));
        all = all.filter(e => !all.some(o => o !== e && e.contains(o)));
    }
    const one = q.index > 0 ? all[q.index - 1] : (all.find(e => e.checkVisibility()) ?? all[0]);
    return {all, one};
}"""

# Run the JS function `f(el, all)` on the element `l` means, in Kuroko's
# isolated world unless `isolated = false`. Returns `(found, value)`: `found`
# is false when nothing matches.
function on_element(l::Locator, f::AbstractString; isolated::Bool = true)
    r = evaluate(l.tab, """(() => {
        const {all, one} = ($FIND_JS)($(query_json(l)));
        return one ? {found: true, value: ($f)(one, all)} : {found: false};
    })()"""; isolated)
    return (r["found"], get(r, "value", nothing))
end

# The element's handle in the world `context` (the page's when `nothing`), or
# `nothing` when it is gone.
function resolve_node(r::RefLocator, context::Union{Nothing,Int})
    params = Dict{String,Any}("backendNodeId" => r.node)
    context === nothing || (params["executionContextId"] = context)
    reply = try
        cdp(r.tab, "DOM.resolveNode", params)
    catch e
        # Removed from the page, or the page itself was replaced.
        e isa CDPError && occursin(r"^No node with given id|^Node with given id does not belong to the document", e.message) &&
            return nothing
        rethrow()
    end
    return String(reply["object"]["objectId"])
end

function on_element(r::RefLocator, f::AbstractString; isolated::Bool = true)
    object = in_world(context -> resolve_node(r, context), r.tab, isolated)
    object === nothing && return (false, nothing)
    try
        reply = cdp(r.tab, "Runtime.callFunctionOn",
                    (; objectId = object, functionDeclaration = "function () { return ($f)(this, [this]); }",
                       returnByValue = true, awaitPromise = true))
        haskey(reply, "exceptionDetails") && throw(js_error(reply["exceptionDetails"]))
        return (true, get(reply["result"], "value", nothing))
    finally
        cdp(r.tab, "Runtime.releaseObject", (; objectId = object))
    end
end

# Why `l` names no element.
missing_reason(::Locator) = "nothing matches it"
missing_reason(::RefLocator) = "it is no longer in the page (take a new snapshot)"

# The value, or an error naming what `l` was needed for.
function on_element!(l::AbstractLocator, f::AbstractString, purpose::AbstractString; isolated::Bool = true)
    found, value = on_element(l, f; isolated)
    found || error("can't $purpose $l: ", missing_reason(l))
    return value
end

# How many elements `l` matches.
Base.length(l::Locator) = Int(evaluate(l.tab, "($FIND_JS)($(query_json(l))).all.length"; isolated = true))
Base.isempty(l::AbstractLocator) = !on_element(l, "el => true")[1]

"""
    inner_text(locator) -> Union{String,Nothing}

The text of the element as it is rendered (`innerText`), `nothing` when
nothing matches.
"""
inner_text(l::AbstractLocator) = on_element(l, "el => el.innerText")[2]

"The element's HTML inside it (`innerHTML`), `nothing` when nothing matches."
inner_html(l::AbstractLocator) = on_element(l, "el => el.innerHTML")[2]

"The `value` of an input, select or textarea, `nothing` when nothing matches."
input_value(l::AbstractLocator) = on_element(l, "el => el.value ?? null")[2]

"The element's attribute `name`, `nothing` when it has none or nothing matches."
attribute(l::AbstractLocator, name::AbstractString) = on_element(l, "el => el.getAttribute($(JSON.json(name)))")[2]

"The rendered text of every element the locator matches."
inner_texts(l::Locator) = String.(evaluate(l.tab, "($FIND_JS)($(query_json(l))).all.map(e => e.innerText)"; isolated = true))

"Whether the element is rendered: it matches, it has a size, nothing hides it."
isvisible(l::AbstractLocator) = on_element(l, """el => {
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && el.checkVisibility({visibilityProperty: true, opacityProperty: true}); }""")[2] === true

"The element's box in viewport CSS pixels, `(; x, y, width, height)`, or `nothing`."
function bounding_box(l::AbstractLocator)
    found, r = on_element(l, "el => { const r = el.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; }")
    found || return nothing
    return (x = Float64(r[1]), y = Float64(r[2]), width = Float64(r[3]), height = Float64(r[4]))
end

"""
    relative_pos(target, (rx, ry)) -> (x, y)

A point inside a box, at fractions `rx`, `ry` of its width and height from
its origin: an element's (a [`Locator`](@ref)'s) box in a page, whose origin
is its top left corner, or a Makie block's, whose origin is its bottom left.

    click(tab, relative_pos(tab["#slider"], (0.8, 0.5)))
"""
function relative_pos(l::AbstractLocator, (rx, ry))
    box = bounding_box(l)
    box === nothing && error("can't find a point in $l: ", missing_reason(l))
    return (box.x + rx * box.width, box.y + ry * box.height)
end

"""
    evaluate(locator, js; isolated = false) -> value

Call the JavaScript function `js` with the element: `evaluate(tab["video"],
"el => el.paused")`. For `isolated` see [`evaluate(tab, js)`](@ref evaluate).
"""
evaluate(l::AbstractLocator, js::AbstractString; isolated::Bool = false) =
    on_element!(l, js, "evaluate on"; isolated)

"""
    point(tab, locator; human = true) -> (x, y)

Where a person would aim at the element: somewhere around its middle, or the
exact centre with `human = false`. An element off screen is scrolled into
view first. An error says why there is nothing to aim at: no match, no size,
or something else on top of the spot.
"""
function point(t::Tab, l::AbstractLocator; human::Bool = true)
    # A person aims at the middle and lands within its inner half.
    jitter() = human ? 0.25 * clamp(randn(t.rng), -1.0, 1.0) : 0.0
    jx, jy = jitter(), jitter()
    r = on_element!(l, """el => {
        let r = el.getBoundingClientRect();
        if (r.width === 0 || r.height === 0) return {error: 'it has no size (hidden?)'};
        if (r.bottom < 0 || r.top > innerHeight || r.right < 0 || r.left > innerWidth) {
            el.scrollIntoView({block: 'center', inline: 'center', behavior: 'instant'});
            r = el.getBoundingClientRect();
        }
        const x = r.x + r.width * (0.5 + $jx), y = r.y + r.height * (0.5 + $jy);
        const at = document.elementFromPoint(x, y);
        if (!at) return {error: 'its middle is outside the window'};
        if (at === el || el.contains(at)) return {x, y};
        const name = at.tagName.toLowerCase() + (at.id ? '#' + at.id : '') +
            (typeof at.className === 'string' && at.className.trim() ?
             '.' + at.className.trim().split(/\\s+/).join('.') : '');
        return {error: name + ' is on top of it at (' + Math.round(x) + ', ' + Math.round(y) + ')'};
    }""", "aim at")
    haskey(r, "error") && error("can't aim at $l: ", r["error"])
    return (Float64(r["x"]), Float64(r["y"]))
end

point(t::Tab, css::AbstractString; human::Bool = true) = point(t, t[css]; human)
point(t::Tab, query::Pair; human::Bool = true) = point(t, t[query]; human)

# A locator knows its tab: `click(tab["#save"])` is `click(tab, tab["#save"])`.
for f in (:click, :move_mouse, :tap)
    @eval $f(l::AbstractLocator; kwargs...) = $f(l.tab, l; kwargs...)
end

"""
    focus(locator)

Give the element the keyboard focus, as a script would.
"""
focus(l::AbstractLocator) = (on_element!(l, "el => { el.focus(); return true; }", "focus"); l)

"""
    scroll_into_view(locator)

Scroll the element to the middle of the view.
"""
scroll_into_view(l::AbstractLocator) =
    (on_element!(l, "el => { el.scrollIntoView({block: 'center', inline: 'center', behavior: 'instant'}); return true; }",
                 "scroll to"); l)

"""
    fill!(locator, text)

Replace the content of an input, a text area or an editable element with
`text`, at once: focus it, select what it holds and insert `text` as typing
would (the page gets the same `input` events). [`type_text`](@ref) types key
by key instead.
"""
function Base.fill!(l::AbstractLocator, text::AbstractString)
    ok = on_element!(l, """el => {
        el.focus();
        if (el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) { el.select(); return true; }
        if (!el.isContentEditable) return false;
        const r = document.createRange(); r.selectNodeContents(el);
        const s = getSelection(); s.removeAllRanges(); s.addRange(r);
        return true; }""", "fill")
    ok || error("can't fill $l: it is not an input, a text area or editable")
    isempty(text) ? press(l.tab, "Delete"; human = false) : cdp(l.tab, "Input.insertText", (; text))
    return l
end

"""
    select_option(locator, choice)

Choose an option of a `<select>`: by its value or its label, or by its
position (from 1). The page gets `input` and `change` events, as when a person
picks it from the list (the list itself is drawn by the system, out of reach).
"""
function select_option(l::AbstractLocator, choice::Union{AbstractString,Integer})
    c = choice isa Integer ? Int(choice) : String(choice)
    problem = on_element!(l, """el => {
        if (!(el instanceof HTMLSelectElement)) return 'it is not a <select>';
        const c = $(JSON.json(c)), opts = [...el.options];
        const i = typeof c === 'number' ? c - 1 : opts.findIndex(o => o.value === c || o.label === c);
        if (i < 0 || i >= opts.length) return 'it has no option ' + JSON.stringify(c);
        el.selectedIndex = i;
        el.dispatchEvent(new Event('input', {bubbles: true}));
        el.dispatchEvent(new Event('change', {bubbles: true}));
        return null; }""", "select an option of")
    problem === nothing || error("can't select $(repr(choice)) in $l: ", problem)
    return l
end

"""
    wait_for(locator; state = :visible, timeout = 10) -> locator

Wait until the element is `:visible`, `:attached` (in the page at all),
`:hidden` (absent or not rendered) or `:detached` (absent).
"""
function wait_for(l::Locator; state::Symbol = :visible, timeout::Real = 10.0)
    seen = "(one && (() => { const r = one.getBoundingClientRect(); return r.width > 0 && r.height > 0 && one.checkVisibility(); })())"
    test = state === :visible ? seen : state === :attached ? "!!one" : state === :hidden ? "!$seen" :
           state === :detached ? "!one" :
           throw(ArgumentError("state must be :visible, :attached, :hidden or :detached"))
    wait_for(l.tab, "(() => { const {one} = ($FIND_JS)($(query_json(l))); return $test; })()";
             timeout, isolated = true, what = "$l to be $state")
    return l
end

# A ref's element, as `wait_for` waits for it: there is no query to re-run in
# the page, so it asks again until the state holds.
function wait_for(r::RefLocator; state::Symbol = :visible, timeout::Real = 10.0)
    test = state === :visible ? () -> isvisible(r) : state === :attached ? () -> !isempty(r) :
           state === :hidden ? () -> !isvisible(r) : state === :detached ? () -> isempty(r) :
           throw(ArgumentError("state must be :visible, :attached, :hidden or :detached"))
    deadline = time() + timeout
    while !test()
        time() < deadline || throw(WaitTimeout("$r to be $state", Float64(timeout)))
        sleep(0.05)
    end
    return r
end

"""
    screenshot(locator; kwargs...) -> Screenshot
    screenshot(locator, path; kwargs...) -> path

An image of the element alone, scrolled into view first.
"""
function screenshot(l::AbstractLocator; format::AbstractString = "png", quality = nothing)
    r = on_element!(l, """el => {
        el.scrollIntoView({block: 'center', inline: 'center', behavior: 'instant'});
        const r = el.getBoundingClientRect();
        return [r.x + scrollX, r.y + scrollY, r.width, r.height]; }""", "take a picture of")
    r[3] > 0 && r[4] > 0 || error("can't take a picture of $l: it has no size")
    clip = Dict("x" => r[1], "y" => r[2], "width" => r[3], "height" => r[4], "scale" => 1)
    return screenshot(l.tab; format, quality, clip)
end
screenshot(l::AbstractLocator, path::AbstractString; kwargs...) = write_image(path, (; format) -> screenshot(l; format, kwargs...))

"""
    click_until(tab, target, predicate; timeout = 10, interval = 0.3) -> value

Click `target` again and again until the JavaScript expression `predicate` is
truthy, and return its value. For a control whose handler the page attaches
only after showing it: a click before that is lost.
"""
function click_until(t::Tab, target, predicate::AbstractString; timeout::Real = 10.0, interval::Real = 0.3)
    deadline = time() + timeout
    while true
        click(t, target; human = false)
        v = evaluate(t, predicate)
        v === nothing || v === false || return v
        time() + interval < deadline || throw(WaitTimeout("$(repr(predicate)) after clicking $(repr(target))", Float64(timeout)))
        sleep(interval)
    end
end
