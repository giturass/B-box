import 'dart:async';
import 'dart:io';

import 'package:b_box_ui/common/request_repeat.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/request_replay.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Repeat Advanced parser and statistics', () {
    test('parseRepeatConfig accepts valid bounds and empty interval', () {
      final cfg = parseRepeatConfig(iterationsText: '10', concurrencyText: '3', intervalMsText: '');
      expect(cfg.iterations, 10);
      expect(cfg.concurrency, 3);
      expect(cfg.intervalMs, 0);

      final maxCfg = parseRepeatConfig(iterationsText: '100', concurrencyText: '10', intervalMsText: '60000');
      expect(maxCfg.iterations, 100);
      expect(maxCfg.concurrency, 10);
      expect(maxCfg.intervalMs, 60000);
    });

    test('parseRepeatConfig rejects invalid or out-of-range inputs', () {
      expect(
        () => parseRepeatConfig(iterationsText: '0', concurrencyText: '1', intervalMsText: '0'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('1 and 100'))),
      );
      expect(
        () => parseRepeatConfig(iterationsText: '101', concurrencyText: '1', intervalMsText: '0'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('1 and 100'))),
      );
      expect(
        () => parseRepeatConfig(iterationsText: '5', concurrencyText: '11', intervalMsText: '0'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('1 and 10'))),
      );
      expect(
        () => parseRepeatConfig(iterationsText: '5', concurrencyText: '2', intervalMsText: '60001'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('0 and 60000'))),
      );
    });

    test('computeRepeatSummary calculates buckets and latency percentiles excluding cancelled runs', () {
      final summary = computeRepeatSummary([
        const RepeatRunResult(index: 1, recordId: 'r1', status: 200, durationMs: 10),
        const RepeatRunResult(index: 2, recordId: 'r2', status: 201, durationMs: 20),
        const RepeatRunResult(index: 3, recordId: 'r3', status: 302, durationMs: 30),
        const RepeatRunResult(index: 4, recordId: 'r4', status: 500, durationMs: 100),
        const RepeatRunResult(index: 5, durationMs: 50, error: 'timeout'),
        const RepeatRunResult(index: 6, durationMs: 999, cancelled: true),
      ], total: 6);

      expect(summary.total, 6);
      expect(summary.completed, 5);
      expect(summary.succeeded, 3);
      expect(summary.failed, 2);
      expect(summary.statusBuckets, {'2xx': 2, '3xx': 1, '5xx': 1, 'Error': 1});
      expect(summary.hasLatency, isTrue);
      expect(summary.minMs, 10);
      expect(summary.avgMs, 42);
      expect(summary.p50Ms, 30);
      expect(summary.p95Ms, 100);
      expect(summary.maxMs, 100);

      final empty = computeRepeatSummary(const [], total: 5);
      expect(empty.completed, 0);
      expect(empty.hasLatency, isFalse);
    });
  });

  group('RequestReplayPage Repeat Advanced widget', () {
    late BoxController box;
    late StreamController<dynamic> events;
    late List<MethodCall> calls;

    setUpAll(() async {
      final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
      await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
    });

    Future<void> mount(WidgetTester tester, Future<dynamic> Function(MethodCall call) handler) async {
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(420, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      calls = [];
      const channel = MethodChannel('test.request_repeat');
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
        return handler(call);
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

    const sampleRequest = <String, dynamic>{
      'method': 'GET',
      'url': 'https://api.example.com/health',
      'headers': [{'name': 'Accept', 'value': 'application/json'}],
      'bodyComplete': true,
      'capturedBytes': 0,
    };

    testWidgets('validates bounds, executes concurrent batch, renders summary, and opens tapped record', (tester) async {
      var seq = 0;
      var inFlight = 0;
      var peakInFlight = 0;
      final openedRecords = <String>[];

      await mount(tester, (call) async {
        if (call.method == 'capture.replay') {
          inFlight++;
          if (inFlight > peakInFlight) peakInFlight = inFlight;
          final current = ++seq;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          inFlight--;
          return {
            'id': 'replayed-$current',
            'status': current == 3 ? 503 : 200,
            'durationMs': current * 15,
            'error': '',
          };
        }
        return null;
      });

      openPage(
        tester.element(find.byType(HomePage, skipOffstage: false)),
        RequestReplayPage(
          id: 'orig-1',
          request: sampleRequest,
          onOpenRecord: (_, id) => openedRecords.add(id),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const ValueKey('replay-repeat-toggle')));
      await tester.tap(find.byKey(const ValueKey('replay-repeat-toggle')));
      await tester.pumpAndSettle();

      // Out-of-range concurrency fails locally before any native replay call
      await tester.enterText(find.byKey(const ValueKey('replay-repeat-concurrency')), '50');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Send').last);
      await tester.pumpAndSettle();
      expect(find.text('Enter a concurrency between 1 and 10'), findsOneWidget);
      expect(calls.where((c) => c.method == 'capture.replay'), isEmpty);

      // Valid batch: 4 iterations, concurrency 2, interval 0
      await tester.enterText(find.byKey(const ValueKey('replay-repeat-iterations')), '4');
      await tester.enterText(find.byKey(const ValueKey('replay-repeat-concurrency')), '2');
      await tester.enterText(find.byKey(const ValueKey('replay-repeat-interval')), '0');
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Send').last);
      await tester.pumpAndSettle();

      expect(calls.where((c) => c.method == 'capture.replay'), hasLength(4));
      expect(peakInFlight, 2);
      expect(find.byKey(const ValueKey('replay-batch-summary')), findsOneWidget);
      expect(find.text('4 / 4'), findsOneWidget);
      expect(find.text('2xx: 3 · 5xx: 1'), findsOneWidget);
      expect(find.byKey(const ValueKey('replay-batch-results')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('replay-batch-run-2')));
      await tester.tap(find.byKey(const ValueKey('replay-batch-run-2')));
      await tester.pumpAndSettle();
      expect(openedRecords, ['replayed-2']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('cancels all active in-flight requests and stops remaining iterations', (tester) async {
      final pending = <String, Completer<Json>>{};
      final cancelledIds = <String>[];

      await mount(tester, (call) async {
        if (call.method == 'capture.replay') {
          final reqId = json(call.arguments)['requestId'] as String;
          final c = Completer<Json>();
          pending[reqId] = c;
          return c.future;
        }
        if (call.method == 'capture.replay.cancel') {
          final reqId = json(call.arguments)['requestId'] as String;
          cancelledIds.add(reqId);
          final c = pending.remove(reqId);
          if (c != null && !c.isCompleted) c.completeError(PlatformException(code: 'CANCELLED', message: 'cancelled'));
          return true;
        }
        return null;
      });

      openPage(
        tester.element(find.byType(HomePage, skipOffstage: false)),
        const RequestReplayPage(id: 'orig-2', request: sampleRequest),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const ValueKey('replay-repeat-toggle')));
      await tester.tap(find.byKey(const ValueKey('replay-repeat-toggle')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const ValueKey('replay-repeat-iterations')), '6');
      await tester.enterText(find.byKey(const ValueKey('replay-repeat-concurrency')), '2');
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Send').last);
      await tester.pump();
      await tester.pump();

      expect(pending, hasLength(2));
      expect(find.byTooltip('Cancel replay').hitTestable(), findsOneWidget);

      await tester.tap(find.byTooltip('Cancel replay').last);
      await tester.pumpAndSettle();

      expect(cancelledIds, hasLength(2));
      expect(calls.where((c) => c.method == 'capture.replay'), hasLength(2));
      expect(find.text('0 / 6 (Stopped)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
