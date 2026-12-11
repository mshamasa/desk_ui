{
  description = "desk_ui: desktop utilities for Linux in Zig on dvui, starting with wifi-picker, a Wi-Fi dropdown for Waybar";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # nix run github:mshamasa/desk_ui
      packages = forAllSystems (pkgs: rec {
        desk-ui = pkgs.callPackage ./package.nix { };
        default = desk-ui;
      });

      # nix develop (or nix-shell, which reads shell.nix directly)
      devShells = forAllSystems (pkgs: {
        default = import ./shell.nix { inherit pkgs; };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}
