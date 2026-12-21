// Kuroko's overlay: draws the pointer, a finger, the keys pressed and captions
// over the page, for screencasts. It follows the page's own input events, so
// it shows exactly what the page got. Nothing in it takes input
// (pointer-events: none), so hit tests see through it, and it lives in a
// shadow root, so the page's styles don't reach it. Julia talks to it
// through a `kuroko:overlay` event on the document.
(() => {
    const MARK = Symbol.for('kuroko.overlay');
    if (document[MARK]) return true;
    document[MARK] = true;

    const host = document.createElement('kuroko-overlay');
    host.style.cssText = 'all: initial; position: fixed; inset: 0; z-index: 2147483647; pointer-events: none;';
    const root = host.attachShadow({mode: 'open'});
    root.innerHTML = `<style>
        * { box-sizing: border-box; }
        .cursor { position: fixed; left: 0; top: 0; width: 28px; height: 28px; display: none;
                  filter: drop-shadow(1px 2px 2px rgba(0,0,0,.45)); transform-origin: 4.7px 1.75px;
                  transition: scale .08s ease; will-change: transform; }
        .cursor.down { scale: .82; }
        .ripple { position: fixed; width: 34px; height: 34px; margin: -17px 0 0 -17px; border-radius: 50%;
                  border: 2px solid rgba(80,160,255,.9); opacity: 0; pointer-events: none; }
        .ripple.go { animation: ripple .45s ease-out; }
        @keyframes ripple { from { opacity: .9; scale: .2; } to { opacity: 0; scale: 1; } }
        .finger { position: fixed; width: 44px; height: 44px; margin: -22px 0 0 -22px; border-radius: 50%;
                  background: rgba(255,255,255,.35); border: 2px solid rgba(40,40,40,.55);
                  box-shadow: 0 2px 6px rgba(0,0,0,.3); opacity: 0; transition: opacity .15s ease; }
        .finger.on { opacity: 1; }
        .keys { position: fixed; right: 24px; bottom: 24px; display: flex; gap: 6px; opacity: 0;
                transition: opacity .2s ease; }
        .keys.on { opacity: 1; }
        .key { font: 600 18px/1 system-ui, sans-serif; color: #fff; background: rgba(20,20,20,.85);
               border: 1px solid rgba(255,255,255,.25); border-radius: 8px; padding: 8px 12px; }
        .caption { position: fixed; left: 50%; bottom: 7%; translate: -50% 0; max-width: min(80%, 900px);
                   font: 500 22px/1.35 system-ui, sans-serif; color: #fff; text-align: center;
                   background: rgba(20,20,20,.85); border-radius: 12px; padding: 12px 20px;
                   box-shadow: 0 4px 16px rgba(0,0,0,.35); opacity: 0; transition: opacity .25s ease; }
        .caption.on { opacity: 1; }
    </style>
    <svg class="cursor" viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">
        <path d="M4 1.5 L4 19.5 L9.1 14.7 L12.6 22 L15.3 20.8 L11.8 13.7 L18.5 13.7 Z"
              fill="#fff" stroke="#1a1a1a" stroke-width="1.3" stroke-linejoin="round"/></svg>
    <div class="ripple"></div><div class="finger"></div>
    <div class="keys"></div><div class="caption"></div>`;
    const $ = (sel) => root.querySelector(sel);
    const cursor = $('.cursor'), ripple = $('.ripple'), finger = $('.finger'), keys = $('.keys'), caption = $('.caption');

    const place = (el, x, y) => { el.style.transform = `translate(${x}px, ${y}px)`; };
    // The arrow's tip is at (4.7, 1.75) of its 28 px box.
    const showCursor = (x, y) => { cursor.style.display = 'block'; place(cursor, x - 4.7, y - 1.75); };

    // The page's input, seen before the page sees it. `remove` undoes it all.
    const off = new AbortController();
    const observers = [];
    const opts = {capture: true, passive: true, signal: off.signal};
    addEventListener('pointermove', e => {
        if (e.pointerType === 'mouse') showCursor(e.clientX, e.clientY);
        else if (e.pointerType === 'touch') place(finger, e.clientX, e.clientY);
    }, opts);
    // During a drag and drop the page gets drag events instead of pointer ones.
    addEventListener('dragover', e => showCursor(e.clientX, e.clientY), opts);
    addEventListener('pointerdown', e => {
        if (e.pointerType === 'mouse') {
            showCursor(e.clientX, e.clientY);
            cursor.classList.add('down');
            ripple.style.left = e.clientX + 'px'; ripple.style.top = e.clientY + 'px';
            ripple.classList.remove('go'); void ripple.offsetWidth; ripple.classList.add('go');
        } else if (e.pointerType === 'touch') {
            place(finger, e.clientX, e.clientY);
            finger.classList.add('on');
        }
    }, opts);
    const up = e => {
        if (e.pointerType === 'mouse') cursor.classList.remove('down');
        else if (e.pointerType === 'touch') finger.classList.remove('on');
    };
    addEventListener('pointerup', up, opts);
    addEventListener('pointercancel', up, opts);
    for (const type of ['drop', 'dragend']) addEventListener(type, () => cursor.classList.remove('down'), opts);

    // Shortcuts and keys that move or confirm get a chip; what is typed shows
    // in the page itself.
    const NAMES = {Control: 'Ctrl', Meta: '⌘', Alt: 'Alt', Shift: 'Shift', Enter: '⏎ Enter', Escape: 'Esc',
                   Tab: '⇥ Tab', Backspace: '⌫', Delete: 'Del', ArrowLeft: '←', ArrowRight: '→',
                   ArrowUp: '↑', ArrowDown: '↓', PageUp: 'PgUp', PageDown: 'PgDn', Home: 'Home', End: 'End', ' ': 'Space'};
    let hideKeys = null, last = '', repeat = 0;
    addEventListener('keydown', e => {
        if (['Control', 'Meta', 'Alt', 'Shift'].includes(e.key)) return;
        const mods = [e.ctrlKey && 'Control', e.metaKey && 'Meta', e.altKey && 'Alt'].filter(Boolean);
        if (!mods.length && !(e.key in NAMES && e.key !== ' ')) return;
        if (mods.length && e.shiftKey) mods.push('Shift');
        const label = [...mods, e.key].map(k => NAMES[k] ?? (k.length === 1 ? k.toUpperCase() : k));
        const id = label.join('+');
        repeat = id === last && keys.classList.contains('on') ? repeat + 1 : 1;
        last = id;
        keys.replaceChildren(...label.map(text => Object.assign(document.createElement('span'), {className: 'key', textContent: text})));
        if (repeat > 1) keys.append(Object.assign(document.createElement('span'), {className: 'key', textContent: '×' + repeat}));
        keys.classList.add('on');
        clearTimeout(hideKeys);
        hideKeys = setTimeout(() => keys.classList.remove('on'), 1200);
    }, opts);

    let hideCaption = null;
    document.addEventListener('kuroko:overlay', e => {
        const m = e.detail;
        if (m.type === 'remove') {
            off.abort();
            observers.forEach(o => o.disconnect());
            clearTimeout(hideKeys); clearTimeout(hideCaption);
            host.remove();
            delete document[MARK];
            return;
        }
        if (m.type === 'caption') {
            clearTimeout(hideCaption);
            if (m.text === null) { caption.classList.remove('on'); return; }
            caption.textContent = m.text;
            caption.classList.add('on');
            if (m.seconds !== null) hideCaption = setTimeout(() => caption.classList.remove('on'), m.seconds * 1000);
        } else if (m.type === 'cursor') {
            showCursor(m.x, m.y);
        } else {
            console.error('Kuroko overlay: unknown message ' + JSON.stringify(m));
        }
    }, {signal: off.signal});

    // Mounted on the root element as soon as there is one (a script run for
    // a new document comes before it), and put back if the page removes it.
    let watched = null;
    const mount = () => {
        const html = document.documentElement;
        if (!html) return;
        if (host.parentNode !== html) html.append(host);
        if (watched !== html) { watched = html; watch(html); }
    };
    const watch = (node) => { const o = new MutationObserver(mount); o.observe(node, {childList: true}); observers.push(o); };
    watch(document);
    mount();
    return true;
})()
