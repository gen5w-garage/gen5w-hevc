"""Let ACodec (MediaCodec) open H.265 decoders in libstagefright.so.

usage: python3 -I patch_acodec.py IN OUT

ACodec maps a mime to an OMX coding type through a 6-row table in .data (0x124118, rows of
{const char *mime, coding}), looped by setupVideoDecoder, setupVideoEncoder and
sendFormatChange. The rows' mime pointers are filled at load time by a static initializer
(0x5f6a4) that reads each MEDIA_MIMETYPE_VIDEO_* variable through the GOT. The table has no
H.265 row, so MediaCodec cannot set up video/hevc even with a decoder registered; OMXCodec
(MediaPlayer) maps it to 0x7F000006 through GOT slot 0x123504.

ACodec::setComponentRole has its own table, {mime, decoder role, encoder role} x 23 at
0x124004, a local static whose mime pointers are filled on first use (0x57964..0x57a3e) through
the same GOT. It has no H.265 row either, so configure fails before the coding lookup is
reached. (OMXCodec's role table at 0x124274 has one.)

In both tables the H.263 row becomes the H.265 row: the literal for that row's GOT slot is
pointed at the H.265 slot (the same offset OMXCodec's literal at 0x8b76c holds); in the coding
table the row's coding becomes 0x7F000006; in the role table the row's role pointers (stored
values of R_ARM_RELATIVE relocations) are pointed at the "video_decoder.hevc" and
"video_encoder.hevc" strings OMXCodec's table uses. H.263 through MediaCodec (decode and
encode) is lost; MediaPlayer/OMXCodec keep their own mapping.
"""
import hashlib
import struct
import sys

IN_MD5 = "70633f9687112e04fca19c079e82995b"
GOT = (0x12326C, 0x12226C, 0xD94)       # vaddr, file offset, size
GOT_BASE = 0x123854                     # r3 in the initializer (add r3, pc at 0x5f6a8)
DATA = (0x124000, 0x123000)             # vaddr, file offset
INIT_LIT_ROW2 = 0x5F700                 # ldr.w r12, [pc, #0x44] at 0x5f6b8 -> str [r2, #0x10]
OMXCODEC_HEVC_LIT = 0x8B76C
TABLE = 0x124118
CODING_H263, CODING_HEVC = 3, 0x7F000006
MIME_H263, MIME_HEVC = 0x124220, 0x12420C   # MEDIA_MIMETYPE_VIDEO_H263 / _HEVC
SLOT_H263, SLOT_HEVC = 0x1232D8, 0x123504
ROLE_TABLE, ROLE_ROWS, ROLE_ROW_H263 = 0x124004, 23, 15
ROLE_LIT_H263 = 0x57B48                 # ldr r1,[pc,#0x160] at 0x579e6 -> str.w [r3,#0xb4] (row 15)
ROLE_TABLE_LIT = (0x57B68, 0x57A4C)     # ldr.w r10,[pc,#0x124] at 0x57a42; add r10, pc at 0x57a48
OMXCODEC_ROLE_HEVC = 0x1242F8           # OMXCodec's role table row 11 (video/hevc)
DEC_H263, ENC_H263 = 0xEB798, 0xEB7AB   # string addresses (text: vaddr == file offset)
DEC_HEVC, ENC_HEVC = 0x1037F7, 0x10380A
R_ARM_RELATIVE = 23


def main():
    src, dst = sys.argv[1], sys.argv[2]
    d = bytearray(open(src, "rb").read())
    if hashlib.md5(d).hexdigest() != IN_MD5:
        raise SystemExit("not the stock libstagefright.so (md5)")
    word = lambda o: struct.unpack_from("<I", d, o)[0]
    put = lambda o, v: struct.pack_into("<I", d, o, v)
    got = lambda va: word(va - GOT[0] + GOT[1])
    data = lambda va: va - DATA[0] + DATA[1]

    # the initializer: 5f6b8 ldr.w r12,[pc,#0x44] (row 2's slot offset); 5f6bc ldr r0,[r1];
    # 5f6be str r0,[r2,#0x8] (row 1); 5f6c0 ldr.w r1,[r3,r12]; 5f6c4 ldr.w r12,[pc,#0x3c];
    # 5f6c8 ldr r0,[r1]; 5f6ca str r0,[r2,#0x10] (row 2)
    assert d[0x5F6B8:0x5F6CC] == bytes.fromhex("dff844c00868906053f80c10dff83cc008681061"), "initializer"
    old_off = (SLOT_H263 - GOT_BASE) & 0xFFFFFFFF
    new_off = (SLOT_HEVC - GOT_BASE) & 0xFFFFFFFF
    assert word(INIT_LIT_ROW2) == old_off
    assert got(SLOT_H263) == MIME_H263 and got(SLOT_HEVC) == MIME_HEVC
    assert word(OMXCODEC_HEVC_LIT) == new_off
    assert GOT[0] <= SLOT_HEVC < GOT[0] + GOT[2]

    rows = [struct.unpack_from("<2I", d, data(TABLE + 8 * i)) for i in range(6)]
    assert rows == [(0, 7), (0, 4), (0, CODING_H263), (0, 2), (0, 9), (0, 10)], rows
    assert CODING_HEVC not in [c for _, c in rows]

    # setComponentRole: 579e6 ldr r1,[pc,#0x160] (row 15's slot offset); 579e8 ldr r0,[r2];
    # 579ea str.w r0,[r3,#0xa8] (row 14); 579ee ldr r2,[r4,r1]; 579f0 ldr r1,[pc,#0x158];
    # 579f2 ldr r0,[r2]; 579f4 str.w r0,[r3,#0xb4] (row 15). The lookup loop: table base from
    # the literal at 0x57b68, strcasecmp on each row's mime, cmp r4,#0x17.
    assert d[0x579E6:0x579F8] == bytes.fromhex("58491068c3f8a800625856491068c3f8b400"), "role init"
    assert d[0x57A42:0x57A66] == bytes.fromhex(
        "dff824a10024fa444ff00c0b0bfb04f5484655f80a10fdf77cef00283dd00134172cf3d1"), "role loop"
    assert (word(ROLE_TABLE_LIT[0]) + ROLE_TABLE_LIT[1]) & 0xFFFFFFFF == ROLE_TABLE
    assert word(ROLE_LIT_H263) == old_off
    cstr = lambda va: bytes(d[va:d.index(b"\0", va) + 1])
    assert cstr(DEC_H263) == b"video_decoder.h263\0" and cstr(ENC_H263) == b"video_encoder.h263\0"
    assert cstr(DEC_HEVC) == b"video_decoder.hevc\0" and cstr(ENC_HEVC) == b"video_encoder.hevc\0"
    assert struct.unpack_from("<3I", d, data(OMXCODEC_ROLE_HEVC)) == (0, DEC_HEVC, ENC_HEVC)
    role_rows = [struct.unpack_from("<3I", d, data(ROLE_TABLE + 12 * i)) for i in range(ROLE_ROWS)]
    assert all(m == 0 for m, _, _ in role_rows)
    assert role_rows[ROLE_ROW_H263] == (0, DEC_H263, ENC_H263)
    assert DEC_HEVC not in [r for _, r, _ in role_rows]
    row15 = ROLE_TABLE + 12 * ROLE_ROW_H263
    for va in (row15 + 4, row15 + 8):
        assert struct.pack("<II", va, R_ARM_RELATIVE) in d, "relocation for 0x%x" % va

    put(INIT_LIT_ROW2, new_off)
    put(data(TABLE + 16 + 4), CODING_HEVC)
    put(ROLE_LIT_H263, new_off)
    put(data(row15 + 4), DEC_HEVC)
    put(data(row15 + 8), ENC_HEVC)
    open(dst, "wb").write(d)
    print(dst, hashlib.md5(d).hexdigest())


main()
