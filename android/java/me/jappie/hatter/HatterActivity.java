package me.jappie.hatter;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.DialogInterface;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCallback;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.le.BluetoothLeScanner;
import android.bluetooth.le.ScanCallback;
import android.bluetooth.le.ScanFilter;
import android.bluetooth.le.ScanRecord;
import android.bluetooth.le.ScanResult;
import android.bluetooth.le.ScanSettings;
import android.os.ParcelUuid;
import android.util.SparseArray;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.hardware.camera2.CameraAccessException;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.graphics.ImageFormat;
import android.media.Image;
import android.media.ImageReader;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.Manifest;
import android.os.Bundle;
import android.content.res.Configuration;
import androidx.activity.EdgeToEdge;
import androidx.activity.OnBackPressedCallback;
import androidx.appcompat.app.AppCompatActivity;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.widget.NestedScrollView;
import com.google.android.material.bottomsheet.BottomSheetBehavior;
import com.google.android.material.bottomsheet.BottomSheetDialog;
import com.google.android.material.color.DynamicColors;
import com.google.android.material.dialog.MaterialAlertDialogBuilder;
import com.google.android.material.snackbar.Snackbar;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.util.function.Consumer;
import android.view.Choreographer;

import static java.nio.charset.StandardCharsets.UTF_8;

/**
 * Base Activity that wires up all hatter JNI boilerplate.
 * Consumer apps extend this class instead of copy-pasting the native
 * declarations, lifecycle forwarding, permission handling, etc.
 *
 * JNI native method resolution uses the declaring class for symbol names,
 * so these native methods always resolve to
 * Java_me_jappie_hatter_HatterActivity_* regardless of
 * which subclass the runtime object is.
 */
public class HatterActivity extends AppCompatActivity {

    static {
        System.loadLibrary("hatter");
    }

    private native void renderUI();
    private native void onLifecycleCreate();
    private native void onLifecycleStart();
    private native void onLifecycleResume();
    private native void onLifecyclePause();
    private native void onLifecycleStop();
    private native void onLifecycleDestroy();
    private native void onLifecycleLowMemory();
    private native boolean onBackPressedNative();
    private native void onNotificationOpenedNative(byte[] key);
    private native void onPermissionResult(int requestCode, int statusCode);
    private native void onSecureStorageResult(int requestId, int statusCode, String value);
    private native void onBleScanResult(String deviceName, String deviceAddress, int rssi,
                                         byte[] advertisement);
    private native void onBleConnectionEvent(int event);
    private native void onBleCharacteristicDiscovered(String serviceUuid,
                                                      String characteristicUuid,
                                                      int properties);
    private native void onBleGattResult(int operation, int status, byte[] data, int mtu);
    private native void onBleNotification(String serviceUuid, String characteristicUuid,
                                          byte[] data);
    private native void onDialogResult(int requestId, int actionCode);
    private native void onLocationResult(double lat, double lon, double alt, double acc);
    private native void onAuthSessionResult(int requestId, int statusCode,
                                             String redirectUrl, String errorMsg);
    private native void onCameraResult(int requestId, int statusCode,
                                       byte[] imageData, int width, int height);
    private native void onVideoFrame(int requestId, byte[] frameData, int width, int height);
    private native void onAudioChunk(int requestId, byte[] audioData);
    private native void onBottomSheetResult(int requestId, int actionCode);
    private native void onHttpResult(int requestId, int resultCode, int httpStatus,
                                      String headers, byte[] body);
    private native void onNetworkStatusChange(int connected, int transport);
    private native void onAnimationFrame(double timestampMs);
    private native void onPlatformSignInResult(int requestId, int statusCode,
                                                String identityToken, String userId,
                                                String email, String fullName,
                                                int provider);

    private static final String SECURE_PREFS_NAME = "hatter_secure_storage";

    private BluetoothLeScanner bleScanner;
    private ScanCallback bleScanCallback;
    private BluetoothGatt bleGatt;
    /**
     * Client Characteristic Configuration descriptor: writing to it
     * turns notifications on/off on the peripheral side.
     */
    private static final java.util.UUID BLE_CCCD_UUID =
        java.util.UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    /**
     * Which notification operation a pending CCCD descriptor write
     * belongs to: 3 = subscribe, 4 = unsubscribe (BLE_GATT_OP_* codes).
     * onDescriptorWrite reports the completion under this code.
     */
    private int bleNotificationOpInFlight = 3;
    /**
     * Devices seen during the current scan, keyed by address.  Connecting
     * through the scanned BluetoothDevice preserves the address type
     * (public vs random): adapter.getRemoteDevice(address) assumes a
     * public address and fails to connect to peripherals advertising
     * with a random static address.
     */
    private final java.util.HashMap<String, BluetoothDevice> bleScannedDevices =
        new java.util.HashMap<>();

    // Static, so a recreated activity stops the updates the one before started.
    private static LocationManager locationManager;
    private static LocationListener locationListener;

    private ConnectivityManager connectivityManager;
    private ConnectivityManager.NetworkCallback networkCallback;

    private int pendingAuthRequestId = -1;
    private boolean authRedirectReceived = false;

    private CameraDevice cameraDevice;
    private CameraCaptureSession cameraCaptureSession;
    private ImageReader imageReader;
    private ImageReader videoFrameReader;
    private android.media.AudioRecord audioRecord;
    private Thread audioRecordThread;
    private volatile boolean audioRecording;
    private int videoRequestId;

    private Choreographer.FrameCallback animationFrameCallback;
    private boolean animationLoopRunning;

    /**
     * Map a permission code (from PermissionBridge.h) to the Android
     * permissions it asks for, any of which grants it.
     * Must match the PERMISSION_* constants in the C header.
     */
    private String[] permissionsOf(int permissionCode) {
        switch (permissionCode) {
            // Together, so the user may allow approximate location instead.
            case 0: return new String[] {
                Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION};
            case 1: return new String[] {Manifest.permission.BLUETOOTH_SCAN};
            case 2: return new String[] {Manifest.permission.CAMERA};
            case 3: return new String[] {Manifest.permission.RECORD_AUDIO};
            case 4: return new String[] {Manifest.permission.READ_CONTACTS};
            case 5: return new String[] {Manifest.permission.READ_EXTERNAL_STORAGE};
            default: return null;
        }
    }

    private boolean anyGranted(String[] permissions) {
        for (String permission : permissions) {
            if (checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) {
                return true;
            }
        }
        return false;
    }

    /**
     * Request a runtime permission. Called from native code via JNI.
     * permissionCode: one of PERMISSION_* constants from PermissionBridge.h.
     * requestId: opaque ID passed back in the result callback.
     */
    public void requestPermission(int permissionCode, int requestId) {
        String[] permissions = permissionsOf(permissionCode);
        if (permissions == null) {
            onPermissionResult(requestId, 1); // PERMISSION_DENIED
            return;
        }
        if (anyGranted(permissions)) {
            onPermissionResult(requestId, 0); // PERMISSION_GRANTED
            return;
        }
        requestPermissions(permissions, requestId);
    }

    /**
     * Check whether a permission is currently granted. Called from native code via JNI.
     * Returns 0 (PERMISSION_GRANTED) or 1 (PERMISSION_DENIED).
     */
    public int checkPermission(int permissionCode) {
        String[] permissions = permissionsOf(permissionCode);
        return permissions != null && anyGranted(permissions) ? 0 : 1;
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == NOTIFICATIONS_REQUEST) {
            // If the service posted a notification before getting permission,
            // it stays hidden until we post it again.
            if (grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                HatterService.start(this);
            }
            return;
        }
        int statusCode = 1;
        for (int result : grantResults) {
            if (result == PackageManager.PERMISSION_GRANTED) {
                statusCode = 0;
            }
        }
        onPermissionResult(requestCode, statusCode);
    }

    /**
     * Write a key-value pair to secure storage. Called from native code via JNI.
     * Uses SharedPreferences with MODE_PRIVATE.
     */
    public void secureStorageWrite(int requestId, String key, String value) {
        try {
            SharedPreferences prefs = getSharedPreferences(SECURE_PREFS_NAME, Context.MODE_PRIVATE);
            prefs.edit().putString(key, value).apply();
            onSecureStorageResult(requestId, 0 /* SUCCESS */, null);
        } catch (Exception e) {
            onSecureStorageResult(requestId, 2 /* ERROR */, null);
        }
    }

    /**
     * Read a value from secure storage by key. Called from native code via JNI.
     * Returns SUCCESS with value if found, NOT_FOUND if absent.
     */
    public void secureStorageRead(int requestId, String key) {
        try {
            SharedPreferences prefs = getSharedPreferences(SECURE_PREFS_NAME, Context.MODE_PRIVATE);
            String value = prefs.getString(key, null);
            if (value != null) {
                onSecureStorageResult(requestId, 0 /* SUCCESS */, value);
            } else {
                onSecureStorageResult(requestId, 1 /* NOT_FOUND */, null);
            }
        } catch (Exception e) {
            onSecureStorageResult(requestId, 2 /* ERROR */, null);
        }
    }

    /**
     * Delete a key from secure storage. Called from native code via JNI.
     */
    public void secureStorageDelete(int requestId, String key) {
        try {
            SharedPreferences prefs = getSharedPreferences(SECURE_PREFS_NAME, Context.MODE_PRIVATE);
            prefs.edit().remove(key).apply();
            onSecureStorageResult(requestId, 0 /* SUCCESS */, null);
        } catch (Exception e) {
            onSecureStorageResult(requestId, 2 /* ERROR */, null);
        }
    }

    /**
     * Check the BLE adapter status. Called from native code via JNI.
     * Returns BLE_ADAPTER_ON (1), BLE_ADAPTER_OFF (0),
     * BLE_ADAPTER_UNAUTHORIZED (2), or BLE_ADAPTER_UNSUPPORTED (3).
     */
    public int checkBleAdapter() {
        try {
            if (!getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_BLUETOOTH_LE)) {
                return 3; // BLE_ADAPTER_UNSUPPORTED
            }
            BluetoothManager manager = (BluetoothManager) getSystemService(Context.BLUETOOTH_SERVICE);
            if (manager == null) {
                return 3; // BLE_ADAPTER_UNSUPPORTED
            }
            BluetoothAdapter adapter = manager.getAdapter();
            if (adapter == null) {
                return 3; // BLE_ADAPTER_UNSUPPORTED
            }
            if (!adapter.isEnabled()) {
                return 0; // BLE_ADAPTER_OFF
            }
            return 1; // BLE_ADAPTER_ON
        } catch (Exception e) {
            android.util.Log.e("BleBridge", "checkBleAdapter failed: " + e.getMessage());
            return 3; // BLE_ADAPTER_UNSUPPORTED
        }
    }

    /**
     * Start a BLE scan. Called from native code via JNI.
     * Scan results are delivered via onBleScanResult JNI callback.
     * filters: a line for each filter (see BleBridge.h), or null for an
     * unfiltered scan.
     */
    public void startBleScan(String filters) {
        try {
            BluetoothManager manager = (BluetoothManager) getSystemService(Context.BLUETOOTH_SERVICE);
            if (manager == null) return;
            BluetoothAdapter adapter = manager.getAdapter();
            if (adapter == null || !adapter.isEnabled()) return;

            bleScanner = adapter.getBluetoothLeScanner();
            if (bleScanner == null) return;

            bleScanCallback = new ScanCallback() {
                @Override
                public void onScanResult(int callbackType, ScanResult result) {
                    // Read the advertised name from the scan record rather than
                    // BluetoothDevice.getName(). getName() calls getRemoteName(),
                    // which requires the BLUETOOTH_CONNECT runtime permission on
                    // API 31+ and crashes a scan-only app with SecurityException.
                    // The advertised name is carried in the scan packet itself and
                    // needs only BLUETOOTH_SCAN; it is null when the device does
                    // not advertise a name, which the Haskell side maps to "".
                    ScanRecord record = result.getScanRecord();
                    String name = record != null ? record.getDeviceName() : null;
                    String address = result.getDevice().getAddress();
                    int rssi = result.getRssi();
                    // The raw AD structures (advertisement + scan response as
                    // received); Haskell parses service data and manufacturer
                    // data out of them, see Hatter.BleAdvertisement.
                    byte[] advertisement = record != null ? record.getBytes() : null;
                    bleScannedDevices.put(address, result.getDevice());
                    onBleScanResult(name, address, rssi, advertisement);
                }
            };

            if (filters != null) {
                java.util.List<ScanFilter> wanted = new java.util.ArrayList<>();
                for (String line : filters.split("\n")) {
                    wanted.add(bleScanFilter(line.split(" ", -1)));
                }
                ScanSettings settings = new ScanSettings.Builder().build();
                bleScanner.startScan(wanted, settings, bleScanCallback);
            } else {
                bleScanner.startScan(bleScanCallback);
            }
        } catch (Exception e) {
            android.util.Log.e("BleBridge", "startBleScan failed: " + e.getMessage());
        }
    }

    /** Create a filter from the words of its line in startBleScan. */
    private static ScanFilter bleScanFilter(String[] words) {
        ScanFilter.Builder filter = new ScanFilter.Builder();
        if (words[0].equals("service")) {
            return filter.setServiceUuid(ParcelUuid.fromString(words[1])).build();
        }
        byte[] start = new byte[words[2].length() / 2];
        for (int i = 0; i < start.length; i++) {
            start[i] = (byte) Integer.parseInt(words[2].substring(2 * i, 2 * i + 2), 16);
        }
        return words[0].equals("service-data")
            ? filter.setServiceData(ParcelUuid.fromString(words[1]), start).build()
            : filter.setManufacturerData(Integer.parseInt(words[1]), start).build();
    }

    /**
     * Stop a running BLE scan. Called from native code via JNI.
     */
    public void stopBleScan() {
        try {
            if (bleScanner != null && bleScanCallback != null) {
                bleScanner.stopScan(bleScanCallback);
                bleScanCallback = null;
            }
        } catch (Exception e) {
            android.util.Log.e("BleBridge", "stopBleScan failed: " + e.getMessage());
        }
    }

    /**
     * Connect to a BLE device by address. Called from native code via JNI.
     * Connection state changes are delivered via the onBleConnectionEvent
     * JNI callback: 0 = established, 1 = closed, 2 = failed.
     * Only one GATT connection is held at a time; connecting again closes
     * the previous client first.
     */
    public void connectBleDevice(String address) {
        try {
            if (bleGatt != null) {
                bleGatt.close();
                bleGatt = null;
            }
            BluetoothManager manager = (BluetoothManager) getSystemService(Context.BLUETOOTH_SERVICE);
            BluetoothAdapter adapter = manager != null ? manager.getAdapter() : null;
            if (adapter == null || !adapter.isEnabled()) {
                android.util.Log.e("BleBridge", "connectBleDevice: adapter unavailable");
                onBleConnectionEvent(2 /* FAILED */);
                return;
            }
            BluetoothDevice device = bleScannedDevices.get(address);
            if (device == null) {
                device = adapter.getRemoteDevice(address);
            }
            BluetoothGattCallback gattCallback = new BluetoothGattCallback() {
                @Override
                public void onConnectionStateChange(BluetoothGatt gatt, int status, int newState) {
                    android.util.Log.i("BleBridge",
                        "onConnectionStateChange status=" + status + " newState=" + newState);
                    final int event;
                    if (newState == BluetoothProfile.STATE_CONNECTED) {
                        event = 0; // ESTABLISHED
                    } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                        // A disconnect with an error status on a connection
                        // that was never established is a failed connect.
                        event = status == BluetoothGatt.GATT_SUCCESS ? 1 /* CLOSED */ : 2 /* FAILED */;
                        gatt.close();
                        if (bleGatt == gatt) {
                            bleGatt = null;
                        }
                    } else {
                        return; // ignore intermediate CONNECTING/DISCONNECTING
                    }
                    // GATT callbacks arrive on a binder thread; the JNI env
                    // cached by the native bridge is only valid on the UI
                    // thread, so hop over before calling into Haskell.
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            onBleConnectionEvent(event);
                        }
                    });
                }

                @Override
                public void onServicesDiscovered(BluetoothGatt gatt, final int status) {
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            if (status == BluetoothGatt.GATT_SUCCESS) {
                                for (BluetoothGattService service : gatt.getServices()) {
                                    for (BluetoothGattCharacteristic characteristic
                                             : service.getCharacteristics()) {
                                        onBleCharacteristicDiscovered(
                                            service.getUuid().toString(),
                                            characteristic.getUuid().toString(),
                                            blePropertyBits(characteristic.getProperties()));
                                    }
                                }
                            }
                            onBleGattResult(0 /* DISCOVER */, status, null, 0);
                        }
                    });
                }

                @Override
                public void onCharacteristicRead(BluetoothGatt gatt,
                                                 BluetoothGattCharacteristic characteristic,
                                                 final int status) {
                    final byte[] value = characteristic.getValue();
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            onBleGattResult(1 /* READ */, status,
                                status == BluetoothGatt.GATT_SUCCESS ? value : null, 0);
                        }
                    });
                }

                @Override
                public void onCharacteristicWrite(BluetoothGatt gatt,
                                                  BluetoothGattCharacteristic characteristic,
                                                  final int status) {
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            onBleGattResult(2 /* WRITE */, status, null, 0);
                        }
                    });
                }

                @Override
                public void onDescriptorWrite(BluetoothGatt gatt,
                                              BluetoothGattDescriptor descriptor,
                                              final int status) {
                    // The only descriptor this class writes is the CCCD, so a
                    // descriptor write completing is a subscribe/unsubscribe
                    // completing.
                    final int operation = bleNotificationOpInFlight;
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            onBleGattResult(operation, status, null, 0);
                        }
                    });
                }

                @Override
                public void onMtuChanged(BluetoothGatt gatt, final int mtu, final int status) {
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            onBleGattResult(5 /* MTU */, status, null, mtu);
                        }
                    });
                }

                @Override
                public void onCharacteristicChanged(BluetoothGatt gatt,
                                                    BluetoothGattCharacteristic characteristic) {
                    final String serviceUuid = characteristic.getService().getUuid().toString();
                    final String characteristicUuid = characteristic.getUuid().toString();
                    final byte[] value = characteristic.getValue();
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            onBleNotification(serviceUuid, characteristicUuid, value);
                        }
                    });
                }
            };
            bleGatt = device.connectGatt(this, false, gattCallback, BluetoothDevice.TRANSPORT_LE);
            if (bleGatt == null) {
                android.util.Log.e("BleBridge", "connectBleDevice: connectGatt returned null");
                onBleConnectionEvent(2 /* FAILED */);
            }
        } catch (Exception e) {
            android.util.Log.e("BleBridge", "connectBleDevice failed: " + e.getMessage());
            onBleConnectionEvent(2 /* FAILED */);
        }
    }

    /**
     * Disconnect the active BLE connection. Called from native code via JNI.
     * The CLOSED event is delivered asynchronously through the GATT callback
     * registered by connectBleDevice.
     */
    public void disconnectBleDevice() {
        try {
            if (bleGatt != null) {
                bleGatt.disconnect();
            }
        } catch (Exception e) {
            android.util.Log.e("BleBridge", "disconnectBleDevice failed: " + e.getMessage());
        }
    }

    /**
     * Map Android characteristic property flags to the BLE_CHAR_PROP_*
     * bits shared with the C bridge and Hatter.Ble.
     */
    private static int blePropertyBits(int androidProperties) {
        int bits = 0;
        if ((androidProperties & BluetoothGattCharacteristic.PROPERTY_READ) != 0) {
            bits |= 1;
        }
        if ((androidProperties & BluetoothGattCharacteristic.PROPERTY_WRITE) != 0) {
            bits |= 2;
        }
        if ((androidProperties & BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0) {
            bits |= 4;
        }
        if ((androidProperties & BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0) {
            bits |= 8;
        }
        return bits;
    }

    /**
     * Report a GATT operation as failed before it reached the stack
     * (no connection, characteristic not found).  Uses Android's
     * generic GATT_FAILURE code (0x101) so the Haskell side sees a
     * nonzero status.
     */
    private void bleGattFailEarly(int operation, String reason) {
        android.util.Log.e("BleBridge", "GATT operation " + operation + " failed: " + reason);
        onBleGattResult(operation, 0x101 /* GATT_FAILURE */, null, 0);
    }

    /**
     * Look up a characteristic on the connected device.  Returns null
     * (after reporting failure) when there is no connection or the
     * service/characteristic does not exist.
     */
    private BluetoothGattCharacteristic bleFindCharacteristic(
            int operation, String serviceUuid, String characteristicUuid) {
        if (bleGatt == null) {
            bleGattFailEarly(operation, "not connected");
            return null;
        }
        BluetoothGattService service =
            bleGatt.getService(java.util.UUID.fromString(serviceUuid));
        if (service == null) {
            bleGattFailEarly(operation, "service not found: " + serviceUuid);
            return null;
        }
        BluetoothGattCharacteristic characteristic =
            service.getCharacteristic(java.util.UUID.fromString(characteristicUuid));
        if (characteristic == null) {
            bleGattFailEarly(operation, "characteristic not found: " + characteristicUuid);
            return null;
        }
        return characteristic;
    }

    /**
     * Discover services and characteristics on the connected device.
     * Called from native code via JNI.  Each characteristic is reported
     * via onBleCharacteristicDiscovered; completion via onBleGattResult.
     */
    public void discoverBleServices() {
        try {
            if (bleGatt == null) {
                bleGattFailEarly(0 /* DISCOVER */, "not connected");
                return;
            }
            if (!bleGatt.discoverServices()) {
                bleGattFailEarly(0 /* DISCOVER */, "discoverServices rejected");
            }
        } catch (Exception e) {
            android.util.Log.e("BleBridge", "discoverBleServices failed: " + e.getMessage());
            bleGattFailEarly(0 /* DISCOVER */, String.valueOf(e.getMessage()));
        }
    }

    /**
     * Read a characteristic's value. Called from native code via JNI.
     */
    public void readBleCharacteristic(String serviceUuid, String characteristicUuid) {
        try {
            BluetoothGattCharacteristic characteristic =
                bleFindCharacteristic(1 /* READ */, serviceUuid, characteristicUuid);
            if (characteristic == null) {
                return;
            }
            if (!bleGatt.readCharacteristic(characteristic)) {
                bleGattFailEarly(1 /* READ */, "readCharacteristic rejected");
            }
        } catch (Exception e) {
            android.util.Log.e("BleBridge", "readBleCharacteristic failed: " + e.getMessage());
            bleGattFailEarly(1 /* READ */, String.valueOf(e.getMessage()));
        }
    }

    /**
     * Write a characteristic's value. Called from native code via JNI.
     * writeMode: 0 = without response, 1 = with response (BLE_WRITE_*).
     */
    public void writeBleCharacteristic(String serviceUuid, String characteristicUuid,
                                       byte[] data, int writeMode) {
        try {
            BluetoothGattCharacteristic characteristic =
                bleFindCharacteristic(2 /* WRITE */, serviceUuid, characteristicUuid);
            if (characteristic == null) {
                return;
            }
            characteristic.setWriteType(writeMode == 1
                ? BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                : BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE);
            characteristic.setValue(data);
            if (!bleGatt.writeCharacteristic(characteristic)) {
                bleGattFailEarly(2 /* WRITE */, "writeCharacteristic rejected");
            }
            // Completion (both write modes) arrives via onCharacteristicWrite.
        } catch (Exception e) {
            android.util.Log.e("BleBridge", "writeBleCharacteristic failed: " + e.getMessage());
            bleGattFailEarly(2 /* WRITE */, String.valueOf(e.getMessage()));
        }
    }

    /**
     * Enable or disable notifications for a characteristic. Called from
     * native code via JNI.  enable: 1 = subscribe, 0 = unsubscribe.
     * Completion arrives via onDescriptorWrite after the CCCD write.
     */
    public void setBleCharacteristicNotification(String serviceUuid,
                                                 String characteristicUuid,
                                                 int enable) {
        final int operation = enable != 0 ? 3 /* SUBSCRIBE */ : 4 /* UNSUBSCRIBE */;
        try {
            BluetoothGattCharacteristic characteristic =
                bleFindCharacteristic(operation, serviceUuid, characteristicUuid);
            if (characteristic == null) {
                return;
            }
            if (!bleGatt.setCharacteristicNotification(characteristic, enable != 0)) {
                bleGattFailEarly(operation, "setCharacteristicNotification rejected");
                return;
            }
            BluetoothGattDescriptor cccd = characteristic.getDescriptor(BLE_CCCD_UUID);
            if (cccd == null) {
                bleGattFailEarly(operation, "CCCD descriptor missing");
                return;
            }
            bleNotificationOpInFlight = operation;
            cccd.setValue(enable != 0
                ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                : BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE);
            if (!bleGatt.writeDescriptor(cccd)) {
                bleGattFailEarly(operation, "writeDescriptor rejected");
            }
        } catch (Exception e) {
            android.util.Log.e("BleBridge",
                "setBleCharacteristicNotification failed: " + e.getMessage());
            bleGattFailEarly(operation, String.valueOf(e.getMessage()));
        }
    }

    /**
     * Request a larger ATT MTU. Called from native code via JNI.
     * The granted value arrives via onMtuChanged.
     */
    public void requestBleMtu(int mtu) {
        try {
            if (bleGatt == null) {
                bleGattFailEarly(5 /* MTU */, "not connected");
                return;
            }
            if (!bleGatt.requestMtu(mtu)) {
                bleGattFailEarly(5 /* MTU */, "requestMtu rejected");
            }
        } catch (Exception e) {
            android.util.Log.e("BleBridge", "requestBleMtu failed: " + e.getMessage());
            bleGattFailEarly(5 /* MTU */, String.valueOf(e.getMessage()));
        }
    }

    /**
     * Show a modal dialog with up to 3 buttons. Called from native code via JNI.
     * requestId: opaque ID passed back in the result callback.
     * title: dialog title.
     * message: dialog message.
     * btn1: label for button 1 (always present).
     * btn2: label for button 2, or null to omit.
     * btn3: label for button 3, or null to omit.
     */
    public void showDialog(final int requestId, String title, String message,
                           String btn1, String btn2, String btn3) {
        final boolean[] buttonPressed = {false};
        asking = activity -> activity.showDialog(requestId, title, message, btn1, btn2, btn3);

        MaterialAlertDialogBuilder builder = new MaterialAlertDialogBuilder(this);
        builder.setTitle(title);
        builder.setMessage(message);

        builder.setPositiveButton(btn1, new DialogInterface.OnClickListener() {
            @Override
            public void onClick(DialogInterface dialog, int which) {
                buttonPressed[0] = true;
                asking = null;
                onDialogResult(requestId, 0); // DIALOG_BUTTON_1
            }
        });

        if (btn2 != null) {
            builder.setNegativeButton(btn2, new DialogInterface.OnClickListener() {
                @Override
                public void onClick(DialogInterface dialog, int which) {
                    buttonPressed[0] = true;
                    asking = null;
                    onDialogResult(requestId, 1); // DIALOG_BUTTON_2
                }
            });
        }

        if (btn3 != null) {
            builder.setNeutralButton(btn3, new DialogInterface.OnClickListener() {
                @Override
                public void onClick(DialogInterface dialog, int which) {
                    buttonPressed[0] = true;
                    asking = null;
                    onDialogResult(requestId, 2); // DIALOG_BUTTON_3
                }
            });
        }

        builder.setOnDismissListener(new DialogInterface.OnDismissListener() {
            @Override
            public void onDismiss(DialogInterface dialog) {
                if (!buttonPressed[0]) {
                    asking = null;
                    onDialogResult(requestId, 3); // DIALOG_DISMISSED
                }
            }
        });

        builder.show();
    }

    /**
     * Show a bottom sheet / action menu. Called from native code via JNI.
     * requestId: opaque ID passed back in the result callback.
     * title: bottom sheet title.
     * items: newline-separated item labels.
     */
    public void showBottomSheet(final int requestId, String title, String items) {
        final boolean[] itemSelected = {false};
        asking = activity -> activity.showBottomSheet(requestId, title, items);
        String[] itemLabels = items.split("\n");

        final BottomSheetDialog sheet = new BottomSheetDialog(this);
        LinearLayout list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        list.setPadding(0, 0, 0, HatterTheme.dp(this, 16));
        list.addView(sheetRow(title, com.google.android.material.R.attr.textAppearanceTitleMedium));
        for (int i = 0; i < itemLabels.length; i++) {
            final int which = i;
            TextView row = sheetRow(itemLabels[i], com.google.android.material.R.attr.textAppearanceBodyLarge);
            row.setBackgroundResource(HatterTheme.resolve(this, android.R.attr.selectableItemBackground));
            row.setOnClickListener(v -> {
                itemSelected[0] = true;
                asking = null;
                sheet.dismiss();
                onBottomSheetResult(requestId, which);
            });
            list.addView(row);
        }
        // Make the sheet scrollable and open it fully. In landscape, Material
        // only shows the title at first.
        NestedScrollView scroll = new NestedScrollView(this);
        scroll.addView(list);
        sheet.setContentView(scroll);
        // The sheet is behind the bar at the bottom. Use dark buttons if it's light.
        WindowCompat.getInsetsController(sheet.getWindow(), scroll)
            .setAppearanceLightNavigationBars(!HatterTheme.isNight());
        sheet.getBehavior().setState(BottomSheetBehavior.STATE_EXPANDED);
        sheet.setOnDismissListener(new DialogInterface.OnDismissListener() {
            @Override
            public void onDismiss(DialogInterface dialog) {
                if (!itemSelected[0]) {
                    asking = null;
                    onBottomSheetResult(requestId, -1); // BOTTOM_SHEET_DISMISSED
                }
            }
        });
        sheet.show();
    }

    /** A line of a bottom sheet, as tall as a list item. */
    private TextView sheetRow(String text, int appearance) {
        TextView row = new TextView(this);
        row.setText(text);
        row.setTextAppearance(HatterTheme.resolve(this, appearance));
        row.setMinHeight(HatterTheme.dp(this, 56));
        row.setGravity(android.view.Gravity.CENTER_VERTICAL);
        row.setPadding(HatterTheme.dp(this, 24), 0, HatterTheme.dp(this, 24), 0);
        return row;
    }

    /** Say something short, under the app's content. */
    static void tell(Activity activity, CharSequence text) {
        Snackbar.make(activity.findViewById(android.R.id.content), text, Snackbar.LENGTH_SHORT).show();
    }

    /**
     * Perform an HTTP request on a background thread. Called from native code via JNI.
     * requestId: opaque ID passed back in the result callback.
     * method: 0=GET, 1=POST, 2=PUT, 3=DELETE.
     * url: request URL.
     * headers: newline-delimited "Key: Value\n" headers, or null.
     * body: request body bytes, or null.
     */
    public void httpRequest(final int requestId, final int method,
                            final String url, final String headers,
                            final byte[] body) {
        /* In autotest mode, return stub 200 success without making a real request.
         * CI emulators may not have network access to arbitrary hosts.
         * Pass --ez autotest true via am start to enable. */
        if (getIntent().getBooleanExtra("autotest", false)) {
            android.util.Log.i("HttpBridge", "http_request: autotest mode -- returning stub success");
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    onHttpResult(requestId, 0 /* SUCCESS */, 200,
                                 "Content-Type: text/plain\n", new byte[0]);
                }
            });
            return;
        }

        new Thread(new Runnable() {
            @Override
            public void run() {
                try {
                    java.net.URL urlObj = new java.net.URL(url);
                    java.net.HttpURLConnection conn =
                        (java.net.HttpURLConnection) urlObj.openConnection();

                    String[] methodNames = {"GET", "POST", "PUT", "DELETE"};
                    String methodName = (method >= 0 && method < methodNames.length)
                        ? methodNames[method] : "GET";
                    conn.setRequestMethod(methodName);
                    conn.setConnectTimeout(30000);
                    conn.setReadTimeout(30000);

                    /* Set request headers */
                    if (headers != null) {
                        for (String line : headers.split("\n")) {
                            int colonIdx = line.indexOf(": ");
                            if (colonIdx > 0) {
                                String key = line.substring(0, colonIdx);
                                String value = line.substring(colonIdx + 2);
                                conn.setRequestProperty(key, value);
                            }
                        }
                    }

                    /* Write request body for POST/PUT */
                    if (body != null && body.length > 0
                        && (method == 1 || method == 2)) {
                        conn.setDoOutput(true);
                        conn.getOutputStream().write(body);
                        conn.getOutputStream().close();
                    }

                    final int httpStatus = conn.getResponseCode();

                    /* Read response headers */
                    StringBuilder respHeaders = new StringBuilder();
                    for (int i = 0; ; i++) {
                        String headerName = conn.getHeaderFieldKey(i);
                        String headerValue = conn.getHeaderField(i);
                        if (headerValue == null) break;
                        if (headerName != null) {
                            respHeaders.append(headerName)
                                       .append(": ")
                                       .append(headerValue)
                                       .append("\n");
                        }
                    }

                    /* Read response body */
                    java.io.InputStream inputStream;
                    try {
                        inputStream = conn.getInputStream();
                    } catch (java.io.IOException e) {
                        inputStream = conn.getErrorStream();
                    }
                    byte[] respBody = new byte[0];
                    if (inputStream != null) {
                        java.io.ByteArrayOutputStream baos =
                            new java.io.ByteArrayOutputStream();
                        byte[] buf = new byte[4096];
                        int bytesRead;
                        while ((bytesRead = inputStream.read(buf)) != -1) {
                            baos.write(buf, 0, bytesRead);
                        }
                        respBody = baos.toByteArray();
                        inputStream.close();
                    }

                    conn.disconnect();

                    final String finalHeaders = respHeaders.toString();
                    final byte[] finalBody = respBody;
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            onHttpResult(requestId, 0 /* SUCCESS */,
                                         httpStatus, finalHeaders, finalBody);
                        }
                    });
                } catch (java.net.SocketTimeoutException e) {
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            onHttpResult(requestId, 2 /* TIMEOUT */,
                                         0, null, null);
                        }
                    });
                } catch (final Exception e) {
                    final String errorMsg = e.getMessage();
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            onHttpResult(requestId, 1 /* NETWORK_ERROR */,
                                         0, errorMsg, null);
                        }
                    });
                }
            }
        }).start();
    }

    /**
     * Start or stop location updates on the UI thread, for the activity alive
     * then. Called from native code via JNI, from any thread.
     */
    static void locationUpdates(boolean on) {
        new Handler(Looper.getMainLooper()).post(() -> {
            HatterActivity activity = created.get();
            if (!on) {
                stopLocationUpdates();
            } else if (activity != null && !activity.isDestroyed()) {
                activity.startLocationUpdates();
            }
        });
    }

    /**
     * Start receiving GPS location updates, on the UI thread.
     * Uses LocationManager (AOSP built-in) with the network and GPS providers.
     * Updates are delivered via onLocationResult JNI callback.
     */
    private void startLocationUpdates() {
        try {
            locationManager = (LocationManager) getSystemService(Context.LOCATION_SERVICE);
            if (locationManager == null) {
                android.util.Log.e("LocationBridge", "LocationManager unavailable");
                return;
            }

            locationListener = new LocationListener() {
                @Override
                public void onLocationChanged(Location location) {
                    onLocationResult(
                        location.getLatitude(),
                        location.getLongitude(),
                        location.getAltitude(),
                        location.getAccuracy()
                    );
                }

                @Override
                public void onProviderEnabled(String provider) {}

                @Override
                public void onProviderDisabled(String provider) {}

                @Override
                public void onStatusChanged(String provider, int status, Bundle extras) {}
            };

            // The network gives a fix indoors and sooner, GPS a finer one.
            for (String provider : new String[] {LocationManager.NETWORK_PROVIDER, LocationManager.GPS_PROVIDER}) {
                if (locationManager.isProviderEnabled(provider)) {
                    locationManager.requestLocationUpdates(provider, 1000, 0, locationListener);
                }
            }
        } catch (SecurityException e) {
            android.util.Log.e("LocationBridge",
                "startLocationUpdates: permission denied: " + e.getMessage());
        } catch (Exception e) {
            android.util.Log.e("LocationBridge",
                "startLocationUpdates failed: " + e.getMessage());
        }
    }

    /** Stop receiving GPS location updates, on the UI thread. */
    private static void stopLocationUpdates() {
        try {
            if (locationManager != null && locationListener != null) {
                locationManager.removeUpdates(locationListener);
                locationListener = null;
            }
        } catch (Exception e) {
            android.util.Log.e("LocationBridge",
                "stopLocationUpdates failed: " + e.getMessage());
        }
    }

    /**
     * Start monitoring network connectivity. Called from native code via JNI.
     * Uses ConnectivityManager.registerDefaultNetworkCallback (API 26+).
     * Updates are delivered via onNetworkStatusChange JNI callback.
     */
    public void startNetworkMonitoring() {
        try {
            connectivityManager = (ConnectivityManager) getSystemService(Context.CONNECTIVITY_SERVICE);
            if (connectivityManager == null) {
                android.util.Log.e("NetworkStatusBridge", "ConnectivityManager unavailable");
                return;
            }

            networkCallback = new ConnectivityManager.NetworkCallback() {
                @Override
                public void onCapabilitiesChanged(Network network, NetworkCapabilities capabilities) {
                    int transport;
                    if (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                        transport = 1; /* NETWORK_TRANSPORT_WIFI */
                    } else if (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                        transport = 2; /* NETWORK_TRANSPORT_CELLULAR */
                    } else if (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) {
                        transport = 3; /* NETWORK_TRANSPORT_ETHERNET */
                    } else {
                        transport = 4; /* NETWORK_TRANSPORT_OTHER */
                    }
                    final int t = transport;
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            onNetworkStatusChange(1, t);
                        }
                    });
                }

                @Override
                public void onLost(Network network) {
                    runOnUiThread(new Runnable() {
                        @Override
                        public void run() {
                            onNetworkStatusChange(0, 0); /* disconnected, NETWORK_TRANSPORT_NONE */
                        }
                    });
                }
            };

            connectivityManager.registerDefaultNetworkCallback(networkCallback);
        } catch (Exception e) {
            android.util.Log.e("NetworkStatusBridge",
                "startNetworkMonitoring failed: " + e.getMessage());
        }
    }

    /**
     * Stop monitoring network connectivity. Called from native code via JNI.
     */
    public void stopNetworkMonitoring() {
        try {
            if (connectivityManager != null && networkCallback != null) {
                connectivityManager.unregisterNetworkCallback(networkCallback);
                networkCallback = null;
            }
        } catch (Exception e) {
            android.util.Log.e("NetworkStatusBridge",
                "stopNetworkMonitoring failed: " + e.getMessage());
        }
    }

    /**
     * Start an auth session by opening the system browser. Called from native code via JNI.
     * requestId: opaque ID passed back in the result callback.
     * authUrl: URL to open in the system browser.
     * callbackScheme: URL scheme for the redirect (e.g. "hatter").
     */
    public void startAuthSession(int requestId, String authUrl, String callbackScheme) {
        pendingAuthRequestId = requestId;
        authRedirectReceived = false;
        Intent intent = new Intent(Intent.ACTION_VIEW, Uri.parse(authUrl));
        startActivity(intent);
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        notificationOpened(intent);
        if (intent.getData() != null && pendingAuthRequestId >= 0) {
            authRedirectReceived = true;
            onAuthSessionResult(pendingAuthRequestId, 0,
                                 intent.getData().toString(), null);
            pendingAuthRequestId = -1;
        }
    }

    /**
     * Start a platform sign-in flow. Called from native code via JNI.
     * requestId: opaque ID passed back in the result callback.
     * provider: 0 = Apple (not available on Android), 1 = Google.
     */
    public void startPlatformSignIn(int requestId, int provider) {
        /* Apple Sign-In is not available on Android */
        if (provider == 0) {
            onPlatformSignInResult(requestId, 2 /* ERROR */,
                                    null, null, null,
                                    "Apple Sign-In not available on Android", 0);
            return;
        }

        /* In autotest mode, return stub Google credentials */
        if (getIntent().hasExtra("autotest")) {
            onPlatformSignInResult(requestId, 0 /* SUCCESS */,
                                    "ANDROID_AUTOTEST_GOOGLE_TOKEN",
                                    "google-autotest-001",
                                    "autotest@gmail.com",
                                    "Autotest User", 1);
            return;
        }

        /* Production Google sign-in via AccountManager */
        android.accounts.AccountManager accountManager =
            android.accounts.AccountManager.get(this);
        android.accounts.Account[] accounts =
            accountManager.getAccountsByType("com.google");
        if (accounts.length == 0) {
            onPlatformSignInResult(requestId, 2 /* ERROR */,
                                    null, null, null,
                                    "No Google accounts found", 1);
            return;
        }

        android.accounts.Account account = accounts[0];
        accountManager.getAuthToken(account, "oauth2:email profile openid",
            null, this, new android.accounts.AccountManagerCallback<Bundle>() {
                @Override
                public void run(android.accounts.AccountManagerFuture<Bundle> future) {
                    try {
                        Bundle result = future.getResult();
                        String token = result.getString(android.accounts.AccountManager.KEY_AUTHTOKEN);
                        String accountName = account.name;
                        onPlatformSignInResult(requestId, 0 /* SUCCESS */,
                                                token, accountName,
                                                accountName, null, 1);
                    } catch (Exception e) {
                        onPlatformSignInResult(requestId, 2 /* ERROR */,
                                                null, null, null,
                                                e.getMessage(), 1);
                    }
                }
            }, new Handler());
    }

    /**
     * Start a camera session using Camera2 API. Called from native code via JNI.
     * facing: 0 = back camera, 1 = front camera.
     */
    public void startCameraSession(int facing) {
        try {
            CameraManager cameraManager = (CameraManager) getSystemService(Context.CAMERA_SERVICE);
            if (cameraManager == null) {
                android.util.Log.e("CameraBridge", "CameraManager unavailable");
                return;
            }

            int lensFacing = (facing == 1)
                ? CameraCharacteristics.LENS_FACING_FRONT
                : CameraCharacteristics.LENS_FACING_BACK;

            String targetCameraId = null;
            for (String cameraId : cameraManager.getCameraIdList()) {
                CameraCharacteristics characteristics = cameraManager.getCameraCharacteristics(cameraId);
                Integer cameraLensFacing = characteristics.get(CameraCharacteristics.LENS_FACING);
                if (cameraLensFacing != null && cameraLensFacing == lensFacing) {
                    targetCameraId = cameraId;
                    break;
                }
            }

            if (targetCameraId == null) {
                android.util.Log.e("CameraBridge", "No camera found for facing=" + facing);
                return;
            }

            /* Set up an ImageReader for photo capture */
            imageReader = ImageReader.newInstance(1920, 1080, ImageFormat.JPEG, 2);

            cameraManager.openCamera(targetCameraId, new CameraDevice.StateCallback() {
                @Override
                public void onOpened(CameraDevice camera) {
                    cameraDevice = camera;
                    android.util.Log.i("CameraBridge", "Camera opened: " + camera.getId());
                }

                @Override
                public void onDisconnected(CameraDevice camera) {
                    camera.close();
                    cameraDevice = null;
                    android.util.Log.w("CameraBridge", "Camera disconnected");
                }

                @Override
                public void onError(CameraDevice camera, int error) {
                    camera.close();
                    cameraDevice = null;
                    android.util.Log.e("CameraBridge", "Camera error: " + error);
                }
            }, null);
        } catch (CameraAccessException e) {
            android.util.Log.e("CameraBridge",
                "startCameraSession: camera access error: " + e.getMessage());
        } catch (SecurityException e) {
            android.util.Log.e("CameraBridge",
                "startCameraSession: permission denied: " + e.getMessage());
        } catch (Exception e) {
            android.util.Log.e("CameraBridge",
                "startCameraSession failed: " + e.getMessage());
        }
    }

    /**
     * Stop the active camera session. Called from native code via JNI.
     */
    public void stopCameraSession() {
        try {
            if (cameraCaptureSession != null) {
                cameraCaptureSession.close();
                cameraCaptureSession = null;
            }
            if (cameraDevice != null) {
                cameraDevice.close();
                cameraDevice = null;
            }
            if (imageReader != null) {
                imageReader.close();
                imageReader = null;
            }
        } catch (Exception e) {
            android.util.Log.e("CameraBridge",
                "stopCameraSession failed: " + e.getMessage());
        }
    }

    /**
     * Capture a photo. Called from native code via JNI.
     * requestId: opaque ID passed back in the result callback.
     */
    public void capturePhoto(final int requestId) {
        try {
            if (cameraDevice == null) {
                android.util.Log.e("CameraBridge", "capturePhoto: no camera device");
                onCameraResult(requestId, 4 /* CAMERA_ERROR */, null, 0, 0);
                return;
            }

            final ImageReader reader = ImageReader.newInstance(1920, 1080, ImageFormat.JPEG, 1);
            reader.setOnImageAvailableListener(new ImageReader.OnImageAvailableListener() {
                @Override
                public void onImageAvailable(ImageReader r) {
                    Image image = r.acquireLatestImage();
                    if (image != null) {
                        int imgWidth = image.getWidth();
                        int imgHeight = image.getHeight();
                        java.nio.ByteBuffer buffer = image.getPlanes()[0].getBuffer();
                        byte[] bytes = new byte[buffer.remaining()];
                        buffer.get(bytes);
                        image.close();

                        onCameraResult(requestId, 0 /* CAMERA_SUCCESS */,
                            bytes, imgWidth, imgHeight);
                    }
                    reader.close();
                }
            }, null);

            final CaptureRequest.Builder captureBuilder =
                cameraDevice.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE);
            captureBuilder.addTarget(reader.getSurface());

            cameraDevice.createCaptureSession(
                java.util.Arrays.asList(reader.getSurface()),
                new CameraCaptureSession.StateCallback() {
                    @Override
                    public void onConfigured(CameraCaptureSession session) {
                        try {
                            session.capture(captureBuilder.build(),
                                new CameraCaptureSession.CaptureCallback() {}, null);
                        } catch (CameraAccessException e) {
                            android.util.Log.e("CameraBridge",
                                "capturePhoto: capture failed: " + e.getMessage());
                            onCameraResult(requestId, 4 /* CAMERA_ERROR */,
                                null, 0, 0);
                        }
                    }

                    @Override
                    public void onConfigureFailed(CameraCaptureSession session) {
                        android.util.Log.e("CameraBridge",
                            "capturePhoto: session config failed");
                        onCameraResult(requestId, 4 /* CAMERA_ERROR */,
                            null, 0, 0);
                    }
                }, null);
        } catch (CameraAccessException e) {
            android.util.Log.e("CameraBridge",
                "capturePhoto: camera access error: " + e.getMessage());
            onCameraResult(requestId, 4 /* CAMERA_ERROR */, null, 0, 0);
        } catch (Exception e) {
            android.util.Log.e("CameraBridge",
                "capturePhoto failed: " + e.getMessage());
            onCameraResult(requestId, 4 /* CAMERA_ERROR */, null, 0, 0);
        }
    }

    /**
     * Start recording video with per-frame and per-audio-chunk push
     * callbacks. Called from native code via JNI.
     * requestId: opaque ID passed back in callbacks.
     *
     * Uses ImageReader for JPEG video frames and AudioRecord for PCM
     * audio chunks, pushing each to Haskell via onVideoFrame/onAudioChunk.
     */
    public void startVideoCapture(final int requestId) {
        try {
            if (cameraDevice == null) {
                android.util.Log.e("CameraBridge", "startVideoCapture: no camera device");
                onCameraResult(requestId, 4 /* CAMERA_ERROR */, null, 0, 0);
                return;
            }

            videoRequestId = requestId;

            /* ImageReader for JPEG video frames */
            videoFrameReader = ImageReader.newInstance(1920, 1080, ImageFormat.JPEG, 2);
            videoFrameReader.setOnImageAvailableListener(new ImageReader.OnImageAvailableListener() {
                @Override
                public void onImageAvailable(ImageReader r) {
                    Image image = r.acquireLatestImage();
                    if (image != null) {
                        int imgWidth = image.getWidth();
                        int imgHeight = image.getHeight();
                        java.nio.ByteBuffer buffer = image.getPlanes()[0].getBuffer();
                        byte[] bytes = new byte[buffer.remaining()];
                        buffer.get(bytes);
                        image.close();
                        onVideoFrame(requestId, bytes, imgWidth, imgHeight);
                    }
                }
            }, null);

            final CaptureRequest.Builder recordBuilder =
                cameraDevice.createCaptureRequest(CameraDevice.TEMPLATE_RECORD);
            recordBuilder.addTarget(videoFrameReader.getSurface());

            cameraDevice.createCaptureSession(
                java.util.Arrays.asList(videoFrameReader.getSurface()),
                new CameraCaptureSession.StateCallback() {
                    @Override
                    public void onConfigured(CameraCaptureSession session) {
                        cameraCaptureSession = session;
                        try {
                            session.setRepeatingRequest(recordBuilder.build(), null, null);
                            android.util.Log.i("CameraBridge", "Video frame capture started");
                        } catch (CameraAccessException e) {
                            android.util.Log.e("CameraBridge",
                                "startVideoCapture: repeating request failed: " + e.getMessage());
                            onCameraResult(requestId, 4 /* CAMERA_ERROR */,
                                null, 0, 0);
                        }
                    }

                    @Override
                    public void onConfigureFailed(CameraCaptureSession session) {
                        android.util.Log.e("CameraBridge",
                            "startVideoCapture: session config failed");
                        onCameraResult(requestId, 4 /* CAMERA_ERROR */,
                            null, 0, 0);
                    }
                }, null);

            /* AudioRecord for PCM audio chunks */
            try {
                int sampleRate = 44100;
                int channelConfig = android.media.AudioFormat.CHANNEL_IN_MONO;
                int audioFormat = android.media.AudioFormat.ENCODING_PCM_16BIT;
                int bufferSize = android.media.AudioRecord.getMinBufferSize(
                    sampleRate, channelConfig, audioFormat);
                audioRecord = new android.media.AudioRecord(
                    android.media.MediaRecorder.AudioSource.MIC,
                    sampleRate, channelConfig, audioFormat, bufferSize);
                audioRecording = true;
                audioRecord.startRecording();
                audioRecordThread = new Thread(new Runnable() {
                    @Override
                    public void run() {
                        byte[] buffer = new byte[4096];
                        while (audioRecording) {
                            int read = audioRecord.read(buffer, 0, buffer.length);
                            if (read > 0) {
                                byte[] chunk = new byte[read];
                                System.arraycopy(buffer, 0, chunk, 0, read);
                                onAudioChunk(requestId, chunk);
                            }
                        }
                    }
                });
                audioRecordThread.start();
            } catch (Exception e) {
                android.util.Log.w("CameraBridge",
                    "AudioRecord setup failed (audio callbacks disabled): " + e.getMessage());
            }
        } catch (Exception e) {
            android.util.Log.e("CameraBridge",
                "startVideoCapture failed: " + e.getMessage());
            onCameraResult(requestId, 4 /* CAMERA_ERROR */, null, 0, 0);
        }
    }

    /**
     * Stop recording video. Called from native code via JNI.
     * Stops frame/audio capture and fires the completion callback.
     */
    public void stopVideoCapture() {
        try {
            /* Stop audio recording */
            audioRecording = false;
            if (audioRecordThread != null) {
                try { audioRecordThread.join(1000); } catch (InterruptedException ignored) {}
                audioRecordThread = null;
            }
            if (audioRecord != null) {
                audioRecord.stop();
                audioRecord.release();
                audioRecord = null;
            }

            /* Stop video frame capture */
            if (cameraCaptureSession != null) {
                cameraCaptureSession.close();
                cameraCaptureSession = null;
            }
            if (videoFrameReader != null) {
                videoFrameReader.close();
                videoFrameReader = null;
            }

            onCameraResult(videoRequestId, 0 /* CAMERA_SUCCESS */,
                null, 0, 0);
        } catch (Exception e) {
            android.util.Log.e("CameraBridge",
                "stopVideoCapture failed: " + e.getMessage());
            onCameraResult(videoRequestId, 4 /* CAMERA_ERROR */,
                null, 0, 0);
        }
    }

    /** Whether to show over the lock screen and turn the screen on, as for a call. */
    private static volatile boolean overLockScreen;
    private static java.lang.ref.WeakReference<HatterActivity> created =
        new java.lang.ref.WeakReference<>(null);

    /** The views from Haskell. The keys are the IDs of the nodes. */
    final SparseArray<HatterNode> nodes = new SparseArray<>();
    final HatterFiles files = new HatterFiles(this);

    /** Get the last created activity. Returns null if there is none. */
    static HatterActivity current() {
        return created.get();
    }

    /** From any thread. */
    static void setOverLockScreen(boolean on) {
        overLockScreen = on;
        HatterActivity activity = created.get();
        if (activity != null) {
            activity.runOnUiThread(activity::applyOverLockScreen);
        }
    }

    private void applyOverLockScreen() {
        boolean on = overLockScreen;
        if (android.os.Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(on);
            setTurnScreenOn(on);
        } else {
            int flags = android.view.WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED
                | android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON;
            if (on) {
                getWindow().addFlags(flags);
            } else {
                getWindow().clearFlags(flags);
            }
        }
    }

    /** Whether the screen stays on while we show, as during a call. */
    private static volatile boolean keepScreenOn;

    /** From any thread. */
    static void setKeepScreenOn(boolean on) {
        keepScreenOn = on;
        HatterActivity activity = created.get();
        if (activity != null) {
            activity.runOnUiThread(activity::applyKeepScreenOn);
        }
    }

    private void applyKeepScreenOn() {
        if (keepScreenOn) {
            getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        } else {
            getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        }
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        // The system's colours, from Android 12 on.
        DynamicColors.applyToActivityIfAvailable(this);
        super.onCreate(savedInstanceState);
        created = new java.lang.ref.WeakReference<>(this);
        avoidBars();
        handleBack();
        if (savedInstanceState != null && savedInstanceState.getBundle(PENDING_FILES) != null) {
            files.pending = savedInstanceState.getBundle(PENDING_FILES);
        }
        applyOverLockScreen();
        applyKeepScreenOn();
        onLifecycleCreate();
        // Render UI from Haskell instead of XML layout
        renderUI();
        @SuppressWarnings("unchecked")
        Consumer<HatterActivity> open = (Consumer<HatterActivity>) getLastCustomNonConfigurationInstance();
        if (open != null) {
            open.accept(this);
        }
        // Not again when Android brings back the activity or its task.
        if (savedInstanceState == null
                && (getIntent().getFlags() & Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0) {
            notificationOpened(getIntent());
        }
        startInBackground();
    }

    // Must be above the request codes of native code, which count up from 0.
    private static final int NOTIFICATIONS_REQUEST = 0x7f00;

    /** Start the background service if the app uses it. Ask the user first if we can show its notification. */
    private void startInBackground() {
        if (HatterService.find(this) != null && android.os.Build.VERSION.SDK_INT >= 33
                && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[] {Manifest.permission.POST_NOTIFICATIONS}, NOTIFICATIONS_REQUEST);
        }
        HatterService.start(this);
    }

    /**
     * The dialog or sheet showing, shown again by an activity recreated for
     * a configuration change: Android drops it without an answer.
     */
    private Consumer<HatterActivity> asking;

    @Override
    @SuppressWarnings("deprecation")
    public Object onRetainCustomNonConfigurationInstance() {
        return asking;
    }

    private static final String PENDING_FILES = "hatter.files";

    @Override
    protected void onSaveInstanceState(Bundle state) {
        super.onSaveInstanceState(state);
        state.putBundle(PENDING_FILES, files.pending);
    }

    /** Tell the app which of its notifications opened it, if one did. */
    private void notificationOpened(Intent intent) {
        String key = intent.getStringExtra(HatterNotifications.EXTRA_KEY);
        if (key != null) {
            // Only once, not again when the activity is recreated.
            intent.removeExtra(HatterNotifications.EXTRA_KEY);
            if (HatterNotifications.answers(intent)) {
                HatterNotifications.cancel(this, key);
                HatterNotifications.pressed(key, HatterNotifications.ANSWER);
            } else {
                onNotificationOpenedNative(key.getBytes(UTF_8));
            }
        }
    }

    /** Put text on the clipboard, and say so. Called from native code, with UTF-8. */
    static void copyText(byte[] utf8) {
        String text = new String(utf8, UTF_8);
        HatterActivity activity = current();
        if (activity == null) {
            return;
        }
        ClipboardManager clipboard = activity.getSystemService(ClipboardManager.class);
        clipboard.setPrimaryClip(ClipData.newPlainText(text, text));
        // Android 13 on says so itself.
        if (android.os.Build.VERSION.SDK_INT < 33) {
            activity.runOnUiThread(() -> tell(activity, "Copied"));
        }
    }

    /**
     * Keep our views clear of the bars and the keyboard. Since Android 15, windows always reach under them. We do the
     * same on older versions.
     */
    private void avoidBars() {
        EdgeToEdge.enable(this);
        // Android opens the keyboard when we return to a focused field. We leave it closed.
        getWindow().setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
            | android.view.WindowManager.LayoutParams.SOFT_INPUT_STATE_UNCHANGED);
        ViewCompat.setOnApplyWindowInsetsListener(findViewById(android.R.id.content), (content, insets) -> {
            Insets covered = insets.getInsets(WindowInsetsCompat.Type.systemBars()
                | WindowInsetsCompat.Type.displayCutout() | WindowInsetsCompat.Type.ime());
            content.setPadding(covered.left, covered.top, covered.right, covered.bottom);
            return WindowInsetsCompat.CONSUMED;
        });
        HatterEdges.fill(findViewById(android.R.id.content), getWindow());
    }

    private void handleBack() {
        getOnBackPressedDispatcher().addCallback(this, new OnBackPressedCallback(true) {
            @Override
            public void handleOnBackPressed() {
                // The app goes back a screen itself, or leaves it to the platform.
                if (!onBackPressedNative()) {
                    setEnabled(false);
                    getOnBackPressedDispatcher().onBackPressed();
                    setEnabled(true);
                }
            }
        });
    }

    @Override
    protected void onStart() {
        super.onStart();
        onLifecycleStart();
    }

    @Override
    protected void onResume() {
        super.onResume();
        onLifecycleResume();

        // Auth session cancellation detection: if we return to the activity
        // without receiving a redirect, the user cancelled the browser.
        if (pendingAuthRequestId >= 0 && !authRedirectReceived) {
            final int requestId = pendingAuthRequestId;
            new Handler().postDelayed(new Runnable() {
                @Override
                public void run() {
                    if (pendingAuthRequestId == requestId && !authRedirectReceived) {
                        onAuthSessionResult(requestId, 1 /* CANCELLED */, null, null);
                        pendingAuthRequestId = -1;
                    }
                }
            }, 500);
        }
    }

    @Override
    protected void onPause() {
        super.onPause();
        ifCurrent(this::onLifecyclePause);
    }

    @Override
    protected void onStop() {
        super.onStop();
        ifCurrent(this::onLifecycleStop);
    }

    @Override
    protected void onDestroy() {
        // A recreated activity runs its own animation loop.
        stopAnimationLoop();
        super.onDestroy();
        ifCurrent(this::onLifecycleDestroy);
    }

    /** Tell the app about an event, unless there is a new activity. The old one may only stop after the new one starts. */
    private void ifCurrent(Runnable tell) {
        if (current() == this) {
            tell.run();
        }
    }

    @Override
    public void onLowMemory() {
        super.onLowMemory();
        onLifecycleLowMemory();
    }

    /** Free the cached pictures when memory is low or the app is no longer visible. */
    @Override
    public void onTrimMemory(int level) {
        super.onTrimMemory(level);
        HatterPictures.trim();
    }

    /**
     * Start the Choreographer-based animation frame loop. Called from native code via JNI.
     * Posts a FrameCallback that calls onAnimationFrame with the timestamp in milliseconds,
     * then re-posts itself for the next vsync.
     */
    public void startAnimationLoop() {
        if (animationLoopRunning) return;
        animationLoopRunning = true;

        animationFrameCallback = new Choreographer.FrameCallback() {
            @Override
            public void doFrame(long frameTimeNanos) {
                if (!animationLoopRunning) return;
                double timestampMs = frameTimeNanos / 1_000_000.0;
                onAnimationFrame(timestampMs);
                if (animationLoopRunning) {
                    Choreographer.getInstance().postFrameCallback(this);
                }
            }
        };

        Choreographer.getInstance().postFrameCallback(animationFrameCallback);
    }

    /**
     * Stop the Choreographer-based animation frame loop. Called from native code via JNI.
     */
    public void stopAnimationLoop() {
        animationLoopRunning = false;
        if (animationFrameCallback != null) {
            Choreographer.getInstance().removeFrameCallback(animationFrameCallback);
            animationFrameCallback = null;
        }
    }

    // A render posted and not started yet, which also answers requests
    // that come meanwhile.
    private static final java.util.concurrent.atomic.AtomicBoolean redrawPosted =
        new java.util.concurrent.atomic.AtomicBoolean();

    /**
     * Request a UI re-render from any thread. Posts renderUI() to the
     * main/UI thread so that JNI env and UI operations are safe, for the
     * activity alive when it runs: one recreated meanwhile is the one shown.
     * Once however often it's asked before the render starts.
     * Called from native code via JNI (redraw_bridge_android.c).
     */
    public static void requestRedraw() {
        if (!redrawPosted.compareAndSet(false, true)) {
            return;
        }
        new Handler(Looper.getMainLooper()).post(() -> {
            redrawPosted.set(false);
            HatterActivity activity = created.get();
            if (activity != null && !activity.isDestroyed()) {
                activity.renderUI();
            }
        });
    }
}
