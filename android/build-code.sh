#!/bin/sh
# Compile the Java code and resources of an app, for all APKs with the same
# sources.
#
# Usage: build-code.sh OUT SDK LIBRARIES APP [JAVA]
#
#   OUT        directory for base.apk and the .dex files
#   SDK        the Android SDK
#   LIBRARIES  directory with the files of nix/android-libs.nix
#   APP        directory with AndroidManifest.xml, res and maybe java
#   JAVA       directory with more Java code
#
# It needs a JDK, zip, and unzip.
set -eu

out=$(realpath "$1")
sdk=$(realpath "$2")
libraries=$(realpath "$3")
app=$(realpath "$4")
java=${5:+$(realpath "$5")}
here=$(cd "$(dirname "$0")" && pwd)
# The SDK has one version of each.
tools=$(echo "$sdk"/build-tools/*)
platform=$(echo "$sdk"/platforms/*)

HOME=$(mktemp -d)
export HOME
trap 'rm -rf "$HOME"' EXIT
cp -RL "$app" "$HOME/app"
chmod -R u+w "$HOME/app"
cd "$HOME/app"

echo "=== Step 1: Unpack the libraries ==="
# Their code goes in jars/, their compiled resources in libs/*/res.zip,
# and the packages their R classes are in in packages.
mkdir -p libs jars
packages=me.jappie.hatter
n=0
for f in "$libraries"/*; do
  n=$((n + 1))
  case $f in
    *.jar)
      cp "$f" "jars/$n.jar"
      # Jars with R8-specific rules also ship ProGuard-only copies that
      # R8 ignores as rules and warns on when two jars share a name.
      if unzip -Z1 jars/$n.jar | grep -q '^META-INF/com\.android\.tools/r8'; then
        chmod u+w jars/$n.jar
        zip -q -d jars/$n.jar 'META-INF/com.android.tools/proguard/*' 'META-INF/proguard/*' || true
      fi
      ;;
    *.aar)
      unzip -q "$f" -d "libs/$n"
      if [ -f libs/$n/classes.jar ]; then cp libs/$n/classes.jar jars/$n.jar; fi
      for j in libs/$n/libs/*.jar; do
        if [ -f "$j" ]; then cp "$j" "jars/$n-$(basename "$j")"; fi
      done
      if [ -n "$(ls -A libs/$n/res 2>/dev/null)" ]; then
        "$tools/aapt2" compile --dir libs/$n/res -o libs/$n/res.zip
        packages="$packages:$(sed -n 's/.*package="\([^"]*\)".*/\1/p' libs/$n/AndroidManifest.xml | head -1)"
      fi
      ;;
  esac
done
classpath=$platform/android.jar:$(echo jars/*.jar | tr ' ' :)

echo "=== Step 2: Compile resources with aapt2 ==="
mkdir -p compiled_res
"$tools/aapt2" compile \
  --dir res \
  -o compiled_res/
# The manifest needs this one for HatterFileProvider.
"$tools/aapt2" compile "$here/res/xml/hatter_files.xml" -o compiled_res/

echo "=== Step 3: Link resources with aapt2 ==="
mkdir -p gen
# Each library and then the app overlay what came before, as in a
# Gradle build, so they may redefine a resource.
set -- libs/*/res.zip
base=$1
shift
overlays=
for r in "$@" compiled_res/*.flat; do overlays="$overlays -R $r"; done
"$tools/aapt2" link \
  -I "$platform/android.jar" \
  --manifest AndroidManifest.xml \
  --java gen \
  --proguard resource-keep.pro \
  --extra-packages "$packages" \
  --auto-add-overlay \
  -o base.apk \
  $base $overlays

echo "=== Step 4: Compile Java sources ==="
sh "$here/../include/numbers.sh" java > gen/UIBridge.java
# Apps don't need Java code of their own.
mkdir -p classes java
find gen -name "*.java" -print

javac \
  --release 11 \
  -encoding UTF-8 \
  -classpath "$classpath" \
  -d classes \
  $(find gen java ${java:+"$java"} -name '*.java')

echo "=== Step 5: Check the APIs the Java code calls ==="
# A phone only finds out when it runs the code that it lacks an API.
# Lint checks every call against the manifest's minSdkVersion first.
{
  echo '<project>'
  echo "  <sdk dir=\"$sdk\"/>"
  echo "  <root dir=\"$PWD\"/>"
  echo '  <module name="app" android="true" library="false" compile-sdk-version="36">'
  echo '    <manifest file="AndroidManifest.xml"/>'
  for f in $(find gen java ${java:+"$java"} -name '*.java'); do
    echo "    <src file=\"$f\"/>"
  done
  for j in $(echo "$classpath" | tr : ' '); do
    echo "    <classpath jar=\"$j\"/>"
  done
  echo '  </module>'
  echo '</project>'
} > lint-project.xml
# The build user has no home, and Java ignores $HOME.
ANDROID_HOME=$sdk JAVA_TOOL_OPTIONS="-Duser.home=$HOME" \
  "$sdk"/cmdline-tools/*/bin/lint \
  --project lint-project.xml --sdk-home "$sdk" \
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
R8_OPTS=-Xmx1g "$sdk"/cmdline-tools/*/bin/r8 \
  --release \
  --min-api 26 \
  --lib "$platform/android.jar" \
  --pg-conf keep.pro \
  --output dex_out \
  $(find classes -name "*.class") jars/*.jar

cp base.apk dex_out/*.dex "$out"/
