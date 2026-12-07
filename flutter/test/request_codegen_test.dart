import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:b_box_ui/common/network_activity.dart';
import 'package:b_box_ui/common/request_codegen.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late StreamController<dynamic> events;
  late List<MethodCall> calls;
  String? clipboardText;
  Json? detailFixture;
  List<Json> queryItems = const [];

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
    clipboardText = null;
    const channel = MethodChannel('test.request_codegen');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboardText = (call.arguments as Map)['text'] as String?;
        return null;
      }
      if (call.method == 'Clipboard.getData') {
        return {'text': clipboardText};
      }
      return null;
    });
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
      if (call.method == 'capture.detail') {
        return detailFixture;
      }
      if (call.method == 'capture.body') {
        return {'encoding': 'text', 'text': '{"hello":"world"}', 'hasMore': false, 'nextOffset': 17};
      }
      if (call.method == 'capture.body.close') {
        return true;
      }
      return null;
    });
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: channel, events: events.stream);
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    addTearDown(() async {
      detailFixture = null;
      queryItems = const [];
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
  }

  Future<void> open(WidgetTester tester, Widget page) async {
    openPage(tester.element(find.byType(HomePage, skipOffstage: false)), page);
    await tester.pumpAndSettle();
  }

  group('request_codegen', () {
    test('generates cURL, fetch, Python requests, and raw HTTP for JSON POST requests', () {
      final input = RequestCodeInput.fromCapture(
        {
          'method': 'POST',
          'url': 'https://api.example.com/v1/items?tag=a%27b',
          'protocol': 'HTTP/2.0',
          'headers': [
            {'name': ':method', 'value': 'POST'},
            {'name': 'Content-Type', 'value': 'application/json'},
            {'name': 'X-Token', 'value': "a'b"},
          ],
        },
        bodyBytes: utf8.encode('{"name":"Alice","active":true,"count":2,"note":null}'),
      );

      final curl = generateRequestCode(RequestCodeFormat.curl, input);
      expect(curl, contains("curl -X 'POST'"));
      expect(curl, contains("-H 'Content-Type: application/json'"));
      expect(curl, contains(r"-H 'X-Token: a'\''b'"));
      expect(curl, isNot(contains(':method')));
      expect(curl, contains("--data-raw '{\"name\":\"Alice\",\"active\":true,\"count\":2,\"note\":null}'"));

      final fetch = generateRequestCode(RequestCodeFormat.fetch, input);
      expect(fetch, contains('fetch("https://api.example.com/v1/items?tag=a%27b", {'));
      expect(fetch, contains('method: "POST",'));
      expect(fetch, contains('"X-Token": "a\'b",'));
      expect(fetch, contains('body: JSON.stringify('));

      final python = generateRequestCode(RequestCodeFormat.pythonRequests, input);
      expect(python, contains('import requests'));
      expect(python, contains('"active": True,'));
      expect(python, contains('"note": None,'));
      expect(python, contains('requests.request("POST", url, headers=headers, json=payload)'));

      final raw = generateRequestCode(RequestCodeFormat.rawHttp, input);
      expect(raw, startsWith('POST /v1/items?tag=a%27b HTTP/1.1\r\nHost: api.example.com\r\nContent-Type: application/json\r\n'));
      expect(raw, endsWith('\r\n\r\n{"name":"Alice","active":true,"count":2,"note":null}'));
    });

    test('handles binary bodies and non-ASCII text safely across formats', () {
      final binary = RequestCodeInput(
        method: 'PUT',
        url: 'https://upload.example.com/blob',
        headers: const [(name: 'Content-Type', value: 'application/octet-stream')],
        bodyBytes: const [0, 1, 255, 42],
      );
      expect(generateCurlCommand(binary), contains('base64 -d'));
      expect(generateFetchCode(binary), contains('Uint8Array.from(atob('));
      expect(generatePythonRequestsCode(binary), contains('import base64'));
      expect(generateRawHttpRequest(binary), contains('<binary body: 4 bytes'));

      final unicode = RequestCodeInput(
        method: 'POST',
        url: 'https://api.example.com/note',
        headers: const [(name: 'Content-Type', value: 'text/plain')],
        bodyBytes: utf8.encode('你好世界'),
      );
      expect(generatePythonRequestsCode(unicode), contains('.encode("utf-8")'));
    });
  });

  group('groupActivityByHost', () {
    test('groups entries by normalized host preserving first-seen order and counts', () {
      final entries = [
        const ActivityEntry(capture: {'id': '1', 'host': 'API.Example.com', 'status': 200, 'bytes': 120, 'complete': true}),
        const ActivityEntry(capture: {'id': '2', 'url': 'https://cdn.example.com/app.js', 'status': 500, 'bytes': 40, 'complete': true}),
        const ActivityEntry(capture: {'id': '3', 'host': 'api.example.com', 'status': 200, 'bytes': 80, 'complete': false}),
      ];
      final groups = groupActivityByHost(entries);
      expect(groups.map((g) => g.host), ['api.example.com', 'cdn.example.com']);
      expect(groups[0].entries, hasLength(2));
      expect(groups[0].activeCount, 1);
      expect(groups[0].errorCount, 0);
      expect(groups[0].totalBytes, 200);
      expect(groups[1].entries, hasLength(1));
      expect(groups[1].errorCount, 1);
    });
  });

  testWidgets('RequestDetailPage Copy as submenu generates code and copies to clipboard', (tester) async {
    detailFixture = {
      'id': 'req-1',
      'complete': true,
      'metadata': {'host': 'api.example.com', 'destination': 'api.example.com:443'},
      'request': {
        'method': 'POST',
        'url': 'https://api.example.com/v1/echo',
        'protocol': 'HTTP/2.0',
        'bodyComplete': true,
        'bodyBytes': 17,
        'headers': [{'name': 'Content-Type', 'value': 'application/json'}],
      },
      'requestPreview': {'encoding': 'text', 'text': '{"hello":"world"}', 'hasMore': false},
      'response': {'status': 200, 'bodyComplete': true, 'headers': const []},
    };
    await mount(tester);
    await open(tester, const RequestDetailPage(id: 'req-1'));

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
    final copyAs = scaffold.menuItems.singleWhere((item) => item.label == 'Copy as');
    expect(copyAs.subItems.map((i) => i.label), [
      'Copy as cURL',
      'Copy as fetch',
      'Copy as Python requests',
      'Copy as HTTP raw',
    ]);

    copyAs.subItems.singleWhere((i) => i.label == 'Copy as fetch').onPressed!();
    await tester.pumpAndSettle();
    expect(clipboardText, contains('fetch("https://api.example.com/v1/echo"'));
    expect(clipboardText, contains('JSON.stringify('));

    copyAs.subItems.singleWhere((i) => i.label == 'Copy as Python requests').onPressed!();
    await tester.pumpAndSettle();
    expect(clipboardText, contains('import requests'));
    expect(clipboardText, contains('json=payload'));

    copyAs.subItems.singleWhere((i) => i.label == 'Copy as HTTP raw').onPressed!();
    await tester.pumpAndSettle();
    expect(clipboardText, startsWith('POST /v1/echo HTTP/1.1\r\nHost: api.example.com\r\n'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('RequestsPage toggles Group by host and collapses/expands host groups', (tester) async {
    queryItems = [
      {
        'id': '1', 'method': 'GET', 'url': 'https://api.example.com/v1/a', 'host': 'api.example.com',
        'protocol': 'HTTP/2.0', 'status': 200, 'durationMs': 20, 'bytes': 100, 'complete': true, 'startedAt': 3000,
      },
      {
        'id': '2', 'method': 'GET', 'url': 'https://cdn.example.com/logo.png', 'host': 'cdn.example.com',
        'protocol': 'HTTP/2.0', 'status': 500, 'durationMs': 50, 'bytes': 200, 'complete': true, 'startedAt': 2000,
      },
    ];
    await mount(tester);
    await open(tester, const RequestsPage());

    expect(find.byKey(const ValueKey('host-group:api.example.com')), findsNothing);

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
    final sortMenu = scaffold.menuItems.singleWhere((item) => item.label == 'Sort');
    sortMenu.subItems.singleWhere((item) => item.label == 'Group by host').onPressed!();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('host-group:api.example.com')), findsOneWidget);
    expect(find.byKey(const ValueKey('host-group:cdn.example.com')), findsOneWidget);
    expect(find.text('https://api.example.com'), findsOneWidget);
    expect(find.text('/v1/a'), findsOneWidget);

    // Collapse api.example.com hides its child row while keeping cdn.example.com visible.
    await tester.tap(find.byKey(const ValueKey('host-group:api.example.com')));
    await tester.pumpAndSettle();
    expect(find.text('https://api.example.com'), findsNothing);
    expect(find.text('/v1/a'), findsNothing);
    expect(find.text('https://cdn.example.com'), findsOneWidget);
    expect(find.text('/logo.png'), findsOneWidget);

    // Re-expand api.example.com restores its child row.
    await tester.tap(find.byKey(const ValueKey('host-group:api.example.com')));
    await tester.pumpAndSettle();
    expect(find.text('https://api.example.com'), findsOneWidget);
    expect(find.text('/v1/a'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
