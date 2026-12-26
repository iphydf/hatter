# Hatter as a library for apps, on phones, watches, desktops and in terminals.
# This is an overlay for Haskell packages.
{ pkgs, hatterSrc }:
self: super: {
  hatter = pkgs.haskell.lib.overrideCabal (self.callCabal2nix "hatter" hatterSrc { }) (old: {
    # Remove the demos and tests, because they can't link on phones: only an app
    # links the system library that platform_log.c needs.
    postPatch = (old.postPatch or "") + ''
      sed -i '/^executable /,$d' hatter.cabal
      sed -i '/^test-suite /,$d' hatter.cabal
    '';
    enableLibraryProfiling = false;
    doCheck = false;
    # hatter-src.nix doesn't include the files for the docs.
    doHaddock = false;
  });
  unwitch = self.callCabal2nix "unwitch" (builtins.fetchTarball {
    url = "https://github.com/jappeace/unwitch/archive/2759bdd153f293e0e6524d0170e861e51302caa4.tar.gz";
    sha256 = "sha256:BGxZ1CQGIYP/gg/J9jua2/wSEH4qq7bW91qooNELUlI=";
  }) { };
}
