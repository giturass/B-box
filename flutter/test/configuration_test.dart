import 'dart:async';
import 'dart:convert';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:b_box_ui/pages/configuration.dart';
import 'package:b_box_ui/pages/profile_details.dart';
import 'package:b_box_ui/pages/profile_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/errors.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('configuration JSON strips only a leading local-node metadata comment', () {
    const source = '{"url":"https://example.org/path","text":"// b-box-local-nodes: [\\"inner\\"]"}';
    expect(decodeConfigJson('// b-box-local-nodes: ["Local"]\n$source'), jsonDecode(source));
    expect(decodeConfigJson(source), jsonDecode(source));
    expect(() => decodeConfigJson('// unrelated comment\n$source'), throwsFormatException);
    expect(() => decodeConfigJson('// b-box-local-nodes: [1]\n$source'), throwsFormatException);
  });

  test('rewrite lists keep Surge rule lines beside objects', () async {
    const channel = MethodChannel('test.config-lines');
    const line = r"http-response-jq ^https?://api\.example\.test/json$ '.debug = true'";
    final content = jsonEncode({'experimental': {'http_rewrite': {'body_rewrite': [line, {'pattern': 'p', 'phase': 'response', 'jq': '.'}]}}});
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async =>
      call.method == 'profiles.config' ? {'content': content, 'formatted': content, 'revision': 'revision-1', 'stats': {}} : null);
    final box = BoxController(channel: channel, events: const Stream.empty());
    final store = ProfileConfigStore(box, {'id': 7});
    addTearDown(() { store.dispose(); box.dispose(); messenger.setMockMethodCallHandler(channel, null); });
    await store.load();
    final items = store.items(['experimental', 'http_rewrite', 'body_rewrite']);
    expect(items, [line, {'pattern': 'p', 'phase': 'response', 'jq': '.'}]);
    expect(configEntryName(items.first), isNull);
    expect(configEntrySummary(items.first), line);
    expect(configEntrySummary(items.last), jsonEncode(items.last));
    expect(store.items(['experimental', 'missing']), isEmpty);
  });

  test('config changes retain unrelated sing-box fields and rejected writes retain the loaded config', () async {
    const channel = MethodChannel('test.config-store');
    final original = <String, dynamic>{
      'dns': {'servers': [{'type': 'local', 'tag': 'system'}]},
      'route': {'final': 'direct', 'rules': [{'domain_suffix': ['example.org'], 'outbound': 'direct'}]},
      'outbounds': [{'type': 'direct', 'tag': 'direct'}],
      'experimental': {'cache_file': {'enabled': true}},
    };
    const marker = '// b-box-local-nodes: ["Local"]\n';
    String content = marker + jsonEncode(original), revision = 'revision-1';
    Json? written;
    bool reject = false;
    Json wire() => {'content': content, 'formatted': content, 'revision': revision, 'stats': {}};
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'profiles.config') return wire();
      if (call.method == 'profiles.write') {
        final args = json(call.arguments);
        expect(args['revision'], revision);
        if (reject) throw PlatformException(code: 'config', message: 'DNS server does not exist');
        content = marker + (args['content'] as String);
        written = json(decodeConfigJson(content));
        revision = 'revision-2';
        return wire();
      }
      return null;
    });
    final box = BoxController(channel: channel, events: const Stream.empty());
    final store = ProfileConfigStore(box, {'id': 7});
    addTearDown(() { store.dispose(); box.dispose(); messenger.setMockMethodCallHandler(channel, null); });
    await store.load();
    expect(await store.set(['dns', 'disable_cache'], true), isTrue);
    expect(written?['route'], original['route']);
    expect(written?['experimental'], original['experimental']);
    expect(written?['outbounds'], original['outbounds']);
    expect(store.revision, 'revision-2');
    reject = true;
    expect(await store.set(['dns', 'final'], 'missing'), isFalse);
    expect(store.value(['dns', 'final']), isNull);
    expect(store.revision, 'revision-2');
    expect(store.error, 'DNS server does not exist');
    expect(store.saving, isFalse);
  });

  test('a draft opened before a reload cannot overwrite newer configuration', () async {
    const channel = MethodChannel('test.config-revision');
    var revision = 'old', writes = 0;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'profiles.config') return {'formatted': '{}', 'revision': revision};
      if (call.method == 'profiles.write') writes++;
      return null;
    });
    final box = BoxController(channel: channel, events: const Stream.empty());
    final store = ProfileConfigStore(box, {'id': 7});
    addTearDown(() { store.dispose(); box.dispose(); messenger.setMockMethodCallHandler(channel, null); });
    await store.load();
    final draftRevision = store.revision;
    revision = 'new';
    await store.load();
    await expectLater(store.set(['outbounds'], [], expectedRevision: draftRevision, rethrowFailure: true), throwsStateError);
    expect(writes, 0);
    expect(store.revision, 'new');
  });

  testWidgets('MITM, scripts and HTTP rewrite save independently with profile revisions', (tester) async {
    reportFlutterErrors();
    const channel = MethodChannel('test.http-rewrite-config');
    final events = StreamController<dynamic>.broadcast();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var content = jsonEncode({'outbounds': [{'type': 'direct', 'tag': 'kept'}], 'experimental': {'cache_file': {'enabled': true}}});
    var revision = 'before', reject = false;
    Json wire() => {'formatted': content, 'content': content, 'revision': revision};
    final writes = <Json>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') return {
        'version': 'test', 'coreVersion': 'test', 'preferences': {'locale': 'en'}, 'dashboard': {'status': 'Stopped'},
      };
      if (call.method == 'profiles.config') return wire();
      if (call.method == 'profiles.write') {
        final args = json(call.arguments);
        expect(args['revision'], revision);
        if (reject) throw PlatformException(code: 'config', message: 'Invalid rewrite pattern');
        content = args['content'] as String;
        writes.add(json(jsonDecode(content)));
        revision = 'after-${writes.length}';
        return wire();
      }
      return null;
    });
    final box = BoxController(channel: channel, events: events.stream);
    final store = ProfileConfigStore(box, {'id': 7, 'name': 'Profile'});
    await store.load();
    await tester.pumpWidget(BoxApp(controller: box));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      store.dispose();
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpAndSettle();
    openPage(tester.element(find.byType(HomePage)), HttpRewriteConfigPage(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('http-rewrite-enabled')));
    await tester.pumpAndSettle();
    expect(writes.single['outbounds'], [{'type': 'direct', 'tag': 'kept'}]);
    expect(json(writes.single['experimental'])['cache_file'], {'enabled': true});
    expect(store.value(['experimental', 'http_rewrite', 'enabled']), isTrue);
    expect(store.value(MitmConfigPage.path), isNull);
    expect(store.value(ScriptsConfigPage.path), isNull);
    openPage(tester.element(find.byType(HttpRewriteConfigPage)), MitmConfigPage(store: store));
    await tester.pumpAndSettle();
    expect(find.text('Decryption domains'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('mitm-enabled')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mitm-h3')), findsOneWidget);
    expect(store.value([...MitmConfigPage.path, 'h3']), isNull);
    for (final key in ['mitm-h2', 'mitm-h3', 'mitm-skip-server-cert-verify', 'mitm-tcp', 'mitm-block-quic']) {
      final control = find.byKey(ValueKey(key));
      await tester.ensureVisible(control);
      await tester.pumpAndSettle();
      expect(control.hitTestable(), findsOneWidget);
      await tester.tap(control.hitTestable());
      await tester.pumpAndSettle();
    }
    expect(store.value(MitmConfigPage.path), {'enabled': true, 'tcp': true, 'h2': false, 'h3': true, 'skip_server_cert_verify': true, 'block_quic': false});
    expect(store.value(ScriptsConfigPage.path), isNull);
    openPage(tester.element(find.byType(MitmConfigPage)), ScriptsConfigPage(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('scripts-enabled')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('cron-scripts')));
    await tester.tap(find.byKey(const ValueKey('cron-scripts')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add').last);
    await tester.pumpAndSettle();
    final cronDraft = json(jsonDecode(tester.widget<TextField>(find.byType(TextField).last).controller!.text));
    expect(cronDraft['disabled'], isTrue);
    expect(cronDraft['cron'], '0 2 * * *');
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    expect(store.entries([...ScriptsConfigPage.path, 'cron']).single, cronDraft);
    Navigator.pop(tester.element(find.byType(ConfigListPage)));
    await tester.pumpAndSettle();
    Navigator.pop(tester.element(find.byType(ScriptsConfigPage)));
    await tester.pumpAndSettle();
    Navigator.pop(tester.element(find.byType(MitmConfigPage)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('http-rewrite-enabled')));
    await tester.pumpAndSettle();
    expect(store.value(['experimental', 'http_rewrite', 'enabled']), isFalse);
    expect(store.value([...ScriptsConfigPage.path, 'enabled']), isTrue);
    expect(store.value(MitmConfigPage.path), {'enabled': true, 'tcp': true, 'h2': false, 'h3': true, 'skip_server_cert_verify': true, 'block_quic': false});
    expect(json(writes.last['experimental'])['cache_file'], {'enabled': true});
    expect(writes.last['outbounds'], [{'type': 'direct', 'tag': 'kept'}]);
    final savedRevision = revision;
    reject = true;
    expect(await store.set(['experimental', 'http_rewrite', 'body_rewrite'], [{'pattern': '['}]), isFalse);
    expect(store.value(['experimental', 'http_rewrite', 'body_rewrite']), isNull);
    expect(store.value(['experimental', 'http_rewrite', 'enabled']), isFalse);
    expect(store.revision, savedRevision);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('config sheet keeps edits after canceling dismissal and a failed save', (tester) async {
    reportFlutterErrors();
    const channel = MethodChannel('test.config-sheet');
    final events = StreamController<dynamic>.broadcast();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'ready' ? {
      'version': 'test', 'coreVersion': 'test', 'preferences': {'locale': 'en'}, 'dashboard': {'status': 'Stopped'},
    } : null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final box = BoxController(channel: channel, events: events.stream);
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    var reject = true;
    dynamic saved;
    openForm(tester.element(find.byType(HomePage)), ConfigValueEditor(title: 'Edit', initial: const {'type': 'local'}, onSave: (value) async {
      if (reject) throw PlatformException(code: 'config', message: 'Configuration changed; reload it before saving');
      saved = value;
      return true;
    }));
    await tester.pumpAndSettle();
    const draft = '{"type":"local","tag":"system"}';
    await tester.enterText(find.byType(TextField).last, draft);
    await tester.pumpAndSettle();
    expect(tester.widget<BoxEditGuard>(find.byType(BoxEditGuard)).dirty, isTrue);
    expect(SheetProvider.of(tester.element(find.descendant(of: find.byType(ConfigValueEditor), matching: find.byType(Scaffold))))?.onClose, isNotNull);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect(find.byType(ConfigValueEditor), findsOneWidget);
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    expect(find.text('Configuration changed; reload it before saving'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField).last).controller!.text, draft);
    reject = false;
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    expect(saved, {'type': 'local', 'tag': 'system'});
    expect(find.byType(ConfigValueEditor), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });

  for (final (title, section, key) in [
    ('Body Rewrite', 'http_rewrite', 'body_rewrite'),
    ('HTTP scripts', 'scripts', 'http'),
  ]) {
    testWidgets('$title compound match JSON survives a rejected save and keeps other profile settings', (tester) async {
      reportFlutterErrors();
      final channel = MethodChannel('test.compound-match-$section');
      final events = StreamController<dynamic>.broadcast();
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final original = <String, dynamic>{
        'outbounds': [{'type': 'direct', 'tag': 'kept'}],
        'experimental': {
          'cache_file': {'enabled': true},
          'mitm': {'enabled': true, 'hosts': ['example.com']},
          'http_rewrite': {'enabled': false, 'header_rewrite': [
            {'pattern': '.', 'phase': 'request', 'operation': 'add', 'header': 'X-Kept', 'value': '1'},
          ]},
          'scripts': {'enabled': false, 'cron': [{'cron': '0 2 * * *', 'source': r'$done();'}]},
        },
      };
      var content = jsonEncode(original), revision = 'before', reject = true;
      final attempts = <Json>[], writes = <Json>[];
      Json wire() => {'formatted': content, 'content': content, 'revision': revision};
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'ready') return {
          'version': 'test', 'coreVersion': 'test', 'preferences': {'locale': 'en'}, 'dashboard': {'status': 'Stopped'},
        };
        if (call.method == 'profiles.config') return wire();
        if (call.method == 'profiles.write') {
          final args = json(call.arguments);
          expect(args['id'], 7);
          expect(args['revision'], revision);
          attempts.add(args);
          if (reject) throw PlatformException(code: 'config', message: 'Invalid compound match');
          content = args['content'] as String;
          writes.add(json(jsonDecode(content)));
          revision = 'after-${writes.length}';
          return wire();
        }
        return null;
      });
      final box = BoxController(channel: channel, events: events.stream);
      final store = ProfileConfigStore(box, {'id': 7, 'name': 'Profile'});
      await store.load();
      await tester.pumpWidget(BoxApp(controller: box));
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        store.dispose();
        await events.close();
        messenger.setMockMethodCallHandler(channel, null);
      });
      await tester.pumpAndSettle();
      openPage(tester.element(find.byType(HomePage)), section == 'http_rewrite'
        ? HttpRewriteConfigPage(store: store) : ScriptsConfigPage(store: store));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(title));
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Add').last);
      await tester.pumpAndSettle();
      final field = find.descendant(of: find.byType(ConfigValueEditor), matching: find.byType(TextField));
      final initial = json(jsonDecode(tester.widget<TextField>(field).controller!.text));
      expect(initial['disabled'], isTrue);
      expect(initial['pattern'], isA<String>());
      final rule = <String, dynamic>{...initial, 'name': 'Compound rule', 'match': {
        'all': [
          {'subject': 'request.method', 'equals': 'GET'},
          {'any': [
            {'all': [
              {'subject': 'url', 'regex': r'/api\?v=1$'},
              {'subject': 'request.header', 'header': 'X-Client', 'regex': r'(?i)^mobile$'},
            ]},
            {'subject': 'response.status', 'equals': 201},
          ]},
          {'subject': 'response.header', 'header': 'Content-Type', 'regex': r'^application/json\b'},
        ],
      }};
      final rejectedRule = <String, dynamic>{...rule, 'match': {'all': []}};
      final rejectedDraft = configEncoder.convert(rejectedRule);
      await tester.enterText(field, rejectedDraft);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byType(ConfigValueEditor), matching: find.text('Invalid compound match')), findsOneWidget);
      expect(find.byType(ConfigValueEditor), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, rejectedDraft);
      expect(tester.widget<BoxEditGuard>(find.byType(BoxEditGuard)).dirty, isTrue);
      expect(store.root, original);
      expect(store.revision, 'before');
      expect(writes, isEmpty);
      final submitted = json(jsonDecode(attempts.single['content'] as String));
      expect(json(json(submitted['experimental'])[section])[key], [rejectedRule]);
      reject = false;
      await tester.enterText(field, configEncoder.convert(rule));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();
      expect(find.byType(ConfigValueEditor), findsNothing);
      expect(store.entries(['experimental', section, key]), [rule]);
      expect(store.revision, 'after-1');
      expect(attempts, hasLength(2));
      expect(attempts.map((args) => args['revision']), everyElement('before'));
      final expected = <String, dynamic>{...original, 'experimental': {
        ...json(original['experimental']),
        section: {...json(json(original['experimental'])[section]), key: [rule]},
      }};
      expect(writes.single, expected);
      expect(store.root, expected);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('raw editing writes content with a revision without changing profile metadata', (tester) async {
    const channel = MethodChannel('test.raw-config');
    final events = StreamController<dynamic>.broadcast();
    final calls = <MethodCall>[];
    final initial = Completer<Json>();
    Json wire(String content, String revision) => {'content': content, 'formatted': content, 'revision': revision};
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'ready') return {'version': 'test', 'coreVersion': 'test', 'preferences': {'locale': 'en'}, 'dashboard': {'status': 'Stopped'}};
      if (call.method == 'profiles.config') return initial.future;
      if (call.method == 'profiles.write') return wire(json(call.arguments)['content'] as String, 'saved-revision');
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final box = BoxController(channel: channel, events: events.stream);
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    openPage(tester.element(find.byType(HomePage)), const ProfileEditor(profile: {'id': 7, 'name': 'Remote', 'remote': true, 'url': 'https://example.org/profile.json'}));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    Scaffold editorBar() => tester.widget<Scaffold>(
      find.descendant(of: find.byType(ProfileEditor), matching: find.byType(Scaffold)).first,
    );
    expect(editorBar().iconActions, isEmpty);
    expect(editorBar().confirmationAction, isNull);
    expect(find.byKey(const ValueKey('code-line-1')), findsNothing);
    initial.complete(wire('// b-box-local-nodes: ["Local"]\n{}', 'loaded-revision'));
    await tester.pumpAndSettle();
    expect(editorBar().confirmationAction!.onPressed, isNull);
    expect(find.byKey(const ValueKey('code-line-1')), findsOneWidget);
    const content = '// b-box-local-nodes: ["Local"]\n{\n  "outbounds":[{"type":"direct","tag":"direct"}]\n}';
    await tester.enterText(find.byType(TextField).last, content);
    await tester.pump();
    expect(find.byKey(const ValueKey('code-line-3')), findsOneWidget);
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(json(calls.singleWhere((call) => call.method == 'profiles.write').arguments), {
      'id': 7, 'content': content, 'revision': 'loaded-revision',
    });
    expect(calls.where((call) => call.method == 'profiles.save'), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });

  testWidgets('MITM and HTTP rewrite expose ports, packages, limits, h3 hint, and resource deletion with ref warnings', (tester) async {
    reportFlutterErrors();
    const channel = MethodChannel('test.processing-extended');
    final events = StreamController<dynamic>.broadcast();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var content = jsonEncode({
      'experimental': {
        'mitm': {'enabled': true, 'h3': true, 'block_quic': true},
        'http_rewrite': {
          'enabled': true,
          'map_local': [{'name': 'Mock API', 'pattern': '^https://example.com/', 'resource': 'mock.json'}],
          'resources': {
            'mock.json': {'data_type': 'text', 'data': '{}'},
            'unused.txt': {'data_type': 'text', 'data': 'hi'},
          },
        },
      },
    });
    var revision = 'r1';
    var writeCount = 0;
    Json wire() => {'formatted': content, 'content': content, 'revision': revision};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') return {'version': 'test', 'coreVersion': 'test', 'preferences': {'locale': 'en'}, 'dashboard': {'status': 'Stopped'}};
      if (call.method == 'profiles.config') return wire();
      if (call.method == 'profiles.write') {
        final args = json(call.arguments);
        content = args['content'] as String;
        revision = 'r${++writeCount + 1}';
        return wire();
      }
      return null;
    });
    final box = BoxController(channel: channel, events: events.stream);
    final store = ProfileConfigStore(box, {'id': 7, 'name': 'Profile'});
    await store.load();
    await tester.pumpWidget(BoxApp(controller: box));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      store.dispose();
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpAndSettle();

    // MITM page: h3 hint shown; ports and packages editors removed
    openPage(tester.element(find.byType(HomePage)), MitmConfigPage(store: store));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('mitm-block-quic')));
    await tester.pumpAndSettle();
    expect(find.text('Ignored while HTTP/3 MITM is enabled'), findsOneWidget);
    expect(find.byKey(const ValueKey('mitm-ports')), findsNothing);
    expect(find.byKey(const ValueKey('mitm-packages')), findsNothing);

    // HTTP rewrite page: limits editor present; ports and packages editors removed
    openPage(tester.element(find.byType(MitmConfigPage)), HttpRewriteConfigPage(store: store));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('http-rewrite-ports')), findsNothing);
    expect(find.byKey(const ValueKey('http-rewrite-packages')), findsNothing);
    final limitsRow = find.byKey(const ValueKey('http-rewrite-limits'));
    await tester.scrollUntilVisible(limitsRow, 200, scrollable: find.descendant(of: find.byType(HttpRewriteConfigPage), matching: find.byType(Scrollable)).first);
    await Scrollable.ensureVisible(tester.element(limitsRow), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(limitsRow);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('rewrite-max-body')), '262144');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(store.value([...HttpRewriteConfigPage.path, 'max_body_bytes']), 262144);

    // ProcessingResourcesPage: reference warning on delete + clean delete of unused resource
    openPage(tester.element(find.byType(HttpRewriteConfigPage)), ProcessingResourcesPage(store: store, section: 'http_rewrite'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete-processing-resource-mock.json')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Referenced by rules in this profile.'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect(json(store.value([...HttpRewriteConfigPage.path, 'resources'])).containsKey('mock.json'), isTrue);

    await tester.tap(find.byKey(const ValueKey('delete-processing-resource-unused.txt')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Referenced by rules in this profile.'), findsNothing);
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(json(store.value([...HttpRewriteConfigPage.path, 'resources'])).containsKey('unused.txt'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ConfigListPage toggles disabled state and ConfigValueEditor supports rule lines and structured match forms', (tester) async {
    reportFlutterErrors();
    const channel = MethodChannel('test.config-modes');
    final events = StreamController<dynamic>.broadcast();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var content = jsonEncode({
      'experimental': {
        'http_rewrite': {
          'enabled': true,
          'url_rewrite': [
            {'name': 'Redirect', 'pattern': '^https://old.test/', 'action': '302', 'replacement': 'https://new.test/'},
          ],
        },
      },
    });
    var revision = 'r1';
    var writeCount = 0;
    Json wire() => {'formatted': content, 'content': content, 'revision': revision};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') return {'version': 'test', 'coreVersion': 'test', 'preferences': {'locale': 'en'}, 'dashboard': {'status': 'Stopped'}};
      if (call.method == 'profiles.config') return wire();
      if (call.method == 'profiles.write') {
        final args = json(call.arguments);
        content = args['content'] as String;
        revision = 'r${++writeCount + 1}';
        return wire();
      }
      return null;
    });
    final box = BoxController(channel: channel, events: events.stream);
    final store = ProfileConfigStore(box, {'id': 7, 'name': 'Profile'});
    await store.load();
    await tester.pumpWidget(BoxApp(controller: box));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      store.dispose();
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpAndSettle();

    openPage(tester.element(find.byType(HomePage)), ConfigListPage(
      store: store,
      title: 'URL Rewrite',
      path: const ['experimental', 'http_rewrite', 'url_rewrite'],
      allowLines: true,
      initial: const {'name': 'URL rule', 'disabled': true, 'pattern': '^https://a/', 'action': '302', 'replacement': 'https://b/'},
    ));
    await tester.pumpAndSettle();

    // Disable entry via popup menu
    final entry = find.byKey(const ValueKey('config-entry-0'));
    await tester.tap(find.descendant(of: entry, matching: find.byTooltip('More')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disable').hitTestable());
    await tester.pumpAndSettle();
    expect(store.entries(const ['experimental', 'http_rewrite', 'url_rewrite']).single['disabled'], isTrue);
    expect(find.text('Disabled'), findsOneWidget);

    // Add a plain-text Surge rule line via Editor mode -> Rule line
    await tester.tap(find.byTooltip('Add').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('config-editor-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rule line').hitTestable());
    await tester.pumpAndSettle();
    const surgeLine = '^https://surge.test/ https://dst.test/ 302';
    await tester.enterText(find.descendant(of: find.byType(ConfigValueEditor), matching: find.byType(TextField)).last, surgeLine);
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    final items = store.items(const ['experimental', 'http_rewrite', 'url_rewrite']);
    expect(items, hasLength(2));
    expect(items.last, surgeLine);

    // Edit rule in Structured form mode and add a match condition
    await tester.tap(find.text('Redirect').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('config-editor-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Structured form').hitTestable());
    await tester.pumpAndSettle();
    final addMatch = find.byKey(const ValueKey('add-match-conditions'));
    await tester.scrollUntilVisible(addMatch, 200, scrollable: find.descendant(of: find.byType(ConfigValueEditor), matching: find.byType(Scrollable)).first);
    await Scrollable.ensureVisible(tester.element(addMatch), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(addMatch);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    final updated = store.entries(const ['experimental', 'http_rewrite', 'url_rewrite']).first;
    expect(updated['match'], isA<Map>());
    expect(json(updated['match'])['all'], isA<List>());
    expect(tester.takeException(), isNull);
  });

  testWidgets('NTP, certificate and top-level sing-box sections save cleanly while keeping unrelated fields', (tester) async {
    reportFlutterErrors();
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    const channel = MethodChannel('test.sing-box-top-level-sections');
    final events = StreamController<dynamic>.broadcast();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const routeRef = {'tag': 'wg-ep', 'peer': 'blue'};
    const ntpRef = {'tag': 'ts', 'exit_node': 'edge'};
    var content = jsonEncode({
      'outbounds': [{'type': 'direct', 'tag': 'direct'}],
      'endpoints': [{'type': 'wireguard', 'tag': 'wg-ep'}, {'type': 'tailscale', 'tag': 'ts'}],
      'route': {'final': routeRef},
      'ntp': {'detour': ntpRef},
    });
    var revision = 'r1';
    var writeCount = 0;
    Json wire() => {'formatted': content, 'content': content, 'revision': revision, 'stats': {}};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') return {
        'version': 'test', 'coreVersion': 'test',
        'profiles': [{'id': 7, 'name': 'Profile', 'remote': false}],
        'preferences': {'locale': 'en'},
        'dashboard': {'status': 'Stopped', 'selectedProfileId': 7},
      };
      if (call.method == 'profiles.stats') return {'groups': 0, 'outbounds': 1, 'rules': 0, 'modules': 2};
      if (call.method == 'profiles.config') return wire();
      if (call.method == 'profiles.write') {
        final args = json(call.arguments);
        expect(args['revision'], revision);
        content = args['content'] as String;
        revision = 'r${++writeCount + 1}';
        return wire();
      }
      return null;
    });
    final box = BoxController(channel: channel, events: events.stream);
    final store = ProfileConfigStore(box, {'id': 7, 'name': 'Profile'});
    await store.load();
    await tester.pumpWidget(BoxApp(controller: box));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      store.dispose();
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpAndSettle();

    // ProfileDetailsPage exposes top-level sing-box sections including inbounds, outbounds, and endpoints.
    expect(
      ProfileConfigSection.values,
      containsAllInOrder([
        ProfileConfigSection.logs,
        ProfileConfigSection.dns,
        ProfileConfigSection.ntp,
        ProfileConfigSection.certificate,
        ProfileConfigSection.certificateProviders,
        ProfileConfigSection.httpClients,
        ProfileConfigSection.networkNamespaces,
        ProfileConfigSection.inbounds,
        ProfileConfigSection.outbounds,
        ProfileConfigSection.endpoints,
        ProfileConfigSection.routing,
        ProfileConfigSection.ruleSets,
        ProfileConfigSection.services,
        ProfileConfigSection.scripts,
        ProfileConfigSection.modules,
      ]),
    );
    openForm(tester.element(find.byType(HomePage)), const ProfileDetailsPage(profile: {'id': 7, 'name': 'Profile', 'remote': false}));
    await tester.pumpAndSettle();
    expect(find.text('Last updated'), findsOneWidget);
    expect(find.text('Network'), findsNothing);
    final detailsScroll = find.descendant(of: find.byType(ProfileDetailsPage), matching: find.byType(Scrollable)).first;
    final detailsListItem = find.descendant(
      of: find.byType(ProfileDetailsPage),
      matching: find.byWidgetPredicate((widget) => widget is ListItem),
    );
    for (final label in ['NTP', 'Certificate', 'Certificate providers', 'HTTP clients', 'Network namespaces', 'Inbounds', 'Outbounds', 'Endpoints', 'Services', 'Modules']) {
      final item = find.descendant(of: detailsListItem, matching: find.text(label));
      await tester.scrollUntilVisible(item, 200, scrollable: detailsScroll);
      expect(item, findsOneWidget);
    }
    expect(find.text('2 items'), findsNothing);
    tester.element(find.byType(ProfileDetailsPage)).safeNestedPop();
    await tester.pumpAndSettle();

    openPage(tester.element(find.byType(HomePage)), RouteConfigPage(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Find process'));
    await tester.pumpAndSettle();
    expect(store.value(const ['route']), {'final': routeRef, 'find_process': true});
    expect(store.value(const ['ntp', 'detour']), ntpRef);
    Navigator.pop(tester.element(find.byType(RouteConfigPage)));
    await tester.pumpAndSettle();

    // NTP page: toggles, inputs, detour option, and JSON retention.
    openPage(tester.element(find.byType(HomePage)), NtpConfigPage(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ntp-enabled')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ntp-server')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).last, 'time.cloudflare.com');
    await tester.tap(find.text('Submit').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ntp-server-port')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).last, '1230');
    await tester.tap(find.text('Submit').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ntp-interval')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).last, '15m');
    await tester.tap(find.text('Submit').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ntp-write-to-system')));
    await tester.pumpAndSettle();
    expect(store.value(const ['ntp', 'detour']), ntpRef);
    final detourRow = find.byKey(const ValueKey('ntp-detour'));
    await tester.ensureVisible(detourRow);
    await tester.pumpAndSettle();
    await tester.tap(detourRow);
    await tester.pumpAndSettle();
    await tester.tap(find.text('wg-ep').hitTestable());
    await tester.pumpAndSettle();
    expect(store.value(const ['ntp']), {
      'enabled': true,
      'server': 'time.cloudflare.com',
      'server_port': 1230,
      'interval': '15m',
      'write_to_system': true,
      'detour': 'wg-ep',
    });
    expect(store.value(const ['route']), {'final': routeRef, 'find_process': true});
    Navigator.pop(tester.element(find.byType(NtpConfigPage)));
    await tester.pumpAndSettle();

    // Certificate page: store option + PEM & path editors + removal when cleared.
    openPage(tester.element(find.byType(HomePage)), CertificateConfigPage(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('certificate-store')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mozilla').hitTestable());
    await tester.pumpAndSettle();
    expect(store.value(const ['certificate', 'store']), 'mozilla');

    await tester.tap(find.byKey(const ValueKey('certificate-pem')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('config-lines-input')), '-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(store.value(const ['certificate', 'certificate']), [
      '-----BEGIN CERTIFICATE-----', 'MIIB', '-----END CERTIFICATE-----',
    ]);

    await tester.tap(find.byKey(const ValueKey('certificate-paths')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('config-lines-input')), ' /etc/ssl/a.pem \n\n/etc/ssl/b.pem');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(store.value(const ['certificate', 'certificate_path']), ['/etc/ssl/a.pem', '/etc/ssl/b.pem']);

    await tester.tap(find.byKey(const ValueKey('certificate-dir-paths')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('config-lines-input')), '/etc/ssl/certs');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(store.value(const ['certificate', 'certificate_directory_path']), ['/etc/ssl/certs']);

    // Clearing removes the optional key cleanly.
    await tester.tap(find.byKey(const ValueKey('certificate-dir-paths')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('config-lines-input')), '   ');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(store.value(const ['certificate', 'certificate_directory_path']), isNull);
    Navigator.pop(tester.element(find.byType(CertificateConfigPage)));
    await tester.pumpAndSettle();

    // Top-level list sections: certificate_providers, http_clients, network_namespaces, services.
    for (final (section, key, sample) in [
      (ProfileConfigSection.certificateProviders, 'certificate_providers', {'type': 'acme', 'tag': 'cert-a', 'domain': ['example.com']}),
      (ProfileConfigSection.httpClients, 'http_clients', {'tag': 'client-a', 'version': 2}),
      (ProfileConfigSection.networkNamespaces, 'network_namespaces', {'type': 'default', 'tag': 'ns-a', 'path': '/run/netns/sing'}),
      (ProfileConfigSection.services, 'services', {'type': 'resolved', 'tag': 'svc-a', 'listen': '127.0.0.53', 'listen_port': 53}),
    ]) {
      openPage(tester.element(find.byType(HomePage)), ProfileConfigurationPage(profile: const {'id': 7, 'name': 'Profile'}, section: section));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Add').last);
      await tester.pumpAndSettle();
      final field = find.descendant(of: find.byType(ConfigValueEditor), matching: find.byType(TextField));
      await tester.enterText(field, jsonEncode(sample));
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();
      expect(json(jsonDecode(content))[key], [sample]);
      Navigator.pop(tester.element(find.byType(ProfileConfigurationPage)));
      await tester.pumpAndSettle();
    }

    // All previously saved top-level sections coexist intact.
    final saved = json(jsonDecode(content));
    expect(saved['ntp'], isA<Map>());
    expect(saved['certificate'], isA<Map>());
    expect(saved['certificate_providers'], hasLength(1));
    expect(saved['http_clients'], hasLength(1));
    expect(saved['network_namespaces'], hasLength(1));
    expect(saved['services'], hasLength(1));
    expect(saved['route'], {'final': routeRef, 'find_process': true});
    expect(tester.takeException(), isNull);
  });
}
