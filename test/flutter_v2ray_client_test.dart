import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_v2ray_client/flutter_v2ray.dart';
import 'package:flutter_v2ray_client/url/hysteria.dart';
import 'package:flutter_v2ray_client/url/shadowsocks.dart';
import 'package:flutter_v2ray_client/url/socks.dart';
import 'package:flutter_v2ray_client/url/trojan.dart';
import 'package:flutter_v2ray_client/url/vless.dart';
import 'package:flutter_v2ray_client/url/vmess.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel('flutter_v2ray_client');

  group('V2ray URL Parsing Tests', () {
    test('should parse vmess URL correctly including uppercase scheme', () {
      const vmessUrl =
          'VMESS://eyJ2IjoiMiIsInBzIjoiVGVzdCBTZXJ2ZXIiLCJhZGQiOiIxMC4wLjAuMSIsInBvcnQiOiI0NDMiLCJpZCI6IjEyMzQ1Njc4LWFiY2QtMTIzNC1hYmNkLTEyMzQ1Njc4YWJjZCIsImFpZCI6IjAiLCJuZXQiOiJ0Y3AiLCJ0eXBlIjoibm9uZSIsImhvc3QiOiIiLCJwYXRoIjoiIiwidGxzIjoiIn0=';

      final parsed = V2ray.parseFromURL(vmessUrl);
      expect(parsed, isA<VmessURL>());
      expect(parsed.remark, equals('Test Server'));
      expect(parsed.address, equals('10.0.0.1'));
      expect(parsed.port, equals(443));
    });

    test('should handle vmess missing net, null ps, URL-safe base64, whitespace, and xhttp extra', () {
      final payload = jsonEncode({
        'v': '2',
        'ps': null,
        'add': 'example.com',
        'port': 8443,
        'id': '12345678-abcd-1234-abcd-12345678abcd',
        'aid': 0,
        'net': 'xhttp',
        'path': '/x',
        'host': 'cdn.example.com',
        'extra': '{"noGRPCHeader":true}',
      });
      final urlSafe = base64Url.encode(utf8.encode(payload)).replaceAll('=', '');
      final parsed = V2ray.parseFromURL('vmess:// $urlSafe \n') as VmessURL;
      expect(parsed.remark, equals(''));
      expect(parsed.address, equals('example.com'));
      expect(parsed.port, equals(8443));
      expect(parsed.streamSetting['network'], equals('xhttp'));
      expect(parsed.streamSetting['xhttpSettings']['extra'],
          equals({'noGRPCHeader': true}));

      final minimalPayload = base64Encode(utf8.encode(jsonEncode({
        'add': '1.2.3.4',
        'port': '443',
        'id': 'uuid-1',
      })));
      final minimal = V2ray.parseFromURL('vmess://$minimalPayload');
      expect(minimal.remark, equals(''));
      expect(minimal.streamSetting['network'], equals('tcp'));
    });

    test('should parse vless URL with percent-decoded userInfo and literal % in remark', () {
      const vlessUrl =
          'VLESS://user%2Bid@10.0.0.1:443?type=tcp&security=tls&sni=example.com#50% off + Fast';

      final parsed = V2ray.parseFromURL(vlessUrl) as VlessURL;
      expect(parsed.address, equals('10.0.0.1'));
      expect(parsed.port, equals(443));
      expect(parsed.remark, equals('50% off + Fast'));
      final user = parsed.outbound1['settings']['vnext'][0]['users'][0];
      expect(user['id'], equals('user+id'));
    });

    test('should use String "/" for ws default path and httpSettings for h2', () {
      const wsUrl =
          'vless://12345678-abcd-1234-abcd-12345678abcd@10.0.0.1:443?type=ws&security=tls&host=ws.example.com#WS';
      final wsParsed = V2ray.parseFromURL(wsUrl);
      expect(wsParsed.streamSetting['wsSettings']['path'], equals('/'));
      expect(wsParsed.streamSetting['wsSettings']['path'], isA<String>());

      const h2Url =
          'vless://12345678-abcd-1234-abcd-12345678abcd@10.0.0.1:443?type=h2&host=a.example.com,b.example.com#H2';
      final h2Parsed = V2ray.parseFromURL(h2Url);
      expect(h2Parsed.streamSetting['httpSettings'], isNotNull);
      expect(h2Parsed.streamSetting.containsKey('h2Setting'), isFalse);
      expect(h2Parsed.streamSetting['httpSettings']['host'],
          equals(['a.example.com', 'b.example.com']));
      expect(h2Parsed.streamSetting['httpSettings']['path'], equals('/'));

      const tcpHttpUrl =
          'vless://12345678-abcd-1234-abcd-12345678abcd@10.0.0.1:80?type=tcp&headerType=http#TCPHTTP';
      final tcpHttpParsed = V2ray.parseFromURL(tcpHttpUrl);
      expect(
        tcpHttpParsed.streamSetting['tcpSettings']['header']['request'],
        isNull,
      );
    });

    test('should parse trojan URL with default sni equal to address and percent-decoded password', () {
      const trojanNoQuery = 'TROJAN://p%40ss%2Fword@trojan.example.com:443#Trojan%20Node';
      final parsed = V2ray.parseFromURL(trojanNoQuery) as TrojanURL;
      expect(parsed.address, equals('trojan.example.com'));
      expect(parsed.port, equals(443));
      expect(parsed.remark, equals('Trojan Node'));
      expect(parsed.outbound1['settings']['servers'][0]['password'],
          equals('p@ss/word'));
      expect(parsed.streamSetting['tlsSettings']['serverName'],
          equals('trojan.example.com'));

      const trojanWithQuery =
          'trojan://secret@trojan.example.com:443?type=tcp&security=tls#NoSNI';
      final parsedWithQuery = V2ray.parseFromURL(trojanWithQuery);
      expect(parsedWithQuery.streamSetting['tlsSettings']['serverName'],
          equals('trojan.example.com'));
    });

    test('should parse shadowsocks legacy full-base64, SIP002 base64, and SS-2022 plain', () {
      // Legacy full-base64: ss://BASE64(method:pass@host:port)#name
      final legacyB64 =
          base64Encode(utf8.encode('aes-256-gcm:my:secret@192.168.1.10:8388'));
      final legacy =
          V2ray.parseFromURL('SS://$legacyB64#Legacy%20SS') as ShadowSocksURL;
      expect(legacy.method, equals('aes-256-gcm'));
      expect(legacy.password, equals('my:secret'));
      expect(legacy.address, equals('192.168.1.10'));
      expect(legacy.port, equals(8388));
      expect(legacy.remark, equals('Legacy SS'));

      // SIP002 URL-safe base64 with %3D padding
      final sip002User =
          '${base64Url.encode(utf8.encode('chacha20-ietf-poly1305:pass123')).replaceAll('=', '')}%3D';
      final sip002 = V2ray.parseFromURL(
          'ss://$sip002User@ss.example.com:443#SIP002') as ShadowSocksURL;
      expect(sip002.method, equals('chacha20-ietf-poly1305'));
      expect(sip002.password, equals('pass123'));
      expect(sip002.address, equals('ss.example.com'));
      expect(sip002.port, equals(443));

      // SS-2022 plain method:password
      const ss2022Url =
          'ss://2022-blake3-aes-128-gcm:key1%2Fabc%3D%3D:key2@ss2022.example.com:8388#SS2022';
      final ss2022 = V2ray.parseFromURL(ss2022Url) as ShadowSocksURL;
      expect(ss2022.method, equals('2022-blake3-aes-128-gcm'));
      expect(ss2022.password, equals('key1/abc==:key2'));
      expect(ss2022.address, equals('ss2022.example.com'));
      expect(ss2022.port, equals(8388));
    });

    test('should parse socks URL with auth and omit users when no auth', () {
      final b64User = base64Encode(utf8.encode('alice:p@ss')).replaceAll('=', '');
      final withAuth =
          V2ray.parseFromURL('SOCKS://$b64User@127.0.0.1:1080#SocksAuth')
              as SocksURL;
      expect(withAuth.username, equals('alice'));
      expect(withAuth.password, equals('p@ss'));
      final authServer = withAuth.outbound1['settings']['servers'][0] as Map;
      expect(authServer['users'], isNotNull);
      expect(authServer['users'][0]['user'], equals('alice'));

      final plainAuth =
          V2ray.parseFromURL('socks://bob:secret@127.0.0.1:1080#Plain')
              as SocksURL;
      expect(plainAuth.username, equals('bob'));
      expect(plainAuth.password, equals('secret'));

      final noAuth =
          V2ray.parseFromURL('socks://127.0.0.1:1080#NoAuth') as SocksURL;
      expect(noAuth.username, isNull);
      final noAuthServer = noAuth.outbound1['settings']['servers'][0] as Map;
      expect(noAuthServer.containsKey('users'), isFalse);
    });

    test('should parse hysteria2 URL with obfs, obfs-password, alpn, mport, peer, and decoded auth', () {
      const hy2Url =
          'HY2://my%3Apass@hy.example.com:443?obfs=salamander&obfs-password=salamSecret&alpn=h3,h2&mport=20000-30000&peer=sni.example.com#Hy2%20Node';
      final parsed = V2ray.parseFromURL(hy2Url) as HysteriaURL;
      expect(parsed.version, equals(2));
      expect(parsed.auth, equals('my:pass'));
      expect(parsed.address, equals('hy.example.com'));
      expect(parsed.port, equals(443));
      expect(parsed.remark, equals('Hy2 Node'));
      expect(parsed.obfs, equals('salamander'));
      expect(parsed.obfsPassword, equals('salamSecret'));
      expect(parsed.mport, equals('20000-30000'));
      expect(parsed.alpn, equals(['h3', 'h2']));

      final outbound = parsed.outbound1;
      expect(outbound['streamSettings']['tlsSettings']['serverName'],
          equals('sni.example.com'));
      expect(outbound['streamSettings']['tlsSettings']['alpn'],
          equals(['h3', 'h2']));
      expect(outbound['streamSettings']['hysteriaSettings']['udphop'],
          equals({'port': '20000-30000'}));
      expect(outbound['streamSettings']['finalmask'], isNotNull);
    });

    test('should throw ArgumentError for invalid or unsupported URL', () {
      expect(() => V2ray.parseFromURL('invalid://url'), throwsArgumentError);
      expect(() => V2ray.parseFromURL('unsupported://example.com'),
          throwsArgumentError);
      expect(() => V2ray.parseFromURL('not-a-url'), throwsArgumentError);
    });
  });

  group('Model Tests', () {
    test('V2RayServiceState.fromMap parses running, stopReason, traffic, and stoppedAt', () {
      final state = V2RayServiceState.fromMap({
        'running': false,
        'stopReason': V2RayServiceState.trafficLimitReached,
        'upload': 1024,
        'download': 2048,
        'stoppedAt': 1700000000000,
      });
      expect(state.isRunning, isFalse);
      expect(state.isTrafficLimitReached, isTrue);
      expect(state.upload, equals(1024));
      expect(state.download, equals(2048));
      expect(
        state.stoppedAt,
        equals(DateTime.fromMillisecondsSinceEpoch(1700000000000)),
      );

      final empty = V2RayServiceState.fromMap({'running': true});
      expect(empty.isRunning, isTrue);
      expect(empty.isTrafficLimitReached, isFalse);
      expect(empty.stoppedAt, isNull);
    });

    test('V2RayStatus defaults and isTrafficLimitReached', () {
      final defaultStatus = V2RayStatus();
      expect(defaultStatus.duration, equals('00:00:00'));
      expect(defaultStatus.state, equals('DISCONNECTED'));
      expect(defaultStatus.isTrafficLimitReached, isFalse);

      final limited = V2RayStatus(
        state: 'DISCONNECTED',
        stopReason: V2RayStatus.trafficLimitReached,
      );
      expect(limited.isTrafficLimitReached, isTrue);
    });
  });

  group('V2ray Configuration Validation & MethodChannel Tests', () {
    late V2ray v2ray;
    final recordedCalls = <MethodCall>[];

    setUp(() {
      recordedCalls.clear();
      v2ray = V2ray(onStatusChanged: (_) {});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (MethodCall call) async {
        recordedCalls.add(call);
        switch (call.method) {
          case 'getServerDelay':
            return 42;
          case 'getConnectedServerDelay':
            return 25;
          case 'getCoreVersion':
            return 'Xray 26.9.9';
          case 'requestPermission':
            return true;
          default:
            return null;
        }
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, null);
    });

    test('should validate valid JSON config and forward allowedApplications & excludeSelf', () async {
      const validConfig = '{"inbounds": [], "outbounds": []}';

      await v2ray.startV2Ray(
        remark: 'Test',
        config: validConfig,
        allowedApplications: const ['com.example.browser'],
        excludeSelf: false,
        proxyOnly: false,
      );

      expect(recordedCalls.length, equals(1));
      final args = recordedCalls.first.arguments as Map<dynamic, dynamic>;
      expect(args['allowed_apps'], equals(['com.example.browser']));
      expect(args['exclude_self'], isFalse);
    });

    test('should throw ArgumentError for invalid or non-object JSON config', () async {
      await expectLater(
        v2ray.startV2Ray(
          remark: 'Test',
          config: 'invalid json',
          proxyOnly: true,
        ),
        throwsArgumentError,
      );

      await expectLater(
        v2ray.startV2Ray(
          remark: 'Test',
          config: '[1, 2, 3]',
          proxyOnly: true,
        ),
        throwsArgumentError,
      );
    });

    test('should validate server delay with valid JSON config', () async {
      const validConfig = '{"inbounds": [], "outbounds": []}';
      final delay = await v2ray.getServerDelay(config: validConfig);
      expect(delay, equals(42));
    });

    test('should throw ArgumentError for server delay with invalid JSON config', () async {
      await expectLater(
        v2ray.getServerDelay(config: 'invalid json'),
        throwsArgumentError,
      );
      await expectLater(
        v2ray.getServerDelay(config: '"just a string"'),
        throwsArgumentError,
      );
    });
  });
}
