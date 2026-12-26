# The GHC that Hatter and its apps build with, on the host and on every
# phone and watch. The browser's wasm GHC and the ghcup jobs in CI use the
# same version. 9.14 is the first whose RTS gives up on a heap reservation
# below 8 GB instead of asking for the same one forever, which hung apps at
# start on a Pixel 9.
pkgs:
let
  hpkgs = pkgs.haskell.packages.ghc914;
  inherit (pkgs.stdenv) cc;

  # base needs iconv, which bionic has from API level 28 on. We link GNU
  # libiconv in instead, for the older phones.
  iconv = (pkgs.libiconvReal.override {
    enableStatic = true;
    enableShared = false;
  }).overrideAttrs (old: {
    configureFlags = old.configureFlags ++ [ "--with-pic" ];
  });

  # GHC 9.14 rebuilds its target triple from the architecture and OS, and
  # has no Android OS, so a GHC for Android says its target is
  # aarch64-unknown-linux. Cabal takes the OS from that, so os(android)
  # conditions in cabal files are false (direct-sqlite then asks for a
  # libpthread that Android doesn't have). Put back the full triple, as 9.10
  # gave it.
  #
  # This GHC doesn't refer to the NDK, because we may not upload that to our
  # Nix cache, and the cache gets everything a package refers to. So GHC looks
  # for the NDK's tools in PATH.
  android = (hpkgs.ghc.override (old: {
    # For 32-bit ARM, GHC uses LLVM and assembles the result with clang. The
    # clang from nixpkgs also depends on the NDK. We use the one from the NDK,
    # because GHC can find that in PATH.
    llvmPackages = old.llvmPackages // { clang = cc; };
  } // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isAarch32 {
    # The ARM backend of LLVM crashes on profiled libraries, in
    # `ARMAsmPrinter::emitXXStructor`.
    enableProfiledLibs = false;
  })).overrideAttrs (old: {
    nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.buildPackages.removeReferencesTo ];
    disallowedRequisites = (old.disallowedRequisites or [ ]) ++ [ cc cc.bintools cc.cc cc.libc ];
    # The gmp options of ghc-internal's configure drop the iconv paths.
    postPatch = (old.postPatch or "") + ''
      substituteInPlace libraries/ghc-internal/configure \
        --replace-fail 'CPPFLAGS="-I$withval"' 'CPPFLAGS="-I$withval $CPPFLAGS"' \
        --replace-fail 'LDFLAGS="-L$withval"' 'LDFLAGS="-L$withval $LDFLAGS"'
    '';
    configureFlags = old.configureFlags ++ [
      "--with-iconv-includes=${iconv}/include"
      "--with-iconv-libraries=${iconv}/lib"
    ];
    passthru = old.passthru // { inherit iconv; };
    postInstall = (old.postInstall or "") + ''
      libdir="$out/lib/${hpkgs.ghc.targetPrefix}ghc-${hpkgs.ghc.version}/lib"
      sed -i 's|("target platform string","[^"]*")|("target platform string","${pkgs.stdenv.hostPlatform.config}")|' "$libdir/settings"
      sed -i 's|/nix/store/[^"]*-ndk-toolchain-wrapper-[^"/]*/bin/||g' "$libdir/settings"
      sed -i 's|${cc.libc}/lib||' "$libdir"/package.conf.d/system-cxx-std-lib-*.conf*
      "$out/bin/${hpkgs.ghc.targetPrefix}ghc-pkg" --package-db="$libdir/package.conf.d" recache
      # We don't need the header paths in the debug info of the RTS.
      find "$libdir" -name 'libHSrts-*' -exec remove-references-to -t ${cc.cc} {} +
    '';
  });
in
if pkgs.stdenv.hostPlatform.isAndroid then hpkgs.override { ghc = android; } else hpkgs
