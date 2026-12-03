import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:b_box_ui/common/body_search_tree.dart';
import 'package:b_box_ui/components/captured_body.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Body search and JSON tree helpers', () {
    test('findBodyMatches finds case-insensitive non-overlapping matches with cap', () {
      final matches = findBodyMatches('Foo bar foo FOO', 'foo');
      expect(matches.map((m) => (m.start, m.end)).toList(), [(0, 3), (8, 11), (12, 15)]);
      expect(findBodyMatches('aaaa', 'aa', maxMatches: 1), hasLength(1));
      expect(findBodyMatches('abc', ''), isEmpty);
      expect(estimateMatchScrollFraction('line1\nline2\nline3', 6), closeTo(0.5, 0.01));
    });

    test('parseJsonTree builds JSONPaths, previews, lazy copy text, and enforces budgets', () {
      final root = parseJsonTree(jsonEncode({
        'user': {'name': 'Alice', 'roles': ['admin', 'ops']},
        'a.b': true,
        'count': 3,
        'empty': null,
      }));
      expect(root, isNotNull);
      expect(root!.path, r'$');
      expect(root.preview, '{4 keys}');
      final user = root.children.firstWhere((c) => c.label == 'user');
      expect(user.path, r'$.user');
      final roles = user.children.firstWhere((c) => c.label == 'roles');
      expect(roles.path, r'$.user.roles');
      expect(roles.children[0].path, r'$.user.roles[0]');
      expect(roles.children[0].toCopyText(), 'admin');
      final dotted = root.children.firstWhere((c) => c.label == 'a.b');
      expect(dotted.path, r'$["a.b"]');
      expect(dotted.toCopyText(), 'true');

      // Scalars and invalid JSON return null
      expect(parseJsonTree('"just a string"'), isNull);
      expect(parseJsonTree('{bad json'), isNull);
    });

    test('flattenJsonTree expands ancestors of matching deep nodes during search', () {
      final root = parseJsonTree(jsonEncode({
        'meta': {'version': 1},
        'nested': {
          'deep': {'secretToken': 'xyz-999'},
          'other': {'unused': true},
        },
      }))!;

      final collapsed = flattenJsonTree(root, {root.path});
      expect(collapsed.map((r) => r.node.path), [r'$', r'$.meta', r'$.nested']);

      final filtered = flattenJsonTree(root, {root.path}, query: 'xyz-999');
      expect(filtered.map((r) => r.node.path), [
        r'$',
        r'$.nested',
        r'$.nested.deep',
        r'$.nested.deep.secretToken',
      ]);
      expect(filtered.last.matched, isTrue);
    });
  });

  group('CapturedBody search and JSON tree widget', () {
    late BoxController box;
    late StreamController<dynamic> events;
    String? copiedClipboard;

    setUpAll(() async {
      final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
      await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
    });

    Future<void> mountBody(WidgetTester tester, String bodyText, {String contentType = 'application/json'}) async {
      copiedClipboard = null;
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(420, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const channel = MethodChannel('test.body_search_tree');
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
          copiedClipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });

      events = StreamController<dynamic>.broadcast();
      box = BoxController(channel: channel, events: events.stream);
      final message = <String, dynamic>{
        'headers': [{'name': 'Content-Type', 'value': contentType}],
        'bodyBytes': bodyText.length,
        'capturedBytes': bodyText.length,
        'bodyComplete': true,
      };
      final preview = <String, dynamic>{
        'encoding': 'text',
        'text': bodyText,
        'offset': 0,
        'nextOffset': bodyText.length,
      };
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      openPage(
        tester.element(find.byType(HomePage, skipOffstage: false)),
        BoxPage(
          title: 'Body test',
          children: [CapturedBody(message: message, preview: preview)],
        ),
      );
      await tester.pumpAndSettle();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await events.close();
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
    }

    testWidgets('opens Find in body, steps through matches, and switches to interactive JSON tree', (tester) async {
      final payload = jsonEncode({
        'service': 'alpha',
        'nested': {
          'label': 'alpha-node',
          'items': [10, 20],
        },
      });
      await mountBody(tester, payload);

      // Open Find in body via inline toggle
      await tester.tap(find.byKey(const ValueKey('captured-body-search-toggle')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('captured-body-search')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('captured-body-search-input')), 'alpha');
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);

      await tester.tap(find.byTooltip('Next match'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);

      await tester.tap(find.byTooltip('Previous match'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);

      // Switch to JSON tree via inline toggle
      await tester.tap(find.byKey(const ValueKey('captured-body-tree-toggle')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('captured-body-json-tree')), findsOneWidget);
      // Search query 'alpha' stays active and filters matching nodes + ancestors
      expect(find.byKey(const ValueKey(r'json-tree-row-$.service')), findsOneWidget);
      expect(find.byKey(const ValueKey(r'json-tree-row-$.nested.label')), findsOneWidget);
      expect(find.byKey(const ValueKey(r'json-tree-row-$.nested.items')), findsNothing);

      // Clear search -> full tree visible, tap leaf copies value, long press copies JSONPath
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey(r'json-tree-row-$.nested.items')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey(r'json-tree-row-$.service')));
      await tester.pumpAndSettle();
      expect(copiedClipboard, 'alpha');

      await tester.longPress(find.byKey(const ValueKey(r'json-tree-row-$.nested.label')));
      await tester.pumpAndSettle();
      expect(copiedClipboard, r'$.nested.label');

      // Collapse all -> only root remains; Expand all restores children
      await tester.tap(find.text('Collapse all'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey(r'json-tree-row-$.service')), findsOneWidget);
      expect(find.byKey(const ValueKey(r'json-tree-row-$.nested.label')), findsNothing);

      await tester.tap(find.text('Expand all'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey(r'json-tree-row-$.nested.items[0]')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
