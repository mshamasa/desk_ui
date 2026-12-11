# desk_ui

Desktop utilities for Linux, in Zig on [dvui](https://github.com/david-vanderson/dvui).

Linux only; no macOS or Windows. `netwifi` needs NetworkManager (with `nmcli`); `layershell` needs
a Wayland compositor with wlr-layer-shell (wlroots-based ones such as mango, sway, Hyprland; KDE).

```
packages/
  netwifi/      Wi-Fi scan and join (NetworkManager via nmcli)
  ui_common/    the shared look: style, theme, glass Popover, Spring, small widgets
  layershell/   a Wayland layer surface for an SDL window: how dropdowns drop out of a bar
apps/
  wifi-picker/  the Wi-Fi dropdown for Waybar, designed in WIFI.md
```

Each package has its own `build.zig.zon`, so it can be used on its own; `ui_common` takes the
consumer's dvui module (`ui_common.addImport("dvui", …)`).

## Build

Needs Zig 0.17, `wayland-scanner` and libwayland-client to build, and NetworkManager (with
`nmcli`) at run time for `netwifi`. On NixOS, `nix-shell` gives you all of it, and the programs
built in it find their libraries from outside it too (Waybar starts them there).

```sh
nix-shell
zig build                             # zig-out/bin/wifi-picker, zig-out/bin/wifi-picker-preview
zig build run-wifi-picker             # toggle the dropdown below the bar
zig build run-wifi-picker-preview     # the dropdown in a window, under a stand-in bar
zig build test                        # every test, UI tests included (no display needed)
zig build shots                       # PNGs of every state of the dropdown → zig-out/shots
```

`WIFI_PICKER_OPEN=1 zig-out/bin/wifi-picker-preview` starts with the dropdown open.

## Waybar

On the `network` module (`~/.config/waybar/config`, or `programs.waybar.settings` in home-manager):

```jsonc
"network": {
  // …
  "on-click": "/home/you/desk_ui/zig-out/bin/wifi-picker"
}
```

Each click toggles the dropdown. The picker runs in the background only while the dropdown is up
(and to see a join through), logging to `$XDG_RUNTIME_DIR/desk_ui-wifi-picker.log`, or to the
terminal with `--foreground`. `wifi-picker --right N` sets how far the dropdown's right edge is
from the screen's (default 8).

On mango, add to its config so its own layer animation does not run over the dropdown's:

```
layer_rule=no_animation:1,no_blur:1,layer_name:desk_ui\.wifi-picker
```

## License

MIT; see [LICENSE](LICENSE). `packages/layershell/protocol/wlr-layer-shell-unstable-v1.xml` keeps
its own permissive license, in the file's header.
