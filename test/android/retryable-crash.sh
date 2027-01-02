#!/usr/bin/env bash
# retryable-crash.sh CRASH_LOG
#
# Classifies a detected Android app crash so the test harness (run_with_retry in
# nix/emulator.nix) knows whether retrying is worthwhile. It is only called
# once the app is in CRASH_LOG, Android's log of crashes, so a crash did
# happen; this decides whether that crash is transient or deterministic.
#
# Why this exists: the CI emulator is x86_64, but the app ships arm64-v8a /
# armeabi-v7a native code, so every native call runs under the emulator's
# ARM->x86 binary-translation layer. That layer intermittently SIGSEGVs in
# ndk_translation_HandleNoExec (issue #208) while managing its JIT code cache;
# the identical APK passes on a re-run, so such a crash is a flake worth
# retrying. A native library that fails to LOAD, or a deliberate abort, fails
# the same way on every attempt, so retrying it only wastes CI minutes.
#
# Exit 0: transient, retry.
# Exit 1: deterministic, do not retry.
set -u

crash_log="${1:?usage: retryable-crash.sh CRASH_LOG}"

# Deterministic failures: a missing/unloadable native library, an unresolved
# symbol, or a deliberate abort (RTS panic, assertion) recur every attempt.
if grep -qE "UnsatisfiedLinkError|dlopen failed|cannot locate symbol|SIGABRT" "$crash_log" 2>/dev/null; then
    exit 1
fi

# A runtime segfault on this translated emulator is dominated by the
# ndk_translation flake. Treat any SIGSEGV / fatal signal as retryable.
if grep -qE "SIGSEGV|Fatal signal" "$crash_log" 2>/dev/null; then
    exit 0
fi

# Any other crash, such as an uncaught exception in Java: be conservative and
# do not retry.
exit 1
