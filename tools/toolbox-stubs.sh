# Sourced by the off-car test suites.
#
#   make_toolbox <dir>
#
# Puts stand-ins for the Android 4.4 toolbox commands the package scripts use in <dir>. Toolbox
# commands take no options apart from the few allowed below (mkdir -p, ls -l and -i, chmod -R; none for
# rm or mv): anything else starting with "-" is taken as a file name and fails, as on the head
# unit. rm also stops at the first file it can't remove. Only toolbox commands go in <dir>; put nothing else on the scripts' PATH, so a script that
# calls grep, sed, awk, printf, cut, tail or sort fails here as it would on the car. With
# TOOLBOX_REFUSED set to a file, each refused call is also added to it, so a test sees one even when
# the script throws its errors away.
make_toolbox() {
    _tb_dir=$1
    mkdir -p "$_tb_dir"
    for _tb in cat chmod chown cmp cp date ls mkdir mv rm rmdir sleep sync touch uptime; do
        case "$_tb" in
            mkdir) _tb_ok='-p' ;;
            ls) _tb_ok='-l -i' ;;
            chmod) _tb_ok='-R' ;;
            *) _tb_ok='' ;;
        esac
        # The host's own program, by path: `command -v` names mksh's builtin cat and sleep, and a
        # stand-in that runs "cat" would run itself.
        _tb_host=""
        _tb_old_ifs=$IFS
        IFS=:
        for _tb_dir_c in /usr/bin /bin $PATH; do
            if [ -x "$_tb_dir_c/$_tb" ]; then
                _tb_host="$_tb_dir_c/$_tb"
                break
            fi
        done
        IFS=$_tb_old_ifs
        [ -n "$_tb_host" ] || { echo "make_toolbox: no host $_tb" >&2; return 1; }
        case "$_tb" in
            rm) _tb_run="for _f in \"\$@\"; do $_tb_host \"\$_f\" || { echo \"rm failed for \$_f\" >&2; exit 255; }; done; exit 0" ;;
            *) _tb_run="exec $_tb_host \"\$@\"" ;;
        esac
        cat > "$_tb_dir/$_tb" << EOF
#!/bin/sh
# Android 4.4 toolbox $_tb: takes no options${_tb_ok:+ but $_tb_ok}.
for _a in "\$@"; do
    case "\$_a" in
        -*)
            case " $_tb_ok " in
                *" \$_a "*) ;;
                *)
                    [ -z "\${TOOLBOX_REFUSED:-}" ] || echo "$_tb \$*" >> "\$TOOLBOX_REFUSED"
                    echo "$_tb: \$_a: No such file or directory" >&2
                    exit 255
                    ;;
            esac
            ;;
    esac
done
$_tb_run
EOF
        chmod +x "$_tb_dir/$_tb"
    done
}

#   make_tripwires <dir>
#
# Puts stand-ins in <dir> for common programs the head unit doesn't have (no busybox, no toybox):
# each says "not found" and fails, as on the car, and with TOOLBOX_REFUSED set to a file adds its
# call to it, so a test sees it even when the script throws its errors away. For the scripts' PATH
# only (a run under `env PATH=...`): the harness's own grep and sed would find them too. After
# perf_instrument, so they aren't counted as programs.
make_tripwires() {
    _tw_dir=$1
    mkdir -p "$_tw_dir"
    for _tw in awk basename cut dirname expr find grep head md5sum od printf readlink sed seq \
        sha1sum sha256sum sort stat tail tee timeout tr uniq wc xargs; do
        # A test double of the same name stays.
        [ -e "$_tw_dir/$_tw" ] && continue
        cat > "$_tw_dir/$_tw" << EOF2
#!/bin/sh
# Not on the head unit: fails as there.
[ -z "\${TOOLBOX_REFUSED:-}" ] || echo "$_tw \$*" >> "\$TOOLBOX_REFUSED"
echo "$_tw: not found" >&2
exit 127
EOF2
        chmod +x "$_tw_dir/$_tw"
    done
}
