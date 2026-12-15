"""Make libOMX.TCC.VideoDec.so keep an H.265 codec-config buffer, as it does for MPEG-2.

usage: python3 -I patch_hevccfg.py IN OUT

_extractConfigData saves a config buffer (appends it to the component's 1 MB saved-config
buffer) only for AVC/MVC, MPEG-4 and MPEG-2; for H.265 (format 0x7F000006) it returns without
saving. The patch sends the "not MPEG-4/MPEG-2" branch to four new instructions that also take
the saving path for 0x7F000006 (r0 holds 0x7F000005 there). They sit in the zero padding after
the code segment, which is extended to cover them. Every byte changed is checked first.
"""
import hashlib
import struct
import sys

IN_MD5 = "2678ecf9d34164c7a23b14ad3eddcde8"
SITE = 0x58FC          # bne 0x589c  (not MPEG-4/MPEG-2: return without saving)
SAVE = 0x5900          # the MPEG-2/MPEG-4 saving path
RET = 0x589C           # return 1
CAVE = 0x18040         # in the zero gap 0x18034..0x18d68 (file offset = vaddr in segment 1)
PH_LOAD1 = 0x34 + 2 * 0x20   # program header 2: the first PT_LOAD (R E)


def branch(cond, at, to):
    off = (to - (at + 8)) >> 2
    return (cond << 28) | (0b1010 << 24) | (off & 0xFFFFFF)


def main():
    src, dst = sys.argv[1], sys.argv[2]
    d = bytearray(open(src, "rb").read())
    if hashlib.md5(d).hexdigest() != IN_MD5:
        raise SystemExit("not the expected library (md5)")
    word = lambda a: struct.unpack_from("<I", d, a)[0]
    put = lambda a, v: struct.pack_into("<I", d, a, v)
    # what is there now
    assert word(SITE) == branch(0x1, SITE, RET), hex(word(SITE))
    assert word(0x58F4) == 0xE35C0004 and word(0x58F8) == 0x135C0002   # cmp r12,#4 ; cmpne r12,#2
    assert word(0x5864) == 0xE3A00005 and word(0x5868) == 0xE3470F00   # mov r0,#5 ; movt r0,#0x7f00
    p_type, p_off, p_vaddr, _, p_filesz, p_memsz, p_flags, _ = struct.unpack_from("<8I", d, PH_LOAD1)
    assert (p_type, p_off, p_vaddr, p_filesz, p_memsz, p_flags) == (1, 0, 0, 0x18034, 0x18034, 5)
    assert not any(d[0x18034:0x18D68]), "padding not empty"
    cave = [
        0xE2802001,                       # add r2, r0, #1      (0x7F000006: HEVC)
        0xE15C0002,                       # cmp r12, r2
        branch(0x0, CAVE + 8, SAVE),      # beq 0x5900          (save it, as MPEG-2)
        branch(0xE, CAVE + 12, RET),      # b   0x589c          (as before)
    ]
    for i, w in enumerate(cave):
        put(CAVE + 4 * i, w)
    put(SITE, branch(0x1, SITE, CAVE))    # bne cave
    end = CAVE + 4 * len(cave)
    struct.pack_into("<2I", d, PH_LOAD1 + 16, end, end)
    open(dst, "wb").write(d)
    print(f"{dst}: md5 {hashlib.md5(d).hexdigest()}")


main()
