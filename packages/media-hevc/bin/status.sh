#!/system/bin/sh
# media.hevc status: LivePatch's state for each library, the last boot check, which copy each
# process has loaded now, and the system decoder list. Reads only.
case $0 in
    */bin/status.sh) PKG_DIR=${0%/bin/status.sh} ;;
esac
. "${PKG_DIR:-/data/nemesis/apps/media.hevc}/scripts/common.sh"

if st=$(lp_status); then
    echo "LivePatch: $st"
else
    echo "LivePatch: not available"
fi
show_one() {
    local _now=""
    [ "$5" = - ] || _now=", in $5 now: $(map_state "$(pid_of "$5")" "$2")"
    echo "$1: $(lp_target "$2")$_now"
}
for_targets show_one
if [ -f "$CHECK_FILE" ]; then
    _boot=""
    read -r _w _boot < "$CHECK_FILE"
    if [ "$_boot" = "$(boot_id)" ]; then
        echo "boot check (this boot):"
    else
        echo "boot check (an earlier boot):"
    fi
    while read -r _line; do
        case $_line in boot\ *) ;; *) echo "  $_line" ;; esac
    done < "$CHECK_FILE"
else
    echo "boot check: none yet"
fi
if codecs_list_hevc; then
    echo "decoder list: names OMX.TCC.hevcdec for video/hevc"
else
    echo "decoder list: does not name OMX.TCC.hevcdec for video/hevc"
fi
exit 0
