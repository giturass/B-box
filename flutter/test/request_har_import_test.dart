import 'dart:async';
import 'dart:io';

import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late StreamController<dynamic> events;
  late List<MethodCall> calls;
  late List<String> messages;
  List<Json> queryItems = const [];
  Object? importReply;

  setUpAll(() async {
    final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
    await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
  });

  Future<void> mount(WidgetTester tester) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    calls = [];
    messages = [];
    const channel = MethodChannel('test.request_har_import');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'preferences': {'theme': 'light'},
          'profiles': [{'id': 1, 'name': 'Default'}],
          'dashboard': {'status': 'Started', 'selectedProfileId': 1},
        };
      }
      if (call.method == 'capture.query') {
        return {
          'state': {'active': false},
          'page': {
            'ids': [for (final item in queryItems) item['id']],
            'versions': {for (final item in queryItems) item['id'].toString(): '1'},
            'items': queryItems,
            'represented': const [],
            'hasMore': false,
            'harCount': queryItems.length,
          },
        };
      }
      if (call.method == 'capture.import.har') {
        final reply = importReply;
        if (reply is Map) {
          queryItems = [
            {
              'id': 'har-1', 'method': 'POST', 'url': 'https://imported.test/api',
              'host': 'imported.test', 'protocol': 'HTTP/2.0', 'status': 200,
              'durationMs': 42, 'bytes': 128, 'complete': true, 'startedAt': 5000,
            },
          ];
        }
        return reply;
      }
      return null;
    });
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: channel, events: events.stream);
    final sub = box.messages.stream.listen(messages.add);
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await sub.cancel();
      queryItems = const [];
      importReply = null;
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
  }

  Future<void> open(WidgetTester tester, Widget page) async {
    openPage(tester.element(find.byType(HomePage, skipOffstage: false)), page);
    await tester.pumpAndSettle();
  }

  testWidgets('RequestsPage Import HAR invokes capture.import.har, reports summary, and refreshes list', (tester) async {
    importReply = {'imported': 2, 'skipped': 1};
    await mount(tester);
    await open(tester, const RequestsPage());

    expect(find.text('https://imported.test'), findsNothing);

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
    final toolsMenu = scaffold.menuItems.singleWhere((item) => item.label == 'Tools');
    expect(
      toolsMenu.subItems.map((i) => i.label),
      ['Saved requests', 'Traffic analytics', 'Network throttling', 'Codec workbench', 'Import HAR', 'Export HAR'],
    );

    toolsMenu.subItems.singleWhere((i) => i.label == 'Import HAR').onPressed!();
    await tester.pumpAndSettle();

    expect(calls.where((c) => c.method == 'capture.import.har'), hasLength(1));
    expect(messages, contains('Imported 2 requests (1 skipped)'));
    expect(find.text('https://imported.test'), findsOneWidget);
    expect(find.text('/api'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('RequestsPage Import HAR stays quiet when document picker is cancelled', (tester) async {
    importReply = null;
    await mount(tester);
    await open(tester, const RequestsPage());

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
    final toolsMenu = scaffold.menuItems.singleWhere((item) => item.label == 'Tools');
    toolsMenu.subItems.singleWhere((i) => i.label == 'Import HAR').onPressed!();
    await tester.pumpAndSettle();

    expect(calls.where((c) => c.method == 'capture.import.har'), hasLength(1));
    expect(messages, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
