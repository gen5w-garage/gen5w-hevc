#!/system/bin/sh
# Safe-mode stick: turns NEMESIS LivePatch safe mode on and restarts the head unit, so it starts
# with every LivePatch package's patches off. The packages stay installed.
#
# NEMESIS's USB Handler runs this as root from the stick's root folder. With Android down it runs
# it without asking, because NEMESIS.emergency is on the stick (NEMESIS mounts the stick itself
# once Android has been down for about 20 s); with Android up it asks first. When safe mode is
# already on it does nothing, so a stick left in can't restart the unit over and over.
# Afterwards: remove the stick, fix or uninstall the package at fault, then
# `nemesis livepatch safe off`.
export PATH=/data/nemesis/bin:/sbin:/vendor/bin:/system/sbin:/system/bin:/system/xbin
umask 022
NEMESIS_BIN=/system/xbin/nemesis
LOGS=/data/nemesis/logs

log() {
    echo "$1"
    _line="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) safe-mode stick: $1"
    echo "$_line" >> ./safe-mode-stick.log 2>/dev/null || true
    mkdir -p "$LOGS" 2>/dev/null || true
    echo "$_line" >> "$LOGS/safe-mode-stick.log" 2>/dev/null || true
}

st=$("$NEMESIS_BIN" livepatch status 2>/dev/null) || {
    log "FAIL: nemesis livepatch status failed; nothing changed"
    exit 1
}
case $st in
    wrapper=*) ;;
    *) log "FAIL: nemesis livepatch status gave no state; nothing changed"; exit 1 ;;
esac
case $st in
    *safe=1*) log "safe mode is already on; nothing to do"; exit 0 ;;
esac
"$NEMESIS_BIN" livepatch safe on > /dev/null 2>&1 || {
    log "FAIL: nemesis livepatch safe on failed; nothing changed"
    exit 1
}
log "safe mode on; restarting the head unit"
sync
/system/bin/reboot
log "FAIL: the restart did not happen; restart the head unit by hand"
exit 1
