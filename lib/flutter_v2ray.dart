import 'dart:convert';

import 'package:flutter_v2ray_client/url/hysteria.dart';
import 'package:flutter_v2ray_client/url/shadowsocks.dart';
import 'package:flutter_v2ray_client/url/socks.dart';
import 'package:flutter_v2ray_client/url/trojan.dart';
import 'package:flutter_v2ray_client/url/url.dart';
import 'package:flutter_v2ray_client/url/vless.dart';
import 'package:flutter_v2ray_client/url/vmess.dart';

import 'flutter_v2ray_platform_interface.dart';
import 'model/v2ray_service_state.dart';
import 'model/v2ray_status.dart';

export 'model/v2ray_service_state.dart';
export 'model/v2ray_status.dart';
export 'url/url.dart';

/// A class for managing V2Ray connections and operations.
/// Provides methods to initialize, start, stop, and query V2Ray services.
class V2ray {
  /// Creates a new V2ray instance.
  /// [onStatusChanged] is a callback function that will be called whenever the V2Ray status changes.
  V2ray({required this.onStatusChanged});

  /// Callback function invoked when the V2Ray status changes.
  /// It receives a [V2RayStatus] object containing details like duration, speeds, and state.
  final void Function(V2RayStatus status) onStatusChanged;

  /// Requests permission to use V2Ray features, such as VPN access on Android and iOS.
  /// Returns a [Future] that completes with true if permission is granted, otherwise false.
  Future<bool> requestPermission() async {
    return await FlutterV2rayPlatform.instance.requestPermission();
  }

  /// Initializes the V2Ray client with notification settings (Android),
  /// NetworkExtension identifiers (iOS), and a status change callback.
  /// [notificationIconResourceType] specifies the type of the notification icon (e.g., 'mipmap').
  /// [notificationIconResourceName] specifies the name of the notification icon (e.g., 'ic_launcher').
  /// [providerBundleIdentifier] specifies the iOS NetworkExtension bundle ID (e.g., 'com.example.app.XrayTunnel').
  /// [groupIdentifier] specifies the iOS App Group identifier shared between the app and extension (e.g., 'group.com.example.app').
  /// Returns a [Future] that completes when initialization is done.
  Future<void> initialize({
    String notificationIconResourceType = 'mipmap',
    String notificationIconResourceName = 'ic_launcher',
    String providerBundleIdentifier = '',
    String groupIdentifier = '',
  }) async {
    await FlutterV2rayPlatform.instance.initializeV2Ray(
      onStatusChanged: onStatusChanged,
      notificationIconResourceType: notificationIconResourceType,
      notificationIconResourceName: notificationIconResourceName,
      providerBundleIdentifier: providerBundleIdentifier,
      groupIdentifier: groupIdentifier,
    );
  }

  /// Starts the V2Ray service with the given configuration and settings.
  /// [remark] is a string identifier for the connection.
  /// [config] is the V2Ray configuration in JSON object format.
  /// [blockedApps] is an optional list of Android app package names excluded from the VPN
  /// via `VpnService.Builder.addDisallowedApplication`. Ignored when [allowedApplications]
  /// is non-empty.
  /// [allowedApplications] is an optional list of Android app package names to exclusively
  /// route through the VPN via `VpnService.Builder.addAllowedApplication`. Unlike a full
  /// app-picker denylist, this allowlist does not require `QUERY_ALL_PACKAGES`.
  /// [excludeSelf] controls whether this app is excluded from the Android VPN interface
  /// (default `true`). When `false`, the app's own traffic is routed through the VPN while
  /// Xray's outbound sockets remain protected via `VpnService.protect`.
  /// [bypassSubnets] is an optional list of IPv4 CIDRs added as **included** routes on the
  /// VPN interface (`VpnService.Builder.addRoute` on Android, `NEIPv4Settings.includedRoutes`
  /// on iOS). Despite the historical parameter name, only the listed CIDRs are routed through
  /// the VPN when provided; omit or pass an empty list to route all IPv4 traffic (`0.0.0.0/0`).
  /// [proxyOnly] is a boolean indicating whether to run in proxy-only mode.
  /// [notificationDisconnectButtonName] is the text for the disconnect button in notifications.
  /// [trafficLimitBytes] stops the tunnel natively once this session's
  /// upload + download reaches it, even while the app is in the background.
  /// The disconnected status then has [V2RayStatus.isTrafficLimitReached] set.
  /// 0 (default) means no limit.
  /// Throws an [ArgumentError] if [config] is not a valid JSON object.
  /// Returns a [Future] that completes when the service starts.
  Future<void> startV2Ray({
    required String remark,
    required String config,
    List<String>? blockedApps,
    List<String>? allowedApplications,
    bool excludeSelf = true,
    List<String>? bypassSubnets,
    bool proxyOnly = false,
    String notificationDisconnectButtonName = 'DISCONNECT',
    int trafficLimitBytes = 0,
  }) async {
    _validateJsonConfig(config);

    await FlutterV2rayPlatform.instance.startV2Ray(
      remark: remark,
      config: config,
      blockedApps: blockedApps,
      allowedApplications: allowedApplications,
      excludeSelf: excludeSelf,
      proxyOnly: proxyOnly,
      bypassSubnets: bypassSubnets,
      notificationDisconnectButtonName: notificationDisconnectButtonName,
      trafficLimitBytes: trafficLimitBytes < 0 ? 0 : trafficLimitBytes,
    );
  }

  /// Stops the V2Ray service.
  /// Returns a [Future] that completes when the service is stopped.
  Future<void> stopV2Ray() async {
    await FlutterV2rayPlatform.instance.stopV2Ray();
  }

  /// Cancels the native status event subscription and cleans up client-side listeners.
  Future<void> dispose() async {
    await FlutterV2rayPlatform.instance.dispose();
  }

  /// Measures the delay to a V2Ray server using the provided configuration.
  /// [config] is the V2Ray configuration in JSON object format.
  /// [url] is the server URL to test for delay (default is 'https://google.com/generate_204').
  /// Throws an [ArgumentError] if [config] is not a valid JSON object.
  /// Returns a [Future] that completes with the delay in milliseconds.
  Future<int> getServerDelay({
    required String config,
    String url = 'https://google.com/generate_204',
  }) async {
    _validateJsonConfig(config);
    return FlutterV2rayPlatform.instance
        .getServerDelay(config: config, url: url);
  }

  static void _validateJsonConfig(String config) {
    try {
      final decoded = jsonDecode(config);
      if (decoded is! Map<String, dynamic>) {
        throw ArgumentError('The provided string is not a valid JSON object');
      }
    } catch (e) {
      if (e is ArgumentError) rethrow;
      throw ArgumentError('The provided string is not valid JSON');
    }
  }

  /// Measures the delay to the currently connected V2Ray server.
  /// [url] is the server URL to test for delay (default is 'https://google.com/generate_204').
  /// Returns a [Future] that completes with the delay in milliseconds.
  Future<int> getConnectedServerDelay({
    String url = 'https://google.com/generate_204',
  }) async {
    return FlutterV2rayPlatform.instance.getConnectedServerDelay(url);
  }

  /// Retrieves the version of the V2Ray core.
  /// Returns a [Future] that completes with a [String] representing the core version.
  Future<String> getCoreVersion() async {
    return FlutterV2rayPlatform.instance.getCoreVersion();
  }

  /// Whether the V2Ray service is running right now, and how the last
  /// session ended if it isn't (for example stopped by the traffic limit
  /// while the app was closed). Use it on app start and resume instead of a
  /// saved "connected" flag.
  Future<V2RayServiceState> getServiceState() async {
    return FlutterV2rayPlatform.instance.getServiceState();
  }

  /// Retrieves V2Ray logs from the system logcat.
  /// Returns a [Future] that completes with a [List] of log lines.
  /// On Android, this fetches logs filtered by V2Ray related tags.
  /// On non-Android platforms, returns an empty list.
  Future<List<String>> getLogs() async {
    return FlutterV2rayPlatform.instance.getLogs();
  }

  /// Clears the V2Ray logs from the system logcat.
  /// Returns a [Future] that completes with a [bool] indicating success.
  /// On Android, this clears the logcat buffer.
  /// On non-Android platforms, returns true.
  Future<bool> clearLogs() async {
    return FlutterV2rayPlatform.instance.clearLogs();
  }

  /// Parses a V2Ray URL string and returns the corresponding V2RayURL object.
  /// [url] is the V2Ray share link (e.g., 'vmess://', 'vless://', etc.).
  /// Throws an [ArgumentError] if the URL scheme is invalid.
  /// Returns a [V2RayURL] instance based on the scheme (e.g., VmessURL, VlessURL).
  static V2RayURL parseFromURL(String url) {
    final trimmed = url.trim();
    if (!trimmed.contains('://')) {
      throw ArgumentError('url is invalid');
    }
    switch (trimmed.split('://')[0].toLowerCase()) {
      case 'vmess':
        return VmessURL(url: trimmed);
      case 'vless':
        return VlessURL(url: trimmed);
      case 'trojan':
        return TrojanURL(url: trimmed);
      case 'ss':
        return ShadowSocksURL(url: trimmed);
      case 'socks':
        return SocksURL(url: trimmed);
      case 'hysteria':
      case 'hysteria2':
      case 'hy':
      case 'hy2':
        return HysteriaURL(url: trimmed);
      default:
        throw ArgumentError('url is invalid');
    }
  }
}
