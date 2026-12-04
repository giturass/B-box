import 'dart:async';
import 'dart:io';

import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/dns_lookup.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late StreamController<dynamic> events;
  Map<String, dynamic>? lastLookupArgs;
  var clearCacheCalls = 0;
  String? copied;

  setUpAll(() async {
    final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
    await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
  });

  Future<void> mountPage(
    WidgetTester tester, {
    Map<String, dynamic>? dashboard,
    Map<String, dynamic>? lookupResponse,
  }) async {
    lastLookupArgs = null;
    clearCacheCalls = 0;
    copied = null;
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const channel = MethodChannel('test.dns_lookup');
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
      if (call.method == 'diagnostics.dnsTransports') {
        return {
          'transports': [
            {'tag': 'cloudflare', 'type': 'https', 'isDefault': true},
            {'tag': 'local', 'type': 'local', 'isDefault': false},
          ],
        };
      }
      if (call.method == 'diagnostics.dnsClearCache') {
        clearCacheCalls++;
        return true;
      }
      if (call.method == 'diagnostics.dnsLookup') {
        lastLookupArgs = Map<String, dynamic>.from(call.arguments as Map);
        return lookupResponse ?? {
          'domain': 'example.com',
          'recordType': 'A',
          'server': '',
          'rcode': 'NOERROR',
          'rcodeValue': 0,
          'authoritative': false,
          'truncated': false,
          'recursionAvailable': true,
          'durationMs': 14,
          'answers': [
            {'name': 'example.com', 'type': 'A', 'ttl': 300, 'value': '93.184.216.34'},
          ],
          'raw': ';; ANSWER SECTION:\nexample.com.\t300\tIN\tA\t93.184.216.34',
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
      const DnsLookupPage(),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
  }

  testWidgets('queries DNS, displays answer records, copies raw output, and clears cache', (tester) async {
    await mountPage(tester);

    await tester.enterText(find.byKey(const ValueKey('dns-lookup-domain')), 'example.com');
    final runButton = find.byKey(const ValueKey('dns-lookup-run'));
    await tester.ensureVisible(runButton);
    await tester.tap(runButton);
    await tester.pumpAndSettle();

    expect(lastLookupArgs, {
      'domain': 'example.com',
      'recordType': 'A',
      'disableCache': false,
    });

    await tester.ensureVisible(find.byKey(const ValueKey('dns-lookup-rcode')));
    expect(find.text('NOERROR · 14 ms · RA'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('dns-answer-0')));
    expect(find.text('93.184.216.34'), findsOneWidget);
    expect(find.text('A · TTL 300s · example.com'), findsOneWidget);

    await tester.tap(find.byTooltip('Copy DNS response'));
    await tester.pumpAndSettle();
    expect(copied, contains('93.184.216.34'));

    await tester.tap(find.byTooltip('Clear DNS cache'));
    await tester.pumpAndSettle();
    expect(clearCacheCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('validates empty domain and shows empty records notice on NXDOMAIN', (tester) async {
    await mountPage(
      tester,
      lookupResponse: {
        'domain': 'missing.invalid',
        'recordType': 'A',
        'rcode': 'NXDOMAIN',
        'rcodeValue': 3,
        'durationMs': 5,
        'answers': const <Map<String, dynamic>>[],
        'raw': ';; status: NXDOMAIN',
      },
    );

    final runButton = find.byKey(const ValueKey('dns-lookup-run'));
    await tester.ensureVisible(runButton);
    await tester.tap(runButton);
    await tester.pumpAndSettle();
    expect(lastLookupArgs, isNull);
    expect(find.byKey(const ValueKey('dns-lookup-error')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('dns-lookup-domain')), 'missing.invalid');
    await tester.ensureVisible(runButton);
    await tester.tap(runButton);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('dns-lookup-empty')));
    expect(find.text('No records returned'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows unavailable notice when local service is stopped or remote', (tester) async {
    await mountPage(tester, dashboard: {'status': 'Stopped', 'selectedProfileId': 1});
    expect(find.byKey(const ValueKey('dns-lookup-unavailable')), findsOneWidget);
    expect(find.text('Start the local service before running DNS queries'), findsOneWidget);

    events.add({
      'type': 'dashboard',
      'value': {'status': 'Started', 'remote': 'Remote Box', 'remoteConnected': true, 'selectedProfileId': 1},
    });
    await tester.pumpAndSettle();
    expect(find.text('DNS lookup is only available for the local service'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
