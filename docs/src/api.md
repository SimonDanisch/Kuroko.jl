# API

```@docs
Kuroko
```

## Browsers and tabs

```@docs
launch
Browser
Electron
Chromium
chromium_browsers
has_display
Tab
new_tab
attach
Base.close(::Tab)
Base.close(::Browser)
targets
goto
reload
set_viewport
add_init_script
remove_init_script
main_eval
```

## Reading the page

```@docs
snapshot
Snapshot
evaluate
wait_for
Screenshot
screenshot
Locator
inner_text
inner_texts
inner_html
input_value
attribute
bounding_box
isvisible
relative_pos
ConsoleMessage
console_messages
```

## Acting

```@docs
click
click_until
move_mouse
mouse_down
mouse_up
drag
drop_files
wheel
press
type_text
key_down
key_up
focus
scroll_into_view
Base.fill!(::Kuroko.AbstractLocator, ::AbstractString)
select_option
```

## Devices, passkeys, traces

```@docs
Device
phone
tablet
emulate
tap
swipe
add_authenticator
passkeys
remove_authenticator
trace
```

## Videos and walkthroughs

```@docs
screencast
Screencast
pause
resume
show_overlay
hide_overlay
caption
play
Interaction
MouseTo
LeftClick
RightClick
MiddleClick
LeftDown
LeftUp
Click
Drag
Scroll
TypeText
KeyPress
KeyDown
KeyUp
Tap
Swipe
Wait
Caption
Do
Lazy
```

## The protocol

```@docs
cdp
listen
EventWaiter
CDPError
WaitTimeout
ConnectionClosed
JSError
NavigationError
```
