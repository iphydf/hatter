# Android shared library — thin wrapper around lib.nix.
{ sources ? import ../npins
, androidArch ? "aarch64"
, mainModule ? ../test/ScrollDemoMain.hs
, consumerCabalFile ? null
, consumerCabal2Nix ? null
, hpkgs ? (_: _: {})       # consumer haskellPackages overrides
, threadedRts ? false       # run forkIO threads between JNI callbacks too
}:
let
  lib = import ./lib.nix { inherit sources androidArch; };
  # Filtered source, not ../. , so platform-file edits don't bust the
  # cross-compile cache (see nix/hatter-src.nix and issue #208).
  hatterSrc = import ./hatter-src.nix { inherit sources; };
  # Hatter is built as a normal cross-compiled Haskell package through
  # haskellPackages.  Nix caches the result by (hatterSrc, androidArch),
  # so all apps sharing the same hatter source reuse the same compilation.
  crossDeps = import ./cross-deps.nix {
    inherit sources androidArch consumerCabalFile consumerCabal2Nix hpkgs hatterSrc;
  };
in
lib.mkAndroidLib {
  inherit hatterSrc mainModule crossDeps threadedRts;
}
