import 'dart:async';
import 'dart:io';

import 'package:b_box_ui/common/request_diff.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/request_diff.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late StreamController<dynamic> events;

  const detailA = <String, dynamic>{
    'id': 'req-a',
    'complete': true,
    'durationMs': 120,
    'metadata': {'host': 'api.example.com', 'destination': 'api.example.com:443'},
    'request': {
      'method': 'POST',
      'url': 'https://api.example.com/v1/orders',
      'protocol': 'HTTP/2.0',
      'bodyBytes': 24,
      'bodyComplete': true,
      'headers': [
        {'name': 'Accept', 'value': 'application/json'},
        {'name': 'X-Env', 'value': 'prod'},
        {'name': 'X-Only-A', 'value': 'alpha'},
      ],
    },
    'requestPreview': {'encoding': 'text', 'text': '{"item":"book","qty":1}'},
    'response': {
      'status': 200,
      'statusText': 'OK',
      'bodyBytes': 29,
      'bodyComplete': true,
      'headers': [
        {'name': 'Content-Type', 'value': 'application/json'},
        {'name': 'X-Cache', 'value': 'MISS'},
      ],
    },
    'responsePreview': {'encoding': 'text', 'text': '{"status":"ok","version":1}'},
  };

  const detailB = <String, dynamic>{
    'id': 'req-b',
    'complete': true,
    'durationMs': 250,
    'metadata': {'host': 'staging.example.com', 'destination': 'staging.example.com:443'},
    'request': {
      'method': 'POST',
      'url': 'https://staging.example.com/v1/orders',
      'protocol': 'HTTP/2.0',
      'bodyBytes': 24,
      'bodyComplete': true,
      'headers': [
        {'name': 'accept', 'value': 'application/json'},
        {'name': 'X-Env', 'value': 'staging'},
        {'name': 'X-Only-B', 'value': 'beta'},
      ],
    },
    'requestPreview': {'encoding': 'text', 'text': '{"item":"book","qty":2}'},
    'response': {
      'status': 201,
      'statusText': 'Created',
      'bodyBytes': 34,
      'bodyComplete': true,
      'headers': [
        {'name': 'Content-Type', 'value': 'application/json'},
        {'name': 'X-Cache', 'value': 'HIT'},
      ],
    },
    'responsePreview': {'encoding': 'text', 'text': '{"status":"ok","version":2}'},
  };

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
    const channel = MethodChannel('test.request_diff');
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
      if (call.method == 'capture.query') {
        final args = Map<Object?, Object?>.from(call.arguments as Map);
        expect(args['parents'], anyOf(isNull, isA<Map<Object?, Object?>>()));
        return {
          'state': {'active': false},
          'page': {
            'ids': ['req-a', 'req-b', 'tls-only', 'tcp-raw'],
            'versions': {'req-a': '1', 'req-b': '1', 'tls-only': '1', 'tcp-raw': '1'},
            'items': [
              {
                'id': 'req-a',
                'method': 'POST',
                'url': 'https://api.example.com/v1/orders',
                'protocol': 'HTTP/2.0',
                'status': 200,
                'durationMs': 120,
              },
              {
                'id': 'req-b',
                'method': 'POST',
                'url': 'https://staging.example.com/v1/orders',
                'protocol': 'HTTP/2.0',
                'status': 201,
                'durationMs': 250,
              },
              {
                'id': 'tls-only',
                'protocol': 'TLS',
                'url': 'https://domain.only',
                'domainOnly': true,
              },
              {
                'id': 'tcp-raw',
                'protocol': 'TCP',
                'url': 'tcp://1.2.3.4:443',
                'rawTCP': true,
              },
            ],
            'represented': const [],
            'hasMore': false,
            'harCount': 2,
          },
        };
      }
      if (call.method == 'capture.detail') {
        final id = json(call.arguments)['id'];
        if (id == 'req-a') return detailA;
        if (id == 'req-b') return detailB;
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

  Future<void> open(WidgetTester tester, Widget page) async {
    openPage(tester.element(find.byType(HomePage, skipOffstage: false)), page);
    await tester.pumpAndSettle();
  }

  group('pure request diff engine', () {
    test('computeOverviewDiff marks unchanged and changed summary fields', () {
      final rows = computeOverviewDiff(detailA, detailB);
      final byLabel = {for (final row in rows) row.label: row};
      expect(byLabel['Method']?.kind, DiffKind.unchanged);
      expect(byLabel['URL']?.kind, DiffKind.changed);
      expect(byLabel['Status']?.kind, DiffKind.changed);
      expect(byLabel['Status']?.left, '200 OK');
      expect(byLabel['Status']?.right, '201 Created');
      expect(byLabel['Duration']?.left, '120 ms');
      expect(byLabel['Duration']?.right, '250 ms');
    });

    test('computeHeaderDiff matches header names case-insensitively and classifies differences', () {
      final diff = computeHeaderDiff(
        rows(json(detailA['request'])['headers']),
        rows(json(detailB['request'])['headers']),
      );
      final byName = {for (final h in diff) h.name.toLowerCase(): h};
      expect(byName['accept']?.kind, DiffKind.unchanged);
      expect(byName['x-env']?.kind, DiffKind.changed);
      expect(byName['x-only-a']?.kind, DiffKind.removed);
      expect(byName['x-only-b']?.kind, DiffKind.added);
    });

    test('formatBodyForDiff pretty-prints JSON and falls back cleanly for plain text', () {
      expect(formatBodyForDiff('{"b":1,"a":2}'), contains('\n  "b": 1,\n'));
      expect(formatBodyForDiff('{"b":1}', prettyJson: false), '{"b":1}');
      expect(formatBodyForDiff('{not-json'), '{not-json');
    });

    test('computeTextLineDiff computes LCS line diffs and handles large truncation fallback', () {
      final diff = computeTextLineDiff('a\nb\nc\nd', 'a\nx\nc\ne\nd');
      expect(diff.hasChanges, isTrue);
      expect(diff.removedCount, 1);
      expect(diff.addedCount, 2);
      expect(diff.truncated, isFalse);

      final equal = computeTextLineDiff('same\nline', 'same\nline');
      expect(equal.hasChanges, isFalse);

      final bigLeft = List.generate(20, (i) => 'left-$i').join('\n');
      final bigRight = List.generate(20, (i) => 'right-$i').join('\n');
      final capped = computeTextLineDiff(bigLeft, bigRight, maxLines: 5);
      expect(capped.truncated, isTrue);
      expect(capped.removedCount, 5);
      expect(capped.addedCount, 5);
    });
  });

  testWidgets('RequestDetailPage launches compare picker and renders RequestDiffPage with swap and filters', (tester) async {
    await mount(tester);
    await open(tester, const RequestDetailPage(id: 'req-a'));

    final page = find.byType(RequestDetailPage).last;
    final bar = find.descendant(of: page, matching: find.byType(ScaffoldBar)).first;
    await tester.tap(find.descendant(of: bar, matching: find.byTooltip('More')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Compare with...').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compare with...').last);
    await tester.pumpAndSettle();

    // Picker excludes self, domain-only, and raw TCP entries.
    expect(find.byType(RequestComparePickerPage), findsOneWidget);
    expect(find.byKey(const ValueKey('diff-pick-req-a')), findsNothing);
    expect(find.byKey(const ValueKey('diff-pick-tls-only')), findsNothing);
    expect(find.byKey(const ValueKey('diff-pick-tcp-raw')), findsNothing);
    expect(find.byKey(const ValueKey('diff-pick-req-b')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('diff-pick-req-b')));
    await tester.pumpAndSettle();

    expect(find.byType(RequestDiffPage), findsOneWidget);
    expect(find.text('A: 200 OK'), findsOneWidget);
    expect(find.text('B: 201 Created'), findsOneWidget);

    // Swap A and B flips the overview values.
    await tester.tap(find.byTooltip('Swap A and B').last);
    await tester.pumpAndSettle();
    expect(find.text('A: 201 Created'), findsOneWidget);
    expect(find.text('B: 200 OK'), findsOneWidget);

    // Switch to Response section and inspect header + JSON body diff.
    await tester.tap(find.byKey(const ValueKey('diff-section-Response')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('diff-header-res-x-cache')), findsOneWidget);
    expect(find.byKey(const ValueKey('diff-body-response')), findsOneWidget);
    expect(find.text('+1 / -1'), findsOneWidget);

    // Toggle Show changes only hides unchanged headers (Content-Type).
    await tester.tap(find.byTooltip('More').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show changes only').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('diff-header-res-content-type')), findsNothing);
    expect(find.byKey(const ValueKey('diff-header-res-x-cache')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
