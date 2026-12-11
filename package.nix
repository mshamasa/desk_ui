# desk_ui as a Nix package: `wifi-picker` (the Wi-Fi dropdown for Waybar). Built by flake.nix
# from this checkout; the same file, with `src` fetched from a release tag, is what a nixpkgs
# submission would carry.
{
  lib,
  stdenv,
  zig_0_17,
  runCommand,
  pkg-config,
  wayland,
  wayland-scanner,
  libxkbcommon,
  libGL,
  vulkan-loader,
  networkmanager,
  makeBinaryWrapper,
}:

let
  zig = zig_0_17;
  # SDL loads these at run time (dlopen) rather than linking them.
  runtimeLibs = [
    wayland
    libxkbcommon
    libGL
    vulkan-loader
  ];
in
stdenv.mkDerivation (finalAttrs: {
  pname = "desk-ui";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./build.zig
      ./build.zig.zon
      ./apps
      ./packages
    ];
  };

  # What the build needs of build.zig.zon (dvui, SDL's source, freetype, …), fetched ahead: the
  # build has no network. Not nixpkgs' `zig.fetchDeps`: its `zig build --fetch` skips lazy
  # dependencies, which is most of these (dvui's backend), and `--fetch=all` also tries ones nothing
  # here uses, some of which do not fetch. Running the build script fetches what it asks for.
  zigDeps =
    runCommand "${finalAttrs.pname}-${finalAttrs.version}-zig-deps"
      {
        inherit (finalAttrs) src;
        nativeBuildInputs = [ zig ];
        outputHashMode = "recursive";
        outputHash = "sha256-vnhGqC/VSpvJ5qUJUnecHv6ffz5JWxi8H69PbzTSpj4=";
      }
      ''
        export ZIG_GLOBAL_CACHE_DIR=$(mktemp -d)
        runHook unpackPhase
        cd $sourceRoot
        zig build --help > /dev/null
        mv $ZIG_GLOBAL_CACHE_DIR/p $out
      '';

  nativeBuildInputs = [
    zig
    pkg-config
    wayland-scanner
    makeBinaryWrapper
  ];

  buildInputs = [ wayland ];

  postConfigure = ''
    ln -s ${finalAttrs.zigDeps} "$ZIG_GLOBAL_CACHE_DIR/p"
  '';

  doCheck = true;

  postInstall = ''
    # a tool for working on the dropdown, not for users
    rm $out/bin/wifi-picker-preview
  '';

  # After the fixup phase, which drops library paths no linked library needs: SDL's dlopened ones.
  # nmcli is the system's when there is one (NetworkManager's own), else this package's.
  postFixup = ''
    patchelf --add-rpath ${lib.makeLibraryPath runtimeLibs} $out/bin/wifi-picker
    wrapProgram $out/bin/wifi-picker --suffix PATH : ${lib.makeBinPath [ networkmanager ]}
  '';

  meta = {
    description = "Wi-Fi dropdown for Waybar and other wlroots bars, in Zig on dvui";
    homepage = "https://github.com/mshamasa/desk_ui";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "wifi-picker";
  };
})
