import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:b_box_ui/common/request_collection.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/request_collection.dart';
import 'package:b_box_ui/pages/request_composer.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SavedRequestTemplate', () {
    test('generates default names, serializes headers/body, filters, and formats cURL', () {
      expect(
        SavedRequestTemplate.defaultName('post', 'https://api.example.com/v1/login'),
        'POST api.example.com/v1/login',
      );
      expect(
        SavedRequestTemplate.defaultName('GET', 'https://example.com/'),
        'GET example.com',
      );

      final item = SavedRequestTemplate.fromJson({
        'id': 'tpl-1',
        'name': 'Auth Login',
        'folder': 'Auth',
        'method': 'post',
        'url': 'https://api.example.com/v1/login',
        'headers': [
          {'name': 'Content-Type', 'value': 'application/json'},
          {'name': 'X-Env', 'value': 'staging'},
        ],
        'bodyFormat': 'UTF-8',
        'body': '{"user":"demo"}',
        'updatedAt': 1000,
      });

      expect(item.method, 'POST');
      expect(item.bodyFormat, 'Text');
      expect(item.headersText, 'Content-Type: application/json\nX-Env: staging');
      expect(item.matchesQuery('auth staging'), isTrue);
      expect(item.matchesQuery('production'), isFalse);

      final curl = item.toCurl();
      expect(curl, contains('curl'));
      expect(curl, contains('https://api.example.com/v1/login'));
      expect(curl, contains('Content-Type: application/json'));
      expect(curl, contains('{"user":"demo"}'));
    });

    test('extracts sorted unique folder names', () {
      final folders = extractCollectionFolders(const [
        SavedRequestTemplate(id: '1', name: 'A', folder: 'Staging', method: 'GET', url: 'https://a.test'),
        SavedRequestTemplate(id: '2', name: 'B', folder: '', method: 'GET', url: 'https://b.test'),
        SavedRequestTemplate(id: '3', name: 'C', folder: 'auth', method: 'POST', url: 'https://c.test'),
        SavedRequestTemplate(id: '4', name: 'D', folder: 'Staging', method: 'GET', url: 'https://d.test'),
      ]);
      expect(folders, ['auth', 'Staging']);
    });
  });

  group('RequestCollectionPage & integrations', () {
    late BoxController box;
    late StreamController<dynamic> events;
    late List<Map<String, dynamic>> storedItems;
    late List<(String, Map<String, dynamic>)> calls;
    String? copiedText;
    Json? captureDetail;

    setUpAll(() async {
      final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
      await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
    });

    Future<void> mount(WidgetTester tester, {List<Map<String, dynamic>> initial = const []}) async {
      storedItems = [for (final item in initial) Map<String, dynamic>.from(item)];
      calls = [];
      copiedText = null;

      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(420, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const channel = MethodChannel('test.request_collection');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText = (call.arguments as Map)['text']?.toString();
        }
        return null;
      });
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments is Map ? Map<String, dynamic>.from(call.arguments as Map) : <String, dynamic>{};
        calls.add((call.method, args));
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'preferences': {'theme': 'light'},
            'profiles': [{'id': 1, 'name': 'Default'}],
            'dashboard': {'status': 'Started', 'selectedProfileId': 1},
          };
        }
        if (call.method == 'capture.collection.list') {
          return {'version': 1, 'items': storedItems};
        }
        if (call.method == 'capture.collection.save') {
          final item = Map<String, dynamic>.from(args['item'] as Map);
          final id = (item['id'] ?? '').toString();
          final assigned = id.isEmpty ? 'saved-${storedItems.length + 1}' : id;
          item['id'] = assigned;
          item['updatedAt'] = DateTime.now().millisecondsSinceEpoch;
          final idx = storedItems.indexWhere((existing) => existing['id'] == assigned);
          if (idx >= 0) {
            storedItems[idx] = item;
          } else {
            storedItems.insert(0, item);
          }
          return item;
        }
        if (call.method == 'capture.collection.delete') {
          final id = args['id']?.toString() ?? '';
          storedItems.removeWhere((item) => item['id'] == id);
          return true;
        }
        if (call.method == 'capture.collection.export') {
          return jsonEncode({'version': 1, 'items': storedItems});
        }
        if (call.method == 'capture.collection.import') {
          final decoded = jsonDecode(args['content'].toString());
          final list = decoded is Map ? (decoded['items'] as List) : (decoded as List);
          for (final entry in list) {
            final map = Map<String, dynamic>.from(entry as Map);
            map['id'] ??= 'imp-${storedItems.length + 1}';
            storedItems.insert(0, map);
          }
          return {'imported': list.length, 'total': storedItems.length};
        }
        if (call.method == 'capture.detail') return captureDetail;
        if (call.method == 'capture.query') {
          return {
            'state': {'active': false},
            'page': {'ids': const [], 'versions': const <String, String>{}, 'items': const [], 'represented': const [], 'hasMore': false, 'harCount': 0},
          };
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
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
    }

    testWidgets('filters by folder, creates new template, and opens in composer', (tester) async {
      await mount(tester, initial: [
        {
          'id': 'tpl-auth',
          'name': 'Login',
          'folder': 'Auth',
          'method': 'POST',
          'url': 'https://api.example.com/login',
          'headers': [{'name': 'Content-Type', 'value': 'application/json'}],
          'bodyFormat': 'Text',
          'body': '{"ok":true}',
          'updatedAt': 200,
        },
        {
          'id': 'tpl-ping',
          'name': 'Ping',
          'folder': '',
          'method': 'GET',
          'url': 'https://api.example.com/ping',
          'headers': const <Map<String, dynamic>>[],
          'bodyFormat': 'None',
          'body': '',
          'updatedAt': 100,
        },
      ]);

      openPage(tester.element(find.byType(HomePage, skipOffstage: false)), const RequestCollectionPage());
      await tester.pumpAndSettle();

      expect(find.text('Login'), findsOneWidget);
      expect(find.text('Ping'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('collection-folder-Auth')));
      await tester.pumpAndSettle();
      expect(find.text('Login'), findsOneWidget);
      expect(find.text('Ping'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('saved-request-tpl-auth')));
      await tester.pumpAndSettle();
      expect(find.byType(RequestComposerPage), findsOneWidget);
      final composer = tester.widget<RequestComposerPage>(find.byType(RequestComposerPage));
      expect(composer.initialMethod, 'POST');
      expect(composer.initialUrl, 'https://api.example.com/login');
      expect(composer.initialBody, '{"ok":true}');
      expect(tester.takeException(), isNull);
    });

    testWidgets('composer loads a saved template and saves edits back to collection', (tester) async {
      await mount(tester, initial: [
        {
          'id': 'tpl-1',
          'name': 'Get User',
          'folder': 'Users',
          'method': 'GET',
          'url': 'https://api.example.com/users/1',
          'headers': [{'name': 'Accept', 'value': 'application/json'}],
          'bodyFormat': 'None',
          'body': '',
          'updatedAt': 100,
        },
      ]);

      openPage(tester.element(find.byType(HomePage, skipOffstage: false)), const RequestComposerPage());
      await tester.pumpAndSettle();

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      scaffold.menuItems.singleWhere((i) => i.label == 'Load saved request').onPressed!();
      await tester.pumpAndSettle();

      expect(find.byType(RequestCollectionPage), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('saved-request-tpl-1')));
      await tester.pumpAndSettle();

      expect(find.byType(RequestComposerPage), findsOneWidget);
      final urlText = tester
          .widget<EditableText>(find.descendant(of: find.byKey(const ValueKey('compose-url')), matching: find.byType(EditableText)))
          .controller
          .text;
      expect(urlText, 'https://api.example.com/users/1');

      final updatedScaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      updatedScaffold.menuItems.singleWhere((i) => i.label == 'Save to collection').onPressed!();
      await tester.pumpAndSettle();

      expect(find.byType(SavedRequestEditorPage), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('saved-req-name')), 'Get User v2');
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();

      final saveCall = calls.lastWhere((c) => c.$1 == 'capture.collection.save');
      expect((saveCall.$2['item'] as Map)['name'], 'Get User v2');
      expect((saveCall.$2['item'] as Map)['id'], 'tpl-1');
      expect(tester.takeException(), isNull);
    });

    testWidgets('captured request detail saves HTTP request to collection', (tester) async {
      captureDetail = {
        'id': 'req-save-1',
        'complete': true,
        'metadata': {'host': 'api.example.com', 'destination': 'api.example.com:443'},
        'request': {
          'method': 'POST',
          'url': 'https://api.example.com/v1/orders',
          'protocol': 'HTTP/1.1',
          'bodyComplete': true,
          'bodyBytes': 12,
          'headers': [{'name': 'Content-Type', 'value': 'application/json'}],
        },
        'requestPreview': {'text': '{"item":"a"}', 'encoding': 'text', 'hasMore': false},
        'response': {'status': 201, 'bodyComplete': true, 'headers': const []},
      };
      await mount(tester);

      openPage(
        tester.element(find.byType(HomePage, skipOffstage: false)),
        const RequestDetailPage(id: 'req-save-1'),
      );
      await tester.pumpAndSettle();

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      scaffold.menuItems.singleWhere((i) => i.label == 'Save to collection').onPressed!();
      await tester.pumpAndSettle();

      expect(find.byType(SavedRequestEditorPage), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('saved-req-folder')), 'Orders');
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();

      final saveCall = calls.lastWhere((c) => c.$1 == 'capture.collection.save');
      final savedItem = saveCall.$2['item'] as Map;
      expect(savedItem['method'], 'POST');
      expect(savedItem['url'], 'https://api.example.com/v1/orders');
      expect(savedItem['folder'], 'Orders');
      expect(savedItem['bodyFormat'], 'Text');
      expect(savedItem['body'], '{"item":"a"}');
      expect(tester.takeException(), isNull);
    });

    testWidgets('copies collection JSON from menu without throwing', (tester) async {
      await mount(tester, initial: [
        {
          'id': 'tpl-copy',
          'name': 'Health',
          'folder': '',
          'method': 'GET',
          'url': 'https://example.com/health',
          'headers': const <Map<String, dynamic>>[],
          'bodyFormat': 'None',
          'body': '',
          'updatedAt': 100,
        },
      ]);

      openPage(tester.element(find.byType(HomePage, skipOffstage: false)), const RequestCollectionPage());
      await tester.pumpAndSettle();

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      scaffold.menuItems.singleWhere((i) => i.label == 'Copy collection JSON').onPressed!();
      await tester.pumpAndSettle();

      expect(copiedText, contains('https://example.com/health'));
      expect(tester.takeException(), isNull);
    });
  });
}
