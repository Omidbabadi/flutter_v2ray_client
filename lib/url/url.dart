import 'dart:convert';

/// Base class for parsing and handling V2Ray URLs.
///
/// This abstract class provides common functionality for V2Ray URL parsers,
/// including configuration generation, transport settings, and TLS settings.
/// Subclasses should implement [outbound1] for specific protocol configurations.
abstract class V2RayURL {
  /// Creates a V2RayURL instance with the provided URL string.
  ///
  /// [url] is the raw V2Ray URL to be parsed by subclasses.
  V2RayURL({required this.url});

  /// The original URL string provided during construction.
  final String url;

  /// Safely decodes a URI fragment into a remark string, falling back to the raw
  /// fragment when it contains unescaped literal `%` characters.
  static String safeDecodeFragment(String fragment) {
    if (fragment.isEmpty) return '';
    final normalized =
        (!fragment.contains(' ') && !fragment.contains('%20'))
            ? fragment.replaceAll('+', '%20')
            : fragment;
    try {
      return Uri.decodeFull(normalized);
    } on ArgumentError {
      return fragment;
    }
  }

  /// Safely percent-decodes a URI component (such as `uri.userInfo`), falling
  /// back to the raw value if it contains invalid percent-escape sequences.
  static String safeDecodeComponent(String value) {
    if (value.isEmpty) return '';
    try {
      return Uri.decodeComponent(value);
    } on ArgumentError {
      return value;
    }
  }

  /// Decodes standard or URL-safe Base64 (with or without padding and whitespace)
  /// into a UTF-8 string.
  static String decodeBase64Flexible(String input) {
    var normalized = input
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/')
        .replaceAll('=', '');
    final rem = normalized.length % 4;
    if (rem > 0) {
      normalized += '=' * (4 - rem);
    }
    return utf8.decode(base64Decode(normalized));
  }

  /// The security method for the connection (default: 'auto').
  String get security => 'auto';

  /// The user level for the connection (default: 8).
  int get level => 8;

  /// The default port for the connection (default: 443).
  int get port => 443;

  /// The network protocol (default: 'tcp').
  String get network => 'tcp';

  /// The server address (default: empty string).
  String get address => '';

  /// The remark or description (default: empty string).
  String get remark => '';

  /// Inbound configuration for the proxy.
  Map<String, dynamic> inbound = {
    'tag': 'in_proxy',
    'port': 10807,
    'protocol': 'socks',
    'listen': '127.0.0.1',
    'settings': {
      'auth': 'noauth',
      'udp': true,
      'userLevel': 8,
      'address': null,
      'port': null,
      'network': null
    },
    'sniffing': {'enabled': false, 'destOverride': null, 'metadataOnly': null},
    'streamSettings': null,
    'allocate': null
  };

  /// Log configuration.
  Map<String, dynamic> log = {
    'access': '',
    'error': '',
    'loglevel': 'error',
    'dnsLog': false,
  };

  /// Abstract getter for the primary outbound configuration.
  /// Subclasses must implement this to provide protocol-specific outbound settings.
  Map<String, dynamic> get outbound1;

  /// Secondary outbound configuration for direct connections.
  Map<String, dynamic> outbound2 = {
    'tag': 'direct',
    'protocol': 'freedom',
    'settings': {
      'vnext': null,
      'servers': null,
      'response': null,
      'network': null,
      'address': null,
      'port': null,
      'redirect': null,
      'userLevel': null,
      'inboundTag': null,
      'secretKey': null,
      'peers': null
    },
    'streamSettings': {
      'sockopt': {
        'domainStrategy': 'UseIP',
      },
    },
    'proxySettings': null,
    'sendThrough': null,
    'mux': null
  };

  /// Tertiary outbound configuration for blocking connections.
  Map<String, dynamic> outbound3 = {
    'tag': 'blackhole',
    'protocol': 'blackhole',
    'settings': {
      'vnext': null,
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
    'streamSettings': null,
    'proxySettings': null,
    'sendThrough': null,
    'mux': null
  };

  /// DNS configuration.
  ///
  /// Remote DoH, resolved through the proxy (the native layer routes the
  /// `dns` tag to the proxy outbound, like v2rayNG). The DoH hostnames are
  /// pinned in `hosts` so they never need a plain DNS lookup first.
  Map<String, dynamic> dns = {
    'hosts': {
      'cloudflare-dns.com': ['104.16.248.249', '104.16.249.249'],
      'dns.google': ['8.8.8.8', '8.8.4.4'],
    },
    'servers': [
      'https://cloudflare-dns.com/dns-query',
      'https://dns.google/dns-query',
    ],
    'queryStrategy': 'UseIPv4',
    'tag': 'dns',
  };

  /// Routing configuration.
  Map<String, dynamic> routing = {
    'domainStrategy': 'UseIp',
    'domainMatcher': null,
    'rules': [],
    'balancers': []
  };

  /// Complete V2Ray configuration combining all settings.
  Map<String, dynamic> get fullConfiguration => {
        'log': log,
        'inbounds': [inbound],
        'outbounds': [outbound1, outbound2, outbound3],
        'dns': dns,
        'routing': routing,
      };

  /// Generates the full V2Ray configuration as a formatted JSON string.
  ///
  /// [indent] specifies the number of spaces for indentation (default: 2).
  /// Returns a JSON-encoded string of the complete configuration.
  String getFullConfiguration({int indent = 2}) {
    return JsonEncoder.withIndent(' ' * indent).convert(
      removeNulls(
        Map.from(fullConfiguration),
      ),
    );
  }

  /// Stream settings for the connection.
  late Map<String, dynamic> streamSetting = {
    'network': network,
    'security': '',
    'tcpSettings': null,
    'kcpSettings': null,
    'wsSettings': null,
    'httpSettings': null,
    'tlsSettings': null,
    'quicSettings': null,
    'realitySettings': null,
    'grpcSettings': null,
    'xhttpSettings': null,
    'httpupgradeSettings': null,
    'dsSettings': null,
    'sockopt': null
  };

  /// Populates the stream settings based on transport parameters.
  ///
  /// [transport] specifies the transport protocol (e.g., 'tcp', 'ws').
  /// [headerType] is the header type for the transport.
  /// [host] is the host for the connection.
  /// [path] is the path for the connection.
  /// [seed] is the seed for kcp transport.
  /// [quicSecurity] is the security for quic transport.
  /// [key] is the key for quic transport.
  /// [mode] is the mode for grpc transport.
  /// [serviceName] is the service name for grpc transport.
  /// Returns the server name indicator (SNI) if available.
  String populateTransportSettings({
    required String transport,
    required String? headerType,
    required String? host,
    required String? path,
    required String? seed,
    required String? quicSecurity,
    required String? key,
    required String? mode,
    required String? serviceName,
    String? extra,
  }) {
    var sni = '';
    streamSetting['network'] = transport;
    if (transport == 'tcp') {
      streamSetting['tcpSettings'] = {
        'header': <String, dynamic>{'type': 'none', 'request': null},
        'acceptProxyProtocol': null
      };
      if (headerType == 'http') {
        streamSetting['tcpSettings']['header']['type'] = 'http';
        if ((host != null && host.isNotEmpty) ||
            (path != null && path.isNotEmpty)) {
          final hosts = (host != null && host.isNotEmpty)
              ? host.split(',')
              : <String>[];
          streamSetting['tcpSettings']['header']['request'] = {
            'path': (path == null || path.isEmpty) ? ['/'] : path.split(','),
            'headers': {
              'Host': hosts,
              'User-Agent': [
                'Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/53.0.2785.143 Safari/537.36',
                'Mozilla/5.0 (iPhone; CPU iPhone OS 10_0_2 like Mac OS X) AppleWebKit/601.1 (KHTML, like Gecko) CriOS/53.0.2785.109 Mobile/14A456 Safari/601.1.46',
              ],
              'Accept-Encoding': [
                'gzip, deflate',
              ],
              'Connection': [
                'keep-alive',
              ],
              'Pragma': 'no-cache',
            },
            'version': '1.1',
            'method': 'GET',
          };
          sni = hosts.isNotEmpty ? hosts[0] : sni;
        }
      } else {
        streamSetting['tcpSettings']['header']['type'] = 'none';
        sni = (host != null && host.isNotEmpty) ? host : '';
      }
    } else if (transport == 'kcp') {
      streamSetting['kcpSettings'] = {
        'mtu': 1350,
        'tti': 50,
        'uplinkCapacity': 12,
        'downlinkCapacity': 100,
        'congestion': false,
        'readBufferSize': 1,
        'writeBufferSize': 1,
        'header': {
          'type': headerType ?? 'none',
        },
        'seed': (seed == null || seed == '') ? null : seed,
      };
    } else if (transport == 'ws') {
      streamSetting['wsSettings'] = {
        'path': (path == null || path.isEmpty) ? '/' : path,
        'headers': {'Host': host ?? ''},
        'maxEarlyData': null,
        'useBrowserForwarding': null,
        'acceptProxyProtocol': null,
      };
      sni = streamSetting['wsSettings']['headers']['Host'];
    } else if (transport == 'h2' || transport == 'http') {
      streamSetting['network'] = 'h2';
      final hosts = (host != null && host.isNotEmpty)
          ? host.split(',')
          : <String>[];
      streamSetting['httpSettings'] = {
        'host': hosts,
        'path': (path == null || path.isEmpty) ? '/' : path,
      };
      sni = hosts.isNotEmpty ? hosts[0] : sni;
    } else if (transport == 'quic') {
      streamSetting['quicSettings'] = {
        'security': quicSecurity ?? 'none',
        'key': key ?? '',
        'header': {'type': headerType ?? 'none'},
      };
    } else if (transport == 'grpc') {
      streamSetting['grpcSettings'] = {
        'serviceName': serviceName ?? '',
        'multiMode': mode == 'multi',
      };
      sni = host ?? '';
    } else if (transport == 'xhttp' || transport == 'splithttp') {
      // Xray uses the "xhttp" network name (splithttp is the legacy alias).
      streamSetting['network'] = 'xhttp';
      dynamic extraObject;
      if (extra != null && extra.isNotEmpty) {
        try {
          extraObject = jsonDecode(extra);
        } catch (_) {
          extraObject = null;
        }
      }
      streamSetting['xhttpSettings'] = {
        'path': (path == null || path.isEmpty) ? '/' : path,
        'host': host ?? '',
        'mode': (mode == null || mode.isEmpty) ? 'auto' : mode,
        'extra': extraObject,
      };
      sni = host ?? '';
    } else if (transport == 'httpupgrade') {
      streamSetting['httpupgradeSettings'] = {
        'path': (path == null || path.isEmpty) ? '/' : path,
        'host': host ?? '',
      };
      sni = host ?? '';
    }
    return sni;
  }

  /// Populates the TLS/reality settings for the connection.
  ///
  /// [streamSecurity] specifies the security method ('tls' or 'reality').
  /// [sni] is the server name indicator.
  /// [fingerprint] is the fingerprint for TLS.
  /// [alpns] are the application layer protocol negotiation strings.
  /// [publicKey] is the public key for reality.
  /// [shortId] is the short ID for reality.
  /// [spiderX] is the spiderX for reality.
  /// [pinnedPeerCertSha256] certificate SHA-256 pin(s), share-link `pcs`.
  /// [verifyPeerCertByName] cert name(s) to verify, share-link `vcn`.
  void populateTlsSettings({
    required String? streamSecurity,
    required String? sni,
    required String? fingerprint,
    required String? alpns,
    required String? publicKey,
    required String? shortId,
    required String? spiderX,
    String? pinnedPeerCertSha256,
    String? verifyPeerCertByName,
  }) {
    streamSetting['security'] = streamSecurity;
    final pin = (pinnedPeerCertSha256 == null || pinnedPeerCertSha256.isEmpty)
        ? null
        : pinnedPeerCertSha256;
    final vcn = (verifyPeerCertByName == null || verifyPeerCertByName.isEmpty)
        ? null
        : verifyPeerCertByName;
    if (streamSecurity == 'tls') {
      streamSetting['realitySettings'] = null;
      streamSetting['tlsSettings'] = <String, dynamic>{
        'serverName': sni,
        'alpn': (alpns == null || alpns.isEmpty) ? null : alpns.split(','),
        'minVersion': null,
        'maxVersion': null,
        'preferServerCipherSuites': null,
        'cipherSuites': null,
        'fingerprint': fingerprint,
        'certificates': null,
        'disableSystemRoot': null,
        'enableSessionResumption': null,
        'pinnedPeerCertSha256': pin,
        'verifyPeerCertByName': vcn,
      };
    } else if (streamSecurity == 'reality') {
      streamSetting['tlsSettings'] = null;
      streamSetting['realitySettings'] = <String, dynamic>{
        'serverName': sni,
        'fingerprint': fingerprint,
        'show': false,
        'publicKey': publicKey,
        'shortId': shortId,
        'spiderX': spiderX,
      };
    }
  }

  /// Recursively removes null values from a data structure.
  ///
  /// [params] is the input data structure (Map, List, or primitive).
  /// Returns a cleaned version of [params] with all null values removed.
  /// If the result is empty, returns null.
  dynamic removeNulls(dynamic params) {
    if (params is Map) {
      final map = {};
      params.forEach((key, value) {
        final value0 = removeNulls(value);
        if (value0 != null) {
          map[key] = value0;
        }
      });
      if (map.isNotEmpty) {
        return map;
      }
    } else if (params is List) {
      final list = [];
      for (final val in params) {
        final value = removeNulls(val);
        if (value != null) {
          list.add(value);
        }
      }
      if (list.isNotEmpty) return list;
    } else if (params != null) {
      return params;
    }
    return null;
  }
}
