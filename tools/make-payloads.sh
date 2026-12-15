#!/bin/sh
# Make the package's three payloads from the head unit's stock libraries.
#
#   tools/make-payloads.sh STOCK_DIR OUT_DIR
#
# STOCK_DIR holds the head unit's libOMX.TCC.VideoDec.so, libTCC_OMXCore.so and libstagefright.so
# (pulled from /system/lib). Each must have the stock md5 below; each result must have the md5
# below (the patch scripts check every byte they change, so the same input gives the same output).
#   libOMX.TCC.VideoDec.so  patch_hevccfg -> patch_hevcjoin (first) -> patch_hevcprofile
#   libTCC_OMXCore.so       patch_omxcore
#   libstagefright.so       patch_acodec
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
[ $# = 2 ] || { sed -n '2,/^set -eu/p' "$0" | sed -n 's/^# \{0,1\}//p'; exit 2; }
STOCK=$1
OUT=$2
PY=${PY:-python3}
P=$HERE/patch

check() {
    got=$(md5sum < "$1" | cut -c1-32)
    [ "$got" = "$2" ] || { echo "$1: md5 $got, want $2" >&2; exit 1; }
}
check "$STOCK/libOMX.TCC.VideoDec.so" 2678ecf9d34164c7a23b14ad3eddcde8
check "$STOCK/libTCC_OMXCore.so" c1823a4beae7f5ae36e7f10b7e1af113
check "$STOCK/libstagefright.so" 70633f9687112e04fca19c079e82995b

mkdir -p "$OUT"
T=$(mktemp -d "$OUT/.work-XXXXXX")
trap 'rm -rf "$T"' EXIT
"$PY" -I "$P/patch_hevccfg.py" "$STOCK/libOMX.TCC.VideoDec.so" "$T/cfg.so" >/dev/null
"$PY" -I "$P/patch_hevcjoin.py" "$T/cfg.so" "$T/first.so" first >/dev/null
"$PY" -I "$P/patch_hevcprofile.py" "$T/first.so" "$OUT/libOMX.TCC.VideoDec.so" >/dev/null
"$PY" -I "$P/patch_omxcore.py" "$STOCK/libTCC_OMXCore.so" "$OUT/libTCC_OMXCore.so" >/dev/null
"$PY" -I "$P/patch_acodec.py" "$STOCK/libstagefright.so" "$OUT/libstagefright.so" >/dev/null
check "$OUT/libOMX.TCC.VideoDec.so" 97fe16ea8b447c3512dbd7e8e7c6b8c2
check "$OUT/libTCC_OMXCore.so" 30b71de535db198b186dd47b55fe2aad
check "$OUT/libstagefright.so" d1e62d74f06e60458381fe9b7fc5341c
( cd "$OUT" && md5sum libOMX.TCC.VideoDec.so libTCC_OMXCore.so libstagefright.so )
