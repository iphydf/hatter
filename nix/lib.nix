# Reusable builder functions for hatter based projects.
#
# Returns an attrset of 6 builder functions, and the packages and GHC for Android:
#   mkAndroidLib       — cross-compile Haskell to .so for Android (aarch64 or armv7a)
#   mkApk              — package .so + Java + resources into signed APK
#   mkIOSLib           — compile Haskell to .a for iOS (device or simulator)
#   mkSimulatorApp     — stage iOS sources + pre-built library for xcodebuild
#   mkWatchOSLib       — compile Haskell to .a for watchOS (device or simulator)
#   mkWatchOSSimulatorApp — stage watchOS sources + pre-built library for xcodebuild
#   androidPkgs        — nixpkgs for androidArch, with the C libraries that apps link
#   ghc                — the cross GHC for androidArch, which we keep in a Nix cache
#
# android.nix, ios.nix and watchos.nix show how to call them.
{ sources, androidArch ? "aarch64", deviceCpu ? null }:
let
  androidApi = "26";
  archConfig = {
    aarch64 = {
      crossAttr = "aarch64-android-prebuilt";
      ndkTarget = "aarch64-linux-android${androidApi}";
      abiDir = "arm64-v8a";
    };
    armv7a = {
      crossAttr = "armv7a-android-prebuilt";
      ndkTarget = "armv7a-linux-androideabi${androidApi}";
      abiDir = "armeabi-v7a";
    };
  }.${androidArch};

  # armv7a: compiler-rt's cmake doesn't include "armv7a" in its ARM32 arch
  # list, so builtin targets are empty and the build produces no output.
  # We patch the nixpkgs source to fix this (see patch-compiler-rt.py).
  nixpkgsSrc = import ./patched-nixpkgs.nix {
    nixpkgsSrc = sources.nixpkgs;
    inherit androidArch;
  };

  pkgs = import nixpkgsSrc {
    config.allowUnfree = true;
    config.android_sdk.accept_license = true;
  };

  # --- Android cross-compilation infrastructure ---
  ndkVersion = "29.0.14206865";
  androidPkgs = import nixpkgsSrc {
    crossSystem = pkgs.lib.systems.examples.${archConfig.crossAttr} // {
      androidSdkVersion = androidApi;
      androidNdkVersion = builtins.head (pkgs.lib.splitString "." ndkVersion);
    };
    config.allowUnfree = true;
    config.android_sdk.accept_license = true;
    # nixpkgs leaves the API level out of -target. Its own __ANDROID_API__ then
    # warns, and libtool thinks -fPIC doesn't work.
    crossOverlays = [
      (final: prev: {
        stdenv = prev.overrideCC prev.stdenv (prev.stdenv.cc.override (old: {
          extraBuildCommands = (old.extraBuildCommands or "") + ''
            echo "-target ${archConfig.ndkTarget}" >>$out/nix-support/cc-cflags
            sed -i 's/ -D__ANDROID_API__=[0-9]*//g' $out/nix-support/cc-cflags
          '';
        }));
      })
    ];
  };
  # Shipped in the APK beside libhatter.so, so they need 16 KB pages like it.
  # Some Android 15 devices use them.
  withBigPages = drv: drv.overrideAttrs (old: {
    configureFlags = old.configureFlags ++ [ "LDFLAGS=-Wl,-z,max-page-size=16384" ];
  });
  androidGmp = withBigPages androidPkgs.gmp;
  androidLibffi = withBigPages androidPkgs.libffi;
  ghc = (import ./ghc.nix androidPkgs).ghc;
  ghcCmd = "${ghc}/bin/${ghc.targetPrefix}ghc";

  androidComposition = pkgs.androidenv.composeAndroidPackages {
    includeNDK = true;
    ndkVersions = [ ndkVersion ];
  };
  ndk = "${androidComposition.ndk-bundle}/libexec/android-sdk/ndk/${androidComposition.ndk-bundle.version}";
  ndkCc = "${ndk}/toolchains/llvm/prebuilt/linux-x86_64/bin/${archConfig.ndkTarget}-clang";
  sysroot = "${ndk}/toolchains/llvm/prebuilt/linux-x86_64/sysroot";

  # --- APK toolchain ---
  apkComposition = pkgs.androidenv.composeAndroidPackages {
    buildToolsVersions = [ "36.0.0" ];
    platformVersions = [ "36" ];
    includeNDK = false;
  };
  androidSdk = apkComposition.androidsdk;
  sdkRoot = "${androidSdk}/libexec/android-sdk";
  androidLibFiles = map (l: pkgs.fetchurl { inherit (l) url sha256; }) (import ./android-libs.nix);
  buildTools = "${androidSdk}/libexec/android-sdk/build-tools/36.0.0";
  platform = "${androidSdk}/libexec/android-sdk/platforms/android-36";

  # --- Apple (iOS/watchOS) shared infrastructure ---
  applePkgs = import sources.nixpkgs {};
  appleGhc = (import ./ghc.nix applePkgs).ghc;

  # Issue #216: Constrain instruction set to deviceCpu on device builds
  # to prevent ARMv8.4+ instructions (UDOT/SDOT) that crash on pre-A13.
  iosDeviceCpuFlag = if deviceCpu != null then "-optc -mcpu=${deviceCpu}" else "";
  iosCFlags = if deviceCpu != null then "-mcpu=${deviceCpu}" else "";

  gmpStatic = applePkgs.gmp.overrideAttrs (old: {
    dontDisableStatic = true;
  } // (if iosCFlags != "" then {
    NIX_CFLAGS_COMPILE = (old.NIX_CFLAGS_COMPILE or "") + " ${iosCFlags}";
  } else {}));
  # Apple's libffi (v40) only ships .dylib — no static archive.
  # Build GNU libffi from source with --enable-static for bundling
  # into the iOS fat archive (mac2ios patches the platform tag).
  libffiStatic = applePkgs.stdenv.mkDerivation ({
    pname = "libffi-static";
    version = "3.5.2";
    src = applePkgs.fetchurl {
      url = "https://github.com/libffi/libffi/releases/download/v3.5.2/libffi-3.5.2.tar.gz";
      hash = "sha256-86MIKiOzfCk6T80QUxR7Nx8v+R+n6hsqUuM1Z2usgtw=";
    };
    configureFlags = [ "--enable-static" "--disable-shared" ];
  } // (if iosCFlags != "" then {
    NIX_CFLAGS_COMPILE = "${iosCFlags}";
  } else {}));

  # -------------------------------------------------------------------------
  # Internal: mkAndroidCode compiles the Java code and resources of an app.
  #
  # R8 needs minutes for this, so we build it once for all APKs with the same
  # sources.
  # -------------------------------------------------------------------------
  mkAndroidCode =
    { androidSrc
    , baseJavaSrc
    }:
    pkgs.stdenv.mkDerivation {
      name = "hatter-android-code";

      src = androidSrc;

      nativeBuildInputs = with pkgs; [
        jdk17_headless
        zip
        unzip
      ];

      buildPhase = ''
        export HOME=$TMPDIR

        echo "=== Step 1: Unpack the libraries ==="
        # Their code goes in jars/, their compiled resources in libs/*/res.zip,
        # and the packages their R classes are in in packages.
        mkdir -p libs jars
        packages=me.jappie.hatter
        n=0
        for f in ${builtins.concatStringsSep " " androidLibFiles}; do
          n=$((n + 1))
          case $f in
            *.jar)
              cp $f jars/$n.jar
              # Jars with R8-specific rules also ship ProGuard-only copies that
              # R8 ignores as rules and warns on when two jars share a name.
              if unzip -Z1 jars/$n.jar | grep -q '^META-INF/com\.android\.tools/r8'; then
                chmod u+w jars/$n.jar
                zip -q -d jars/$n.jar 'META-INF/com.android.tools/proguard/*' 'META-INF/proguard/*' || true
              fi
              ;;
            *.aar)
              unzip -q $f -d libs/$n
              if [ -f libs/$n/classes.jar ]; then cp libs/$n/classes.jar jars/$n.jar; fi
              for j in libs/$n/libs/*.jar; do
                if [ -f "$j" ]; then cp "$j" jars/$n-$(basename "$j"); fi
              done
              if [ -n "$(ls -A libs/$n/res 2>/dev/null)" ]; then
                ${buildTools}/aapt2 compile --dir libs/$n/res -o libs/$n/res.zip
                packages="$packages:$(sed -n 's/.*package="\([^"]*\)".*/\1/p' libs/$n/AndroidManifest.xml | head -1)"
              fi
              ;;
          esac
        done
        classpath=${platform}/android.jar:$(echo jars/*.jar | tr ' ' :)

        echo "=== Step 2: Compile resources with aapt2 ==="
        mkdir -p compiled_res
        ${buildTools}/aapt2 compile \
          --dir res \
          -o compiled_res/
        # The manifest needs this one for HatterFileProvider.
        ${buildTools}/aapt2 compile ${../android/res}/xml/hatter_files.xml -o compiled_res/

        echo "=== Step 3: Link resources with aapt2 ==="
        mkdir -p gen
        # Each library and then the app overlay what came before, as in a
        # Gradle build, so they may redefine a resource.
        set -- libs/*/res.zip
        base=$1
        shift
        overlays=
        for r in "$@" compiled_res/*.flat; do overlays="$overlays -R $r"; done
        ${buildTools}/aapt2 link \
          -I ${platform}/android.jar \
          --manifest AndroidManifest.xml \
          --java gen \
          --proguard resource-keep.pro \
          --extra-packages "$packages" \
          --auto-add-overlay \
          -o base.apk \
          $base $overlays

        echo "=== Step 4: Compile Java sources ==="
        sh ${../include}/numbers.sh java > gen/UIBridge.java
        # Apps don't need Java code of their own.
        mkdir -p classes java
        find gen -name "*.java" -print

        javac \
          --release 11 \
          -encoding UTF-8 \
          -classpath "$classpath" \
          -d classes \
          $(find gen -name '*.java') \
          $(find java -name '*.java') \
          ${if baseJavaSrc != null then "$(find ${baseJavaSrc} -name '*.java')" else ""}

        echo "=== Step 5: Check the APIs the Java code calls ==="
        # A phone only finds out when it runs the code that it lacks an API.
        # Lint checks every call against the manifest's minSdkVersion first.
        {
          echo '<project>'
          echo '  <sdk dir="${sdkRoot}"/>'
          echo "  <root dir=\"$PWD\"/>"
          echo '  <module name="app" android="true" library="false" compile-sdk-version="36">'
          echo '    <manifest file="AndroidManifest.xml"/>'
          for f in $(find gen java -name '*.java') ${if baseJavaSrc != null then "$(find ${baseJavaSrc} -name '*.java')" else ""}; do
            echo "    <src file=\"$f\"/>"
          done
          for j in $(echo "$classpath" | tr : ' '); do
            echo "    <classpath jar=\"$j\"/>"
          done
          echo '  </module>'
          echo '</project>'
        } > lint-project.xml
        # The build user has no home, and Java ignores $HOME.
        ANDROID_HOME=${sdkRoot} JAVA_TOOL_OPTIONS="-Duser.home=$HOME" \
          ${sdkRoot}/cmdline-tools/*/bin/lint \
          --project lint-project.xml --sdk-home ${sdkRoot} \
          --check NewApi --exitcode --text stdout

        echo "=== Step 6: Convert to DEX ==="
        mkdir -p dex_out
        # R8 drops the library code the app doesn't use. Native code calls our
        # classes, which R8 can't see.
        {
          for p in $(cd classes && find . -name '*.class' | xargs -n1 dirname | sort -u | sed 's|^\./||; s|/|.|g'); do
            echo "-keep class $p.* { *; }"
          done
          echo '-dontobfuscate'
          # Android needs these to restore the state of views. Gradle has the same rule.
          echo '-keepclassmembers class * implements android.os.Parcelable { public static final ** CREATOR; }'
          # The classes that layouts and the manifest name.
          cat resource-keep.pro
          # Compile-time annotations, and a class AndroidX only names.
          echo '-dontwarn org.jetbrains.annotations.**'
          echo '-dontwarn com.google.common.util.concurrent.ListenableFuture'
          for r in libs/*/proguard.txt; do
            if [ -f "$r" ]; then cat "$r"; fi
          done
        } > keep.pro
        # Several builds run at once on CI, where R8 left to itself takes
        # 3.5 GB of the runner's 16; it needs a third of that.
        R8_OPTS=-Xmx1g ${sdkRoot}/cmdline-tools/*/bin/r8 \
          --release \
          --min-api 26 \
          --lib ${platform}/android.jar \
          --pg-conf keep.pro \
          --output dex_out \
          $(find classes -name "*.class") jars/*.jar
      '';

      installPhase = ''
        mkdir -p $out
        cp base.apk dex_out/*.dex $out/
      '';
    };

  # -------------------------------------------------------------------------
  # Internal: mkAppleStaticLib — shared implementation for iOS and watchOS
  # -------------------------------------------------------------------------
  mkAppleStaticLib =
    { hatterSrc
    , mainModule
    , platform      # "ios" or "watchos"
    , simulator ? false
    , pname ? "hatter-${platform}"
    , extraModuleCopy ? ""
    , crossDeps                 # output of ios-deps.nix (lib/, pkgdb/)
    , threadedRts ? false
    , extraArchives ? []        # static C libraries (.a) that the app's packages need
    }:
    let
      threadedFlag = if threadedRts then "-threaded" else "";
      mac2tool = import (hatterSrc + "/nix/mac2${platform}.nix") {
        inherit sources; pkgs = applePkgs;
      };
      toolBin = "mac2${platform}";
    in
    applePkgs.stdenv.mkDerivation {
      inherit pname;
      version = "0.1.0.0";

      # We don't unpack the Hatter sources. GHC would compile them again instead
      # of using the package in crossDeps.
      dontUnpack = true;

      nativeBuildInputs = [ appleGhc applePkgs.cctools ];
      buildInputs = [ libffiStatic gmpStatic ];

      buildPhase = ''
        # Hatter is pre-built in crossDeps — only compile per-app files.
        cp ${mainModule} Main.hs

        # run_main.c is not in cabal c-sources (references per-app ZCMain_main_closure)
        mkdir -p cbits
        cp ${hatterSrc}/cbits/run_main.c cbits/

        # Extra module copies (consumer overrides)
        ${extraModuleCopy}

        ghc -staticlib \
          -O2 ${threadedFlag} \
          ${if !simulator then iosDeviceCpuFlag else ""} \
          -o libHatter.a \
          -I${hatterSrc}/include \
          -package-db ${crossDeps}/pkgdb \
          cbits/run_main.c \
          Main.hs
      '';

      installPhase = ''
        mkdir -p $out/lib $out/include

        echo "Merging static archives into libHatter.a"
        libtool -static -o libCombined.a libHatter.a \
          ${gmpStatic}/lib/libgmp.a \
          ${libffiStatic}/lib/libffi.a \
          ${crossDeps}/lib/*.a \
          ${builtins.concatStringsSep " " extraArchives}
        mv libCombined.a libHatter.a

        ${mac2tool}/bin/${toolBin} ${if simulator then "-s" else ""} libHatter.a
        cp libHatter.a $out/lib/
        cp ${hatterSrc}/include/*.h $out/include/
      '';
    };

  # -------------------------------------------------------------------------
  # Internal: mkAppleSimulatorApp — shared implementation for simulator staging
  # -------------------------------------------------------------------------
  mkAppleSimulatorApp =
    { platformLib      # pre-built .a library derivation
    , platformSrc      # path to ios/ or watchos/ source directory
    , platformName     # "ios" or "watchos"
    , name
    }:
    pkgs.stdenv.mkDerivation {
      inherit name;

      dontUnpack = true;

      buildPhase = ''
        mkdir -p $out/share/${platformName}/lib $out/share/${platformName}/include

        cp -r ${platformSrc}/Hatter $out/share/${platformName}/
        cp -r ${platformSrc}/HatterUITests $out/share/${platformName}/
        cp ${platformSrc}/*.yml $out/share/${platformName}/

        cp ${platformLib}/lib/libHatter.a $out/share/${platformName}/lib/
        cp ${platformLib}/include/*.h $out/share/${platformName}/include/
      '';

      installPhase = "true";
    };

in {
  inherit androidPkgs ghc;

  # ---------------------------------------------------------------------------
  # mkAndroidLib: Cross-compile Haskell to shared .so for Android (aarch64/armv7a)
  # ---------------------------------------------------------------------------
  mkAndroidLib =
    { hatterSrc
    , mainModule
    , pname ? "hatter-android"
    , javaPackageName ? "me.jappie.hatter"
    , extraJniBridge ? []
    , extraNdkCompile ? (_: _: "")
    , extraModuleCopy ? ""
    , extraLinkObjects ? []
    , extraGhcIncludeDirs ? []
    , crossDeps                 # output of cross-deps.nix (lib/, lib-main/, pkgdb/)
    , extraGhcFlags ? []        # additional flags passed to cross-GHC
    , threadedRts ? false       # run forkIO threads between JNI callbacks too
    , rtsOpts ? null            # RTS options, e.g. "-T" to keep GHC.Stats
    , soMaxSizeMB ? 200         # fail build if .so exceeds this (MB), catches whole-archive bloat
    }:
    let
      # Must match HatterActivity.java's System.loadLibrary("hatter").
      # Not configurable — any other name guarantees UnsatisfiedLinkError.
      soName = "libhatter.so";
      bridgeFlags = if rtsOpts == null then "" else "-DHATTER_RTS_OPTS='\"${rtsOpts}\"'";

      # Template Haskell support for consumer code: GHC delegates TH
      # splices to the QEMU-emulated iserv-proxy-interpreter.
      thFlags = "-fexternal-interpreter -pgmi ${crossDeps}/bin/iserv-proxy-wrapper";
    in
    pkgs.stdenv.mkDerivation {
      inherit pname;
      version = "0.1.0.0";

      # Hatter is a package in crossDeps. There is nothing to unpack.
      dontUnpack = true;

      nativeBuildInputs = [ ghc ];
      buildInputs = [ androidLibffi androidGmp ];

      buildPhase = ''
        # Our GHC finds the C compiler and linker here.
        PATH=$PATH:${androidPkgs.stdenv.cc}/bin

        # Discover RTS include path for HsFFI.h
        GHC_LIBDIR=$(${ghcCmd} --print-libdir)
        RTS_INCLUDE=$(dirname $(find $GHC_LIBDIR -name "HsFFI.h" | head -1))

        echo "GHC: ${ghcCmd}"
        echo "GHC libdir: $GHC_LIBDIR"
        echo "RTS include: $RTS_INCLUDE"

        # Step 1: Compile the JNI bridges with NDK clang
        compile_bridge() {
          ${ndkCc} -c -fPIC -DJNI_PACKAGE=$1 ${bridgeFlags} \
            -I${sysroot}/usr/include \
            -I$RTS_INCLUDE \
            -I${hatterSrc}/include \
            -o bridges/$(basename $2 .c).o \
            $2
        }
        mkdir bridges
        # Core library C files always use me_jappie_hatter because
        # native methods are declared on HatterActivity (the library's
        # own class), not the consumer's subclass.
        for file in ${hatterSrc}/cbits/{jni_*,*_android}.c; do
          compile_bridge me_jappie_hatter $file
        done
        for file in ${builtins.concatStringsSep " " (map (file: "${file}") extraJniBridge)}; do
          compile_bridge ${builtins.replaceStrings ["."] ["_"] javaPackageName} $file
        done

        # Extra NDK compilation (e.g. SQLite, storage helpers)
        ${extraNdkCompile ndkCc sysroot}

        # Copy user entry point (plain main :: IO (), no foreign export needed)
        cp ${mainModule} Main.hs

        # Extra module copies (consumer overrides, additional modules)
        ${extraModuleCopy}

        # Step 2: Compile platform-specific C files not in the cabal c-sources.
        # numa_stubs.c: Android lacks libnuma; provides stubs for GHC's RTS.
        # run_main.c:   Calls ZCMain_main_closure via RTS API (per-app symbol).
        echo "=== Compiling platform C files ==="
        ${ghcCmd} -c -I${hatterSrc}/include -o numa_stubs.o ${hatterSrc}/cbits/numa_stubs.c
        ${ghcCmd} -c -I${hatterSrc}/include -o run_main.o ${hatterSrc}/cbits/run_main.c

        # Step 3: Link shared library.
        # Discover boot library paths dynamically — hash suffixes vary.
        # Under GHC's libdir, whose per-platform directory GHC 9.14 names with
        # a hash suffix.
        GHC_PKG_DIR="$GHC_LIBDIR"

        find_lib() {
          local result
          # Exclude debug (_debug), profiling (_p), threaded (_thr) variants
          # and GHC shared library stubs (*-ghc*).
          result=$(find "$GHC_PKG_DIR" -name "libHS$1-*.a" \
            ! -name '*_debug*' ! -name '*_p.a' ! -name '*_thr*' \
            ! -name '*-ghc*' | head -1)
          if [ -z "$result" ]; then
            echo "ERROR: Could not find library: $1" >&2
            exit 1
          fi
          echo "$result"
        }

        ${if threadedRts then ''
        RTS_LIB=$(find "$GHC_PKG_DIR" -name 'libHSrts-*_thr.a' | head -1)
        '' else ''
        RTS_LIB=$(find_lib "rts")
        ''}
        GHC_PRIM_LIB=$(find_lib "ghc-prim")
        GHC_BIGNUM_LIB=$(find_lib "ghc-bignum")
        GHC_INTERNAL_LIB=$(find_lib "ghc-internal")
        BASE_LIB=$(find_lib "base")
        INTEGER_GMP_LIB=$(find_lib "integer-gmp")
        TEXT_LIB=$(find_lib "text")
        ARRAY_LIB=$(find_lib "array")
        DEEPSEQ_LIB=$(find_lib "deepseq")
        CONTAINERS_LIB=$(find_lib "containers")
        TRANSFORMERS_LIB=$(find_lib "transformers")
        TIME_LIB=$(find_lib "time")

        echo "Libraries discovered:"
        echo "  rts: $RTS_LIB"
        echo "  ghc-prim: $GHC_PRIM_LIB"
        echo "  base: $BASE_LIB"
        echo "  containers: $CONTAINERS_LIB"

        # Step 3b: Compile Main.hs against the cross-compiled package DB.
        echo "=== Compiling Main.hs ==="
        ${ghcCmd} -c -O2 -split-sections \
          -I${hatterSrc}/include \
          ${builtins.concatStringsSep " " (map (d: "-I${d}") extraGhcIncludeDirs)} \
          -package-db ${crossDeps}/pkgdb \
          ${thFlags} \
          ${builtins.concatStringsSep " " extraGhcFlags} \
          -i -i. \
          Main.hs

        # -no-auto-link-packages: all libraries are explicitly provided via
        # -optl below.  Without this, GHC would auto-link packages from the
        # package DB, causing hatter (and others) to be linked twice — once
        # by GHC and once by the explicit --whole-archive / lib/ sections.
        echo "=== Linking shared library ==="
        ${ghcCmd} -shared \
          -no-auto-link-packages \
          -o ${soName} \
          -package-db ${crossDeps}/pkgdb \
          Main.o \
          numa_stubs.o \
          run_main.o \
          -optl-L${androidGmp}/lib \
          -optl-L${androidLibffi}/lib \
          -optl-L${ghc.iconv}/lib \
          -optl-lffi \
          -optl-lgmp \
          -optl-liconv \
          -optl-lcharset \
          -optl-llog \
          -optl-landroid \
          -optl-Wl,-z,max-page-size=16384 \
          -optl-Wl,--gc-sections \
          $(printf -- '-optl%s ' $PWD/bridges/*.o) \
          ${builtins.concatStringsSep " " (map (o: "-optl${o}") extraLinkObjects)} \
          -optl-Wl,--wrap=registerForeignExports \
          -optl-Wl,--no-undefined \
          -optl-Wl,--whole-archive \
          -optl$RTS_LIB \
          -optl$GHC_PRIM_LIB \
          -optl$GHC_BIGNUM_LIB \
          -optl$GHC_INTERNAL_LIB \
          -optl$BASE_LIB \
          -optl$INTEGER_GMP_LIB \
          -optl$TEXT_LIB \
          -optl$ARRAY_LIB \
          -optl$DEEPSEQ_LIB \
          -optl$CONTAINERS_LIB \
          -optl$TRANSFORMERS_LIB \
          -optl$TIME_LIB \
          $(find ${crossDeps}/lib-main -name '*.a' -exec printf '-optl%s ' {} +) \
          -optl-Wl,--no-whole-archive \
          $(find ${crossDeps}/lib -name '*.a' -exec printf '-optl%s ' {} +) \
          $(find ${crossDeps}/lib-boot -name '*.a' -exec printf '-optl%s ' {} +)
      '';

      installPhase = ''
        # Warn if .so is suspiciously large (see docs/ci-ram-regression-110.md).
        SO_SIZE_BYTES=$(stat -c %s ${soName})
        SO_SIZE_MB=$((SO_SIZE_BYTES / 1048576))
        echo ".so size: ''${SO_SIZE_MB} MB (warn threshold: ${toString soMaxSizeMB} MB)"
        if [ "$SO_SIZE_MB" -gt "${toString soMaxSizeMB}" ]; then
          echo "WARNING: ${soName} is ''${SO_SIZE_MB} MB, exceeds ${toString soMaxSizeMB} MB."
          echo "This usually means boot package .a files ended up in the --whole-archive link group."
          echo "Check that crossDeps .a files are in the correct directory (lib/ vs lib-boot/)."
        fi

        mkdir -p $out/lib/${archConfig.abiDir}
        cp ${soName} $out/lib/${archConfig.abiDir}/

        # Strip debug symbols to reduce .so size and runtime memory usage.
        # GHC embeds large debug/unwind sections; stripping typically cuts
        # the .so by 60-80%, which also prevents OOM kills on emulators.
        echo "Stripping debug symbols from ${soName}..."
        SO_BEFORE=$(stat -c %s $out/lib/${archConfig.abiDir}/${soName})
        ${ndk}/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip \
          --strip-debug $out/lib/${archConfig.abiDir}/${soName}
        SO_AFTER=$(stat -c %s $out/lib/${archConfig.abiDir}/${soName})
        echo "Stripped: $((SO_BEFORE / 1048576)) MB -> $((SO_AFTER / 1048576)) MB"

        # Bundle runtime dependencies (not provided by Android)
        cp ${androidGmp}/lib/libgmp.so $out/lib/${archConfig.abiDir}/
        cp ${androidLibffi}/lib/libffi.so $out/lib/${archConfig.abiDir}/

        echo "Checking for 16 KB page alignment..."
        for so in $out/lib/${archConfig.abiDir}/*.so; do
          ${ndk}/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf -lW "$so" \
            | awk -v so="$(basename "$so")" '
                $1 == "LOAD" && strtonum($NF) < 16384 { print so ": LOAD aligned to " $NF; bad = 1 }
                END { exit bad }'
        done
      '';
    };

  # ---------------------------------------------------------------------------
  # mkApk: Package shared library + Java + resources into a signed APK
  # ---------------------------------------------------------------------------
  mkApk =
    { sharedLibs ? null       # list of { lib = <drv>; abiDir = "arm64-v8a"; }
    , sharedLib ? null        # backward compat: single lib drv (assumes arm64-v8a)
    , androidSrc
    , baseJavaSrc ? null      # path to hatter's android/java/ for consumer APKs
    , apkName ? "app.apk"
    , name ? "app-apk"
    , sign ? true             # false leaves the APK unsigned, to sign outside Nix.
                              # Otherwise, we sign with a new key in each build.
                              # Android won't install that over the last APK.
    }:
    let
      resolvedLibs =
        if sharedLibs != null then sharedLibs
        else if sharedLib != null then [{ lib = sharedLib; abiDir = "arm64-v8a"; }]
        else builtins.throw "mkApk: either sharedLibs or sharedLib must be provided";
      code = mkAndroidCode { inherit androidSrc baseJavaSrc; };
    in
    pkgs.stdenv.mkDerivation {
      inherit name;

      dontUnpack = true;

      # For apksigner, to sign an unsigned APK.
      passthru = { inherit androidSdk; jdk = pkgs.jdk17_headless; };

      nativeBuildInputs = with pkgs; [
        jdk17_headless
        zip
      ];

      buildPhase = ''
        export HOME=$TMPDIR

        echo "=== Step 1: Build APK ==="
        cp --no-preserve=mode ${code}/base.apk unsigned.apk
        zip -j unsigned.apk ${code}/*.dex
        ${builtins.concatStringsSep "\n" (map (sl: ''
        mkdir -p lib/${sl.abiDir}
        cp ${sl.lib}/lib/${sl.abiDir}/*.so lib/${sl.abiDir}/
        '') resolvedLibs)}
        zip -r unsigned.apk lib/

        echo "=== Step 2: Zipalign ==="
        ${buildTools}/zipalign -f 4 unsigned.apk aligned.apk

        ${if sign then ''
        echo "=== Step 3: Sign APK ==="
        keytool -genkeypair \
          -keystore debug.keystore \
          -storepass android \
          -keypass android \
          -alias debug \
          -keyalg RSA \
          -keysize 2048 \
          -validity 10000 \
          -dname "CN=Debug, OU=Debug, O=Debug, L=Debug, ST=Debug, C=US"

        ${buildTools}/apksigner sign \
          --ks debug.keystore \
          --ks-pass pass:android \
          --key-pass pass:android \
          --ks-key-alias debug \
          --out ${apkName} \
          aligned.apk
        '' else ''
        cp aligned.apk ${apkName}
        ''}
      '';

      installPhase = ''
        mkdir -p $out
        cp ${apkName} $out/
      '';
    };

  # ---------------------------------------------------------------------------
  # mkIOSLib: Compile Haskell to static .a for iOS (device or simulator)
  # ---------------------------------------------------------------------------
  mkIOSLib = args: mkAppleStaticLib (args // { platform = "ios"; });

  # ---------------------------------------------------------------------------
  # mkSimulatorApp: Stage iOS sources + pre-built library for xcodebuild
  # ---------------------------------------------------------------------------
  mkSimulatorApp =
    { iosLib
    , iosSrc
    , name ? "simulator-app"
    }:
    mkAppleSimulatorApp {
      platformLib = iosLib;
      platformSrc = iosSrc;
      platformName = "ios";
      inherit name;
    };

  # ---------------------------------------------------------------------------
  # mkWatchOSLib: Compile Haskell to static .a for watchOS (device or simulator)
  # ---------------------------------------------------------------------------
  mkWatchOSLib = args: mkAppleStaticLib (args // { platform = "watchos"; });

  # ---------------------------------------------------------------------------
  # mkWatchOSSimulatorApp: Stage watchOS sources + pre-built library for xcodebuild
  # ---------------------------------------------------------------------------
  mkWatchOSSimulatorApp =
    { watchosLib
    , watchosSrc
    , name ? "watchos-simulator-app"
    }:
    mkAppleSimulatorApp {
      platformLib = watchosLib;
      platformSrc = watchosSrc;
      platformName = "watchos";
      inherit name;
    };

  # ---------------------------------------------------------------------------
  # compileIOSDeviceC: Compile a C file the same way mkAppleStaticLib does for
  # device cbits.  Used by ios-sigill-check to verify no UDOT/SDOT appears.
  # ---------------------------------------------------------------------------
  compileIOSDeviceC = src: applePkgs.runCommand "ios-device-c-obj" {
    nativeBuildInputs = [ appleGhc applePkgs.cctools ];
  } ''
    ghc -c -O2 ${iosDeviceCpuFlag} -o compiled.o ${src}
    otool -tv compiled.o > $out
  '';

}
