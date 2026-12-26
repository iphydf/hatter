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
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.Executor;
import java.util.concurrent.Executors;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

import static me.jappie.hatter.UIBridge.*;

/**
 * Decodes pictures for views and for native code. We apply the EXIF rotation
 * and don't decode more pixels than we need.
 */
final class HatterPictures {
    private static final String TAG = "HatterPictures";

    private HatterPictures() {}

    /** Opens a new stream with the bytes of a picture. We read them more than once. */
    interface Source {
        InputStream open() throws IOException;
    }

    /** Get the maximum number of pixels for a picture of this size. */
    interface Limit {
        long pixels(int width, int height);
    }

    /** A decoded picture. {@code whole} means that the stored picture doesn't have more pixels. */
    static final class Decoded {
        final Bitmap picture;
        final boolean whole;

        Decoded(Bitmap picture, boolean whole) {
            this.picture = picture;
            this.whole = whole;
        }

        /** Whether decoding again with this limit can't give us more pixels. */
        boolean enough(Limit limit) {
            int width = picture.getWidth();
            int height = picture.getHeight();
            // Halving the size leaves more than a quarter of the limit.
            return whole || 4L * width * height >= limit.pixels(width, height);
        }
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
     * Decode a picture and halve the size until it's within the limit. Returns
     * null if this isn't a picture or if the stored picture has more than
     * {@code most} pixels.
     */
    private static Decoded load(Source source, Limit limit, long most) {
        BitmapFactory.Options options = bounds(source);
        int width = options.outWidth;
        int height = options.outHeight;
        if (width <= 0 || (long) width * height > most) {
            return null;
        }
        int degrees = degrees(source);
        boolean upright = degrees % 180 == 0;
        long pixels = limit.pixels(upright ? width : height, upright ? height : width);
        options.inSampleSize = 1;
        while ((long) (width / options.inSampleSize) * (height / options.inSampleSize) > pixels) {
            options.inSampleSize *= 2;
        }
        Bitmap picture = decode(source, options);
        if (picture == null) {
            return null;
        }
        if (degrees != 0) {
            Matrix turn = new Matrix();
            turn.postRotate(degrees);
            picture = Bitmap.createBitmap(picture, 0, 0, picture.getWidth(), picture.getHeight(), turn, true);
        }
        return new Decoded(picture, options.inSampleSize == 1);
    }

    /** As {@link #load}, but with the same limit for all pictures. */
    private static Bitmap load(Source source, long pixels, long most) {
        Decoded decoded = load(source, (width, height) -> pixels, most);
        return decoded == null ? null : decoded.picture;
    }

    // Cache of the pictures we showed last. This uses at most 1/8 of the memory
    // available to the app.
    private static final LruCache<Object, Decoded> shown =
        new LruCache<Object, Decoded>((int) (Runtime.getRuntime().maxMemory() / 8)) {
            @Override
            protected int sizeOf(Object key, Decoded decoded) {
                return decoded.picture.getByteCount();
            }
        };

    /** Where to get a picture for a view. The key is for the cache. */
    static final class Stored {
        final Object key;
        final Source source;

        Stored(Object key, Source source) {
            this.key = key;
            this.source = source;
        }
    }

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

    /** Get a limit that leaves enough pixels to fill a view of this size with the picture. */
    static Limit fill(double across, double down) {
        // An empty view takes the size of the picture.
        if (across <= 0 || down <= 0) {
            return (width, height) -> screenful();
        }
        return (width, height) -> {
            double scale = Math.max(across / width, down / height);
            // Halving the size leaves at least a quarter of these.
            return Math.min(screenful(), (long) Math.ceil(4 * scale * scale * width * height));
        };
    }

    /** Get the pixels we have, or null. There may be too few for the view. */
    static Decoded cached(Stored picture) {
        return shown.get(picture.key);
    }

    /**
     * Pass the picture to {@code show} on the main thread. If the cache doesn't
     * have enough pixels, we decode it in the background, because this takes
     * longer than a frame. We skip pictures that aren't {@code needed} any more.
     */
    static void decode(Stored picture, Limit limit, BooleanSupplier needed, Consumer<Bitmap> show) {
        Decoded known = shown.get(picture.key);
        if (known != null && known.enough(limit)) {
            show.accept(known.picture);
            return;
        }
        decoder.execute(() -> {
            if (!needed.getAsBoolean()) {
                return;
            }
            // Check again because another view may have used the same picture.
            Decoded before = shown.get(picture.key);
            Decoded decoded = before != null && before.enough(limit)
                ? before : load(picture.source, limit, UI_PICTURE_MAX_PIXELS);
            if (decoded == null) {
                Log.e(TAG, "Not a picture we can show: " + picture.key);
                return;
            }
            shown.put(picture.key, decoded);
            main.post(() -> show.accept(decoded.picture));
        });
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
