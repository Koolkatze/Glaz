package dev.glaz.glaz;

import java.util.Arrays;

/**
 * Mirilla's picture: a screen capture made a few dozen rows of four shades
 * (apps/mirilla/README.md). The middle of the capture in the picture's
 * proportion (16:9: a video in full screen), averaged down, its levels
 * stretched to the frame's darkest and lightest (2nd and 98th percentile,
 * eased over frames), then ordered dithering (Bayer 4x4) to 0..3.
 *
 * Each pixel keeps its shade until its brightness moves more than
 * HYSTERESIS from where it last changed: a video's compression noise would
 * otherwise flip shades on a still scene, and every flipped row is a row
 * more over Bluetooth. Ordered dithering, unlike error diffusion, gives a
 * still scene the same pattern every frame, for the same reason.
 *
 * Java, not Kotlin, so the same class runs off the phone in a plain JVM.
 */
final class MirillaQuantizer {
    static final int HYSTERESIS = 10;

    private static final int[] BAYER4 = {
            0, 8, 2, 10,
            12, 4, 14, 6,
            3, 11, 1, 9,
            15, 7, 13, 5};

    private int width;
    private int height;
    private byte[] lum;
    private byte[] shades;
    private int[] anchor;
    private final int[] hist = new int[256];
    private float lo = 16f;
    private float hi = 235f;

    MirillaQuantizer(int width, int height) {
        setSize(width, height);
    }

    int width() {
        return width;
    }

    int height() {
        return height;
    }

    /** A new size starts over: every pixel takes its shade afresh. */
    void setSize(int w, int h) {
        if (w < 2 || h < 1 || (w & 1) != 0) throw new IllegalArgumentException("size " + w + "x" + h);
        if (w == width && h == height) return;
        width = w;
        height = h;
        lum = new byte[w * h];
        shades = new byte[w * h];
        anchor = new int[w * h];
        Arrays.fill(anchor, -1000);
    }

    /**
     * One captured frame, RGBA_8888 as ImageReader gives it, to the bytes
     * Dart gets: width, height, then a shade 0..3 a byte, row by row.
     */
    byte[] frame(byte[] rgba, int rowStride, int pixelStride, int srcW, int srcH) {
        downscale(rgba, rowStride, pixelStride, srcW, srcH);
        quantize();
        byte[] out = new byte[2 + shades.length];
        out[0] = (byte) width;
        out[1] = (byte) height;
        System.arraycopy(shades, 0, out, 2, shades.length);
        return out;
    }

    private void downscale(byte[] rgba, int rowStride, int pixelStride, int srcW, int srcH) {
        int w = width, h = height;
        int cropW, cropH, x0, y0;
        if ((long) srcW * h > (long) srcH * w) {
            cropH = srcH;
            cropW = Math.max(1, (int) ((long) srcH * w / h));
            x0 = (srcW - cropW) / 2;
            y0 = 0;
        } else {
            cropW = srcW;
            cropH = Math.max(1, (int) ((long) srcW * h / w));
            x0 = 0;
            y0 = (srcH - cropH) / 2;
        }
        int o = 0;
        for (int oy = 0; oy < h; oy++) {
            int sy0 = y0 + oy * cropH / h;
            int sy1 = Math.max(sy0 + 1, y0 + (oy + 1) * cropH / h);
            for (int ox = 0; ox < w; ox++) {
                int sx0 = x0 + ox * cropW / w;
                int sx1 = Math.max(sx0 + 1, x0 + (ox + 1) * cropW / w);
                int sum = 0, cnt = 0;
                for (int sy = sy0; sy < sy1; sy++) {
                    int p = sy * rowStride + sx0 * pixelStride;
                    for (int sx = sx0; sx < sx1; sx++, p += pixelStride) {
                        int r = rgba[p] & 0xFF;
                        int g = rgba[p + 1] & 0xFF;
                        int b = rgba[p + 2] & 0xFF;
                        sum += (r * 77 + g * 150 + b * 29) >> 8;
                        cnt++;
                    }
                }
                lum[o++] = (byte) (sum / cnt);
            }
        }
    }

    private void quantize() {
        final int n = width * height;
        Arrays.fill(hist, 0);
        for (int i = 0; i < n; i++) hist[lum[i] & 0xFF]++;
        int pLo = percentile(n * 2 / 100);
        int pHi = percentile(n * 98 / 100);
        lo += (pLo - lo) * 0.15f;
        hi += (pHi - hi) * 0.15f;
        float scale = 255f / Math.max(32f, hi - lo);

        int i = 0;
        for (int y = 0; y < height; y++) {
            int brow = (y & 3) * 4;
            for (int x = 0; x < width; x++, i++) {
                int v = (int) (((lum[i] & 0xFF) - lo) * scale);
                if (v < 0) v = 0;
                else if (v > 255) v = 255;
                int diff = v - anchor[i];
                if (diff > HYSTERESIS || diff < -HYSTERESIS) {
                    int q = v * 3;              // 0..765
                    int base = q / 255;         // 0..3
                    int frac = q - base * 255;  // 0..254
                    int t = (BAYER4[brow + (x & 3)] * 2 + 1) * 255 / 32;
                    int shade = base + (frac > t ? 1 : 0);
                    if (shade > 3) shade = 3;
                    if (shade != shades[i]) {
                        shades[i] = (byte) shade;
                        anchor[i] = v;
                    }
                }
            }
        }
    }

    private int percentile(int k) {
        int acc = 0;
        for (int v = 0; v < 256; v++) {
            acc += hist[v];
            if (acc > k) return v;
        }
        return 255;
    }
}
