"""Compare a frame the car's decoder wrote (a dump from mctest) with the same frame decoded here.

usage: python3 -I check.py DUMP REF_YUV WIDTH HEIGHT STRIDE SLICE COLOR REF_FIRST DUMP_INDEX [OUT]
The line width and plane height are found, not trusted: the port's (STRIDE, SLICE), its frame
size OUT (WxH: some decoders report their buffer's size there, e.g. 1920x1088 for 720p) and the
picture's own, aligned to 16, 32 and 64, are each tried and the best is reported.
REF_YUV holds consecutive frames from REF_FIRST (yuv420p, 8-bit); the dump is compared with each
and the best is reported with its frame number (a decoder that drops or holds back a frame
saves a neighbour of DUMP_INDEX). Prints one line: the best frame, the Y plane's PSNR, and the
chroma's for planar (I420) and semi-planar (NV12) layouts, so the better one names the layout. A dump too
short for a WIDTHxHEIGHT 8-bit frame is reported as such (the decoder may hand out something
other than plain YUV, such as physical addresses). Exit 0 when Y PSNR >= 30 dB, else 1.
"""
import math
import sys


def psnr(a, b):
    if len(a) != len(b) or not a:
        return 0.0
    se = sum((x - y) * (x - y) for x, y in zip(a, b))
    return 99.0 if se == 0 else 10 * math.log10(255 * 255 * len(a) / se)


def plane(buf, off, w, h, stride):
    out = bytearray()
    for r in range(h):
        out += buf[off + r * stride: off + r * stride + w]
    return bytes(out)


def main():
    dump, ref, w, h, stride, slice_, color, first, want = sys.argv[1:10]
    ow, oh = (int(x) for x in sys.argv[10].split("x")) if len(sys.argv) > 10 and "x" in sys.argv[10] else (0, 0)
    first, want = int(first), int(want)
    w, h, stride, slice_ = int(w), int(h), int(stride), int(slice_)
    al = lambda v, a: (v + a - 1) // a * a
    d = open(dump, "rb").read()
    refs = open(ref, "rb").read()
    strides = sorted({s for s in (stride, ow, w, al(w, 16), al(w, 32), al(w, 64)) if s >= w})
    strides = [s for s in strides if len(d) >= s * h]
    if not strides:
        print(f"short dump: {len(d)} bytes for {w}x{h} (color {color}); not a plain 8-bit frame")
        return 1
    # sample every 4th row to keep it quick on 4K
    rows = range(0, h, 4)
    fsize = w * h * 3 // 2
    best, py, stride = first, -1.0, strides[0]
    for s in strides:
        ys = b"".join(d[y * s: y * s + w] for y in rows)
        for k in range(len(refs) // fsize):
            rk = refs[k * fsize:(k + 1) * fsize]
            p = psnr(ys, b"".join(rk[y * w: y * w + w] for y in rows))
            if p > py:
                best, py, stride = first + k, p, s
    r = refs[(best - first) * fsize:(best - first + 1) * fsize]
    cw, ch = w // 2, h // 2
    ref_u = plane(r, w * h, cw, ch, cw)
    ref_v = plane(r, w * h + cw * ch, cw, ch, cw)
    # the chroma: planar (I420) or semi-planar (NV12), after a Y plane of each likely height
    lay = []
    for sl in sorted({x for x in (slice_, oh, h, al(h, 16), al(h, 32), al(h, 64)) if x >= h}):
        cbase = stride * sl
        if len(d) >= cbase + (stride // 2) * (sl // 2) * 2:
            pu = psnr(plane(d, cbase, cw, ch, stride // 2), ref_u)
            pv = psnr(plane(d, cbase + (stride // 2) * (sl // 2), cw, ch, stride // 2), ref_v)
            lay.append((min(pu, pv), f"I420 slice {sl}: U {pu:.1f} V {pv:.1f}"))
        if len(d) >= cbase + stride * ch:
            uv = plane(d, cbase, w, ch, stride)
            pu, pv = psnr(uv[0::2], ref_u), psnr(uv[1::2], ref_v)
            lay.append((min(pu, pv), f"NV12 slice {sl}: U {pu:.1f} V {pv:.1f}"))
    out = [f"Y {py:.1f} dB at stride {stride}"] + ([max(lay)[1]] if lay else [])
    print(f"frame {best} (saved as {want}) color {color} dump {len(d)} bytes: " + ", ".join(out))
    return 0 if py >= 30 else 1


if __name__ == "__main__":
    sys.exit(main())
