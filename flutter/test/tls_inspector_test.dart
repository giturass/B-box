import 'dart:async';
import 'dart:io';

import 'package:b_box_ui/common/tls_inspector.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TLS inspector helpers', () {
    test('formatHexFingerprint formats hex byte pairs and preserves malformed values', () {
      expect(formatHexFingerprint('a1b2c3d4'), 'A1:B2:C3:D4');
      expect(formatHexFingerprint('aa:bb'), 'AA:BB');
      expect(formatHexFingerprint('abc'), 'abc');
      expect(formatHexFingerprint(''), '');
    });

    test('parseTlsInspection computes validity states, summary badge, and copy text', () {
      expect(parseTlsInspection(null), isNull);
      expect(parseTlsInspection({}), isNull);

      final now = DateTime.utc(2026, 6, 1);
      final parsed = parseTlsInspection({
        'serverName': 'api.example.test',
        'upstreamServerName': 'origin.example.test',
        'clientVersion': 'TLS 1.3',
        'clientCipherSuite': 'TLS_AES_128_GCM_SHA256',
        'alpn': 'h2',
        'upstreamVersion': 'TLS 1.3',
        'upstreamCipherSuite': 'TLS_AES_256_GCM_SHA384',
        'upstreamALPN': 'h2',
        'upstreamCertificate': '0123456789abcdef',
        'upstreamCertificateInfo': {
          'subject': 'CN=api.example.test,O=Example Corp',
          'issuer': 'CN=Example Root CA',
          'serialNumber': '1A2B3C',
          'notBefore': DateTime.utc(2026, 1, 1).millisecondsSinceEpoch,
          'notAfter': DateTime.utc(2026, 6, 15).millisecondsSinceEpoch,
          'dnsNames': ['api.example.test', '*.example.test'],
          'ipAddresses': ['192.0.2.10'],
          'signatureAlgorithm': 'ECDSA-SHA256',
          'publicKeyAlgorithm': 'ECDSA',
          'chainLength': 2,
        },
      })!;

      expect(parsed.summaryBadge, 'TLS 1.3 · h2 · api.example.test');
      expect(parsed.formattedFingerprint, '01:23:45:67:89:AB:CD:EF');
      expect(parsed.allSans, ['api.example.test', '*.example.test', '192.0.2.10']);
      expect(parsed.validity(now: now), CertificateValidity.expiringSoon);
      expect(parsed.validity(now: DateTime.utc(2025, 12, 1)), CertificateValidity.notYetValid);
      expect(parsed.validity(now: DateTime.utc(2026, 7, 1)), CertificateValidity.expired);
      expect(parsed.validity(now: DateTime.utc(2026, 2, 1)), CertificateValidity.valid);

      final copy = parsed.toCopyText();
      expect(copy, contains('SNI: api.example.test'));
      expect(copy, contains('Upstream SNI: origin.example.test'));
      expect(copy, contains('SHA-256: 01:23:45:67:89:AB:CD:EF'));
      expect(copy, contains('SAN: api.example.test, *.example.test, 192.0.2.10'));
    });

    test('parseTlsInspection handles legacy records without upstreamCertificateInfo', () {
      final legacy = parseTlsInspection({
        'serverName': 'legacy.test',
        'clientVersion': 'TLS 1.2',
        'upstreamVersion': 'TLS 1.2',
        'alpn': 'http/1.1',
        'upstreamCertificate': 'aabbccdd',
      })!;
      expect(legacy.hasCertificate, isTrue);
      expect(legacy.validity(), CertificateValidity.unknown);
      expect(legacy.upstreamAlpnKnown, isFalse);
      expect(legacy.formattedFingerprint, 'AA:BB:CC:DD');
    });
  });

  group('TLS inspector widget in RequestDetailPage', () {
    late BoxController box;
    late StreamController<dynamic> events;
    String? copied;

    setUpAll(() async {
      final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
      await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
    });

    Future<void> mountDetail(WidgetTester tester, Map<String, dynamic> detail) async {
      copied = null;
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(420, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const channel = MethodChannel('test.tls_inspector');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'preferences': {'theme': 'light'},
            'profiles': [{'id': 1, 'name': 'Default'}],
            'dashboard': {'status': 'Started', 'selectedProfileId': 1},
          };
        }
        if (call.method == 'capture.detail') return detail;
        return null;
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });

      events = StreamController<dynamic>.broadcast();
      box = BoxController(channel: channel, events: events.stream);
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      openPage(
        tester.element(find.byType(HomePage, skipOffstage: false)),
        RequestDetailPage(id: detail['id'].toString()),
      );
      await tester.pumpAndSettle();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await events.close();
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
    }

    testWidgets('opens TLS and certificate inspector and copies report and SANs', (tester) async {
      final now = DateTime.now();
      await mountDetail(tester, {
        'id': 'https-1',
        'complete': true,
        'durationMs': 42,
        'metadata': {
          'host': 'api.example.test',
          'tls': {
            'serverName': 'api.example.test',
            'upstreamServerName': 'origin.example.test',
            'clientVersion': 'TLS 1.3',
            'clientCipherSuite': 'TLS_AES_128_GCM_SHA256',
            'alpn': 'h2',
            'upstreamVersion': 'TLS 1.3',
            'upstreamCipherSuite': 'TLS_AES_256_GCM_SHA384',
            'upstreamALPN': 'h2',
            'upstreamCertificate': 'deadbeef01020304',
            'upstreamCertificateInfo': {
              'subject': 'CN=api.example.test,O=Example Corp',
              'issuer': 'CN=Example Root CA',
              'serialNumber': 'ABCDEF12',
              'notBefore': now.subtract(const Duration(days: 10)).millisecondsSinceEpoch,
              'notAfter': now.add(const Duration(days: 180)).millisecondsSinceEpoch,
              'dnsNames': ['api.example.test', '*.example.test'],
              'ipAddresses': ['192.0.2.10'],
              'signatureAlgorithm': 'ECDSA-SHA256',
              'publicKeyAlgorithm': 'ECDSA',
              'chainLength': 2,
            },
          },
        },
        'request': {'url': 'https://api.example.test/v1/health', 'method': 'GET', 'protocol': 'HTTP/2.0', 'bodyComplete': true},
        'response': {'status': 200, 'bodyComplete': true},
      });

      expect(find.byKey(const ValueKey('detail-part-TLS')), findsNothing);
      final scrollable = find.descendant(of: find.byType(RequestDetailPage), matching: find.byType(Scrollable)).first;
      final viewTls = find.byKey(const ValueKey('view-tls-details'));
      await tester.scrollUntilVisible(viewTls, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
      expect(find.text('TLS 1.3 · h2 · api.example.test'), findsOneWidget);
      await tester.tap(viewTls);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('tls-handshake-section')), findsOneWidget);
      expect(find.text('TLS_AES_256_GCM_SHA384'), findsOneWidget);

      final copyReport = find.byKey(const ValueKey('tls-copy-report'));
      await tester.scrollUntilVisible(copyReport, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
      await tester.tap(copyReport);
      await tester.pumpAndSettle();
      expect(copied, contains('SNI: api.example.test'));
      expect(copied, contains('SHA-256: DE:AD:BE:EF:01:02:03:04'));

      final certSection = find.byKey(const ValueKey('tls-cert-section'));
      await tester.scrollUntilVisible(certSection, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
      expect(certSection, findsOneWidget);
      expect(find.text('Valid'), findsOneWidget);

      final sha = find.text('DE:AD:BE:EF:01:02:03:04');
      await tester.scrollUntilVisible(sha, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
      expect(sha, findsOneWidget);

      final sanSection = find.byKey(const ValueKey('tls-san-section'));
      await tester.scrollUntilVisible(sanSection, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
      expect(sanSection, findsOneWidget);

      final san = find.text('*.example.test');
      await tester.scrollUntilVisible(san, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
      await tester.tap(san);
      await tester.pumpAndSettle();
      expect(copied, '*.example.test');
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('detail-part-Response')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tls-handshake-section')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('hides TLS inspector for plaintext HTTP requests without metadata.tls', (tester) async {
      await mountDetail(tester, {
        'id': 'http-1',
        'complete': true,
        'metadata': {'host': 'plain.example.test'},
        'request': {'url': 'http://plain.example.test/', 'method': 'GET', 'protocol': 'HTTP/1.1', 'bodyComplete': true},
        'response': {'status': 200, 'bodyComplete': true},
      });
      expect(find.byKey(const ValueKey('view-tls-details')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
