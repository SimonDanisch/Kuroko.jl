# Elements of a page, by selector. A `Locator` is a query, not a handle: it
# finds its elements again every time it is used, so it stays good when the
# page re-renders them.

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
struct Locator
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

# Run the JS function `f(el, all)` on the element `l` means. Returns
# `(found, value)`: `found` is false when nothing matches.
function on_element(l::Locator, f::AbstractString)
    r = evaluate(l.tab, """(() => {
        const {all, one} = ($FIND_JS)($(query_json(l)));
        return one ? {found: true, value: ($f)(one, all)} : {found: false};
    })()""")
    return (r["found"], get(r, "value", nothing))
end

# The value, or an error naming what `l` was needed for.
function on_element!(l::Locator, f::AbstractString, purpose::AbstractString)
    found, value = on_element(l, f)
    found || error("can't $purpose $l: nothing matches it")
    return value
end

# How many elements `l` matches.
Base.length(l::Locator) = Int(evaluate(l.tab, "($FIND_JS)($(query_json(l))).all.length"))
Base.isempty(l::Locator) = !on_element(l, "el => true")[1]

"""
    inner_text(locator) -> Union{String,Nothing}

The text of the element as it is rendered (`innerText`), `nothing` when
nothing matches. Its siblings: `inner_html`, `input_value` (an input's
`value`), `attribute(locator, name)`, `bounding_box`, `isvisible`, and
`inner_texts` for every match.
"""
inner_text(l::Locator) = on_element(l, "el => el.innerText")[2]
inner_html(l::Locator) = on_element(l, "el => el.innerHTML")[2]
input_value(l::Locator) = on_element(l, "el => el.value ?? null")[2]
attribute(l::Locator, name::AbstractString) = on_element(l, "el => el.getAttribute($(JSON.json(name)))")[2]
inner_texts(l::Locator) = String.(evaluate(l.tab, "($FIND_JS)($(query_json(l))).all.map(e => e.innerText)"))

"Whether the element is rendered: it matches, it has a size, nothing hides it."
isvisible(l::Locator) = on_element(l, """el => {
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && el.checkVisibility({visibilityProperty: true, opacityProperty: true}); }""")[2] === true

"The element's box in viewport CSS pixels, `(; x, y, width, height)`, or `nothing`."
function bounding_box(l::Locator)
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
function relative_pos(l::Locator, (rx, ry))
    box = bounding_box(l)
    box === nothing && error("can't find a point in $l: nothing matches it")
    return (box.x + rx * box.width, box.y + ry * box.height)
end

"""
    evaluate(locator, js) -> value

Call the JavaScript function `js` with the element: `evaluate(tab["video"],
"el => el.paused")`.
"""
evaluate(l::Locator, js::AbstractString) = on_element!(l, js, "evaluate on")

"""
    point(tab, locator; human = true) -> (x, y)

Where a person would aim at the element: somewhere around its middle, or the
exact centre with `human = false`. An element off screen is scrolled into
view first. An error says why there is nothing to aim at: no match, no size,
or something else on top of the spot.
"""
function point(t::Tab, l::Locator; human::Bool = true)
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
    @eval $f(l::Locator; kwargs...) = $f(l.tab, l; kwargs...)
end

"""
    focus(locator)

Give the element the keyboard focus, as a script would.
"""
focus(l::Locator) = (on_element!(l, "el => { el.focus(); return true; }", "focus"); l)

"""
    scroll_into_view(locator)

Scroll the element to the middle of the view.
"""
scroll_into_view(l::Locator) =
    (on_element!(l, "el => { el.scrollIntoView({block: 'center', inline: 'center', behavior: 'instant'}); return true; }",
                 "scroll to"); l)

"""
    fill!(locator, text)

Replace the content of an input, a text area or an editable element with
`text`, at once: focus it, select what it holds and insert `text` as typing
would (the page gets the same `input` events). [`type_text`](@ref) types key
by key instead.
"""
function Base.fill!(l::Locator, text::AbstractString)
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
function select_option(l::Locator, choice::Union{AbstractString,Integer})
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
             timeout, what = "$l to be $state")
    return l
end

"""
    screenshot(locator; kwargs...) -> Vector{UInt8}
    screenshot(locator, path; kwargs...) -> path

An image of the element alone, scrolled into view first.
"""
function screenshot(l::Locator; format::AbstractString = "png", quality = nothing)
    r = on_element!(l, """el => {
        el.scrollIntoView({block: 'center', inline: 'center', behavior: 'instant'});
        const r = el.getBoundingClientRect();
        return [r.x + scrollX, r.y + scrollY, r.width, r.height]; }""", "take a picture of")
    r[3] > 0 && r[4] > 0 || error("can't take a picture of $l: it has no size")
    clip = Dict("x" => r[1], "y" => r[2], "width" => r[3], "height" => r[4], "scale" => 1)
    return screenshot(l.tab; format, quality, clip)
end
screenshot(l::Locator, path::AbstractString; kwargs...) = write_image(path, (; format) -> screenshot(l; format, kwargs...))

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
