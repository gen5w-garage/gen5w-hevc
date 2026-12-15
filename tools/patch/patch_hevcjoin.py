"""Second H.265 patch for libOMX.TCC.VideoDec.so: on top of patch_hevccfg.py's output, give the
first sequence-header attempt the saved config joined to the current frame, as when the
parameter sets arrive inline (which decodes every frame), instead of the config alone (which
loses the first keyframe's group).

usage: python3 -I patch_hevcjoin.py IN(hevccfg) OUT [first]

At 0xa930 (`ldr r3, [r4, #0x568]`: the saved config becomes the header input, length in lr) the
code branches to a routine after the first patch's. For format 0x7F000006 only, and only when it
fits in the 1 MB buffer, it copies the current frame (data [r4+0x21c] + offset [sp+0x24c], length
[r4+0x220] - offset, as the no-config path at 0xb7f8 reads it) after the config and adds its
length to lr; then it goes on at 0xa934. r0-r2, r12 are kept; the saved-config length is not
changed, so a later config still lands right after the first.

"first" also sets the component's keep-input flag ([r4+0x1900], as the H.264 path does for a
frame that carried its own sequence header) when it joins, so the first decode after the header
step decodes the joined config + frame instead of the frame alone (0xae74 keeps [0x6b0..0x6b8]
and clears the flag). The whole input buffer still counts as used afterwards (0xb144).
"""
import hashlib
import struct
import sys

IN_MD5 = "626ae40fab1a0f3d996d31818f3f1a73"
FIRST = sys.argv[3:] == ["first"]
SITE = 0xA930
BACK = 0xA934
MEMCPY = 0x1E70        # memcpy@plt (ARM), as called at 0x77e8
CAVE = 0x18050         # after the first patch's 16 bytes
PH_LOAD1 = 0x34 + 2 * 0x20


def branch(cond, at, to, link=False):
    return (cond << 28) | ((0b1011 if link else 0b1010) << 24) | (((to - (at + 8)) >> 2) & 0xFFFFFF)


def main():
    src, dst = sys.argv[1], sys.argv[2]
    d = bytearray(open(src, "rb").read())
    if hashlib.md5(d).hexdigest() != IN_MD5:
        raise SystemExit("not the hevccfg library (md5)")
    word = lambda a: struct.unpack_from("<I", d, a)[0]
    put = lambda a, v: struct.pack_into("<I", d, a, v)
    assert word(SITE) == 0xE5943568 and word(BACK) == 0xE584E6B8       # ldr r3,[r4,#0x568] ; str lr,[r4,#0x6b8]
    assert struct.unpack_from("<2I", d, PH_LOAD1 + 16) == (0x18050, 0x18050)
    a = CAVE
    code = []
    def emit(w):
        code.append(w)
    emit(0xE92D1007)                      # 0  push {r0, r1, r2, r12}
    emit(0xE5943568)                      # 1  ldr r3, [r4, #0x568]     (the instruction replaced)
    emit(0xE59406A4)                      # 2  ldr r0, [r4, #0x6a4]     format
    emit(0xE3001006)                      # 3  movw r1, #6
    emit(0xE3471F00)                      # 4  movt r1, #0x7f00
    emit(0xE1500001)                      # 5  cmp r0, r1
    emit(None)                            # 6  bne done
    emit(0xE59D125C)                      # 7  ldr r1, [sp, #0x25c]     frame offset ([sp,#0x24c] before the push)
    emit(0xE5942220)                      # 8  ldr r2, [r4, #0x220]     frame filled length
    emit(0xE0522001)                      # 9  subs r2, r2, r1          frame bytes
    emit(None)                            # 10 ble done
    emit(0xE08E0002)                      # 11 add r0, lr, r2           config + frame
    emit(0xE3500601)                      # 12 cmp r0, #0x100000        fits the 1 MB buffer?
    emit(None)                            # 13 bhi done
    emit(0xE594021C)                      # 14 ldr r0, [r4, #0x21c]
    emit(0xE0801001)                      # 15 add r1, r0, r1           src: the frame
    emit(0xE083000E)                      # 16 add r0, r3, lr           dst: after the config
    emit(0xE92D500C)                      # 17 push {r2, r3, r12, lr}
    emit(None)                            # 18 bl memcpy
    emit(0xE8BD500C)                      # 19 pop {r2, r3, r12, lr}
    emit(0xE08EE002)                      # 20 add lr, lr, r2           header input length
    if FIRST:
        emit(0xE2840C19)                  #    add r0, r4, #0x1900
        emit(0xE3A01001)                  #    mov r1, #1
        emit(0xE5801000)                  #    str r1, [r0]              keep this input for the first decode
    done_i = len(code)
    emit(0xE8BD1007)                      #    done: pop {r0, r1, r2, r12}
    emit(None)                            #    b 0xa934
    at = lambda i: CAVE + 4 * i
    done = at(done_i)
    code[6] = branch(0x1, at(6), done)    # ne
    code[10] = branch(0xD, at(10), done)  # le
    code[13] = branch(0x8, at(13), done)  # hi
    code[18] = branch(0xE, at(18), MEMCPY, link=True)
    code[done_i + 1] = branch(0xE, at(done_i + 1), BACK)
    end = at(len(code))
    assert not any(d[CAVE:end]), "cave not empty"
    for i, w in enumerate(code):
        put(at(i), w)
    put(SITE, branch(0xE, SITE, CAVE))    # b cave
    struct.pack_into("<2I", d, PH_LOAD1 + 16, end, end)
    open(dst, "wb").write(d)
    print(f"{dst}: md5 {hashlib.md5(d).hexdigest()}, code segment to {end:#x}")


main()
