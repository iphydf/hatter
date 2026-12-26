# `nix-shell --run 'cabal run hatter-desktop-demo'` builds and runs the demo.
let
  pkgs = import ../nix/pkgs.nix { };
  hpkgs = import ../nix/hpkgs.nix { inherit pkgs; };
  host = pkgs.callPackage ./host.nix { include = ../include; };
  qt = pkgs.qt6;
in
hpkgs.shellFor {
  packages = ps: [ ps.hatter-desktop ];
  nativeBuildInputs = [
    pkgs.cabal-install
    pkgs.pkg-config
    # A display to run it on and look at it.
    pkgs.xorg-server
    pkgs.xdotool
    pkgs.imagemagick
  ];
  QT_PLUGIN_PATH = "${qt.qtbase}/${qt.qtbase.qtPluginPrefix}:${qt.qtmultimedia}/${qt.qtbase.qtPluginPrefix}";
  QML_IMPORT_PATH = "${qt.qtdeclarative}/${qt.qtbase.qtQmlPrefix}:${qt.qtmultimedia}/${qt.qtbase.qtQmlPrefix}";
  FONTCONFIG_FILE = pkgs.makeFontsConf { fontDirectories = [ pkgs.dejavu_fonts pkgs.noto-fonts-color-emoji ]; };
  # Cabal keeps what pkg-config said when it configured hatter-desktop, so it's
  # configured again when the host is another build.
  shellHook = ''
    if [ "$(cat dist-newstyle/hatter-qt-host 2>/dev/null)" != ${host} ]; then
      rm -rf dist-newstyle/build/*/*/hatter-desktop-*
      mkdir -p dist-newstyle && echo ${host} > dist-newstyle/hatter-qt-host
    fi
  '';
}
