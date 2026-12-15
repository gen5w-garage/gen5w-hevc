#!/system/bin/sh
# Preinstall. NEMESIS runs it from its staging dir (/data/local/tmp/nemesis/stage/media.hevc),
# before LivePatch builds anything: refuse when LivePatch can't do the job. LivePatch then runs
# bin/lp-delta for each library, which builds only from the exact stock file.
case $0 in */scripts/pre.sh) cd "${0%/scripts/pre.sh}" || exit 1 ;; esac
PKG_DIR=$PWD
. ./scripts/common.sh

refuse() {
    log "FAIL: $1 - refusing"
    toast "H.265 not installed: $2 Nothing was changed."
    exit 1
}

log "preinstall $PKG"
[ -s "$TARGETS" ] || refuse "$TARGETS missing" "the package is incomplete."
[ -x "$NEMESIS_BIN" ] || refuse "$NEMESIS_BIN missing" "NEMESIS is missing."
st=$(lp_status) || refuse "no NEMESIS LivePatch (nemesis livepatch status failed)" \
    "this needs NEMESIS LivePatch (1.17 or later)."
case $st in
    *wrapper=1*) ;;
    *) refuse "LivePatch's start-up hook is not installed ($st)" "NEMESIS LivePatch is not active." ;;
esac
case $st in
    *safe=1*) refuse "LivePatch safe mode is on ($st)" "LivePatch safe mode is on." ;;
esac
codecs_list_hevc || refuse "$CODECS_XML does not list OMX.TCC.hevcdec for video/hevc" \
    "the system decoder list no longer names the H.265 decoder."
log "preinstall ok ($st): LivePatch builds the libraries next"
exit 0
