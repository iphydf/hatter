package me.jappie.hatter;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.ImageFormat;
import android.hardware.display.DisplayManager;
import android.hardware.camera2.CameraAccessException;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.hardware.camera2.params.StreamConfigurationMap;
import android.media.Image;
import android.media.ImageReader;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;
import android.util.Size;
import android.view.Display;
import android.view.Surface;
import java.lang.ref.WeakReference;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;

/**
 * The video of a call, driven from native code on any thread: frames drawn
 * into the image views that show a stream by its key, and the camera's
 * frames, upright, passed to {@link #onFrame}. Frames are I420: the Y
 * plane, then U and V at half the width and height, rounded up.
 */
public final class HatterCallVideo {
    private static final String TAG = "HatterCallVideo";
    /** About the size calls send. */
    private static final int WANTED_WIDTH = 640;
    private static final int WANTED_HEIGHT = 480;
    /** At most this many camera frames a second go to native code. */
    private static final int MAX_FPS = 15;

    private static final Map<String, WeakReference<HatterPicture>> views =
        Collections.synchronizedMap(new HashMap<>());
    private static final Handler main = new Handler(Looper.getMainLooper());

    private static final Object lock = new Object();
    private static HandlerThread thread;
    private static CameraDevice camera;
    private static ImageReader reader;
    private static long lastFrame;

    private HatterCallVideo() {}

    /** Turn an image of the camera clockwise and pass it on. */
    private static native void onFrame(ByteBuffer y, int yStride, ByteBuffer u, ByteBuffer v, int stride, int step,
                                       int width, int height, int rotation);

    /** Draw a frame into a bitmap that has the same size. */
    private static native void draw(ByteBuffer i420, Bitmap bitmap);

    /** The view now showing the stream, from the renderer on the UI thread. */
    static void attach(String key, HatterPicture view) {
        view.forget();
        views.put(key, new WeakReference<>(view));
    }

    public static void show(byte[] key, int width, int height, ByteBuffer i420) {
        WeakReference<HatterPicture> shown = views.get(new String(key, StandardCharsets.UTF_8));
        HatterPicture view = shown == null ? null : shown.get();
        if (view == null) {
            return;
        }
        Bitmap frame = view.nextFrame(width, height);
        draw(i420, frame);
        main.post(() -> view.setImageBitmap(frame));
    }

    public static void startCamera(Context context, boolean front) {
        synchronized (lock) {
            stopCamera();
            CameraManager manager = (CameraManager) context.getSystemService(Context.CAMERA_SERVICE);
            try {
                String id = null;
                CameraCharacteristics characteristics = null;
                int facing = front ? CameraCharacteristics.LENS_FACING_FRONT : CameraCharacteristics.LENS_FACING_BACK;
                for (String candidate : manager.getCameraIdList()) {
                    CameraCharacteristics c = manager.getCameraCharacteristics(candidate);
                    Integer lens = c.get(CameraCharacteristics.LENS_FACING);
                    if (id == null || (lens != null && lens == facing)) {
                        id = candidate;
                        characteristics = c;
                        if (lens != null && lens == facing) {
                            break;
                        }
                    }
                }
                if (id == null) {
                    Log.e(TAG, "No camera");
                    return;
                }
                Integer sensor = characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION);
                final int sensorDegrees = sensor == null ? 0 : sensor;
                final boolean facingFront = front;
                final Display display = ((DisplayManager) context.getSystemService(Context.DISPLAY_SERVICE))
                    .getDisplay(Display.DEFAULT_DISPLAY);
                Size size = closestSize(characteristics);
                thread = new HandlerThread("HatterCallVideo camera");
                thread.start();
                final Handler handler = new Handler(thread.getLooper());
                reader = ImageReader.newInstance(size.getWidth(), size.getHeight(), ImageFormat.YUV_420_888, 3);
                reader.setOnImageAvailableListener(r -> {
                    Image image = r.acquireLatestImage();
                    if (image == null) {
                        return;
                    }
                    long now = SystemClock.elapsedRealtime();
                    if (now - lastFrame >= 1000 / MAX_FPS) {
                        lastFrame = now;
                        Image.Plane[] planes = image.getPlanes();
                        onFrame(planes[0].getBuffer(), planes[0].getRowStride(), planes[1].getBuffer(), planes[2].getBuffer(),
                            planes[1].getRowStride(), planes[1].getPixelStride(), image.getWidth() & ~1, image.getHeight() & ~1,
                            upright(sensorDegrees, facingFront, display));
                    }
                    image.close();
                }, handler);
                final ImageReader target = reader;
                manager.openCamera(id, new CameraDevice.StateCallback() {
                    @Override
                    public void onOpened(CameraDevice device) {
                        synchronized (lock) {
                            if (reader != target) {
                                device.close();
                                return;
                            }
                            camera = device;
                        }
                        capture(device, target, handler);
                    }

                    @Override
                    public void onDisconnected(CameraDevice device) {
                        device.close();
                    }

                    @Override
                    public void onError(CameraDevice device, int error) {
                        Log.e(TAG, "Camera error " + error);
                        device.close();
                    }
                }, handler);
            } catch (CameraAccessException | SecurityException | IllegalArgumentException e) {
                Log.e(TAG, "The camera didn't open: " + e.getMessage());
            }
        }
    }

    public static void stopCamera() {
        synchronized (lock) {
            if (camera != null) {
                camera.close();
                camera = null;
            }
            if (thread != null) {
                thread.quitSafely();
                try {
                    thread.join(1000);
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                }
                thread = null;
            }
            // After the thread, as closing the reader frees images the
            // thread may still be reading.
            if (reader != null) {
                reader.close();
                reader = null;
            }
        }
    }

    @SuppressWarnings("deprecation")
    private static void capture(CameraDevice device, ImageReader target, Handler handler) {
        try {
            device.createCaptureSession(Collections.singletonList(target.getSurface()),
                new CameraCaptureSession.StateCallback() {
                    @Override
                    public void onConfigured(CameraCaptureSession session) {
                        try {
                            CaptureRequest.Builder request = device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD);
                            request.addTarget(target.getSurface());
                            session.setRepeatingRequest(request.build(), null, handler);
                        } catch (CameraAccessException | IllegalStateException e) {
                            Log.e(TAG, "Capture failed: " + e.getMessage());
                        }
                    }

                    @Override
                    public void onConfigureFailed(CameraCaptureSession session) {
                        Log.e(TAG, "Capture session failed");
                    }
                }, handler);
        } catch (CameraAccessException | IllegalStateException e) {
            Log.e(TAG, "Capture session failed: " + e.getMessage());
        }
    }

    /**
     * How far to turn the camera's image clockwise for it to be upright as
     * the device is held now, as Camera2 documents for JPEG orientation.
     */
    private static int upright(int sensorDegrees, boolean front, Display display) {
        int device = 0;
        switch (display == null ? Surface.ROTATION_0 : display.getRotation()) {
            case Surface.ROTATION_90:
                device = 90;
                break;
            case Surface.ROTATION_180:
                device = 180;
                break;
            case Surface.ROTATION_270:
                device = 270;
                break;
            default:
                break;
        }
        return front ? (sensorDegrees + device) % 360 : (sensorDegrees - device + 360) % 360;
    }

    /** The YUV size nearest to the one calls send, by how many pixels it has. */
    private static Size closestSize(CameraCharacteristics characteristics) {
        StreamConfigurationMap map = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
        Size best = new Size(WANTED_WIDTH, WANTED_HEIGHT);
        if (map == null) {
            return best;
        }
        long wanted = (long) WANTED_WIDTH * WANTED_HEIGHT;
        long bestDistance = Long.MAX_VALUE;
        for (Size size : map.getOutputSizes(ImageFormat.YUV_420_888)) {
            long distance = Math.abs((long) size.getWidth() * size.getHeight() - wanted);
            if (distance < bestDistance) {
                best = size;
                bestDistance = distance;
            }
        }
        return best;
    }
}
