import 'dart:async';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test.state_updates');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late StreamController<dynamic> events;
  late BoxController box;

  setUp(() {
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: channel, events: events.stream);
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'ready'
      ? {'version': 'test', 'coreVersion': 'test', 'dashboard': {'status': 'Stopped'}} : null);
  });

  tearDown(() async {
    await events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('telemetry updates only its subscribers and preserves state notifications', (tester) async {
    await box.initialize();
    final builds = {for (final aspect in BoxAspect.values) aspect: 0};
    var routeUpdates = 0;
    box.stateChanges.addListener(() => routeUpdates++);
    await tester.pumpWidget(BoxScope(controller: box, child: Directionality(
      textDirection: TextDirection.ltr,
      child: Column(children: [for (final aspect in BoxAspect.values) Builder(builder: (context) {
        final state = aspect == BoxAspect.state ? context.box : BoxScope.of(context, aspect: aspect);
        builds[aspect] = builds[aspect]! + 1;
        return Text('${aspect.name}:${state.ready}');
      })]),
    )));
    for (final (type, value, aspect) in <(String, Object, BoxAspect)>[
      ('rates', {'upload': 42, 'download': 84}, BoxAspect.traffic),
      ('dashboard', {'status': 'Stopped', 'uploadTotal': '1 MB', 'connections': 20}, BoxAspect.traffic),
      ('memory', {'total': 100}, BoxAspect.memory),
      ('logs', {'entries': [], 'defaultLogLevel': 'Warn'}, BoxAspect.logs),
      ('connections', [], BoxAspect.connections),
      ('tools', {'tailscale': []}, BoxAspect.tools),
      ('netbird', {'token': 3}, BoxAspect.tools),
      ('netbirdPing', {'token': 3, 'sampleCount': 1}, BoxAspect.diagnostics),
      ('outbounds', [], BoxAspect.diagnostics),
      ('quality', {'phase': 1}, BoxAspect.diagnostics),
      ('stun', {'phase': 1}, BoxAspect.diagnostics),
      ('ping', {'latencyMs': 10}, BoxAspect.diagnostics),
      ('transfers', [{'id': 1, 'finished': false}], BoxAspect.transfers),
      ('inbox', {'receiving': []}, BoxAspect.transfers),
      ('usbDevices', [], BoxAspect.tools),
      ('terminal', {'sessions': []}, BoxAspect.terminal),
      ('updates', {'status': 'downloading', 'downloaded': 2048, 'total': 4096}, BoxAspect.updates),
    ]) {
      final before = Map.of(builds);
      events.add({'type': type, 'value': value});
      // The broadcast arrives asynchronously and then schedules the model's frame.
      await tester.pumpAndSettle();
      for (final candidate in BoxAspect.values) {
        expect(builds[candidate], before[candidate]! + (candidate == aspect ? 1 : 0), reason: '$type -> $candidate');
      }
      expect(routeUpdates, 0);
    }
    events.add({'type': 'dashboard', 'value': {'status': 'Started', 'mode': 'rule'}});
    await tester.pumpAndSettle();
    expect(routeUpdates, 1);
    expect(builds[BoxAspect.state], 2);
    final before = Map.of(builds);
    box.notifyListeners();
    await tester.pump();
    for (final aspect in BoxAspect.values) { expect(builds[aspect], before[aspect]! + 1); }
    await tester.pumpWidget(const SizedBox());
    box.dispose();
  });

  testWidgets('the application root survives telemetry and responds to appearance changes', (tester) async {
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    final app = tester.widget<PrismApp>(find.byType(PrismApp));
    for (final (type, value) in <(String, Object)>[
      ('rates', {'upload': 1024, 'download': 2048}),
      ('memory', {'total': 100}),
      ('logs', {'entries': [], 'defaultLogLevel': 'Info'}),
      ('connections', []),
      ('tools', {'tailscale': []}),
      ('transfers', [{'id': 1, 'finished': false}]),
      ('quality', {'phase': 1}),
      ('terminal', {'sessions': []}),
      ('updates', {'status': 'downloading', 'downloaded': 2048, 'total': 4096}),
      ('dashboard', {...box.dashboard, 'uploadTotal': '2 MB', 'memory': '20 MB'}),
      ('settings', {'allowBypass': true}),
    ]) {
      events.add({'type': type, 'value': value});
      await tester.pumpAndSettle();
      expect(identical(app, tester.widget<PrismApp>(find.byType(PrismApp))), isTrue, reason: type);
    }
    events.add({'type': 'preferences', 'value': {'theme': 'dark'}});
    await tester.pumpAndSettle();
    expect(tester.widget<PrismApp>(find.byType(PrismApp)).themeMode, ThemeMode.dark);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('connection deltas retain unchanged objects and reset between subscriptions', () async {
    await box.initialize();
    Future<void> emit(Json value) async {
      events.add({'type': 'connections', 'value': value});
      await Future<void>.delayed(Duration.zero);
    }
    await emit({'reset': true, 'entries': [{'id': 'a', 'upload': 1}, {'id': 'b', 'upload': 2}]});
    final old = box.connections;
    await emit({'reset': false, 'entries': [{'id': 'a', 'upload': 5}, {'id': 'c', 'upload': 3}], 'removed': []});
    expect(box.connections.map((entry) => entry['id']), ['a', 'b', 'c']);
    expect(identical(old[1], box.connections[1]), isTrue);
    expect(old[0]['upload'], 1);
    await emit({'reset': false, 'entries': [], 'removed': ['a']});
    expect(box.connections.map((entry) => entry['id']), ['b', 'c']);
    await emit({'reset': true, 'entries': [{'id': 'remote', 'upload': 10}]});
    expect(box.connections.single['id'], 'remote');
    box.dispose();
  });

  testWidgets('group latency updates preserve nodes and notify only group consumers', (tester) async {
    await box.initialize();
    Json group(int delay, {String selected = 'A'}) => {'tag': 'group', 'selected': selected, 'selectable': true,
      'items': [{'tag': 'A', 'delay': delay, 'testedAt': 1}, {'tag': 'B', 'delay': 20, 'testedAt': 1}]};
    events.add({'type': 'groups', 'value': [group(10)]});
    await tester.pump();
    var stateBuilds = 0, groupBuilds = 0, routeUpdates = 0;
    box.stateChanges.addListener(() => routeUpdates++);
    await tester.pumpWidget(BoxScope(controller: box, child: Directionality(textDirection: TextDirection.ltr,
      child: Column(children: [
        Builder(builder: (context) { context.box; stateBuilds++; return const SizedBox(); }),
        Builder(builder: (context) { BoxScope.of(context, aspect: BoxAspect.groups); groupBuilds++; return const SizedBox(); }),
      ]))));
    final oldGroup = box.groups.single;
    final oldNodes = oldGroup['items'] as List<Json>;
    events.add({'type': 'groups', 'value': [group(30)]});
    await tester.pumpAndSettle();
    expect(stateBuilds, 1);
    expect(groupBuilds, 2);
    expect(routeUpdates, 0);
    final nextNodes = box.groups.single['items'] as List<Json>;
    expect(nextNodes.first['delay'], 30);
    expect(identical(nextNodes.last, oldNodes.last), isTrue);
    expect(oldNodes.first['delay'], 10);
    final updated = box.groups;
    events.add({'type': 'groups', 'value': [group(30)]});
    await tester.pumpAndSettle();
    expect(identical(box.groups, updated), isTrue);
    expect(groupBuilds, 2);
    events.add({'type': 'groups', 'value': [group(30, selected: 'B')]});
    await tester.pumpAndSettle();
    expect(routeUpdates, 1);
    expect(stateBuilds, 1);
    expect(identical(box.groups.single['items'], nextNodes), isTrue);
    await tester.pumpWidget(const SizedBox());
    box.dispose();
  });

  testWidgets('memory pressure clears icons and theme changes retain only the current pair', (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async => switch (call.method) {
      'ready' => {'version': 'test', 'coreVersion': 'test', 'dashboard': {'status': 'Stopped'}},
      'apps.icon' => Uint8List(4),
      _ => null,
    });
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    final original = tester.widget<PrismApp>(find.byType(PrismApp)).theme!;
    await box.appIcon('app');
    expect(box.appIcons.retainedBytes, 4);
    tester.binding.handleMemoryPressure();
    expect(box.appIcons.retainedBytes, 0);
    for (final color in [0xffff2d55, 0xff34c759, 0xff007aff]) {
      events.add({'type': 'preferences', 'value': {'color': color}});
      await tester.pumpAndSettle();
    }
    final restored = tester.widget<PrismApp>(find.byType(PrismApp)).theme!;
    expect(restored.colorScheme, original.colorScheme);
    expect(identical(restored, original), isFalse);
    events.add({'type': 'preferences', 'value': {'color': 0xff007aff, 'floatingNavigation': false}});
    await tester.pumpAndSettle();
    expect(identical(tester.widget<PrismApp>(find.byType(PrismApp)).theme, restored), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  test('startup preserves tool and network events delivered before the minimal ready response', () async {
    final ready = Completer<Json>();
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'ready' ? ready.future : null);
    final initialized = box.initialize();
    await Future<void>.delayed(Duration.zero);
    events.add({'type': 'tools', 'value': {'tailscale': [{'endpointTag': 'tail', 'authURL': 'https://login.test'}]}});
    events.add({'type': 'quality', 'value': {'phase': 3}});
    events.add({'type': 'dashboard', 'value': {'status': 'Started'}});
    events.add({'type': 'lan', 'value': {'addresses': ['192.168.1.10']}});
    events.add({'type': 'updates', 'value': {'status': 'ready', 'versionCode': 10102, 'canInstall': true}});
    await Future<void>.delayed(Duration.zero);
    ready.complete({'version': 'test', 'coreVersion': 'test', 'dashboard': {'status': 'Stopped'}, 'updates': {'status': 'idle'}});
    await initialized;
    expect(box.ready, isTrue);
    expect(box.running, isTrue);
    expect(rows(box.toolState['tailscale']).single['authURL'], 'https://login.test');
    expect(box.quality['phase'], 3);
    expect(box.lanAddresses, ['192.168.1.10']);
    expect(box.appUpdate['status'], 'ready');
    expect(box.appUpdate['canInstall'], isTrue);
    box.dispose();
  });

  test('backend reconnection restores subscriptions and preserves newer events', () async {
    final reloaded = Completer<Json>();
    var readyCalls = 0, statsCalls = 0;
    final visibleCalls = <bool>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'ready':
          if (++readyCalls == 1) return {'version': 'first', 'coreVersion': 'test', 'dashboard': {'status': 'Stopped'}};
          return reloaded.future;
        case 'logs.visible':
          visibleCalls.add(json(call.arguments)['visible'] == true);
          return null;
        case 'profiles.stats':
          return {'read': ++statsCalls};
      }
      return null;
    });
    box.setDataVisible(BoxData.logs, Object(), true);
    await box.initialize();
    expect((await box.profileStats(1))['read'], 1);
    events.add({'type': 'backendReconnected', 'value': null});
    await Future<void>.delayed(Duration.zero);
    events.add({'type': 'dashboard', 'value': {'status': 'Started'}});
    events.add({'type': 'settings', 'value': {'allowBypass': true}});
    await Future<void>.delayed(Duration.zero);
    reloaded.complete({'version': 'second', 'coreVersion': 'test', 'dashboard': {'status': 'Stopped'},
      'settings': {'allowBypass': false}});
    await Future<void>.delayed(Duration.zero);
    expect(box.ready, isTrue);
    expect(box.version, 'second');
    expect(box.running, isTrue);
    expect(box.settings['allowBypass'], isTrue);
    expect(visibleCalls, [true, true]);
    expect((await box.profileStats(1))['read'], 2);
    expect(events.hasListener, isTrue);
    box.dispose();
  });

  test('an older reconnect snapshot cannot replace a newer native session', () async {
    await box.initialize();
    final deliveredIntents = <String>[];
    final listener = box.intents.stream.listen(deliveredIntents.add);
    final older = Completer<Json>(), newer = Completer<Json>();
    var reads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'ready'
      ? (++reads == 1 ? older.future : newer.future) : null);
    events.add({'type': 'backendReconnected', 'value': null});
    await Future<void>.delayed(Duration.zero);
    events.add({'type': 'backendReconnected', 'value': null});
    await Future<void>.delayed(Duration.zero);
    newer.complete({'version': 'newer', 'coreVersion': 'test', 'dashboard': {'status': 'Started'},
      'intent': {'id': 'bf1d8af5-9f2d-4f38-a354-10d94458fdba', 'uri': 'new-intent'}});
    await Future<void>.delayed(Duration.zero);
    older.complete({'version': 'older', 'coreVersion': 'test', 'dashboard': {'status': 'Stopped'},
      'intent': {'id': 'd19bdc9d-69e9-44c3-af23-d66ff99db9b4', 'uri': 'old-intent'}});
    await Future<void>.delayed(Duration.zero);
    expect(box.version, 'newer');
    expect(box.running, isTrue);
    expect(box.pendingIntents.map((input) => input.uri), ['new-intent']);
    expect(deliveredIntents, ['new-intent']);
    await listener.cancel();
    box.dispose();
  });

  test('a restored intent wakes existing consumers after backend reconnection', () async {
    await box.initialize();
    final restored = box.intents.stream.first;
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'ready'
      ? {'version': 'restored', 'coreVersion': 'test', 'dashboard': {'status': 'Stopped'},
        'intent': {'id': 'bf1d8af5-9f2d-4f38-a354-10d94458fdba',
          'uri': 'sing-box://import?url=https%3A%2F%2Fexample.com%2Fsubscription'}} : null);
    events.add({'type': 'backendReconnected', 'value': null});
    final uri = await restored;
    expect(uri, 'sing-box://import?url=https%3A%2F%2Fexample.com%2Fsubscription');
    expect(box.pendingIntents.map((input) => input.uri), [uri]);
    box.dispose();
  });

  test('late updater replies preserve newer progress and installer events', () async {
    await box.initialize();
    final download = Completer<Json>(), snapshot = Completer<Json>();
    messenger.setMockMethodCallHandler(channel, (call) async => switch (call.method) {
      'updates.download' => download.future,
      'updates.snapshot' => snapshot.future,
      _ => null,
    });
    final downloading = box.downloadUpdate(10102);
    await Future<void>.delayed(Duration.zero);
    events.add({'type': 'updates', 'value': {'status': 'ready', 'versionCode': 10102, 'canInstall': true}});
    await Future<void>.delayed(Duration.zero);
    download.complete({'status': 'downloading', 'versionCode': 10102, 'downloaded': 0, 'total': 4096});
    await downloading;
    expect(box.appUpdate['status'], 'ready');
    final refreshing = box.refreshUpdates();
    await Future<void>.delayed(Duration.zero);
    events.add({'type': 'updates', 'value': {'status': 'installing', 'versionCode': 10102, 'canInstall': true}});
    await Future<void>.delayed(Duration.zero);
    snapshot.complete({'status': 'ready', 'versionCode': 10102, 'canInstall': true});
    await refreshing;
    expect(box.appUpdate['status'], 'installing');
    box.dispose();
  });

  test('log deltas retain existing records, evict old entries and keep pause snapshots intact', () async {
    await box.initialize();
    Json record(int id) => {'id': id, 'level': 'Debug', 'message': 'record $id'};
    Future<void> emit(Json value) async {
      events.add({'type': 'logs', 'value': value});
      await Future<void>.delayed(Duration.zero);
    }
    await emit({'reset': true, 'firstId': 1, 'defaultLogLevel': 'Info', 'entries': [record(1), record(2)]});
    final paused = List<Json>.of(box.logs);
    await emit({'reset': false, 'firstId': 2, 'defaultLogLevel': 'Warn', 'entries': [record(3)]});
    expect(box.logs.map((entry) => entry['id']), [2, 3]);
    expect(identical(box.logs.first, paused.last), isTrue);
    expect(paused.map((entry) => entry['id']), [1, 2]);
    expect(box.defaultLogLevel, 'Warn');
    await emit({'reset': false, 'firstId': 2, 'defaultLogLevel': 'Error', 'entries': []});
    expect(box.logs.map((entry) => entry['id']), [2, 3]);
    await emit({'reset': true, 'firstId': null, 'defaultLogLevel': null, 'entries': []});
    expect(box.logs, isEmpty);
    await emit({'reset': true, 'firstId': 1, 'defaultLogLevel': 'Trace', 'entries': [record(1)]});
    expect(box.logs.single['id'], 1);
    expect(box.defaultLogLevel, 'Trace');
    box.dispose();
  });
}
