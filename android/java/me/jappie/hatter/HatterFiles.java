package me.jappie.hatter;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.provider.OpenableColumns;
import android.util.Log;
import android.webkit.MimeTypeMap;
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts.GetContent;
import androidx.activity.result.contract.ActivityResultContracts.GetMultipleContents;
import androidx.activity.result.contract.ActivityResultContracts.StartActivityForResult;
import androidx.activity.result.contract.ActivityResultContracts.TakePicture;
import androidx.core.content.FileProvider;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.file.Files;
import java.util.Collections;
import java.util.List;
import java.util.function.Consumer;

import static java.nio.charset.StandardCharsets.UTF_8;

/**
 * Exchange files with other apps. Native code calls the static methods on the
 * main thread. Texts are in UTF-8.
 */
final class HatterFiles {
    private static final String TAG = "HatterFiles";
    private static final String SIDES = "sides";
    private static final String LIMIT = "limit";
    private static final String SAVING = "saving";
    private static final String CAPTURING = "capturing";
    private static final String PURPOSE = "purpose";

    private final HatterActivity activity;
    private final ActivityResultLauncher<String> one;
    private final ActivityResultLauncher<String> several;
    private final ActivityResultLauncher<String> picture;
    private final ActivityResultLauncher<Uri> camera;
    private final ActivityResultLauncher<Intent> document;

    /**
     * The details of the requests that other apps didn't answer yet. The activity
     * saves this because Android may recreate it before the answer comes.
     */
    Bundle pending = new Bundle();

    HatterFiles(HatterActivity activity) {
        this.activity = activity;
        one = activity.registerForActivityResult(new GetContent(),
            uri -> copyAll(uri == null ? Collections.emptyList() : Collections.singletonList(uri)));
        several = activity.registerForActivityResult(new GetMultipleContents(), this::copyAll);
        picture = activity.registerForActivityResult(new GetContent(), this::cutPicture);
        camera = activity.registerForActivityResult(new TakePicture(), this::keepCaptured);
        document = activity.registerForActivityResult(new StartActivityForResult(), result -> {
            Intent data = result.getResultCode() == Activity.RESULT_OK ? result.getData() : null;
            saveTo(data == null ? null : data.getData());
        });
    }

    private static native void onPicked(byte[] purpose, byte[] path, byte[] name, long size);
    private static native void onPicturePicked(byte[] png);

    private static void inActivity(Consumer<HatterFiles> action) {
        HatterActivity activity = HatterActivity.current();
        if (activity != null) {
            action.accept(activity.files);
        }
    }

    /** Start another app. If there is none, tell the user and return false. */
    private boolean start(Runnable start, String none) {
        try {
            start.run();
            return true;
        } catch (ActivityNotFoundException e) {
            HatterActivity.tell(activity, none);
            return false;
        }
    }

    /** Let the user pick files of a MIME type. The app gets the purpose back with each file. */
    static void pick(byte[] purpose, byte[] mimeType, boolean several) {
        inActivity(files -> {
            files.pending.putByteArray(PURPOSE, purpose);
            files.start(() -> (several ? files.several : files.one).launch(new String(mimeType, UTF_8)),
                        "No app picks files");
        });
    }

    private void copyAll(List<Uri> uris) {
        // The user may already pick other files while we copy these.
        byte[] purpose = pending.getByteArray(PURPOSE);
        new Thread(() -> {
            for (Uri uri : uris) {
                try {
                    Picked picked = copyPicked(activity, uri);
                    activity.runOnUiThread(() -> onPicked(purpose, picked.file, picked.name));
                } catch (IOException | SecurityException e) {
                    Log.e(TAG, "Picked file not copied", e);
                    activity.runOnUiThread(() -> HatterActivity.tell(activity, "Couldn't open the file"));
                }
            }
        }).start();
    }

    private static void onPicked(byte[] purpose, File file, String name) {
        onPicked(purpose, file.getAbsolutePath().getBytes(UTF_8), name.getBytes(UTF_8), file.length());
    }

    /** A picked file, copied where native code can read it, and its own name. */
    static final class Picked {
        final File file;
        final String name;

        Picked(File file, String name) {
            this.file = file;
            this.name = name;
        }
    }

    /** Copy what the user picked into the cache. Slow, so not on the UI thread. */
    static Picked copyPicked(Context context, Uri uri) throws IOException {
        ContentResolver resolver = context.getContentResolver();
        String name = "file";
        try (Cursor cursor = resolver.query(uri, new String[] {OpenableColumns.DISPLAY_NAME},
                                            null, null, null)) {
            if (cursor != null && cursor.moveToFirst() && !cursor.isNull(0)) {
                name = new File(cursor.getString(0)).getName();
            }
        }
        File dir = new File(new File(context.getCacheDir(), "picked"),
                            Long.toString(System.nanoTime()));
        if (!dir.mkdirs()) {
            throw new IOException("Cannot make " + dir);
        }
        // Paths stay ASCII, for native code that doesn't know the encoding.
        File file = new File(dir, name.replaceAll("[^A-Za-z0-9._-]", "_"));
        try (InputStream in = resolver.openInputStream(uri)) {
            if (in == null) {
                throw new IOException("Cannot read " + uri);
            }
            Files.copy(in, file.toPath());
        }
        return new Picked(file, name);
    }

    /**
     * Let the user pick a picture. Haskell gets a square PNG with one of the sides,
     * which are ints in the native byte order, and at most {@code limit} bytes.
     */
    static void pickPicture(byte[] sides, int limit) {
        int[] all = new int[sides.length / 4];
        ByteBuffer.wrap(sides).order(ByteOrder.nativeOrder()).asIntBuffer().get(all);
        inActivity(files -> {
            files.pending.putIntArray(SIDES, all);
            files.pending.putInt(LIMIT, limit);
            files.start(() -> files.picture.launch("image/*"), "No app picks pictures");
        });
    }

    private void cutPicture(Uri uri) {
        int[] sides = pending.getIntArray(SIDES);
        int limit = pending.getInt(LIMIT);
        if (uri == null || sides == null) {
            return;
        }
        new Thread(() -> {
            byte[] png = HatterPictures.squarePng(activity, uri, sides, limit);
            activity.runOnUiThread(() -> {
                if (png != null) {
                    onPicturePicked(png);
                } else {
                    HatterActivity.tell(activity, "Couldn't use the picture");
                }
            });
        }).start();
    }

    /** Take a picture with the camera app for a purpose. */
    static void capture(byte[] purpose) {
        inActivity(files -> {
            files.pending.putByteArray(PURPOSE, purpose);
            File dir = new File(files.activity.getCacheDir(), "capture");
            dir.mkdirs();
            File picture = new File(dir, "IMG_" + System.currentTimeMillis() + ".jpg");
            files.pending.putString(CAPTURING, picture.getPath());
            files.start(() -> files.camera.launch(files.uriOf(picture, picture.getName())), "No camera app");
        });
    }

    private void keepCaptured(boolean done) {
        File picture = takePending(CAPTURING);
        if (picture != null && done && picture.length() > 0) {
            onPicked(pending.getByteArray(PURPOSE), picture, picture.getName());
        } else if (picture != null) {
            picture.delete();
        }
    }

    /** Let the user save a file, which is deleted afterwards. */
    static void save(byte[] path, byte[] name, byte[] mimeType) {
        // We can't use CreateDocument because it only takes one MIME type for all files.
        Intent intent = new Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(new String(mimeType, UTF_8))
            .putExtra(Intent.EXTRA_TITLE, new String(name, UTF_8));
        inActivity(files -> {
            files.pending.putString(SAVING, new String(path, UTF_8));
            if (!files.start(() -> files.document.launch(intent), "No app saves files")) {
                files.saveTo(null);
            }
        });
    }

    /** Write the file to the address that the user chose. Null means that they cancelled. */
    private void saveTo(Uri uri) {
        File file = takePending(SAVING);
        if (file == null) {
            return;
        }
        if (uri == null) {
            file.delete();
            return;
        }
        new Thread(() -> {
            boolean saved = false;
            // Truncate the file because the user may have chosen a longer one.
            try (OutputStream out = activity.getContentResolver().openOutputStream(uri, "wt")) {
                if (out == null) {
                    throw new FileNotFoundException(uri.toString());
                }
                Files.copy(file.toPath(), out);
                saved = true;
            } catch (IOException | SecurityException e) {
                Log.e(TAG, "Not saved", e);
            }
            file.delete();
            String told = saved ? "Saved" : "Couldn't save";
            activity.runOnUiThread(() -> HatterActivity.tell(activity, told));
        }).start();
    }

    /** Get a file that we asked something for and forget it. Returns null if there is none. */
    private File takePending(String key) {
        String path = pending.getString(key);
        pending.remove(key);
        return path == null ? null : new File(path);
    }

    /** Show a file in another app under this name. */
    static void open(byte[] path, byte[] nameBytes) {
        File file = new File(new String(path, UTF_8));
        String name = new String(nameBytes, UTF_8);
        inActivity(files -> {
            Intent intent = new Intent(Intent.ACTION_VIEW)
                .setDataAndType(files.uriOf(file, name), mimeType(name))
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            files.start(() -> files.activity.startActivity(intent), "No app opens this file");
        });
    }

    /** Open a web or mail address in another app. */
    static void openUri(byte[] uri) {
        Intent intent = new Intent(Intent.ACTION_VIEW, Uri.parse(new String(uri, UTF_8)));
        inActivity(files -> files.start(() -> files.activity.startActivity(intent), "No app opens this link"));
    }

    /** Get the address of a file for other apps. The file must be in the files or the cache of the app. */
    private Uri uriOf(File file, String name) {
        return FileProvider.getUriForFile(activity, activity.getPackageName() + ".files", file, name);
    }

    private static String mimeType(String name) {
        int dot = name.lastIndexOf('.');
        String type = dot < 0 ? null
            : MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substring(dot + 1).toLowerCase());
        return type != null ? type : "application/octet-stream";
    }
}
