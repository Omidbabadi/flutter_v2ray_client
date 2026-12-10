import 'package:flutter_v2ray_client/url/url.dart';

/// ShadowSocks URL parser and adapter to produce V2Ray configuration pieces.
///
/// Supports legacy full-Base64 (`ss://BASE64(method:pass@host:port)#name`),
/// SIP002 Base64 userInfo (`ss://BASE64(method:pass)@host:port#name`),
/// and plain/SS-2022 (`ss://method:pass@host:port#name`) share links.
class ShadowSocksURL extends V2RayURL {
  /// Creates a ShadowSocksURL by parsing the provided ss share link string.
  ///
  /// Throws [ArgumentError] if the url does not start with `ss://` or
  /// cannot be decoded into a valid URI.
  ShadowSocksURL({required super.url}) {
    if (!url.toLowerCase().startsWith('ss://')) {
      throw ArgumentError('url is invalid');
    }

    final withoutScheme = url.substring(5);
    final hashIdx = withoutScheme.indexOf('#');
    final beforeFragment =
        hashIdx >= 0 ? withoutScheme.substring(0, hashIdx) : withoutScheme;
    final rawFragment =
        hashIdx >= 0 ? withoutScheme.substring(hashIdx + 1) : '';

    final queryIdx = beforeFragment.indexOf('?');
    final authority =
        queryIdx >= 0 ? beforeFragment.substring(0, queryIdx) : beforeFragment;
    final rawQuery =
        queryIdx >= 0 ? beforeFragment.substring(queryIdx + 1) : null;

    if (!authority.contains('@')) {
      // Legacy full-Base64 format: ss://BASE64(method:password@host:port)#remark
      final String decoded;
      try {
        decoded = V2RayURL.decodeBase64Flexible(authority);
      } catch (_) {
        throw ArgumentError('url is invalid');
      }
      final lastAt = decoded.lastIndexOf('@');
      if (lastAt <= 0) {
        throw ArgumentError('url is invalid');
      }
      final credPart = decoded.substring(0, lastAt);
      final hostPortPart = decoded.substring(lastAt + 1);
      final colonIdx = credPart.indexOf(':');
      if (colonIdx <= 0) {
        throw ArgumentError('url is invalid');
      }
      method = credPart.substring(0, colonIdx);
      password = credPart.substring(colonIdx + 1);

      final rebuilt = StringBuffer('ss://')
        ..write(hostPortPart);
      if (rawQuery != null) {
        rebuilt
          ..write('?')
          ..write(rawQuery);
      }
      if (rawFragment.isNotEmpty) {
        rebuilt
          ..write('#')
          ..write(rawFragment);
      }
      final parsed = Uri.tryParse(rebuilt.toString());
      if (parsed == null) {
        throw ArgumentError('url is invalid');
      }
      uri = parsed;
    } else {
      final temp = Uri.tryParse(url);
      if (temp == null) {
        throw ArgumentError('url is invalid');
      }
      uri = temp;
      if (uri.userInfo.isNotEmpty) {
        final decodedUserInfo = V2RayURL.safeDecodeComponent(uri.userInfo);
        final colonIdx = decodedUserInfo.indexOf(':');
        if (colonIdx > 0) {
          // Plain SIP002 / SS-2022 format: method:password@host:port
          method = decodedUserInfo.substring(0, colonIdx);
          password = decodedUserInfo.substring(colonIdx + 1);
        } else {
          // SIP002 Base64 userInfo (standard or URL-safe, with or without padding)
          try {
            final methodpass = V2RayURL.decodeBase64Flexible(decodedUserInfo);
            final idx = methodpass.indexOf(':');
            if (idx > 0) {
              method = methodpass.substring(0, idx);
              password = methodpass.substring(idx + 1);
            }
          } catch (_) {}
        }
      }
    }

    if (uri.queryParameters.isNotEmpty) {
      final sni = super.populateTransportSettings(
        transport: uri.queryParameters['type'] ?? 'tcp',
        headerType: uri.queryParameters['headerType'],
        host: uri.queryParameters['host'],
        path: uri.queryParameters['path'],
        seed: uri.queryParameters['seed'],
        quicSecurity: uri.queryParameters['quicSecurity'],
        key: uri.queryParameters['key'],
        mode: uri.queryParameters['mode'],
        serviceName: uri.queryParameters['serviceName'],
        extra: uri.queryParameters['extra'],
      );
      super.populateTlsSettings(
        streamSecurity: uri.queryParameters['security'] ?? '',
        sni: uri.queryParameters['sni'] ?? sni,
        fingerprint: uri.queryParameters['fp'] ??
            streamSetting['tlsSettings']?['fingerprint'],
        alpns: uri.queryParameters['alpn'],
        publicKey: uri.queryParameters['pbk'],
        shortId: uri.queryParameters['sid'],
        spiderX: uri.queryParameters['spx'],
        pinnedPeerCertSha256: uri.queryParameters['pcs'] ??
            uri.queryParameters['pinSHA256'],
        verifyPeerCertByName: uri.queryParameters['vcn'],
      );
    }
  }

  @override
  String get address => uri.host;

  @override
  int get port => uri.hasPort ? uri.port : super.port;

  @override
  String get remark => V2RayURL.safeDecodeFragment(uri.fragment);

  /// The parsed URI object from the ss URL.
  late final Uri uri;

  /// Encryption method extracted from the URI user info.
  String method = 'none';

  /// Password extracted from the URI user info.
  String password = '';

  @override
  Map<String, dynamic> get outbound1 => {
        'tag': 'proxy',
        'protocol': 'shadowsocks',
        'settings': {
          'vnext': null,
          'servers': [
            {
              'address': address,
              'method': method,
              'ota': false,
              'password': password,
              'port': port,
              'level': level,
              'email': null,
              'flow': null,
              'ivCheck': null,
              'users': null
            }
          ],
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
        'mux': {'enabled': false, 'concurrency': 8}
      };
}
