#!/bin/bash
# Off-car test of the media.hevc LivePatch package, under a stand-in head unit.
#
#   STOCK=<dir with the three stock libraries> bash tools/test-media-hevc.sh [shell ...]
#
# Builds both stages, then for each shell given (default: sh and mksh):
#   - runs bin/lp-delta for each [patch.N] the way NEMESIS LivePatch 1.17.2 does: from its own
#     copy of the package (everything but scripts/ and NEMESIS.data, mode bits lost, the tool made
#     executable), in that copy's tools/ folder, as `<tool> <args> <in> <out>`; also from the
#     package root, as later NEMESIS documents it. files/lpatch is the real ARM binary (qemu
#     binfmt). The tool is run through the shell under test, as its #!/system/bin/sh would be.
#   - runs scripts/pre.sh from a staging dir against a stand-in `nemesis livepatch status`;
#   - runs svc/check.sh and bin/status.sh against stand-in /proc/<pid>/maps, ps and ls -i;
#   - runs the safe-mode stick's script (recovery/safe-mode-stick) against a stand-in nemesis.
# Scripts run with umask 000, as NEMESIS runs hooks and services.
# /system, /data and /proc are moved into a sandbox per case, and the scripts' PATH has only
# toolbox stand-ins (tools/toolbox-stubs.sh: no grep, sed, awk, printf, head or tail) plus
# md5, getprop, am, ps and nemesis. sleep only counts. KEEP=1 keeps the sandbox. Exit 0 when every
# check passes.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
. "$HERE/toolbox-stubs.sh"
STOCK=${STOCK:?STOCK=<dir with the stock libraries>}
PY=${PY:-python3}
SHELLS=${*:-sh mksh}
PAY_DEC=97fe16ea8b447c3512dbd7e8e7c6b8c2
PAY_CORE=30b71de535db198b186dd47b55fe2aad
PAY_SF=d1e62d74f06e60458381fe9b7fc5341c

W=$(mktemp -d "${TMPDIR:-/tmp}/media-hevc-test-XXXXXX")
trap '[ -n "${KEEP:-}" ] && echo "kept $W" || rm -rf "$W"' EXIT
fails=0
SHNAME=""
check() {
    if eval "$2"; then echo "PASS [$SHNAME] $1"; else echo "FAIL [$SHNAME] $1"; fails=$((fails + 1)); fi
}

PY=$PY sh "$ROOT/packages/media-hevc/build.sh" --stage 1 --out "$W/stage1.zip" "$STOCK" >/dev/null || exit 1
PY=$PY sh "$ROOT/packages/media-hevc/build.sh" --stage 2 --out "$W/stage2.zip" "$STOCK" >/dev/null || exit 1
PY=$PY sh "$ROOT/packages/media-hevc/build.sh" --stage 2 --out "$W/stage2b.zip" "$STOCK" >/dev/null || exit 1

md5_of() { md5sum < "$1" | cut -c1-32; }
ino_of() { ls -i "$1" | cut -d' ' -f1; }

CODECS_OK='<MediaCodecs>
    <Decoders>
        <MediaCodec name="OMX.TCC.avcdec" type="video/avc" />
	<MediaCodec name="OMX.TCC.hevcdec" type="video/hevc" />
    </Decoders>
</MediaCodecs>'

# new_car <dir>: a stand-in head unit with the stock libraries, LivePatch on, at boot: Android
# comes up at the first sleep (NEMESIS starts its services before Android). android_up_now: Android
# already up when the check starts, as after an install.
new_car() {
    local S=$1
    rm -rf "$S"
    mkdir -p "$S/system/lib" "$S/system/etc" "$S/system/bin" "$S/system/xbin" "$S/data/nemesis/apps" \
        "$S/data/local/tmp" "$S/proc/sys/kernel/random" "$S/log"
    cp "$STOCK/libOMX.TCC.VideoDec.so" "$STOCK/libTCC_OMXCore.so" "$STOCK/libstagefright.so" "$S/system/lib/"
    echo libc > "$S/system/lib/libc.so"
    echo "$CODECS_OK" > "$S/system/etc/media_codecs.xml"
    echo "boot-1" > "$S/proc/sys/kernel/random/boot_id"
    echo "sys.boot_completed=" > "$S/props"
    echo 1 > "$S/boot-after"
    echo "wrapper=1 safe=0" > "$S/lp-status"
    cat > "$S/ps.txt" <<'EOF'
USER     PID   PPID  VSIZE  RSS     WCHAN    PC         NAME
root      165   1     846952 41220 ffffffff 00000000 S zygote
media     167   1     33212  9664  ffffffff 00000000 S /system/bin/mediaserver
EOF
    make_toolbox "$S/system/bin"
    # toolbox ls: -l prints "<mode> <owner> <group> <size> <date> <time> <name>" (no link count),
    # -i "<inode> <name>"; other options refused
    cat > "$S/system/bin/ls" <<'EOF'
#!/bin/sh
case "${1:-}" in
    -l) shift; for _f in "$@"; do set -- $(/usr/bin/stat -c '%A %U %G %s %y' "$_f") || exit 1
            echo "$1 $2 $3 $4 $5 ${6%:*} $_f"; done ;;
    -i) shift; for _f in "$@"; do /usr/bin/stat -c '%i %n' "$_f" || exit 1; done ;;
    -*) [ -z "${TOOLBOX_REFUSED:-}" ] || echo "ls $*" >> "$TOOLBOX_REFUSED"
        echo "ls: $1: No such file or directory" >&2; exit 255 ;;
    *) exec /usr/bin/ls "$@" ;;
esac
EOF
    cat > "$S/system/bin/md5" <<'EOF'
#!/bin/sh
for _f in "$@"; do
    [ -f "$_f" ] || { echo "could not open $_f" >&2; exit 1; }
    set -- $(/usr/bin/md5sum "$_f")
    echo "$1  $_f"
done
EOF
    cat > "$S/system/bin/getprop" <<EOF
#!/bin/sh
while IFS='=' read -r _k _v; do [ "\$_k" = "\$1" ] && { echo "\$_v"; exit 0; }; done < "$S/props"
echo ""
EOF
    cat > "$S/system/bin/am" <<EOF
#!/bin/sh
echo "\$*" >> "$S/log/toasts"
EOF
    # ps: ps.txt, then with ps-more (after a pause) those lines too; log/ps-done once it has
    # written everything (a reader that stopped early kills it, as SIGPIPE does on the car)
    cat > "$S/system/bin/ps" <<EOF
#!/bin/sh
/usr/bin/cat "$S/ps.txt" || exit 141
if [ -f "$S/ps-more" ]; then
    /usr/bin/sleep 0.3
    /usr/bin/cat "$S/ps-more" || exit 141
fi
/usr/bin/touch "$S/log/ps-done"
EOF
    # nemesis: `livepatch status` (from lp-status, then lp-targets; none without lp-status) and
    # `livepatch safe on` (sets safe=1; fails with safe-on-fails)
    cat > "$S/system/xbin/nemesis" <<EOF
#!/bin/sh
echo "\$*" >> "$S/log/nemesis"
if [ "\$1 \$2" = "livepatch status" ] && [ -f "$S/lp-status" ]; then
    /usr/bin/cat "$S/lp-status"
    [ -f "$S/lp-targets" ] && /usr/bin/cat "$S/lp-targets"
    exit 0
fi
if [ "\$*" = "livepatch safe on" ] && [ -f "$S/lp-status" ] && [ ! -f "$S/safe-on-fails" ]; then
    echo "wrapper=1 safe=1" > "$S/lp-status"
    echo "safe mode on"
    exit 0
fi
echo "usage: nemesis ..." >&2
exit 1
EOF
    # sleep: counted; with boot-after N, Android comes up at the Nth sleep. The package log as it
    # was at the first 10 s sleep is kept (log/at-first-10).
    cat > "$S/system/bin/sleep" <<EOF
#!/bin/sh
[ "\$1" != 10 ] || [ -e "$S/log/at-first-10" ] || /usr/bin/cp "$S/data/nemesis/logs/media.hevc.log" "$S/log/at-first-10" 2>/dev/null || : > "$S/log/at-first-10"
echo "\$1" >> "$S/log/sleeps"
if [ -f "$S/boot-after" ]; then
    _n=\$(/usr/bin/wc -l < "$S/log/sleeps")
    [ "\$_n" -ge "\$(/usr/bin/cat "$S/boot-after")" ] && echo "sys.boot_completed=1" > "$S/props"
fi
exit 0
EOF
    # reboot: recorded (on the car it doesn't return)
    cat > "$S/system/bin/reboot" <<EOF
#!/bin/sh
echo "reboot \$*" >> "$S/log/reboot"
EOF
    chmod +x "$S/system/bin/md5" "$S/system/bin/getprop" "$S/system/bin/am" "$S/system/bin/ps" \
        "$S/system/xbin/nemesis" "$S/system/bin/sleep" "$S/system/bin/reboot"
    make_tripwires "$S/system/xbin"
}
sleeps() { [ -f "$1/log/sleeps" ] && wc -l < "$1/log/sleeps" || echo 0; }
android_up_now() { echo "sys.boot_completed=1" > "$1/props"; rm -f "$1/boot-after"; }
mode_of() { stat -c %a "$1" 2>/dev/null; }

# unpack <zip> <dir> <car>: the package with its absolute paths moved into the car's sandbox
unpack() {
    local Z=$1 D=$2 S=$3 f
    rm -rf "$D"
    mkdir -p "$D"
    ( cd "$D" && unzip -q "$Z" )
    for f in $(cd "$D" && find . -name '*.sh' -o -name NEMESIS.data -o -name TARGETS); do
        sed -i -e "s|/system/|$S/system/|g; s|/data/|$S/data/|g; s|/proc/|$S/proc/|g; s|=/proc\$|=$S/proc|" \
            -e "s|^export PATH=.*|export PATH=$S/system/bin:$S/system/xbin|" "$D/$f"
    done
}

# lp_build <car> <unpacked package> [root]: each [patch.N] of NEMESIS.data (paths already in the
# sandbox), as LivePatch 1.17.2 runs it (see the header), with <in> the car's library as it is.
# Per library: log/lp-<name>.rc, .out; the result in livepatch/out/<name>.
lp_build() {
    local S=$1 P=$2 where=${3:-tools} L=$1/data/nemesis/livepatch T
    local pdir=$L/work/media.hevc/pkg n target tool args name rc
    rm -rf "$pdir" "$L/out" "$L/tmp"
    mkdir -p "$pdir/tools" "$L/out" "$L/tmp"
    ( cd "$P" && tar cf - --exclude=./scripts --exclude=./NEMESIS.data . ) | ( cd "$pdir/tools" && tar xf - )
    find "$pdir/tools" -type f -exec chmod 644 {} +
    awk -F= '/^\[patch\./{n++} n && $1=="target"{t[n]=$2} n && $1=="tool"{o[n]=$2}
             n && $1=="args"{a[n]=substr($0,6)} END{for(i=1;i<=n;i++) print t[i] "\t" o[i] "\t" a[i]}' \
        "$P/NEMESIS.data" > "$S/log/patches"
    while IFS=$'\t' read -r target tool args; do
        name=${target##*/}
        T=$pdir/tools/$tool
        chmod 755 "$T"
        rm -f "$L/tmp/step0"
        ( cd "$pdir/$( [ "$where" = root ] && echo . || echo tools )" &&
            PATH=$S/system/bin:$S/system/xbin TOOLBOX_REFUSED=$S/log/refused \
            $SHELL_UNDER "$T" $args "$target" "$L/tmp/step0" ) > "$S/log/lp-$name.out" 2>&1
        rc=$?
        echo $rc > "$S/log/lp-$name.rc"
        [ "$rc" = 0 ] && [ -f "$L/tmp/step0" ] && mv "$L/tmp/step0" "$L/out/$name"
    done < "$S/log/patches"
    return 0
}
lp_rc() { cat "$1/log/lp-$2.rc" 2>/dev/null; }
lp_last() { tail -n 1 "$1/log/lp-$2.out" 2>/dev/null; }
lp_out() { echo "$1/data/nemesis/livepatch/out/$2"; }

# mount_outputs <car>: what boot-apply's bind mounts show: each built library at its /system path
# (a new inode); the stock files keep theirs in stock/ (what a process mapped before the mount sees)
mount_outputs() {
    local S=$1 f
    mkdir -p "$S/stock"
    for f in "$S"/data/nemesis/livepatch/out/*; do
        [ -f "$f" ] || continue
        cp "$S/system/lib/${f##*/}" "$S/stock/${f##*/}"
        cp "$f" "$S/system/lib/${f##*/}.new"
        mv "$S/system/lib/${f##*/}.new" "$S/system/lib/${f##*/}"
    done
}
# maps <car> <pid> <name:dev:inode>...: that process's maps, with libc on the system partition
maps() {
    local S=$1 pid=$2 e
    shift 2
    mkdir -p "$S/proc/$pid"
    {
        echo "b6ed9000-b6ef9000 r--p 00000000 00:0f 9379       /dev/binder"
        echo "b6f00000-b6f40000 r-xp 00000000 b3:03 $(ino_of "$S/system/lib/libc.so")       $S/system/lib/libc.so"
        for e in "$@"; do
            echo "b5000000-b5100000 r-xp 00000000 ${e#*:}       $S/system/lib/${e%%:*}"
        done
        echo "bef00000-bef21000 rw-p 00000000 00:00 0          [stack]"
    } > "$S/proc/$pid/maps"
}
# map_line <car> <name> patched|stock-before|stock-same: "<name>:<dev> <inode>" for maps()
map_line() {
    case $3 in
        patched) echo "$2:b3:05 $(ino_of "$1/system/lib/$2")" ;;
        stock-before) echo "$2:b3:03 $(ino_of "$1/stock/$2")" ;;
        stock-same) echo "$2:b3:03 $(ino_of "$1/system/lib/$2")" ;;
    esac
}
pkg_dir() { echo "$1/data/nemesis/apps/media.hevc"; }
# lp_mounted <car>: `nemesis livepatch status` lists every target of the installed package mounted
lp_mounted() {
    local n p rest
    : > "$1/lp-targets"
    while read -r n p rest; do echo "$p mounted" >> "$1/lp-targets"; done < "$(pkg_dir "$1")/files/TARGETS"
}
install_tree() { unpack "$2" "$(pkg_dir "$1")" "$1"; }
run_check() {
    ( umask 000; TOOLBOX_REFUSED=$1/log/refused $SHELL_UNDER "$(pkg_dir "$1")/svc/check.sh" ) > "$1/log/check.out" 2>&1
    echo $? > "$1/log/check.rc"
}
run_status() {
    ( umask 000; TOOLBOX_REFUSED=$1/log/refused $SHELL_UNDER "$(pkg_dir "$1")/bin/status.sh" ) > "$1/log/status.out" 2>&1
}
run_pre() {
    local S=$1 ST=$1/data/local/tmp/nemesis/stage/media.hevc
    unpack "$2" "$ST" "$S"
    ( cd "$S" && umask 000 && TOOLBOX_REFUSED=$S/log/refused $SHELL_UNDER "$ST/scripts/pre.sh" ) > "$S/log/pre.out" 2>&1
    echo $? > "$S/log/pre.rc"
}
# run_stick <car>: the safe-mode stick's script from a stand-in stick (usb/), as the USB Handler
# runs it (cwd the stick's root), with its absolute paths moved into the sandbox
run_stick() {
    local S=$1 U=$1/usb
    rm -rf "$U"; mkdir -p "$U"
    cp "$ROOT"/recovery/safe-mode-stick/NEMESIS.* "$U/"
    sed -i -e "s|/system/|$S/system/|g; s|/data/|$S/data/|g" \
        -e "s|^export PATH=.*|export PATH=$S/system/bin:$S/system/xbin|" "$U/NEMESIS.sh"
    ( cd "$U" && umask 000 && TOOLBOX_REFUSED=$S/log/refused $SHELL_UNDER ./NEMESIS.sh ) > "$S/log/stick.out" 2>&1
    echo $? > "$S/log/stick.rc"
}
rc() { cat "$1/log/$2.rc" 2>/dev/null; }
no_refused() { [ ! -s "$1/log/refused" ]; }
check_file() { cat "$(pkg_dir "$1")/state/check" 2>/dev/null; }
LOGF() { echo "$1/data/nemesis/logs/media.hevc.log"; }

for SHNAME in $SHELLS; do
    SHELL_UNDER=$(command -v "$SHNAME") || { echo "no $SHNAME"; fails=$((fails + 1)); continue; }

    # 1. LivePatch builds stage 2 from the stock files
    C=$W/$SHNAME-lp2; new_car "$C"; unpack "$W/stage2.zip" "$C/pkg" "$C"; lp_build "$C" "$C/pkg"
    check "lp: stage 2 builds all three (exit 0)" '[ "$(lp_rc "$C" libOMX.TCC.VideoDec.so)$(lp_rc "$C" libTCC_OMXCore.so)$(lp_rc "$C" libstagefright.so)" = 000 ]'
    check "lp: outputs are the patched libraries" '[ "$(md5_of "$(lp_out "$C" libOMX.TCC.VideoDec.so)")" = $PAY_DEC ] && [ "$(md5_of "$(lp_out "$C" libTCC_OMXCore.so)")" = $PAY_CORE ] && [ "$(md5_of "$(lp_out "$C" libstagefright.so)")" = $PAY_SF ]'
    check "lp: last line names the rebuilt library" '[ "$(lp_last "$C" libstagefright.so)" = "lp-delta: libstagefright.so rebuilt ($PAY_SF)" ]'
    check "lp: toolbox only, stock files untouched" 'no_refused "$C" && [ "$(md5_of "$C/system/lib/libstagefright.so")" = 70633f9687112e04fca19c079e82995b ]'

    # 2. stage 1: two libraries; run from the package root instead of tools/
    C=$W/$SHNAME-lp1; new_car "$C"; unpack "$W/stage1.zip" "$C/pkg" "$C"; lp_build "$C" "$C/pkg" root
    check "lp: stage 1 from the package root builds two" '[ "$(lp_rc "$C" libOMX.TCC.VideoDec.so)$(lp_rc "$C" libTCC_OMXCore.so)" = 00 ] && [ ! -e "$C/log/lp-libstagefright.so.rc" ] && [ "$(md5_of "$(lp_out "$C" libTCC_OMXCore.so)")" = $PAY_CORE ]'

    # 3. already patched: passed through (10), nothing written
    C=$W/$SHNAME-lp-done; new_car "$C"; unpack "$W/stage1.zip" "$C/pkg" "$C"; lp_build "$C" "$C/pkg"
    cp "$(lp_out "$C" libTCC_OMXCore.so)" "$C/system/lib/libTCC_OMXCore.so"; lp_build "$C" "$C/pkg"
    check "lp: already patched input exits 10, no output" '[ "$(lp_rc "$C" libTCC_OMXCore.so)" = 10 ] && [ ! -e "$(lp_out "$C" libTCC_OMXCore.so)" ] && [ "$(lp_rc "$C" libOMX.TCC.VideoDec.so)" = 0 ]'

    # 4. a library that isn't the stock file: refused with the reason last, nothing written
    C=$W/$SHNAME-lp-other; new_car "$C"; unpack "$W/stage1.zip" "$C/pkg" "$C"
    echo x >> "$C/system/lib/libTCC_OMXCore.so"; lp_build "$C" "$C/pkg"
    check "lp: other input exits 1, reason last, no output" '[ "$(lp_rc "$C" libTCC_OMXCore.so)" = 1 ] && [ ! -e "$(lp_out "$C" libTCC_OMXCore.so)" ] && [ ! -e "$C/data/nemesis/livepatch/tmp/step0" ] && case "$(lp_last "$C" libTCC_OMXCore.so)" in "lp-delta: libTCC_OMXCore.so is not the stock file this package was made for (md5 "*"); nothing built") true ;; *) false ;; esac'

    # 5. no input; lpatch gone from the package
    C=$W/$SHNAME-lp-missing; new_car "$C"; unpack "$W/stage1.zip" "$C/pkg" "$C"
    rm "$C/system/lib/libOMX.TCC.VideoDec.so"; rm "$C/pkg/files/lpatch"; lp_build "$C" "$C/pkg"
    check "lp: missing input exits 1 with the reason" '[ "$(lp_rc "$C" libOMX.TCC.VideoDec.so)" = 1 ] && [ "$(lp_last "$C" libOMX.TCC.VideoDec.so)" = "lp-delta: libOMX.TCC.VideoDec.so: no input file" ]'
    check "lp: missing lpatch exits 1 with the reason" '[ "$(lp_rc "$C" libTCC_OMXCore.so)" = 1 ] && case "$(lp_last "$C" libTCC_OMXCore.so)" in "lp-delta: libTCC_OMXCore.so: lpatch failed ("*) true ;; *) false ;; esac'

    # 6. preinstall
    C=$W/$SHNAME-pre; new_car "$C"; run_pre "$C" "$W/stage2.zip"
    check "pre: LivePatch on: passes, nothing written but the log" '[ "$(rc "$C" pre)" = 0 ] && [ ! -e "$C/log/toasts" ] && no_refused "$C" && [ "$(cd "$C/data/nemesis" && find . -type f)" = ./logs/media.hevc.log ] && [ "$(md5_of "$C/system/lib/libTCC_OMXCore.so")" = c1823a4beae7f5ae36e7f10b7e1af113 ]'
    check "pre: under umask 000 the new log is 644" '[ "$(mode_of "$(LOGF "$C")")" = 644 ]'
    C=$W/$SHNAME-pre-nolp; new_car "$C"; rm "$C/lp-status"; run_pre "$C" "$W/stage2.zip"
    check "pre: no LivePatch: refused, toast says so" '[ "$(rc "$C" pre)" = 1 ] && grep -q "needs NEMESIS LivePatch" "$C/log/toasts"'
    C=$W/$SHNAME-pre-nowrap; new_car "$C"; echo "wrapper=0 safe=0" > "$C/lp-status"; run_pre "$C" "$W/stage2.zip"
    check "pre: start-up hook missing: refused" '[ "$(rc "$C" pre)" = 1 ] && grep -q "not active" "$C/log/toasts"'
    C=$W/$SHNAME-pre-safe; new_car "$C"; echo "wrapper=1 safe=1" > "$C/lp-status"; run_pre "$C" "$W/stage2.zip"
    check "pre: safe mode on: refused" '[ "$(rc "$C" pre)" = 1 ] && grep -q "safe mode is on" "$C/log/toasts"'
    C=$W/$SHNAME-pre-codecs; new_car "$C"; echo "<MediaCodecs><!-- <MediaCodec name=\"OMX.TCC.hevcdec\" type=\"video/hevc\" /> --></MediaCodecs>" > "$C/system/etc/media_codecs.xml"; run_pre "$C" "$W/stage2.zip"
    check "pre: decoder list without H.265 (commented out): refused" '[ "$(rc "$C" pre)" = 1 ] && grep -q "decoder list" "$C/log/toasts"'

    # 7. boot check, stage 2, both mounted before the processes loaded them
    C=$W/$SHNAME-chk; new_car "$C"; install_tree "$C" "$W/stage2.zip"; lp_build "$C" "$(pkg_dir "$C")"; mount_outputs "$C"
    maps "$C" 167 "$(map_line "$C" libTCC_OMXCore.so patched)"; maps "$C" 165 "$(map_line "$C" libstagefright.so patched)"
    lp_mounted "$C"; run_check "$C"
    check "check: all mounted, patched in both processes" '[ "$(rc "$C" check)" = 0 ] && [ "$(check_file "$C" | tail -n 3 | tr "\n" "|")" = "libOMX.TCC.VideoDec.so: mounted|libTCC_OMXCore.so: mounted, in mediaserver: patched|libstagefright.so: mounted, in zygote: patched|" ] && [ "$(check_file "$C" | head -n 1)" = "boot boot-1" ]'
    check "check: logged, no warning or toast, toolbox only, one wait for Android" 'grep -q "check: libTCC_OMXCore.so: mounted, in mediaserver: patched" "$(LOGF "$C")" && ! grep -q WARN "$(LOGF "$C")" && [ ! -e "$C/log/toasts" ] && no_refused "$C" && [ "$(cat "$C/log/sleeps")" = 5 ] && ! check_file "$C" | grep -q "^started with"'
    check "check: at boot nothing is logged before Android is up (the clock isn't set yet)" '[ "$(sed -n 1p "$(LOGF "$C")" | cut -d" " -f3-)" = "check: libOMX.TCC.VideoDec.so: mounted" ]'
    check "check: under umask 000 the log, state folder and result are not writable by all" '[ "$(mode_of "$(LOGF "$C")")" = 644 ] && [ "$(mode_of "$(pkg_dir "$C")/state")" = 755 ] && [ "$(mode_of "$(pkg_dir "$C")/state/check")" = 644 ]'
    run_status "$C"
    check "status: LivePatch line, per library, this boot, decoder list" 'grep -q "^LivePatch: wrapper=1 safe=0$" "$C/log/status.out" && grep -q "^libTCC_OMXCore.so: mounted, in mediaserver now: patched$" "$C/log/status.out" && grep -q "^libOMX.TCC.VideoDec.so: mounted$" "$C/log/status.out" && grep -q "^boot check (this boot):$" "$C/log/status.out" && grep -q "^decoder list: names OMX.TCC.hevcdec" "$C/log/status.out"'
    rm "$C/lp-targets"; echo "boot-2" > "$C/proc/sys/kernel/random/boot_id"; run_status "$C"
    check "status: targets not listed, check from an earlier boot" 'grep -q "^libTCC_OMXCore.so: not listed, in mediaserver now: patched$" "$C/log/status.out" && grep -q "^boot check (an earlier boot):$" "$C/log/status.out"'

    # 8. the media service loaded the core before the mount: stock, warned
    C=$W/$SHNAME-chk-early; new_car "$C"; install_tree "$C" "$W/stage1.zip"; lp_build "$C" "$(pkg_dir "$C")"; mount_outputs "$C"
    maps "$C" 167 "$(map_line "$C" libTCC_OMXCore.so stock-before)"
    lp_mounted "$C"; run_check "$C"
    check "check: loaded before the mount: stock, warned and toasted" '[ "$(check_file "$C" | tail -n 1)" = "libTCC_OMXCore.so: mounted, in mediaserver: stock (loaded before the mount)" ] && grep -q "WARN a process loaded" "$(LOGF "$C")" && grep -q "Restart the head unit" "$C/log/toasts"'

    # 9. not mounted (safe mode, or not yet restarted): stock, no toast
    C=$W/$SHNAME-chk-safe; new_car "$C"; install_tree "$C" "$W/stage1.zip"
    maps "$C" 167 "$(map_line "$C" libTCC_OMXCore.so stock-same)"
    run_check "$C"
    check "check: not mounted: stock (not mounted), warned, no toast" '[ "$(check_file "$C" | tail -n 1)" = "libTCC_OMXCore.so: not listed, in mediaserver: stock (not mounted)" ] && grep -q "WARN not every library is mounted" "$(LOGF "$C")" && [ ! -e "$C/log/toasts" ] && ! check_file "$C" | grep -q "^started with"'

    # 9b. started by an install (Android already up): not mounted is expected until the restart
    C=$W/$SHNAME-chk-install; new_car "$C"; install_tree "$C" "$W/stage1.zip"; android_up_now "$C"
    maps "$C" 167 "$(map_line "$C" libTCC_OMXCore.so stock-same)"
    run_check "$C"
    check "check: after an install: not mounted yet, no warning or toast, said in the result" '[ "$(check_file "$C" | tail -n 1)" = "libTCC_OMXCore.so: not listed, in mediaserver: stock (not mounted)" ] && grep -q "check: not every library is mounted; this check started with Android already up, as after an install or update" "$(LOGF "$C")" && ! grep -q WARN "$(LOGF "$C")" && [ ! -e "$C/log/toasts" ] && [ "$(sleeps "$C")" = 0 ] && [ "$(check_file "$C" | sed -n 3p)" = "started with Android already up (as after an install or update)" ]'
    run_status "$C"
    check "status: shows the Android-up line under the boot check" 'grep -q "^  started with Android already up" "$C/log/status.out"'

    # 9c. as 9b with LivePatch safe mode on: still warned
    C=$W/$SHNAME-chk-install-safe; new_car "$C"; install_tree "$C" "$W/stage1.zip"; android_up_now "$C"; echo "wrapper=1 safe=1" > "$C/lp-status"
    maps "$C" 167 "$(map_line "$C" libTCC_OMXCore.so stock-same)"
    run_check "$C"
    check "check: Android up at the start but safe mode on: warned about safe mode" 'grep -q "WARN LivePatch safe mode is on" "$(LOGF "$C")" && [ ! -e "$C/log/toasts" ]'

    # 9d. started by an update (Android up): the processes map the copies the update replaced.
    # LivePatch unlinks an old output before it renames the new one in; the kernel then shows the
    # mount's path with " (deleted)" after it.
    C=$W/$SHNAME-chk-update; new_car "$C"; install_tree "$C" "$W/stage2.zip"; lp_build "$C" "$(pkg_dir "$C")"; mount_outputs "$C"; android_up_now "$C"
    maps "$C" 167; echo "b5000000-b5100000 r-xp 00000000 b3:05 4242       $C/system/lib/libTCC_OMXCore.so (deleted)" >> "$C/proc/167/maps"
    maps "$C" 165; echo "b5000000-b5100000 r-xp 00000000 b3:05 4243       $C/data/nemesis/livepatch/out$C/system/lib/libstagefright.so (deleted)" >> "$C/proc/165/maps"
    lp_mounted "$C"; run_check "$C"
    check "check: after an update: the replaced copies named, at once" '[ "$(sleeps "$C")" = 0 ] && [ "$(check_file "$C" | tail -n 2 | tr "\n" "|")" = "libTCC_OMXCore.so: mounted, in mediaserver: older copy (replaced since it was loaded)|libstagefright.so: mounted, in zygote: older copy (replaced since it was loaded)|" ] && ! grep -q WARN "$(LOGF "$C")" && [ ! -e "$C/log/toasts" ]'
    check "check: after an update: the start is logged first" '[ "$(sed -n 1p "$(LOGF "$C")" | cut -d" " -f3-)" = "check: started with Android already up (an install, an update or a start by hand): one look, no waiting" ]'

    # 9e. started with Android up, a library not loaded yet: one look, no 10 min wait
    C=$W/$SHNAME-chk-up-unused; new_car "$C"; install_tree "$C" "$W/stage1.zip"; android_up_now "$C"; maps "$C" 167
    run_check "$C"
    check "check: Android up at the start, not loaded: said at once" '[ "$(sleeps "$C")" = 0 ] && [ "$(check_file "$C" | tail -n 1)" = "libTCC_OMXCore.so: not listed, in mediaserver: not loaded" ]'

    # 10. never loaded: waits its 10 min in 10 s steps, then says so
    C=$W/$SHNAME-chk-unused; new_car "$C"; install_tree "$C" "$W/stage1.zip"; maps "$C" 167
    run_check "$C"
    check "check: never loaded: not loaded after 59 waits" '[ "$(check_file "$C" | tail -n 1)" = "libTCC_OMXCore.so: not listed, in mediaserver: not loaded" ] && [ "$(sleeps "$C")" = 60 ] && [ "$(grep -c "^10$" "$C/log/sleeps")" = 59 ]'
    check "check: never loaded: the wait is logged once, before its first 10 s" '[ "$(grep -c "check: waiting up to 10 min for mediaserver to load libTCC_OMXCore.so" "$(LOGF "$C")")" = 1 ] && grep -q "check: waiting up to 10 min for mediaserver to load libTCC_OMXCore.so" "$C/log/at-first-10"'

    # 11. Android comes up late; never comes up
    C=$W/$SHNAME-chk-late; new_car "$C"; install_tree "$C" "$W/stage1.zip"; lp_build "$C" "$(pkg_dir "$C")"; mount_outputs "$C"
    maps "$C" 167 "$(map_line "$C" libTCC_OMXCore.so patched)"; echo "sys.boot_completed=" > "$C/props"; echo 3 > "$C/boot-after"
    run_check "$C"
    check "check: waits for Android, then checks" '[ "$(sleeps "$C")" = 3 ] && [ "$(check_file "$C" | tail -n 1)" = "libTCC_OMXCore.so: not listed, in mediaserver: patched" ]'
    C=$W/$SHNAME-chk-noandroid; new_car "$C"; install_tree "$C" "$W/stage1.zip"; rm "$C/boot-after"
    run_check "$C"
    check "check: Android never up: gives up after 120 waits, no result" '[ "$(rc "$C" check)" = 0 ] && [ "$(sleeps "$C")" = 120 ] && [ -z "$(check_file "$C")" ] && grep -q "not checked" "$(LOGF "$C")"'

    # 12. no media service; maps unreadable
    C=$W/$SHNAME-chk-nopid; new_car "$C"; install_tree "$C" "$W/stage2.zip"; head -n 2 "$C/ps.txt" > "$C/ps.new"; mv "$C/ps.new" "$C/ps.txt"
    run_check "$C"
    check "check: no media service process; zygote maps unreadable" '[ "$(check_file "$C" | tail -n 2 | tr "\n" "|")" = "libTCC_OMXCore.so: not listed, in mediaserver: no mediaserver process|libstagefright.so: not listed, in zygote: unreadable|" ]'

    # 12b. a farmed /system/lib: the process maps LivePatch's out/ path
    C=$W/$SHNAME-chk-farm; new_car "$C"; install_tree "$C" "$W/stage1.zip"; lp_build "$C" "$(pkg_dir "$C")"
    O=$C/data/nemesis/livepatch/out$C/system/lib; mkdir -p "$O"; cp "$(lp_out "$C" libTCC_OMXCore.so)" "$O/"
    maps "$C" 167; echo "b5000000-b5100000 r-xp 00000000 b3:05 $(ino_of "$O/libTCC_OMXCore.so")       $O/libTCC_OMXCore.so" >> "$C/proc/167/maps"
    printf '%s farmed\n%s farmed\n' "$C/system/lib/libOMX.TCC.VideoDec.so" "$C/system/lib/libTCC_OMXCore.so" > "$C/lp-targets"
    run_check "$C"
    check "check: farmed: patched through out/, no warning" '[ "$(check_file "$C" | tail -n 1)" = "libTCC_OMXCore.so: farmed, in mediaserver: patched" ] && ! grep -q WARN "$(LOGF "$C")"'

    # 12c. only part of the set mounted (the decoder library's build failed)
    C=$W/$SHNAME-chk-part; new_car "$C"; install_tree "$C" "$W/stage1.zip"; lp_build "$C" "$(pkg_dir "$C")"; mount_outputs "$C"
    maps "$C" 167 "$(map_line "$C" libTCC_OMXCore.so patched)"
    printf '%s unmounted\n%s mounted\n' "$C/system/lib/libOMX.TCC.VideoDec.so" "$C/system/lib/libTCC_OMXCore.so" > "$C/lp-targets"
    run_check "$C"
    check "check: decoder library not mounted: shown and warned" '[ "$(check_file "$C" | tail -n 2 | head -n 1)" = "libOMX.TCC.VideoDec.so: unmounted" ] && grep -q "WARN not every library is mounted" "$(LOGF "$C")" && [ ! -e "$C/log/toasts" ]'

    # 12d. ps still writing after the media service's line: read to the end, not cut off
    C=$W/$SHNAME-chk-ps; new_car "$C"; install_tree "$C" "$W/stage1.zip"; lp_build "$C" "$(pkg_dir "$C")"; mount_outputs "$C"
    maps "$C" 167 "$(map_line "$C" libTCC_OMXCore.so patched)"; lp_mounted "$C"
    for i in $(seq 300 340); do echo "u0_a$i    $i   165   500000 30000 ffffffff 00000000 S com.example.app$i"; done > "$C/ps-more"
    run_check "$C"
    check "check: ps read to its end (no SIGPIPE), the media service found" '[ -f "$C/log/ps-done" ] && [ "$(check_file "$C" | tail -n 1)" = "libTCC_OMXCore.so: mounted, in mediaserver: patched" ]'

    # 13b. a log and state folder left writable by all (0.2.0) are made 644 and 755
    C=$W/$SHNAME-chk-mode; new_car "$C"; install_tree "$C" "$W/stage1.zip"; maps "$C" 167 "$(map_line "$C" libTCC_OMXCore.so stock-same)"
    mkdir -p "$C/data/nemesis/logs"; echo old > "$(LOGF "$C")"; chmod 666 "$(LOGF "$C")"
    mkdir -p "$(pkg_dir "$C")/state"; chmod 777 "$(pkg_dir "$C")/state"
    run_check "$C"
    check "check: an old log and state folder writable by all become 644 and 755" '[ "$(mode_of "$(LOGF "$C")")" = 644 ] && grep -q "^old$" "$(LOGF "$C")" && [ "$(mode_of "$(pkg_dir "$C")/state")" = 755 ]'

    # 15. the safe-mode stick
    C=$W/$SHNAME-stick; new_car "$C"; run_stick "$C"
    check "stick: safe mode on, then a restart, logged on the stick and the unit" '[ "$(tr "\n" "|" < "$C/log/nemesis")" = "livepatch status|livepatch safe on|" ] && [ -s "$C/log/reboot" ] && grep -q "safe=1" "$C/lp-status" && grep -q "safe mode on; restarting" "$C/usb/safe-mode-stick.log" && grep -q "safe mode on; restarting" "$C/data/nemesis/logs/safe-mode-stick.log" && no_refused "$C"'
    C=$W/$SHNAME-stick-on; new_car "$C"; echo "wrapper=1 safe=1" > "$C/lp-status"; run_stick "$C"
    check "stick: safe mode already on: nothing done, no restart, exit 0" '[ "$(rc "$C" stick)" = 0 ] && [ "$(cat "$C/log/nemesis")" = "livepatch status" ] && [ ! -e "$C/log/reboot" ] && grep -q "already on" "$C/usb/safe-mode-stick.log"'
    C=$W/$SHNAME-stick-nolp; new_car "$C"; rm "$C/lp-status"; run_stick "$C"
    check "stick: no LivePatch: exit 1, no restart" '[ "$(rc "$C" stick)" = 1 ] && [ ! -e "$C/log/reboot" ] && grep -q "FAIL" "$C/usb/safe-mode-stick.log"'
    C=$W/$SHNAME-stick-fail; new_car "$C"; touch "$C/safe-on-fails"; run_stick "$C"
    check "stick: safe on fails: exit 1, no restart" '[ "$(rc "$C" stick)" = 1 ] && [ ! -e "$C/log/reboot" ] && grep -q "safe on failed" "$C/usb/safe-mode-stick.log"'

    # 13. the log starts again past 64 KB
    C=$W/$SHNAME-chk-log; new_car "$C"; install_tree "$C" "$W/stage1.zip"; maps "$C" 167 "$(map_line "$C" libTCC_OMXCore.so stock-same)"
    mkdir -p "$C/data/nemesis/logs"; head -c 70000 /dev/zero | tr '\0' 'x' > "$(LOGF "$C")"
    run_check "$C"
    check "check: log past 64 KB kept as .old, new log started" '[ -f "$(LOGF "$C").old" ] && [ "$(wc -c < "$(LOGF "$C")")" -lt 1000 ]'
done

# 14. the package itself
mkdir -p "$W/zip2" && ( cd "$W/zip2" && unzip -q "$W/stage2.zip" )
SHNAME=package
check "no library inside, only deltas, lpatch and the list" '[ -z "$(find "$W/zip2" -name "*.so" -o -name "*.apk" -o -name "*.odex")" ] && [ "$(ls "$W/zip2/files" | tr "\n" " ")" = "libOMX.TCC.VideoDec.so.lpd libstagefright.so.lpd libTCC_OMXCore.so.lpd lpatch TARGETS " ]'
check "stage 1 patches two, stage 2 three, each with the list's md5" '[ "$(unzip -p "$W/stage1.zip" NEMESIS.data | grep -c "^\[patch\.")" = 2 ] && [ "$(grep -c "^\[patch\." "$W/zip2/NEMESIS.data")" = 3 ] && [ "$(grep "^args=" "$W/zip2/NEMESIS.data" | cut -d" " -f2 | tr "\n" " ")" = "$(cut -d" " -f4 "$W/zip2/files/TARGETS" | tr "\n" " ")" ]'
check "descriptor 1.2, preinstall only, check service runs once" 'grep -q "^version=1.2$" "$W/zip2/NEMESIS.data" && ! grep -q -E "^(postinstall|preuninstall)=" "$W/zip2/NEMESIS.data" && grep -q "^mode=background$" "$W/zip2/NEMESIS.data"'
check "the safe-mode stick: execute descriptor, emergency file, script passes mksh -n" 'grep -q "^type=execute$" "$ROOT/recovery/safe-mode-stick/NEMESIS.data" && grep -q "^path=NEMESIS.sh$" "$ROOT/recovery/safe-mode-stick/NEMESIS.data" && [ -f "$ROOT/recovery/safe-mode-stick/NEMESIS.emergency" ] && mksh -n "$ROOT/recovery/safe-mode-stick/NEMESIS.sh"'
check "no script remounts /system or restarts the unit" '! grep -r -q -E "remount|reboot" "$W/zip2/bin" "$W/zip2/scripts" "$W/zip2/svc"'
check "the same inputs give the same zip" '[ "$(md5_of "$W/stage2.zip")" = "$(md5_of "$W/stage2b.zip")" ]'

echo "$fails failed"
[ "$fails" = 0 ]
