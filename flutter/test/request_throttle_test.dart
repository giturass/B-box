import 'dart:async';
import 'dart:io';

import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/request_throttle.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late StreamController<dynamic> events;
  late List<MethodCall> calls;
  Json? throttleState;
  Json? captureState;

  setUpAll(() async {
    final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
    await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
  });

  Future<void> mount(WidgetTester tester, {bool remote = false}) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    calls = [];
    const channel = MethodChannel('test.request_throttle');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'preferences': {'theme': 'light'},
          'profiles': [{'id': 1, 'name': 'Default'}],
          'dashboard': {
            'status': 'Started',
            'selectedProfileId': 1,
            if (remote) ...{'remote': 'Server', 'remoteConnected': true},
          },
        };
      }
      if (call.method == 'capture.query') {
        return {
          'state': captureState ?? {'active': false, 'throttleActive': false},
          'page': {
            'ids': const [],
            'versions': const <String, String>{},
            'items': const [],
            'represented': const [],
            'hasMore': false,
            'harCount': 0,
          },
        };
      }
      if (call.method == 'capture.throttle') {
        return throttleState ?? {
          'enabled': false,
          'preset': '',
          'downloadKBps': 0,
          'uploadKBps': 0,
          'latencyMs': 0,
          'hosts': const [],
        };
      }
      if (call.method == 'capture.throttle.set') {
        final cfg = json(json(call.arguments)['config']);
        throttleState = cfg;
        captureState = {
          'active': false,
          'throttleActive': cfg['enabled'] == true,
          'throttleDownloadKBps': cfg['downloadKBps'],
          'throttleUploadKBps': cfg['uploadKBps'],
          'throttleLatencyMs': cfg['latencyMs'],
        };
        return cfg;
      }
      return null;
    });
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: channel, events: events.stream);
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    addTearDown(() async {
      throttleState = null;
      captureState = null;
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
  }

  Future<void> open(WidgetTester tester, Widget page) async {
    openPage(tester.element(find.byType(HomePage, skipOffstage: false)), page);
    await tester.pumpAndSettle();
  }

  String fieldText(WidgetTester tester, String key) => tester
      .widget<EditableText>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText)))
      .controller
      .text;

  testWidgets('RequestThrottlePage applies preset, validates latency, and saves via capture.throttle.set', (tester) async {
    await mount(tester);
    await open(tester, const RequestThrottlePage());

    await tester.tap(find.byKey(const ValueKey('throttle-preset-slow_3g')));
    await tester.pumpAndSettle();
    expect(fieldText(tester, 'throttle-download'), '50');
    expect(fieldText(tester, 'throttle-upload'), '25');
    expect(fieldText(tester, 'throttle-latency'), '400');

    // Excessive latency is rejected locally before invoking native bridge.
    await tester.enterText(find.byKey(const ValueKey('throttle-latency')), '99999');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(find.text('Enter a latency between 0 and 30000 ms'), findsOneWidget);
    expect(calls.where((c) => c.method == 'capture.throttle.set'), isEmpty);

    // Restore preset, enable throttling, add target hosts, and save.
    await tester.tap(find.byKey(const ValueKey('throttle-preset-fast_3g')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('throttle-enabled')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('throttle-hosts')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('throttle-hosts')), '*.example.com\napi.test');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    final setCall = calls.singleWhere((c) => c.method == 'capture.throttle.set');
    final config = json(json(setCall.arguments)['config']);
    expect(config['enabled'], isTrue);
    expect(config['preset'], 'fast_3g');
    expect(config['downloadKBps'], 180);
    expect(config['uploadKBps'], 80);
    expect(config['latencyMs'], 150);
    expect(config['hosts'], ['*.example.com', 'api.test']);
    expect(find.byType(RequestThrottlePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('RequestsPage shows active throttling banner and opens RequestThrottlePage', (tester) async {
    captureState = {
      'active': false,
      'throttleActive': true,
      'throttleDownloadKBps': 50,
      'throttleUploadKBps': 25,
      'throttleLatencyMs': 400,
    };
    throttleState = {
      'enabled': true,
      'preset': 'slow_3g',
      'downloadKBps': 50,
      'uploadKBps': 25,
      'latencyMs': 400,
      'hosts': const ['*.example.com'],
    };
    await mount(tester);
    await open(tester, const RequestsPage());

    expect(find.byKey(const ValueKey('capture-throttle')), findsOneWidget);
    expect(find.text('↓ 50 KB/s · ↑ 25 KB/s · 400 ms'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('capture-throttle')));
    await tester.pumpAndSettle();
    expect(find.byType(RequestThrottlePage), findsOneWidget);
    expect(fieldText(tester, 'throttle-download'), '50');
    expect(fieldText(tester, 'throttle-hosts'), '*.example.com');
    expect(tester.takeException(), isNull);
  });
}
