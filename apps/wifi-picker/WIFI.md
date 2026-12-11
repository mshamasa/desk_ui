# Wi-Fi picker

The glass dropdown that the bar's Wi-Fi module opens: see the networks in range, pick one, type its
password if it needs one, join. The control is Waybar's own `network` module; its `on-click` runs
`wifi-picker`, which drops this out of the bar (*In the bar*, below). This file is the design: what
it looks like, how it moves, how it behaves, and where each part lives. Change the design here
first, then the code.

```
                                              ┌──────────────────┐
  desk_ui                                     │ ▂▄▆█  Home       │  ← the control
                                              └──────────────────┘
                              ╭───────────────────────────────────╮
                              │ Wi-Fi                          ⟳  │  ← header: rescan / spinner
                              │───────────────────────────────────│
                              │ ▂▄▆█  Home                   ✓ 🔒 │  ← active: accent, bold, check
                              │ ▂▄▆_  Cafe Guest                  │  ← open: no lock
                              │ ▂▄▆_  Studio 5G                 🔒 │  ← clicked: panel opens below
                              │  ╭─────────────────────────────╮  │
                              │  │ [••••••••            ]  👁  │  │  ← password, show/hide
                              │  │ That password didn't work.  │  │  ← after a failed try
                              │  │             [Cancel] [Join] │  │
                              │  ╰─────────────────────────────╯  │
                              │ ▂▄__  Office                    🔒 │
                              │ ▂___  Library                   🔒 │
                              ╰───────────────────────────────────╯
```

`zig build shots` renders every state of this to `zig-out/shots/` (made-up networks, no
clicking), including the opening and closing frame by frame. Look there after any change.
`wifi-picker-preview` shows it in a window, under a stand-in bar with a control of its own.

## In the bar

```jsonc
"network": { /* … */ "on-click": "…/zig-out/bin/wifi-picker" }
```

- **Each click toggles.** The `wifi-picker` that opens the dropdown goes on in the background
  (its own session; log in `$XDG_RUNTIME_DIR/desk_ui-wifi-picker.log`, `--foreground` to stay),
  listening on `$XDG_RUNTIME_DIR/desk_ui-wifi-picker.sock`; later ones hand it "toggle" and exit
  (~30 ms). The dropdown shows about 0.2 s after the click.
- **Nothing lingers.** Once the dropdown has closed, the picker exits, killing a scan still
  running. A join still running is seen through, out of sight (a failed one leaves a profile for
  netwifi to remove), then it exits. `--quit` exits at once.
- **A layer, not a window.** The dropdown is drawn on a Wayland layer surface (wlr-layer-shell):
  transparent, on the overlay layer, stretched over the screen *below* the bar (the compositor
  keeps it clear of the bar's exclusive zone), holding the keyboard while it is up. A click on it
  outside the panel closes the dropdown, as in any menu, and is not passed on.
- **Where.** Right-aligned, `--right N` logical pixels from the screen's right edge (default 8):
  Waybar does not tell a click's command where its module is. It grows out of a 140×30 rect just
  above the layer — standing in for the module — so it pulls down out of the bar.
- **The compositor's own layer animation** would run over ours: on mango,
  `layer_rule=no_animation:1,no_blur:1,layer_name:desk_ui\.wifi-picker` (the layer's namespace is
  `desk_ui.wifi-picker`).

## Flow

1. **The control** shows the network you are on: its signal bars and its name ("Not connected"
   if none). It fills from the system's last scan as soon as the app starts.
2. **Click it**: the dropdown springs open out of it, listing the last scan at once, and asks the
   radio for a fresh scan; the header's ⟳ turns into a spinner until the new list replaces it.
3. **Click a network**:
   - **open** or **saved** (the system has its password): joins straight away; a spinner shows
     on the row while it does.
   - **secured and new**: a password panel opens *under that row*, in place, so the list does not
     jump or hide behind a dialog. The field has focus; Enter or **Join** joins, **Cancel** or
     clicking the row again folds it away.
4. **Joined**: the row turns accent with a ✓, the control shows the new network, the panel goes.
5. **Failed**:
   - wrong password → the panel stays, the field keeps what was typed, a red line says so.
   - a saved password that stopped working → the panel opens for that network by itself.
   - out of range / timed out / anything else → a red line under the list, with the system's
     message when it gave one.
6. **Close**: click the control again, press Escape, or click anywhere outside (below the bar).

## Look

All the numbers live in `packages/ui_common/src/style.zig`; dvui's own widgets (buttons, text
fields) get them through `ui_common.theme.dark()`. The colours come from the user's palette
(`ui_common.Palette`: a preset — desk, tokyo-night, gruvbox-dark, catppuccin-mocha — with any colour
replaced, from `~/.config/desk_ui/theme.zon` or `--theme`); the hex values below are desk's. The
washes and hairlines are the palette's text colour, faint, so they suit any palette.
`zig build shots` renders the dropdown in each preset (`11-theme-*.png`).

| | |
|---|---|
| Panel | `glass_fill` (dark, ~70% opaque), 1px `glass_edge` hairline (white at ~9%), 12px corners, soft shadow below (`glassShadow`) |
| Rows | no fill; a 7px-round white wash (~6%) under the pointer; text never changes colour on hover |
| Active network | `accent` (#2fb387) bars and name, name bold, ✓ |
| Signal | four rising bars, lit by strength (≥75 / ≥50 / ≥25 / >0), the rest faint |
| Errors | `danger` (#e56b6f) text |
| Control | same wash as rows; stays lit while its dropdown is open |

**Translucency without blur.** The fill is see-through, but what is behind is not blurred (dvui
has no blur yet: see *Later*), so it stays opaque enough to keep text readable over a busy
background. The rows have no background of their own — the glass shows through between them.

## Motion

`packages/ui_common/src/Popover.zig`, on `Spring.zig`:

- **Grows out of the control.** The panel's rect is carried from the control's to its own on a
  damped spring, pinned at the control's right edge. Corners start fully round (the control's)
  and become the panel's 12px.
- **Swings a little past full size** and settles (open spring: 3.4 Hz, damping 0.62 — about
  200 ms). The swing grows the panel *away* from the control, never shifts it.
- **Content arrives second**: the panel fades in fast (first ~40% of the opening); the rows fade
  in over the back half, once there is room. Rows keep their full width while the panel grows
  and are cut off at its edge, never squeezed.
- **Closing** runs it backwards on a quicker spring with no swing (5.5 Hz, critically damped):
  overshooting on the way to nothing reads as a glitch.
- A spring keeps its speed when turned round, so closing mid-opening is smooth.

## Where things are

| | |
|---|---|
| `apps/wifi-picker/src/main.zig` | `wifi-picker`: the dropdown on a layer below the bar, toggled by each run |
| `apps/wifi-picker/src/instance.zig` | one picker per session: the socket later runs hand their command to |
| `apps/wifi-picker/src/preview.zig` | `wifi-picker-preview`: the same in a window |
| `apps/wifi-picker/src/window.zig` | the preview window's content: wallpaper, stand-in bar |
| `apps/wifi-picker/src/picker.zig` | the dropdown's content (this file's design), and the preview's control |
| `apps/wifi-picker/src/Wifi.zig` | scan/join on worker threads, state shared with the UI under a lock |
| `apps/wifi-picker/src/ui_test.zig` | the flow above, driven with injected clicks and keys |
| `apps/wifi-picker/src/shots.zig` | `zig build shots` |
| `packages/ui_common/` | the look (`style`, `theme`), `Popover`, `Spring`, `signalBars`, row options — for every app |
| `packages/netwifi/` | `scan` and `connect`: NetworkManager via `nmcli` (Linux only) |
| `packages/layershell/` | an SDL window's surface as a wlr-layer-shell layer (C glue over libwayland-client) |

Joining blocks for up to 30 s and a fresh scan for a few, so neither ever runs on the UI thread:
the UI asks (`picker.Actions`), `Wifi` runs it on a thread and wakes the window when it is done.

## Known limits (phase 1)

- **The password is passed to `nmcli` as an argument**, so for the moment it runs, other users on
  this machine can see it in the process list. Phase 2 (D-Bus) removes this.
- **"Saved" means a NetworkManager profile named like the SSID** (NetworkManager's default). A
  renamed profile reads as a new network and asks for its password.
- Hidden networks, enterprise (802.1X) networks, and turning Wi-Fi on/off are not handled.
- **Needs NetworkManager.** A system that runs plain iwd, wpa_supplicant or ConnMan instead gets
  "NetworkManager (nmcli) was not found." (see *Later*, 3).
- **Placed by `--right`**, not under the module itself: Waybar does not say where a click was.
- **The keyboard stays with the dropdown** while it is up, even after a click on another part of
  the bar (which the layer does not cover); Escape, a click below the bar, or the Wi-Fi module
  closes it.
- **Needs wlr-layer-shell** (not GNOME).

## Later

1. **D-Bus backend** for NetworkManager instead of `nmcli`: passwords never on a command line, a
   profile's real SSID, live updates (signal, connect/disconnect) instead of polling.
2. **Frost**: blur what is behind the panel, then drop the fill to ~35% opacity. Mango can blur
   layers itself (`blur_layer=1`), but blurs the whole layer, and ours covers the screen: the
   layer would have to shrink to the panel (and outside clicks be caught another way). Or a blur
   pass in dvui (Fizzy does this with a patched dvui: `deferRender`).
3. **iwd backend** (its D-Bus API, `net.connman.iwd`) for systems that run iwd without
   NetworkManager; `netwifi` uses whichever of the two is on the system bus.
4. **Under the module**: open below the module that was clicked (the pointer's position when the
   layer maps, or Waybar's module geometry), instead of a fixed `--right`.
5. Hidden networks ("Other…"), Wi-Fi on/off switch, "Forget this network", keyboard navigation of
   the rows with arrow keys.
