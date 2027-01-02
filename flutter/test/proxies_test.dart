import 'dart:async';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/proxies.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:b_box_ui/components/proxy_card.dart';
import 'package:b_box_ui/components/proxy_list.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/errors.dart';

void main() {
  testWidgets('list groups fold per profile, build nodes lazily and locate the selected row', (tester) async {
    reportFlutterErrors();
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final events = StreamController<dynamic>.broadcast();
    const channel = MethodChannel('test.proxy-list');
    final preferences = <String, dynamic>{'locale': 'en', 'proxyLayout': 'List'};
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'ready') return {'version': 'test', 'coreVersion': 'test', 'preferences': preferences,
        'dashboard': {'status': 'Started', 'selectedProfileId': 1}};
      if (call.method == 'preferences.set') {
        preferences.addAll(json((call.arguments as Map)['value']));
        return preferences;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(BoxApp(controller: BoxController(channel: channel, events: events.stream)));
    await tester.pumpAndSettle();
    events.add({'type': 'groups', 'value': [{'tag': 'Large group', 'type': 'Selector', 'selectable': true, 'selected': 'Node 150',
      'items': [for (var index = 0; index < 200; index++) {'tag': 'Node $index', 'type': 'Direct'}]}]});
    await tester.pumpAndSettle();
    await tester.tap(find.text('Profiles').last);
    await tester.pumpAndSettle();
    expect(find.byType(ProxyListView), findsOneWidget);
    expect(find.byType(ProxyNodeCard), findsNothing);
    final chevron = find.descendant(of: find.byType(ProxyGroupHeader), matching: find.byWidgetPredicate(
      (widget) => widget is RotationTransition && widget.child is GlyphIcon &&
          (widget.child as GlyphIcon).glyph == AppGlyphs.caretDown && (widget.child as GlyphIcon).fill == 1));
    double chevronTurns() => tester.widget<RotationTransition>(chevron).turns.value;
    expect(chevronTurns(), 0);
    await tester.tap(find.byTooltip('Show more'));
    await tester.pumpAndSettle();
    expect(chevronTurns(), .5);
    expect(json(preferences['proxyUnfolded'])['local:1'], ['Large group']);
    expect(find.byType(ProxyNodeCard).evaluate().length, inInclusiveRange(1, 40));
    final selected = find.descendant(of: find.byType(ProxyNodeCard), matching: find.text('Node 150'));
    expect(selected, findsNothing);
    await tester.tap(find.byTooltip('Scroll to selected'));
    await tester.pumpAndSettle();
    expect(selected.hitTestable(), findsOneWidget);
    expect(find.byType(ProxyGroupHeader).hitTestable(), findsOneWidget);
    expect(find.text('Node 199'), findsNothing);
    await tester.tap(find.byTooltip('Test latency').first);
    await tester.pumpAndSettle();
    expect((calls.lastWhere((call) => call.method == 'groups.test').arguments as Map)['tag'], 'Large group');
    events.add({'type': 'dashboard', 'value': {'status': 'Started', 'selectedProfileId': 2}});
    await tester.pumpAndSettle();
    expect(find.byType(ProxyNodeCard), findsNothing);
    events.add({'type': 'dashboard', 'value': {'status': 'Started', 'selectedProfileId': 1}});
    await tester.pumpAndSettle();
    expect(find.byType(ProxyNodeCard).evaluate(), isNotEmpty);
    await tester.tap(find.byTooltip('Show less'));
    await tester.pumpAndSettle();
    expect(chevronTurns(), 0);
    expect(find.byType(ProxyNodeCard), findsNothing);
    expect(json(preferences['proxyUnfolded'])['local:1'], isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });

  testWidgets('automatic groups cannot send manual selection commands', (tester) async {
    final calls = <MethodCall>[];
    final events = StreamController<dynamic>.broadcast();
    const channel = MethodChannel('test.automatic');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'ready' ? {'version': 'test', 'coreVersion': 'test', 'dashboard': {'status': 'Started'}} : null;
    });
    final box = BoxController(channel: channel, events: events.stream);
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    events.add({'type': 'groups', 'value': [{'tag': 'Auto', 'selected': 'Node A', 'selectable': false, 'items': [
      {'tag': 'Node A', 'type': 'Shadowsocks', 'delay': 10}, {'tag': 'Node B', 'type': 'Shadowsocks', 'delay': 20},
    ]}]});
    await tester.pumpAndSettle();
    final destination = find.descendant(of: find.byType(NavigationSidebar),
      matching: find.byKey(const ValueKey('Profiles')));
    expect(destination.hitTestable(), findsOneWidget);
    await tester.tap(destination);
    await tester.pumpAndSettle();
    expect(find.byType(ProxiesPage), findsOneWidget);
    await tester.tap(find.text('Node B'));
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'groups.select'), isEmpty);
    expect(find.byType(ProxiesPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });

  testWidgets('the toolbar tests the displayed group and group swipes keep the primary page', (tester) async {
    reportFlutterErrors();
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final events = StreamController<dynamic>.broadcast();
    const channel = MethodChannel('test.group-toolbar');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'ready' ? {'version': 'test', 'coreVersion': 'test', 'dashboard': {'status': 'Started'}} : null;
    });
    await tester.pumpWidget(BoxApp(controller: BoxController(channel: channel, events: events.stream)));
    await tester.pumpAndSettle();
    events.add({'type': 'groups', 'value': [for (final tag in ['Group A', 'Group B'])
      {'tag': tag, 'selected': 'Node $tag', 'selectable': true, 'items': [{'tag': 'Node $tag', 'type': 'direct'}]},
    ]});
    await tester.pumpAndSettle();
    await tester.tap(find.text('Profiles').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Group B'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Test latency'));
    await tester.pumpAndSettle();
    expect((calls.lastWhere((call) => call.method == 'groups.test').arguments as Map)['tag'], 'Group B');
    await tester.drag(find.byType(TabBarView), const Offset(280, 0));
    await tester.pumpAndSettle();
    expect(find.byType(ProxiesPage).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });

  testWidgets('selected proxies are located outside the lazy grid and the active group survives group updates', (tester) async {
    reportFlutterErrors();
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final events = StreamController<dynamic>.broadcast();
    const channel = MethodChannel('test.proxy-locate');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async => call.method == 'ready' ? {
      'version': 'test', 'coreVersion': 'test', 'dashboard': {'status': 'Started'}, 'preferences': {'locale': 'en'},
    } : null);
    await tester.pumpWidget(BoxApp(controller: BoxController(channel: channel, events: events.stream)));
    await tester.pumpAndSettle();
    Json group(String tag, int count, int selected) => {'tag': tag, 'selected': '$tag node $selected', 'selectable': true,
      'items': [for (var index = 0; index < count; index++) {'tag': '$tag node $index', 'type': 'direct'}]};
    final groups = [group('Group A', 1, 0), group('Group B', 200, 150)];
    events.add({'type': 'groups', 'value': groups});
    await tester.pumpAndSettle();
    await tester.tap(find.text('Profiles').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Group B'));
    await tester.pumpAndSettle();
    expect(find.text('Group B node 150'), findsNothing);
    if (find.byTooltip('Scroll to selected').evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip('Scroll to selected'));
    } else {
      await tester.tap(find.byTooltip('More').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scroll to selected').last);
    }
    await tester.pumpAndSettle();
    expect(find.text('Group B node 150').hitTestable(), findsOneWidget);
    final selectedCard = find.byWidgetPredicate((widget) => widget is ProxyNodeCard && widget.node['tag'] == 'Group B node 150');
    final beforeLatency = tester.widget<ProxyNodeCard>(selectedCard);
    events.add({'type': 'groups', 'value': [
      {...groups.first, 'items': [{'tag': 'Group A node 0', 'type': 'direct', 'delay': 25, 'testedAt': 1}]},
      groups.last,
    ]});
    await tester.pumpAndSettle();
    expect(tester.widget<ProxyNodeCard>(selectedCard), same(beforeLatency),
      reason: 'A delay update in another group must not rebuild this grid.');
    events.add({'type': 'groups', 'value': [group('New group', 1, 0), ...groups]});
    await tester.pumpAndSettle();
    expect(tester.widget<TabBarView>(find.byType(TabBarView)).controller.index, 2);
    expect(find.text('Group B node 150').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });

  testWidgets('group test keeps toolbar spinner active without hiding streaming card results', (tester) async {
    reportFlutterErrors();
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final events = StreamController<dynamic>.broadcast();
    final pendingTest = Completer<void>();
    const channel = MethodChannel('test.group-streaming');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') return {
        'version': 'test', 'coreVersion': 'test', 'dashboard': {'status': 'Started'}, 'preferences': {'locale': 'en'},
      };
      if (call.method == 'groups.test') {
        await pendingTest.future;
      }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(BoxApp(controller: BoxController(channel: channel, events: events.stream)));
    await tester.pumpAndSettle();
    final groupA = {'tag': 'Group A', 'selected': 'Node A', 'selectable': true, 'items': [{'tag': 'Node A', 'type': 'direct'}]};
    final groupB = {'tag': 'Group B', 'selected': 'Fast', 'selectable': true, 'items': [
      {'tag': 'Fast', 'type': 'direct', 'delay': 0, 'testedAt': 0},
      {'tag': 'TimedOut', 'type': 'direct', 'delay': 0, 'testedAt': 0},
    ]};
    events.add({'type': 'groups', 'value': [groupA, groupB]});
    await tester.pumpAndSettle();
    await tester.tap(find.text('Profiles').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Group B'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Test latency'));
    await tester.pump();
    final testButton = find.descendant(
      of: find.byType(AppBarActionButton),
      matching: find.byType(ActivityIndicator),
    );
    expect(testButton, findsOneWidget);
    events.add({'type': 'groups', 'value': [groupA, {
      ...groupB,
      'items': [
        {'tag': 'Fast', 'type': 'direct', 'delay': 35, 'testedAt': 1},
        {'tag': 'TimedOut', 'type': 'direct', 'delay': 0, 'testedAt': 1},
      ],
    }]});
    await tester.pump();
    await tester.pump();
    expect(find.text('35 ms'), findsOneWidget);
    expect(find.text('Unreachable'), findsOneWidget);
    expect(testButton, findsOneWidget);
    pendingTest.complete();
    await tester.pumpAndSettle();
    expect(testButton, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });
}
