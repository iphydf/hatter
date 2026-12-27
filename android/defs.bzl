"""Rules for Android apps."""

load("@rules_cc//cc:defs.bzl", "cc_binary", "cc_library")
load("//tools/android:defs.bzl", "android_apk")

def hatter_android_library(name, deps, rts_opts, tags = [], target_compatible_with = None, **kwargs):
    """The app's native code, which the Java part of Hatter loads.

    Args:
      name: Name of the target. The file is called <name>/libhatter.so.
      deps: What to link, including the Haskell library with the Main module.
      rts_opts: Options for the Haskell runtime.
      tags: Tags for all targets.
      target_compatible_with: Additional platform constraints (Android OS is always included).
      **kwargs: Attributes for the library.
    """
    compat = list(target_compatible_with) if target_compatible_with != None else []
    if "@platforms//os:android" not in compat:
        compat.append("@platforms//os:android")
    cc_library(
        name = name + "_start",
        srcs = ["//third_party/hatter:android_start_srcs"],
        copts = ["-w"],
        # The headers of the Haskell runtime have no module map.
        features = ["-layering_check"],
        local_defines = ["HATTER_RTS_OPTS='\"%s\"'" % rts_opts],
        tags = tags,
        target_compatible_with = compat,
        deps = [
            "//third_party/haskell:rts",
            "//third_party/hatter:hatter_hdrs",
        ],
        alwayslink = True,
    )
    cc_binary(
        name = name + "/libhatter.so",
        # Without this, we'd need libc++_shared.so in the APK.
        features = ["-default_link_libs"],
        additional_linker_inputs = ["//third_party/hatter/android:exports.map"],
        linkopts = [
            # The Haskell runtime names libnuma.so, which Android doesn't have.
            # We have functions in numa_stubs.c instead.
            "-Wl,--as-needed",
            "-Wl,--gc-sections",
            "-Wl,--no-undefined",
            "-Wl,--pack-dyn-relocs=android",
            "-Wl,--version-script=$(location //third_party/hatter/android:exports.map)",
            "-Wl,--wrap=registerForeignExports",
            "-Wl,-soname,libhatter.so",
            # Some phones have memory pages of 16 KB.
            "-Wl,-z,max-page-size=16384",
        ],
        linkshared = True,
        tags = tags,
        target_compatible_with = compat,
        deps = deps + [
            name + "_start",
            "//third_party/hatter/android:bridges",
        ],
        **kwargs,
    )

def hatter_android_apk(name, library, manifest, out, resources = [], abis = ["arm64-v8a", "armeabi-v7a"], **kwargs):
    """An unsigned Hatter APK. Running it writes a signed copy."""
    android_apk(
        name = name,
        out = out,
        abis = abis,
        extra_packages = ["me.jappie.hatter"],
        extra_resources = ["//third_party/hatter/android:res/xml/hatter_files.xml"],
        java_srcs = ["//third_party/hatter/android:java_srcs"],
        libraries = ["@hatter_android_libs//:libraries"],
        manifest = manifest,
        native_lib_dirs = ["//third_party/android:haskell_runtime_libs"],
        native_libs = [library],
        resources = resources,
        **kwargs,
    )
