import 'dart:async';
import 'dart:io';

import 'package:b_box_ui/common/codec_tools.dart';
import 'package:b_box_ui/common/diagnostic_target.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/codec_tools.dart';
import 'package:b_box_ui/pages/dns_lookup.dart';
import 'package:b_box_ui/pages/endpoint_probe.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/pages/route_match.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _sampleJwt =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJ1c2VyLTEifQ.signature';

void main() {
  group('DiagnosticTarget', () {
    test('splits URL, host:port, bracketed IPv6, and bare hosts', () {
      expect(DiagnosticTarget.splitHostPort('https://api.example.com/v1'), ('api.example.com', '443'));
      expect(DiagnosticTarget.splitHostPort('http://example.com:8080/a'), ('example.com', '8080'));
      expect(DiagnosticTarget.splitHostPort('api.example.com.:8443'), ('api.example.com', '8443'));
      expect(DiagnosticTarget.splitHostPort('[2001:db8::1]:443'), ('2001:db8::1', '443'));
      expect(DiagnosticTarget.splitHostPort('2001:4860:4860::8888'), ('2001:4860:4860::8888', ''));
      expect(DiagnosticTarget.splitHostPort('1.1.1.1:53'), ('1.1.1.1', '53'));
      expect(DiagnosticTarget.splitHostPort('example.com:99999'), ('example.com:99999', ''));
    });

    test('detects IP addresses and selects PTR vs A record type', () {
      expect(const DiagnosticTarget(host: '1.1.1.1').isIp, isTrue);
      expect(const DiagnosticTarget(host: '1.1.1.1').defaultDnsRecordType, 'PTR');
      expect(const DiagnosticTarget(host: '2001:4860:4860::8888').isIp, isTrue);
      expect(const DiagnosticTarget(host: '2001:4860:4860::8888').defaultDnsRecordType, 'PTR');
      expect(const DiagnosticTarget(host: 'example.com').isIp, isFalse);
      expect(const DiagnosticTarget(host: 'example.com').defaultDnsRecordType, 'A');
    });

    test('extracts target from connection metadata', () {
      final target = DiagnosticTarget.fromConnection({
        'id': 'c1',
        'displayDestination': 'dns.google:53',
        'network': 'udp',
        'protocol': 'dns',
        'process': {'packages': ['com.example.browser']},
      });
      expect(target.host, 'dns.google');
      expect(target.port, '53');
      expect(target.network, 'udp');
      expect(target.protocol, 'dns');
      expect(target.package, 'com.example.browser');
    });

    test('extracts target from captured HTTP request merged with connection', () {
      final target = DiagnosticTarget.fromCapture(
        {'host': 'api.example.com', 'connectionId': 'c2'},
        {'url': 'https://api.example.com:8443/v1/items', 'protocol': 'HTTP/2.0'},
        connection: {
          'id': 'c2',
          'network': 'tcp',
          'process': {'packages': ['com.example.client']},
        },
      );
      expect(target.host, 'api.example.com');
      expect(target.port, '8443');
      expect(target.network, 'tcp');
      expect(target.protocol, 'tls');
      expect(target.package, 'com.example.client');
    });

    test('picks JWT over URL for Codec seed when Authorization header contains a JWT', () {
      final jwtSeed = DiagnosticTarget.codecSeedForCapture({
        'url': 'https://api.example.com/v1?q=1',
        'headers': [{'name': 'Authorization', 'value': 'Bearer $_sampleJwt'}],
      });
      expect(jwtSeed?.tool, CodecTool.jwt);
      expect(jwtSeed?.input, _sampleJwt);

      final urlSeed = DiagnosticTarget.codecSeedForCapture({
        'url': 'https://api.example.com/search?q=hello%20world',
        'headers': const <Map<String, dynamic>>[],
      });
      expect(urlSeed?.tool, CodecTool.url);
      expect(urlSeed?.input, 'https://api.example.com/search?q=hello%20world');
    });
  });

  group('Quick diagnostic deep links', () {
    late BoxController box;
    late StreamController<dynamic> events;
    Json? detailFixture;

    setUpAll(() async {
      final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
      await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
    });

    Future<void> mount(WidgetTester tester) async {
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(420, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const channel = MethodChannel('test.diagnostic_links');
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
        if (call.method == 'capture.detail') return detailFixture;
        if (call.method == 'capture.query') return {'items': const [], 'hasMore': false};
        if (call.method == 'diagnostics.dnsTransports') {
          return {'transports': [{'tag': 'cloudflare', 'type': 'https', 'isDefault': true}]};
        }
        if (call.method == 'diagnostics.routeMatch') {
          return {
            'target': 'api.example.com',
            'domain': 'api.example.com',
            'destination': 'api.example.com:443',
            'network': 'tcp',
            'port': 443,
            'actionType': 'route',
            'action': 'route(proxy)',
            'matchedIndex': 0,
            'matchedRule': 'domain=api.example.com',
            'outbound': 'proxy',
            'outboundType': 'direct',
            'totalRules': 1,
            'durationMs': 1,
          };
        }
        if (call.method == 'diagnostics.dnsLookup') {
          return {
            'domain': 'example.com',
            'recordType': 'A',
            'rcode': 'NOERROR',
            'durationMs': 5,
            'answers': [
              {'name': 'example.com', 'type': 'A', 'ttl': 60, 'value': '93.184.216.34'},
            ],
            'raw': ';; ANSWER SECTION:\nexample.com.\t60\tIN\tA\t93.184.216.34',
          };
        }
        return null;
      });

      events = StreamController<dynamic>.broadcast();
      box = BoxController(channel: channel, events: events.stream);
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await events.close();
        messenger.setMockMethodCallHandler(channel, null);
      });
    }

    testWidgets('connection detail opens prefilled RouteMatchPage and DnsLookupPage', (tester) async {
      await mount(tester);
      openPage(
        tester.element(find.byType(HomePage, skipOffstage: false)),
        const RequestDetailPage(connection: {
          'id': 'conn-1',
          'displayDestination': '1.1.1.1:53',
          'network': 'udp',
          'protocol': 'dns',
          'process': {'packages': ['com.example.dns']},
        }),
      );
      await tester.pumpAndSettle();

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      final routeItem = scaffold.menuItems.singleWhere((i) => i.label == 'Test route match');
      final dnsItem = scaffold.menuItems.singleWhere((i) => i.label == 'DNS lookup');
      final probeItem = scaffold.menuItems.singleWhere((i) => i.label == 'Endpoint & TLS probe');

      routeItem.onPressed!();
      await tester.pumpAndSettle();
      expect(find.byType(RouteMatchPage), findsOneWidget);
      final routePage = tester.widget<RouteMatchPage>(find.byType(RouteMatchPage));
      expect(routePage.initialTarget, '1.1.1.1');
      expect(routePage.initialNetwork, 'udp');
      expect(routePage.initialPort, '53');
      expect(routePage.initialProtocol, 'dns');
      expect(routePage.initialPackage, 'com.example.dns');

      Navigator.of(tester.element(find.byType(RouteMatchPage))).pop();
      await tester.pumpAndSettle();

      dnsItem.onPressed!();
      await tester.pumpAndSettle();
      expect(find.byType(DnsLookupPage), findsOneWidget);
      final dnsPage = tester.widget<DnsLookupPage>(find.byType(DnsLookupPage));
      expect(dnsPage.initialDomain, '1.1.1.1');
      expect(dnsPage.initialRecordType, 'PTR');

      Navigator.of(tester.element(find.byType(DnsLookupPage))).pop();
      await tester.pumpAndSettle();

      probeItem.onPressed!();
      await tester.pumpAndSettle();
      expect(find.byType(EndpointProbePage), findsOneWidget);
      final probePage = tester.widget<EndpointProbePage>(find.byType(EndpointProbePage));
      expect(probePage.initialTarget, '1.1.1.1');
      expect(probePage.initialPort, '53');
      expect(tester.takeException(), isNull);
    });

    testWidgets('captured request Diagnostics submenu opens RouteMatch, DNS Lookup, and Codec with JWT', (tester) async {
      detailFixture = {
        'id': 'req-diag',
        'complete': true,
        'metadata': {'host': 'api.example.com', 'destination': 'api.example.com:8443'},
        'request': {
          'method': 'GET',
          'url': 'https://api.example.com:8443/v1/me',
          'protocol': 'HTTP/2.0',
          'bodyComplete': true,
          'headers': [{'name': 'Authorization', 'value': 'Bearer $_sampleJwt'}],
        },
        'response': {'status': 200, 'bodyComplete': true, 'headers': const []},
      };
      await mount(tester);
      openPage(
        tester.element(find.byType(HomePage, skipOffstage: false)),
        const RequestDetailPage(id: 'req-diag'),
      );
      await tester.pumpAndSettle();

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      final diagMenu = scaffold.menuItems.singleWhere((i) => i.label == 'Diagnostics');
      expect(
        diagMenu.subItems.map((i) => i.label),
        ['Test route match', 'DNS lookup', 'Endpoint & TLS probe', 'Open in Codec'],
      );

      diagMenu.subItems.singleWhere((i) => i.label == 'Endpoint & TLS probe').onPressed!();
      await tester.pumpAndSettle();
      expect(find.byType(EndpointProbePage), findsOneWidget);
      expect(
        tester.widget<EndpointProbePage>(find.byType(EndpointProbePage)).initialTarget,
        'https://api.example.com:8443/v1/me',
      );
      Navigator.of(tester.element(find.byType(EndpointProbePage))).pop();
      await tester.pumpAndSettle();

      diagMenu.subItems.singleWhere((i) => i.label == 'Open in Codec').onPressed!();
      await tester.pumpAndSettle();
      expect(find.byType(CodecToolsPage), findsOneWidget);
      final codecPage = tester.widget<CodecToolsPage>(find.byType(CodecToolsPage));
      expect(codecPage.initialTool, CodecTool.jwt);
      expect(codecPage.initialInput, _sampleJwt);
      expect(tester.takeException(), isNull);
    });

    testWidgets('RouteMatchPage and DnsLookupPage cross-link after a result arrives', (tester) async {
      await mount(tester);
      openPage(
        tester.element(find.byType(HomePage, skipOffstage: false)),
        const RouteMatchPage(initialTarget: 'api.example.com'),
      );
      await tester.pumpAndSettle();

      final routeScroll = find.descendant(of: find.byType(RouteMatchPage), matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(find.byKey(const ValueKey('route-match-run')), 200, scrollable: routeScroll);
      await tester.tap(find.byKey(const ValueKey('route-match-run')));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('DNS lookup'));
      await tester.pumpAndSettle();
      expect(find.byType(DnsLookupPage), findsOneWidget);
      expect(tester.widget<DnsLookupPage>(find.byType(DnsLookupPage)).initialDomain, 'api.example.com');

      final dnsScroll = find.descendant(of: find.byType(DnsLookupPage), matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(find.byKey(const ValueKey('dns-lookup-run')), 200, scrollable: dnsScroll);
      await tester.tap(find.byKey(const ValueKey('dns-lookup-run')));
      await tester.pumpAndSettle();

      final dnsScaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      dnsScaffold.menuItems.singleWhere((i) => i.label == 'Endpoint & TLS probe').onPressed!();
      await tester.pumpAndSettle();
      expect(find.byType(EndpointProbePage), findsOneWidget);
      expect(tester.widget<EndpointProbePage>(find.byType(EndpointProbePage)).initialTarget, 'example.com');
      Navigator.of(tester.element(find.byType(EndpointProbePage))).pop();
      await tester.pumpAndSettle();

      dnsScaffold.menuItems.singleWhere((i) => i.label == 'Test route match').onPressed!();
      await tester.pumpAndSettle();
      expect(find.byType(RouteMatchPage), findsOneWidget);
      expect(tester.widget<RouteMatchPage>(find.byType(RouteMatchPage)).initialTarget, 'example.com');
      expect(tester.takeException(), isNull);
    });
  });
}
