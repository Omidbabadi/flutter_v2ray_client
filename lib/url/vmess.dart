import 'dart:convert';

import 'package:flutter_v2ray_client/url/url.dart';

/// Vmess URL parser and adapter to produce V2Ray configuration pieces.
///
/// It parses a `vmess://` share link into structured fields and exposes
/// outbound and stream settings compatible with the V2Ray core.
class VmessURL extends V2RayURL {
  /// Creates a VmessURL by parsing the provided vmess share link string.
  ///
  /// Throws [ArgumentError] if the url does not start with `vmess://` or
  /// cannot be decoded into a valid JSON config payload.
  VmessURL({required super.url}) {
    if (!url.toLowerCase().startsWith('vmess://')) {
      throw ArgumentError('url is invalid');
    }
    final raw = url.substring(8);
    try {
      final decoded = jsonDecode(V2RayURL.decodeBase64Flexible(raw));
      if (decoded is! Map<String, dynamic>) {
        throw ArgumentError('url is invalid');
      }
      rawConfig = decoded;
    } catch (_) {
      throw ArgumentError('url is invalid');
    }
    final netVal = rawConfig['net']?.toString();
    final transport = (netVal != null && netVal.isNotEmpty) ? netVal : 'tcp';
    final sni = super.populateTransportSettings(
      transport: transport,
      headerType: rawConfig['type']?.toString(),
      host: rawConfig['host']?.toString(),
      path: rawConfig['path']?.toString(),
      seed: rawConfig['path']?.toString(),
      quicSecurity: rawConfig['host']?.toString(),
      key: rawConfig['path']?.toString(),
      mode: rawConfig['type']?.toString(),
      serviceName: rawConfig['path']?.toString(),
      extra: rawConfig['extra']?.toString(),
    );
    final fpVal = rawConfig['fp']?.toString();
    final fingerprint = (fpVal != null && fpVal.isNotEmpty)
        ? fpVal
        : streamSetting['tlsSettings']?['fingerprint']?.toString();
    super.populateTlsSettings(
      streamSecurity: rawConfig['tls']?.toString(),
      sni: rawConfig['sni']?.toString().isNotEmpty == true
          ? rawConfig['sni'].toString()
          : sni,
      fingerprint: fingerprint,
      alpns: rawConfig['alpn']?.toString(),
      publicKey: null,
      shortId: null,
      spiderX: null,
      pinnedPeerCertSha256: (rawConfig['pcs'] ??
              rawConfig['pinSHA256'] ??
              rawConfig['pinnedPeerCertSha256'])
          ?.toString(),
      verifyPeerCertByName:
          (rawConfig['vcn'] ?? rawConfig['verifyPeerCertByName'])?.toString(),
    );
  }

  /// Raw configuration decoded from the vmess URL payload.
  late final Map<String, dynamic> rawConfig;

  /// Human-readable remark (ps field) for this server. Returns empty string if missing.
  @override
  String get remark => rawConfig['ps']?.toString() ?? '';

  /// Server address (add field). Returns empty string if missing.
  @override
  String get address => rawConfig['add']?.toString() ?? '';

  /// Server port parsed from the config. Falls back to [super.port] if absent.
  @override
  int get port => int.tryParse(rawConfig['port']?.toString() ?? '') ?? super.port;

  /// Outbound configuration map for the vmess protocol used by V2Ray core.
  @override
  Map<String, dynamic> get outbound1 => {
        'tag': 'proxy',
        'protocol': 'vmess',
        'settings': {
          'vnext': [
            {
              'address': address,
              'port': port,
              'users': [
                {
                  'id': rawConfig['id']?.toString() ?? '',
                  'alterId': int.tryParse(rawConfig['aid']?.toString() ?? '') ?? 0,
                  'security': (rawConfig['scy']?.toString().isEmpty ?? true)
                      ? security
                      : rawConfig['scy'].toString(),
                  'level': level,
                  'encryption': '',
                  'flow': ''
                }
              ]
            }
          ],
          'servers': null,
          'response': null,
          'network': null,
          'address': null,
          'port': null,
          'domainStrategy': null,
          'redirect': null,
          'userLevel': null,
          'inboundTag': null,
          'secretKey': null,
          'peers': null
        },
        'streamSettings': streamSetting,
        'proxySettings': null,
        'sendThrough': null,
        'mux': {
          'enabled': false,
          'concurrency': 8,
        }
      };
}
