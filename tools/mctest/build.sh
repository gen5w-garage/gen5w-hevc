#!/bin/sh
# Build tools/mctest/mctest.jar (dex, for app_process on the head unit).
#   ANDROID_HOME=<sdk with platforms/android-19 and build-tools/34.0.0> sh tools/mctest/build.sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
: "${ANDROID_HOME:?ANDROID_HOME=<sdk>}"
B=$HERE/build
rm -rf "$B" "$HERE/mctest.jar"
mkdir -p "$B/classes" "$B/dex"
javac -source 8 -target 8 -Xlint:-options -bootclasspath "$ANDROID_HOME/platforms/android-19/android.jar" \
    -d "$B/classes" "$HERE/src/mctest/Main.java"
"$ANDROID_HOME/build-tools/34.0.0/d8" --min-api 19 --lib "$ANDROID_HOME/platforms/android-19/android.jar" --output "$B/dex" $(find "$B/classes" -name '*.class')
touch -t 202612100000.00 "$B/dex/classes.dex"
( cd "$B/dex" && zip -q -0 -X "$HERE/mctest.jar" classes.dex )
rm -rf "$B"
echo "built $HERE/mctest.jar"
md5sum "$HERE/mctest.jar"
