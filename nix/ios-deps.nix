# Build Hackage packages with the host GHC for iOS.
#
# iOS builds use the native macOS GHC (not a cross-GHC) — the resulting
# Mach-O is later patched with mac2ios.  Uses nixpkgs haskellPackages
# infrastructure, then collects the results via collect-deps.nix.
#
# Output structure (same as cross-deps.nix):
#   $out/lib/*.a       — static archives
#   $out/pkgdb/        — GHC package database (.conf + cache)
#
# Consumers supply their own dependencies via consumerCabalFile (IFD),
# consumerCabal2Nix (pre-generated), or hpkgs overrides.
{ sources
, consumerCabalFile ? null
, consumerCabal2Nix ? null
, hpkgs ? (_: _: {})       # consumer haskellPackages overrides
, hatterSrc                 # hatter source tree (builds hatter as a normal dep)
, deviceCpu ? null          # optional CPU target for C compilations (issue #216)
}:
let
  pkgs = import sources.nixpkgs {};

  # Apps don't use the tests, docs and profiling libraries of their packages.
  libraryOnlyOverride = self: super: {
    mkDerivation = args: super.mkDerivation (args // {
      doCheck = false;
      doHaddock = false;
      enableLibraryProfiling = false;
    });
  };

  # Issue #216: Inject -mcpu into C compilations of Haskell dependencies
  # (e.g. sqlite3.c in direct-sqlite) to avoid ARMv8.4+ instructions.
  deviceCpuOverride = self: super:
    if deviceCpu != null then {
      mkDerivation = args: super.mkDerivation (args // {
        configureFlags = (args.configureFlags or []) ++ [
          "--ghc-option=-optc-mcpu=${deviceCpu}"
        ];
      });
    } else {};

  nativeHaskellPkgs = (import ./ghc.nix pkgs).override {
    overrides = pkgs.lib.composeManyExtensions [
      (import ./hatter-library.nix { inherit pkgs hatterSrc; })
      libraryOnlyOverride
      deviceCpuOverride
      hpkgs
    ];
  };

  ghc = nativeHaskellPkgs.ghc;
  ghcPkgCmd = "${ghc}/bin/ghc-pkg";

  resolvedDeps = import ./resolve-deps.nix {
    inherit pkgs consumerCabalFile consumerCabal2Nix;
    haskellPkgs = nativeHaskellPkgs;
  };

in import ./collect-deps.nix {
  inherit pkgs ghc ghcPkgCmd;
  deps = resolvedDeps;
}
