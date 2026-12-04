import 'dart:async';
import 'dart:io';

import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/route_match.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late StreamController<dynamic> events;
  Map<String, dynamic>? lastCallArgs;
  String? copied;

  setUpAll(() async {
    final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
    await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
  });

  Future<void> mountPage(
    WidgetTester tester, {
    Map<String, dynamic>? dashboard,
    Future<dynamic> Function(MethodCall call)? onRouteMatch,
  }) async {
    lastCallArgs = null;
    copied = null;
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const channel = MethodChannel('test.route_match');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'preferences': {'theme': 'light'},
          'profiles': [{'id': 1, 'name': 'Default'}],
          'dashboard': dashboard ?? {'status': 'Started', 'selectedProfileId': 1},
        };
      }
      if (call.method == 'diagnostics.routeMatch') {
        lastCallArgs = Map<String, dynamic>.from(call.arguments as Map);
        if (onRouteMatch != null) return onRouteMatch(call);
        return {
          'target': 'api.blocked.test',
          'domain': 'api.blocked.test',
          'destination': 'api.blocked.test:8443',
          'network': 'tcp',
          'port': 8443,
          'protocol': 'tls',
          'package': 'com.example.chat',
          'resolvedIps': ['93.184.216.34'],
          'actionType': 'route',
          'action': 'route(proxy)',
          'matchedIndex': 3,
          'matchedRule': 'domain_suffix=blocked.test',
          'outbound': 'proxy',
          'outboundType': 'selector',
          'outboundChain': [
            {'tag': 'proxy', 'type': 'selector'},
            {'tag': 'node-a', 'type': 'vless'},
          ],
          'steps': [
            {
              'index': 0,
              'rule': '',
              'actionType': 'sniff',
              'action': 'sniff',
              'final': false,
            },
            {
              'index': 3,
              'rule': 'domain_suffix=blocked.test',
              'actionType': 'route',
              'action': 'route(proxy)',
              'outbound': 'proxy',
              'final': true,
            },
          ],
          'totalRules': 6,
          'durationMs': 2,
        };
      }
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
      const RouteMatchPage(),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
  }

  testWidgets('runs route match test, renders chain and steps, and copies summary', (tester) async {
    await mountPage(tester);

    await tester.enterText(find.byKey(const ValueKey('route-match-target')), 'api.blocked.test');
    await tester.enterText(find.byKey(const ValueKey('route-match-port')), '8443');
    await tester.enterText(find.byKey(const ValueKey('route-match-package')), 'com.example.chat');

    final scrollable = find.descendant(of: find.byType(RouteMatchPage), matching: find.byType(Scrollable)).first;
    final runButton = find.byKey(const ValueKey('route-match-run'));
    await tester.scrollUntilVisible(runButton, 200, scrollable: scrollable);
    await tester.tap(runButton);
    await tester.pumpAndSettle();

    expect(lastCallArgs, {
      'target': 'api.blocked.test',
      'network': 'tcp',
      'port': 8443,
      'package': 'com.example.chat',
      'resolveDns': true,
    });

    await tester.scrollUntilVisible(find.byKey(const ValueKey('route-match-outbound')), 200, scrollable: scrollable);
    expect(find.text('proxy (selector)'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('route-match-rule')), 200, scrollable: scrollable);
    expect(find.text('#3 · domain_suffix=blocked.test'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('route-match-ips')), 200, scrollable: scrollable);
    expect(find.text('93.184.216.34'), findsOneWidget);

    await tester.scrollUntilVisible(find.byKey(const ValueKey('route-match-chain-0')), 200, scrollable: scrollable);
    expect(find.text('1. proxy'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('route-match-chain-1')), 200, scrollable: scrollable);
    expect(find.text('2. node-a'), findsOneWidget);

    await tester.scrollUntilVisible(find.byKey(const ValueKey('route-match-step-0')), 200, scrollable: scrollable);
    expect(find.text('#0 · sniff'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('route-match-step-1')), 200, scrollable: scrollable);
    expect(find.text('#3 · route(proxy)'), findsOneWidget);

    await tester.tap(find.byTooltip('Copy summary'));
    await tester.pumpAndSettle();
    expect(copied, contains('Outbound: proxy'));
    expect(copied, contains('proxy (selector) -> node-a (vless)'));
    expect(copied, contains('Matched rule: #3 domain_suffix=blocked.test'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('validates invalid port locally before invoking native bridge', (tester) async {
    await mountPage(tester);

    await tester.enterText(find.byKey(const ValueKey('route-match-target')), 'example.com');
    await tester.enterText(find.byKey(const ValueKey('route-match-port')), '99999');

    final runButton = find.byKey(const ValueKey('route-match-run'));
    await tester.ensureVisible(runButton);
    await tester.tap(runButton);
    await tester.pumpAndSettle();

    expect(lastCallArgs, isNull);
    expect(find.byKey(const ValueKey('route-match-error')), findsOneWidget);
    expect(find.text('Port must be between 1 and 65535'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows unavailable notice when local service is stopped or remote', (tester) async {
    await mountPage(tester, dashboard: {'status': 'Stopped', 'selectedProfileId': 1});
    expect(find.byKey(const ValueKey('route-match-unavailable')), findsOneWidget);
    expect(find.text('Start the local service before testing route matching'), findsOneWidget);

    events.add({
      'type': 'dashboard',
      'value': {'status': 'Started', 'remote': 'Remote Box', 'remoteConnected': true, 'selectedProfileId': 1},
    });
    await tester.pumpAndSettle();
    expect(find.text('Route match test is only available for the local service'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
