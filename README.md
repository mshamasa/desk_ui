# desk_ui

Desktop utilities for Linux, in Zig on [dvui](https://github.com/david-vanderson/dvui). The first
is `wifi-picker`: a Wi-Fi dropdown that drops out of Waybar.

Linux only; no macOS or Windows. `wifi-picker` needs NetworkManager (with `nmcli`) and a Wayland
compositor with wlr-layer-shell (wlroots-based ones such as mango, sway, Hyprland; KDE).

## Install

**NixOS (flakes):** add this repository as an input of your system flake, and the package to your
packages:

```nix
# flake.nix
inputs.desk_ui.url = "github:mshamasa/desk_ui";

# configuration.nix (with `inputs` passed in through specialArgs)
environment.systemPackages = [ inputs.desk_ui.packages.${pkgs.stdenv.hostPlatform.system}.default ];
```

Or try it without installing: `nix run github:mshamasa/desk_ui`.

**Elsewhere:** with Zig 0.17, `wayland-scanner` and libwayland-client's headers installed,

```sh
zig build install -Doptimize=ReleaseSafe --prefix ~/.local    # → ~/.local/bin/wifi-picker
```

(with `~/.local/bin` on your `PATH`).

## Waybar

On the `network` module (`~/.config/waybar/config`, or `programs.waybar.settings` in home-manager):

```jsonc
"network": {
  // …
  "on-click": "wifi-picker"
}
```

Each click toggles the dropdown. The picker runs in the background only while the dropdown is up
(and to see a join through), logging to `$XDG_RUNTIME_DIR/desk_ui-wifi-picker.log`, or to the
terminal with `--foreground`. `wifi-picker --right N` sets how far the dropdown's right edge is
from the screen's (default 8). `wifi-picker --help` lists everything.

On mango, add to its config so its own layer animation does not run over the dropdown's:

```
layer_rule=no_animation:1,no_blur:1,layer_name:desk_ui\.wifi-picker
```

## Colours

Pick a preset — `desk` (the default), `tokyo-night`, `gruvbox-dark`, `catppuccin-mocha` — and
replace any of its colours, in `~/.config/desk_ui/theme.zon` (`$XDG_CONFIG_HOME/desk_ui/` if set),
which every desk_ui app reads:

```zig
.{
    .preset = "tokyo-night",
    // any of these, as "#rrggbb" or "#rrggbbaa"; the rest come from the preset
    .accent = "#ff9e64",
    // .base, .surface, .panel, .text, .text_dim, .on_accent, .danger
}
```

`--theme NAME` (a preset) or `--theme FILE` (a theme file elsewhere) overrides it for one run:
`"on-click": "wifi-picker --theme gruvbox-dark"`. A mistake in the file is reported when the picker
starts, and the default is used.

## Develop

```
packages/
  dbus/         a small D-Bus client for the system bus (the transport only)
  netwifi/      Wi-Fi scan and join (NetworkManager via nmcli)
  ui_common/    the shared look: palette, style, theme, glass Popover, Spring, small widgets
  layershell/   a Wayland layer surface for an SDL window: how dropdowns drop out of a bar
apps/
  wifi-picker/  the Wi-Fi dropdown, designed in WIFI.md
package.nix     the Nix package (flake.nix builds it)
```

Each package has its own `build.zig.zon`, so it can be used on its own; `ui_common` takes the
consumer's dvui module (`ui_common.addImport("dvui", …)`).

On NixOS, `nix-shell` (or `nix develop`) gives you Zig 0.17, ZLS, `wayland-scanner` and the
libraries SDL loads at run time; the programs built in it find those from outside it too.

```sh
zig build                             # zig-out/bin/wifi-picker, zig-out/bin/wifi-picker-preview
zig build run-wifi-picker             # toggle the dropdown below the bar
zig build run-wifi-picker-preview     # the dropdown in a window, under a stand-in bar
zig build test                        # every test, UI tests included (no display needed)
zig build shots                       # PNGs of every state of the dropdown → zig-out/shots
nix build                             # the Nix package → ./result
```

`WIFI_PICKER_OPEN=1 zig-out/bin/wifi-picker-preview` starts with the dropdown open;
`WIFI_PICKER_THEME=<preset or file>` shows it in other colours.

## License

MIT; see [LICENSE](LICENSE). `packages/layershell/protocol/wlr-layer-shell-unstable-v1.xml` keeps
its own permissive license, in the file's header.
