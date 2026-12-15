"""Third H.265 patch for libOMX.TCC.VideoDec.so: report a profile and level for H.265.

usage: python3 -I patch_hevcprofile.py IN(hevcfirst) OUT

OMX_IndexParamVideoProfileLevelQuerySupported (GetParameter, 0x2f9c) switches on the input
port's coding (r12, 2..9) and answers OMX_ErrorBadParameter for anything else (0x2fc0 ->
0x3368), so H.265 (0x7F000006) reports no profiles. MediaCodecList then gives apps an empty
profile list, and ExoPlayer counts a stream whose codecs string names a profile as unsupported.

0x2fc0 branches to a routine after the earlier patches' code. For H.265 it answers index 0
with Main profile (1) at Main tier level 4.1 (0x1000; android.media.MediaCodecInfo.
CodecProfileLevel) and OMX_ErrorNoMore after that, the way the table handlers do (0x3380);
every other coding goes to 0x3368 as before. Main10 is not reported: 10-bit output is cut to
8-bit plane sizes in byte-buffer mode.
"""
import hashlib
import struct
import sys

IN_MD5 = "24ee8fe9ff3a1071d1fbdbe6c4490f7c"
SITE = 0x2FC0          # b 0x3368 (codings outside 2..9)
BAD_PARAM = 0x3368     # r6 = OMX_ErrorBadParameter
NO_MORE = 0x3374       # r6 = OMX_ErrorNoMore
RETURN = 0x2EFC        # mov r0, r6; pop
CAVE = 0x180B8         # end of the hevcfirst code
PH_LOAD1 = 0x34 + 2 * 0x20
PROFILE_MAIN = 0x1
LEVEL_MAIN_41 = 0x1000


def branch(cond, at, to):
    return (cond << 28) | (0b1010 << 24) | (((to - (at + 8)) >> 2) & 0xFFFFFF)


def main():
    src, dst = sys.argv[1], sys.argv[2]
    d = bytearray(open(src, "rb").read())
    if hashlib.md5(d).hexdigest() != IN_MD5:
        raise SystemExit("not the hevcfirst library (md5)")
    word = lambda a: struct.unpack_from("<I", d, a)[0]
    put = lambda a, v: struct.pack_into("<I", d, a, v)
    assert word(SITE) == branch(0xE, SITE, BAD_PARAM)
    assert word(0x2FB0) == 0xE591C07C                     # ldr r12, [r1, #0x7c]   the coding
    assert word(0x338C) == 0xE5952014                     # ldr r2, [r5, #0x14]    nProfileIndex
    assert word(0x33A4) == 0xE5851010 and word(0x33A8) == 0xE585600C  # the table handler's eLevel, eProfile stores
    assert struct.unpack_from("<2I", d, PH_LOAD1 + 16) == (CAVE, CAVE)
    code = [
        0xE3000006,                       # 0  movw r0, #6
        0xE3470F00,                       # 1  movt r0, #0x7f00
        0xE15C0000,                       # 2  cmp r12, r0
        None,                             # 3  bne BAD_PARAM
        0xE5952014,                       # 4  ldr r2, [r5, #0x14]      nProfileIndex
        0xE3520000,                       # 5  cmp r2, #0
        None,                             # 6  bne NO_MORE
        0xE3A01001,                       # 7  mov r1, #1               Main
        0xE585100C,                       # 8  str r1, [r5, #0xc]       eProfile
        0xE3A01A01,                       # 9  mov r1, #0x1000          Main tier 4.1
        0xE5851010,                       # 10 str r1, [r5, #0x10]      eLevel
        0xE3A06000,                       # 11 mov r6, #0               OMX_ErrorNone
        None,                             # 12 b RETURN
    ]
    at = lambda i: CAVE + 4 * i
    code[3] = branch(0x1, at(3), BAD_PARAM)
    code[6] = branch(0x1, at(6), NO_MORE)
    code[12] = branch(0xE, at(12), RETURN)
    end = at(len(code))
    assert not any(d[CAVE:end]), "cave not empty"
    for i, w in enumerate(code):
        put(at(i), w)
    put(SITE, branch(0xE, SITE, CAVE))
    struct.pack_into("<2I", d, PH_LOAD1 + 16, end, end)
    open(dst, "wb").write(d)
    print(f"{dst}: md5 {hashlib.md5(d).hexdigest()}, code segment to {end:#x}")


main()
