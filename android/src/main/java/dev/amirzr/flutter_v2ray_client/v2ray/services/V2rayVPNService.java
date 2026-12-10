package dev.amirzr.flutter_v2ray_client.v2ray.services;

import android.app.Service;
import android.content.Intent;
import android.net.VpnService;
import android.os.Build;
import android.os.ParcelFileDescriptor;
import android.util.Log;

import dev.amirzr.flutter_v2ray_client.v2ray.core.V2rayCoreManager;
import dev.amirzr.flutter_v2ray_client.v2ray.interfaces.V2rayServicesListener;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.AppConfigs;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.Utilities;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.V2rayConfig;

import org.json.JSONArray;
import org.json.JSONObject;

/**
 * VPN mode using LibXrayLite native TUN ({@code startLoop(config, tunFd)}).
 * <p>
 * Modern AndroidLibXrayLite no longer relies on external tun2socks for the default
 * VPN path. The VpnService FD is passed into Xray's built-in TUN inbound.
 */
public class V2rayVPNService extends VpnService implements V2rayServicesListener {
    private static final int VPN_MTU = 1500;

    private ParcelFileDescriptor mInterface;
    private V2rayConfig v2rayConfig;
    private boolean isRunning = false;
    /** True after VPN interface is established and before/while core owns the FD. */
    private boolean vpnInterfaceReady = false;

    @Override
    public void onCreate() {
        super.onCreate();
        V2rayCoreManager.getInstance().setUpListener(this);
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        V2rayConfig incomingConfig = extractIncomingConfig(intent);
        // Always enter foreground immediately so Android 8+/14+ never throws
        // ForegroundServiceDidNotStartInTimeException, even if POST_NOTIFICATIONS is denied.
        V2rayCoreManager.getInstance().startForegroundImmediately(
                this, incomingConfig != null ? incomingConfig : v2rayConfig);

        if (intent == null) {
            Log.w("V2rayVPNService", "onStartCommand called with null intent, stopping service");
            stopAllProcess();
            return START_NOT_STICKY;
        }

        AppConfigs.V2RAY_SERVICE_COMMANDS startCommand = (AppConfigs.V2RAY_SERVICE_COMMANDS) intent
                .getSerializableExtra("COMMAND");
        if (startCommand == null) {
            Log.w("V2rayVPNService", "No command found in intent, stopping service");
            stopAllProcess();
            return START_NOT_STICKY;
        }

        switch (startCommand) {
            case START_SERVICE:
                return handleStartServiceCommand(incomingConfig);
            case STOP_SERVICE:
                return handleStopServiceCommand();
            case MEASURE_DELAY:
                return handleMeasureDelayCommand(intent);
            default:
                Log.w("V2rayVPNService", "Unknown command received, stopping service");
                stopAllProcess();
                return START_NOT_STICKY;
        }
    }

    private V2rayConfig extractIncomingConfig(Intent intent) {
        if (intent == null) {
            return null;
        }
        try {
            return (V2rayConfig) intent.getSerializableExtra("V2RAY_CONFIG");
        } catch (Exception ignored) {
            return null;
        }
    }

    private int handleStartServiceCommand(V2rayConfig incomingConfig) {
        v2rayConfig = incomingConfig;
        if (v2rayConfig == null) {
            Log.w("V2rayVPNService", "V2RAY_CONFIG is null, cannot start service");
            stopAllProcess();
            return START_NOT_STICKY;
        }
        V2rayCoreManager.getInstance().attachListener(this);
        if (V2rayCoreManager.getInstance().isV2rayCoreRunning()) {
            V2rayCoreManager.getInstance().stopCore(true);
        }

        // 1) Establish VpnService TUN first (v2rayNG order).
        if (!establishVpnInterface()) {
            Log.e("V2rayVPNService", "Failed to establish VPN interface");
            stopAllProcess();
            return START_NOT_STICKY;
        }

        // 2) Inject tun inbound and start core with FD.
        try {
            v2rayConfig.V2RAY_FULL_JSON_CONFIG = Utilities.ensureTunInbound(
                    v2rayConfig.V2RAY_FULL_JSON_CONFIG, VPN_MTU);
            int tunFd = mInterface.getFd();
            Log.i("V2rayVPNService", "Starting core with native tunFd=" + tunFd);
            if (!V2rayCoreManager.getInstance().startCore(v2rayConfig, tunFd)) {
                Log.e("V2rayVPNService", "Failed to start v2ray core with tunFd");
                stopAllProcess();
                return START_NOT_STICKY;
            }
            Log.i("V2rayVPNService", "onStartCommand success => native TUN core started.");
            return START_STICKY;
        } catch (Exception e) {
            Log.e("V2rayVPNService", "Failed to start native TUN core", e);
            stopAllProcess();
            return START_NOT_STICKY;
        }
    }

    private int handleStopServiceCommand() {
        V2rayCoreManager.getInstance().stopCore(false);
        AppConfigs.V2RAY_CONFIG = null;
        stopAllProcess();
        return START_NOT_STICKY;
    }

    private int handleMeasureDelayCommand(Intent intent) {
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
                Log.w("V2rayVPNService", "Failed to send delay broadcast", e);
            }
        }, "MEASURE_CONNECTED_V2RAY_SERVER_DELAY").start();
        return START_STICKY;
    }

    private boolean establishVpnInterface() {
        Intent prepareIntent = prepare(this);
        if (prepareIntent != null) {
            Log.e("V2rayVPNService", "VPN permission not granted");
            return false;
        }

        Builder builder = new Builder();
        builder.setSession(v2rayConfig.REMARK != null && !v2rayConfig.REMARK.isEmpty()
                ? v2rayConfig.REMARK : "V2ray");
        builder.setMtu(VPN_MTU);
        builder.addAddress("26.26.26.1", 30);

        configureRoutes(builder);
        configureAppRouting(builder);
        configureDnsServers(builder);
        closeVpnInterfaceQuietly();

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            builder.setMetered(false);
        }

        try {
            mInterface = builder.establish();
            if (mInterface == null) {
                return false;
            }
            isRunning = true;
            vpnInterfaceReady = true;
            return true;
        } catch (Exception e) {
            Log.e("V2rayVPNService", "Failed to establish VPN interface", e);
            return false;
        }
    }

    private void configureRoutes(Builder builder) {
        // Force IPv4 path: sinkhole IPv6 so apps don't bypass a broken dual-stack route.
        try {
            builder.addAddress("fd00:1:fd00:1:fd00:1:fd00:1", 126);
            builder.addRoute("::", 0);
        } catch (Exception e) {
            Log.w("V2rayVPNService", "IPv6 sinkhole not supported", e);
        }

        if (v2rayConfig.BYPASS_SUBNETS == null || v2rayConfig.BYPASS_SUBNETS.isEmpty()) {
            builder.addRoute("0.0.0.0", 0);
            return;
        }
        for (String subnet : v2rayConfig.BYPASS_SUBNETS) {
            String[] parts = subnet.split("/");
            if (parts.length == 2) {
                try {
                    builder.addRoute(parts[0], Integer.parseInt(parts[1]));
                } catch (Exception ignored) {
                }
            }
        }
    }

    private void configureAppRouting(Builder builder) {
        // Per-app routing: VpnService.Builder forbids calling both addAllowedApplication
        // and addDisallowedApplication on the same Builder.
        final String selfPackage = getPackageName();
        if (v2rayConfig.ALLOWED_APPS != null && !v2rayConfig.ALLOWED_APPS.isEmpty()) {
            applyAllowedApplications(builder, selfPackage);
        } else {
            applyDisallowedApplications(builder, selfPackage);
        }
    }

    private void applyAllowedApplications(Builder builder, String selfPackage) {
        for (String app : v2rayConfig.ALLOWED_APPS) {
            if (app == null || app.isEmpty()) {
                continue;
            }
            if (v2rayConfig.EXCLUDE_SELF && selfPackage.equals(app)) {
                continue;
            }
            try {
                builder.addAllowedApplication(app);
            } catch (Exception e) {
                Log.w("V2rayVPNService", "Failed to add allowed application: " + app, e);
            }
        }
    }

    private void applyDisallowedApplications(Builder builder, String selfPackage) {
        // Keep this process outside the VPN by default; when EXCLUDE_SELF is false,
        // Xray's own outbound sockets are still protected via Libv2ray.useProtector -> protect(fd).
        if (v2rayConfig.EXCLUDE_SELF) {
            try {
                builder.addDisallowedApplication(selfPackage);
            } catch (Exception e) {
                Log.w("V2rayVPNService", "Failed to exclude self from VPN", e);
            }
        }
        if (v2rayConfig.BLOCKED_APPS == null) {
            return;
        }
        for (String app : v2rayConfig.BLOCKED_APPS) {
            if (app == null || app.isEmpty()) {
                continue;
            }
            try {
                builder.addDisallowedApplication(app);
            } catch (Exception ignored) {
            }
        }
    }

    private void configureDnsServers(Builder builder) {
        boolean addedDns = false;
        try {
            JSONObject json = new JSONObject(v2rayConfig.V2RAY_FULL_JSON_CONFIG);
            JSONObject dnsObject = json.optJSONObject("dns");
            JSONArray serversArray = dnsObject != null ? dnsObject.optJSONArray("servers") : null;
            if (serversArray != null) {
                for (int i = 0; i < serversArray.length(); i++) {
                    String candidate = extractDnsServerAddress(serversArray.get(i));
                    if (candidate != null && isPlainIpAddress(candidate)) {
                        builder.addDnsServer(candidate);
                        addedDns = true;
                    }
                }
            }
        } catch (Exception ignored) {
        }
        if (!addedDns) {
            builder.addDnsServer("1.1.1.1");
            builder.addDnsServer("8.8.8.8");
        }
    }

    private static String extractDnsServerAddress(Object entry) {
        if (entry instanceof String) {
            return (String) entry;
        }
        if (entry instanceof JSONObject) {
            return ((JSONObject) entry).optString("address", null);
        }
        return null;
    }

    private void closeVpnInterfaceQuietly() {
        try {
            if (mInterface != null) {
                mInterface.close();
                mInterface = null;
            }
        } catch (Exception ignored) {
        }
    }

    private static boolean isPlainIpAddress(String value) {
        if (value == null) {
            return false;
        }
        String host = value.trim();
        if (host.isEmpty() || host.contains("/") || host.contains("://")) {
            return false;
        }
        if (host.contains(":")) {
            return host.matches("^[0-9a-fA-F:]+$") && host.split(":").length >= 3;
        }
        String[] parts = host.split("\\.");
        if (parts.length != 4) {
            return false;
        }
        try {
            for (String part : parts) {
                int n = Integer.parseInt(part);
                if (n < 0 || n > 255) {
                    return false;
                }
            }
            return true;
        } catch (NumberFormatException e) {
            return false;
        }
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
            Log.e("V2rayVPNService", "Error stopping foreground", e);
        }
    }

    private void stopAllProcess() {
        stopForegroundCompat();
        isRunning = false;
        vpnInterfaceReady = false;
        try {
            stopSelf();
        } catch (Exception e) {
            Log.e("V2rayVPNService", "stopSelf failed", e);
        }
        try {
            if (mInterface != null) {
                mInterface.close();
                mInterface = null;
            }
        } catch (Exception ignored) {
        }
    }

    @Override
    public void onDestroy() {
        Log.i("V2rayVPNService", "onDestroy called - cleaning up resources");
        isRunning = false;
        vpnInterfaceReady = false;

        try {
            if (V2rayCoreManager.getInstance().isV2rayCoreRunning()) {
                V2rayCoreManager.getInstance().stopCore(false);
            }
        } catch (Exception e) {
            Log.e("V2rayVPNService", "Error stopping V2ray core in onDestroy", e);
        }

        stopForegroundCompat();

        try {
            if (mInterface != null) {
                mInterface.close();
                mInterface = null;
            }
        } catch (Exception e) {
            Log.e("V2rayVPNService", "Error closing VPN interface in onDestroy", e);
        }

        V2rayCoreManager.getInstance().clearListener(this);
        super.onDestroy();
    }

    @Override
    public void onRevoke() {
        try {
            V2rayCoreManager.getInstance().stopCore(false);
        } catch (Exception e) {
            stopAllProcess();
        }
    }

    @Override
    public boolean onProtect(int socket) {
        return protect(socket);
    }

    @Override
    public Service getService() {
        return this;
    }

    @Override
    public void startService() {
        // Core Startup callback: VPN interface is already established before startLoop.
        if (vpnInterfaceReady) {
            Log.i("V2rayVPNService", "startService callback ignored (native TUN already ready)");
            return;
        }
        Log.w("V2rayVPNService", "startService callback with VPN not ready");
    }

    @Override
    public void stopService() {
        stopAllProcess();
    }
}
