package me.jappie.hatter;

import android.app.BroadcastOptions;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.os.Binder;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;
import java.nio.charset.StandardCharsets;
import java.util.HashSet;
import java.util.Set;

/**
 * UnifiedPush for native code (https://unifiedpush.org/developers/spec/android/).
 * We follow its connector library. We list push apps (distributors),
 * register with one, and pass their broadcasts to native code by connection
 * token. An app declares {@link Receiver} and {@link RaiseToForeground} in
 * its manifest.
 */
public final class HatterPush {
    private static final String REGISTER = "org.unifiedpush.android.distributor.REGISTER";
    private static final String UNREGISTER = "org.unifiedpush.android.distributor.UNREGISTER";
    private static final String MESSAGE_ACK = "org.unifiedpush.android.distributor.MESSAGE_ACK";
    private static final String NEW_ENDPOINT = "org.unifiedpush.android.connector.NEW_ENDPOINT";
    private static final String REGISTRATION_FAILED = "org.unifiedpush.android.connector.REGISTRATION_FAILED";
    private static final String TEMP_UNAVAILABLE = "org.unifiedpush.android.connector.TEMP_UNAVAILABLE";
    private static final String UNREGISTERED = "org.unifiedpush.android.connector.UNREGISTERED";
    private static final String MESSAGE = "org.unifiedpush.android.connector.MESSAGE";

    /** As native code's PUSH_* kinds. */
    static final int ENDPOINT = 0;
    static final int PUSHED = 1;
    static final int UNREGISTERED_KIND = 2;
    static final int FAILED = 3;
    static final int UNAVAILABLE = 4;

    private HatterPush() {}

    /** The push app of each connection token. */
    private static SharedPreferences tokens(Context context) {
        return context.getSharedPreferences("hatter_push", Context.MODE_PRIVATE);
    }

    /** Return the push apps as UTF-8 lines of package, tab and label. */
    public static byte[] distributors(Context context) {
        PackageManager pm = context.getPackageManager();
        StringBuilder lines = new StringBuilder();
        Set<String> seen = new HashSet<>();
        for (ResolveInfo info : pm.queryBroadcastReceivers(new Intent(REGISTER), PackageManager.GET_RESOLVED_FILTER)) {
            String name = info.activityInfo.packageName;
            if ((info.activityInfo.exported || name.equals(context.getPackageName())) && seen.add(name)) {
                lines.append(name).append('\t').append(info.activityInfo.applicationInfo.loadLabel(pm)).append('\n');
            }
        }
        return lines.toString().getBytes(StandardCharsets.UTF_8);
    }

    /** From native code, which passes UTF-8. */
    public static void register(Context context, byte[] distributor, byte[] token) {
        tokens(context).edit().putString(utf8(token), utf8(distributor)).apply();
        send(context, new Intent(REGISTER)
            .setPackage(utf8(distributor))
            .putExtra("token", utf8(token))
            // Older distributors read these.
            .putExtra("features", new String[] {"org.unifiedpush.android.distributor.feature.BYTES_MESSAGE"})
            .putExtra("application", context.getPackageName()));
    }

    public static void unregister(Context context, byte[] distributor, byte[] token) {
        tokens(context).edit().remove(utf8(token)).apply();
        send(context, new Intent(UNREGISTER).setPackage(utf8(distributor)).putExtra("token", utf8(token)));
    }

    private static void send(Context context, Intent intent) {
        // Distributors learn the sender from this before Android 14.
        intent.putExtra("pi", PendingIntent.getBroadcast(
            context, 0, new Intent("org.unifiedpush.dummy_app"), PendingIntent.FLAG_IMMUTABLE));
        if (Build.VERSION.SDK_INT >= 34) {
            context.sendBroadcast(intent, null, BroadcastOptions.makeBasic().setShareIdentityEnabled(true).toBundle());
        } else {
            context.sendBroadcast(intent);
        }
    }

    private static String utf8(byte[] bytes) {
        return new String(bytes, StandardCharsets.UTF_8);
    }

    private static byte[] bytes(String text) {
        return text == null ? new byte[0] : text.getBytes(StandardCharsets.UTF_8);
    }

    /** Pass a push app's broadcast to native code. Token and text are UTF-8. */
    static native void onPush(int kind, byte[] token, byte[] text, byte[] message);

    /** Take push broadcasts. Android starts the process for them. */
    public static class Receiver extends BroadcastReceiver {
        @Override
        public void onReceive(Context context, Intent intent) {
            String token = intent.getStringExtra("token");
            String distributor = token == null ? null : tokens(context).getString(token, null);
            if (distributor == null || intent.getAction() == null) {
                return;
            }
            PowerManager.WakeLock lock = context.getSystemService(PowerManager.class)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "hatter:push");
            // Android lets a broadcast take 10 s.
            lock.acquire(10_000L);
            try {
                // Loading the library starts the app in a new process.
                System.loadLibrary("hatter");
                String id = intent.getStringExtra("id");
                switch (intent.getAction()) {
                    case NEW_ENDPOINT:
                        onPush(ENDPOINT, bytes(token), bytes(intent.getStringExtra("endpoint")), new byte[0]);
                        acknowledge(context, distributor, token, id);
                        break;
                    case MESSAGE:
                        byte[] message = intent.getByteArrayExtra("bytesMessage");
                        onPush(PUSHED, bytes(token), new byte[0], message == null ? new byte[0] : message);
                        acknowledge(context, distributor, token, id);
                        break;
                    case UNREGISTERED:
                        tokens(context).edit().remove(token).apply();
                        onPush(UNREGISTERED_KIND, bytes(token), bytes(intent.getStringExtra("newDistributor")), new byte[0]);
                        break;
                    case REGISTRATION_FAILED:
                        onPush(FAILED, bytes(token), bytes(intent.getStringExtra("reason")), new byte[0]);
                        break;
                    case TEMP_UNAVAILABLE:
                        onPush(UNAVAILABLE, bytes(token), new byte[0], new byte[0]);
                        break;
                    default:
                        break;
                }
            } finally {
                lock.release();
            }
            if (MESSAGE.equals(intent.getAction())) {
                // Push apps let us start this by binding to RaiseToForeground,
                // which not all of them do.
                HatterService.start(context);
            }
        }

        private static void acknowledge(Context context, String distributor, String token, String id) {
            if (id != null) {
                context.sendBroadcast(new Intent(MESSAGE_ACK).setPackage(distributor)
                    .putExtra("token", token).putExtra("id", id));
            }
        }
    }

    /**
     * A push app binds to this while it delivers a message, which lets the
     * app start a foreground service from the background.
     */
    public static final class RaiseToForeground extends Service {
        private final Binder binder = new Binder();

        @Override
        public IBinder onBind(Intent intent) {
            return binder;
        }
    }
}
