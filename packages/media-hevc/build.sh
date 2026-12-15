#!/bin/sh
# Build the media.hevc NEMESIS package.
#
#   packages/media-hevc/build.sh [--stage 1|2] [--out FILE] STOCK_DIR
#
# STOCK_DIR: the head unit's stock libOMX.TCC.VideoDec.so, libTCC_OMXCore.so and libstagefright.so
# (tools/make-payloads.sh). --stage 1: the decoder and the OMX core only (they load in the media
# service only); 2 (the default): also libstagefright.so, which every app and zygote load. Output:
# dist/media.hevc.zip unless --out; the same inputs give the same bytes.
#
# A LivePatch package: NEMESIS.data gets one [patch.N] section per library, run by bin/lp-delta.
# The package carries no vendor binaries: files/ gets lpatch deltas that rebuild each library on
# the head unit from its own stock file, lpatch itself (GPL-3.0, third_party/lpatch) and TARGETS.
# Each delta is checked here by rebuilding its library with the real lpatch (ARM, through qemu
# binfmt unless LPATCH names another command).
# Env: PY (python3 with bsdiff4), LPATCH.
set -eu
umask 022
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STAGE=2
OUT=$ROOT/dist/media.hevc.zip
while [ $# -gt 1 ]; do
    case "$1" in
        --stage) STAGE=$2; shift 2 ;;
        --out) OUT=$2; shift 2 ;;
        *) break ;;
    esac
done
[ $# = 1 ] && { [ "$STAGE" = 1 ] || [ "$STAGE" = 2 ]; } || {
    sed -n '2,/^set -eu/p' "$0" | sed -n 's/^# \{0,1\}//p'; exit 2; }
STOCK=$(cd "$1" && pwd)
PY=${PY:-python3}
LPATCH=${LPATCH:-$ROOT/third_party/lpatch/lpatch}
SRC=$ROOT/packages/media-hevc
WORK=$ROOT/build/media-hevc
PKG=$WORK/pkg
F=$PKG/files
case "$OUT" in /*) ;; *) OUT=$(pwd)/$OUT ;; esac

rm -rf "$WORK"
mkdir -p "$WORK/payload" "$PKG" "$(dirname "$OUT")"
sh "$ROOT/tools/make-payloads.sh" "$STOCK" "$WORK/payload" >/dev/null
cp -R "$SRC/bin" "$SRC/scripts" "$SRC/svc" "$PKG/"
mkdir -p "$F"

# name, path, stock md5, process the boot check looks at ("-": none, the decoder library is loaded
# per decoder); the decoder before the core that makes it visible
{
    echo "libOMX.TCC.VideoDec.so /system/lib/libOMX.TCC.VideoDec.so 2678ecf9d34164c7a23b14ad3eddcde8 -"
    echo "libTCC_OMXCore.so /system/lib/libTCC_OMXCore.so c1823a4beae7f5ae36e7f10b7e1af113 mediaserver"
    [ "$STAGE" = 1 ] || echo "libstagefright.so /system/lib/libstagefright.so 70633f9687112e04fca19c079e82995b zygote"
} > "$WORK/targets"

cp "$SRC/NEMESIS.data" "$PKG/NEMESIS.data"
: > "$F/TARGETS"
n=0
while read -r name live stock proc; do
    "$PY" -I "$ROOT/third_party/lpatch/mkdelta.py" "$STOCK/$name" "$WORK/payload/$name" "$F/$name.lpd" >/dev/null
    rm -f "$WORK/$name.check"
    $LPATCH delta "$F/$name.lpd" "$STOCK/$name" "$WORK/$name.check" >/dev/null
    cmp "$WORK/$name.check" "$WORK/payload/$name" || { echo "the delta for $name does not rebuild it" >&2; exit 1; }
    [ "$(md5sum < "$STOCK/$name" | cut -c1-32)" = "$stock" ] || { echo "$STOCK/$name is not the stock file" >&2; exit 1; }
    out=$(md5sum < "$WORK/payload/$name" | cut -c1-32)
    echo "$name $live $stock $out $proc" >> "$F/TARGETS"
    n=$((n + 1))
    printf '\n[patch.%d]\ntarget=%s\nengine=exec\ntool=bin/lp-delta\nargs=files/%s.lpd %s\n' \
        "$n" "$live" "$name" "$out" >> "$PKG/NEMESIS.data"
done < "$WORK/targets"
cp "$ROOT/third_party/lpatch/lpatch" "$F/lpatch"

# One fixed time and a sorted order, so the same inputs give the same zip bytes.
cd "$PKG"
chmod 0644 NEMESIS.data files/TARGETS files/*.lpd
chmod 0755 files/lpatch bin/* scripts/*.sh svc/*.sh
LIST=$( (echo NEMESIS.data; find bin files scripts svc -type f) | LC_ALL=C sort)
touch -t 202612100000.00 $LIST
rm -f "$OUT"
zip -q -X -D "$OUT" $LIST
echo "built $OUT (stage $STAGE: $(cut -d' ' -f1 files/TARGETS | tr '\n' ' '))"
md5sum "$OUT"
