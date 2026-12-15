/*
 * mctest: H.265 and H.264 through the head unit's MediaCodec, as an app uses it. Runs with
 * app_process (no install):
 *
 *   ANDROID_DATA=<dir with dalvik-cache/> CLASSPATH=<dir>/mctest.jar \
 *       app_process /system/bin mctest.Main caps [all | TYPE ...]
 *   ... mctest.Main decode CODEC CLIP WIDTH HEIGHT OUTPUT CSD DUMP_INDEX DUMP_FILE SECONDS
 *
 * caps     one line per decoder MediaCodecList lists for video/avc and video/hevc (or the TYPEs
 *          given; "all": every video type of every codec, encoders too): profiles and colours.
 *          Each line starts that component in the media service.
 * decode   CODEC: a component name (OMX.TCC.hevcdec) or a mime type (video/hevc: the codec
 *          MediaCodec picks). CLIP: records from mkclips.py ("HPR1", count, then per record len,
 *          flags (1 = codec config), pts in microseconds, data). OUTPUT: buffer (frames to byte
 *          buffers; DUMP_INDEX, display order, saved to DUMP_FILE) or surface (frames rendered to a
 *          native window: a SurfaceTexture on an EGL pbuffer, each latched before the next is
 *          released; a player's SurfaceView goes through the compositor and may be served
 *          differently). CSD:
 *          format (the leading config records as csd-0 in the MediaFormat, as ExoPlayer does) or
 *          buffer (sent as codec-config input buffers). Config records later in the clip always go
 *          as codec-config buffers.
 * Output: one line per event; last line "RESULT ..." with the fields hevc-probe prints. Exit 0
 * when every frame came out, 1 codec error, 2 usage, 3 the codec could not be made or configured,
 * 4 time limit (SECONDS for decode, 30 s for caps), 5 fewer frames than fed.
 */
package mctest;

import android.graphics.SurfaceTexture;
import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaCodecList;
import android.media.MediaFormat;
import android.opengl.EGL14;
import android.opengl.EGLConfig;
import android.opengl.EGLContext;
import android.opengl.EGLDisplay;
import android.opengl.EGLSurface;
import android.opengl.GLES11Ext;
import android.opengl.GLES20;
import android.os.Handler;
import android.os.HandlerThread;
import android.view.Surface;

import java.io.BufferedReader;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.FileReader;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

public final class Main {
    private static long t0;

    private static void say(String s) {
        System.out.println(s);
        System.out.flush();
    }

    private static long ms() {
        return System.currentTimeMillis() - t0;
    }

    public static void main(String[] a) {
        t0 = System.currentTimeMillis();
        int rc = 2;
        try {
            if (a.length >= 1 && a[0].equals("caps")) {
                startLimit(30);
                caps(Arrays.copyOfRange(a, 1, a.length));
                rc = 0;
            } else if (a.length == 10 && a[0].equals("decode")) {
                startLimit(Integer.parseInt(a[9]));
                rc = decode(a);
            } else {
                say("usage: mctest caps [all | TYPE ...] | decode CODEC CLIP W H buffer|surface format|buffer DUMP_INDEX DUMP_FILE SECONDS");
            }
        } catch (Throwable t) {
            say("RESULT error " + t);
            rc = 1;
        }
        System.exit(rc);
    }

    /** Ends the process (exit 4) after this many seconds, whatever it is waiting on. */
    private static void startLimit(final int secs) {
        Thread limit = new Thread() {
            @Override
            public void run() {
                try {
                    Thread.sleep(secs * 1000L);
                } catch (InterruptedException e) {
                    return;
                }
                say("RESULT time-limit after " + secs + " s");
                System.exit(4);
            }
        };
        limit.setDaemon(true);
        limit.start();
    }

    private static void caps(String[] want) {
        boolean all = want.length == 1 && want[0].equals("all");
        List<String> types = Arrays.asList(want.length == 0 ? new String[]{"video/avc", "video/hevc"} : want);
        int n = MediaCodecList.getCodecCount(), listed = 0;
        for (int i = 0; i < n; i++) {
            MediaCodecInfo ci = MediaCodecList.getCodecInfoAt(i);
            if (ci.isEncoder() && !all) continue;
            for (String type : ci.getSupportedTypes()) {
                if (all ? !type.startsWith("video/") : !types.contains(type.toLowerCase())) continue;
                listed++;
                StringBuilder p = new StringBuilder();
                StringBuilder c = new StringBuilder();
                String err = "";
                try {
                    MediaCodecInfo.CodecCapabilities cc = ci.getCapabilitiesForType(type);
                    for (MediaCodecInfo.CodecProfileLevel pl : cc.profileLevels) {
                        p.append(p.length() > 0 ? "," : "").append(hex(pl.profile)).append('/').append(hex(pl.level));
                    }
                    for (int cf : cc.colorFormats) c.append(c.length() > 0 ? "," : "").append(hex(cf));
                } catch (Throwable t) {
                    err = " error=" + t.getClass().getSimpleName();
                }
                say("codec name=" + ci.getName() + " encoder=" + (ci.isEncoder() ? 1 : 0) + " type=" + type
                        + " profiles=" + (p.length() > 0 ? p : "-") + " colors=" + (c.length() > 0 ? c : "-") + err);
            }
        }
        say("RESULT caps codecs=" + n + " listed=" + listed);
    }

    private static String hex(int v) {
        return "0x" + Integer.toHexString(v);
    }

    private static final class Rec {
        int flags;
        long pts;
        byte[] data;
    }

    private static List<Rec> readClip(String path) throws IOException {
        FileInputStream in = new FileInputStream(path);
        byte[] all;
        try {
            all = new byte[in.available()];
            int off = 0;
            while (off < all.length) {
                int r = in.read(all, off, all.length - off);
                if (r < 0) break;
                off += r;
            }
        } finally {
            in.close();
        }
        ByteBuffer b = ByteBuffer.wrap(all).order(ByteOrder.LITTLE_ENDIAN);
        if (all.length < 8 || b.getInt(0) != 0x31525048) throw new IOException("not an HPR1 clip");
        int n = b.getInt(4);
        b.position(8);
        List<Rec> out = new ArrayList<Rec>();
        for (int i = 0; i < n; i++) {
            Rec r = new Rec();
            int len = b.getInt();
            r.flags = b.getInt();
            r.pts = b.getInt() & 0xffffffffL;
            r.data = new byte[len];
            b.get(r.data);
            out.add(r);
        }
        return out;
    }

    /** The path of the libstagefright.so this process mapped (shows which copy ran). */
    private static String mappedStagefright() {
        try {
            BufferedReader r = new BufferedReader(new FileReader("/proc/self/maps"));
            try {
                for (String l; (l = r.readLine()) != null; ) {
                    int i = l.indexOf('/');
                    if (i >= 0 && l.endsWith("/libstagefright.so")) return l.substring(i);
                }
            } finally {
                r.close();
            }
        } catch (IOException e) {
            return "unreadable";
        }
        return "not mapped";
    }

    /**
     * An EGL pbuffer context with an external texture and its SurfaceTexture. The SurfaceTexture
     * is made on its own HandlerThread: it delivers onFrameAvailable on the Looper of the thread
     * that made it, and app_process has no main Looper.
     */
    private static final class Gl implements Runnable, SurfaceTexture.OnFrameAvailableListener {
        EGLDisplay dpy;
        EGLContext ctx;
        EGLSurface pb;
        SurfaceTexture st;
        Surface surface;
        HandlerThread cb;
        final Object lock = new Object();
        int available;
        int misses;
        int texName;
        SurfaceTexture made;

        Gl() {
            dpy = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY);
            int[] v = new int[2];
            if (!EGL14.eglInitialize(dpy, v, 0, v, 1)) throw new RuntimeException("eglInitialize");
            int[] attr = {EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8,
                    EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT,
                    EGL14.EGL_NONE};
            EGLConfig[] cfg = new EGLConfig[1];
            int[] num = new int[1];
            if (!EGL14.eglChooseConfig(dpy, attr, 0, cfg, 0, 1, num, 0) || num[0] < 1) throw new RuntimeException("eglChooseConfig");
            ctx = EGL14.eglCreateContext(dpy, cfg[0], EGL14.EGL_NO_CONTEXT, new int[]{EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE}, 0);
            pb = EGL14.eglCreatePbufferSurface(dpy, cfg[0], new int[]{EGL14.EGL_WIDTH, 16, EGL14.EGL_HEIGHT, 16, EGL14.EGL_NONE}, 0);
            if (ctx == null || pb == null || !EGL14.eglMakeCurrent(dpy, pb, pb, ctx)) throw new RuntimeException("egl context");
            int[] tex = new int[1];
            GLES20.glGenTextures(1, tex, 0);
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, tex[0]);
            texName = tex[0];
            cb = new HandlerThread("mctest-frames");
            cb.start();
            new Handler(cb.getLooper()).post(this);
            synchronized (lock) {
                long end = System.currentTimeMillis() + 2000;
                while (made == null && System.currentTimeMillis() < end) {
                    try {
                        lock.wait(100);
                    } catch (InterruptedException e) {
                        break;
                    }
                }
                st = made;
            }
            if (st == null) throw new RuntimeException("SurfaceTexture not made");
            surface = new Surface(st);
        }

        /** On the callback thread: the SurfaceTexture, so its callbacks come to that thread. */
        @Override
        public void run() {
            SurfaceTexture t = new SurfaceTexture(texName);
            t.setOnFrameAvailableListener(this);
            synchronized (lock) {
                made = t;
                lock.notifyAll();
            }
        }

        @Override
        public void onFrameAvailable(SurfaceTexture x) {
            synchronized (lock) {
                available++;
                lock.notifyAll();
            }
        }

        /**
         * Waits for the next frame on the surface and latches it (updateTexImage, on this thread,
         * where the context is current); false after 300 ms. After 3 misses in a row it stops
         * waiting: the producer then runs out of buffers and the run shows it.
         */
        boolean latch() throws InterruptedException {
            if (misses >= 3) return false;
            synchronized (lock) {
                long end = System.currentTimeMillis() + 300;
                while (available == 0) {
                    long left = end - System.currentTimeMillis();
                    if (left <= 0) {
                        misses++;
                        return false;
                    }
                    lock.wait(left);
                }
                available--;
            }
            st.updateTexImage();
            misses = 0;
            return true;
        }

        void release() {
            surface.release();
            st.release();
            cb.quit();
            EGL14.eglMakeCurrent(dpy, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT);
            EGL14.eglDestroySurface(dpy, pb);
            EGL14.eglDestroyContext(dpy, ctx);
            EGL14.eglTerminate(dpy);
        }
    }

    private static int decode(String[] a) throws Exception {
        final String codecArg = a[1];
        String clip = a[2];
        int w = Integer.parseInt(a[3]);
        int h = Integer.parseInt(a[4]);
        boolean toSurface = a[5].equals("surface");
        boolean csdInFormat = a[6].equals("format");
        // aa: as the head unit's Android Auto library makes its decoder: a format of type, width and
        // height only (no input size), the codec config sent as input buffers
        boolean aaFormat = a[6].equals("aa");
        int dumpIndex = Integer.parseInt(a[7]);
        String dumpFile = a[8];
        if (!toSurface && !a[5].equals("buffer") || !csdInFormat && !aaFormat && !a[6].equals("buffer")) {
            say("usage: OUTPUT buffer|surface, CSD format|buffer|aa");
            return 2;
        }
        List<Rec> recs = readClip(clip);
        String mime = codecArg.startsWith("video/") ? codecArg
                : codecArg.contains("hevc") ? "video/hevc" : codecArg.contains("avc") ? "video/avc" : null;
        if (mime == null) {
            say("usage: CODEC names no known type");
            return 2;
        }
        int first = 0;
        MediaFormat fmt = MediaFormat.createVideoFormat(mime, w, h);
        int maxIn = 0;
        for (Rec r : recs) maxIn = Math.max(maxIn, r.data.length);
        if (!aaFormat) fmt.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, maxIn);
        if (csdInFormat) {
            int len = 0;
            while (first < recs.size() && (recs.get(first).flags & 1) != 0) len += recs.get(first++).data.length;
            if (len > 0) {
                ByteBuffer csd = ByteBuffer.allocate(len);
                for (int i = 0; i < first; i++) csd.put(recs.get(i).data);
                csd.flip();
                fmt.setByteBuffer("csd-0", csd);
            }
        }
        say("clip records=" + recs.size() + " csd-0=" + (csdInFormat ? first + " records" : "none") + " max-input=" + maxIn);

        Gl gl = null;
        MediaCodec codec;
        try {
            codec = codecArg.startsWith("video/") ? MediaCodec.createDecoderByType(mime) : MediaCodec.createByCodecName(codecArg);
            if (toSurface) gl = new Gl();
            codec.configure(fmt, toSurface ? gl.surface : null, null, 0);
            codec.start();
        } catch (Throwable t) {
            say("RESULT init-failed " + t);
            return 3;
        }
        String name = codecArg.startsWith("video/") ? "by-type:" + mime + ":" + codec.getName() : codecArg;
        say("init " + name + " t=" + ms() + " libstagefright=" + mappedStagefright());

        ByteBuffer[] ins = codec.getInputBuffers();
        ByteBuffer[] outs = codec.getOutputBuffers();
        // what a caller that copies each record in without a bound (the AA library) relies on
        int inCap = ins.length > 0 ? ins[0].capacity() : 0;
        say("input buffers=" + ins.length + " capacity=" + inCap + " largest-record=" + maxIn
                + (maxIn > inCap ? " OVER" : " fits"));
        MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
        int rec = first, framesIn = 0, framesOut = 0, unlatched = 0, errors = 0;
        long firstOut = -1, lastOut = -1, quietSince = ms();
        boolean inEos = false, outEos = false;
        int color = 0, stride = 0, slice = 0, ow = 0, oh = 0;
        String err = "";
        try {
            while (!outEos) {
                if (!inEos) {
                    int ii = codec.dequeueInputBuffer(5000);
                    if (ii >= 0) {
                        Rec r = recs.get(rec);
                        ByteBuffer b = ins[ii];
                        b.clear();
                        b.put(r.data);
                        boolean last = rec + 1 == recs.size();
                        int fl = ((r.flags & 1) != 0 ? MediaCodec.BUFFER_FLAG_CODEC_CONFIG : 0)
                                | (last ? MediaCodec.BUFFER_FLAG_END_OF_STREAM : 0);
                        codec.queueInputBuffer(ii, 0, r.data.length, r.pts, fl);
                        if ((r.flags & 1) == 0) framesIn++;
                        rec++;
                        if (last) {
                            inEos = true;
                            say("fed records=" + rec + " frames=" + framesIn + " t=" + ms());
                        }
                    }
                }
                int oi = codec.dequeueOutputBuffer(info, 5000);
                if (oi == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    MediaFormat f = codec.getOutputFormat();
                    say("output format " + f);
                    color = f.containsKey(MediaFormat.KEY_COLOR_FORMAT) ? f.getInteger(MediaFormat.KEY_COLOR_FORMAT) : 0;
                    ow = f.getInteger(MediaFormat.KEY_WIDTH);
                    oh = f.getInteger(MediaFormat.KEY_HEIGHT);
                    stride = f.containsKey("stride") ? f.getInteger("stride") : ow;
                    slice = f.containsKey("slice-height") ? f.getInteger("slice-height") : oh;
                } else if (oi == MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED) {
                    outs = codec.getOutputBuffers();
                } else if (oi >= 0) {
                    boolean eos = (info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0;
                    boolean frame = !eos || info.size > 0;
                    if (frame) {
                        if (firstOut < 0) {
                            firstOut = ms();
                            say("first-frame size=" + info.size + " flags=0x" + Integer.toHexString(info.flags) + " pts=" + info.presentationTimeUs + " t=" + firstOut);
                        }
                        if (!toSurface && framesOut == dumpIndex && !dumpFile.equals("-")) {
                            ByteBuffer ob = outs[oi].duplicate();
                            ob.limit(info.offset + info.size);
                            ob.position(info.offset);
                            byte[] bytes = new byte[info.size];
                            ob.get(bytes);
                            FileOutputStream fo = new FileOutputStream(dumpFile);
                            try {
                                fo.write(bytes);
                            } finally {
                                fo.close();
                            }
                            say("dumped frame " + dumpIndex + " (" + bytes.length + " bytes)");
                        }
                        framesOut++;
                        lastOut = ms();
                    }
                    codec.releaseOutputBuffer(oi, toSurface && frame);
                    if (toSurface && frame && !gl.latch()) unlatched++;
                    if (eos) outEos = true;
                    quietSince = ms();
                }
                if (inEos && ms() - quietSince > 3000) {
                    say("drain: no new frame in 3 s");
                    break;
                }
            }
        } catch (Throwable t) {
            errors++;
            err = t.toString();
            say("error " + err);
        }
        long span = lastOut - firstOut;
        say("RESULT name=" + name + " mode=" + (toSurface ? "surface" : "buffer") + " csd=" + (csdInFormat ? "format" : aaFormat ? "aa" : "buffer")
                + " init=ok out=" + ow + "x" + oh + " color=" + hex(color) + " stride=" + stride + " slice=" + slice
                + " frames_in=" + framesIn + " frames_out=" + framesOut + " first_ms=" + firstOut
                + " fps_x10=" + (span > 0 && framesOut > 1 ? (framesOut - 1) * 10000L / span : 0)
                + " errors=" + errors + " last_error=0x0 eos=" + (outEos ? 1 : 0) + " unlatched=" + unlatched);
        try {
            codec.stop();
            codec.release();
            if (gl != null) gl.release();
        } catch (Throwable t) {
            say("teardown error " + t);
        }
        say("teardown done t=" + ms());
        return errors > 0 ? 1 : framesOut < framesIn ? 5 : 0;
    }
}
