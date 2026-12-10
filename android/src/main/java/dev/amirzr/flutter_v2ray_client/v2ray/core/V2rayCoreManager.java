package dev.amirzr.flutter_v2ray_client.v2ray.core;

import static dev.amirzr.flutter_v2ray_client.v2ray.utils.Utilities.getUserAssetsPath;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.graphics.Color;
import android.os.Build;
import android.os.CountDownTimer;
import android.os.SystemClock;
import android.util.Log;

import androidx.annotation.Nullable;
import androidx.core.app.NotificationCompat;

import dev.amirzr.flutter_v2ray_client.v2ray.interfaces.V2rayServicesListener;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.AppConfigs;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.Utilities;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.V2rayConfig;

import org.json.JSONObject;

import java.util.Arrays;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;

import libv2ray.CoreCallbackHandler;
import libv2ray.CoreController;
import libv2ray.Libv2ray;
import libv2ray.V2RayProtector;

public final class V2rayCoreManager {
    private static final int NOTIFICATION_ID = 1;
    private static final String NOTIFICATION_CHANNEL_ID = "A_FLUTTER_V2RAY_SERVICE_CH_ID";
    private static final long NOTIFICATION_UPDATE_INTERVAL_MS = 2000L;
    private static final Set<String> IGNORED_TRAFFIC_TAGS = new HashSet<>(
            Arrays.asList("direct", "blackhole", "dns-out", "dns", "metrics_out", "api"));

    private volatile static V2rayCoreManager INSTANCE;
    public volatile V2rayServicesListener v2rayServicesListener = null;
    private CoreController coreController;
    public volatile AppConfigs.V2RAY_STATES V2RAY_STATE = AppConfigs.V2RAY_STATES.V2RAY_DISCONNECTED;
    private boolean isLibV2rayCoreInitialized = false;
    private volatile boolean isRestarting = false;
    private CountDownTimer countDownTimer;
    private long startTimeMs = 0L;
    private long totalDownload, totalUpload, uploadSpeed, downloadSpeed;
    private String SERVICE_DURATION = "00:00:00";
    private final Object notificationLock = new Object();
    private volatile boolean isNotificationActive = false;
    private NotificationCompat.Builder activeNotificationBuilder = null;
    private long lastNotificationUpdateMs = 0L;
    private String lastNotificationContentText = null;

    /** Public stop reason sent when the traffic limit stops the tunnel. */
    public static final String STOP_REASON_TRAFFIC_LIMIT = "TRAFFIC_LIMIT_REACHED";
    /** Bytes (upload + download) this session may use. 0 = no limit. */
    private long trafficLimitBytes = 0;
    /** Session totals when the current tunnel started, so the limit counts this session only. */
    private long trafficLimitBaseline = 0;
    /** Why the tunnel was stopped, sent with the disconnected status. Null = normal stop. */
    private String stopReason = null;
    /**
     * The service runs in its own process, so the app process can't read this
     * object. How the last session ended (reason and traffic totals) is written
     * to this file in the app's files dir, which both processes share, and
     * removed when the next session starts.
     */
    public static final String LAST_STOP_FILE = "v2ray_last_stop.json";

    public static V2rayCoreManager getInstance() {
        if (INSTANCE == null) {
            synchronized (V2rayCoreManager.class) {
                if (INSTANCE == null) {
                    INSTANCE = new V2rayCoreManager();
                }
            }
        }
        return INSTANCE;
    }

    private void cancelDurationTimer() {
        if (countDownTimer != null) {
            countDownTimer.cancel();
            countDownTimer = null;
        }
    }

    private void makeDurationTimer(final Context context, final boolean enable_traffic_statics) {
        cancelDurationTimer();
        countDownTimer = new CountDownTimer(7200, 1000) {
            @Override
            public void onTick(long millisUntilFinished) {
                long elapsedSeconds = Math.max(0L, (SystemClock.elapsedRealtime() - startTimeMs) / 1000L);
                long hours = elapsedSeconds / 3600L;
                long minutes = (elapsedSeconds % 3600L) / 60L;
                long seconds = elapsedSeconds % 60L;

                if (enable_traffic_statics) {
                    long[] delta = queryOutboundTrafficDelta();
                    downloadSpeed = delta[0];
                    uploadSpeed = delta[1];
                    totalDownload = totalDownload + downloadSpeed;
                    totalUpload = totalUpload + uploadSpeed;

                    if (trafficLimitBytes > 0 && stopReason == null
                            && (totalDownload + totalUpload - trafficLimitBaseline) >= trafficLimitBytes) {
                        Log.i("V2rayCoreManager", "Traffic limit of " + trafficLimitBytes
                                + " bytes reached, stopping the tunnel.");
                        stopReason = STOP_REASON_TRAFFIC_LIMIT;
                        stopCore(false);
                        return;
                    }
                }
                SERVICE_DURATION = Utilities.convertIntToTwoDigit((int) hours) + ":"
                        + Utilities.convertIntToTwoDigit((int) minutes) + ":"
                        + Utilities.convertIntToTwoDigit((int) seconds);
                sendStatusBroadcast(context, V2RAY_STATE, SERVICE_DURATION,
                        uploadSpeed, downloadSpeed, totalUpload, totalDownload, null);
                updateNotification(enable_traffic_statics);
            }

            @Override
            public void onFinish() {
                cancelDurationTimer();
                if (V2rayCoreManager.getInstance().isV2rayCoreRunning()) {
                    makeDurationTimer(context, enable_traffic_statics);
                }
            }
        }.start();
    }

    private static void sendStatusBroadcast(
            Context context,
            AppConfigs.V2RAY_STATES state,
            String duration,
            long uploadSpeed,
            long downloadSpeed,
            long totalUpload,
            long totalDownload,
            @Nullable String stopReason) {
        String packageName = context.getPackageName();
        Intent connectionInfoIntent = new Intent(packageName + ".V2RAY_CONNECTION_INFO");
        connectionInfoIntent.setPackage(packageName);
        connectionInfoIntent.putExtra("STATE", state);
        connectionInfoIntent.putExtra("DURATION", duration);
        connectionInfoIntent.putExtra("UPLOAD_SPEED", uploadSpeed);
        connectionInfoIntent.putExtra("DOWNLOAD_SPEED", downloadSpeed);
        connectionInfoIntent.putExtra("UPLOAD_TRAFFIC", totalUpload);
        connectionInfoIntent.putExtra("DOWNLOAD_TRAFFIC", totalDownload);
        if (stopReason != null) {
            connectionInfoIntent.putExtra("STOP_REASON", stopReason);
        }
        try {
            context.sendBroadcast(connectionInfoIntent);
        } catch (Exception e) {
            Log.w("V2rayCoreManager", "Failed to send connection info broadcast", e);
        }
    }

    /**
     * Parses {@link CoreController#queryAllOutboundTrafficStats()} output.
     * Format: tag,direction,value;tag,direction,value;
     * Dynamically counts all proxied outbound tags (excluding internal/direct tags
     * such as direct, blackhole, dns-out, dns, metrics_out, api), while keeping
     * identical behavior for configs using "proxy" / "block".
     *
     * @return long[2] = {downloadDelta, uploadDelta}
     */
    private long[] queryOutboundTrafficDelta() {
        long download = 0;
        long upload = 0;
        if (coreController == null) {
            return new long[] { 0, 0 };
        }
        String stats = coreController.queryAllOutboundTrafficStats();
        if (stats == null || stats.isEmpty()) {
            return new long[] { 0, 0 };
        }
        String[] entries = stats.split(";");
        for (String entry : entries) {
            if (entry == null || entry.isEmpty()) {
                continue;
            }
            String[] parts = entry.split(",");
            if (parts.length != 3) {
                continue;
            }
            String tag = parts[0];
            if (tag == null || tag.isEmpty() || IGNORED_TRAFFIC_TAGS.contains(tag.toLowerCase(Locale.US))) {
                continue;
            }
            long value;
            try {
                value = Long.parseLong(parts[2]);
            } catch (NumberFormatException e) {
                continue;
            }
            if ("downlink".equals(parts[1])) {
                download += value;
            } else if ("uplink".equals(parts[1])) {
                upload += value;
            }
        }
        return new long[] { download, upload };
    }

    /**
     * Ensures {@code targetService} is bound as the active listener and libv2ray is initialized.
     */
    public void attachListener(Service targetService) {
        if (!isLibV2rayCoreInitialized || coreController == null) {
            setUpListener(targetService);
        } else {
            v2rayServicesListener = (V2rayServicesListener) targetService;
        }
    }

    /**
     * Clears the active listener only when it matches the destroying service.
     */
    public void clearListener(V2rayServicesListener listener) {
        if (v2rayServicesListener == listener) {
            v2rayServicesListener = null;
        }
    }

    public void setUpListener(Service targetService) {
        try {
            v2rayServicesListener = (V2rayServicesListener) targetService;
            Libv2ray.initCoreEnv(getUserAssetsPath(targetService.getApplicationContext()), "");

            // Register Android VPN socket protector with libv2ray (Go)
            Libv2ray.useProtector(new V2RayProtector() {
                @Override
                public boolean protect(long fd) {
                    V2rayServicesListener listener = v2rayServicesListener;
                    if (listener != null) {
                        return listener.onProtect((int) fd);
                    }
                    return true;
                }
            });
            // Initialize controller with callback handler
            coreController = Libv2ray.newCoreController(new CoreCallbackHandler() {
                @Override
                public long onEmitStatus(long p0, String p1) {
                    Log.d(V2rayCoreManager.class.getSimpleName(), "onEmitStatus => " + p0 + ": " + p1);
                    return 0;
                }

                @Override
                public long shutdown() {
                    if (isRestarting) {
                        // Do not tear down the service or clear the listener while switching servers.
                        return 0;
                    }
                    V2rayServicesListener listener = v2rayServicesListener;
                    if (listener == null) {
                        Log.e(V2rayCoreManager.class.getSimpleName(), "shutdown failed => can`t find initial service.");
                        return -1;
                    }
                    try {
                        listener.stopService();
                        return 0;
                    } catch (Exception e) {
                        Log.e(V2rayCoreManager.class.getSimpleName(), "shutdown failed =>", e);
                        return -1;
                    }
                }

                @Override
                public long startup() {
                    V2rayServicesListener listener = v2rayServicesListener;
                    if (listener != null) {
                        try {
                            listener.startService();
                        } catch (Exception e) {
                            Log.e(V2rayCoreManager.class.getSimpleName(), "startup failed => ", e);
                            return -1;
                        }
                    }
                    return 0;
                }
            });
            isLibV2rayCoreInitialized = true;
            SERVICE_DURATION = "00:00:00";
            startTimeMs = 0L;
            uploadSpeed = 0;
            downloadSpeed = 0;
            totalDownload = 0;
            totalUpload = 0;
            Log.i(V2rayCoreManager.class.getSimpleName(), "setUpListener => initialized from "
                    + targetService.getClass().getSimpleName());
        } catch (Exception e) {
            Log.e(V2rayCoreManager.class.getSimpleName(), "setUpListener failed => ", e);
            isLibV2rayCoreInitialized = false;
        }
    }

    public boolean startCore(final V2rayConfig v2rayConfig) {
        return startCore(v2rayConfig, 0);
    }

    /**
     * @param tunFd VpnService TUN file descriptor for native Xray TUN inbound.
     *              Pass 0 for proxy-only mode.
     */
    public boolean startCore(final V2rayConfig v2rayConfig, int tunFd) {
        V2rayServicesListener listener = v2rayServicesListener;
        if (listener == null || listener.getService() == null) {
            Log.e(V2rayCoreManager.class.getSimpleName(),
                    "startCore failed => v2rayServicesListener is null.");
            return false;
        }
        Context appContext = listener.getService().getApplicationContext();

        if (!isLibV2rayCoreInitialized) {
            Log.e(V2rayCoreManager.class.getSimpleName(),
                    "startCore failed => LibV2rayCore should be initialized before start.");
            return false;
        }
        if (isV2rayCoreRunning()) {
            stopCore(true);
        }

        cancelDurationTimer();
        stopReason = null;
        clearLastStop(appContext);
        totalDownload = 0;
        totalUpload = 0;
        uploadSpeed = 0;
        downloadSpeed = 0;
        SERVICE_DURATION = "00:00:00";
        trafficLimitBytes = Math.max(0, v2rayConfig.TRAFFIC_LIMIT_BYTES);
        trafficLimitBaseline = 0;
        V2RAY_STATE = AppConfigs.V2RAY_STATES.V2RAY_CONNECTING;
        sendStatusBroadcast(appContext, V2RAY_STATE, SERVICE_DURATION, 0, 0, 0, 0, null);

        try {
            if (coreController == null) {
                Log.e(V2rayCoreManager.class.getSimpleName(), "startCore failed => coreController is null.");
                return false;
            }
            try {
                if (v2rayConfig.CONNECTED_V2RAY_SERVER_ADDRESS != null
                        && !v2rayConfig.CONNECTED_V2RAY_SERVER_ADDRESS.isEmpty()
                        && v2rayConfig.CONNECTED_V2RAY_SERVER_PORT != null
                        && !v2rayConfig.CONNECTED_V2RAY_SERVER_PORT.isEmpty()) {
                    String server = v2rayConfig.CONNECTED_V2RAY_SERVER_ADDRESS + ":"
                            + v2rayConfig.CONNECTED_V2RAY_SERVER_PORT;
                    Libv2ray.setProtectorServer(server, false);
                }
            } catch (Exception ignored) {
            }
            String config = Utilities.stripRemovedTlsOptions(v2rayConfig.V2RAY_FULL_JSON_CONFIG);
            if (tunFd > 0) {
                config = Utilities.ensureTunInbound(config, 1500);
            }
            Log.i(V2rayCoreManager.class.getSimpleName(), "startCore => tunFd=" + tunFd);
            coreController.startLoop(config, tunFd);
            startTimeMs = SystemClock.elapsedRealtime();
            V2RAY_STATE = AppConfigs.V2RAY_STATES.V2RAY_CONNECTED;
            makeDurationTimer(appContext, v2rayConfig.ENABLE_TRAFFIC_STATICS);
            if (isV2rayCoreRunning()) {
                showNotification(listener.getService(), v2rayConfig);
            }
        } catch (Exception e) {
            Log.e(V2rayCoreManager.class.getSimpleName(), "startCore failed =>", e);
            cancelDurationTimer();
            V2RAY_STATE = AppConfigs.V2RAY_STATES.V2RAY_DISCONNECTED;
            return false;
        }
        return true;
    }

    public void stopCore() {
        stopCore(false);
    }

    /**
     * Stops the running Xray core.
     *
     * @param keepListener when {@code true} (server switch / restart), stops the core loop
     *                     without tearing down the foreground service, clearing the listener,
     *                     or emitting a disconnected broadcast.
     */
    public void stopCore(boolean keepListener) {
        cancelDurationTimer();

        if (keepListener) {
            isRestarting = true;
            try {
                if (isV2rayCoreRunning() && coreController != null) {
                    coreController.stopLoop();
                }
            } catch (Exception e) {
                Log.e(V2rayCoreManager.class.getSimpleName(), "stopCore(keepListener=true) failed =>", e);
            } finally {
                isRestarting = false;
            }
            return;
        }

        final V2rayServicesListener listener = v2rayServicesListener;
        clearActiveNotificationState();
        try {
            if (listener != null && listener.getService() != null) {
                NotificationManager notificationManager = (NotificationManager) listener.getService()
                        .getSystemService(Context.NOTIFICATION_SERVICE);
                if (notificationManager != null) {
                    notificationManager.cancel(NOTIFICATION_ID);
                }
            }
        } catch (Exception e) {
            Log.w("V2rayCoreManager", "Failed to cancel notification", e);
        }

        try {
            if (isV2rayCoreRunning()) {
                if (coreController != null) {
                    coreController.stopLoop();
                }
                if (listener != null) {
                    listener.stopService();
                }
                Log.i(V2rayCoreManager.class.getSimpleName(), "stopCore success => v2ray core stopped.");
            } else {
                Log.i(V2rayCoreManager.class.getSimpleName(), "stopCore => v2ray core not running.");
            }
        } catch (Exception e) {
            Log.e(V2rayCoreManager.class.getSimpleName(), "stopCore failed =>", e);
        } finally {
            // Always tell the app, or it keeps showing a tunnel that is gone.
            sendDisconnectedBroadCast(listener);
        }
    }

    private void sendDisconnectedBroadCast(V2rayServicesListener listener) {
        cancelDurationTimer();
        clearActiveNotificationState();
        V2RAY_STATE = AppConfigs.V2RAY_STATES.V2RAY_DISCONNECTED;
        SERVICE_DURATION = "00:00:00";
        startTimeMs = 0L;
        uploadSpeed = 0;
        downloadSpeed = 0;
        if (listener == null) {
            listener = v2rayServicesListener;
        }
        if (listener != null && listener.getService() != null) {
            Context context = listener.getService().getApplicationContext();
            // Saved before the broadcast: if the app isn't listening it can
            // still find out later why and when the tunnel stopped.
            writeLastStop(context);
            sendStatusBroadcast(context, V2RAY_STATE, SERVICE_DURATION,
                    uploadSpeed, downloadSpeed, totalUpload, totalDownload, stopReason);
        }
    }

    private void writeLastStop(Context context) {
        try {
            JSONObject json = new JSONObject();
            json.put("stopReason", stopReason != null ? stopReason : "");
            json.put("upload", totalUpload);
            json.put("download", totalDownload);
            json.put("stoppedAt", System.currentTimeMillis());
            java.io.File file = new java.io.File(context.getFilesDir(), LAST_STOP_FILE);
            try (java.io.FileOutputStream out = new java.io.FileOutputStream(file)) {
                out.write(json.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8));
            }
        } catch (Exception e) {
            Log.w("V2rayCoreManager", "Failed to save last stop info", e);
        }
    }

    private static void clearLastStop(Context context) {
        try {
            //noinspection ResultOfMethodCallIgnored
            new java.io.File(context.getFilesDir(), LAST_STOP_FILE).delete();
        } catch (Exception e) {
            Log.w("V2rayCoreManager", "Failed to clear last stop info", e);
        }
    }

    /** What the service saved when the last session stopped, or null. Works from any process. */
    public static JSONObject readLastStop(Context context) {
        java.io.File file = new java.io.File(context.getFilesDir(), LAST_STOP_FILE);
        if (!file.exists()) {
            return null;
        }
        try (java.io.FileInputStream in = new java.io.FileInputStream(file)) {
            byte[] bytes = new byte[(int) file.length()];
            int read = 0;
            while (read < bytes.length) {
                int n = in.read(bytes, read, bytes.length - read);
                if (n < 0) break;
                read += n;
            }
            return new JSONObject(new String(bytes, 0, read, java.nio.charset.StandardCharsets.UTF_8));
        } catch (Exception e) {
            Log.w("V2rayCoreManager", "Failed to read last stop info", e);
            return null;
        }
    }

    private String createNotificationChannelID(Service service, String appName) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                NotificationManager notificationManager = (NotificationManager) service
                        .getSystemService(Context.NOTIFICATION_SERVICE);

                String channelName = appName + " Background Service";
                NotificationChannel channel = new NotificationChannel(
                        NOTIFICATION_CHANNEL_ID,
                        channelName,
                        NotificationManager.IMPORTANCE_LOW);
                channel.setDescription(channelName);
                channel.setLightColor(Color.DKGRAY);
                channel.setLockscreenVisibility(Notification.VISIBILITY_PRIVATE);

                if (notificationManager != null) {
                    notificationManager.createNotificationChannel(channel);
                }
            } catch (Exception e) {
                Log.w("V2rayCoreManager", "Failed to create notification channel", e);
            }

            return NOTIFICATION_CHANNEL_ID;
        }
        return "";
    }

    /**
     * Must be invoked at entry of {@code Service.onStartCommand()} so Android never raises
     * {@code ForegroundServiceDidNotStartInTimeException}, even if {@code POST_NOTIFICATIONS}
     * is denied or the service exits early.
     */
    public void startForegroundImmediately(Service service, @Nullable V2rayConfig v2rayConfig) {
        showNotification(service, v2rayConfig);
    }

    private void showNotification(Service context, @Nullable final V2rayConfig v2rayConfig) {
        if (context == null) {
            return;
        }

        String appName = resolveAppName(context, v2rayConfig);
        String remark = resolveRemark(appName, v2rayConfig);
        String disconnectButtonName = resolveDisconnectButtonName(v2rayConfig);
        int smallIcon = resolveSmallIcon(context, v2rayConfig);
        String notificationChannelID = createNotificationChannelID(context, appName);

        NotificationCompat.Builder notificationBuilder = buildNotificationBuilder(
                context, notificationChannelID, smallIcon, remark, disconnectButtonName);

        String initialContentText = null;
        if (V2RAY_STATE == AppConfigs.V2RAY_STATES.V2RAY_CONNECTED) {
            initialContentText = buildNotificationContentText(
                    v2rayConfig != null && v2rayConfig.ENABLE_TRAFFIC_STATICS);
            notificationBuilder.setContentText(initialContentText);
        }

        try {
            Notification notification = notificationBuilder.build();
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                context.startForeground(NOTIFICATION_ID, notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
            } else {
                context.startForeground(NOTIFICATION_ID, notification);
            }
            synchronized (notificationLock) {
                activeNotificationBuilder = notificationBuilder;
                isNotificationActive = true;
                lastNotificationUpdateMs = SystemClock.elapsedRealtime();
                lastNotificationContentText = initialContentText;
            }
        } catch (Exception e) {
            Log.w("V2rayCoreManager", "Failed to startForeground notification", e);
        }
    }

    private void updateNotification(boolean enableTrafficStats) {
        if (!isNotificationActive || V2RAY_STATE != AppConfigs.V2RAY_STATES.V2RAY_CONNECTED) {
            return;
        }
        V2rayServicesListener listener = v2rayServicesListener;
        Service service = listener != null ? listener.getService() : null;
        if (service == null || !canPostNotifications(service)) {
            return;
        }
        NotificationManager notificationManager = (NotificationManager) service
                .getSystemService(Context.NOTIFICATION_SERVICE);
        if (notificationManager == null) {
            return;
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N
                && !notificationManager.areNotificationsEnabled()) {
            return;
        }

        long now = SystemClock.elapsedRealtime();
        Notification notificationToPost;
        synchronized (notificationLock) {
            if (!isNotificationActive || activeNotificationBuilder == null) {
                return;
            }
            if (now - lastNotificationUpdateMs < NOTIFICATION_UPDATE_INTERVAL_MS) {
                return;
            }
            String contentText = buildNotificationContentText(enableTrafficStats);
            if (contentText.equals(lastNotificationContentText)) {
                return;
            }
            activeNotificationBuilder
                    .setContentText(contentText)
                    .setOnlyAlertOnce(true)
                    .setSilent(true);
            notificationToPost = activeNotificationBuilder.build();
            lastNotificationUpdateMs = now;
            lastNotificationContentText = contentText;
        }

        try {
            notificationManager.notify(NOTIFICATION_ID, notificationToPost);
        } catch (Exception e) {
            Log.w("V2rayCoreManager", "Failed to update ongoing notification", e);
        }
    }

    private void clearActiveNotificationState() {
        synchronized (notificationLock) {
            isNotificationActive = false;
            activeNotificationBuilder = null;
            lastNotificationContentText = null;
            lastNotificationUpdateMs = 0L;
        }
    }

    private static boolean canPostNotifications(@Nullable Context context) {
        if (context == null) {
            return false;
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            return context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                    == PackageManager.PERMISSION_GRANTED;
        }
        return true;
    }

    private String buildNotificationContentText(boolean includeTrafficStats) {
        if (includeTrafficStats) {
            return "↓ " + formatSpeed(downloadSpeed) + " · ↑ " + formatSpeed(uploadSpeed)
                    + " · " + SERVICE_DURATION;
        }
        return SERVICE_DURATION;
    }

    private static String formatSpeed(long bytesPerSecond) {
        long safeBytes = Math.max(0L, bytesPerSecond);
        if (safeBytes < 1024L) {
            return safeBytes + " B/s";
        }
        double kb = safeBytes / 1024.0;
        if (kb < 1024.0) {
            return String.format(Locale.US, "%.1f KB/s", kb);
        }
        double mb = kb / 1024.0;
        if (mb < 1024.0) {
            return String.format(Locale.US, "%.1f MB/s", mb);
        }
        double gb = mb / 1024.0;
        return String.format(Locale.US, "%.2f GB/s", gb);
    }

    private static NotificationCompat.Builder buildNotificationBuilder(
            Service context,
            String notificationChannelID,
            int smallIcon,
            String remark,
            String disconnectButtonName) {
        final int flags = Build.VERSION.SDK_INT >= Build.VERSION_CODES.M
                ? (PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT)
                : PendingIntent.FLAG_UPDATE_CURRENT;

        PendingIntent notificationContentPendingIntent = null;
        Intent launchIntent = context.getPackageManager().getLaunchIntentForPackage(context.getPackageName());
        if (launchIntent != null) {
            launchIntent.setFlags(
                    Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP | Intent.FLAG_ACTIVITY_NEW_TASK);
            notificationContentPendingIntent = PendingIntent.getActivity(context, 0, launchIntent, flags);
        }

        Intent stopIntent = new Intent(context, context.getClass());
        stopIntent.putExtra("COMMAND", AppConfigs.V2RAY_SERVICE_COMMANDS.STOP_SERVICE);
        PendingIntent stopPendingIntent = PendingIntent.getService(context, 1, stopIntent, flags);

        NotificationCompat.Builder notificationBuilder = new NotificationCompat.Builder(
                context, notificationChannelID)
                .setSmallIcon(smallIcon)
                .setContentTitle(remark)
                .addAction(0, disconnectButtonName, stopPendingIntent)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setShowWhen(false)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setOngoing(true);

        if (notificationContentPendingIntent != null) {
            notificationBuilder.setContentIntent(notificationContentPendingIntent);
        }
        return notificationBuilder;
    }

    private static String resolveAppName(Service context, @Nullable V2rayConfig v2rayConfig) {
        if (v2rayConfig != null && v2rayConfig.APPLICATION_NAME != null
                && !v2rayConfig.APPLICATION_NAME.isEmpty()) {
            return v2rayConfig.APPLICATION_NAME;
        }
        if (AppConfigs.APPLICATION_NAME != null && !AppConfigs.APPLICATION_NAME.isEmpty()) {
            return AppConfigs.APPLICATION_NAME;
        }
        return context.getApplicationInfo().loadLabel(context.getPackageManager()).toString();
    }

    private static String resolveRemark(String fallbackAppName, @Nullable V2rayConfig v2rayConfig) {
        if (v2rayConfig != null && v2rayConfig.REMARK != null && !v2rayConfig.REMARK.isEmpty()) {
            return v2rayConfig.REMARK;
        }
        return fallbackAppName;
    }

    private static String resolveDisconnectButtonName(@Nullable V2rayConfig v2rayConfig) {
        if (v2rayConfig != null
                && v2rayConfig.NOTIFICATION_DISCONNECT_BUTTON_NAME != null
                && !v2rayConfig.NOTIFICATION_DISCONNECT_BUTTON_NAME.isEmpty()) {
            return v2rayConfig.NOTIFICATION_DISCONNECT_BUTTON_NAME;
        }
        if (AppConfigs.NOTIFICATION_DISCONNECT_BUTTON_NAME != null
                && !AppConfigs.NOTIFICATION_DISCONNECT_BUTTON_NAME.isEmpty()) {
            return AppConfigs.NOTIFICATION_DISCONNECT_BUTTON_NAME;
        }
        return "DISCONNECT";
    }

    private static int resolveSmallIcon(Service context, @Nullable V2rayConfig v2rayConfig) {
        int smallIcon = (v2rayConfig != null && v2rayConfig.APPLICATION_ICON != 0)
                ? v2rayConfig.APPLICATION_ICON
                : (AppConfigs.APPLICATION_ICON != 0
                        ? AppConfigs.APPLICATION_ICON
                        : context.getApplicationInfo().icon);
        return smallIcon != 0 ? smallIcon : android.R.drawable.ic_lock_lock;
    }

    public boolean isV2rayCoreRunning() {
        if (coreController != null) {
            return coreController.getIsRunning();
        }
        return false;
    }

    public Long getConnectedV2rayServerDelay() {
        return getConnectedV2rayServerDelay(AppConfigs.DELAY_URL);
    }

    public Long getConnectedV2rayServerDelay(@Nullable final String url) {
        try {
            if (coreController == null) {
                return -1L;
            }
            String targetUrl = (url != null && !url.isEmpty())
                    ? url
                    : (AppConfigs.DELAY_URL != null && !AppConfigs.DELAY_URL.isEmpty()
                            ? AppConfigs.DELAY_URL
                            : "https://google.com/generate_204");
            return coreController.measureDelay(targetUrl);
        } catch (Exception e) {
            return -1L;
        }
    }

    public Long getV2rayServerDelay(final String config, final String url) {
        try {
            String sanitized = Utilities.stripRemovedTlsOptions(config);
            try {
                JSONObject config_json = new JSONObject(sanitized);
                JSONObject new_routing_json = config_json.getJSONObject("routing");
                new_routing_json.remove("rules");
                config_json.remove("routing");
                config_json.put("routing", new_routing_json);
                return Libv2ray.measureOutboundDelay(config_json.toString(), url);
            } catch (Exception json_error) {
                Log.e("getV2rayServerDelay", json_error.toString());
                return Libv2ray.measureOutboundDelay(sanitized, url);
            }
        } catch (Exception e) {
            Log.e("getV2rayServerDelayCore", e.toString());
            return -1L;
        }
    }
}
