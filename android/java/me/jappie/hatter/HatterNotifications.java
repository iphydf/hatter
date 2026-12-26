package me.jappie.hatter;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Person;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.media.AudioAttributes;
import android.media.RingtoneManager;
import android.os.Build;
import android.service.notification.StatusBarNotification;
import java.nio.charset.StandardCharsets;
import java.util.UUID;

/**
 * Notifications shown from native code, from any thread, with the
 * Application's context. Tapping one opens the app's launcher activity
 * with the notification's key in {@link #EXTRA_KEY}. A ringing one has
 * buttons to answer, which opens the app with {@link #EXTRA_ANSWER} too,
 * and to decline, which {@link Declined} takes without opening it.
 */
public final class HatterNotifications {
    public static final String EXTRA_KEY = "me.jappie.hatter.notification";
    public static final String EXTRA_ANSWER = "me.jappie.hatter.answer";
    /**
     * The value of {@link #EXTRA_ANSWER}. Any app can start our activity, but
     * only we know this value.
     */
    private static final String SECRET = UUID.randomUUID().toString();
    static final int ANSWER = 0;
    static final int DECLINE = 1;
    static final int END = 2;

    private static volatile String ongoingKey;
    private static volatile String ongoingTitle;
    private static volatile long ongoingSince;

    private static volatile String status = "";

    /** Set the text that the notification of the background service shows. */
    static void setStatus(byte[] text) {
        status = new String(text, StandardCharsets.UTF_8);
        HatterService.update();
    }

    static String status() {
        return status;
    }

    /** Whether the app runs in the background, kept for when the phone starts. */
    public static void runInBackground(Context context, boolean on) {
        context.getSharedPreferences("hatter", Context.MODE_PRIVATE).edit()
            .putBoolean("background", on).apply();
    }

    /** For the boot receiver, which runs without Haskell. */
    static boolean runsInBackground(Context context) {
        return context.getSharedPreferences("hatter", Context.MODE_PRIVATE).getBoolean("background", true);
    }

    static void stopBackground() {
        HatterService.stop();
    }

    /** Whether the activity shows over the lock screen and turns the screen on. */
    static void overLockScreen(boolean on) {
        HatterActivity.setOverLockScreen(on);
    }

    /** Whether the screen stays on while the activity shows. */
    static void keepScreenOn(boolean on) {
        HatterActivity.setKeepScreenOn(on);
    }

    /**
     * Whether a call may ring over the lock screen, which the user may
     * forbid from Android 14 on.
     */
    public static boolean fullScreenAllowed(Context context) {
        if (Build.VERSION.SDK_INT < 34) {
            return true;
        }
        return context.getSystemService(NotificationManager.class).canUseFullScreenIntent();
    }

    /** Where the user lets calls ring over the lock screen. */
    public static void allowFullScreen(Context context) {
        if (Build.VERSION.SDK_INT < 34) {
            return;
        }
        Intent intent = new Intent(android.provider.Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT,
            android.net.Uri.parse("package:" + context.getPackageName()));
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        context.startActivity(intent);
    }

    /** Whether the user lets the app show notifications. */
    public static boolean allowed(Context context) {
        return context.getSystemService(NotificationManager.class).areNotificationsEnabled();
    }

    /** Open the setting that lets the app show notifications. */
    public static void allow(Context context) {
        Intent intent = new Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS);
        intent.putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, context.getPackageName());
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        context.startActivity(intent);
    }

    /** From native code, which passes UTF-8: an empty title is no call. */
    static void setOngoing(byte[] key, byte[] title, long since) {
        ongoingKey = utf8(key);
        ongoingTitle = title.length == 0 ? null : utf8(title);
        ongoingSince = since;
        HatterService.update();
    }

    /**
     * The notification of the call going on, with its time and a hang-up
     * button, for the foreground service to show, or null without one.
     */
    static Notification ongoingCall(Context context, String channel, int icon, PendingIntent open) {
        String title = ongoingTitle;
        if (title == null) {
            return null;
        }
        Intent ending = new Intent(context, HungUp.class).putExtra(EXTRA_KEY, ongoingKey);
        PendingIntent hangUp = PendingIntent.getBroadcast(context, 0, ending,
            PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Notification.Builder builder = new Notification.Builder(context, channel)
            .setSmallIcon(icon)
            .setContentTitle(title)
            .setContentIntent(open)
            .setOngoing(true)
            .setUsesChronometer(true)
            .setWhen(ongoingSince)
            .setCategory(Notification.CATEGORY_CALL);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setStyle(Notification.CallStyle.forOngoingCall(
                new Person.Builder().setName(title).build(), hangUp));
        } else {
            builder.addAction(new Notification.Action.Builder(null, "Hang up", hangUp).build());
        }
        return builder.build();
    }

    /** Hangs up the call going on from its notification. */
    public static final class HungUp extends android.content.BroadcastReceiver {
        @Override
        public void onReceive(Context context, Intent intent) {
            String key = intent.getStringExtra(EXTRA_KEY);
            if (key != null) {
                pressed(key, END);
            }
        }
    }

    private HatterNotifications() {}

    /** From native code, which passes UTF-8. */
    public static void show(Context context, byte[] key, byte[] channel, byte[] icon,
                            byte[] title, byte[] text, int kind, boolean alert) {
        show(context, utf8(key), utf8(channel), utf8(icon), utf8(title), utf8(text), kind, alert);
    }

    public static void cancel(Context context, byte[] key) {
        cancel(context, utf8(key));
    }

    private static String utf8(byte[] bytes) {
        return new String(bytes, StandardCharsets.UTF_8);
    }

    /** To native code, which takes the key in UTF-8. */
    static native void onCallButton(byte[] key, int button);

    /** Check if an intent comes from the answer button. */
    static boolean answers(Intent intent) {
        return SECRET.equals(intent.getStringExtra(EXTRA_ANSWER));
    }

    static void pressed(String key, int button) {
        // This may run in a new process that hasn't loaded the library yet.
        System.loadLibrary("hatter");
        onCallButton(key.getBytes(StandardCharsets.UTF_8), button);
    }

    /** As native code's NOTIFICATION_* kinds. */
    static final int MESSAGE = 0;
    static final int RINGING_CALL = 1;
    static final int MISSED_CALL = 2;

    /** Whether a notification still shows. The user may have dismissed it. */
    private static boolean shows(NotificationManager manager, String key) {
        for (StatusBarNotification shown : manager.getActiveNotifications()) {
            if (key.equals(shown.getTag())) {
                return true;
            }
        }
        return false;
    }

    /** A ringing one is a call, whose channel plays the ringtone until it is cancelled or tapped. */
    public static void show(Context context, String key, String channel, String icon,
                            String title, String text, int kind, boolean alert) {
        boolean ringing = kind == RINGING_CALL;
        NotificationManager manager = context.getSystemService(NotificationManager.class);
        if (!alert && !shows(manager, key)) {
            return;
        }
        NotificationChannel made = new NotificationChannel(channel, channel, NotificationManager.IMPORTANCE_HIGH);
        if (ringing) {
            made.setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
                new AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build());
        }
        manager.createNotificationChannel(made);
        Intent open = context.getPackageManager().getLaunchIntentForPackage(context.getPackageName());
        // We put the key into the action because Android ignores extras when it
        // compares intents.
        open.setAction("open " + key).putExtra(EXTRA_KEY, key);
        PendingIntent tap = PendingIntent.getActivity(context, 0, open,
            PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        String latest = text.substring(text.lastIndexOf('\n') + 1);
        Notification.Builder builder = new Notification.Builder(context, channel)
            .setSmallIcon(context.getResources().getIdentifier(icon, "drawable", context.getPackageName()))
            .setContentTitle(title)
            .setContentText(latest)
            .setStyle(new Notification.BigTextStyle().bigText(text))
            .setCategory(ringing ? Notification.CATEGORY_CALL
                : kind == MISSED_CALL ? Notification.CATEGORY_MISSED_CALL : Notification.CATEGORY_MESSAGE)
            // Grouped by channel, so Android doesn't bundle them with the app's others.
            .setGroup(channel)
            .setContentIntent(tap)
            .setOnlyAlertOnce(!alert)
            .setAutoCancel(true);
        if (ringing) {
            ringing(context, builder, key, open, title, tap);
        }
        Notification notification = builder.build();
        if (ringing) {
            notification.flags |= Notification.FLAG_INSISTENT;
        }
        manager.notify(key, 0, notification);
    }

    /** A call's buttons, and its screen over another app's or a dark one's. */
    private static void ringing(Context context, Notification.Builder builder, String key, Intent open,
                                String title, PendingIntent tap) {
        Intent answering = new Intent(open).setAction("answer " + key).putExtra(EXTRA_ANSWER, SECRET);
        PendingIntent answer = PendingIntent.getActivity(context, 0, answering,
            PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Intent declining = new Intent("decline " + key, null, context, Declined.class).putExtra(EXTRA_KEY, key);
        PendingIntent decline = PendingIntent.getBroadcast(context, 0, declining,
            PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        builder.setFullScreenIntent(tap, true).setOngoing(true);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setStyle(Notification.CallStyle.forIncomingCall(
                new Person.Builder().setName(title).build(), decline, answer));
        } else {
            builder.addAction(new Notification.Action.Builder(null, "Decline", decline).build())
                .addAction(new Notification.Action.Builder(null, "Answer", answer).build());
        }
    }

    /** Declines a call from its notification. */
    public static final class Declined extends android.content.BroadcastReceiver {
        @Override
        public void onReceive(Context context, Intent intent) {
            String key = intent.getStringExtra(EXTRA_KEY);
            if (key != null) {
                cancel(context, key);
                pressed(key, DECLINE);
            }
        }
    }

    public static void cancel(Context context, String key) {
        context.getSystemService(NotificationManager.class).cancel(key, 0);
    }
}
