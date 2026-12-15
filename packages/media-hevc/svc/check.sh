#!/system/bin/sh
# media.hevc boot check: a NEMESIS service (mode=background), once per boot. Once Android is up, it
# looks at which copy of each library the process named in files/TARGETS has loaded. LivePatch
# mounts the patched copies before zygote starts; a process that loaded a library before that
# keeps the stock copy until it restarts, and then H.265 is missing for that boot. The result goes
# to state/check (shown by bin/status.sh) and the log. It only reads.
case $0 in
    */svc/check.sh) PKG_DIR=${0%/svc/check.sh} ;;
esac
. "${PKG_DIR:-/data/nemesis/apps/media.hevc}/scripts/common.sh"

# Android up within 10 min (5 s steps); each library loaded within 10 more (10 s steps): the
# media service loads the OMX core at the first media use (the welcome clip, on this unit).
BOOT_STEPS=120
LOAD_STEPS=60

rotate_log
# NEMESIS starts its services at boot, before Android is up. Android already up means something
# else started this check: an install or update (LivePatch mounts the libraries at the restart
# after it, which may come within seconds), or a start by hand. Then it looks once, without
# waiting for a library to be loaded. (At boot nothing is logged before Android is up: the unit
# sets its clock later.)
UP_AT_START=0
if android_up; then
    UP_AT_START=1
    log "check: started with Android already up (an install, an update or a start by hand): one look, no waiting"
fi
n=0
until android_up; do
    n=$((n + 1))
    if [ "$n" -gt "$BOOT_STEPS" ]; then
        log "check: Android not up after 10 min; not checked"
        exit 0
    fi
    pause 5
done

RESULT=""
PENDING=0
PENDING_WHAT=""
STOCK_BEFORE=0
NOT_MOUNTED=0
# one line per library: LivePatch's state for it, and which copy its process has loaded
check_one() {
    local _lp _st _pid _line
    _lp=$(lp_target "$2")
    case $_lp in mounted|farmed) ;; *) NOT_MOUNTED=1 ;; esac
    _line="$1: $_lp"
    if [ "$5" != - ]; then
        _pid=$(pid_of "$5")
        if [ -z "$_pid" ]; then
            _st="no $5 process"
        else
            _st=$(map_state "$_pid" "$2")
        fi
        case $_st in
            "not loaded") PENDING=1; PENDING_WHAT="$5 to load $1" ;;
            "stock (loaded before the mount)") STOCK_BEFORE=1 ;;
        esac
        _line="$_line, in $5: $_st"
    fi
    RESULT="$RESULT$_line$NL"
}
n=0
while :; do
    RESULT=""
    PENDING=0
    STOCK_BEFORE=0
    NOT_MOUNTED=0
    for_targets check_one
    [ "$PENDING" = 0 ] && break
    [ "$UP_AT_START" = 1 ] && break
    n=$((n + 1))
    [ "$n" -ge "$LOAD_STEPS" ] && break
    [ "$n" = 1 ] && log "check: waiting up to 10 min for $PENDING_WHAT"
    pause 10
done

mkdir -p "$STATE_DIR" 2>/dev/null
chmod 755 "$STATE_DIR" 2>/dev/null
{
    echo "boot $(boot_id)"
    echo "time $(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
    [ "$UP_AT_START" = 0 ] || echo "started with Android already up (as after an install or update)"
    [ -z "$RESULT" ] || echo "${RESULT%$NL}"
} > "$STATE_DIR/check.new" 2>/dev/null && mv "$STATE_DIR/check.new" "$CHECK_FILE" 2>/dev/null
_ifs=$IFS
IFS=$NL
for _line in $RESULT; do
    IFS=$_ifs
    log "check: $_line"
done
IFS=$_ifs
if [ "$NOT_MOUNTED" = 1 ]; then
    case $(lp_status) in
        *safe=1*) log "check: WARN LivePatch safe mode is on: the libraries stay stock and H.265 is off" ;;
        *)
            if [ "$UP_AT_START" = 1 ]; then
                log "check: not every library is mounted; this check started with Android already up, as after an install or update, and LivePatch mounts them at the restart after one"
            else
                log "check: WARN not every library is mounted by LivePatch (see its livepatch-media.hevc.log); H.265 may be off"
            fi ;;
    esac
fi
if [ "$STOCK_BEFORE" = 1 ]; then
    log "check: WARN a process loaded a stock library before LivePatch mounted the patched one; H.265 is off until the head unit restarts"
    toast "H.265 is off this time: the media service started too early. Restart the head unit to use it."
fi
exit 0
