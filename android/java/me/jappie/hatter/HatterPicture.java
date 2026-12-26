package me.jappie.hatter;

import android.content.Context;
import android.graphics.Bitmap;
import android.widget.ImageView;
import java.io.ByteArrayInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.lang.ref.WeakReference;
import java.util.UUID;

/**
 * A view that shows a picture. Lists keep hidden rows for reuse. We drop the
 * picture of a hidden row to save memory.
 */
final class HatterPicture extends ImageView {
    // This is null if we don't decode the picture, e.g. for videos.
    private volatile HatterPictures.Stored wanted;
    private volatile boolean hidden;
    private final Bitmap[] frames = new Bitmap[3];
    private int turn;

    HatterPicture(Context context) {
        super(context);
    }

    /** Show a picture file. The key changes when the file changes. */
    void show(String path) {
        File file = new File(path);
        String key = path + " " + file.lastModified() + " " + file.length();
        show(new HatterPictures.Stored(key, () -> new FileInputStream(file)));
    }

    /** Show a picture from bytes. The key is a hash so the cache doesn't keep the bytes. */
    void show(byte[] data) {
        show(new HatterPictures.Stored(UUID.nameUUIDFromBytes(data), () -> new ByteArrayInputStream(data)));
    }

    /**
     * Get a bitmap for the next frame of a video. We use them in turns, so the
     * screen never shows one that we draw into, and don't make new ones all the time.
     */
    synchronized Bitmap nextFrame(int width, int height) {
        turn = (turn + 1) % frames.length;
        Bitmap frame = frames[turn];
        if (frame == null || frame.getWidth() != width || frame.getHeight() != height) {
            frame = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888);
            frames[turn] = frame;
        }
        return frame;
    }

    /** Leave the view alone, because it's gone or shows something else. */
    void forget() {
        wanted = null;
    }

    /** Show the cached pixels first. After the layout, we know how many we need. */
    private void show(HatterPictures.Stored picture) {
        wanted = picture;
        HatterPictures.Decoded known = HatterPictures.cached(picture);
        if (known == null) {
            setImageDrawable(null);
        } else {
            setImageBitmap(known.picture);
        }
        post(this::fit);
    }

    /** Get enough pixels for the size of the view. */
    private void fit() {
        HatterPictures.Stored picture = wanted;
        if (picture == null || !isShown()) {
            return;
        }
        WeakReference<HatterPicture> held = new WeakReference<>(this);
        HatterPictures.Limit limit = HatterPictures.fill(getWidth(), getHeight());
        HatterPictures.decode(picture, limit, () -> waits(held.get(), picture), pixels -> {
            HatterPicture view = held.get();
            if (waits(view, picture)) {
                view.setImageBitmap(pixels);
            }
        });
    }

    /** Whether the view is still there and should show this picture. */
    private static boolean waits(HatterPicture view, HatterPictures.Stored picture) {
        return view != null && view.wanted == picture && !view.hidden;
    }

    /** If the view grows, it may need more pixels. */
    @Override
    protected void onSizeChanged(int width, int height, int oldWidth, int oldHeight) {
        super.onSizeChanged(width, height, oldWidth, oldHeight);
        if (width > oldWidth || height > oldHeight) {
            fit();
        }
    }

    @Override
    protected void onAttachedToWindow() {
        super.onAttachedToWindow();
        hidden = false;
        if (wanted != null) {
            if (getDrawable() == null) {
                show(wanted);
            } else {
                post(this::fit);
            }
        }
    }

    @Override
    public void onVisibilityAggregated(boolean isVisible) {
        super.onVisibilityAggregated(isVisible);
        if (isVisible && wanted != null) {
            if (getDrawable() == null) {
                show(wanted);
            } else {
                post(this::fit);
            }
        }
    }

    @Override
    public void onStartTemporaryDetach() {
        super.onStartTemporaryDetach();
        hidden = true;
        // This also happens when the items change. Then the row comes back immediately.
        post(() -> {
            if (hidden && wanted != null) {
                setImageDrawable(null);
            }
        });
    }

    @Override
    public void onFinishTemporaryDetach() {
        super.onFinishTemporaryDetach();
        hidden = false;
        if (wanted != null && getDrawable() == null) {
            show(wanted);
        }
    }
}
