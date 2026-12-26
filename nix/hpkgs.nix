{ pkgs ? import ./pkgs.nix { }
,
}:
# you can pin a specific ghc version with
# pkgs.haskell.packages.ghc984 for example.
# this allows you to create multiple compiler targets via nix.
(import ./ghc.nix pkgs).override {
  overrides = pkgs.lib.composeExtensions (import ./hatter-library.nix {
    inherit pkgs;
    hatterSrc = import ./hatter-src.nix { };
  }) (hnew: _: {
    # Hatter with its tests, demos and docs. The packages below use the library.
    hatter-project = hnew.callCabal2nix "hatter" (pkgs.lib.fileset.toSource {
      root = ../.;
      fileset = pkgs.lib.fileset.unions [
        ../hatter.cabal
        ../LICENSE
        ../Changelog.md
        ../hatter.png
        ../desktop/host/layout.json
        ../src
        ../cbits
        ../include
        ../test
      ];
    }) { };
    # The terminal platform, with its unit tests. We only build docs for Hatter
    # itself, because Haddock sometimes hangs.
    hatter-terminal = pkgs.haskell.lib.dontHaddock (pkgs.haskell.lib.disableLibraryProfiling (hnew.callCabal2nix "hatter-terminal" (pkgs.lib.fileset.toSource {
      root = ../terminal;
      fileset = pkgs.lib.fileset.unions [
        ../terminal/hatter-terminal.cabal
        ../terminal/src
        ../terminal/cbits
        ../terminal/demo
        ../terminal/test
      ];
    }) { }));
    # The Qt Quick desktop platform and its demo, on the host built with
    # its tests. The demo is built to check it compiles, not run, so it
    # isn't wrapped with Qt's paths. Of the host's pkg-config modules only
    # its own, not all of Qt's and theirs, whose flags outgrow what a
    # compiler can be given.
    hatter-desktop = (pkgs.haskell.lib.overrideCabal (hnew.callCabal2nix "hatter-desktop" (pkgs.lib.fileset.toSource {
      root = ../desktop;
      fileset = pkgs.lib.fileset.unions [
        ../desktop/hatter-desktop.cabal
        ../desktop/src
        ../desktop/cbits
        ../desktop/demo
      ];
    }) {
      hatter-qt-host = pkgs.callPackage ../desktop/host.nix { include = ../include; };
    }) {
      __onlyPropagateKnownPkgConfigModules = true;
      enableLibraryProfiling = false;
      doHaddock = false;
    }).overrideAttrs { dontWrapQtApps = true; };
  });
}
