using Kuroko, Test
import HTTP

# The pages go over HTTP: a browser in a sandbox (a flatpak) can't read files
# outside its own folders.
function serve_pages(dir = joinpath(@__DIR__, "pages"))
    return HTTP.serve!("127.0.0.1", 0) do req
        file = joinpath(dir, lstrip(HTTP.URI(req.target).path, '/'))
        isfile(file) || return HTTP.Response(404)
        type = endswith(file, ".js") ? "text/javascript" : "text/html; charset=utf-8"
        return HTTP.Response(200, ["Content-Type" => type], read(file))
    end
end

log_of(p) = evaluate(p, "window.log")

# The size a PNG says it has, from its IHDR chunk.
png_size(bytes) = (ntoh(reinterpret(UInt32, bytes[17:20])[1]), ntoh(reinterpret(UInt32, bytes[21:24])[1]))

# Everything a browser must do, run against each kind of browser.
function browser_tests(browser, root)
    @testset "protocol" begin
        @test haskey(cdp(browser, "Browser.getVersion"), "product")
        err = try
            cdp(browser, "No.suchMethod")
        catch e
            e
        end
        @test err isa CDPError
        @test err.method == "No.suchMethod"
    end

    new_tab(browser; url = "$root/basic.html", viewport = (800, 600)) do p
        @testset "evaluate" begin
            @test evaluate(p, "1 + 1") == 2
            @test evaluate(p, "undefined") === nothing
            @test evaluate(p, "({a: [1, 'x']})") == Dict("a" => Any[1, "x"])
            @test evaluate(p, "new Promise(r => setTimeout(() => r('later'), 50))") == "later"
            err = try
                evaluate(p, "null.x")
            catch e
                e
            end
            @test err isa JSError
            @test occursin("TypeError", err.message)
        end

        @testset "wait_for" begin
            evaluate(p, "setTimeout(() => window.ready = 42, 200), true")
            @test wait_for(p, "window.ready") == 42
            err = try
                wait_for(p, "window.never", timeout = 0.3)
            catch e
                e
            end
            @test err isa WaitTimeout
            @test occursin("window.never", err.what)
            # The predicate's own error is part of the report.
            err = try
                wait_for(p, "nope.deeper", timeout = 0.3)
            catch e
                e
            end
            @test occursin("nope", err.what)
        end

        @testset "click: trusted, on a curve" begin
            click(p, "#button")
            log = log_of(p)
            @test length(log["clicks"]) == 1
            c = only(log["clicks"])
            @test c["trusted"]
            @test 100 <= c["x"] <= 220 && 100 <= c["y"] <= 140
            @test log["moves"] > 5                 # a path, not a jump
            evaluate(p, "log.moves = 0, true")
            click(p, (160, 120); human = false)
            @test log_of(p)["moves"] == 1          # a jump
            click(p, "#button"; count = 2, human = false)
            @test [c["detail"] for c in log_of(p)["clicks"]][end-1:end] == [1, 2]
        end

        @testset "aiming: what can't be clicked says why" begin
            @test_throws r"nothing matches" click(p, "#nope")
            @test_throws r"no size" click(p, "#hidden")
            @test_throws r"div#overlay is on top" click(p, "#covered")
        end

        @testset "scrolled into view" begin
            click(p, "#far")
            @test any(c -> get(c, "far", false) && c["trusted"], log_of(p)["clicks"])
            @test evaluate(p, "scrollY") > 1000
            evaluate(p, "scrollTo(0, 0), true")
        end

        @testset "typing" begin
            click(p, "#text")
            type_text(p, "Hi, Wörld!")
            @test evaluate(p, "document.getElementById('text').value") == "Hi, Wörld!"
            keys = log_of(p)["keys"]
            h = first(filter(k -> k["key"] == "H", keys))
            @test h["code"] == "KeyH" && h["shift"] && h["trusted"]
            press(p, "Enter")
            @test log_of(p)["submits"] == 1
            press(p, "Control+a")
            press(p, "Backspace")
            @test evaluate(p, "document.getElementById('text').value") == ""
            type_text(p, "fast"; human = false)
            @test evaluate(p, "document.getElementById('text').value") == "fast"
        end

        @testset "wheel" begin
            move_mouse(p, (400, 300))
            wheel(p, 300)
            wait_for(p, "scrollY > 0")
            wheels = log_of(p)["wheels"]
            @test length(wheels) == 3                 # three notches
            @test all(w -> w["trusted"], wheels)
            evaluate(p, "scrollTo(0, 0), true")
        end

        @testset "drag" begin
            drag(p, (150, 350), (450, 350))
            pad = log_of(p)["pad"]
            @test [e["type"] for e in pad] == ["pointerdown", "pointerup"]
            @test pad[1]["x"] ≈ 150 atol = 1
            @test pad[2]["x"] ≈ 450 atol = 1
            @test all(e -> e["trusted"], pad)
        end

        @testset "drag and drop" begin
            # Something draggable is carried by the browser's own drag and drop.
            drag(p, "#card", "#bin")
            dnd = log_of(p)["dnd"]
            types = [e["type"] for e in dnd]
            @test types[1:4] == ["dragstart", "dragenter", "dragover", "drop"]
            drop = dnd[4]
            @test drop["text"] == "the card" && drop["trusted"] && !drop["ctrl"]
            @test 600 <= drop["x"] <= 750 && 450 <= drop["y"] <= 530
            # With Control held, and without a person's pace.
            evaluate(p, "log.dnd.length = 0, true")
            key_down(p, "Control")
            drag(p, "#card", "#bin"; human = false)
            key_up(p, "Control")
            drops = filter(e -> e["type"] == "drop", log_of(p)["dnd"])
            @test length(drops) == 1 && drops[1]["ctrl"]
            # A pointer drag of something not draggable stays a pointer drag.
            evaluate(p, "log.pad.length = 0, true")
            drag(p, (150, 350), (450, 350); human = false)
            @test [e["type"] for e in log_of(p)["pad"]] == ["pointerdown", "pointerup"]
        end

        @testset "screenshot" begin
            png = screenshot(p)
            @test png.data[1:8] == UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
            @test png_size(png.data) == (800, 600)
            @test showable("image/png", png) && !showable("image/jpeg", png)    # shows as itself
            @test sprint(show, MIME"image/png"(), png) == String(copy(png.data))
            @test showable("image/jpeg", screenshot(p; format = "jpeg"))
            full = screenshot(p; full_page = true)
            @test png_size(full.data)[2] >= 3000
            path = screenshot(p, joinpath(mktempdir(), "shot.jpg"))
            @test read(path)[1:2] == UInt8[0xff, 0xd8]
        end

        @testset "navigation" begin
            goto(p, "data:text/html,<p id=x>two</p>")
            @test evaluate(p, "document.getElementById('x').textContent") == "two"
            goto(p, "data:text/html,<p id=x>two</p>#anchor")   # no load to wait for
            @test_throws NavigationError goto(p, "http://kuroko-test.invalid/")
            open_before = length(targets(browser))
            @test_throws NavigationError new_tab(browser; url = "http://kuroko-test.invalid/")
            @test length(targets(browser)) == open_before      # the failed tab is closed
            # A wait survives the page navigating away under it.
            goto(p, "$root/basic.html")
            evaluate(p, "setTimeout(() => location.href = '/two.html', 100), true")
            @test wait_for(p, "document.getElementById('y')?.textContent") == "three"
        end
    end

    @testset "WebGL" begin                         # Makie needs it, headless too
        new_tab(browser) do p
            @test evaluate(p, "!!document.createElement('canvas').getContext('webgl2')")
        end
    end

    @testset "pages" begin
        before = length(targets(browser))
        p = new_tab(browser)
        @test length(targets(browser)) == before + 1
        close(p)
        @test length(targets(browser)) == before
    end

    new_tab(browser; url = "$root/widgets.html", viewport = (800, 600), console = true) do tab
        locator_tests(tab)
        snapshot_tests(browser, root)
        person_tests(browser, root)
        console_tests(tab, browser)
        touch_tests(tab)
        overlay_tests(tab)
        @testset "interactions" begin
            reload(tab)
            play(tab, [MouseTo("#save"), LeftClick(), Click("#name"; count = 3),
                       TypeText("typed"; char_duration = 0), KeyPress("Shift+Home"), KeyPress("Delete"),
                       Lazy(t -> Click("button" => "Save")), Do(t -> evaluate(t, "window.done = true")),
                       Caption("Done"; seconds = 1), Wait(0.1)])
            @test evaluate(tab, "events.save") == 2
            @test input_value(tab["#name"]) == ""
            @test evaluate(tab, "window.done") == true
        end
        @testset "init scripts" begin
            id = add_init_script(tab, "window.early = document.readyState")
            reload(tab)
            @test evaluate(tab, "window.early") == "loading"     # before the page's scripts
            remove_init_script(tab, id)
            reload(tab)
            @test evaluate(tab, "window.early") === nothing
        end
        @testset "trace" begin
            events = trace(tab) do
                evaluate(tab, "document.body.style.width = '500px', document.body.offsetHeight")
            end
            @test any(e -> get(e, "name", "") == "Layout", events)
        end
    end
    # A passkey's site has to be a domain name: localhost, not 127.0.0.1.
    new_tab(browser; url = replace("$root/widgets.html", "127.0.0.1" => "localhost")) do tab
        passkey_tests(tab)
    end
end

# The outline an agent reads, and acting on what it lists.
function snapshot_tests(browser, root)
    @testset "snapshot and refs" begin
        new_tab(browser; url = "$root/widgets.html", viewport = (800, 600)) do tab
            s = snapshot(tab)
            @test s.lines[1] == "page \"\" $root/widgets.html"
            @test occursin(r"^view \d+x600 at \(0, 0\) of \d+x2520$", s.lines[2])
            ref(pattern) = tab[ref = match(r"\[ref=(e\d+)\]", s.lines[findfirst(contains(pattern), s.lines)])[1]]
            body = join(s.lines[3:end], '\n')
            @test occursin(r"^- list \[ref=e\d+\]:\n  - listitem \[ref=e\d+\]: Apples\n  - listitem \[ref=e\d+\]: Bananas ripe$"m, body)
            @test occursin(r"^- button \"Save\" \[ref=e\d+\]$"m, body)
            @test !occursin("Save hidden", body)                         # not rendered, not listed
            @test occursin(r"^- textbox \[ref=e\d+\]: old$"m, body)
            @test occursin(r"^- generic \[editable\] \[ref=e\d+\]: old text$"m, body)
            @test occursin(r"^- combobox \[collapsed\] \[ref=e\d+\]: Apple\n  - option \"Apple\" \[selected\]"m, body)
            @test occursin(r"^- text: Save \[ref=e\d+\]$"m, body)        # a span lends its text a ref

            click(ref("button \"Save\""); human = false)
            @test evaluate(tab, "events.save") == 1
            fill!(ref("textbox"), "new")
            @test input_value(tab["#name"]) == "new"
            select_option(ref("combobox"), "Banana")
            @test evaluate(tab, "events.changes") == ["b"]
            @test inner_text(ref("text: Save")) == "Save" && isvisible(ref("text: Save"))
            @test sprint(show, tab[ref = "e7"]) == "tab[ref = \"e7\"]" && tab[ref = "[ref=e7]"] == tab[ref = 7]
            @test_throws r"written like \"e12\"" tab[ref = "save"]

            # Part of the page: an element, or what is on screen.
            @test snapshot(tab["#list"]).lines[1] == s.lines[3]
            @test length(snapshot(tab["#list"]).lines) == 4
            evaluate(tab, "document.getElementById('later').style.cssText = 'margin-top: 2000px; height: 20px'; document.getElementById('later').innerHTML = '<button>Far</button>'; true")
            @test occursin("button \"Far\"", string(snapshot(tab)))
            @test !occursin("button \"Far\"", string(snapshot(tab; viewport = true)))
            on_screen = string(snapshot(tab; viewport = true))
            @test occursin(r"combobox \[collapsed\] \[ref=e\d+\]: Banana", on_screen) && !occursin("option", on_screen)
            @test occursin("option \"Banana\"", string(snapshot(tab["#fruit"])))     # its choices

            # A label's text is the control's name, not a line of its own; the
            # same words elsewhere stay.
            evaluate(tab, """document.body.insertAdjacentHTML('afterbegin',
                '<label>Email <input></label><label><input type="checkbox"> Weekly</label><p>Email</p>'); true""")
            labelled = string(snapshot(tab))
            @test occursin(r"^- textbox \"Email\" \[ref=e\d+\]\n- checkbox \"Weekly\" \[ref=e\d+\]\n- paragraph \[ref=e\d+\]: Email$"m, labelled)
            @test !occursin("text: Email", labelled) && !occursin("text: Weekly", labelled)

            # A ref outlives nothing: after the page changed, it says so.
            save = ref("button \"Save\"")
            reload(tab)
            @test isempty(save)
            @test_throws r"no longer in the page \(take a new snapshot\)" click(save)
            @test_throws WaitTimeout wait_for(save; timeout = 0.2)
            @test wait_for(save; state = :detached) === save
        end
    end
end

# What a page can tell about the browser and about Kuroko.
function person_tests(browser, root)
    @testset "a person's browser" begin
        new_tab(browser; url = "$root/widgets.html", viewport = (800, 600)) do tab
            @test evaluate(tab, "navigator.webdriver") == false
            # Recording the console is something a page can notice: only by
            # default where the pages are your own.
            if browser.kind isa Electron
                @test tab.console.recording
            else
                @test !tab.console.recording
                @test_throws r"does not record its console: open it with `console = true`" console_messages(tab)
            end
            ua = evaluate(tab, "navigator.userAgent")
            @test !occursin("Headless", ua)
            @test evaluate(tab, "new Promise(r => { const w = new Worker(URL.createObjectURL(new Blob(['postMessage(navigator.userAgent)']))); w.onmessage = e => r(e.data); })") == ua
            if browser.kind isa Chromium
                # The client hints still match what the browser is.
                @test !isempty(evaluate(tab, "navigator.userAgentData.brands"))
                # Workers too have the browser's name, the ones a tab doesn't own included.
                goto(tab, "$root/worker.html")
                seen = evaluate(tab, "window.seen")
                @test seen["sw"]["userAgent"] == ua && seen["shared"] == ua
                goto(tab, "$root/widgets.html")
                emulate(tab, phone()) do
                end
                @test evaluate(tab, "navigator.userAgent") == ua                # not back to HeadlessChrome
            end

            # The page watches who calls its DOM functions; Kuroko's own work
            # in the page happens where it can't see.
            evaluate(tab, """(() => { window.calls = 0;
                for (const [proto, name] of [[Document.prototype, 'querySelectorAll'], [Document.prototype, 'elementFromPoint'],
                                             [Element.prototype, 'getBoundingClientRect'], [Element.prototype, 'checkVisibility']]) {
                    const f = proto[name];
                    proto[name] = function (...a) { window.calls++; return f.apply(this, a); };
                } return true; })()""")
            @test inner_text(tab["li" => "Bananas"]) == "Bananas ripe" && length(tab["li"]) == 3
            @test isvisible(tab["#save"]) && bounding_box(tab["#save"]) !== nothing
            click(tab["#save"]); fill!(tab["#name"], "quiet"); wait_for(tab["#save"])
            s = snapshot(tab)
            click(tab[ref = match(r"button \"Save\" \[ref=(e\d+)\]", string(s))[1]])
            @test evaluate(tab, "[window.calls, events.save]") == [0, 2]
            @test evaluate(tab, "document.querySelectorAll('li').length, window.calls") == 1   # the page's own world
            @test evaluate(tab, "typeof window.events"; isolated = true) == "undefined"     # none of its variables
            @test evaluate(tab, "document.querySelectorAll('li').length"; isolated = true) == 3
            # The isolated world comes back after a navigation.
            reload(tab)
            @test evaluate(tab, "document.querySelectorAll('li').length"; isolated = true) == 3
            @test inner_text(tab["li"]) == "Apples"
        end
    end
end

function locator_tests(tab)
    @testset "locators" begin
        @test length(tab["li"]) == 3
        @test inner_texts(tab["li"]) == ["Apples", "Bananas ripe", "Total: 3"]
        @test inner_text(tab["li" => "Bananas"]) == "Bananas ripe"
        @test inner_text(tab["li" => r"^total"i]) == "Total: 3"
        @test inner_text(tab["li"][2]) == "Bananas ripe"
        @test sprint(show, tab["li" => "x"][2]) == "tab[\"li\" => \"x\"][2]"
        # The innermost element with the text, not the ones around it.
        @test evaluate(tab["*" => "Save"], "el => el.tagName") == "SPAN"
        @test length(tab["*" => "Save"]) == 3
        # One element means the first visible one.
        @test inner_text(tab["button" => "Save"]) == "Save"
        @test !isvisible(tab["button" => "Save hidden"])
        @test isvisible(tab["#save"])
        @test isempty(tab["#nope"]) && !isempty(tab["#save"])
        @test inner_text(tab["#nope"]) === nothing
        @test bounding_box(tab["#nope"]) === nothing
        @test attribute(tab["#data"], "data-x") == "42"
        @test evaluate(tab["#data"], "el => el.textContent") == "link"
        @test_throws r"nothing matches" evaluate(tab["#nope"], "el => 1")
        box = bounding_box(tab["#save"])
        @test box.width > 10 && box.height > 10
        @test png_size(screenshot(tab["#save"]).data) == (round(Int, box.width), round(Int, box.height))

        click(tab["button" => "Save"]; human = false)
        @test evaluate(tab, "events.save") == 1

        @test input_value(tab["#name"]) == "old"
        fill!(tab["#name"], "new")
        @test input_value(tab["#name"]) == "new"
        @test evaluate(tab, "events.inputs.at(-1)") == Dict("trusted" => true, "value" => "new")
        fill!(tab["#name"], "")
        @test input_value(tab["#name"]) == ""
        fill!(tab["#editable"], "fresh")
        @test inner_text(tab["#editable"]) == "fresh"
        @test_throws r"not an input" fill!(tab["#data"], "x")

        select_option(tab["#fruit"], "Banana")
        @test input_value(tab["#fruit"]) == "b"
        select_option(tab["#fruit"], 1)
        @test input_value(tab["#fruit"]) == "a"
        @test evaluate(tab, "events.changes") == ["b", "a"]
        @test_throws r"no option" select_option(tab["#fruit"], "Cherry")

        focus(tab["#name"])
        @test evaluate(tab, "document.activeElement.id") == "name"

        evaluate(tab, "setTimeout(() => later.innerHTML = '<p class=ready>ready</p>', 200), true")
        @test wait_for(tab["#later .ready"]) isa Locator
        evaluate(tab, "setTimeout(() => later.innerHTML = '', 200), true")
        wait_for(tab["#later .ready"]; state = :detached)
        @test isempty(tab["#later .ready"])
        err = try
            wait_for(tab["#never"]; timeout = 0.3)
        catch e
            e
        end
        @test err isa WaitTimeout && occursin("tab[\"#never\"] to be visible", err.what)

        # Clicks before the handler exists are lost; click_until keeps at it.
        @test click_until(tab, "#late", "window.armed") == true
    end
end

function console_tests(tab, browser)
    @testset "console" begin
        msgs = console_messages(tab)
        hello = only(filter(m -> startswith(m.text, "hello"), msgs))
        @test hello.text == "hello 42 Object" && hello.level == :log && hello.kind == :console
        @test endswith(hello.source, "widgets.html") && hello.line > 1
        @test endswith(hello.url, "widgets.html")
        @test [m.text for m in console_messages(tab; level = :warning)] == ["careful"]
        @test sprint(show, console_messages(tab; level = :warning)[1]) |> s -> startswith(s, "warning: careful (")
        @test isempty(console_messages(tab; level = :error))

        evaluate(tab, "setTimeout(() => { throw new Error('boom') }), Promise.reject(new Error('nope')), true")
        evaluate(tab, "fetch('/missing.json').catch(() => null), true")
        wait_for(tab, "true")
        sleep(0.3)
        errors = console_messages(tab; level = :error, clear = true)
        @test any(m -> m.kind == :exception && occursin("boom", m.text), errors)
        @test any(m -> m.kind == :exception && occursin("nope", m.text), errors)
        @test any(m -> m.kind == :browser && occursin("404", m.text), errors)
        @test isempty(console_messages(tab))           # cleared

        # A dialog nobody answers would stop the page.
        @test evaluate(tab, "confirm('sure?')") == false
        sleep(0.2)
        @test any(m -> m.kind == :dialog && m.text == "confirm: sure?", console_messages(tab))
        open_before = length(targets(browser))
        if browser.kind isa Electron
            @test_throws r"Electron dismisses" new_tab(browser; dialogs = :accept)
        else
            new_tab(browser; dialogs = :accept) do other
                @test evaluate(other, "confirm('sure?')") == true
            end
        end
        @test_throws r"dialogs must be :accept or :dismiss" new_tab(browser; dialogs = :yes)
        @test length(targets(browser)) == open_before        # nothing was left open
    end
end

function touch_tests(tab)
    @testset "phone and touch" begin
        # Headless too, a page sees the desktop a person has: a mouse that hovers.
        desktop = "[matchMedia('(hover: hover)').matches, matchMedia('(pointer: fine)').matches, navigator.maxTouchPoints]"
        @test evaluate(tab, desktop) == [true, true, 0]
        emulate(tab, phone()) do
            @test evaluate(tab, "innerWidth") == 390
            @test evaluate(tab, "matchMedia('(hover: none)').matches")
            @test evaluate(tab, "devicePixelRatio") == 3
            tap(tab, "#touchpad")
            @test evaluate(tab, "events.touches") == [Dict("type" => "touchstart", "trusted" => true),
                                                      Dict("type" => "touchend", "trusted" => true)]
            @test evaluate(tab, "events.pointers") == ["touch"]
            evaluate(tab, "scrollTo(0, 0), true")
            swipe(tab, (200, 700), (200, 300))
            sleep(0.2)
            @test 300 <= evaluate(tab, "scrollY") <= 500      # no fling carried it on
            evaluate(tab, "scrollTo(0, 0), true")
        end
        @test evaluate(tab, "innerWidth") != 390
        @test evaluate(tab, "[devicePixelRatio, navigator.maxTouchPoints]") == [1, 0]
        # Headless, the tab itself keeps reporting no hover (the browser found no
        # mouse); a new tab is a desktop again.
        new_tab(tab.browser) do other
            @test evaluate(other, desktop) == [true, true, 0]
        end
        set_viewport(tab, 800, 600)
    end
end

overlay_part(tab, part) =
    evaluate(tab, "document.querySelector('kuroko-overlay')?.shadowRoot.querySelector('$part')?.$(part == ".caption" ? "textContent" : "className")")

function overlay_tests(tab)
    @testset "overlay and screencast" begin
        show_overlay(tab)
        @test evaluate(tab, "document.querySelectorAll('kuroko-overlay').length") == 1
        click(tab, "#save")                            # the overlay takes no input
        @test evaluate(tab, "events.save") == 2
        caption(tab, "Hello there")
        @test overlay_part(tab, ".caption") == "Hello there"
        reload(tab)                                    # and comes back with the page
        @test evaluate(tab, "document.querySelectorAll('kuroko-overlay').length") == 1
        hide_overlay(tab)
        @test evaluate(tab, "document.querySelectorAll('kuroko-overlay').length") == 0
        reload(tab)
        @test evaluate(tab, "document.querySelectorAll('kuroko-overlay').length") == 0

        dir = mktempdir()
        path = screencast(tab, joinpath(dir, "walk.mp4"); fps = 30) do
            caption(tab, "A walk through")
            move_mouse(tab, (400, 300))
            click(tab, "#save")
            sleep(0.5)
        end
        @test isfile(path) && filesize(path) > 1000
        @test evaluate(tab, "document.querySelectorAll('kuroko-overlay').length") == 1
        s = screencast(tab, joinpath(dir, "paused.gif"); fps = 10)
        sleep(0.5)
        pause(s) do
            sleep(1.0)                                 # cut out of the video
        end
        sleep(0.5)
        close(s)
        @test 8 <= s.frames <= 13
        @test isfile(s.path)
        webm = screencast(() -> sleep(0.3), tab, joinpath(dir, "short.webm"))
        @test read(webm)[1:4] == UInt8[0x1a, 0x45, 0xdf, 0xa3]   # Matroska
        @test_throws ArgumentError screencast(tab, joinpath(dir, "x.avi"))
        hide_overlay(tab)
    end
end

function passkey_tests(tab)
    @testset "passkeys" begin
        id = add_authenticator(tab)
        ok = evaluate(tab, """navigator.credentials.create({publicKey: {
            challenge: new Uint8Array(16), rp: {id: 'localhost', name: 'Test'},
            user: {id: new Uint8Array([1, 2, 3]), name: 'ada', displayName: 'Ada'},
            pubKeyCredParams: [{type: 'public-key', alg: -7}],
            authenticatorSelection: {residentKey: 'required', userVerification: 'required'}}})
            .then(c => c.type)""")
        @test ok == "public-key"
        @test passkeys(tab, id) == [(site = "localhost", user = "ada")]
        remove_authenticator(tab, id)
    end
end

@testset "displays" begin
    # A display of its own wins; without one, the desktop session's, if any.
    withenv("DISPLAY" => ":99") do
        @test Kuroko.desktop_display() == Dict{String,String}()
    end
    withenv("DISPLAY" => nothing) do
        d = Kuroko.desktop_display()
        @test d === nothing || haskey(d, "DISPLAY")
    end
end

@testset "a browser that does not start says why" begin
    # What Edge and Chromium print on a CI runner whose AppArmor blocks their sandbox.
    log = joinpath(mktempdir(), "kuroko.log")
    write(log, "FATAL:sandbox/linux/suid/client/setuid_sandbox_host.cc:172] The SUID sandbox helper binary was found\n")
    @test occursin("kernel.apparmor_restrict_unprivileged_userns=0", Kuroko.sandbox_hint(log))
    write(log, "#12 0x55d16adfa842 content::ZygoteHostImpl::Init()\n")
    @test occursin("--no-sandbox", Kuroko.sandbox_hint(log))
    write(log, "bind() failed: Address already in use\n")
    @test Kuroko.sandbox_hint(log) == ""
    @test Kuroko.sandbox_hint(joinpath(dirname(log), "missing.log")) == ""
end

server = serve_pages()
root = "http://127.0.0.1:$(HTTP.port(server))"
try
    @testset "Kuroko" begin
        @testset "Electron" begin
            browser = launch(Electron())
            try
                @test browser.headless == !has_display()
                browser_tests(browser, root)
                @test main_eval(browser, "typeof electron.BrowserWindow") == "function"
            finally
                close(browser)
            end
            @test !process_running(browser.process)
            @test !isdir(browser.profile)              # the temporary profile is gone
        end

        found = chromium_browsers()
        if isempty(found)
            @info "no Chrome, Brave, Edge or Chromium installed: their tests are skipped"
        else
            @testset "$(kind.name)" for kind in found
                browser = launch(kind; headless = true)
                try
                    browser_tests(browser, root)
                finally
                    close(browser)
                end
                @test !process_running(browser.process)
            end
        end
    end
finally
    close(server)
end

# The Makie extension, where a Makie backend is at hand.
Base.find_package("GLMakie") === nothing || include("makie.jl")
