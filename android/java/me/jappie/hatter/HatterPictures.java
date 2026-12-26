package me.jappie.hatter;

import android.content.Context;
import android.content.res.Resources;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Matrix;
import android.media.ExifInterface;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.util.DisplayMetrics;
import android.util.Log;
import android.util.LruCache;
import android.widget.ImageView;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.ref.WeakReference;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.Collections;
import java.util.Map;
import java.util.UUID;
import java.util.WeakHashMap;
import java.util.concurrent.Executor;
import java.util.concurrent.Executors;

/**
 * Decodes pictures for views and for native code. We apply the EXIF rotation
 * and don't decode more pixels than we need.
 */
final class HatterPictures {
    private static final String TAG = "HatterPictures";

    private HatterPictures() {}

    /** Opens a new stream with the bytes of a picture. We read them more than once. */
    private interface Source {
        InputStream open() throws IOException;
    }

    private static Bitmap decode(Source source, BitmapFactory.Options options) {
        try (InputStream in = source.open()) {
            return BitmapFactory.decodeStream(in, null, options);
        } catch (IOException e) {
            Log.e(TAG, "Not read: " + e.getMessage());
            return null;
        }
    }

    /** Read the stored size of a picture. We can use the result to decode the picture. */
    private static BitmapFactory.Options bounds(Source source) {
        BitmapFactory.Options options = new BitmapFactory.Options();
        options.inJustDecodeBounds = true;
        decode(source, options);
        options.inJustDecodeBounds = false;
        return options;
    }

    /** Get the clockwise rotation of a picture in degrees. */
    private static int degrees(Source source) {
        try (InputStream in = source.open()) {
            switch (new ExifInterface(in).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                case ExifInterface.ORIENTATION_ROTATE_90: return 90;
                case ExifInterface.ORIENTATION_ROTATE_180: return 180;
                case ExifInterface.ORIENTATION_ROTATE_270: return 270;
                default: return 0;
            }
        } catch (IOException e) {
            // Not a picture with EXIF data: as it is.
            return 0;
        }
    }

    /**
     * Decode a picture and halve the size until it has at most {@code pixels}
     * pixels. Returns null if this isn't a picture or if the stored picture has
     * more than {@code most} pixels.
     */
    private static Bitmap load(Source source, long pixels, long most) {
        BitmapFactory.Options options = bounds(source);
        if (options.outWidth <= 0 || (long) options.outWidth * options.outHeight > most) {
            return null;
        }
        options.inSampleSize = 1;
        while ((long) (options.outWidth / options.inSampleSize) * (options.outHeight / options.inSampleSize) > pixels) {
            options.inSampleSize *= 2;
        }
        Bitmap picture = decode(source, options);
        int degrees = picture == null ? 0 : degrees(source);
        if (degrees == 0) {
            return picture;
        }
        Matrix turn = new Matrix();
        turn.postRotate(degrees);
        return Bitmap.createBitmap(picture, 0, 0, picture.getWidth(), picture.getHeight(), turn, true);
    }

    /**
     * We don't show pictures with more pixels because decoding takes too long.
     * Anyone can send us a picture.
     */
    private static final long MAX_PIXELS = 1L << 26;

    // Cache of the pictures we showed last. This uses at most 1/8 of the memory
    // available to the app.
    private static final LruCache<Object, Bitmap> shown =
        new LruCache<Object, Bitmap>((int) (Runtime.getRuntime().maxMemory() / 8)) {
            @Override
            protected int sizeOf(Object key, Bitmap picture) {
                return picture.getByteCount();
            }
        };
    // Views that don't have a picture yet. The value is the key of the picture.
    private static final Map<ImageView, Object> waiting = Collections.synchronizedMap(new WeakHashMap<>());
    private static final Executor decoder = Executors.newSingleThreadExecutor();
    private static final Handler main = new Handler(Looper.getMainLooper());

    /**
     * Get enough pixels for any view: twice as many as the screen has.
     * Android refuses to draw more than 100 MiB, and a pixel can have 8 bytes.
     */
    private static long screenful() {
        DisplayMetrics screen = Resources.getSystem().getDisplayMetrics();
        return Math.min(2L * screen.widthPixels * screen.heightPixels, (100L << 20) / 8);
    }

    /** Show a picture file. The key changes when the file changes. */
    static void show(ImageView view, String path) {
        File file = new File(path);
        show(view, path + " " + file.lastModified() + " " + file.length(), () -> new FileInputStream(file));
    }

    /** Show a picture from bytes. The key is a hash so the cache doesn't keep the bytes. */
    static void show(ImageView view, byte[] data) {
        show(view, UUID.nameUUIDFromBytes(data), () -> new ByteArrayInputStream(data));
    }

    /**
     * Show a picture from the cache or decode it in the background. Decoding
     * takes longer than a frame.
     */
    private static void show(ImageView view, Object key, Source source) {
        Bitmap known = shown.get(key);
        if (known != null) {
            waiting.remove(view);
            view.setImageBitmap(known);
            return;
        }
        waiting.put(view, key);
        view.setImageDrawable(null);
        WeakReference<ImageView> held = new WeakReference<>(view);
        decoder.execute(() -> {
            // The view may be gone or show another picture now.
            if (!key.equals(waiting.get(held.get()))) {
                return;
            }
            // Check again because another view may have used the same picture.
            Bitmap before = shown.get(key);
            Bitmap picture = before != null ? before : load(source, screenful(), MAX_PIXELS);
            if (picture == null) {
                Log.e(TAG, "Not a picture we can show: " + key);
                return;
            }
            shown.put(key, picture);
            main.post(() -> {
                ImageView still = held.get();
                if (waiting.remove(still, key)) {
                    still.setImageBitmap(picture);
                }
            });
        });
    }

    /** Stop waiting for a picture because the view is gone. */
    static void forget(ImageView view) {
        waiting.remove(view);
    }

    /** Clear the cache. This doesn't remove pictures from views. */
    static void trim() {
        shown.evictAll();
    }

    /**
     * Get the width and height of a picture file after the rotation. Returns
     * null if it isn't a picture. Called from native code.
     */
    static byte[] size(byte[] path) {
        Source file = file(path);
        BitmapFactory.Options bounds = bounds(file);
        if (bounds.outWidth <= 0) {
            return null;
        }
        boolean upright = degrees(file) % 180 == 0;
        return ByteBuffer.allocate(8).order(ByteOrder.nativeOrder())
            .putInt(upright ? bounds.outWidth : bounds.outHeight)
            .putInt(upright ? bounds.outHeight : bounds.outWidth).array();
    }

    /**
     * Cut a square from the middle of a picked picture and return it as PNG. We
     * try the sides in order until the PNG has at most {@code limit} bytes.
     * Returns null if this isn't a picture or if no side is small enough.
     */
    static byte[] squarePng(Context context, Uri uri, int[] sides, int limit) {
        // Copied to a file once: read into memory, a RAW photo runs the app
        // out of it, and each open of a cloud picture may download it.
        File copy = null;
        try {
            copy = HatterFiles.copyPicked(context, uri).file;
            String path = copy.getPath();
            Bitmap picture = load(() -> new FileInputStream(path), screenful(), Long.MAX_VALUE);
            if (picture == null) {
                Log.w(TAG, "The picture didn't decode");
                return null;
            }
            int square = Math.min(picture.getWidth(), picture.getHeight());
            Bitmap middle = Bitmap.createBitmap(picture, (picture.getWidth() - square) / 2,
                                                (picture.getHeight() - square) / 2, square, square);
            for (int side : sides) {
                ByteArrayOutputStream png = new ByteArrayOutputStream();
                Bitmap.createScaledBitmap(middle, side, side, true).compress(Bitmap.CompressFormat.PNG, 100, png);
                if (png.size() <= limit) {
                    return png.toByteArray();
                }
            }
            Log.w(TAG, "No side gave a PNG of at most " + limit + " bytes");
            return null;
        } catch (IOException | SecurityException e) {
            Log.w(TAG, "Couldn't copy the picture", e);
            return null;
        } finally {
            if (copy != null) {
                copy.delete();
                copy.getParentFile().delete();
            }
        }
    }

    /**
     * Get the pixels of a picture file. We halve the size until the picture has
     * at most {@code maxPixels} pixels. The result contains the width and height
     * in big endian and then the RGBA pixels (not premultiplied). Returns null if
     * this isn't a picture. Called from native code.
     */
    static byte[] pixels(byte[] path, int maxPixels) {
        Bitmap picture = load(file(path), maxPixels, Long.MAX_VALUE);
        if (picture == null) {
            return null;
        }
        int width = picture.getWidth();
        int height = picture.getHeight();
        int[] argb = new int[width * height];
        picture.getPixels(argb, 0, width, 0, 0, width, height);
        ByteBuffer out = ByteBuffer.allocate(8 + argb.length * 4).putInt(width).putInt(height);
        for (int p : argb) {
            out.putInt(p << 8 | p >>> 24);
        }
        return out.array();
    }

    /**
     * Write a copy of a picture without metadata. Both sides have at most
     * {@code longest} pixels. Returns 1 if we wrote a JPEG, 2 if we wrote a PNG
     * (for pictures with transparency), and 0 if this isn't a picture or if we
     * can't write the file. Called from native code.
     */
    static int shrink(byte[] path, byte[] out, int longest) {
        // This keeps at least `longest` pixels on the longer side.
        Bitmap picture = load(file(path), 4L * longest * longest, Long.MAX_VALUE);
        if (picture == null) {
            return 0;
        }
        int side = Math.max(picture.getWidth(), picture.getHeight());
        if (side > longest) {
            picture = Bitmap.createScaledBitmap(picture, picture.getWidth() * longest / side,
                                                picture.getHeight() * longest / side, true);
        }
        boolean clear = picture.hasAlpha();
        File written = new File(utf8(out));
        boolean done;
        try (OutputStream stream = new FileOutputStream(written)) {
            done = picture.compress(clear ? Bitmap.CompressFormat.PNG : Bitmap.CompressFormat.JPEG, 85, stream);
        } catch (IOException e) {
            done = false;
        }
        if (!done) {
            // Don't leave half a picture behind.
            written.delete();
            return 0;
        }
        return clear ? 2 : 1;
    }

    private static Source file(byte[] path) {
        String name = utf8(path);
        return () -> new FileInputStream(name);
    }

    private static String utf8(byte[] bytes) {
        return new String(bytes, StandardCharsets.UTF_8);
    }
}
