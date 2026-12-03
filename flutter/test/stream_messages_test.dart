import 'dart:async';
import 'dart:io';

import 'package:b_box_ui/common/stream_messages.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/pages/stream_injection.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Stream messages timeline helpers', () {
    test('buildStreamMessageQuery wraps plain terms in body search and preserves structured filters', () {
      expect(buildStreamMessageQuery('   '), '');
      expect(buildStreamMessageQuery('hello world'), 'body:"hello world"');
      expect(buildStreamMessageQuery('"type":"ping"'), "body:'\"type\":\"ping\"'");
      expect(buildStreamMessageQuery('body:alpha min-bytes:16'), 'body:alpha min-bytes:16');
      expect(buildStreamMessageQuery('-body:heartbeat'), '-body:heartbeat');
    });

    test('summarizeStreamMessages counts directions and total bytes', () {
      final stats = summarizeStreamMessages([
        {'direction': 'client', 'bytes': 12},
        {'direction': 'server', 'bytes': 28},
        {'direction': 'server', 'bytes': 60},
      ], total: 10);
      expect(stats.total, 10);
      expect(stats.loaded, 3);
      expect(stats.clientCount, 1);
      expect(stats.serverCount, 2);
      expect(stats.totalBytes, 100);
    });

    test('formatStreamTimestamp and formatStreamDelta format times and relative offsets', () {
      expect(formatStreamTimestamp(null), '');
      expect(formatStreamTimestamp(0), '');
      expect(formatStreamTimestamp(1700000000123), matches(RegExp(r'^\d{2}:\d{2}:\d{2}\.\d{3}$')));
      expect(formatStreamDelta(1000, 1000), '+0 ms');
      expect(formatStreamDelta(1250, 1000), '+250 ms');
      expect(formatStreamDelta(3500, 1000), '+2.50 s');
      expect(formatStreamDelta(125500, 1000), '+2m 4.5s');
      expect(formatStreamDelta(900, 1000), '');
    });
  });

  group('Stream messages timeline widget', () {
    late BoxController box;
    late StreamController<dynamic> events;
    late List<MethodCall> calls;

    setUpAll(() async {
      final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
      await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
    });

    Future<void> mountDetail(
      WidgetTester tester, {
      required String id,
      required Future<dynamic> Function(MethodCall call) handler,
    }) async {
      calls = [];
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(420, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const channel = MethodChannel('test.stream_messages');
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
      openPage(
        tester.element(find.byType(HomePage, skipOffstage: false)),
        RequestDetailPage(id: id),
      );
      await tester.pumpAndSettle();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await events.close();
        messenger.setMockMethodCallHandler(channel, null);
      });
    }

    testWidgets('WebSocket handshake opens live filterable messages timeline and drills into frames', (tester) async {
      final allMessages = <Map<String, dynamic>>[
        {
          'id': 'ws-m1', 'url': 'wss://chat.test/live', 'method': 'WS', 'protocol': 'WebSocket',
          'startedAt': 1700000001000, 'bytes': 24, 'complete': true,
          'streamId': 'stream-ws-1', 'parentId': 'ws-handshake', 'direction': 'client', 'opcode': 1,
        },
        {
          'id': 'ws-m2', 'url': 'wss://chat.test/live', 'method': 'WS', 'protocol': 'WebSocket',
          'startedAt': 1700000001350, 'bytes': 64, 'complete': true, 'injected': true,
          'streamId': 'stream-ws-1', 'parentId': 'ws-handshake', 'direction': 'server', 'opcode': 2,
        },
        {
          'id': 'ws-m3', 'url': 'wss://chat.test/live', 'method': 'WS', 'protocol': 'WebSocket',
          'startedAt': 1700000002500, 'bytes': 40, 'complete': true,
          'streamId': 'stream-ws-1', 'parentId': 'ws-handshake', 'direction': 'server', 'opcode': 1,
        },
      ];

      await mountDetail(tester, id: 'ws-handshake', handler: (call) async {
        if (call.method == 'capture.detail') {
          final reqId = (call.arguments as Map)['id'];
          if (reqId == 'ws-handshake') {
            return {
              'id': 'ws-handshake', 'complete': true, 'streamActive': true, 'startedAt': 1700000000500,
              'metadata': {'streamId': 'stream-ws-1'},
              'request': {'url': 'wss://chat.test/live', 'method': 'GET', 'protocol': 'HTTP/1.1', 'bodyComplete': true},
              'response': {'status': 101, 'bodyComplete': true, 'headers': [{'name': 'Upgrade', 'value': 'websocket'}]},
            };
          }
          return {
            'id': reqId, 'complete': true, 'streamActive': true, 'startedAt': 1700000001000,
            'metadata': {'streamId': 'stream-ws-1', 'parentId': 'ws-handshake', 'direction': 'client', 'opcode': 1},
            'request': {'url': 'wss://chat.test/live', 'method': 'WS', 'protocol': 'WebSocket', 'bodyComplete': true, 'bodyBytes': 24, 'capturedBytes': 24},
            'response': {'bodyComplete': true},
            'requestPreview': {'encoding': 'text', 'text': '{"hello":"alpha"}', 'source': 'decoded'},
          };
        }
        if (call.method == 'capture.query') {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          var list = allMessages.where((m) => m['parentId'] == args['parentId']).toList();
          if ((args['direction'] as String? ?? '').isNotEmpty) {
            list = list.where((m) => m['direction'] == args['direction']).toList();
          }
          if ((args['opcode'] as int? ?? 0) != 0) {
            list = list.where((m) => m['opcode'] == args['opcode']).toList();
          }
          if ((args['query'] as String? ?? '').contains('alpha')) {
            list = list.where((m) => m['id'] == 'ws-m1').toList();
          }
          if (args['sort'] == 'Created') {
            list = list.reversed.toList();
          }
          final ids = list.map((m) => m['id'] as String).toList();
          return {
            'page': {
              'ids': ids,
              'versions': {for (final id in ids) id: 'v1'},
              'items': list,
              'total': list.length,
              'hasMore': false,
            },
          };
        }
        return null;
      });

      final viewMessages = find.byKey(const ValueKey('view-stream-messages'));
      await tester.ensureVisible(viewMessages);
      await tester.tap(viewMessages);
      await tester.pumpAndSettle();

      final initialQuery = Map<String, dynamic>.from(
        calls.lastWhere((c) => c.method == 'capture.query').arguments as Map,
      );
      expect(initialQuery['parentId'], 'ws-handshake');
      expect(initialQuery['sort'], 'Oldest');
      expect(find.byKey(const ValueKey('stream-msg:ws-m1')), findsOneWidget);
      expect(find.byKey(const ValueKey('stream-msg:ws-m2')), findsOneWidget);
      expect(find.byKey(const ValueKey('stream-msg:ws-m3')), findsOneWidget);
      expect(find.textContaining('Messages (3)'), findsOneWidget);
      expect(find.textContaining('Injected'), findsOneWidget);

      // Filter by Server direction and Binary opcode
      await tester.tap(find.byKey(const ValueKey('stream-dir-server')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('stream-msg:ws-m1')), findsNothing);
      expect(find.byKey(const ValueKey('stream-msg:ws-m2')), findsOneWidget);
      expect(find.byKey(const ValueKey('stream-msg:ws-m3')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('stream-opcode-binary')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('stream-msg:ws-m2')), findsOneWidget);
      expect(find.byKey(const ValueKey('stream-msg:ws-m3')), findsNothing);

      // Clear filters via All + Binary toggle and search payload
      await tester.tap(find.byKey(const ValueKey('stream-dir-all')));
      await tester.tap(find.byKey(const ValueKey('stream-opcode-binary')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('stream-messages-search')), 'alpha');
      await tester.pumpAndSettle();
      final searchQuery = Map<String, dynamic>.from(
        calls.lastWhere((c) => c.method == 'capture.query').arguments as Map,
      );
      expect(searchQuery['query'], 'body:"alpha"');
      expect(find.byKey(const ValueKey('stream-msg:ws-m1')), findsOneWidget);
      expect(find.byKey(const ValueKey('stream-msg:ws-m2')), findsNothing);

      // Toggle ordering to Newest first
      await tester.tap(find.byKey(const ValueKey('stream-order-toggle')));
      await tester.pumpAndSettle();
      final newestQuery = Map<String, dynamic>.from(
        calls.lastWhere((c) => c.method == 'capture.query').arguments as Map,
      );
      expect(newestQuery['sort'], 'Created');

      // Quick inject opens StreamInjectionPage
      await tester.tap(find.byKey(const ValueKey('stream-timeline-inject')));
      await tester.pumpAndSettle();
      expect(find.byType(StreamInjectionPage), findsOneWidget);
      expect(tester.widget<StreamInjectionPage>(find.byType(StreamInjectionPage)).websocket, isTrue);

      // Pop injector and tap a frame to inspect its message details
      tester.element(find.byType(StreamInjectionPage)).safeNestedPop();
      await tester.pumpAndSettle();
      final msgRow = find.byKey(const ValueKey('stream-msg:ws-m1'));
      await tester.ensureVisible(msgRow);
      await tester.tap(msgRow);
      await tester.pumpAndSettle();
      expect(find.text('Message details'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('TCP stream parent shows messages timeline without WebSocket opcode chips', (tester) async {
      await mountDetail(tester, id: 'tcp-stream', handler: (call) async {
        if (call.method == 'capture.detail') {
          return {
            'id': 'tcp-stream', 'complete': true, 'streamActive': false, 'startedAt': 1700000005000,
            'metadata': {'rawTCP': true, 'streamId': 'stream-tcp-1'},
            'request': {'url': 'tls://broker.test:8883', 'method': 'TCP', 'protocol': 'TLS/TCP', 'bodyComplete': true},
            'response': {'status': 0, 'bodyComplete': true},
          };
        }
        if (call.method == 'capture.query') {
          return {
            'page': {
              'ids': ['tcp-m1'],
              'versions': {'tcp-m1': 'v1'},
              'items': [
                {
                  'id': 'tcp-m1', 'url': 'tls://broker.test:8883', 'method': 'TCP', 'protocol': 'TLS/TCP',
                  'startedAt': 1700000005120, 'bytes': 16, 'complete': true,
                  'parentId': 'tcp-stream', 'direction': 'client',
                },
              ],
              'total': 1,
              'hasMore': false,
            },
          };
        }
        return null;
      });

      final viewMessages = find.byKey(const ValueKey('view-stream-messages'));
      await tester.ensureVisible(viewMessages);
      await tester.tap(viewMessages);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('stream-dir-client')), findsOneWidget);
      expect(find.byKey(const ValueKey('stream-opcode-text')), findsNothing);
      expect(find.byKey(const ValueKey('stream-opcode-binary')), findsNothing);
      expect(find.byKey(const ValueKey('stream-timeline-inject')), findsNothing);
      expect(find.byKey(const ValueKey('stream-msg:tcp-m1')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
