import 'dart:async';
import 'dart:convert';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/configuration.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/errors.dart';

const _config = <String, dynamic>{
  'route': {'rule_set': [
    {'type': 'remote', 'tag': 'geo', 'format': 'source', 'url': 'https://example.test/geo.json'},
    {'type': 'local', 'tag': 'file', 'format': 'source', 'path': 'rules.json'},
    {'type': 'remote', 'tag': ['geo-a', 'geo-b'], 'url': 'https://example.test/{tag}.srs'},
  ]},
};

class _Harness {
  final events = StreamController<dynamic>.broadcast();
  final calls = <MethodCall>[];
  String revision = 'a' * 64;
  late final BoxController box;
  late final ProfileConfigStore store;
  Iterable<MethodCall> get updates => calls.where((call) => call.method == 'profiles.updateRuleSet');
  void dashboard(Json changes) => events.add({'type': 'dashboard', 'value': {...box.dashboard, ...changes}});
}

Future<_Harness> _mount(WidgetTester tester, {Json dashboard = const {},
    Future<dynamic> Function(MethodCall)? update}) async {
  reportFlutterErrors();
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.binding.platformDispatcher.localesTestValue = [const Locale('en')];
  addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
  tester.view.physicalSize = const Size(480, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final harness = _Harness();
  const channel = MethodChannel('test.rule-set-configuration');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    harness.calls.add(call);
    if (call.method == 'ready') return {
      'version': 'test', 'coreVersion': 'test',
      'profiles': [{'id': 7, 'name': 'Profile'}],
      'dashboard': {'status': 'Started', 'selectedProfileId': 7,
        'processingGeneration': 1, 'processingApplying': false, ...dashboard},
    };
    if (call.method == 'profiles.config') return {
      'content': jsonEncode(_config), 'formatted': jsonEncode(_config), 'revision': harness.revision,
    };
    if (call.method == 'profiles.updateRuleSet') return await update?.call(call);
    return null;
  });
  harness.box = BoxController(channel: channel, events: harness.events.stream);
  harness.store = ProfileConfigStore(harness.box, {'id': 7, 'name': 'Profile'});
  await harness.store.load();
  await tester.pumpWidget(BoxApp(controller: harness.box));
  await tester.pumpAndSettle();
  addTearDown(() async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox());
    harness.store.dispose();
    await harness.events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });
  openPage(tester.element(find.byType(HomePage)), ConfigListPage(store: harness.store,
    title: 'Rule sets', path: const ['route', 'rule_set'], initial: const {}));
  await tester.pumpAndSettle();
  return harness;
}

List<PopupMenuItem> _items(WidgetTester tester, {int index = 0}) =>
  tester.widget<ContextMenuRegion>(find.byKey(ValueKey('config-entry-$index'))).menuItems!;

PopupMenuItem _menu(WidgetTester tester, String label, {int index = 0}) =>
  _items(tester, index: index).singleWhere((item) => item.label == label);

Future<void> _updateFromMenu(WidgetTester tester, {int index = 0}) async {
  final entry = find.byKey(ValueKey('config-entry-$index'));
  await tester.ensureVisible(entry);
  await tester.pumpAndSettle();
  await tester.tap(find.descendant(of: entry, matching: find.byTooltip('More')).hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.text('Update').hitTestable());
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('remote update reports progress, rejects duplicates and leaves the profile unchanged', (tester) async {
    final pending = Completer<void>();
    addTearDown(() { if (!pending.isCompleted) pending.complete(); });
    final harness = await _mount(tester, update: (_) => pending.future);
    final before = jsonEncode(harness.store.root), revision = harness.store.revision;
    expect(find.descendant(of: find.byKey(const ValueKey('config-entry-0')),
      matching: find.byTooltip('Update rule set')), findsNothing);
    final update = _menu(tester, 'Update').onPressed!;
    update();
    await tester.pump(const Duration(milliseconds: 200));
    update(); // A menu callback captured before progress must also reject duplicates.
    await tester.pump();
    expect(harness.updates, hasLength(1));
    expect(json(harness.updates.single.arguments), {'id': 7, 'revision': revision, 'tag': 'geo'});
    expect(find.byKey(const ValueKey('rule-set-updating-0')), findsOneWidget);
    expect(_menu(tester, 'Update').onPressed, isNull);
    expect(_menu(tester, 'Edit').onPressed, isNull);
    expect(_menu(tester, 'Delete').onPressed, isNull);
    expect(await harness.store.set(const ['log'], {'level': 'debug'}), isFalse);
    await harness.store.load();
    expect(harness.calls.where((call) => call.method == 'profiles.config'), hasLength(1));
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rule-set-updating-0')), findsNothing);
    expect(find.text('Rule set updated'), findsOneWidget);
    expect(jsonEncode(harness.store.root), before);
    expect(harness.store.revision, revision);
    expect(harness.calls.any((call) => call.method == 'profiles.write' || call.method == 'service.start'), isFalse);
    expect(_items(tester, index: 1).where((item) => item.label == 'Update'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed update shows its error and permits retry', (tester) async {
    var reject = true;
    final harness = await _mount(tester, update: (_) async {
      if (reject) throw PlatformException(code: 'update', message: 'Download failed');
    });
    await _updateFromMenu(tester);
    expect(find.text('Download failed'), findsOneWidget);
    expect(find.text('Rule set updated'), findsNothing);
    reject = false;
    await _updateFromMenu(tester);
    expect(harness.updates, hasLength(2));
    expect(find.text('Download failed'), findsNothing);
    expect(find.text('Rule set updated'), findsOneWidget);
  });

  testWidgets('array tags update each running rule set in order', (tester) async {
    final first = Completer<void>();
    addTearDown(() { if (!first.isCompleted) first.complete(); });
    final harness = await _mount(tester, update: (call) async {
      if (json(call.arguments)['tag'] == 'geo-a') await first.future;
    });
    _menu(tester, 'Update', index: 2).onPressed!();
    await tester.pump(const Duration(milliseconds: 200));
    expect(harness.updates.map((call) => json(call.arguments)['tag']), ['geo-a']);
    expect(harness.store.isRuleSetUpdating('geo-b'), isTrue);
    first.complete();
    await tester.pumpAndSettle();
    expect(harness.updates.map((call) => json(call.arguments)['tag']), ['geo-a', 'geo-b']);
    expect(find.text('Rule set updated'), findsOneWidget);
  });

  for (final state in ['stopped', 'unselected', 'applying', 'remote']) {
    testWidgets('$state cannot update a local remote rule set', (tester) async {
      final dashboard = switch (state) {
        'stopped' => <String, dynamic>{'status': 'Stopped'},
        'unselected' => <String, dynamic>{'selectedProfileId': 8},
        'applying' => <String, dynamic>{'processingApplying': true},
        _ => <String, dynamic>{'remote': 'Server', 'remoteId': 9, 'remoteConnected': true},
      };
      final harness = await _mount(tester, dashboard: dashboard);
      expect(await harness.store.updateRuleSets(['geo'], expectedRevision: harness.revision), isFalse);
      if (state == 'remote') {
        expect(find.byKey(const ValueKey('config-entry-0')), findsNothing);
        expect(find.text('Disconnect remote session to edit local profiles'), findsOneWidget);
      } else {
        expect(_menu(tester, 'Update').onPressed, isNull);
        if (state != 'applying') expect(find.text('Select and start this profile to update remote rule sets.'), findsOneWidget);
      }
      expect(harness.updates, isEmpty);
    });
  }

  for (final change in ['profile', 'service', 'generation', 'session', 'page']) {
    testWidgets('$change suppresses late results from an array update', (tester) async {
      final pending = Completer<void>();
      addTearDown(() { if (!pending.isCompleted) pending.complete(); });
      final harness = await _mount(tester, update: (_) => pending.future);
      _menu(tester, 'Update', index: 2).onPressed!();
      await tester.pump(const Duration(milliseconds: 200));
      switch (change) {
        case 'profile': harness.dashboard({'selectedProfileId': 8});
        case 'service': harness.dashboard({'status': 'Stopping'});
        case 'generation': harness.dashboard({'processingGeneration': 2});
        case 'session': harness.dashboard({'remote': 'Server', 'remoteId': 9, 'remoteConnected': true});
        case 'page': Navigator.pop(tester.element(find.byType(ConfigListPage)));
      }
      await tester.pump(const Duration(milliseconds: 400));
      pending.complete();
      await tester.pumpAndSettle();
      // Navigating away hides feedback; an already requested batch may finish.
      expect(harness.updates, hasLength(change == 'page' ? 2 : 1));
      expect(find.text('Rule set updated'), findsNothing);
      expect(harness.store.updatingRuleSets, isFalse);
      expect(tester.takeException(), isNull);
    });
  }
}
