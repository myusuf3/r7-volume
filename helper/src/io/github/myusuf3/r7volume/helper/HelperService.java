package io.github.myusuf3.r7volume.helper;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.media.AudioManager;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.net.wifi.WifiManager;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;
import android.util.Log;
import java.io.IOException;

/** Keeps the volume server running and announced on the local network. */
public final class HelperService extends Service {
    private static final String TAG = "R7Volume";
    private static final int PORT = 47107;
    private static final int STREAM = AudioManager.STREAM_MUSIC;

    enum Status { STARTING, RUNNING, PORT_TAKEN }

    private static Status status = Status.STARTING;

    private final Handler main = new Handler(Looper.getMainLooper());
    private VolumeServer server;
    private NsdManager nsd;
    private NsdManager.RegistrationListener announcement;
    private ConnectivityManager.NetworkCallback networks;
    private WifiManager.WifiLock wifiLock;
    private PowerManager.WakeLock wakeLock;

    /** Main thread only, like everything that changes it. */
    static Status status() {
        return status;
    }

    static void start(Context context) {
        context.startForegroundService(new Intent(context, HelperService.class));
    }

    /** Returns this device's pairing code, creating it on first use. Clearing the app's storage makes a new one. */
    static synchronized String pairingCode(Context context) {
        SharedPreferences saved = context.getSharedPreferences("pairing", MODE_PRIVATE);
        String code = saved.getString("code", null);
        if (code == null) {
            code = PairingCode.generate();
            saved.edit().putString("code", code).commit();
        }
        return code;
    }

    @Override
    public void onCreate() {
        NotificationChannel channel = new NotificationChannel("run", "Running", NotificationManager.IMPORTANCE_MIN);
        getSystemService(NotificationManager.class).createNotificationChannel(channel);
        startForeground(1, new Notification.Builder(this, "run")
                .setSmallIcon(android.R.drawable.ic_lock_silent_mode_off)
                .setContentTitle("R7 Volume")
                .setContentText("Your Mac can change the volume")
                .build());

        AudioManager audio = getSystemService(AudioManager.class);
        try {
            server = new VolumeServer(PORT, PairingCode.key(pairingCode(this)), new VolumeServer.Volume() {
                @Override public int level() { return audio.getStreamVolume(STREAM); }
                @Override public int max() { return audio.getStreamMaxVolume(STREAM); }
                @Override public void adjust(int direction) { audio.adjustStreamVolume(STREAM, direction, 0); }
                @Override public void toggleMute() { audio.adjustStreamVolume(STREAM, AudioManager.ADJUST_TOGGLE_MUTE, 0); }
            });
        } catch (IOException e) {
            Log.e(TAG, "cannot listen", e);
            status = Status.PORT_TAKEN;
            stopSelf();
            return;
        }
        server.start();
        status = Status.RUNNING;

        // Without these the R7 stops answering soon after its screen turns off.
        wifiLock = getApplicationContext().getSystemService(WifiManager.class)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, TAG);
        wifiLock.acquire();
        wakeLock = getSystemService(PowerManager.class).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "R7Volume:server");
        wakeLock.acquire();

        nsd = getSystemService(NsdManager.class);
        networks = new ConnectivityManager.NetworkCallback() {
            @Override public void onAvailable(Network network) { main.post(HelperService.this::announce); }
        };
        getSystemService(ConnectivityManager.class).registerDefaultNetworkCallback(networks);
    }

    private void announce() {
        if (server == null) return;
        withdraw();
        NsdServiceInfo info = new NsdServiceInfo();
        info.setServiceName("FiiO R7");
        info.setServiceType("_r7volume._tcp");
        info.setPort(server.port());
        announcement = new NsdManager.RegistrationListener() {
            @Override public void onServiceRegistered(NsdServiceInfo i) { }
            @Override public void onServiceUnregistered(NsdServiceInfo i) { }
            @Override public void onUnregistrationFailed(NsdServiceInfo i, int error) { }
            @Override public void onRegistrationFailed(NsdServiceInfo i, int error) {
                Log.w(TAG, "announce failed: " + error);
                main.post(() -> {
                    if (announcement != this) return;
                    announcement = null;
                    main.postDelayed(HelperService.this::announce, 5000);
                });
            }
        };
        nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, announcement);
    }

    private void withdraw() {
        if (announcement == null) return;
        NsdManager.RegistrationListener old = announcement;
        announcement = null;
        try {
            nsd.unregisterService(old);
        } catch (IllegalArgumentException ignored) {
            // Android forgets a listener as soon as its registration fails, before telling us.
        }
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        if (server == null) return;
        getSystemService(ConnectivityManager.class).unregisterNetworkCallback(networks);
        withdraw();
        server.stop();
        server = null;
        status = Status.STARTING;
        wifiLock.release();
        wakeLock.release();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}
