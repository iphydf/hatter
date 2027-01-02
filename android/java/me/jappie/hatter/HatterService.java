package me.jappie.hatter;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.util.Log;

/**
 * Keeps the app running in the background and keeps microphone and camera
 * access during calls. The notification shows the current call or the status of
 * the app. The app declares the service in its manifest. We use these attributes:
 * <ul>
 * <li>{@code label}: the name of the notification channel.
 * <li>{@code icon}: the icon of the notification.
 * <li>{@code description}: the text, until the app calls setServiceStatus.
 * <li>the meta-data {@code channel}: the ID of the notification channel. Users lose
 *     their settings for the channel if this changes.
 * <li>the meta-data {@code callIcon}: the icon during calls.
 * </ul>
 */
public final class HatterService extends Service {
    static {
        // Load the native library so the app starts even if Android restarts
        // the service without the activity.
        System.loadLibrary("hatter");
    }

    private static final String TAG = "HatterService";
    private static final int NOTIFICATION = 1;
    /** The types that we only use during calls. */
    private static final int CALL_TYPES =
        ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE | ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA;

    /** The running service, or null. */
    private static volatile HatterService running;
    /** True while call audio is running. */
    private static volatile boolean calling;

    /** The entry in the manifest. */
    private ServiceInfo info;

    /** Get the entry in the manifest. Returns null if the app doesn't use the service. */
    static ServiceInfo find(Context context) {
        try {
            return context.getPackageManager().getServiceInfo(
                new ComponentName(context, HatterService.class), PackageManager.GET_META_DATA);
        } catch (PackageManager.NameNotFoundException e) {
            return null;
        }
    }

    /** Start the service if the app uses it. Android may forbid this in the background. */
    static void start(Context context) {
        if (find(context) == null) {
            return;
        }
        try {
            context.startForegroundService(new Intent(context, HatterService.class));
        } catch (IllegalStateException e) {
            Log.w(TAG, "Not started: " + e.getMessage());
        }
    }

    /** Start the service with the phone and after updates, unless the app turned this off. */
    public static final class Boot extends BroadcastReceiver {
        @Override
        public void onReceive(Context context, Intent intent) {
            String action = intent.getAction();
            if ((Intent.ACTION_BOOT_COMPLETED.equals(action) || Intent.ACTION_MY_PACKAGE_REPLACED.equals(action))
                    && HatterNotifications.runsInBackground(context)) {
                start(context);
            }
        }
    }

    /** Tell the service that call audio starts or stops. */
    static void setCalling(boolean on) {
        calling = on;
        update();
    }

    /** Update the notification and the types if the service is running. */
    static void update() {
        HatterService service = running;
        if (service != null) {
            service.show();
        }
    }

    /** Stop the service and end the process. The app starts again with the next launch. */
    static void stop() {
        HatterService service = running;
        if (service != null) {
            new Handler(Looper.getMainLooper()).post(() -> {
                service.stopForeground(STOP_FOREGROUND_REMOVE);
                service.stopSelf();
                System.exit(0);
            });
        }
    }

    @Override
    public void onCreate() {
        super.onCreate();
        info = find(this);
        running = this;
    }

    @Override
    public void onDestroy() {
        running = null;
        super.onDestroy();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        show();
        return START_STICKY;
    }

    private void show() {
        Bundle more = info.metaData == null ? new Bundle() : info.metaData;
        String channel = more.getString("channel", "background");
        getSystemService(NotificationManager.class).createNotificationChannel(new NotificationChannel(
            channel, info.loadLabel(getPackageManager()), NotificationManager.IMPORTANCE_LOW));
        PendingIntent open = PendingIntent.getActivity(
            this, 0, getPackageManager().getLaunchIntentForPackage(getPackageName()), PendingIntent.FLAG_IMMUTABLE);
        // Show the ongoing call notification if there is one, otherwise a
        // running status. Android requires a foreground service for call
        // notifications.
        Notification call = HatterNotifications.ongoingCall(
            this, channel, more.getInt("callIcon", info.getIconResource()), open);
        String status = HatterNotifications.status();
        Notification notification = call != null ? call : new Notification.Builder(this, channel)
            .setSmallIcon(info.getIconResource())
            .setContentTitle(getApplicationInfo().loadLabel(getPackageManager()))
            .setContentText(status.isEmpty() && info.descriptionRes != 0 ? getText(info.descriptionRes) : status)
            .setContentIntent(open)
            .setOngoing(true)
            // Use a separate group so Android doesn't bundle this with chat messages.
            .setGroup(channel)
            .build();
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION, notification);
            return;
        }
        int types = info.getForegroundServiceType();
        // Android only lets us use the camera if the user granted permission.
        int callTypes = checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
            ? CALL_TYPES : ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE;
        try {
            startForeground(NOTIFICATION, notification, types & ~CALL_TYPES | (calling ? types & callTypes : 0));
        } catch (SecurityException e) {
            // No microphone permission, so we can't keep call audio running.
            startForeground(NOTIFICATION, notification, types & ~CALL_TYPES);
        }
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}
