import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:b_box_ui/common/curl_parser.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/request_composer.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late StreamController<dynamic> events;
  late List<MethodCall> calls;
  Future<dynamic> Function(MethodCall)? extra;

  setUpAll(() async {
    final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
    await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
  });

  Future<void> mount(WidgetTester tester, {String status = 'Started', bool remote = false}) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    calls = [];
    const channel = MethodChannel('test.request_composer');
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
            'status': status,
            'selectedProfileId': 1,
            if (remote) ...{'remote': 'Server', 'remoteConnected': true},
          },
        };
      }
      if (extra != null) {
        final result = await extra!(call);
        if (result != null) return result;
      }
      if (call.method == 'capture.query') {
        return {
          'state': {'active': false},
          'page': {'ids': const [], 'versions': const <String, String>{}, 'items': const [], 'represented': const [], 'hasMore': false, 'harCount': 0},
        };
      }
      if (call.method == 'capture.detail') {
        return {
          'id': json(call.arguments)['id'] ?? 'composed-1',
          'complete': true,
          'metadata': {'host': 'api.example.com', 'destination': 'api.example.com:443'},
          'request': {
            'method': 'POST',
            'url': 'https://api.example.com/v1/items',
            'protocol': 'HTTP/2.0',
            'bodyComplete': true,
            'headers': [{'name': 'Content-Type', 'value': 'application/json'}],
          },
          'response': {'status': 201, 'bodyComplete': true, 'headers': const []},
        };
      }
      if (call.method == 'capture.compose') {
        return {'id': 'composed-1', 'status': 201};
      }
      if (call.method == 'capture.compose.cancel') {
        return true;
      }
      return null;
    });
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: channel, events: events.stream);
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    addTearDown(() async {
      extra = null;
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

  group('parseCurlCommand', () {
    test('parses multiline Chrome DevTools cURL with headers, data-raw, and flags', () {
      const command = r"""
$ curl 'https://api.example.com/v1/users?active=1' \
  -X 'POST' \
  -H 'Accept: application/json' \
  -H 'Authorization: Bearer token-123' \
  -A 'B-box/1.0' \
  -b 'sid=abc; theme=dark' \
  --data-raw '{"name":"Alice"}' \
  --compressed -sSL -o /tmp/out.json
""";
      final parsed = parseCurlCommand(command);
      expect(parsed.method, 'POST');
      expect(parsed.url, 'https://api.example.com/v1/users?active=1');
      expect(parsed.body, '{"name":"Alice"}');
      expect(parsed.headers, [
        (name: 'Accept', value: 'application/json'),
        (name: 'Authorization', value: 'Bearer token-123'),
        (name: 'User-Agent', value: 'B-box/1.0'),
        (name: 'Cookie', value: 'sid=abc; theme=dark'),
        (name: 'Content-Type', value: 'application/x-www-form-urlencoded'),
      ]);
    });

    test('supports --json, -G query appending, -u basic auth, and ANSI-C quoting', () {
      final jsonReq = parseCurlCommand(r'''curl --json '{"ok":true}' https://api.example.com/hook''');
      expect(jsonReq.method, 'POST');
      expect(jsonReq.body, '{"ok":true}');
      expect(jsonReq.headers, [
        (name: 'Content-Type', value: 'application/json'),
        (name: 'Accept', value: 'application/json'),
      ]);

      final getReq = parseCurlCommand("curl -G -u admin:secret --data-urlencode 'q=hello world' -d 'page=2' https://api.example.com/search");
      expect(getReq.method, 'GET');
      expect(getReq.url, 'https://api.example.com/search?q=hello+world&page=2');
      expect(getReq.body, '');
      expect(getReq.headers, [
        (name: 'Authorization', value: 'Basic ${base64.encode(utf8.encode('admin:secret'))}'),
      ]);

      final ansiReq = parseCurlCommand(r"curl -XPUT https://api.example.com/note -d $'line1\nline2'");
      expect(ansiReq.method, 'PUT');
      expect(ansiReq.body, 'line1\nline2');
    });

    test('rejects empty input, missing URL, and unterminated quotes', () {
      expect(() => parseCurlCommand('   '), throwsA(isA<FormatException>()));
      expect(() => parseCurlCommand('curl -H "Accept: */*"'), throwsA(isA<FormatException>()));
      expect(() => parseCurlCommand("curl 'https://example.com"), throwsA(isA<FormatException>()));
      expect(() => parseCurlCommand('curl https://example.com -H'), throwsA(isA<FormatException>()));
    });
  });

  testWidgets('RequestsPage hides Compose request toolbar action', (tester) async {
    await mount(tester);
    await open(tester, const RequestsPage());

    expect(find.byTooltip('Compose request'), findsNothing);
    final scaffold = tester.widget<Scaffold>(
      find.descendant(of: find.byType(RequestsPage), matching: find.byType(Scaffold)).first,
    );
    expect(scaffold.iconActions.any((action) => action.tooltip == 'Compose request'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('RequestComposerPage imports cURL, validates URL, and sends via capture.compose', (tester) async {
    await mount(tester);
    final result = openPage<String>(
      tester.element(find.byType(HomePage, skipOffstage: false)),
      const RequestComposerPage(),
    );
    await tester.pumpAndSettle();
    expect(find.byType(RequestComposerPage), findsOneWidget);

    // Sending without a valid URL reports a validation error without calling native compose.
    await tester.tap(find.byTooltip('Send').last);
    await tester.pumpAndSettle();
    expect(find.text('Enter an http:// or https:// URL'), findsOneWidget);
    expect(calls.where((c) => c.method == 'capture.compose'), isEmpty);

    // Import cURL populates fields and auto-switches body format to Text.
    await tester.tap(find.byTooltip('Import cURL').last);
    await tester.pumpAndSettle();
    expect(find.byType(CurlImportPage), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('curl-import-input')),
      "curl -X POST 'https://api.example.com/v1/items' -H 'Content-Type: application/json' -d '{\"hello\":\"world\"}'",
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    expect(find.byType(CurlImportPage), findsNothing);
    expect(fieldText(tester, 'compose-method'), 'POST');
    expect(fieldText(tester, 'compose-url'), 'https://api.example.com/v1/items');
    expect(fieldText(tester, 'compose-headers'), 'Content-Type: application/json');
    expect(fieldText(tester, 'compose-body'), '{"hello":"world"}');

    // Send calls capture.compose and pops with the returned record ID.
    await tester.tap(find.byTooltip('Send').last);
    await tester.pumpAndSettle();

    final composeCall = calls.singleWhere((c) => c.method == 'capture.compose');
    final options = json(json(composeCall.arguments)['options']);
    expect(options['method'], 'POST');
    expect(options['url'], 'https://api.example.com/v1/items');
    expect(options['headers'], [{'name': 'Content-Type', 'value': 'application/json'}]);
    expect(options['body'], base64.encode(utf8.encode('{"hello":"world"}')));
    expect(await result, 'composed-1');
    expect(find.byType(RequestComposerPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('RequestComposerPage cancels an in-flight compose send', (tester) async {
    await mount(tester);
    final pending = Completer<dynamic>();
    extra = (call) async {
      if (call.method == 'capture.compose') return pending.future;
      return null;
    };
    await open(tester, const RequestComposerPage(initialUrl: 'https://api.example.com/slow'));

    await tester.tap(find.byTooltip('Send').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byTooltip('Cancel').last);
    await tester.pump();
    pending.completeError(PlatformException(code: 'cancelled', message: 'Request replay cancelled'));
    await tester.pumpAndSettle();

    expect(calls.where((c) => c.method == 'capture.compose.cancel'), hasLength(1));
    expect(find.text('Request cancelled'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
