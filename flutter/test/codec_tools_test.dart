import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:b_box_ui/common/codec_tools.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/codec_tools.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Codec tools engine', () {
    test('Base64 encodes, decodes URL-safe unpadded text, and falls back to hex for binary', () {
      final enc = runCodecTool(CodecTool.base64, 'Hello B-box', encode: true);
      expect(enc.hasError, isFalse);
      expect(enc.output, 'SGVsbG8gQi1ib3g=');
      expect(enc.detail, '11 B');

      final dec = runCodecTool(CodecTool.base64, 'SGVsbG8gQi1ib3g', encode: false);
      expect(dec.hasError, isFalse);
      expect(dec.output, 'Hello B-box');

      final bin = runCodecTool(CodecTool.base64, base64.encode([0xff, 0x00, 0xab]), encode: false);
      expect(bin.hasError, isFalse);
      expect(bin.output, 'ff 00 ab');
      expect(bin.detail, 'Binary (3 B)');

      final bad = runCodecTool(CodecTool.base64, 'abcde', encode: false);
      expect(bad.hasError, isTrue);
      expect(bad.error, 'Invalid Base64 length');
    });

    test('URL encodes, decodes, and rejects malformed percent escapes', () {
      final enc = runCodecTool(CodecTool.url, 'a b?c=1&d=你好', encode: true);
      expect(enc.hasError, isFalse);
      expect(enc.output, 'a%20b%3Fc%3D1%26d%3D%E4%BD%A0%E5%A5%BD');

      final dec = runCodecTool(CodecTool.url, enc.output, encode: false);
      expect(dec.hasError, isFalse);
      expect(dec.output, 'a b?c=1&d=你好');

      final bad = runCodecTool(CodecTool.url, '%E0%A4%A', encode: false);
      expect(bad.hasError, isTrue);
      expect(bad.error, 'Invalid URL percent-encoding');
    });

    test('JSON formats, minifies, and reports syntax errors', () {
      final formatted = runCodecTool(CodecTool.json, '{"a":1,"b":[2,3]}', encode: false);
      expect(formatted.hasError, isFalse);
      expect(formatted.output, contains('\n  "a": 1'));

      final minified = runCodecTool(CodecTool.json, formatted.output, encode: true);
      expect(minified.hasError, isFalse);
      expect(minified.output, '{"a":1,"b":[2,3]}');

      final bad = runCodecTool(CodecTool.json, '{not-json}', encode: false);
      expect(bad.hasError, isTrue);
      expect(bad.error, 'Invalid JSON input');
    });

    test('JWT decodes header, payload, and claim expiry status', () {
      String seg(Map<String, dynamic> obj) =>
          base64Url.encode(utf8.encode(jsonEncode(obj))).replaceAll('=', '');
      final token = '${seg({'alg': 'HS256', 'typ': 'JWT'})}.${seg({
        'sub': 'user-42',
        'iss': 'b-box',
        'exp': 2000000000,
      })}.signature_part';

      final valid = runCodecTool(
        CodecTool.jwt,
        token,
        encode: false,
        now: DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000, isUtc: true),
      );
      expect(valid.hasError, isFalse);
      expect(valid.detail, 'HS256');
      expect(valid.output, contains('"sub": "user-42"'));
      expect(valid.output, contains('(Valid)'));

      final expired = runCodecTool(
        CodecTool.jwt,
        token,
        encode: false,
        now: DateTime.fromMillisecondsSinceEpoch(2100000000 * 1000, isUtc: true),
      );
      expect(expired.output, contains('(Expired)'));

      final bad = runCodecTool(CodecTool.jwt, 'not.a.jwt', encode: false);
      expect(bad.hasError, isTrue);
      expect(bad.error, 'Invalid JWT token');
    });

    test('Hex encodes and decodes with separators or 0x prefixes', () {
      final enc = runCodecTool(CodecTool.hex, 'Hi!', encode: true);
      expect(enc.hasError, isFalse);
      expect(enc.output, '48 69 21');
      expect(enc.detail, '3 B');

      final dec = runCodecTool(CodecTool.hex, '0x48:0x69:0x21', encode: false);
      expect(dec.hasError, isFalse);
      expect(dec.output, 'Hi!');

      final bad = runCodecTool(CodecTool.hex, '486', encode: false);
      expect(bad.hasError, isTrue);
      expect(bad.error, 'Invalid hexadecimal input');
    });

    test('Unicode escapes and unescapes non-ASCII code units', () {
      final enc = runCodecTool(CodecTool.unicode, 'Hi 你好', encode: true);
      expect(enc.hasError, isFalse);
      expect(enc.output, 'Hi \\u4f60\\u597d');

      final dec = runCodecTool(CodecTool.unicode, enc.output, encode: false);
      expect(dec.hasError, isFalse);
      expect(dec.output, 'Hi 你好');
    });

    test('Timestamp converts Unix seconds, milliseconds, and ISO-8601', () {
      final sec = runCodecTool(CodecTool.timestamp, '1700000000', encode: false);
      expect(sec.hasError, isFalse);
      expect(sec.detail, 'Seconds');
      expect(sec.output, contains('UTC: 2023-11-14T22:13:20.000Z'));
      expect(sec.output, contains('Milliseconds: 1700000000000'));

      final ms = runCodecTool(CodecTool.timestamp, '1700000000000', encode: false);
      expect(ms.hasError, isFalse);
      expect(ms.detail, 'Milliseconds');
      expect(ms.output, contains('Seconds: 1700000000'));

      final iso = runCodecTool(CodecTool.timestamp, '2023-11-14T22:13:20Z', encode: false);
      expect(iso.hasError, isFalse);
      expect(iso.detail, 'ISO-8601');
      expect(iso.output, contains('Seconds: 1700000000'));

      final bad = runCodecTool(CodecTool.timestamp, 'not-a-date', encode: false);
      expect(bad.hasError, isTrue);
    });
  });

  group('CodecToolsPage widget', () {
    late BoxController box;
    late StreamController<dynamic> events;
    String? copied;

    setUpAll(() async {
      final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
      await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
    });

    Future<void> mountWorkbench(WidgetTester tester) async {
      copied = null;
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(420, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const channel = MethodChannel('test.codec_tools');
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
        const CodecToolsPage(),
      );
      await tester.pumpAndSettle();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await events.close();
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
    }

    testWidgets('switches tools, converts live, swaps input/output, copies output, and shows errors', (tester) async {
      await mountWorkbench(tester);

      final input = find.byKey(const ValueKey('codec-input'));
      await tester.enterText(input, 'SGVsbG8gQi1ib3g=');
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('codec-output')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('codec-output')),
          matching: find.text('Hello B-box'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Copy output'));
      await tester.pumpAndSettle();
      expect(copied, 'Hello B-box');

      await tester.tap(find.byTooltip('Swap input and output'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('codec-output')),
          matching: find.text('SGVsbG8gQi1ib3g='),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('codec-tool-json')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('codec-error')), findsOneWidget);
      expect(find.text('Invalid JSON input'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('codec-tool-timestamp')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('codec-timestamp-now')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('codec-output')), findsOneWidget);
      expect(find.textContaining('UTC: '), findsOneWidget);

      expect(tester.takeException(), isNull);
    });
  });
}
