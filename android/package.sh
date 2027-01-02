#!/bin/sh
# Pack an app's code and libraries into an unsigned APK.
#
# Usage: package.sh OUT SDK CODE LIB
#
#   OUT   the APK
#   SDK   the Android SDK
#   CODE  the output of build-code.sh
#   LIB   directory like lib in an APK, e.g. with arm64-v8a/libhatter.so
#
# It needs gawk, readelf, and zip.
set -eu

out=$(realpath "$1")
sdk=$(realpath "$2")
code=$(realpath "$3")
lib=$(realpath "$4")

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -RL "$lib" "$work/lib"
cp -L "$code"/* "$work"
chmod -R u+w "$work"
cd "$work"

# A phone only finds out when it starts the app that it can't load a library.
for so in lib/*/*.so; do
  # Some Android 15 devices use 16 KB pages.
  readelf -lW "$so" | gawk -v so="$so" '
    $1 == "LOAD" && strtonum($NF) < 16384 { print so ": LOAD aligned to " $NF; bad = 1 }
    END { exit bad }'
  for name in $(readelf -dW "$so" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'); do
    case $name in
      # The ones in the NDK that we use.
      libandroid.so | libc.so | libdl.so | libjnigraphics.so | liblog.so | libm.so | libmediandk.so) ;;
      *)
        if [ ! -f "$(dirname "$so")/$name" ]; then
          echo "$so needs $name"
          exit 1
        fi
        ;;
    esac
  done
done

mv base.apk app.apk
zip -q -j app.apk ./*.dex
zip -q -r -D app.apk lib
"$sdk"/build-tools/*/zipalign -f 4 app.apk "$out"
