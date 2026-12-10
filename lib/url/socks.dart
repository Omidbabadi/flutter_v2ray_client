import 'package:flutter_v2ray_client/url/url.dart';

/// Socks URL parser and adapter to produce V2Ray configuration pieces.
///
/// It parses a `socks://` share link into structured fields and exposes
/// outbound and stream settings compatible with the V2Ray core.
class SocksURL extends V2RayURL {
  /// Creates a SocksURL by parsing the provided socks share link string.
  ///
  /// Throws [ArgumentError] if the url does not start with `socks://` or
  /// cannot be decoded into a valid URI.
  SocksURL({required super.url}) {
    if (!url.toLowerCase().startsWith('socks://')) {
      throw ArgumentError('url is invalid');
    }
    final temp = Uri.tryParse(url);
    if (temp == null) {
      throw ArgumentError('url is invalid');
    }
    uri = temp;
    if (uri.userInfo.isNotEmpty) {
      final decodedUserInfo = V2RayURL.safeDecodeComponent(uri.userInfo);
      final colonIdx = decodedUserInfo.indexOf(':');
      if (colonIdx >= 0) {
        username = decodedUserInfo.substring(0, colonIdx);
        password = decodedUserInfo.substring(colonIdx + 1);
      } else {
        try {
          final userpass = V2RayURL.decodeBase64Flexible(decodedUserInfo);
          final idx = userpass.indexOf(':');
          if (idx >= 0) {
            username = userpass.substring(0, idx);
            password = userpass.substring(idx + 1);
          } else {
            username = userpass;
            password = '';
          }
        } catch (_) {
          username = decodedUserInfo;
          password = '';
        }
      }
    } else {
      username = null;
      password = null;
    }
  }

  /// Username extracted from the URI user info (plain or base64 decoded).
  late final String? username;

  /// Password extracted from the URI user info (plain or base64 decoded).
  late final String? password;

  /// The parsed URI object from the socks URL.
  late final Uri uri;

  /// Server address extracted from the URI host.
  @override
  String get address => uri.host;

  /// Server port parsed from the URI. Falls back to [super.port] if absent.
  @override
  int get port => uri.hasPort ? uri.port : super.port;

  /// Human-readable remark decoded from the URI fragment.
  @override
  String get remark => V2RayURL.safeDecodeFragment(uri.fragment);

  /// Outbound configuration map for the socks protocol used by V2Ray core.
  @override
  Map<String, dynamic> get outbound1 {
    final server = <String, dynamic>{
      'address': address,
      'level': level,
      'port': port,
    };
    final hasAuth = (username != null && username!.isNotEmpty) ||
        (password != null && password!.isNotEmpty);
    if (hasAuth) {
      server['users'] = [
        {'level': level, 'user': username ?? '', 'pass': password ?? ''}
      ];
    }
    return {
      'protocol': 'socks',
      'settings': {
        'servers': [server]
      },
      'streamSettings': streamSetting,
      'tag': 'proxy',
      'mux': {'concurrency': 8, 'enabled': false},
    };
  }
}
