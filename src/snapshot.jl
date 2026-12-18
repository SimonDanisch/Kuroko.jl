# A page as an agent reads it: the browser's accessibility tree (what a screen
# reader gets: roles, names, states, values) as an indented outline, each
# element with a ref to act on it. The browser computes the tree itself,
# without running a script in the page, so the page can't tell it was read.

"""
    Snapshot

A page's outline, from [`snapshot`](@ref). It prints as the outline;
`string(s)` is that text and `s.lines` its lines.
"""
struct Snapshot
    lines::Vector{String}
end

Base.show(io::IO, s::Snapshot) = join(io, s.lines, '\n')

# A run of text, and the element it sits in when that element has no role of
# its own (a `div` with a click handler): its ref makes the text clickable.
struct AXText
    text::String
    node::Union{Nothing,Int}
end

# One element of the outline and what it holds: elements and runs of text.
struct AXEntry
    node::JSON.Object{String,Any}
    children::Vector{Union{AXEntry,AXText}}
end

const AXItem = Union{AXEntry,AXText}

ax_role(n) = String(n["role"]["value"])
ax_name(n) = haskey(n, "name") ? string(something(get(n["name"], "value", ""), "")) : ""
ax_value(n) = haskey(n, "value") ? get(n["value"], "value", nothing) : nothing
ax_props(n) = Dict{String,Any}(String(p["name"]) => get(p["value"], "value", nothing) for p in get(n, "properties", ()))

# Roles that are drawing details, not content.
const UNLISTED_ROLES = ("InlineTextBox", "ListMarker", "LineBreak")
# Roles whose content is their value or name: an input's text is its value.
const LEAF_ROLES = ("textbox", "searchbox", "spinbutton", "slider", "img", "image", "progressbar", "meter")
# Containers that only group, and inline formatting: listed only when they
# have a name, their content read as part of what is around them.
const GROUP_ROLES = ("none", "generic", "presentation", "MenuListPopup", "LabelText", "superscript",
                     "subscript", "emphasis", "strong", "mark", "code", "time", "deletion", "insertion")
# Containers that say nothing when they hold nothing: left out when empty.
const CONTAINER_ROLES = ("list", "listitem", "group", "navigation", "region", "banner", "contentinfo",
                         "main", "complementary", "form", "search", "paragraph", "article", "section",
                         "Section", "figure", "table", "rowgroup", "row", "cell", "gridcell",
                         "LayoutTable", "LayoutTableRow", "LayoutTableCell", "DescriptionList",
                         "term", "definition", "blockquote", "Pre", "note", "toolbar")

# Whether the node is in the outline: always, or only when its box is on
# screen (`shown` holds those nodes' ids).
is_shown(::Nothing, n) = true
is_shown(shown::Set{Int}, n) = get(n, "backendDOMNodeId", nothing) in shown

# What node `n` adds to the outline: itself with its content, or only its
# content when it is ignored or a nameless group. A group that holds nothing
# but text lends that text its ref.
function ax_entries(n, byid, shown)
    role = ax_role(n)
    role in UNLISTED_ROLES && return AXItem[]
    role == "StaticText" && return is_shown(shown, n) ? AXItem[AXText(ax_name(n), nothing)] : AXItem[]
    kids = AXItem[]
    if !(role in LEAF_ROLES)
        for id in get(n, "childIds", ())
            child = get(byid, id, nothing)
            child === nothing || append!(kids, ax_entries(child, byid, shown))
        end
    end
    # A group one can focus (a `contenteditable`, a `tabindex`) is a control.
    plain_group = role in GROUP_ROLES && isempty(ax_name(n)) && get(ax_props(n), "focusable", false) !== true
    if get(n, "ignored", false) === true || plain_group
        node = get(n, "backendDOMNodeId", nothing)
        if node !== nothing && !isempty(kids) && all(k -> k isa AXText && k.node === nothing, kids)
            return AXItem[AXText(join((k.text for k in kids), " "), node)]
        end
        return kids
    end
    isempty(kids) && !is_shown(shown, n) && return AXItem[]
    empty_value = something(ax_value(n), "") == ""
    role in CONTAINER_ROLES && isempty(kids) && isempty(ax_name(n)) && empty_value && return AXItem[]
    return AXItem[AXEntry(n, kids)]
end

# The ids of the nodes whose box meets the viewport.
function on_screen_nodes(t::Tab)
    view = cdp(t, "Page.getLayoutMetrics")["cssVisualViewport"]
    x0, y0, w, h = view["pageX"], view["pageY"], view["clientWidth"], view["clientHeight"]
    doc = first(cdp(t, "DOMSnapshot.captureSnapshot", (; computedStyles = String[]))["documents"])
    ids = doc["nodes"]["backendNodeId"]
    shown = Set{Int}()
    for (i, (x, y, bw, bh)) in zip(doc["layout"]["nodeIndex"], doc["layout"]["bounds"])
        bw > 0 && bh > 0 && x < x0 + w && x + bw > x0 && y < y0 + h && y + bh > y0 && push!(shown, ids[i + 1])
    end
    return shown
end

# The states worth knowing to act on an element, as `snapshot` lists them.
function ax_states(role::String, props::Dict{String,Any})
    states = String[]
    role == "heading" && haskey(props, "level") && push!(states, "level=$(props["level"])")
    for key in ("checked", "pressed")
        v = get(props, key, "false")
        v == "true" ? push!(states, key) : v == "mixed" && push!(states, "$key=mixed")
    end
    expanded = get(props, "expanded", nothing)
    expanded === nothing || push!(states, expanded === true ? "expanded" : "collapsed")
    get(props, "editable", nothing) == "richtext" && get(props, "focusable", false) === true &&
        push!(states, "editable")
    for key in ("disabled", "selected", "focused", "required", "readonly", "modal")
        get(props, key, false) === true && push!(states, key)
    end
    get(props, "invalid", "false") == "false" || push!(states, "invalid")
    return states
end

clip(s::AbstractString, n::Integer) = length(s) <= n ? String(s) : string(first(s, n - 1), "…")

# Text runs next to each other read as one, unless one has a ref of its own.
function merge_texts(kids::Vector{AXItem})
    merged = AXItem[]
    for k in kids
        if k isa AXText
            t = strip(replace(k.text, r"\s+" => " "))
            isempty(t) && continue
            last = isempty(merged) ? nothing : merged[end]
            if k.node === nothing && last isa AXText && last.node === nothing
                merged[end] = AXText(string(last.text, " ", t), nothing)
            else
                push!(merged, AXText(t, k.node))
            end
        else
            push!(merged, k)
        end
    end
    return merged
end

# A label's text right next to the control it names only repeats that name
# (`<label>Email <input></label>` reads as `textbox "Email"`).
function without_labels(items::Vector{AXItem})
    name_at(i) = checkbounds(Bool, items, i) && items[i] isa AXEntry ? strip(ax_name(items[i].node)) : nothing
    repeats(i, k) = k isa AXText && k.node === nothing && (k.text == name_at(i - 1) || k.text == name_at(i + 1))
    return AXItem[k for (i, k) in enumerate(items) if !repeats(i, k)]
end

text_line(t::AXText, maxlength::Int) =
    "- text: " * clip(t.text, maxlength) * (t.node === nothing ? "" : " [ref=e$(t.node)]")

function render_outline!(lines::Vector{String}, e::AXEntry, depth::Int, hrefs::Dict{Int,String}, maxlength::Int)
    n = e.node
    role, name = ax_role(n), ax_name(n)
    line = "  "^depth * "- " * role
    isempty(name) || (line *= " " * JSON.json(clip(strip(name), maxlength)))
    for state in ax_states(role, ax_props(n))
        line *= " [$state]"
    end
    node = get(n, "backendDOMNodeId", nothing)
    node !== nothing && haskey(hrefs, node) && (line *= " [href=$(clip(hrefs[node], maxlength))]")
    node === nothing || (line *= " [ref=e$node]")
    # Text that only repeats (part of) the name or the value says nothing new.
    value = ax_value(n)
    said = filter(!isempty, [strip(name), strip(string(something(value, "")))])
    kids = filter(k -> !(k isa AXText && any(x -> occursin(k.text, x), said)), without_labels(merge_texts(e.children)))
    if value !== nothing && value != ""
        line *= ": " * clip(string(value), maxlength)
    elseif length(kids) == 1 && only(kids) isa AXText && only(kids).node === nothing
        line *= ": " * clip(only(kids).text, maxlength)
        empty!(kids)
    end
    isempty(kids) || (value === nothing || value == "") && (line *= ":")
    push!(lines, line)
    for k in kids
        k isa AXText ? push!(lines, "  "^(depth + 1) * text_line(k, maxlength)) :
                       render_outline!(lines, k, depth + 1, hrefs, maxlength)
    end
    return lines
end

# Where each link points, as the page wrote it, by backend node id. The
# accessibility tree leaves it out; the DOM tree has it.
function link_targets(t::Tab)
    hrefs = Dict{Int,String}()
    walk(node) = begin
        if get(node, "localName", "") == "a"
            attrs = get(node, "attributes", ())
            i = findfirst(==("href"), attrs[1:2:end])
            i === nothing || isempty(attrs[2i]) || (hrefs[node["backendNodeId"]] = String(attrs[2i]))
        end
        foreach(walk, get(node, "children", ()))
        foreach(walk, get(node, "shadowRoots", ()))
        haskey(node, "contentDocument") && walk(node["contentDocument"])
    end
    walk(cdp(t, "DOM.getDocument", (; depth = -1, pierce = true))["root"])
    return hrefs
end

"""
    snapshot(tab; viewport = false, maxlength = 200) -> Snapshot
    snapshot(locator; viewport = false, maxlength = 200) -> Snapshot

The page as a text outline of what it shows: each element's role, its name in
quotes, its states and a ref, then its value or text after a colon. The
second line says where the view is scrolled to on how big a page.

    page "Shop" https://shop.example/
    view 1280x800 at (0, 0) of 1280x2400
    - heading "Fruit" [level=1] [ref=e7]
    - textbox "Search" [focused] [ref=e10]: pears
    - button "Go" [ref=e13]
    - list [ref=e14]:
      - listitem [ref=e15]: Apples
      - listitem [ref=e16]:
        - checkbox [checked] [ref=e17]
        - text: Pears

`tab[ref = "e13"]` is that element, for every function that takes a
[`Locator`](@ref): `click(tab[ref = "e13"])`, `fill!(tab[ref = "e10"], "figs")`.
Refs stay good while the element is in the page; after the page changed, take
a new snapshot. A long page makes a long outline: `viewport = true` keeps
only what is on screen, as a person sees it (scroll with [`wheel`](@ref) to
see more; a closed list shows its value, `snapshot(tab[ref = ...])` its
options), a locator keeps that element's part, and `filter(contains("Cart"),
s.lines)` finds lines. Names
and texts longer than `maxlength` characters are cut (`inner_text` reads them
whole). It reads the browser's accessibility tree, which a page can't detect.
An element without a role of its own that holds only text (a clickable
`div`) appears as `text` with the ref of that element.
"""
function snapshot(t::Tab; maxlength::Integer = 200, viewport::Bool = false)
    shown = viewport ? on_screen_nodes(t) : nothing
    metrics = cdp(t, "Page.getLayoutMetrics")
    view, content = metrics["cssVisualViewport"], metrics["cssContentSize"]
    nodes = cdp(t, "Accessibility.getFullAXTree")["nodes"]
    byid = Dict(n["nodeId"] => n for n in nodes)
    root = nodes[findfirst(n -> !haskey(n, "parentId"), nodes)]
    url = something(get(ax_props(root), "url", nothing), "")
    px(v) = round(Int, v)
    lines = ["page " * JSON.json(ax_name(root)) * " " * clip(url, maxlength),
             "view $(px(view["clientWidth"]))x$(px(view["clientHeight"])) at ($(px(view["pageX"])), $(px(view["pageY"]))) " *
             "of $(px(content["width"]))x$(px(content["height"]))" * (viewport ? ", only what it shows" : "")]
    items = AXItem[]
    for id in get(root, "childIds", ())
        haskey(byid, id) && append!(items, ax_entries(byid[id], byid, shown))
    end
    return Snapshot(outline!(lines, t, items, Int(maxlength)))
end

function snapshot(l::AbstractLocator; maxlength::Integer = 200, viewport::Bool = false)
    node = backend_node(l)
    shown = viewport ? on_screen_nodes(l.tab) : nothing
    nodes = cdp(l.tab, "Accessibility.getFullAXTree")["nodes"]
    byid = Dict(n["nodeId"] => n for n in nodes)
    i = findfirst(n -> get(n, "backendDOMNodeId", nothing) == node, nodes)
    i === nothing && error("$l is not in the page's accessibility tree (hidden?)")
    return Snapshot(outline!(String[], l.tab, ax_entries(nodes[i], byid, shown), Int(maxlength)))
end

function outline!(lines::Vector{String}, t::Tab, entries, maxlength::Int)
    has_link(e) = e isa AXEntry && (ax_role(e.node) == "link" || any(has_link, e.children))
    hrefs = any(has_link, entries) ? link_targets(t) : Dict{Int,String}()
    for e in without_labels(merge_texts(collect(AXItem, entries)))
        e isa AXText ? push!(lines, text_line(e, maxlength)) : render_outline!(lines, e, 0, hrefs, maxlength)
    end
    return lines
end

# The browser's id for the element `l` means.
backend_node(r::RefLocator) = r.node
function backend_node(l::Locator)
    reply = in_world(l.tab, true) do context
        cdp(l.tab, "Runtime.evaluate", (; expression = "($FIND_JS)($(query_json(l))).one", returnByValue = false,
                                          contextId = context))
    end
    haskey(reply, "exceptionDetails") && throw(js_error(reply["exceptionDetails"]))
    object = get(reply["result"], "objectId", nothing)
    object === nothing && error("can't take a snapshot of $l: ", missing_reason(l))
    try
        return Int(cdp(l.tab, "DOM.describeNode", (; objectId = object))["node"]["backendNodeId"])
    finally
        cdp(l.tab, "Runtime.releaseObject", (; objectId = object))
    end
end
