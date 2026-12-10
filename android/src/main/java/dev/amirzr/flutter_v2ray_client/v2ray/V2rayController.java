package dev.amirzr.flutter_v2ray_client.v2ray;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Build;
import android.os.Bundle;
import android.util.Log;

import dev.amirzr.flutter_v2ray_client.v2ray.core.V2rayCoreManager;
import dev.amirzr.flutter_v2ray_client.v2ray.services.V2rayProxyOnlyService;
import dev.amirzr.flutter_v2ray_client.v2ray.services.V2rayVPNService;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.AppConfigs;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.Utilities;

import java.util.ArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

import libv2ray.Libv2ray;

public class V2rayController {

    private static final Object RECEIVER_LOCK = new Object();
    private static BroadcastReceiver stateReceiver = null;
    private static Context registeredAppContext = null;

    public static void init(final Context context, final int app_icon, final String app_name) {
        final Context appContext = context.getApplicationContext();
        Utilities.copyAssets(appContext);
        AppConfigs.APPLICATION_ICON = app_icon;
        AppConfigs.APPLICATION_NAME = app_name;

        synchronized (RECEIVER_LOCK) {
            if (stateReceiver != null && registeredAppContext != null) {
                try {
                    registeredAppContext.unregisterReceiver(stateReceiver);
                } catch (IllegalArgumentException ignored) {
                }
                stateReceiver = null;
                registeredAppContext = null;
            }

            BroadcastReceiver receiver = new BroadcastReceiver() {
                @Override
                public void onReceive(Context arg0, Intent arg1) {
                    if (arg1 == null) {
                        return;
                    }
                    Bundle extras = arg1.getExtras();
                    if (extras == null) {
                        return;
                    }
                    Object state = extras.getSerializable("STATE");
                    if (state instanceof AppConfigs.V2RAY_STATES) {
                        AppConfigs.V2RAY_STATE = (AppConfigs.V2RAY_STATES) state;
                    }
                }
            };
            // Use package-specific intent filter to isolate broadcasts per app
            String packageName = appContext.getPackageName();
            IntentFilter filter = new IntentFilter(packageName + ".V2RAY_CONNECTION_INFO");
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                appContext.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED);
            } else {
                appContext.registerReceiver(receiver, filter);
            }
            stateReceiver = receiver;
            registeredAppContext = appContext;
        }
    }

    public static void changeConnectionMode(final AppConfigs.V2RAY_CONNECTION_MODES connection_mode) {
        if (getConnectionState() == AppConfigs.V2RAY_STATES.V2RAY_DISCONNECTED) {
            AppConfigs.V2RAY_CONNECTION_MODE = connection_mode;
        }
    }

    public static void StartV2ray(final Context context, final String remark, final String config,
            final ArrayList<String> blocked_apps, final ArrayList<String> bypass_subnets) {
        StartV2ray(context, remark, config, blocked_apps, null, true, bypass_subnets, 0);
    }

    /**
     * @param traffic_limit_bytes stop the tunnel natively once upload + download
     *                            reaches this many bytes. 0 or less = no limit.
     */
    public static void StartV2ray(final Context context, final String remark, final String config,
            final ArrayList<String> blocked_apps, final ArrayList<String> bypass_subnets,
            final long traffic_limit_bytes) {
        StartV2ray(context, remark, config, blocked_apps, null, true, bypass_subnets, traffic_limit_bytes);
    }

    /**
     * @param allowed_apps        optional Android per-app allowlist (uses addAllowedApplication;
     *                            when non-empty, {@code blocked_apps} is ignored).
     * @param exclude_self        when {@code true} (default), excludes this app from the VPN interface.
     * @param traffic_limit_bytes stop the tunnel natively once upload + download
     *                            reaches this many bytes. 0 or less = no limit.
     */
    public static void StartV2ray(final Context context, final String remark, final String config,
            final ArrayList<String> blocked_apps, final ArrayList<String> allowed_apps,
            final boolean exclude_self, final ArrayList<String> bypass_subnets,
            final long traffic_limit_bytes) {
        AppConfigs.V2RAY_CONFIG = Utilities.parseV2rayJsonFile(
                remark, config, blocked_apps, allowed_apps, exclude_self, bypass_subnets);
        if (AppConfigs.V2RAY_CONFIG == null) {
            return;
        }
        AppConfigs.V2RAY_CONFIG.TRAFFIC_LIMIT_BYTES = Math.max(0, traffic_limit_bytes);
        if (traffic_limit_bytes > 0) {
            // The limit is enforced from the traffic counters, so they must run.
            AppConfigs.V2RAY_CONFIG.ENABLE_TRAFFIC_STATICS = true;
        }
        Intent start_intent;
        if (AppConfigs.V2RAY_CONNECTION_MODE == AppConfigs.V2RAY_CONNECTION_MODES.PROXY_ONLY) {
            start_intent = new Intent(context, V2rayProxyOnlyService.class);
        } else if (AppConfigs.V2RAY_CONNECTION_MODE == AppConfigs.V2RAY_CONNECTION_MODES.VPN_TUN) {
            start_intent = new Intent(context, V2rayVPNService.class);
        } else {
            return;
        }
        start_intent.putExtra("COMMAND", AppConfigs.V2RAY_SERVICE_COMMANDS.START_SERVICE);
        start_intent.putExtra("V2RAY_CONFIG", AppConfigs.V2RAY_CONFIG);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            context.startForegroundService(start_intent);
        } else {
            context.startService(start_intent);
        }
    }

    public static void StopV2ray(final Context context) {
        Intent stop_intent;
        if (AppConfigs.V2RAY_CONNECTION_MODE == AppConfigs.V2RAY_CONNECTION_MODES.PROXY_ONLY) {
            stop_intent = new Intent(context, V2rayProxyOnlyService.class);
        } else if (AppConfigs.V2RAY_CONNECTION_MODE == AppConfigs.V2RAY_CONNECTION_MODES.VPN_TUN) {
            stop_intent = new Intent(context, V2rayVPNService.class);
        } else {
            return;
        }
        stop_intent.putExtra("COMMAND", AppConfigs.V2RAY_SERVICE_COMMANDS.STOP_SERVICE);
        try {
            context.startService(stop_intent);
        } catch (Exception e) {
            Log.w("V2rayController", "StopV2ray startService failed", e);
        }
        AppConfigs.V2RAY_CONFIG = null;
    }

    public static long getConnectedV2rayServerDelay(Context context) {
        return getConnectedV2rayServerDelay(context, AppConfigs.DELAY_URL);
    }

    public static long getConnectedV2rayServerDelay(Context context, String delayUrl) {
        if (V2rayController.getConnectionState() != AppConfigs.V2RAY_STATES.V2RAY_CONNECTED) {
            return -1;
        }
        final Context appContext = context.getApplicationContext();
        Intent check_delay;
        if (AppConfigs.V2RAY_CONNECTION_MODE == AppConfigs.V2RAY_CONNECTION_MODES.PROXY_ONLY) {
            check_delay = new Intent(appContext, V2rayProxyOnlyService.class);
        } else if (AppConfigs.V2RAY_CONNECTION_MODE == AppConfigs.V2RAY_CONNECTION_MODES.VPN_TUN) {
            check_delay = new Intent(appContext, V2rayVPNService.class);
        } else {
            return -1;
        }
        final long[] delay = { -1 };
        final CountDownLatch latch = new CountDownLatch(1);
        final BroadcastReceiver receiver = new BroadcastReceiver() {
            @Override
            public void onReceive(Context arg0, Intent arg1) {
                if (arg1 != null && arg1.getExtras() != null) {
                    String delayString = arg1.getExtras().getString("DELAY");
                    if (delayString != null) {
                        try {
                            delay[0] = Long.parseLong(delayString);
                        } catch (NumberFormatException ignored) {
                            delay[0] = -1;
                        }
                    }
                }
                latch.countDown();
            }
        };

        // Register receiver BEFORE sending MEASURE_DELAY so fast responses are never missed.
        String packageName = appContext.getPackageName();
        IntentFilter delayIntentFilter = new IntentFilter(packageName + ".CONNECTED_V2RAY_SERVER_DELAY");
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            appContext.registerReceiver(receiver, delayIntentFilter, Context.RECEIVER_NOT_EXPORTED);
        } else {
            appContext.registerReceiver(receiver, delayIntentFilter);
        }

        try {
            check_delay.putExtra("COMMAND", AppConfigs.V2RAY_SERVICE_COMMANDS.MEASURE_DELAY);
            if (delayUrl != null && !delayUrl.isEmpty()) {
                check_delay.putExtra("DELAY_URL", delayUrl);
            }
            appContext.startService(check_delay);

            boolean received = latch.await(3000, TimeUnit.MILLISECONDS);
            if (!received) {
                return -1;
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return -1;
        } catch (Exception e) {
            Log.w("V2rayController", "getConnectedV2rayServerDelay failed", e);
            return -1;
        } finally {
            try {
                appContext.unregisterReceiver(receiver);
            } catch (IllegalArgumentException ignored) {
            }
        }
        return delay[0];
    }

    public static long getV2rayServerDelay(final String config, final String url) {
        return V2rayCoreManager.getInstance().getV2rayServerDelay(config, url);
    }

    public static AppConfigs.V2RAY_CONNECTION_MODES getConnectionMode() {
        return AppConfigs.V2RAY_CONNECTION_MODE;
    }

    public static AppConfigs.V2RAY_STATES getConnectionState() {
        return AppConfigs.V2RAY_STATE;
    }

    /**
     * True while this app's V2Ray service is running. The service lives in its
     * own process, so {@link #getConnectionState()} in a freshly started app
     * process only becomes right after the first status broadcast; this asks
     * the system instead. Since Android 8 the system only lists the caller's
     * own services, which is all we need.
     */
    @SuppressWarnings("deprecation")
    public static boolean isServiceRunning(final Context context) {
        android.app.ActivityManager manager =
                (android.app.ActivityManager) context.getSystemService(Context.ACTIVITY_SERVICE);
        if (manager == null) {
            return false;
        }
        String vpnService = V2rayVPNService.class.getName();
        String proxyService = V2rayProxyOnlyService.class.getName();
        for (android.app.ActivityManager.RunningServiceInfo info : manager.getRunningServices(Integer.MAX_VALUE)) {
            String name = info.service.getClassName();
            if ((name.equals(vpnService) || name.equals(proxyService)) && (info.started || info.foreground)) {
                return true;
            }
        }
        return false;
    }

    public static String getCoreVersion() {
        return Libv2ray.checkVersionX();
    }
}
