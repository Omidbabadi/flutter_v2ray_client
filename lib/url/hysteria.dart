import 'dart:convert';

import 'package:flutter_v2ray_client/url/url.dart';

/// Hysteria URL parser and adapter to produce V2Ray (Xray) configuration pieces.
///
/// It parses a `hysteria2://` / `hy2://` (version 2) or `hysteria://` /
/// `hy://` (version 1) share link into structured fields and exposes outbound
/// and stream settings compatible with the Xray core.
class HysteriaURL extends V2RayURL {
  /// Creates a HysteriaURL by parsing the provided hysteria share link string.
  ///
  /// Throws [ArgumentError] if the url does not use a hysteria scheme or
  /// cannot be decoded into a valid URI.
  HysteriaURL({required super.url}) {
    if (!url.contains('://')) {
      throw ArgumentError('url is invalid');
    }
    final scheme = url.split('://').first.toLowerCase();
    if (!const ['hysteria', 'hysteria2', 'hy', 'hy2'].contains(scheme)) {
      throw ArgumentError('url is invalid');
    }
    final temp = Uri.tryParse(url);
    if (temp == null) {
      throw ArgumentError('url is invalid');
    }
    uri = temp;
    // hysteria2 / hy2 are protocol version 2, hysteria / hy are version 1.
    version = (scheme == 'hysteria2' || scheme == 'hy2') ? 2 : 1;
    auth = V2RayURL.safeDecodeComponent(uri.userInfo);

    // Obfuscation parameters (`obfs=salamander&obfs-password=...`).
    obfs = _tlsParam('obfs');
    obfsPassword = _tlsParam('obfs-password') ?? _tlsParam('obfs_password');

    // Port-hopping range (`mport=20000-30000`).
    mport = _tlsParam('mport');

    // ALPN list (`alpn=h3` or `alpn=h3,h2`).
    final alpnParam = _tlsParam('alpn');
    alpn = alpnParam
        ?.split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (alpn != null && alpn!.isEmpty) {
      alpn = null;
    }

    // The `fm` (final mask) parameter carries a JSON object describing the
    // obfuscation/masking applied to the underlying UDP transport.
    final fm = uri.queryParameters['fm'];
    if (fm != null && fm.isNotEmpty) {
      try {
        final decoded = jsonDecode(fm);
        if (decoded is Map<String, dynamic>) {
          finalmask = decoded;
        }
      } catch (_) {
        finalmask = null;
      }
    }

    // If explicit `fm` was not supplied, synthesize Xray finalmask from `obfs` / `obfs-password`.
    if (finalmask == null &&
        obfs != null &&
        obfs!.isNotEmpty &&
        obfsPassword != null &&
        obfsPassword!.isNotEmpty) {
      finalmask = {
        'udp': [
          {
            'type': obfs,
            'settings': {'password': obfsPassword},
          }
        ],
      };
    }

    // Idle timeout (seconds) for UDP connections. Optional; Xray defaults to 60.
    final idle = uri.queryParameters['udpIdleTimeout'] ??
        uri.queryParameters['udp_idle_timeout'];
    udpIdleTimeout = idle == null ? null : int.tryParse(idle);

    // HTTP/3 masquerade config, supplied as a JSON object (like `fm`).
    final mq = uri.queryParameters['masquerade'];
    if (mq != null && mq.isNotEmpty) {
      try {
        final decoded = jsonDecode(mq);
        if (decoded is Map<String, dynamic>) {
          masquerade = decoded;
        }
      } catch (_) {
        masquerade = null;
      }
    }
  }

  /// The parsed URI object from the hysteria URL.
  late final Uri uri;

  /// Hysteria protocol version (1 or 2).
  late final int version;

  /// Authentication string extracted from the URI user info (percent-decoded).
  late final String auth;

  /// Optional obfuscation type (e.g., `salamander`).
  String? obfs;

  /// Optional obfuscation password (`obfs-password`).
  String? obfsPassword;

  /// Optional UDP port-hopping range (`mport`).
  String? mport;

  /// Optional ALPN protocol list (`alpn`).
  List<String>? alpn;

  /// Parsed `fm` (final mask) object, or synthesized from `obfs`/`obfs-password`, or null.
  Map<String, dynamic>? finalmask;

  /// Idle timeout (seconds) for UDP connections, or null to use Xray's default.
  int? udpIdleTimeout;

  /// Parsed HTTP/3 `masquerade` object, or null when absent/invalid.
  Map<String, dynamic>? masquerade;

  /// Server address extracted from the URI host.
  @override
  String get address => uri.host;

  /// Server port parsed from the URI. Falls back to [super.port] if absent.
  @override
  int get port => uri.hasPort ? uri.port : super.port;

  /// Human-readable remark decoded from the URI fragment.
  @override
  String get remark => V2RayURL.safeDecodeFragment(uri.fragment);

  String? _tlsParam(String key) {
    final value = uri.queryParameters[key];
    return (value == null || value.isEmpty) ? null : value;
  }

  /// Outbound configuration map for the hysteria protocol used by Xray core.
  @override
  Map<String, dynamic> get outbound1 {
    final sni = _tlsParam('sni') ?? _tlsParam('peer');
    final pin = _tlsParam('pcs') ?? _tlsParam('pinSHA256');
    final vcn = _tlsParam('vcn');
    final hysteriaSettings = <String, dynamic>{
      'version': version,
      'auth': auth,
      'udpIdleTimeout': udpIdleTimeout,
      'masquerade': masquerade,
    };
    if (mport != null) {
      hysteriaSettings['udphop'] = {'port': mport};
    }
    return {
      'tag': 'proxy',
      'protocol': 'hysteria',
      'settings': {
        'address': address,
        'port': port,
        'version': version,
      },
      'streamSettings': {
        'network': 'hysteria',
        'security': uri.queryParameters['security'] ?? 'tls',
        'tlsSettings': {
          'serverName': sni,
          'alpn': alpn,
          'fingerprint': _tlsParam('fp'),
          'pinnedPeerCertSha256': pin,
          'verifyPeerCertByName': vcn,
        },
        'hysteriaSettings': hysteriaSettings,
        'finalmask': finalmask,
      },
      'mux': {'enabled': false},
    };
  }
}
