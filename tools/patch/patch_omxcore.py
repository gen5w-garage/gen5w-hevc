"""Register the H.265 decoder in libTCC_OMXCore.so.

usage: python3 -I patch_omxcore.py IN OUT

The core lists its components in a fixed {name, role} table (.data.rel.ro.local, read by
OMX_Init and OMX_GetHandle only). It has no H.265 rows, although the decoder library behind
every "video_decoder." role (libOMX.TCC.VideoDec.so) implements OMX.TCC.hevcdec. The two
Sorenson H.263 rows (OMX.TCC.flv1dec, .secure) become H.265 rows by rewriting their strings in
place: the names have the same length and the role is shorter. The table's pointers, and their
relocations, stay as they are. No code refers to these strings except through the table.
"""
import hashlib
import struct
import sys

IN_MD5 = "c1823a4beae7f5ae36e7f10b7e1af113"
RODATA = (0x1F64, 0x9B8)            # vaddr == file offset in the first PT_LOAD
TABLE = (0x3C0C, 0x2C0C, 0x280)     # vaddr, file offset, size
STRINGS = [
    (0x255C, b"OMX.TCC.flv1dec", b"OMX.TCC.hevcdec"),
    (0x256C, b"video_decoder.sorenson_h263", b"video_decoder.hevc"),
    (0x2588, b"OMX.TCC.flv1dec.secure", b"OMX.TCC.hevcdec.secure"),
]
ROWS = {0x3C94: 0x255C, 0x3C98: 0x256C, 0x3C9C: 0x2588, 0x3CA0: 0x256C}


def main():
    src, dst = sys.argv[1], sys.argv[2]
    d = bytearray(open(src, "rb").read())
    if hashlib.md5(d).hexdigest() != IN_MD5:
        raise SystemExit("not the stock libTCC_OMXCore.so (md5)")
    word = lambda a: struct.unpack_from("<I", d, a)[0]
    va, off, size = TABLE
    for row, target in ROWS.items():
        assert word(row - va + off) == target, hex(row)
    rows = [word(off + i) for i in range(0, size, 4)]
    for at, old, new in STRINGS:
        assert RODATA[0] <= at and at + len(old) < RODATA[0] + RODATA[1]
        assert d[at:at + len(old) + 1] == old + b"\0", hex(at)
        assert len(new) <= len(old)
        assert rows.count(at) == (2 if at == 0x256C else 1), hex(at)
        assert new + b"\0" not in d, new
        d[at:at + len(old) + 1] = new + b"\0" * (len(old) + 1 - len(new))
    open(dst, "wb").write(d)
    print(dst, hashlib.md5(d).hexdigest())


main()
