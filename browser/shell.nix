# A shell for building pages with build.sh: GHC's wasm toolchain, which
# brings the Node.js the Angular host needs too, and Chromium for the tests
# in test/browser.
{ sources ? import ../npins
, pkgs ? import ../nix/pkgs.nix { inherit sources; }
}:
let
  # We use the mirror, because GitLab often turns GitHub's runners away.
  ghcWasm = (builtins.getFlake "github:haskell-wasm/ghc-wasm-meta/f82e579926cf0933eeaa094787b6a7a6cfc3c369").packages.${pkgs.stdenv.hostPlatform.system};
in
pkgs.mkShell {
  packages = [ ghcWasm.all_9_14 pkgs.chromium ];
  CHROME = pkgs.lib.getExe pkgs.chromium;
}
