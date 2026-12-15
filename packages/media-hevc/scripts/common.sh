#!/system/bin/sh
# media.hevc: H.265 decoding for apps on the head unit, through its own hardware decoder.
#
# A NEMESIS LivePatch package: nothing in /system is written. For each library in files/TARGETS a
# [patch.N] section in NEMESIS.data has LivePatch run bin/lp-delta, which rebuilds the patched copy
# from the unit's own stock file with an lpatch delta (lpatch refuses any other source). LivePatch
# keeps the copies on /data and mounts them over the stock files at every boot, before zygote
# starts; uninstalling takes them off at the next restart, and its safe mode boots stock after
# repeated failed boots.
#
# files/TARGETS, one line per library: <name> <path> <stock md5> <patched md5> <process>.
# <process> is where svc/check.sh looks after each boot to see which copy is loaded: a process
# that loaded the library before LivePatch mounted it keeps the stock copy until it restarts.
# "-" for none (the decoder library is loaded and unloaded with each decoder).

export PATH=/data/nemesis/bin:/sbin:/vendor/bin:/system/sbin:/system/bin:/system/xbin
# NEMESIS runs hooks and services with no umask: the log and state would be writable by all
umask 022

PKG=media.hevc
# the scripts set PKG_DIR from their own path (preinstall runs from NEMESIS's staging dir)
PKG_DIR=${PKG_DIR:-/data/nemesis/apps/media.hevc}
FILES=$PKG_DIR/files
TARGETS=$FILES/TARGETS
STATE_DIR=$PKG_DIR/state
CHECK_FILE=$STATE_DIR/check
LOG=/data/nemesis/logs/media.hevc.log
LOG_MAX=65536
CODECS_XML=/system/etc/media_codecs.xml
NEMESIS_BIN=/system/xbin/nemesis
GETPROP_BIN=/system/bin/getprop
# toolbox sleep by path (mksh's builtin sleep can't be replaced in the off-car tests), else the
# shell's own
SLEEP_BIN=/system/bin/sleep
PROC_DIR=/proc
# LivePatch's outputs; a farmed folder (another package adds a file there) links to them, so a
# process's maps show this path instead of the target's
LP_OUT=/data/nemesis/livepatch/out
BOOT_ID_FILE=/proc/sys/kernel/random/boot_id
# a library LivePatch never mounts: its device in a process's maps is the system partition's
REF_LIB=/system/lib/libc.so
NL='
'

log() {
    echo "$1"
    mkdir -p /data/nemesis/logs 2>/dev/null || true
    echo "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) $1" >> "$LOG" 2>/dev/null || true
}

# The log outlives the package (uninstalling leaves it, like LivePatch's own log, for a later
# look); past LOG_MAX bytes it starts again, keeping one older file. A log left writable by all
# (earlier versions) is made 644.
rotate_log() {
    local _size
    [ -f "$LOG" ] || return 0
    chmod 644 "$LOG" 2>/dev/null || true
    set -- $(ls -l "$LOG" 2>/dev/null)
    _size=${4:-0}
    case $_size in *[!0-9]*|"") return 0 ;; esac
    [ "$_size" -gt "$LOG_MAX" ] || return 0
    mv "$LOG" "$LOG.old" 2>/dev/null || true
}

toast() {
    am broadcast -a com.hkmc.intent.action.TOAST \
        -e com.hkmc.intent.extra.TOAST_MESSAGE "$1" \
        --ez com.hkmc.intent.extra.TOAST_POPUPSHOWING true >/dev/null 2>&1 || true
}

pause() { "$SLEEP_BIN" "$1" 2>/dev/null || sleep "$1"; }

android_up() { [ "$("$GETPROP_BIN" sys.boot_completed 2>/dev/null)" = 1 ]; }

boot_id() {
    local _id=""
    [ -f "$BOOT_ID_FILE" ] || return 1
    read -r _id < "$BOOT_ID_FILE" || [ -n "$_id" ] || return 1
    echo "$_id"
}

# for_targets <fn>: <fn> name path stock-md5 patched-md5 process, for each line of TARGETS
for_targets() {
    local _n _p _s _o _c _rc=0
    [ -f "$TARGETS" ] || return 1
    while read -r _n _p _s _o _c || [ -n "$_n" ]; do
        [ -n "$_n" ] || continue
        "$1" "$_n" "$_p" "$_s" "$_o" "$_c" || _rc=1
    done < "$TARGETS"
    return $_rc
}

# The system decoder list (MediaCodecList) must name the decoder for video/hevc, outside comments.
codecs_list_hevc() {
    local _line _rest _in_comment=0
    [ -f "$CODECS_XML" ] || return 1
    while IFS= read -r _line || [ -n "$_line" ]; do
        while [ -n "$_line" ]; do
            if [ "$_in_comment" = 1 ]; then
                case "$_line" in
                    *'-->'*) _line=${_line#*-->}; _in_comment=0 ;;
                    *) _line="" ;;
                esac
                continue
            fi
            _rest=$_line
            case "$_line" in
                *'<!--'*) _rest=${_line%%<!--*}; _line=${_line#*<!--}; _in_comment=1 ;;
                *) _line="" ;;
            esac
            case "$_rest" in
                *'name="OMX.TCC.hevcdec"'*'type="video/hevc"'*) return 0 ;;
            esac
        done
    done < "$CODECS_XML"
    return 1
}

# lp_status: the first line of `nemesis livepatch status` ("wrapper=N safe=N"); fails without
# LivePatch
lp_status() {
    local _out
    _out=$("$NEMESIS_BIN" livepatch status 2>/dev/null) || return 1
    case $_out in
        wrapper=*) echo "${_out%%$NL*}" ;;
        *) return 1 ;;
    esac
}

# lp_target <path>: LivePatch's state for one target (mounted, farmed, unmounted), or "not listed"
lp_target() {
    local _path=$1 _out _line _found="not listed" _ifs=$IFS
    _out=$("$NEMESIS_BIN" livepatch status 2>/dev/null) || { echo "no LivePatch"; return 1; }
    IFS=$NL
    for _line in $_out; do
        IFS=$_ifs
        set -- $_line
        [ "${1:-}" = "$_path" ] && _found=${2:-}
        IFS=$NL
    done
    IFS=$_ifs
    echo "$_found"
}

# pid_of <name>: the pid of the process named <name> (its last ps field, or that path's last part).
# ps's whole output is read before looking: a reader that stops early can kill ps with SIGPIPE,
# and the unit keeps a tombstone for that.
pid_of() {
    local _name=$1 _out _line _w _last _ifs=$IFS
    _out=$(ps 2>/dev/null)
    IFS=$NL
    for _line in $_out; do
        IFS=$_ifs
        set -- $_line
        _last=""
        for _w in $_line; do _last=$_w; done
        case $_last in
            "$_name"|*/"$_name") echo "${2:-}"; return 0 ;;
        esac
        IFS=$NL
    done
    IFS=$_ifs
}

# map_state <pid> <path>: which copy of <path> that process has loaded:
#   patched                           LivePatch's copy (another device than the system partition,
#                                     and the inode now seen at <path>; or its out/ path, farmed)
#   stock (loaded before the mount)   the system partition's file, while <path> now shows another
#   stock (not mounted)               the system partition's file, still the one at <path>
#   older copy (replaced since it was loaded)
#                                     a copy LivePatch has since rebuilt (an update or repair
#                                     unlinks the old output; the maps show " (deleted)" after
#                                     the path); the new one comes with the next restart
#   other copy (<dev> <inode>)        neither
#   not loaded / unreadable
map_state() {
    local _pid=$1 _path=$2 _a _pm _o _d _i _f _dev="" _ino="" _ref="" _n=0 _view
    [ -n "$_pid" ] && [ -f "$PROC_DIR/$_pid/maps" ] || { echo unreadable; return; }
    while read -r _a _pm _o _d _i _f; do
        _n=$((_n + 1))
        case $_f in
            "$_path") [ -n "$_ino" ] || { _dev=$_d; _ino=$_i; } ;;
            "$LP_OUT$_path") [ -n "$_ino" ] || { _dev=out; _ino=$_i; } ;;
            "$_path (deleted)"|"$LP_OUT$_path (deleted)") [ -n "$_ino" ] || { _dev=gone; _ino=$_i; } ;;
            "$REF_LIB") [ -n "$_ref" ] || _ref=$_d ;;
        esac
    done 2>/dev/null < "$PROC_DIR/$_pid/maps"
    [ "$_n" -gt 0 ] || { echo unreadable; return; }
    [ -n "$_ino" ] || { echo "not loaded"; return; }
    [ "$_dev" = out ] && { echo patched; return; }
    [ "$_dev" = gone ] && { echo "older copy (replaced since it was loaded)"; return; }
    set -- $(ls -i "$_path" 2>/dev/null)
    _view=${1:-}
    if [ -n "$_ref" ] && [ "$_dev" != "$_ref" ]; then
        if [ "$_ino" = "$_view" ]; then echo patched; else echo "other copy ($_dev $_ino)"; fi
    elif [ "$_ino" = "$_view" ]; then
        echo "stock (not mounted)"
    else
        echo "stock (loaded before the mount)"
    fi
}
