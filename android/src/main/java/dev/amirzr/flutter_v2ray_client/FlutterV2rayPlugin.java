package dev.amirzr.flutter_v2ray_client;

import android.Manifest;
import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.net.VpnService;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.core.app.ActivityCompat;

import dev.amirzr.flutter_v2ray_client.v2ray.V2rayController;
import dev.amirzr.flutter_v2ray_client.v2ray.V2rayReceiver;
import dev.amirzr.flutter_v2ray_client.v2ray.core.V2rayCoreManager;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.AppConfigs;
import dev.amirzr.flutter_v2ray_client.v2ray.utils.LogcatManager;

import org.json.JSONObject;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.PluginRegistry;

/**
 * FlutterV2rayPlugin
 */
public class FlutterV2rayPlugin implements
        FlutterPlugin,
        ActivityAware,
        PluginRegistry.ActivityResultListener,
        PluginRegistry.RequestPermissionsResultListener {

    private static final int REQUEST_CODE_VPN_PERMISSION = 24;
    private static final int REQUEST_CODE_POST_NOTIFICATIONS = 1;
    private final ExecutorService executor = Executors.newCachedThreadPool();
    private final Handler mainHandler = new Handler(Looper.getMainLooper());

    private MethodChannel vpnControlMethod;
    private EventChannel vpnStatusEvent;
    private EventChannel.EventSink vpnStatusSink;
    private Activity activity;
    private ActivityPluginBinding activityBinding;
    private Context appContext;
    private BroadcastReceiver v2rayBroadCastReceiver;
    private boolean isReceiverRegistered = false;
    private MethodChannel.Result pendingResult;

    private void registerStatusReceiver() {
        if (appContext == null || isReceiverRegistered) {
            return;
        }
        if (v2rayBroadCastReceiver == null) {
            v2rayBroadCastReceiver = new V2rayReceiver();
        }
        String packageName = appContext.getPackageName();
        IntentFilter filter = new IntentFilter(packageName + ".V2RAY_CONNECTION_INFO");
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                appContext.registerReceiver(v2rayBroadCastReceiver, filter, Context.RECEIVER_NOT_EXPORTED);
            } else {
                appContext.registerReceiver(v2rayBroadCastReceiver, filter);
            }
            isReceiverRegistered = true;
        } catch (Exception e) {
            Log.e("FlutterV2rayPlugin", "Failed to register broadcast receiver", e);
        }
    }

    private void unregisterStatusReceiver() {
        if (appContext != null && v2rayBroadCastReceiver != null && isReceiverRegistered) {
            try {
                appContext.unregisterReceiver(v2rayBroadCastReceiver);
            } catch (IllegalArgumentException e) {
                // Receiver was not registered, ignore
            }
        }
        isReceiverRegistered = false;
        v2rayBroadCastReceiver = null;
    }

    private void requestVpnPermission(@NonNull MethodChannel.Result result) {
        if (activity == null) {
            result.error("NO_ACTIVITY", "Activity is not available for permission request", null);
            return;
        }
        final Intent request = VpnService.prepare(activity);
        if (request != null) {
            pendingResult = result;
            activity.startActivityForResult(request, REQUEST_CODE_VPN_PERMISSION);
        } else {
            result.success(true);
        }
    }

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        this.appContext = binding.getApplicationContext();
        vpnControlMethod = new MethodChannel(binding.getBinaryMessenger(), "flutter_v2ray_client");
        vpnStatusEvent = new EventChannel(binding.getBinaryMessenger(), "flutter_v2ray_client/status");
        vpnStatusEvent.setStreamHandler(createStatusStreamHandler());
        vpnControlMethod.setMethodCallHandler(this::onMethodCall);
    }

    private EventChannel.StreamHandler createStatusStreamHandler() {
        return new EventChannel.StreamHandler() {
            @Override
            public void onListen(Object arguments, EventChannel.EventSink events) {
                vpnStatusSink = events;
                V2rayReceiver.vpnStatusSink = vpnStatusSink;
                registerStatusReceiver();
            }

            @Override
            public void onCancel(Object arguments) {
                if (vpnStatusSink != null) {
                    vpnStatusSink.endOfStream();
                }
                vpnStatusSink = null;
                V2rayReceiver.vpnStatusSink = null;
                unregisterStatusReceiver();
            }
        };
    }

    private void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        switch (call.method) {
            case "startV2Ray":
                handleStartV2Ray(call, result);
                break;
            case "stopV2Ray":
                handleStopV2Ray(result);
                break;
            case "initializeV2Ray":
                handleInitializeV2Ray(call, result);
                break;
            case "getServerDelay":
                handleGetServerDelay(call, result);
                break;
            case "getConnectedServerDelay":
                handleGetConnectedServerDelay(call, result);
                break;
            case "getCoreVersion":
                result.success(V2rayController.getCoreVersion());
                break;
            case "getServiceState":
                handleGetServiceState(result);
                break;
            case "requestPermission":
                handleRequestPermission(result);
                break;
            case "getLogs":
                handleGetLogs(result);
                break;
            case "clearLogs":
                handleClearLogs(result);
                break;
            default:
                result.notImplemented();
                break;
        }
    }

    private void handleStartV2Ray(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        AppConfigs.NOTIFICATION_DISCONNECT_BUTTON_NAME = call.argument("notificationDisconnectButtonName");
        if (Boolean.TRUE.equals(call.argument("proxy_only"))) {
            V2rayController.changeConnectionMode(AppConfigs.V2RAY_CONNECTION_MODES.PROXY_ONLY);
        } else {
            V2rayController.changeConnectionMode(AppConfigs.V2RAY_CONNECTION_MODES.VPN_TUN);
        }
        Object limitArg = call.argument("traffic_limit_bytes");
        long trafficLimitBytes = limitArg instanceof Number ? ((Number) limitArg).longValue() : 0L;
        ArrayList<String> blockedApps = toStringArrayList(call.argument("blocked_apps"));
        ArrayList<String> allowedApps = toStringArrayList(call.argument("allowed_apps"));
        ArrayList<String> bypassSubnets = toStringArrayList(call.argument("bypass_subnets"));
        Boolean excludeSelfArg = call.argument("exclude_self");
        boolean excludeSelf = excludeSelfArg == null || excludeSelfArg;
        V2rayController.StartV2ray(
                appContext,
                call.argument("remark"),
                call.argument("config"),
                blockedApps,
                allowedApps,
                excludeSelf,
                bypassSubnets,
                trafficLimitBytes);
        result.success(null);
    }

    private void handleStopV2Ray(@NonNull MethodChannel.Result result) {
        V2rayController.StopV2ray(appContext);
        result.success(null);
    }

    @SuppressLint("DiscouragedApi")
    private void handleInitializeV2Ray(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        String iconResourceName = call.argument("notificationIconResourceName");
        String iconResourceType = call.argument("notificationIconResourceType");
        int iconResId = (iconResourceName != null && iconResourceType != null)
                ? appContext.getResources().getIdentifier(
                        iconResourceName, iconResourceType, appContext.getPackageName())
                : 0;
        V2rayController.init(appContext, iconResId, "Flutter V2ray");
        result.success(null);
    }

    private void handleGetServerDelay(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        final String configArg = call.argument("config");
        final String urlArg = call.argument("url");
        executor.submit(() -> {
            long delay;
            try {
                delay = V2rayController.getV2rayServerDelay(configArg, urlArg);
            } catch (Exception e) {
                delay = -1L;
            }
            final long finalDelay = delay;
            mainHandler.post(() -> result.success(finalDelay));
        });
    }

    private void handleGetConnectedServerDelay(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        final String urlArg = call.argument("url");
        executor.submit(() -> {
            long delay;
            try {
                AppConfigs.DELAY_URL = urlArg;
                delay = V2rayController.getConnectedV2rayServerDelay(appContext, urlArg);
            } catch (Exception e) {
                delay = -1L;
            }
            final long finalDelay = delay;
            mainHandler.post(() -> result.success(finalDelay));
        });
    }

    private void handleGetServiceState(@NonNull MethodChannel.Result result) {
        boolean running = V2rayController.isServiceRunning(appContext);
        JSONObject lastStop = running ? null : V2rayCoreManager.readLastStop(appContext);
        HashMap<String, Object> state = new HashMap<>();
        state.put("running", running);
        state.put("stopReason", lastStop != null ? lastStop.optString("stopReason", "") : "");
        state.put("upload", lastStop != null ? lastStop.optLong("upload", 0L) : 0L);
        state.put("download", lastStop != null ? lastStop.optLong("download", 0L) : 0L);
        state.put("stoppedAt", lastStop != null ? lastStop.optLong("stoppedAt", 0L) : 0L);
        result.success(state);
    }

    private void handleRequestPermission(@NonNull MethodChannel.Result result) {
        if (activity == null) {
            result.error("NO_ACTIVITY", "Activity is not available for permission request", null);
            return;
        }
        if (pendingResult != null) {
            result.error("ALREADY_ACTIVE", "A permission request is already running", null);
            return;
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
                && ActivityCompat.checkSelfPermission(activity,
                        Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            pendingResult = result;
            ActivityCompat.requestPermissions(activity,
                    new String[] { Manifest.permission.POST_NOTIFICATIONS },
                    REQUEST_CODE_POST_NOTIFICATIONS);
            return;
        }
        requestVpnPermission(result);
    }

    private void handleGetLogs(@NonNull MethodChannel.Result result) {
        executor.submit(() -> {
            try {
                String packageName = appContext.getPackageName();
                List<String> logs = LogcatManager.getInstance().getLogs(packageName);
                mainHandler.post(() -> result.success(logs));
            } catch (Exception e) {
                Log.e("FlutterV2rayPlugin", "Failed to get logs", e);
                final String msg = "Failed to retrieve logs: " + e.getMessage();
                mainHandler.post(() -> result.error("LOG_ERROR", msg, null));
            }
        });
    }

    private void handleClearLogs(@NonNull MethodChannel.Result result) {
        executor.submit(() -> {
            try {
                boolean success = LogcatManager.getInstance().clearLogs();
                mainHandler.post(() -> result.success(success));
            } catch (Exception e) {
                Log.e("FlutterV2rayPlugin", "Failed to clear logs", e);
                final String msg = "Failed to clear logs: " + e.getMessage();
                mainHandler.post(() -> result.error("LOG_ERROR", msg, null));
            }
        });
    }

    @Nullable
    private static ArrayList<String> toStringArrayList(@Nullable Object raw) {
        if (!(raw instanceof List)) {
            return null;
        }
        List<?> list = (List<?>) raw;
        ArrayList<String> copy = new ArrayList<>(list.size());
        for (Object item : list) {
            if (item != null) {
                copy.add(item.toString());
            }
        }
        return copy;
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        unregisterStatusReceiver();
        vpnStatusSink = null;
        V2rayReceiver.vpnStatusSink = null;
        if (vpnControlMethod != null) {
            vpnControlMethod.setMethodCallHandler(null);
        }
        if (vpnStatusEvent != null) {
            vpnStatusEvent.setStreamHandler(null);
        }
        executor.shutdown();
    }

    @Override
    public void onAttachedToActivity(@NonNull ActivityPluginBinding binding) {
        activityBinding = binding;
        activity = binding.getActivity();
        binding.addActivityResultListener(this);
        binding.addRequestPermissionsResultListener(this);
    }

    @Override
    public void onDetachedFromActivityForConfigChanges() {
        if (activityBinding != null) {
            activityBinding.removeActivityResultListener(this);
            activityBinding.removeRequestPermissionsResultListener(this);
            activityBinding = null;
        }
        activity = null;
    }

    @Override
    public void onReattachedToActivityForConfigChanges(@NonNull ActivityPluginBinding binding) {
        activityBinding = binding;
        activity = binding.getActivity();
        binding.addActivityResultListener(this);
        binding.addRequestPermissionsResultListener(this);
    }

    @Override
    public void onDetachedFromActivity() {
        if (activityBinding != null) {
            activityBinding.removeActivityResultListener(this);
            activityBinding.removeRequestPermissionsResultListener(this);
            activityBinding = null;
        }
        activity = null;
        if (pendingResult != null) {
            MethodChannel.Result result = pendingResult;
            pendingResult = null;
            result.error("ACTIVITY_DETACHED", "Activity detached before receiving VPN permission result", null);
        }
    }

    @Override
    public boolean onRequestPermissionsResult(int requestCode, @NonNull String[] permissions, @NonNull int[] grantResults) {
        if (requestCode != REQUEST_CODE_POST_NOTIFICATIONS) {
            return false;
        }
        MethodChannel.Result result = pendingResult;
        pendingResult = null;
        if (result == null) {
            return true;
        }
        if (activity == null) {
            result.error("ACTIVITY_DETACHED", "Activity detached before requesting VPN permission", null);
            return true;
        }
        // Proceed to VPN permission regardless of notification permission grant/denial.
        requestVpnPermission(result);
        return true;
    }

    @Override
    public boolean onActivityResult(int requestCode, int resultCode, @Nullable Intent data) {
        if (requestCode != REQUEST_CODE_VPN_PERMISSION) {
            return false;
        }

        MethodChannel.Result result = pendingResult;
        pendingResult = null;

        if (result == null) {
            return false;
        }

        result.success(resultCode == Activity.RESULT_OK);
        return true;
    }
}
