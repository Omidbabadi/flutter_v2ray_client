import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'flutter_v2ray_platform_interface.dart';
import 'model/v2ray_service_state.dart' show V2RayServiceState;
import 'model/v2ray_status.dart' show V2RayStatus;

/// An implementation of [FlutterV2rayPlatform] that uses method channels.
class MethodChannelFlutterV2ray extends FlutterV2rayPlatform {
  /// The method channel used to interact with the native platform.
  @visibleForTesting
  final methodChannel = const MethodChannel('flutter_v2ray_client');

  /// The event channel used to receive status updates from the native platform.
  final eventChannel = const EventChannel('flutter_v2ray_client/status');

  StreamSubscription<List<dynamic>>? _statusSubscription;

  @override
  Future<void> initializeV2Ray({
    required void Function(V2RayStatus status) onStatusChanged,
    required String notificationIconResourceType,
    required String notificationIconResourceName,
    required String providerBundleIdentifier,
    required String groupIdentifier,
  }) async {
    await _statusSubscription?.cancel();
    _statusSubscription = eventChannel
        .receiveBroadcastStream()
        .where((event) => event is List)
        .cast<List<dynamic>>()
        .distinct(listEquals)
        .listen(
      (event) {
        if (event.length >= 6) {
          onStatusChanged.call(V2RayStatus(
            duration: event[0].toString(),
            uploadSpeed: int.tryParse(event[1].toString()) ?? 0,
            downloadSpeed: int.tryParse(event[2].toString()) ?? 0,
            upload: int.tryParse(event[3].toString()) ?? 0,
            download: int.tryParse(event[4].toString()) ?? 0,
            state: event[5].toString(),
            stopReason: event.length >= 7 ? event[6].toString() : '',
          ));
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('V2Ray status stream error: $error');
      },
    );
    await methodChannel.invokeMethod(
      'initializeV2Ray',
      {
        'notificationIconResourceType': notificationIconResourceType,
        'notificationIconResourceName': notificationIconResourceName,
        'providerBundleIdentifier': providerBundleIdentifier,
        'groupIdentifier': groupIdentifier,
      },
    );
  }

  @override
  Future<void> dispose() async {
    await _statusSubscription?.cancel();
    _statusSubscription = null;
  }

  @override
  Future<void> startV2Ray({
    required String remark,
    required String config,
    required String notificationDisconnectButtonName,
    List<String>? blockedApps,
    List<String>? allowedApplications,
    bool excludeSelf = true,
    List<String>? bypassSubnets,
    bool proxyOnly = false,
    int trafficLimitBytes = 0,
  }) async {
    await methodChannel.invokeMethod('startV2Ray', {
      'remark': remark,
      'config': config,
      'blocked_apps': blockedApps,
      'allowed_apps': allowedApplications,
      'exclude_self': excludeSelf,
      'bypass_subnets': bypassSubnets,
      'proxy_only': proxyOnly,
      'notificationDisconnectButtonName': notificationDisconnectButtonName,
      'traffic_limit_bytes': trafficLimitBytes,
    });
  }

  @override
  Future<void> stopV2Ray() async {
    await methodChannel.invokeMethod('stopV2Ray');
  }

  @override
  Future<int> getServerDelay({
    required String config,
    required String url,
  }) async {
    final result = await methodChannel.invokeMethod<dynamic>('getServerDelay', {
      'config': config,
      'url': url,
    });
    return (result as num?)?.toInt() ?? -1;
  }

  @override
  Future<int> getConnectedServerDelay(String url) async {
    final result = await methodChannel
        .invokeMethod<dynamic>('getConnectedServerDelay', {'url': url});
    return (result as num?)?.toInt() ?? -1;
  }

  @override
  Future<bool> requestPermission() async {
    final result =
        await methodChannel.invokeMethod<dynamic>('requestPermission');
    return result == true;
  }

  @override
  Future<String> getCoreVersion() async {
    final result = await methodChannel.invokeMethod<dynamic>('getCoreVersion');
    return result?.toString() ?? '';
  }

  @override
  Future<V2RayServiceState> getServiceState() async {
    final result = await methodChannel.invokeMethod<dynamic>('getServiceState');
    if (result is Map) return V2RayServiceState.fromMap(result);
    return const V2RayServiceState(isRunning: false);
  }

  @override
  Future<List<String>> getLogs() async {
    try {
      final result = await methodChannel.invokeMethod<dynamic>('getLogs');
      if (result is List) {
        return result.map((e) => e.toString()).toList();
      }
      return [];
    } catch (e) {
      return [];
    }
  }

  @override
  Future<bool> clearLogs() async {
    try {
      final result = await methodChannel.invokeMethod<dynamic>('clearLogs');
      return result == true;
    } catch (e) {
      return false;
    }
  }
}
