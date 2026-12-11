# Dev shell: `nix-shell` (or `nix-shell --run 'zig build run-wifi-picker'`).
#
# SDL3 is compiled from source by the build, but at runtime it dlopens the display server and GPU
# libraries, which on NixOS are not on a default library path. Inside the shell LD_LIBRARY_PATH
# finds them; DESK_UI_RPATH has build.zig bake the same directories into the programs, so they also
# run from outside it (Waybar's on-click).
{
  pkgs ? import <nixpkgs> { },
}:

let
  runtimeLibs = with pkgs; [
    wayland
    libxkbcommon
    libdecor
    libx11
    libxcursor
    libxext
    libxfixes
    libxi
    libxrandr
    libxscrnsaver
    libGL
    vulkan-loader
    libpulseaudio
    alsa-lib
    dbus
    udev
  ];
  libPath = pkgs.lib.makeLibraryPath runtimeLibs;

  # ZLS only supports the Zig it was released with (an older one ignores build.zig, so imports
  # such as dvui go unresolved), and nixpkgs stops at 0.16: build 0.17.0 as its own flake does,
  # against its deps.nix, with this shell's Zig.
  zls_0_17 = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "zls";
    version = "0.17.0";
    src = pkgs.fetchFromGitHub {
      owner = "zigtools";
      repo = "zls";
      rev = finalAttrs.version;
      hash = "sha256-T9M+HveJagHY6EMvwpwlF9TrxmliefkuZ0NZ5Z1Ar90=";
    };
    nativeBuildInputs = [ pkgs.zig_0_17 ];
    dontInstall = true;
    configurePhase = ''
      export ZIG_GLOBAL_CACHE_DIR=$TEMP/.cache
    '';
    # A generic target (not this machine's CPU), as upstream builds it.
    buildPhase = ''
      zig build install \
        --system ${pkgs.callPackage "${finalAttrs.src}/deps.nix" { }} \
        -Dtarget=${pkgs.stdenv.hostPlatform.system} -Doptimize=ReleaseSafe \
        -Dversion-string=${finalAttrs.version} --color off --prefix $out
    '';
    meta.mainProgram = "zls";
  });
in
pkgs.mkShell {
  packages = with pkgs; [
    zig_0_17
    zls_0_17 # the language server, for editors started in this shell (direnv)
    pkg-config
    wayland # libwayland-client, for packages/layershell
    wayland-scanner # generates packages/layershell's protocol code
    networkmanager # nmcli, the Linux backend of packages/netwifi
  ];

  LD_LIBRARY_PATH = libPath;
  DESK_UI_RPATH = "${libPath}:/run/opengl-driver/lib";
}
