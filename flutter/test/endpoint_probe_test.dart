import 'dart:async';
import 'dart:io';

import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/dns_lookup.dart';
import 'package:b_box_ui/pages/endpoint_probe.dart';
import 'package:b_box_ui/pages/route_match.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late StreamController<dynamic> events;
  final calls = <(String, Map<String, dynamic>)>[];
  String? copiedText;
  Object? nextProbeResponse;

  setUpAll(() async {
    final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
    await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
  });

  Future<void> mount(
    WidgetTester tester, {
    String status = 'Started',
    bool remote = false,
    EndpointProbePage page = const EndpointProbePage(),
  }) async {
    calls.clear();
    copiedText = null;
    nextProbeResponse = null;

    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const channel = MethodChannel('test.endpoint_probe');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copiedText = (call.arguments as Map)['text']?.toString();
      }
      return null;
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments is Map ? Map<String, dynamic>.from(call.arguments as Map) : <String, dynamic>{};
      calls.add((call.method, args));
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'preferences': {'theme': 'light'},
          'profiles': [{'id': 1, 'name': 'Default'}],
          'dashboard': {
            'status': status,
            'selectedProfileId': 1,
            if (remote) 'remote': 'Remote Box',
            if (remote) 'remoteConnected': true,
          },
        };
      }
      if (call.method == 'diagnostics.endpointProbe') {
        if (nextProbeResponse is Exception) throw nextProbeResponse!;
        return nextProbeResponse;
      }
      if (call.method == 'diagnostics.dnsTransports') {
        return {'transports': const []};
      }
      return null;
    });

    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: channel, events: events.stream);
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    openPage(tester.element(find.byType(HomePage, skipOffstage: false)), page);
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
  }

  Finder pageScrollable() => find.descendant(
        of: find.byType(EndpointProbePage),
        matching: find.byType(Scrollable),
      ).first;

  testWidgets('submits probe, displays timings/TLS/certificate/HTTP details, copies report, and cross-links', (tester) async {
    await mount(tester);
    nextProbeResponse = {
      'target': 'https://api.example.com/health',
      'host': 'api.example.com',
      'port': 443,
      'mode': 'https',
      'path': '/health',
      'outbound': 'proxy-hk',
      'outboundType': 'vless',
      'matchedRule': 'domain_suffix=example.com',
      'resolvedIps': ['93.184.216.34'],
      'remoteAddr': '93.184.216.34:443',
      'dnsMs': 12,
      'tcpMs': 48,
      'tlsMs': 91,
      'httpMs': 63,
      'totalMs': 214,
      'tlsVersion': 'TLS 1.3',
      'cipherSuite': 'TLS_AES_128_GCM_SHA256',
      'alpn': 'http/1.1',
      'sni': 'api.example.com',
      'verified': true,
      'certificate': {
        'subject': 'CN=api.example.com',
        'issuer': 'CN=Example Root CA',
        'commonName': 'api.example.com',
        'sans': ['api.example.com', '*.example.com'],
        'notBefore': '2026-01-01T00:00:00Z',
        'notAfter': '2027-01-01T00:00:00Z',
        'sha256': 'AA:BB:CC:DD',
        'chainLength': 2,
      },
      'httpStatus': 200,
      'httpStatusText': '200 OK',
      'httpProtocol': 'HTTP/1.1',
      'httpServer': 'nginx',
      'contentType': 'application/json',
      'success': true,
    };

    await tester.enterText(find.byKey(const ValueKey('endpoint-probe-target')), 'https://api.example.com/health');
    await tester.enterText(find.byKey(const ValueKey('endpoint-probe-sni')), 'api.example.com');
    await tester.scrollUntilVisible(find.byKey(const ValueKey('endpoint-probe-run')), 200, scrollable: pageScrollable());
    await tester.tap(find.byKey(const ValueKey('endpoint-probe-run')));
    await tester.pumpAndSettle();

    final call = calls.lastWhere((item) => item.$1 == 'diagnostics.endpointProbe');
    expect(call.$2['target'], 'https://api.example.com/health');
    expect(call.$2['sni'], 'api.example.com');
    expect(call.$2['mode'], 'auto');
    expect(call.$2['insecure'], false);

    expect(find.byKey(const ValueKey('endpoint-probe-summary')), findsOneWidget);
    expect(find.text('api.example.com:443'), findsOneWidget);
    expect(find.text('Reachable'), findsOneWidget);
    expect(find.text('TLS 1.3'), findsWidgets);
    expect(find.text('HTTP 200'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('TLS & Certificate'), 200, scrollable: pageScrollable());
    await tester.scrollUntilVisible(find.text('TLS_AES_128_GCM_SHA256'), 200, scrollable: pageScrollable());
    expect(find.text('TLS_AES_128_GCM_SHA256'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('AA:BB:CC:DD'), 200, scrollable: pageScrollable());
    expect(find.text('AA:BB:CC:DD'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('200 OK'), 200, scrollable: pageScrollable());
    await tester.scrollUntilVisible(find.text('nginx'), 200, scrollable: pageScrollable());
    expect(find.text('nginx'), findsOneWidget);

    await tester.tap(find.byTooltip('Copy probe report'));
    await tester.pumpAndSettle();
    expect(copiedText, contains('Endpoint: api.example.com:443 (HTTPS)'));
    expect(copiedText, contains('TLS version: TLS 1.3'));
    expect(copiedText, contains('SHA-256: AA:BB:CC:DD'));

    await tester.tap(find.byTooltip('Test route match'));
    await tester.pumpAndSettle();
    expect(find.byType(RouteMatchPage), findsOneWidget);
    expect(tester.widget<RouteMatchPage>(find.byType(RouteMatchPage)).initialTarget, 'api.example.com');
    Navigator.of(tester.element(find.byType(RouteMatchPage))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('DNS lookup'));
    await tester.pumpAndSettle();
    expect(find.byType(DnsLookupPage), findsOneWidget);
    expect(tester.widget<DnsLookupPage>(find.byType(DnsLookupPage)).initialDomain, 'api.example.com');
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders failed stage details and validates invalid port locally', (tester) async {
    await mount(tester);

    await tester.enterText(find.byKey(const ValueKey('endpoint-probe-target')), 'self-signed.test');
    await tester.enterText(find.byKey(const ValueKey('endpoint-probe-port')), '99999');
    await tester.scrollUntilVisible(find.byKey(const ValueKey('endpoint-probe-run')), 200, scrollable: pageScrollable());
    await tester.tap(find.byKey(const ValueKey('endpoint-probe-run')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('endpoint-probe-error')), findsOneWidget);
    expect(calls.where((c) => c.$1 == 'diagnostics.endpointProbe'), isEmpty);

    nextProbeResponse = {
      'target': 'self-signed.test',
      'host': 'self-signed.test',
      'port': 443,
      'mode': 'tls',
      'outbound': 'direct',
      'outboundType': 'direct',
      'tcpMs': 25,
      'totalMs': 54,
      'success': false,
      'stage': 'tls',
      'error': 'x509: certificate signed by unknown authority',
    };
    await tester.enterText(find.byKey(const ValueKey('endpoint-probe-port')), '443');
    await tester.tap(find.byKey(const ValueKey('endpoint-probe-run')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Failed · TLS'), 200, scrollable: pageScrollable());
    expect(find.text('Failed · TLS'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('x509: certificate signed by unknown authority'), 200, scrollable: pageScrollable());
    expect(find.text('x509: certificate signed by unknown authority'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows unavailable notice when stopped or connected to remote session', (tester) async {
    await mount(tester, status: 'Stopped');
    expect(find.byKey(const ValueKey('endpoint-probe-unavailable')), findsOneWidget);
    expect(find.text('Start the local service before probing endpoints'), findsOneWidget);

    events.add({
      'type': 'dashboard',
      'value': {'status': 'Started', 'remote': 'Remote Box', 'remoteConnected': true, 'selectedProfileId': 1},
    });
    await tester.pumpAndSettle();
    expect(find.text('Endpoint probe is only available for the local service'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
