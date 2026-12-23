import 'dart:async';

import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/mcp.dart';
import 'package:b_box_ui/pages/tools.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late StreamController<dynamic> events;
  late List<MethodCall> calls;
  late Json mcpState;

  Json makeState({
    bool running = false,
    int port = 19080,
    int activeSessions = 0,
    bool redactSensitiveData = true,
    bool allowCaptureRead = true,
    bool allowConfigRead = true,
    bool allowAppControl = false,
    bool allowConfigWrite = false,
    List<Json> audit = const [],
  }) => {
        'running': running,
        'activeSessions': activeSessions,
        'error': null,
        'config': {
          'host': '127.0.0.1',
          'port': port,
          'path': '/mcp',
          'endpoint': 'http://127.0.0.1:$port/mcp',
          'maskedToken': 'bbox_mcp_••••••••abcd',
          'redactSensitiveData': redactSensitiveData,
          'allowCaptureRead': allowCaptureRead,
          'allowConfigRead': allowConfigRead,
          'allowAppControl': allowAppControl,
          'allowConfigWrite': allowConfigWrite,
        },
        'audit': audit,
      };

  Future<void> mount(WidgetTester tester, {bool remote = false, Json? initialMcp}) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    calls = [];
    mcpState = initialMcp ?? makeState();

    const channel = MethodChannel('test.mcp');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'ready') {
        return {
          'version': '1.0.5',
          'coreVersion': '1.15.0',
          'preferences': {'theme': 'light'},
          'profiles': [{'id': 1, 'name': 'Default'}],
          'dashboard': {
            'status': 'Started',
            'selectedProfileId': 1,
            if (remote) ...{'remote': 'Server', 'remoteConnected': true},
          },
        };
      }
      if (call.method == 'mcp.snapshot') return mcpState;
      if (call.method == 'mcp.start') {
        mcpState = {...mcpState, 'running': true};
        return mcpState;
      }
      if (call.method == 'mcp.stop') {
        mcpState = {...mcpState, 'running': false, 'activeSessions': 0};
        return mcpState;
      }
      if (call.method == 'mcp.configure') {
        final args = json(call.arguments);
        final nextConfig = {...json(mcpState['config']), ...args};
        final port = (nextConfig['port'] as num?)?.toInt() ?? 19080;
        nextConfig['endpoint'] = 'http://127.0.0.1:$port/mcp';
        mcpState = {...mcpState, 'config': nextConfig};
        return mcpState;
      }
      if (call.method == 'mcp.rotateToken') {
        final nextConfig = {...json(mcpState['config']), 'maskedToken': 'bbox_mcp_••••••••wxyz'};
        mcpState = {...mcpState, 'activeSessions': 0, 'config': nextConfig};
        return mcpState;
      }
      if (call.method == 'mcp.credentials') {
        return {
          'token': 'bbox_mcp_secret_token_value',
          'endpoint': json(mcpState['config'])['endpoint'],
          'clientConfig': '{"mcpServers":{"b-box":{"url":"http://127.0.0.1:19080/mcp"}}}',
        };
      }
      if (call.method == 'mcp.clearAudit') {
        mcpState = {...mcpState, 'audit': const <Json>[]};
        return mcpState;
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

  testWidgets('ToolsPage opens McpServerPage and toggles server and permissions safely', (tester) async {
    await mount(
      tester,
      initialMcp: makeState(
        audit: [
          {'id': 1, 'timestamp': 1793030400000, 'method': 'tools/call', 'tool': 'get_app_status', 'status': 'ok', 'summary': '', 'durationMs': 4},
        ],
      ),
    );

    await tester.tap(find.text('Tools').last);
    await tester.pumpAndSettle();
    expect(find.byType(ToolsPage), findsOneWidget);

    final entry = find.descendant(of: find.byType(ToolsPage), matching: find.text('MCP server'));
    await Scrollable.ensureVisible(tester.element(entry), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.byType(McpServerPage), findsOneWidget);
    expect(find.text('http://127.0.0.1:19080/mcp'), findsOneWidget);
    expect(find.text('bbox_mcp_••••••••abcd'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('mcp-port')), matching: find.byType(GlyphIcon)), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('mcp-sessions')), matching: find.byType(GlyphIcon)), findsOneWidget);

    Future<void> scrollTo(Finder finder) async {
      final scrollable = find.descendant(of: find.byType(McpServerPage), matching: find.byType(Scrollable)).first;
      if (finder.evaluate().isEmpty) {
        await tester.scrollUntilVisible(finder, 200, scrollable: scrollable);
        await tester.pumpAndSettle();
      }
      await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
      await tester.pumpAndSettle();
    }

    // Start MCP server
    await tester.tap(find.byKey(const ValueKey('mcp-running-toggle')));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'mcp.start'), hasLength(1));

    // Rotate token requires confirmation
    await scrollTo(find.byKey(const ValueKey('mcp-rotate-token')));
    await tester.tap(find.byKey(const ValueKey('mcp-rotate-token')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rotate'));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'mcp.rotateToken'), hasLength(1));
    expect(find.text('bbox_mcp_••••••••wxyz'), findsOneWidget);

    // Disabling sensitive data redaction requires confirmation
    await scrollTo(find.byKey(const ValueKey('mcp-redact-toggle')));
    await tester.tap(find.byKey(const ValueKey('mcp-redact-toggle')));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'mcp.configure'), isEmpty);
    await tester.tap(find.text('Disable'));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'mcp.configure'), hasLength(1));
    expect(json(calls.last.arguments)['redactSensitiveData'], isFalse);

    // Enabling config write requires confirmation
    await scrollTo(find.byKey(const ValueKey('mcp-config-write-toggle')));
    await tester.tap(find.byKey(const ValueKey('mcp-config-write-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enable'));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'mcp.configure'), hasLength(2));
    expect(json(calls.last.arguments)['allowConfigWrite'], isTrue);

    // Recent audit activity appears at the bottom section
    await scrollTo(find.text('get_app_status'));
    expect(find.text('get_app_status'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });

  testWidgets('McpServerPage shows local-only empty state during remote session', (tester) async {
    await mount(tester, remote: true);
    openPage(tester.element(find.byType(HomePage)), const McpServerPage());
    await tester.pumpAndSettle();
    expect(find.text('MCP server is only available for the local service'), findsOneWidget);
    expect(calls.where((c) => c.method.startsWith('mcp.')), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
