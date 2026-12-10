package dev.amirzr.flutter_v2ray_client.v2ray.services;

import android.app.Service;
import android.content.Intent;
import android.os.Build;
import android.os.IBinder;
import android.util.Log;

import androidx.annotation.Nullable;

import dev.amirzr.flutter_v2ray_client.v2ray.core.V2rayCoreManager;
import dev.amirzr.flutter_v2ray_client.v2ray.interfaces.V2rayServicesListener;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.AppConfigs;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.V2rayConfig;

public class V2rayProxyOnlyService extends Service implements V2rayServicesListener {

    private V2rayConfig currentConfig;

    @Override
    public void onCreate() {
        super.onCreate();
        V2rayCoreManager.getInstance().setUpListener(this);
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        V2rayConfig incomingConfig = null;
        if (intent != null) {
            try {
                incomingConfig = (V2rayConfig) intent.getSerializableExtra("V2RAY_CONFIG");
            } catch (Exception ignored) {
            }
        }
        // Always enter foreground immediately so Android 8+/14+ never throws
        // ForegroundServiceDidNotStartInTimeException, even if POST_NOTIFICATIONS is denied.
        V2rayCoreManager.getInstance().startForegroundImmediately(
                this, incomingConfig != null ? incomingConfig : currentConfig);

        // Handle null intent case - can happen when service is restarted by system
        if (intent == null) {
            Log.w("V2rayProxyOnlyService", "onStartCommand called with null intent, stopping service");
            stopServiceSafely();
            return START_NOT_STICKY;
        }

        AppConfigs.V2RAY_SERVICE_COMMANDS startCommand = (AppConfigs.V2RAY_SERVICE_COMMANDS) intent
                .getSerializableExtra("COMMAND");

        // Handle null command case
        if (startCommand == null) {
            Log.w("V2rayProxyOnlyService", "No command found in intent, stopping service");
            stopServiceSafely();
            return START_NOT_STICKY;
        }

        if (startCommand.equals(AppConfigs.V2RAY_SERVICE_COMMANDS.START_SERVICE)) {
            if (incomingConfig == null) {
                Log.w("V2rayProxyOnlyService", "V2RAY_CONFIG is null, cannot start service");
                stopServiceSafely();
                return START_NOT_STICKY;
            }
            currentConfig = incomingConfig;
            V2rayCoreManager.getInstance().attachListener(this);
            if (V2rayCoreManager.getInstance().isV2rayCoreRunning()) {
                V2rayCoreManager.getInstance().stopCore(true);
            }
            if (V2rayCoreManager.getInstance().startCore(incomingConfig)) {
                Log.i("V2rayProxyOnlyService", "onStartCommand success => v2ray core started.");
            } else {
                Log.e("V2rayProxyOnlyService", "Failed to start v2ray core");
                stopServiceSafely();
                return START_NOT_STICKY;
            }
        } else if (startCommand.equals(AppConfigs.V2RAY_SERVICE_COMMANDS.STOP_SERVICE)) {
            V2rayCoreManager.getInstance().stopCore(false);
            AppConfigs.V2RAY_CONFIG = null;
            stopServiceSafely();
            return START_NOT_STICKY;
        } else if (startCommand.equals(AppConfigs.V2RAY_SERVICE_COMMANDS.MEASURE_DELAY)) {
            final String delayUrl = intent.getStringExtra("DELAY_URL");
            new Thread(() -> {
                try {
                    String packageName = getPackageName();
                    Intent sendB = new Intent(packageName + ".CONNECTED_V2RAY_SERVER_DELAY");
                    sendB.setPackage(packageName);
                    sendB.putExtra("DELAY",
                            String.valueOf(V2rayCoreManager.getInstance().getConnectedV2rayServerDelay(delayUrl)));
                    sendBroadcast(sendB);
                } catch (Exception e) {
                    Log.w("V2rayProxyOnlyService", "Failed to send delay broadcast", e);
                }
            }, "MEASURE_CONNECTED_V2RAY_SERVER_DELAY").start();
        } else {
            Log.w("V2rayProxyOnlyService", "Unknown command received, stopping service");
            stopServiceSafely();
            return START_NOT_STICKY;
        }
        return START_STICKY;
    }

    @SuppressWarnings("deprecation")
    private void stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE);
            } else {
                stopForeground(true);
            }
        } catch (Exception e) {
            Log.e("V2rayProxyOnlyService", "Error stopping foreground", e);
        }
    }

    private void stopServiceSafely() {
        stopForegroundCompat();
        try {
            stopSelf();
        } catch (Exception e) {
            Log.e("V2rayProxyOnlyService", "stopSelf failed", e);
        }
    }

    @Override
    public void onDestroy() {
        try {
            if (V2rayCoreManager.getInstance().isV2rayCoreRunning()) {
                V2rayCoreManager.getInstance().stopCore(false);
            }
        } catch (Exception e) {
            Log.e("V2rayProxyOnlyService", "Error stopping V2ray core in onDestroy", e);
        }
        stopForegroundCompat();
        V2rayCoreManager.getInstance().clearListener(this);
        super.onDestroy();
    }

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public boolean onProtect(int socket) {
        return true;
    }

    @Override
    public Service getService() {
        return this;
    }

    @Override
    public void startService() {
        // ignore
    }

    @Override
    public void stopService() {
        stopServiceSafely();
    }
}
