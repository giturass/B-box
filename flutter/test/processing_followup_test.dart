import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/configuration.dart';
import 'package:b_box_ui/pages/mitm_certificate.dart';
import 'package:b_box_ui/pages/modules.dart';
import 'package:b_box_ui/pages/module_panels.dart';
import 'package:b_box_ui/pages/processing_editor.dart';
import 'package:b_box_ui/pages/processing_status.dart';
import 'package:b_box_ui/pages/script_storage.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

class _Harness {
  final frame = GlobalKey();
  final events = StreamController<dynamic>.broadcast();
  final calls = <MethodCall>[];
  Json config = {'experimental': {'mitm': {'enabled': false, 'hosts': ['-*.test']}, 'scripts': {'enabled': true}}};
  String revision = 'r1';
  Future<Json>? nextConfig;
  Future<void>? nextWrite;
  late final BoxController box;
  late final ProfileConfigStore store;
  Future<dynamic> Function(MethodCall)? handler;
}
Future<_Harness> _mount(WidgetTester tester, {String status = 'Started'}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.physicalSize = const Size(390, 844); tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  const channel = MethodChannel('test.processing-followup');
  final harness = _Harness(), messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    harness.calls.add(call);
    if (call.method == 'ready') return {'version': 'test', 'coreVersion': 'test', 'preferences': {'locale': 'en'},
      'profiles': [{'id': 7, 'name': 'Local'}], 'dashboard': {'status': status, 'selectedProfileId': 7, 'processingGeneration': 1}};
    if (call.method == 'profiles.config') {
      final pending = harness.nextConfig; harness.nextConfig = null;
      return pending == null ? {'revision': harness.revision, 'formatted': jsonEncode(harness.config)} : await pending;
    }
    if (call.method == 'profiles.write') {
      final args = json(call.arguments); expect(args['revision'], harness.revision);
      final pending = harness.nextWrite; harness.nextWrite = null;
      if (pending != null) await pending;
      harness.config = json(jsonDecode(args['content'] as String)); harness.revision += '+';
      return {'revision': harness.revision, 'formatted': jsonEncode(harness.config)};
    }
    if (call.method == 'apps.list') return [{'package': 'com.example', 'name': 'Example', 'internet': true}];
    return await harness.handler?.call(call);
  });
  harness.box = BoxController(channel: channel, events: harness.events.stream);
  harness.store = ProfileConfigStore(harness.box, {'id': 7, 'name': 'Local'});
  await harness.store.load();
  await tester.pumpWidget(RepaintBoundary(key: harness.frame, child: BoxApp(controller: harness.box))); await tester.pumpAndSettle();
  addTearDown(() async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox()); harness.store.dispose(); await harness.events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });
  return harness;
}
Future<void> _open(WidgetTester tester, Widget page) async {
  openPage(tester.element(find.byType(HomePage)), page); await tester.pumpAndSettle();
}
Future<void> _reveal(WidgetTester tester, Finder target) async {
  if (target.hitTestable().evaluate().isNotEmpty) return;
  final scrollable = find.byType(Scrollable).last;
  if (target.evaluate().isEmpty) {
    tester.state<ScrollableState>(scrollable).position.jumpTo(0); await tester.pumpAndSettle();
    if (target.evaluate().isEmpty) await tester.scrollUntilVisible(target, 160, scrollable: scrollable);
  }
  await Scrollable.ensureVisible(tester.element(target), alignment: .5); await tester.pumpAndSettle();
}
Future<void> _tap(WidgetTester tester, Finder target, {bool settle = true}) async {
  await _reveal(tester, target);
  await tester.tap(target.hitTestable().last);
  if (settle) { await tester.pumpAndSettle(); } else { await tester.pump(const Duration(milliseconds: 400)); }
}
Future<void> _input(WidgetTester tester, Finder row, String value) async {
  await _tap(tester, row);
  await tester.enterText(find.descendant(of: find.byType(InputDialog), matching: find.byType(EditableText)), value);
  await _tap(tester, find.text('Submit'));
}
Future<void> _choose(WidgetTester tester, Finder row, String value) async {
  await _tap(tester, row); await _tap(tester, find.text(value).last);
}
Future<void> _capture(WidgetTester tester, GlobalKey frame, String name) async {
  expect(tester.takeException(), isNull);
  await tester.runAsync(() async {
    final image = await (frame.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('build/screenshots/processing/$name.png');
      await file.parent.create(recursive: true); await file.writeAsBytes(data!.buffer.asUint8List());
    } finally { image.dispose(); }
  });
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final root = Platform.environment['FLUTTER_ROOT']!;
    final roboto = await File('$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf').readAsBytes();
    await (FontLoader('Roboto')..addFont(Future.value(ByteData.sublistView(roboto)))).load();
    final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
    await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
  });
  testWidgets('structured headers preserve duplicates and values while adding and deleting rows', (tester) async {
    final harness = await _mount(tester);
    List<Json>? saved;
    await _open(tester, ProcessingHeadersEditor(initial: const [{'name': 'Set-Cookie', 'value': 'a=1'}, {'name': 'Set-Cookie', 'value': 'b=2'}],
      onSave: (value) async { saved = value; return true; }));
    await _input(tester, find.byKey(const ValueKey('header-0-value')), 'a=quoted|value');
    await _tap(tester, find.byKey(const ValueKey('header-add')));
    await _input(tester, find.byKey(const ValueKey('header-2-name')), 'X-New');
    await _input(tester, find.byKey(const ValueKey('header-2-value')), 'three');
    await _tap(tester, find.byKey(const ValueKey('header-2-delete')));
    await _capture(tester, harness.frame, 'structured-headers');
    await _tap(tester, find.byTooltip('Save'));
    expect(saved, [{'name': 'Set-Cookie', 'value': 'a=quoted|value'}, {'name': 'Set-Cookie', 'value': 'b=2'}]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('structured Map Local chooses existing resources without conflicting inline fields', (tester) async {
    final harness = await _mount(tester); Json? saved;
    await _open(tester, ProcessingRuleEditor(title: 'Edit', kind: 'http_rewrite/map_local',
      initial: const {'pattern': '.', 'data_type': 'text', 'data': 'draft', 'status': 202, 'disabled': true}, resources: const ['payload.json'],
      onSave: (value) async { saved = json(value); return true; }));
    await _choose(tester, find.byKey(const ValueKey('processing-resource')), 'payload.json');
    await _capture(tester, harness.frame, 'structured-map-local-resource');
    await _tap(tester, find.byTooltip('Save'));
    expect(saved, {'pattern': '.', 'resource': 'payload.json', 'status': 202, 'disabled': true});
    expect(configEntrySummary({'pattern': '.', 'replacement': r'https://new.test/$1'}, processing: true), contains(r'→ https://new.test/$1'));
    expect(tester.takeException(), isNull);
  });

  const formCases = <String, Json>{
    'url_rewrite': {'action': '302', 'replacement': 'https://before.test/'},
    'header_rewrite': {'phase': 'request', 'operation': 'replace', 'header': 'X-Test', 'value': 'before'},
    'body_rewrite': {'phase': 'response', 'regex': 'before', 'replacement': 'before'},
    'map_local': {'status': 200, 'data_type': 'text', 'data': 'before', 'headers': [{'name': 'X-Test', 'value': 'kept'}]},
    'map_remote': {'replacement': 'https://before.test/', 'preserve_host': true},
  };
  for (final entry in formCases.entries) {
    testWidgets('${entry.key} structured fields save through the rule list without erasing other options', (tester) async {
      final harness = await _mount(tester);
      final initial = <String, dynamic>{'name': 'Keep', 'pattern': '.', 'disabled': true,
        'match': {'subject': 'request.method', 'equals': 'GET'}, ...entry.value};
      harness.config = {'experimental': {'http_rewrite': {entry.key: [initial]}}};
      await harness.store.load();
      final path = ['experimental', 'http_rewrite', entry.key];
      await _open(tester, ConfigListPage(store: harness.store, title: 'Rules', path: path, initial: const {}, allowLines: entry.key != 'map_remote'));
      await _tap(tester, find.text('Keep')); await _tap(tester, find.text('Edit fields'));
      final changed = <String, dynamic>{};
      switch (entry.key) {
        case 'url_rewrite':
          await _choose(tester, find.text('Action'), '307');
          await _input(tester, find.byKey(const ValueKey('processing-field-replacement')), 'https://after.test/');
          changed.addAll({'action': '307', 'replacement': 'https://after.test/'});
        case 'header_rewrite':
          await _choose(tester, find.text('Phase'), 'response');
          await _input(tester, find.byKey(const ValueKey('processing-field-value')), 'after');
          changed.addAll({'phase': 'response', 'value': 'after'});
        case 'body_rewrite':
          await _input(tester, find.byKey(const ValueKey('processing-field-regex')), 'old');
          await _input(tester, find.byKey(const ValueKey('processing-field-replacement')), 'new');
          changed.addAll({'regex': 'old', 'replacement': 'new'});
        case 'map_local':
          await _input(tester, find.byKey(const ValueKey('processing-field-status')), '206');
          await _input(tester, find.byKey(const ValueKey('processing-field-data')), 'after');
          changed.addAll({'status': 206, 'data': 'after'});
        case 'map_remote':
          await _input(tester, find.byKey(const ValueKey('processing-field-replacement')), 'https://after.test/');
          await _reveal(tester, find.text('Preserve Host header'));
          await _tap(tester, find.byType(Switch).last);
          changed.addAll({'replacement': 'https://after.test/', 'preserve_host': false});
      }
      await _tap(tester, find.byTooltip('Save').last);
      expect(harness.calls.where((call) => call.method == 'profiles.write'), isEmpty);
      await _tap(tester, find.byTooltip('Save').last);
      expect(harness.store.entries(path).single, {...initial, ...changed});
      expect(harness.calls.where((call) => call.method == 'profiles.write'), hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('rewrite list switch persists both directions and keeps the replacement summary', (tester) async {
    final harness = await _mount(tester);
    const rule = {'name': 'Remote', 'disabled': true, 'pattern': '^https://old.test/', 'replacement': 'https://new.test/',
      'preserve_host': true, 'match': {'subject': 'request.method', 'equals': 'GET'}};
    const path = ['experimental', 'http_rewrite', 'map_remote'];
    harness.config = {'experimental': {'http_rewrite': {'map_remote': [rule]}}}; await harness.store.load();
    await _open(tester, ConfigListPage(store: harness.store, title: 'Rules', path: path, initial: const {}));
    final toggle = find.descendant(of: find.byKey(const ValueKey('config-entry-0')), matching: find.byType(Switch));
    expect(tester.widget<Switch>(toggle).value, isFalse);
    expect(find.textContaining('Disabled ·'), findsOneWidget); expect(find.textContaining('→ https://new.test/'), findsOneWidget);
    await _tap(tester, toggle);
    expect(harness.store.entries(path).single, {...rule, 'disabled': false}); expect(find.textContaining('Disabled ·'), findsNothing);
    await _tap(tester, toggle);
    expect(harness.store.entries(path).single, rule);
    expect(find.byType(ConfigValueEditor), findsNothing);
    expect(harness.calls.where((call) => call.method == 'profiles.write'), hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('match fields construct nested all and any conditions with typed status and header predicates', (tester) async {
    await _mount(tester); Json? saved;
    await _open(tester, HTTPMatchEditor(initial: const {}, onSave: (value) async { saved = value; return true; }));
    await _choose(tester, find.text('Match type').last, 'all');
    Future<void> addLeaf(String subject, String value, {String? header, bool regex = false}) async {
      await _tap(tester, find.text('Add condition').last);
      await _choose(tester, find.text('Subject').last, subject);
      if (header != null) await _input(tester, find.text('Header').last, header);
      if (regex) await _tap(tester, find.byType(Switch).last);
      await _input(tester, find.text('Value').last, value);
      await _tap(tester, find.byTooltip('Save').last);
    }
    await addLeaf('request.method', 'POST');
    await addLeaf('url', '^https://api.test/', regex: true);
    await _tap(tester, find.text('Add condition').last);
    await _choose(tester, find.text('Match type').last, 'any');
    await addLeaf('request.header', '^Bearer ', header: 'Authorization', regex: true);
    await addLeaf('response.status', '201');
    await addLeaf('response.header', 'application/json', header: 'Content-Type');
    await _tap(tester, find.byTooltip('Save').last);
    await _tap(tester, find.byTooltip('Save').last);
    expect(saved, {'all': [
      {'subject': 'request.method', 'equals': 'POST'}, {'subject': 'url', 'regex': '^https://api.test/'},
      {'any': [{'subject': 'request.header', 'header': 'Authorization', 'regex': '^Bearer '},
        {'subject': 'response.status', 'equals': 201}, {'subject': 'response.header', 'header': 'Content-Type', 'equals': 'application/json'}]},
    ]});
    expect(tester.takeException(), isNull);
  });

  testWidgets('script switch callbacks cannot save while loading or overwrite a newer revision', (tester) async {
    final harness = await _mount(tester);
    const path = ['experimental', 'scripts', 'generic'];
    harness.config = {'experimental': {'scripts': {'enabled': true, 'generic': [{'name': 'Task', 'source': r'$done()', 'disabled': false}]}}};
    await harness.store.load();
    await _open(tester, ConfigListPage(store: harness.store, title: 'Scripts', path: path, initial: const {}, scriptType: 'generic'));
    final toggle = find.descendant(of: find.byKey(const ValueKey('config-entry-0')), matching: find.byType(Switch));
    final oldCallback = tester.widget<Switch>(toggle).onChanged!;
    final pending = Completer<Json>(); harness.nextConfig = pending.future;
    final loading = harness.store.load(); await tester.pump();
    expect(tester.widget<Switch>(toggle).onChanged, isNull);
    oldCallback(false); await tester.pump();
    expect(harness.calls.where((call) => call.method == 'profiles.write'), isEmpty);
    harness.revision = 'r2';
    harness.config = {'experimental': {'scripts': {'enabled': true, 'generic': [{'name': 'Task', 'source': r'$done({value: 2})', 'disabled': false}]}}};
    pending.complete({'revision': harness.revision, 'formatted': jsonEncode(harness.config)});
    await loading; await tester.pumpAndSettle();
    oldCallback(false); await tester.pumpAndSettle();
    expect(harness.calls.where((call) => call.method == 'profiles.write'), isEmpty);
    // The revision error banner overlays the first row until it dismisses.
    await tester.pump(const Duration(seconds: 7)); await tester.pumpAndSettle();
    await _tap(tester, toggle);
    expect(harness.store.entries(path).single, {'name': 'Task', 'source': r'$done({value: 2})', 'disabled': true});
    expect(harness.calls.where((call) => call.method == 'profiles.write'), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('scripts master switch gates readiness loading rule-set updates and stale revision callbacks', (tester) async {
    final harness = await _mount(tester);
    harness.config = {'route': {'rule_set': [{'tag': 'remote', 'type': 'remote', 'url': 'https://rules.test/set.srs'}]},
      'experimental': {'scripts': {'enabled': true, 'generic': [{'name': 'Keep', 'source': r'$done()'}]}}};
    final store = ProfileConfigStore(harness.box, {'id': 7, 'name': 'Local'});
    addTearDown(() async { await tester.pumpWidget(const SizedBox()); store.dispose(); });
    await _open(tester, ScriptsConfigPage(store: store));
    final toggle = find.descendant(of: find.byKey(const ValueKey('scripts-enabled')), matching: find.byType(Switch));
    expect(tester.widget<Switch>(toggle).onChanged, isNull, reason: 'An unloaded profile must not accept changes.');
    await store.load(); await tester.pumpAndSettle();
    final obsolete = tester.widget<Switch>(toggle).onChanged!;
    final config = Completer<Json>(); harness.nextConfig = config.future;
    final loading = store.load(); await tester.pump();
    expect(tester.widget<Switch>(toggle).onChanged, isNull);
    obsolete(false); await tester.pump();
    expect(harness.calls.where((call) => call.method == 'profiles.write'), isEmpty);
    harness.revision = 'r2';
    config.complete({'revision': harness.revision, 'formatted': jsonEncode(harness.config)});
    await loading; await tester.pumpAndSettle();
    obsolete(false); await tester.pumpAndSettle();
    expect(harness.calls.where((call) => call.method == 'profiles.write'), isEmpty);
    expect(store.value(const ['experimental', 'scripts', 'enabled']), isTrue);
    await tester.pump(const Duration(seconds: 7)); await tester.pumpAndSettle();

    final beforeUpdate = tester.widget<Switch>(toggle).onChanged!, update = Completer<void>();
    harness.handler = (call) async => call.method == 'profiles.updateRuleSet' ? update.future : null;
    final updating = store.updateRuleSets(['remote'], expectedRevision: store.revision); await tester.pump();
    expect(harness.calls.where((call) => call.method == 'profiles.updateRuleSet'), hasLength(1));
    expect(tester.widget<Switch>(toggle).onChanged, isNull);
    beforeUpdate(false); await tester.pump();
    expect(harness.calls.where((call) => call.method == 'profiles.write'), isEmpty);
    update.complete(); expect(await updating, isTrue); await tester.pumpAndSettle();
    await _tap(tester, toggle);
    expect(store.value(const ['experimental', 'scripts', 'enabled']), isFalse);
    expect(store.entries(const ['experimental', 'scripts', 'generic']), [{'name': 'Keep', 'source': r'$done()'}]);
    expect(store.entries(const ['route', 'rule_set']).single['tag'], 'remote');
    expect(json(harness.calls.singleWhere((call) => call.method == 'profiles.write').arguments)['revision'], 'r2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('scripts master switch blocks duplicate writes and recovers its saved value after native rejection', (tester) async {
    final harness = await _mount(tester, status: 'Stopped');
    harness.config = {'experimental': {'scripts': {'enabled': true, 'storage_namespace': 'keep', 'generic': [{'source': r'$done()'}]}}};
    await harness.store.load(); await _open(tester, ScriptsConfigPage(store: harness.store));
    final toggle = find.descendant(of: find.byKey(const ValueKey('scripts-enabled')), matching: find.byType(Switch));
    final beforeSave = tester.widget<Switch>(toggle).onChanged!, pending = Completer<void>();
    harness.nextWrite = pending.future;
    await tester.tap(toggle); await tester.pump();
    expect(tester.widget<Switch>(toggle).onChanged, isNull);
    beforeSave(false); beforeSave(true); await tester.pump();
    expect(harness.calls.where((call) => call.method == 'profiles.write'), hasLength(1));
    expect(harness.store.value(const ['experimental', 'scripts', 'enabled']), isTrue);
    pending.completeError(PlatformException(code: 'validation', message: 'Script configuration rejected'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Script configuration rejected'), findsWidgets);
    expect(tester.widget<Switch>(toggle).value, isTrue);
    expect(tester.widget<Switch>(toggle).onChanged, isNotNull);
    expect(harness.store.revision, 'r1');
    await tester.pump(const Duration(seconds: 7)); await tester.pumpAndSettle();
    await _tap(tester, toggle);
    expect(harness.store.value(ScriptsConfigPage.path), {'enabled': false, 'storage_namespace': 'keep', 'generic': [{'source': r'$done()'}]});
    expect(harness.calls.where((call) => call.method == 'profiles.write'), hasLength(2));
    expect(tester.widget<Switch>(toggle).value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('deleting a script then its unused resource submits both revision checked changes', (tester) async {
    final harness = await _mount(tester);
    const survivor = {'name': 'Keep task', 'source': r'$done()'};
    harness.config = {'experimental': {'scripts': {'enabled': true,
      'resources': {'owned': {'data_type': 'file', 'data': '/private/resource-owned.js'}},
      'generic': [{'name': 'Remove task', 'resource': 'owned'}, survivor]}}};
    await harness.store.load();
    await _open(tester, ConfigListPage(store: harness.store, title: 'Scripts', path: const ['experimental', 'scripts', 'generic'], initial: const {}, scriptType: 'generic'));
    await tester.longPress(find.text('Remove task')); await tester.pumpAndSettle();
    await _tap(tester, find.text('Delete').hitTestable().last); await _tap(tester, find.text('Delete').hitTestable().last);
    expect(harness.store.entries(const ['experimental', 'scripts', 'generic']), [survivor]);
    expect(json(harness.store.value(const ['experimental', 'scripts', 'resources'])).keys, ['owned']);
    Navigator.of(tester.element(find.byType(ConfigListPage))).pop(); await tester.pumpAndSettle();
    await _open(tester, ProcessingResourcesPage(store: harness.store, section: 'scripts'));
    await tester.longPress(find.text('owned')); await tester.pumpAndSettle();
    await _tap(tester, find.text('Delete').hitTestable().last); await _tap(tester, find.text('Delete').hitTestable().last);
    expect(json(harness.store.value(const ['experimental', 'scripts', 'resources'])), isEmpty);
    expect(harness.store.entries(const ['experimental', 'scripts', 'generic']), [survivor]);
    expect(harness.calls.where((call) => call.method == 'profiles.write'), hasLength(2));
    expect(tester.takeException(), isNull);
  });

  for (final state in ['missing', 'expired', 'key unavailable', 'query failed']) {
    testWidgets('rewrite certificate warning covers $state', (tester) async {
      final harness = await _mount(tester);
      harness.handler = (call) async {
        if (call.method != 'capture.ca.snapshot') return null;
        if (state == 'query failed') throw PlatformException(code: 'ca', message: 'Snapshot failed');
        return {'exists': state != 'missing', 'valid': state != 'expired', 'keyAvailable': state != 'key unavailable'};
      };
      await _open(tester, BoxPage(title: 'Rewrite', children: [RewriteMitmNotice(store: harness.store)]));
      await _reveal(tester, find.byKey(const ValueKey('rewrite-mitm-certificate')));
      expect(find.text(state == 'query failed' ? 'Unable to check the MITM certificate.' : 'A valid MITM certificate and signing key are required.'), findsOneWidget);
      expect(find.text('Install the CA in the target application or its trusted certificate store.'), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('rewrite-mitm-certificate')));
      expect(find.byType(MitmCertificatePage), findsOneWidget);
      if (state == 'query failed') {
        expect(find.textContaining('Snapshot failed'), findsOneWidget);
        expect(find.byKey(const ValueKey('mitm-ca-generate')), findsNothing);
      } else if (state == 'missing') {
        expect(find.text('No MITM certificate'), findsOneWidget);
        expect(tester.widget<ListItem>(find.byKey(const ValueKey('mitm-ca-generate'))).onTap, isNotNull);
        expect(find.byKey(const ValueKey('mitm-ca-export')), findsNothing);
      } else {
        await _reveal(tester, find.text('Certificate expired or signing key unavailable. Regenerate the CA.'));
        expect(find.text('Certificate expired or signing key unavailable. Regenerate the CA.'), findsOneWidget);
        await _reveal(tester, find.byKey(const ValueKey('mitm-ca-export')));
        expect(tester.widget<ListItem>(find.byKey(const ValueKey('mitm-ca-export'))).onTap, isNull);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('resource deletion protects referenced entries and removes only an unused selection', (tester) async {
    final harness = await _mount(tester);
    harness.config = {'experimental': {'http_rewrite': {'resources': {
      'used': {'data_type': 'text', 'data': 'one'}, 'unused': {'data_type': 'text', 'data': 'two'}},
      'map_local': [{'pattern': '.', 'resource': 'used'}]}}};
    await harness.store.load();
    await _open(tester, ProcessingResourcesPage(store: harness.store, section: 'http_rewrite'));
    await tester.longPress(find.text('used')); await tester.pumpAndSettle();
    await _tap(tester, find.text('Delete').hitTestable().last);
    expect(harness.calls.where((call) => call.method == 'profiles.write'), isEmpty);
    await tester.longPress(find.text('unused')); await tester.pumpAndSettle();
    await _tap(tester, find.text('Delete').hitTestable().last);
    await _tap(tester, find.text('Delete').hitTestable().last);
    expect(json(harness.store.value(const ['experimental', 'http_rewrite', 'resources'])).keys, ['used']);
    expect(harness.store.entries(const ['experimental', 'http_rewrite', 'map_local']).single['resource'], 'used');
    expect(harness.calls.where((call) => call.method == 'profiles.write'), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('MITM ports and applications save through revision checked scope fields', (tester) async {
    final harness = await _mount(tester);
    await _open(tester, MitmConfigPage(store: harness.store));
    await _input(tester, find.text('Ports'), '443, 8443, 443');
    expect(harness.store.value(const ['experimental', 'mitm', 'ports']), [443, 8443]);
    await _tap(tester, find.text('Applications'));
    await _tap(tester, find.text('Example'));
    await _tap(tester, find.byTooltip('Done'));
    expect(harness.store.value(const ['experimental', 'mitm', 'packages']), ['com.example']);
    expect(harness.store.value(const ['experimental', 'mitm', 'hosts']), ['-*.test']);
    expect(harness.calls.where((call) => call.method == 'profiles.write'), hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('rewrite body limits submit independently and retain scope and existing rules', (tester) async {
    final harness = await _mount(tester);
    harness.config = {'experimental': {'http_rewrite': {'enabled': true, 'ports': [8443], 'packages': ['com.example'],
      'max_body_bytes': 1024, 'max_request_body_bytes': 2048, 'max_response_body_bytes': 4096,
      'url_rewrite': [{'pattern': '^https://kept.test/', 'action': 'reject'}]}}};
    await harness.store.load();
    await _open(tester, HttpRewriteConfigPage(store: harness.store));
    await _input(tester, find.text('Ports'), '8080, 9443, 8080');
    await _tap(tester, find.text('Applications')); await _tap(tester, find.text('Example')); await _tap(tester, find.byTooltip('Done'));
    await _input(tester, find.text('Body limit (bytes)'), '-1');
    var rewrite = json(harness.store.value(HttpRewriteConfigPage.path));
    expect(rewrite['max_body_bytes'], -1); expect(rewrite['max_request_body_bytes'], 2048); expect(rewrite['max_response_body_bytes'], 4096);
    await _input(tester, find.text('Request body limit (bytes)'), '0');
    rewrite = json(harness.store.value(HttpRewriteConfigPage.path));
    expect(rewrite['max_request_body_bytes'], 0); expect(rewrite['max_body_bytes'], -1); expect(rewrite['max_response_body_bytes'], 4096);
    await _input(tester, find.text('Response body limit (bytes)'), '8192');
    rewrite = json(harness.store.value(HttpRewriteConfigPage.path));
    expect(rewrite, {'enabled': true, 'ports': [8080, 9443], 'packages': [],
      'max_body_bytes': -1, 'max_request_body_bytes': 0, 'max_response_body_bytes': 8192,
      'url_rewrite': [{'pattern': '^https://kept.test/', 'action': 'reject'}]});
    expect(harness.calls.where((call) => call.method == 'profiles.write'), hasLength(5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('rewrite notices show native host scope and invalid CA and link to both settings', (tester) async {
    final harness = await _mount(tester);
    harness.handler = (call) async => switch (call.method) {
      'profiles.mitmCheck' => {'enabled': true, 'matched': false, 'packageRestricted': true, 'packages': ['com.example']},
      'capture.ca.snapshot' => {'exists': true, 'valid': false, 'keyAvailable': false, 'revision': 'ca1'},
      _ => null,
    };
    await _open(tester, BoxPage(title: 'Rewrite', children: [RewriteMitmNotice(store: harness.store, url: 'https://api.test:8443/mock')]));
    expect(find.text('The captured URL does not match the HTTPS decryption scope.'), findsOneWidget);
    expect(find.text('Decryption is also limited to the configured applications.'), findsOneWidget);
    final check = json(harness.calls.firstWhere((call) => call.method == 'profiles.mitmCheck').arguments);
    expect(check, {'id': 7, 'revision': 'r1', 'url': 'https://api.test:8443/mock'});
    await _capture(tester, harness.frame, 'rewrite-mitm-state');
    await _tap(tester, find.byKey(const ValueKey('rewrite-mitm-certificate')));
    expect(find.byType(MitmCertificatePage), findsOneWidget);
    expect(find.text('Certificate expired or signing key unavailable. Regenerate the CA.'), findsOneWidget);
    Navigator.of(tester.element(find.byType(MitmCertificatePage))).pop(); await tester.pumpAndSettle();
    await _tap(tester, find.byKey(const ValueKey('rewrite-mitm-settings')));
    expect(find.byType(MitmConfigPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('certificate page refreshes rotation availability after service changes', (tester) async {
    final harness = await _mount(tester, status: 'Stopped');
    var active = false;
    harness.handler = (call) async => call.method == 'capture.ca.snapshot'
      ? {'exists': false, 'revision': active ? 'active' : 'stopped', 'mitmActive': active} : null;
    await _open(tester, const MitmCertificatePage());
    expect(tester.widget<ListItem>(find.byKey(const ValueKey('mitm-ca-generate'))).onTap, isNotNull);
    active = true;
    harness.events.add({'type': 'dashboard', 'value': {'status': 'Started', 'selectedProfileId': 7, 'processingGeneration': 2}});
    await tester.pumpAndSettle();
    expect(find.text('Stop capture and the local service before changing the MITM certificate'), findsOneWidget);
    expect(tester.widget<ListItem>(find.byKey(const ValueKey('mitm-ca-generate'))).onTap, isNull);
    expect(harness.calls.where((call) => call.method == 'capture.ca.snapshot').length, greaterThanOrEqualTo(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('active script counters refresh and disappear when local service stops', (tester) async {
    final harness = await _mount(tester); var count = 3;
    harness.handler = (call) async => call.method == 'scripts.status' ? {
      'httpScriptsRunning': count, 'cronScriptsRunning': 2, 'eventScriptsRunning': 1, 'genericScriptsRunning': 4, 'streamScriptsRunning': 5} : null;
    await _open(tester, const BoxPage(title: 'Activity', children: [ScriptActivity()]));
    expect(find.descendant(of: find.byKey(const ValueKey('script-active-http')), matching: find.text('3')), findsOneWidget);
    expect(find.byKey(const ValueKey('script-active-stream')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('script-active-total')), matching: find.text('15')), findsOneWidget);
    await _capture(tester, harness.frame, 'active-script-counts');
    count = 0; await tester.pump(const Duration(seconds: 2)); await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('script-active-http')), matching: find.text('0')), findsOneWidget);
    harness.events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 7}}); await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('script-active-http')), findsNothing);
    final calls = harness.calls.where((call) => call.method == 'scripts.status').length;
    await tester.pump(const Duration(seconds: 3));
    expect(harness.calls.where((call) => call.method == 'scripts.status'), hasLength(calls));
    expect(tester.takeException(), isNull);
  });

  testWidgets('storage management shows quarantined files and clears only the chosen namespace', (tester) async {
    final harness = await _mount(tester, status: 'Stopped');
    harness.handler = (call) async {
      if (call.method == 'scripts.storage') return jsonEncode({'namespaces': [{'name': 'alpha', 'bytes': 12, 'values': {'key': 'value'}}], 'corrupt': ['bad.corrupt']});
      if (call.method == 'scripts.storage.clear') return jsonEncode({'namespaces': [], 'corrupt': ['bad.corrupt']});
      return null;
    };
    await _open(tester, const ScriptStoragePage());
    expect(find.text('value'), findsOneWidget); expect(find.text('bad.corrupt'), findsOneWidget);
    await _tap(tester, find.byTooltip('Clear'), settle: false); await _tap(tester, find.text('Delete'));
    expect(json(harness.calls.singleWhere((call) => call.method == 'scripts.storage.clear').arguments), {'namespace': 'alpha'});
    expect(find.text('value'), findsNothing); expect(find.text('bad.corrupt'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('storage confirmation becomes harmless when the service starts', (tester) async {
    final harness = await _mount(tester, status: 'Stopped');
    harness.handler = (call) async => call.method == 'scripts.storage' ? '{"namespaces":[],"corrupt":[]}' : null;
    await _open(tester, const ScriptStoragePage());
    await _tap(tester, find.text('Clear all script storage'), settle: false);
    harness.events.add({'type': 'dashboard', 'value': {'status': 'Started', 'selectedProfileId': 7}}); await tester.pump(const Duration(milliseconds: 400));
    await _tap(tester, find.text('Delete'));
    expect(harness.calls.where((call) => call.method == 'scripts.storage.clear'), isEmpty);
    expect(find.text('Stop the local service before managing script storage'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  for (final detail in [false, true]) {
    testWidgets('invalid enabled module can be disabled with the ${detail ? 'detail' : 'list'} switch', (tester) async {
      final harness = await _mount(tester, status: 'Stopped');
      harness.config = {'experimental': {'modules': [{'id': 'invalid', 'name': 'Invalid enabled', 'enabled': true, 'content': '{}'}]}};
      await harness.store.load();
      harness.handler = (call) async => switch (call.method) {
        'profiles.moduleDescribe' || 'profiles.moduleDetails' => jsonEncode({'supported': true, 'error': 'Missing attachment', 'hasScripts': true, 'lines': {}}),
        _ => null,
      };
      await _open(tester, BBoxModulesPage(store: harness.store));
      if (detail) await _tap(tester, find.text('Invalid enabled'));
      final toggle = find.byType(Switch).hitTestable();
      expect(toggle, findsOneWidget); expect(tester.widget<Switch>(toggle).value, isTrue);
      await _tap(tester, toggle);
      expect(harness.store.entries(const ['experimental', 'modules']).single['enabled'], isFalse);
      expect(tester.widget<Switch>(find.byType(Switch).hitTestable()).value, isFalse);
      expect(harness.calls.where((call) => call.method == 'profiles.write'), hasLength(1));
      expect(harness.calls.where((call) => call.method == 'profiles.moduleCheck'), isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('invalid module detail repairs attachments one by one and allows deleting a broken file', (tester) async {
    final harness = await _mount(tester, status: 'Stopped');
    const first = 'Zmlyc3Q=', second = 'c2Vjb25k';
    harness.config = {'experimental': {'modules': [{'id': 'incomplete', 'name': 'Incomplete', 'enabled': false, 'content': '{}', 'attachments': {'bad.js': 'broken'}}]}};
    await harness.store.load();
    var selected = 0;
    Json describe(Json item) {
      final attachments = json(item['attachments']);
      final complete = attachments['first.js'] == first && attachments['second.js'] == second;
      return {'supported': true, 'hasScripts': true,
        if (!complete) 'error': 'Missing module attachment',
        'lines': complete ? {'script': [{'text': 'Task', 'kind': 'generic', 'index': 0}]} : {}};
    }
    harness.handler = (call) async {
      final args = json(call.arguments);
      switch (call.method) {
        case 'profiles.moduleDescribe': return jsonEncode(describe(json(jsonDecode(args['module'] as String))));
        case 'profiles.moduleDetails': return jsonEncode(describe(harness.store.entries(const ['experimental', 'modules']).single));
        case 'profiles.moduleFile':
          expect(args['attachment'], isTrue); selected++;
          return {'name': selected == 1 ? 'first.js' : 'second.js', 'base64': selected == 1 ? first : second};
        case 'profiles.moduleCheck':
          final candidate = rows(jsonDecode(args['modules'] as String)).single;
          expect(candidate['attachments'], {'first.js': first, 'second.js': second}); expect(candidate['enabled'], isFalse); return true;
      }
      return null;
    };
    await _open(tester, BBoxModulesPage(store: harness.store)); await _tap(tester, find.text('Incomplete'));
    await _tap(tester, find.text('Add local file'));
    var item = harness.store.entries(const ['experimental', 'modules']).single;
    expect(item['attachments'], {'bad.js': 'broken', 'first.js': first}); expect(item['enabled'], isFalse);
    expect(harness.calls.where((call) => call.method == 'profiles.moduleCheck'), isEmpty);
    final broken = find.text('bad.js');
    await _reveal(tester, broken);
    await tester.longPress(broken); await tester.pumpAndSettle();
    await _tap(tester, find.text('Delete').hitTestable().last); await _tap(tester, find.text('Delete').hitTestable().last);
    expect(harness.store.entries(const ['experimental', 'modules']).single['attachments'], {'first.js': first});
    expect(harness.calls.where((call) => call.method == 'profiles.moduleCheck'), isEmpty);
    await _tap(tester, find.text('Add local file'));
    item = harness.store.entries(const ['experimental', 'modules']).single;
    expect(item['attachments'], {'first.js': first, 'second.js': second}); expect(item['enabled'], isFalse);
    await _reveal(tester, find.text('Script')); expect(find.text('Script'), findsOneWidget);
    expect(harness.calls.where((call) => call.method == 'profiles.moduleCheck'), hasLength(1));
    expect(harness.calls.where((call) => call.method == 'profiles.write'), hasLength(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('module generic cancel button targets the in-flight request', (tester) async {
    final harness = await _mount(tester);
    harness.config = {'experimental': {'scripts': {'enabled': true}, 'modules': [{'id': 'm', 'name': 'Tools', 'enabled': true, 'content': '{}'}]}};
    await harness.store.load();
    final pending = Completer<Json>(); Json? run;
    harness.handler = (call) async {
      switch (call.method) {
        case 'profiles.moduleDescribe': case 'profiles.moduleDetails': return jsonEncode({'supported': true, 'hasScripts': true,
          'lines': {'script': [{'text': 'Slow task', 'kind': 'generic', 'index': 0}]}});
        case 'scripts.run': run = json(call.arguments); return pending.future;
        case 'scripts.cancel': expect(json(call.arguments)['requestId'], run!['requestId']); pending.complete({'error': 'Cancelled'}); return true;
      }
      return null;
    };
    await _open(tester, BBoxModulesPage(store: harness.store));
    await _tap(tester, find.text('Tools').last); await _tap(tester, find.text('Script'));
    await tester.longPress(find.text('Slow task')); await tester.pumpAndSettle();
    await tester.tap(find.text('Run now').hitTestable());
    await tester.pump(); await tester.pump(const Duration(milliseconds: 600)); await tester.pump();
    expect(run?['type'], 'generic'); expect(run?['index'], 0);
    expect(find.text('Slow task').hitTestable(), findsOneWidget);
    await tester.longPress(find.text('Slow task'));
    await tester.pump(); await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('Cancel script').hitTestable()); await tester.pumpAndSettle();
    expect(harness.calls.where((call) => call.method == 'scripts.cancel'), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('panel cancel is explicit and hidden pages do not request starting an already running service', (tester) async {
    final harness = await _mount(tester);
    final pending = Completer<Json>(); Json? run;
    harness.handler = (call) async {
      switch (call.method) {
        case 'profiles.modulePanels': return jsonEncode([{'moduleId': 'm', 'name': 'Panel', 'index': 0, 'title': 'Panel', 'updateInterval': 0}]);
        case 'scripts.run': run = json(call.arguments); return pending.future;
        case 'scripts.cancel': expect(json(call.arguments)['requestId'], run!['requestId']); pending.complete({'error': 'Cancelled'}); return true;
      }
      return null;
    };
    await _open(tester, const ModulePanelsPage(profileId: 7));
    await tester.tap(find.byTooltip('Refresh')); await tester.pump(const Duration(milliseconds: 400));
    expect(run?['panelName'], 'Panel');
    await tester.tap(find.byTooltip('Cancel script')); await tester.pumpAndSettle();
    expect(harness.calls.where((call) => call.method == 'scripts.cancel'), hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive); await tester.pumpAndSettle();
    expect(find.text('Start the local service and enable scripts to refresh this panel.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late MITM check cannot expose local state after switching remote', (tester) async {
    final harness = await _mount(tester);
    final pending = Completer<Json>();
    harness.handler = (call) async => call.method == 'profiles.mitmCheck' ? pending.future : null;
    await _open(tester, BoxPage(title: 'Rewrite', children: [RewriteMitmNotice(store: harness.store, url: 'https://api.test/mock')]));
    expect(find.text('Checking HTTPS decryption'), findsOneWidget);
    harness.events.add({'type': 'dashboard', 'value': {'status': 'Started', 'selectedProfileId': 7, 'remote': 'Remote box', 'remoteConnected': true}});
    await tester.pumpAndSettle(); pending.complete({'enabled': true, 'matched': true}); await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rewrite-mitm-status')), findsNothing);
    expect(find.text('The captured URL matches the HTTPS decryption scope.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MITM notice replaces disabled state and ignores a result from an obsolete profile revision', (tester) async {
    final harness = await _mount(tester), old = Completer<Json>();
    harness.handler = (call) async {
      if (call.method == 'capture.ca.snapshot') return {'exists': true, 'valid': true, 'keyAvailable': true, 'userTrusted': true};
      if (call.method != 'profiles.mitmCheck') return null;
      return switch (json(call.arguments)['revision']) {
        'r1' => {'enabled': false, 'matched': false},
        'r2' => old.future,
        _ => {'enabled': true, 'matched': true},
      };
    };
    await _open(tester, BoxPage(title: 'Rewrite', children: [RewriteMitmNotice(store: harness.store, url: 'https://api.test/mock')]));
    expect(find.text('HTTPS decryption is disabled in this profile.'), findsOneWidget);
    harness.revision = 'r2'; await harness.store.load(); await tester.pumpAndSettle();
    expect(find.text('Checking HTTPS decryption'), findsOneWidget);
    harness.revision = 'r3'; await harness.store.load(); await tester.pumpAndSettle();
    old.complete({'enabled': true, 'matched': false}); await tester.pumpAndSettle();
    expect(find.text('The captured URL matches the HTTPS decryption scope.'), findsOneWidget);
    expect(find.text('The captured URL does not match the HTTPS decryption scope.'), findsNothing);
    expect(harness.calls.where((call) => call.method == 'profiles.mitmCheck').map((call) => json(call.arguments)['revision']), ['r1', 'r2', 'r3']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('module description retry clears failed futures and invalid enabled modules can turn off', (tester) async {
    final harness = await _mount(tester);
    final module = {'id': 'broken', 'name': 'Broken', 'enabled': true, 'content': '{}'};
    harness.config = {'experimental': {'modules': [module]}}; await harness.store.load();
    var attempts = 0;
    harness.handler = (call) async {
      if (call.method == 'profiles.moduleDescribe') {
        attempts++;
        if (attempts == 1) throw PlatformException(code: 'temporary', message: 'Retry');
        return jsonEncode({'supported': true, 'error': 'Missing attachment', 'lines': {}});
      }
      return null;
    };
    final actions = ModuleActions(harness.store); addTearDown(actions.dispose);
    await expectLater(actions.description(module), throwsA(isA<PlatformException>()));
    expect((await actions.description(module))['error'], 'Missing attachment'); expect(attempts, 2);
    expect(await actions.toggle(tester.element(find.byType(HomePage)), module, false, harness.store.revision), isTrue);
    expect(harness.store.entries(const ['experimental', 'modules']).single['enabled'], false);
    expect(attempts, 2, reason: 'Disabling invalid modules must not invoke validation.');
    expect(tester.takeException(), isNull);
  });

  testWidgets('module enable validation cannot use the context of a closed editor', (tester) async {
    final harness = await _mount(tester);
    final module = {'id': 'closed', 'name': 'Closed', 'enabled': false, 'content': '{}'};
    harness.config = {'experimental': {'modules': [module]}}; await harness.store.load();
    final pending = Completer<String>();
    harness.handler = (call) async => call.method == 'profiles.moduleDescribe' ? pending.future : null;
    final actions = ModuleActions(harness.store); addTearDown(actions.dispose);
    late BuildContext editorContext;
    await _open(tester, BoxPage(title: 'Editor', children: [Builder(builder: (context) { editorContext = context; return const SizedBox(); })]));
    final enabled = actions.toggle(editorContext, module, true, harness.store.revision);
    await tester.pump(); Navigator.of(editorContext).pop(); await tester.pumpAndSettle();
    expect(editorContext.mounted, isFalse);
    pending.complete(jsonEncode({'supported': false, 'lines': {}}));
    expect(await enabled, isFalse); await tester.pumpAndSettle();
    expect(harness.calls.where((call) => call.method == 'profiles.write'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile revision changes cancel an old panel refresh and discard its late success', (tester) async {
    final harness = await _mount(tester);
    final old = Completer<Json>(), runs = <Json>[], cancelled = <String>[];
    harness.handler = (call) async {
      final args = json(call.arguments);
      switch (call.method) {
        case 'profiles.modulePanels':
          final current = args['revision'] == 'r2';
          return jsonEncode([{'moduleId': 'm', 'name': 'Panel', 'index': current ? 3 : 0,
            'title': current ? 'Current revision' : 'Original revision', 'updateInterval': 0}]);
        case 'scripts.run':
          runs.add(args);
          return args['revision'] == 'r1' ? old.future : {'panel': jsonEncode({'title': 'Current result'})};
        case 'scripts.cancel': cancelled.add(args['requestId'] as String); return true;
      }
      return null;
    };
    await _open(tester, const ModulePanelsPage(profileId: 7));
    await tester.tap(find.byTooltip('Refresh')); await tester.pump(const Duration(milliseconds: 400));
    expect(runs.single['revision'], 'r1'); expect(runs.single['index'], 0);
    harness.revision = 'r2';
    harness.events.add({'type': 'profiles', 'value': [{'id': 7, 'name': 'Updated local'}]});
    await tester.pumpAndSettle();
    expect(cancelled, [runs.single['requestId']]); expect(find.text('Current revision'), findsOneWidget);
    await _tap(tester, find.byTooltip('Refresh'));
    expect(runs.last['revision'], 'r2'); expect(runs.last['index'], 3);
    expect(runs.last['requestId'], isNot(runs.first['requestId'])); expect(find.text('Current result'), findsOneWidget);
    old.complete({'panel': jsonEncode({'title': 'Late obsolete result'})}); await tester.pumpAndSettle();
    expect(find.text('Current result'), findsOneWidget); expect(find.text('Late obsolete result'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('automatic panels start independently on first entry and after a clock rollback', (tester) async {
    final harness = await _mount(tester);
    final pending = <String, Completer<Json>>{}, runs = <String>[];
    harness.handler = (call) async {
      if (call.method == 'profiles.modulePanels') return jsonEncode([
        {'moduleId': 'm', 'name': 'First', 'index': 0, 'title': 'First', 'updateInterval': 2147483647},
        {'moduleId': 'm', 'name': 'Rollback', 'index': 1, 'title': 'Rollback', 'updateInterval': 3600,
          'cached': {'title': 'Future cache', 'updatedAt': DateTime.now().millisecondsSinceEpoch + 86400000}},
      ]);
      if (call.method == 'scripts.run') {
        final name = json(call.arguments)['panelName'] as String; runs.add(name); return (pending[name] = Completer<Json>()).future;
      }
      return null;
    };
    openPage(tester.element(find.byType(HomePage)), const ModulePanelsPage(profileId: 7));
    await tester.pump(const Duration(milliseconds: 400)); await tester.pump(const Duration(milliseconds: 400));
    expect(runs, ['First', 'Rollback'], reason: 'One pending panel must not block the other; both time boundaries require a refresh.');
    for (final entry in pending.entries) { entry.value.complete({'panel': jsonEncode({'title': '${entry.key} updated', 'updatedAt': DateTime.now().millisecondsSinceEpoch})}); }
    await tester.pumpAndSettle();
    expect(find.text('First updated'), findsOneWidget); expect(find.text('Rollback updated'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

}
