import 'dart:async';
import 'dart:io';

import 'package:b_box_ui/common/traffic_analytics.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/request_analytics.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Traffic analytics calculation', () {
    test('handles empty captures cleanly', () {
      final result = computeTrafficAnalytics(const []);
      expect(result.isEmpty, isTrue);
      expect(result.totalRequests, 0);
      expect(result.successRate, 0);
      expect(result.hosts, isEmpty);
      expect(result.slowest, isEmpty);
    });

    test('aggregates status classes, latency percentiles, hosts, types, and slowest requests', () {
      final result = computeTrafficAnalytics([
        {
          'id': 'dom-1',
          'domainOnly': true,
          'url': 'https://sni.example.test',
          'method': 'TLS',
          'protocol': 'TLS',
          'complete': true,
        },
        {
          'id': 'req-1',
          'url': 'https://api.example.test/v1/users',
          'method': 'GET',
          'protocol': 'HTTP/2.0',
          'status': 200,
          'contentType': 'application/json; charset=utf-8',
          'durationMs': 100,
          'bytes': 2048,
          'complete': true,
        },
        {
          'id': 'req-2',
          'url': 'https://api.example.test/v1/orders',
          'method': 'POST',
          'protocol': 'HTTP/2.0',
          'status': 502,
          'contentType': 'application/json',
          'durationMs': 1250,
          'bytes': 512,
          'complete': true,
        },
        {
          'id': 'req-3',
          'url': 'https://cdn.example.test/app.js',
          'method': 'GET',
          'protocol': 'HTTP/1.1',
          'status': 304,
          'contentType': 'application/javascript',
          'durationMs': 40,
          'bytes': 4096,
          'complete': true,
        },
        {
          'id': 'req-4',
          'url': 'https://api.example.test/v1/missing',
          'method': 'GET',
          'protocol': 'HTTP/2.0',
          'status': 404,
          'contentType': 'text/plain',
          'durationMs': 300,
          'bytes': 128,
          'complete': true,
        },
        {
          'id': 'req-5',
          'url': 'https://broken.example.test/timeout',
          'method': 'GET',
          'protocol': 'HTTP/1.1',
          'status': 0,
          'error': 'i/o timeout',
          'durationMs': 5000,
          'bytes': 0,
          'complete': true,
        },
        {
          'id': 'req-6',
          'url': 'https://stream.example.test/live',
          'method': 'GET',
          'protocol': 'HTTP/1.1',
          'status': 0,
          'durationMs': 0,
          'bytes': 256,
          'complete': false,
        },
        {
          'id': 'ws-frame-1',
          'url': 'wss://api.example.test/ws',
          'method': 'GET',
          'protocol': 'WebSocket',
          'direction': 'server',
          'durationMs': 0,
          'bytes': 1024,
          'complete': true,
        },
      ]);

      expect(result.domainOnlyCount, 1);
      expect(result.totalRequests, 7);
      expect(result.completedRequests, 6);
      expect(result.activeRequests, 1);
      expect(result.errorRequests, 3);
      expect(result.successRate, closeTo(50.0, 0.1));
      expect(result.totalBytes, 2048 + 512 + 4096 + 128 + 256 + 1024);

      expect(result.statusCounts.s2xx, 1);
      expect(result.statusCounts.s3xx, 1);
      expect(result.statusCounts.s4xx, 1);
      expect(result.statusCounts.s5xx, 1);
      expect(result.statusCounts.failed, 1);
      expect(result.statusCounts.active, 1);
      expect(result.statusCounts.other, 1);

      // Durations exclude active req-6 and ws-frame-1 -> [40, 100, 300, 1250, 5000]
      expect(result.p50DurationMs, 300);
      expect(result.maxDurationMs, 5000);
      expect(result.avgDurationMs, ((40 + 100 + 300 + 1250 + 5000) / 5).round());

      expect(result.hosts.first.host, 'api.example.test');
      expect(result.hosts.first.requests, 4);
      expect(result.hosts.first.errors, 2);

      expect(result.slowest.first.id, 'req-5');
      expect(result.slowest[1].id, 'req-2');

      expect(result.types.first.label, 'JSON');
      expect(result.types.first.requests, 2);

      final report = result.toReportText(scope: 'Captured · host:api.example.test');
      expect(report, contains('Scope: Captured · host:api.example.test'));
      expect(report, contains('Requests: 7'));
      expect(report, contains('api.example.test: 4 req, 2 err'));
      expect(report, contains('5000 ms · GET ERR · https://broken.example.test/timeout'));
    });
  });

  group('RequestAnalyticsPage widget', () {
    late BoxController box;
    late StreamController<dynamic> events;
    String? copied;

    setUpAll(() async {
      final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
      await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
    });

    Future<void> mountAnalytics(
      WidgetTester tester, {
      required List<Map<String, dynamic>> items,
      Map<String, dynamic>? detailById,
      String query = '',
    }) async {
      copied = null;
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(420, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const channel = MethodChannel('test.traffic_analytics');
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
          return {
            'state': {'active': true},
            'page': {
              'ids': items.map((e) => e['id']).toList(),
              'versions': {for (final e in items) e['id'].toString(): 'v1'},
              'items': items,
              'capturedTotal': items.length,
              'harCount': items.length,
              'hasMore': false,
              'represented': const [],
            },
          };
        }
        if (call.method == 'capture.detail') {
          final id = (call.arguments as Map)['id']?.toString();
          return detailById?[id];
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
        RequestAnalyticsPage(query: query),
      );
      await tester.pumpAndSettle();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await events.close();
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
    }

    testWidgets('renders analytics sections, copies report & host, and opens slow request detail', (tester) async {
      await mountAnalytics(
        tester,
        query: 'host:api.example.test',
        items: [
          {
            'id': 'slow-1',
            'url': 'https://api.example.test/v1/report',
            'method': 'POST',
            'protocol': 'HTTP/2.0',
            'status': 500,
            'contentType': 'application/json',
            'durationMs': 1420,
            'bytes': 4096,
            'complete': true,
          },
          {
            'id': 'fast-1',
            'url': 'https://api.example.test/v1/ping',
            'method': 'GET',
            'protocol': 'HTTP/2.0',
            'status': 200,
            'contentType': 'application/json',
            'durationMs': 60,
            'bytes': 512,
            'complete': true,
          },
        ],
        detailById: {
          'slow-1': {
            'id': 'slow-1',
            'complete': true,
            'durationMs': 1420,
            'metadata': {'host': 'api.example.test'},
            'request': {'url': 'https://api.example.test/v1/report', 'method': 'POST', 'protocol': 'HTTP/2.0', 'bodyComplete': true},
            'response': {'status': 500, 'bodyComplete': true},
          },
        },
      );

      expect(find.byKey(const ValueKey('analytics-scope')), findsOneWidget);
      expect(find.byKey(const ValueKey('analytics-overview')), findsOneWidget);
      expect(find.text('50.0%'), findsOneWidget);

      await tester.tap(find.byTooltip('Copy analytics report'));
      await tester.pumpAndSettle();
      expect(copied, contains('B-box Traffic Analytics'));
      expect(copied, contains('1420 ms · POST 500 · https://api.example.test/v1/report'));

      final scrollable = find.descendant(
        of: find.byType(RequestAnalyticsPage),
        matching: find.byType(Scrollable),
      ).first;

      final statusSection = find.byKey(const ValueKey('analytics-status'));
      await tester.scrollUntilVisible(statusSection, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
      expect(statusSection, findsOneWidget);

      final slowTile = find.byKey(const ValueKey('analytics-slow-slow-1'));
      await tester.scrollUntilVisible(slowTile, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
      await tester.tap(slowTile);
      await tester.pumpAndSettle();

      expect(find.byType(RequestDetailPage), findsOneWidget);
      tester.element(find.byType(RequestDetailPage)).safeNestedPop();
      await tester.pumpAndSettle();

      final hostTile = find.byKey(const ValueKey('analytics-host-api.example.test'));
      await tester.scrollUntilVisible(hostTile, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
      await tester.tap(hostTile);
      await tester.pumpAndSettle();
      expect(copied, 'api.example.test');
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows empty state when no captured requests match', (tester) async {
      await mountAnalytics(tester, items: const []);
      expect(find.text('No captured requests yet'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
