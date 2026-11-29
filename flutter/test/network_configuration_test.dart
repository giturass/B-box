import 'dart:async';
import 'dart:convert';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/configuration.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/errors.dart';

const _outbound = <String, dynamic>{'type': 'direct', 'tag': 'old-outbound'};
const _keptOutbound = <String, dynamic>{'type': 'direct', 'tag': 'kept-direct'};
const _endpoint = <String, dynamic>{'type': 'tailscale', 'tag': 'old-endpoint'};
const _otherEndpoint = <String, dynamic>{'type': 'tailscale', 'tag': 'other-endpoint'};
const _group = <String, dynamic>{
  'type': 'selector', 'tag': 'choice',
  'outbounds': ['old-outbound', 'old-endpoint'], 'default': 'old-outbound',
};

Json _config({List<Json> outbounds = const [_outbound, _group],
  List<Json> endpoints = const [_endpoint, _otherEndpoint], String finalTag = 'choice'}) => {
  'dns': {'servers': [{'type': 'local', 'tag': 'system'}]},
  'route': {'final': finalTag},
  'outbounds': outbounds,
  'endpoints': endpoints,
  'experimental': {'cache_file': {'enabled': true}},
};

const _sections = [
  (title: 'Outbounds', path: 'outbounds', tag: 'old-outbound', entry: _outbound,
    renamed: <String, dynamic>{'type': 'direct', 'tag': 'renamed-outbound'}, remaining: 'choice'),
  (title: 'Endpoints', path: 'endpoints', tag: 'old-endpoint', entry: _endpoint,
    renamed: <String, dynamic>{'type': 'tailscale', 'tag': 'renamed-endpoint'}, remaining: 'other-endpoint'),
];

// These are backend response fixtures. The mock never rewrites references from
// the requested edit; that behavior belongs to the libbox regression tests.
Json _renamedConfig(String section) => section == 'outbounds' ? _config(
  outbounds: [
    {'type': 'direct', 'tag': 'renamed-outbound'},
    {'type': 'selector', 'tag': 'choice', 'outbounds': ['renamed-outbound', 'old-endpoint'], 'default': 'renamed-outbound'},
  ],
) : _config(outbounds: [
  _outbound,
  {'type': 'selector', 'tag': 'choice', 'outbounds': ['old-outbound', 'renamed-endpoint'], 'default': 'old-outbound'},
], endpoints: [{'type': 'tailscale', 'tag': 'renamed-endpoint'}, _otherEndpoint]);

Json _removedConfig(String section) => section == 'outbounds' ? _config(
  outbounds: [{'type': 'selector', 'tag': 'choice', 'outbounds': ['old-endpoint']}],
) : _config(outbounds: [
  _outbound,
  {'type': 'selector', 'tag': 'choice', 'outbounds': ['old-outbound'], 'default': 'old-outbound'},
], endpoints: [_otherEndpoint]);

Json _unreferencedConfig(String section, List<Json> entries) => _config(
  outbounds: section == 'outbounds' ? [...entries, _keptOutbound] : [_keptOutbound],
  endpoints: section == 'endpoints' ? entries : [], finalTag: 'kept-direct',
);

class _NetworkHarness {
  _NetworkHarness(this.config);
  Json config, stats = {'outbounds': 2, 'endpoints': 2};
  String revision = 'revision-1';
  final events = StreamController<dynamic>.broadcast();
  final calls = <MethodCall>[];
  late final BoxController box;
  late final ProfileConfigStore store;

  Json wire() => {'content': jsonEncode(config), 'formatted': jsonEncode(config), 'revision': revision, 'stats': stats};
  Json response(Json next, String nextRevision, Json nextStats) {
    config = next;
    revision = nextRevision;
    stats = nextStats;
    return wire();
  }

  List<MethodCall> get mutations => calls.where((call) =>
    call.method == 'profiles.write' || call.method == 'profiles.setNode' ||
    call.method == 'profiles.removeNode' || call.method.startsWith('nodes.')).toList();
}

Future<_NetworkHarness> _mount(WidgetTester tester, {Json? config,
  Future<dynamic> Function(MethodCall, _NetworkHarness)? handler}) async {
  reportFlutterErrors();
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.binding.platformDispatcher.localesTestValue = [const Locale('en')];
  addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final harness = _NetworkHarness(config ?? _config());
  const channel = MethodChannel('test.network-configuration');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    harness.calls.add(call);
    if (call.method == 'ready') return {
      'version': 'test', 'coreVersion': 'test', 'preferences': {'locale': 'en', 'clipboardImport': false},
      'profiles': [{'id': 7, 'name': 'Editing profile'}, {'id': 8, 'name': 'Selected profile'}],
      'dashboard': {'status': 'Stopped', 'selectedProfileId': 8},
    };
    if (call.method == 'profiles.config') {
      expect(json(call.arguments), {'id': 7});
      return harness.wire();
    }
    return await handler?.call(call, harness);
  });
  harness.box = BoxController(channel: channel, events: harness.events.stream);
  harness.store = ProfileConfigStore(harness.box, {'id': 7, 'name': 'Editing profile'});
  await harness.store.load();
  await tester.pumpWidget(BoxApp(controller: harness.box));
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    harness.store.dispose();
    await harness.events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });
  openPage(tester.element(find.byType(HomePage)), NetworkConfigPage(store: harness.store));
  await tester.pumpAndSettle();
  expect(harness.box.selectedProfileId, 8);
  return harness;
}

Future<void> _openList(WidgetTester tester, String title) async {
  final row = find.descendant(of: find.byType(NetworkConfigPage), matching: find.text(title));
  await tester.ensureVisible(row);
  await tester.pumpAndSettle();
  await tester.tap(row.hitTestable());
  await tester.pumpAndSettle();
  expect(find.byType(ConfigListPage), findsOneWidget);
}

Finder get _field => find.descendant(of: find.byType(ConfigValueEditor), matching: find.byType(TextField));

Future<void> _edit(WidgetTester tester, Json value) async {
  final entry = find.byKey(const ValueKey('config-entry-0'));
  await tester.ensureVisible(entry);
  await tester.pumpAndSettle();
  await tester.tap(find.descendant(of: entry, matching: find.byType(Card)).hitTestable());
  await tester.pumpAndSettle();
  expect(find.byType(ConfigValueEditor), findsOneWidget);
  await tester.enterText(_field, jsonEncode(value));
  await tester.pumpAndSettle();
}

Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Save').last.hitTestable());
  await tester.pumpAndSettle();
}

Future<void> _requestDelete(WidgetTester tester) async {
  final entry = find.byKey(const ValueKey('config-entry-0'));
  await tester.ensureVisible(entry);
  await tester.pumpAndSettle();
  await tester.tap(find.descendant(of: entry, matching: find.byTooltip('More')).hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.text('Delete').hitTestable());
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
}

Future<void> _confirmDelete(WidgetTester tester) async {
  await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Delete')).last);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('whole-config encoding failures retain the loaded configuration without calling the bridge', () async {
    const channel = MethodChannel('test.network-config-encoding');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'profiles.config' ? {
        'formatted': jsonEncode(_config()), 'revision': 'revision-1', 'stats': {'groups': 1},
      } : null;
    });
    final box = BoxController(channel: channel, events: const Stream.empty());
    final store = ProfileConfigStore(box, {'id': 7});
    addTearDown(() {
      store.dispose();
      box.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await store.load();
    final loaded = store.root;
    expect(await store.set(['experimental', 'invalid'], Object()), isFalse);
    expect(store.root, same(loaded));
    expect(store.value(['experimental', 'invalid']), isNull);
    expect(store.revision, 'revision-1');
    expect(store.stats, {'groups': 1});
    expect(store.error, isNotEmpty);
    expect(store.saving, isFalse);
    expect(calls.map((call) => call.method), ['profiles.config']);
  });

  for (final section in _sections) {
    testWidgets('${section.title} rename and delete use the fixed profile and refresh from backend results', (tester) async {
      final renamed = _renamedConfig(section.path), removed = _removedConfig(section.path);
      final removedStats = <String, dynamic>{
        'outbounds': section.path == 'outbounds' ? 1 : 2,
        'endpoints': section.path == 'endpoints' ? 1 : 2, 'groups': 1,
      };
      final harness = await _mount(tester, handler: (call, harness) async {
        if (call.method == 'profiles.setNode') return harness.response(renamed, 'revision-2', {'outbounds': 2, 'endpoints': 2, 'groups': 1});
        if (call.method == 'profiles.removeNode') return harness.response(removed, 'revision-3', removedStats);
        return null;
      });
      await _openList(tester, section.title);
      await _edit(tester, section.renamed);
      await _save(tester);
      expect(harness.mutations.map((call) => call.method), ['profiles.setNode']);
      final editArgs = json(harness.mutations.single.arguments);
      expect({...editArgs}..remove('content'), {'id': 7, 'tag': section.tag, 'revision': 'revision-1'});
      expect(jsonDecode(editArgs['content'] as String), section.renamed);
      expect(harness.store.root, renamed);
      expect(harness.store.revision, 'revision-2');
      expect(harness.store.stats, {'outbounds': 2, 'endpoints': 2, 'groups': 1});
      expect(find.byType(ConfigValueEditor), findsNothing);
      expect(find.text(section.renamed['tag'] as String), findsOneWidget);
      expect(find.text(section.tag), findsNothing);

      await _requestDelete(tester);
      await _confirmDelete(tester);
      expect(harness.mutations.map((call) => call.method), ['profiles.setNode', 'profiles.removeNode']);
      expect(json(harness.mutations.last.arguments), {'id': 7, 'tag': section.renamed['tag'], 'revision': 'revision-2'});
      expect(harness.store.root, removed);
      expect(harness.store.revision, 'revision-3');
      expect(harness.store.stats, removedStats);
      expect(find.text(section.renamed['tag'] as String), findsNothing);
      expect(find.text(section.remaining), findsOneWidget);
      expect(harness.store.saving, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('${section.title} rejected edits preserve the draft and rejected deletes preserve the saved config', (tester) async {
      var rejectEdit = true;
      const failure = 'Referenced node cannot be changed';
      final original = _config(), renamed = _renamedConfig(section.path);
      final harness = await _mount(tester, config: original, handler: (call, harness) async {
        if (call.method == 'profiles.setNode') {
          if (rejectEdit) throw PlatformException(code: 'config', message: failure);
          return harness.response(renamed, 'revision-2', {'groups': 1});
        }
        if (call.method == 'profiles.removeNode') throw PlatformException(code: 'config', message: failure);
        return null;
      });
      await _openList(tester, section.title);
      await _edit(tester, section.renamed);
      await _save(tester);
      expect(harness.mutations.map((call) => call.method), ['profiles.setNode']);
      expect(find.byType(ConfigValueEditor), findsOneWidget);
      expect(find.descendant(of: find.byType(ConfigValueEditor), matching: find.text(failure)), findsOneWidget);
      expect(tester.widget<TextField>(_field).controller!.text, jsonEncode(section.renamed));
      expect(tester.widget<BoxEditGuard>(find.byType(BoxEditGuard)).dirty, isTrue);
      expect(harness.store.root, original);
      expect(harness.store.revision, 'revision-1');
      expect(harness.store.stats, {'outbounds': 2, 'endpoints': 2});
      expect(harness.store.saving, isFalse);

      rejectEdit = false;
      await _save(tester);
      expect(find.byType(ConfigValueEditor), findsNothing);
      expect(harness.store.root, renamed);
      await _requestDelete(tester);
      await _confirmDelete(tester);
      expect(harness.mutations.map((call) => call.method), ['profiles.setNode', 'profiles.setNode', 'profiles.removeNode']);
      expect(json(harness.mutations.last.arguments), {'id': 7, 'tag': section.renamed['tag'], 'revision': 'revision-2'});
      expect(harness.store.root, renamed);
      expect(harness.store.revision, 'revision-2');
      expect(harness.store.error, failure);
      expect(harness.store.saving, isFalse);
      expect(find.text(section.renamed['tag'] as String), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('${section.title} stale menu edit cannot target an item shifted into its old index', (tester) async {
      final harness = await _mount(tester);
      await _openList(tester, section.title);
      final menu = tester.widget<ContextMenuRegion>(find.byKey(const ValueKey('config-entry-0'))).menuItems!;
      final staleEdit = menu.singleWhere((item) => item.label == 'Edit').onPressed!;
      harness.response(_removedConfig(section.path), 'reloaded', {'groups': 1});
      await harness.store.load();
      await tester.pumpAndSettle();
      expect(find.text(section.remaining), findsOneWidget);
      staleEdit();
      await tester.pumpAndSettle();
      expect(find.byType(ConfigValueEditor), findsNothing);
      expect(harness.mutations, isEmpty);
      expect(harness.store.revision, 'reloaded');
      expect(tester.takeException(), isNull);
    });

    testWidgets('${section.title} reload during deletion confirmation prevents submitting an outdated delete', (tester) async {
      final harness = await _mount(tester);
      await _openList(tester, section.title);
      await _requestDelete(tester);
      final latest = _removedConfig(section.path);
      harness.response(latest, 'reloaded', {'groups': 1});
      await harness.store.load();
      await tester.pumpAndSettle();
      await _confirmDelete(tester);
      expect(harness.mutations, isEmpty);
      expect(harness.store.root, latest);
      expect(harness.store.revision, 'reloaded');
      expect(harness.store.error, contains('Configuration changed; reload it before saving'));
      expect(find.text(section.remaining), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('${section.title} reload after opening an editor rejects its captured revision and preserves the draft', (tester) async {
      final harness = await _mount(tester);
      await _openList(tester, section.title);
      await _edit(tester, section.renamed);
      final latest = _removedConfig(section.path);
      harness.response(latest, 'reloaded', {'groups': 1});
      await harness.store.load();
      await tester.pumpAndSettle();
      await _save(tester);
      expect(harness.mutations, isEmpty);
      expect(harness.store.root, latest);
      expect(harness.store.revision, 'reloaded');
      expect(find.byType(ConfigValueEditor), findsOneWidget);
      expect(tester.widget<TextField>(_field).controller!.text, jsonEncode(section.renamed));
      expect(harness.store.error, contains('Configuration changed; reload it before saving'));
      expect(tester.takeException(), isNull);
    });

    for (final mode in ['untagged', 'clear tag', 'new']) {
      testWidgets('${section.title} $mode entries keep the whole-config write path', (tester) async {
        final initial = mode == 'untagged' ? ({...section.entry}..remove('tag')) : section.entry;
        final original = _unreferencedConfig(section.path, [initial]);
        final edited = mode == 'clear tag' ? {...section.entry, 'tag': ''} : section.renamed;
        final expected = _unreferencedConfig(section.path, []);
        final entries = List<Json>.of(rows(original[section.path]));
        if (mode == 'new') { entries.add(edited); }
        else { entries[0] = edited; }
        expected[section.path] = entries;
        final harness = await _mount(tester, config: original, handler: (call, harness) async =>
          call.method == 'profiles.write' ? harness.response(expected, 'revision-2', {'groups': 1}) : null);
        await _openList(tester, section.title);
        if (mode == 'new') {
          await tester.tap(find.byTooltip('Add').last.hitTestable());
          await tester.pumpAndSettle();
          await tester.enterText(_field, jsonEncode(edited));
          await tester.pumpAndSettle();
        } else {
          await _edit(tester, edited);
        }
        await _save(tester);
        expect(harness.mutations.map((call) => call.method), ['profiles.write']);
        final args = json(harness.mutations.single.arguments);
        expect({...args}..remove('content'), {'id': 7, 'revision': 'revision-1'});
        expect(jsonDecode(args['content'] as String), expected);
        expect(harness.store.root, expected);
        expect(harness.store.revision, 'revision-2');
        expect(find.byType(ConfigValueEditor), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('${section.title} deleting an untagged entry keeps the whole-config write path', (tester) async {
      final original = _unreferencedConfig(section.path, [{...section.entry}..remove('tag')]);
      final expected = _unreferencedConfig(section.path, []);
      final harness = await _mount(tester, config: original, handler: (call, harness) async =>
        call.method == 'profiles.write' ? harness.response(expected, 'revision-2', {'groups': 1}) : null);
      await _openList(tester, section.title);
      await _requestDelete(tester);
      await _confirmDelete(tester);
      expect(harness.mutations.map((call) => call.method), ['profiles.write']);
      final args = json(harness.mutations.single.arguments);
      expect({...args}..remove('content'), {'id': 7, 'revision': 'revision-1'});
      expect(jsonDecode(args['content'] as String), expected);
      expect(harness.store.root, expected);
      expect(harness.store.revision, 'revision-2');
      expect(find.text(section.entry['type'] as String), findsNothing);
      if (section.path == 'outbounds') expect(find.text('kept-direct'), findsOneWidget);
      else expect(find.byKey(const ValueKey('config-entry-0')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
