import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:b_box_ui/components/info_panels_glyph.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/configuration.dart';
import 'package:b_box_ui/pages/modules.dart';
import 'package:b_box_ui/pages/module_panels.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/errors.dart';

const _rulesSource = r'{"format":"b-box-module","version":1,"name":"One","route":{"rules":[{"domain":["example.test"],"action":"reject"}]}}';
const _scriptsSource = r'{"format":"b-box-module","version":1,"name":"One","scripts":{"generic":[{"name":"helper","source":"$done();"}]}}';
const _invalidSource = r'{"format":"b-box-module","version":1,"http_rewrite":{"enabled":true}}';
const _integrationSource = r'{"format":"b-box-module","version":1,"scripts":{"generic":[{"name":"helper","source":"$done();"}]},"route":{"rules":[{"domain":["example.test"],"outbound":"missing"}]}}';
const _attachmentSource = r'{"format":"b-box-module","version":1,"scripts":{"generic":[{"name":"helper","script_path":"local.js"}]}}';
const _unsupportedSource = '[Rule]\nDOMAIN,example.test,REJECT';
const _routeText = '{"domain":["example.test"],"action":"reject"}';
const _attachmentHelp = 'Reference local attachments with script_path or a resource using data_type: file and its file name in data.';
const _fullSource = r'''{
  "format": "b-box-module",
  "version": 1,
  "name": "All capabilities",
  "dns": {
    "servers": [{"type": "local", "tag": "module-dns"}],
    "rules": [{"domain": ["example.test"], "server": "module-dns"}]
  },
  "route": {
    "rule_set": [{"type": "inline", "tag": "module-rules", "rules": [{"domain": ["example.test"]}]}],
    "rules": [{"domain": ["example.test"], "action": "reject"}]
  },
  "mitm": {"hosts": ["example.test"]},
  "http_rewrite": {
    "url_rewrite": [{"pattern": "^https://example.test/old", "action": "header", "replacement": "https://example.test/new"}],
    "header_rewrite": [{"pattern": ".", "phase": "request", "operation": "add", "header": "X-B-box", "value": "1"}],
    "body_rewrite": [{"pattern": ".", "phase": "response", "regex": "old", "replacement": "new"}],
    "map_local": [{"pattern": "^https://example.test/mock", "status": 200, "resource": "mock"}],
    "map_remote": [{"pattern": "^https://example.test/remote", "replacement": "https://example.net/remote"}],
    "resources": {"mock": {"data_type": "text", "data": "{}"}}
  },
  "scripts": {
    "http": [{"name": "HTTP task", "pattern": ".", "phase": "response", "source": "$done();"}],
    "stream": [{"name": "Stream task", "type": "websocket", "source": "$done();"}],
    "cron": [{"name": "Cron task", "disabled": true, "cron": "0 2 * * *", "source": "$done();"}],
    "event": [{"name": "Event task", "event": "network-changed", "source": "$done();"}],
    "generic": [{"name": "Generic task", "resource": "task"}],
    "resources": {"task": {"data_type": "text", "data": "$done({title: 'B-box', content: 'Ready'});"}}
  },
  "panels": [{"name": "status", "title": "B-box", "content": "Ready", "style": "info", "script": "Generic task"}]
}''';
const _fullInfo = <String, dynamic>{
  'supported':true, 'name':'All capabilities', 'hasScripts':true,
  'lines':{
    'dns servers':[{'text':'module-dns'}], 'dns rules':[{'text':'DNS rule'}], 'rule sets':[{'text':'module-rules'}],
    'rule':[{'text':_routeText}], 'mitm':[{'text':'example.test'}],
    'url rewrite':[{'text':'URL rule'}], 'header rewrite':[{'text':'Header rule'}], 'body rewrite':[{'text':'Body rule'}],
    'map local':[{'text':'Local rule'}], 'map remote':[{'text':'Remote rule'}],
    'script':[
      {'text':'HTTP task', 'kind':'http', 'index':0}, {'text':'Stream task', 'kind':'stream', 'index':0},
      {'text':'Cron task', 'kind':'cron', 'index':2, 'disabled':true}, {'text':'Event task', 'kind':'event', 'index':1},
      {'text':'Generic task', 'kind':'generic', 'index':3},
    ],
    'panel':[{'text':'status'}],
  },
};

class _ModuleListReference extends StatelessWidget {
  const _ModuleListReference();
  Widget row(BuildContext context, int index) => SortableItem(key: ValueKey(index), index: index,
    child: ContextMenuRegion(menuItems: const [], child: ItemPositionProvider(position: ItemPosition.get(index, 2), child: DecorationListItem(
      contentPadding: const EdgeInsets.only(left: 16), title: Text(index == 0 ? 'First' : 'Second', maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(index == 0 ? 'Local' : 'Remote', style: context.listCaptionStyle),
      trailing: Padding(padding: const EdgeInsetsDirectional.only(end: 8), child: Switch(value: index == 1, onChanged: (_) {})),
      onPressed: () => BaseNavigator.push(context, const _ModuleDetailReference()),
    ))));
  @override Widget build(BuildContext context) => Scaffold(title: 'Modules', canSort: true,
    actions: [PopupAnchor(targetBuilder: (open) => IconButton(tooltip: 'Add', onPressed: open, icon: const GlyphIcon(AppGlyphs.addCircle)),
      popupBuilder: (_) => PopupMenu(items: const []))],
    body: NullStatusSwitcher(isEmpty: false, nullStatus: const NullStatus(illustration: NullStatusIllustration.scripts, label: 'No module yet'),
      child: PrismReorderableListView(padding: const EdgeInsets.all(16).copyWith(top: context.contentTopPadding, bottom: 16 + context.bottomInset),
        itemCount: 2, itemBuilder: (_, index) => row(context, index), proxyDecorator: (_, index, animation) => commonProxyDecorator(row(context, index), index, animation),
        onReorderItem: (_, _) {})));
}

class _ModuleDetailReference extends StatelessWidget {
  const _ModuleDetailReference();
  @override Widget build(BuildContext context) => Scaffold(title: 'First', body: NullStatusSwitcher(child: ListView(
    padding: const EdgeInsets.symmetric(horizontal: 16).copyWith(top: context.sectionsTopPadding, bottom: 16 + context.bottomInset), children: [
      generateSection(items: [ListItem.toggle(title: const Text('Enabled'), value: false, onChanged: (_) {}),
        const ListItem(title: SelectableText('Test module'), minVerticalPadding: 12)]),
      generateSection(items: [const ListItem(title: Text('Source'), subtitle: Text('Local')),
        ListItem(title: const Text('Last updated'), trailing: Text('', style: context.listCaptionStyle)), ListItem(title: const Text('Edit'), onTap: () {})]),
      generateSection(title: 'Attachments', items: [ListItem(title: const Text('Add local file'), onTap: () {})],
        footer: _attachmentHelp),
      generateSection(title: 'Configuration entries', items: [ListItem.open(title: const Text('Routing rules'), subtitle: const Text('1 item'), widget: const _ModuleLinesReference())]),
    ])));
}

class _ModuleLinesReference extends StatelessWidget {
  const _ModuleLinesReference();
  @override Widget build(BuildContext context) => Scaffold(title: 'Routing rules', body: PrismListView(
    padding: const EdgeInsets.symmetric(horizontal: 16).copyWith(top: context.contentTopPadding, bottom: 16 + context.bottomInset), itemCount: 1,
    itemBuilder: (_, index) => ItemPositionProvider(position: ItemPosition.get(index, 1), child: const ContextMenuRegion(child: DecorationListItem(title: Text(_routeText))))));
}

Future<Uint8List> _capture(WidgetTester tester, GlobalKey frame, String name) async => (await tester.runAsync(() async {
  final image = await (frame.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
  try {
    final file = File('build/screenshots/modules/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes((await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
    return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
  } finally { image.dispose(); }
}))!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final root = Platform.environment['FLUTTER_ROOT']!;
    final bytes = await File('$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf').readAsBytes();
    await (FontLoader('Roboto')..addFont(Future.value(ByteData.sublistView(bytes)))).load();
  });
  test('module URLs accept HTTP(S), deduplicate sources and reject Surge installation links and embedded credentials', () {
    const link = 'https://example.test/module.bbmd?version=2';
    expect(moduleUrls('$link $link http://example.test/other.bbmd'), [link, 'http://example.test/other.bbmd']);
    expect(() => moduleUrls('https://user:pass@example.test/module.bbmd'), throwsFormatException);
    expect(() => moduleUrls('surge:///install-module?url=${Uri.encodeComponent(link)}'), throwsFormatException);
    expect(() => moduleUrls('surge://install-module?url=${Uri.encodeComponent(link)}'), throwsFormatException);
    expect(() => moduleUrls('file:///module.bbmd'), throwsFormatException);
    expect(() => moduleUrls(''), throwsFormatException);
  });
  test('Modules follows Scripts on the profile Edit page', () {
    expect(ProfileConfigSection.values.skipWhile((section) => section != ProfileConfigSection.scripts).take(2),
      [ProfileConfigSection.scripts, ProfileConfigSection.modules]);
  });

  testWidgets('script sources stay off until switched on; batch imports and stale or failed updates never partially write', (tester) async {
    const channel = MethodChannel('test.module-updates');
    const old = _rulesSource, updated = _scriptsSource;
    var revision = 'r1', writes = 0;
    var rejectWrite = false, rejectCheck = false;
    final checks = <Json>[];
    var content = jsonEncode({'experimental':{'modules':[{'id':'m','url':'https://example.test/source.bbmd','enabled':true,'name':'One','content':old}]}});
    Json wire() => {'formatted':content,'revision':revision};
    var fetch = Future<String>.value(updated);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'ready': return {'version':'test', 'coreVersion':'test', 'preferences':{'locale':'en'}, 'dashboard':{'status':'Stopped'}};
        case 'profiles.config': return wire();
        case 'profiles.moduleFetch':
          if (json(call.arguments)['url'] == 'https://example.test/bad.bbmd') throw PlatformException(code:'http',message:'HTTP 404');
          if (json(call.arguments)['url'] == 'https://example.test/rules.bbmd') return old;
          return await fetch;
        case 'profiles.moduleDescribe':
          final item = json(jsonDecode(json(call.arguments)['module'] as String));
          final body = item['content'] as String;
          return jsonEncode(switch (body) {
            updated => {'supported':true, 'name':'One', 'hasScripts':true, 'lines':{'script':[{'text':'helper', 'kind':'generic', 'index':0}]}},
            old => {'supported':true, 'name':'One', 'hasScripts':false, 'lines':{'rule':[{'text':_routeText}]}},
            _unsupportedSource => {'supported':false, 'error':'Only B-box JSON modules are supported', 'hasScripts':false, 'lines':{}},
            _attachmentSource => {'supported':true, 'error':'Missing module attachment: local.js', 'hasScripts':true, 'lines':{}},
            _integrationSource => {'supported':true, 'hasScripts':true, 'lines':{'script':[{'text':'helper'}], 'rule':[{'text':'missing outbound'}]}},
            _ => {'supported':true, 'error':'Unknown module field: http_rewrite.enabled', 'hasScripts':false, 'lines':{}},
          });
        case 'profiles.moduleCheck':
          final args = json(call.arguments); checks.add(args);
          expectSync(args['revision'], revision);
          if (rejectCheck) throw PlatformException(code:'config',message:'Outbound missing does not exist');
          return true;
        case 'profiles.write':
          final args = json(call.arguments);
          if (args['revision'] != revision) throw PlatformException(code:'conflict',message:'Stale module revision');
          if (rejectWrite) throw PlatformException(code:'apply',message:'Configuration was not applied');
          content = args['content'] as String; revision = 'write-${++writes}'; return wire();
      }
      return null;
    });
    final box = BoxController(channel:channel,events:const Stream.empty()), store = ProfileConfigStore(box, {'id':7});
    await store.load(); await tester.pumpWidget(BoxApp(controller:box)); await tester.pumpAndSettle();
    final actions = ModuleActions(store), context = tester.element(find.byType(HomePage));
    final errors = <String>[];
    final capture = box.messages.stream.listen(errors.add);
    addTearDown(() async { await tester.pumpWidget(const SizedBox()); await capture.cancel(); actions.dispose(); store.dispose(); messenger.setMockMethodCallHandler(channel, null); });
    final updating = actions.update(context, actions.find('m')!, revision);
    await tester.pumpAndSettle(); expect(find.byType(AlertDialog), findsNothing); await updating;
    expect(writes,1,reason: errors.join('\n')); expect(actions.find('m')?['enabled'],false); expect(actions.find('m')?['content'],updated);
    expect(checks.first['checkIds'], ['m']);
    expect(rows(jsonDecode(checks.first['modules'] as String)).single['enabled'], false,
      reason:'The integration check must include a script source even though its saved switch stays off.');
    for (final enabled in [true, false, true]) {
      expect(await actions.toggle(context, actions.find('m')!, enabled, revision), isTrue);
      expect(actions.find('m')?['enabled'], enabled);
    }
    await actions.update(context, actions.find('m')!, revision);
    expect(writes, 5); expect(actions.find('m')?['enabled'], true);
    final pending = Completer<String>(); fetch = pending.future;
    final stale = actions.update(context, actions.find('m')!, revision); await tester.pump(); revision = 'external'; await store.load();
    pending.complete(old); await tester.pumpAndSettle(); await stale; expect(writes,5); expect(actions.find('m')?['content'],updated);
    final failed = Completer<String>(); fetch = failed.future;
    final failure = actions.update(context, actions.find('m')!, revision); await tester.pump(); failed.completeError(PlatformException(code:'http',message:'HTTP 404'));
    await tester.pumpAndSettle(); await failure; expect(writes,5); expect(actions.find('m')?['content'],updated);
    const rules = 'https://example.test/rules.bbmd', scripts = 'https://example.test/scripts.bbmd';
    fetch = Future.value(_invalidSource);
    await actions.update(context, actions.find('m')!, revision);
    expect(writes, 5); expect(actions.find('m')?['content'], updated);
    await expectLater(actions.importUrls(context, '$rules https://example.test/unusable.bbmd', revision), throwsFormatException);
    expect(writes, 5); expect(actions.modules, hasLength(1));
    fetch = Future.value(updated);
    await expectLater(actions.importUrls(context, '$rules https://example.test/bad.bbmd', revision), throwsA(isA<PlatformException>()));
    expect(writes, 5); expect(actions.modules, hasLength(1));
    await actions.importUrls(context, 'https://example.test/source.bbmd $rules $scripts $rules', revision);
    expect(writes, 6); expect(actions.modules.map((item) => item['enabled']), [true, true, false]);
    expect(actions.modules.map((item) => item['url']), ['https://example.test/source.bbmd', rules, scripts]);
    rejectWrite = true;
    expect(await actions.toggle(context, actions.find('m')!, false, revision), false);
    expect(writes, 6); expect(actions.find('m')?['enabled'], true);
    rejectWrite = false;
    expect(await actions.toggle(context, actions.find('m')!, false, revision), true); expect(writes, 7);
    await expectLater(actions.save(context, {'content':_attachmentSource}, revision), throwsFormatException);
    await expectLater(actions.save(context, {'content':_unsupportedSource}, revision), throwsFormatException);
    expect(writes, 7); expect(actions.modules, hasLength(3));
    rejectCheck = true; fetch = Future.value(_integrationSource);
    await actions.update(context, actions.find('m')!, revision);
    expect(writes, 7); expect(actions.find('m')?['content'], updated); expect(actions.find('m')?['enabled'], false);
    expect(checks.last['checkIds'], ['m']);
    expect(rows(jsonDecode(checks.last['modules'] as String)).first['content'], _integrationSource);
  });

  testWidgets('panels show static then last success, on-entry intervals and manual failures stay separate', (tester) async {
    const channel = MethodChannel('test.module-panels');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger, calls = <Json>[];
    final cached = <String, Json>{};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = json(call.arguments);
      switch (call.method) {
        case 'ready': return {'version':'test','coreVersion':'test','preferences':{'locale':'en'},'profiles':[{'id':7,'name':'Local'}],
          'dashboard':{'status':'Started','selectedProfileId':7,'processingGeneration':1}};
        case 'profiles.config': return {'revision':'r1','formatted':'{"experimental":{"scripts":{"enabled":true}}}'};
        case 'profiles.modulePanels': return jsonEncode([for (final (index, name) in ['Manual','Interval','Disabled'].indexed)
          {'moduleId':'m', 'name':name, 'index':index, 'title':'Static $name', if (index == 1) 'updateInterval':3600,
            if (index == 2) ...{'disabled':true, 'updateInterval':1},
            if (cached.containsKey(name)) 'cached':cached[name]}]);
        case 'scripts.run':
          calls.add(args);
          final name = args['panelName'] as String;
          if (cached.containsKey(name)) return {'error':'Fixture unavailable'};
          cached[name] = {'title':'Updated $name','content':'One\nTwo','updatedAt':DateTime.now().millisecondsSinceEpoch};
          return {'panel':jsonEncode(cached[name])};
      }
      return null;
    });
    final events = StreamController<dynamic>.broadcast();
    final box = BoxController(channel:channel, events:events.stream);
    await tester.pumpWidget(BoxApp(controller:box)); await tester.pumpAndSettle();
    addTearDown(() async { await tester.pumpWidget(const SizedBox()); await events.close(); messenger.setMockMethodCallHandler(channel,null); });
    final panelButton = find.byWidgetPredicate((widget) => widget is IconButton && widget.tooltip == 'Information panels');
    expect(panelButton.hitTestable(), findsOneWidget);
    expect(find.byTooltip('Edit dashboard'), findsNothing);
    expect(find.text('Information panels'), findsNothing);
    expect(find.descendant(of: panelButton, matching: find.byType(Text)), findsNothing);
    expect(find.descendant(of: panelButton, matching: find.byWidgetPredicate((widget) =>
      widget is GlyphIcon && widget.glyph == infoPanelsGlyph)), findsOneWidget);
    events.add({'type':'dashboard', 'value':{'status':'Started', 'selectedProfileId':7, 'remote':'Remote box', 'processingGeneration':1}});
    await tester.pumpAndSettle();
    expect(panelButton, findsNothing);
    events.add({'type':'dashboard', 'value':{'status':'Started', 'selectedProfileId':7, 'processingGeneration':1}});
    events.add({'type':'profiles', 'value':[]});
    await tester.pumpAndSettle();
    expect(panelButton, findsNothing);
    events.add({'type':'profiles', 'value':[{'id':7, 'name':'Local'}]});
    await tester.pumpAndSettle();
    expect(panelButton.hitTestable(), findsOneWidget);
    Future<void> open() async { await tester.tap(panelButton.hitTestable()); await tester.pumpAndSettle(); }
    await open();
    expect(find.byType(ModulePanelsPage), findsOneWidget);
    expect(calls.map((entry) => (entry['panelName'], entry['automatic'])), [('Interval', true)]);
    expect(find.text('Static Manual'), findsOneWidget); expect(find.text('Updated Interval'), findsOneWidget);
    expect(find.text('Static Disabled'), findsOneWidget); expect(find.text('This task is disabled.'), findsOneWidget);
    expect(find.byTooltip('Refresh'), findsNWidgets(2));
    final refresh = find.byTooltip('Refresh').hitTestable().first;
    await tester.tap(refresh); await tester.pumpAndSettle();
    expect(calls.last['moduleId'],'m'); expect(calls.last['index'],0); expect(calls.last['revision'],'r1'); expect(calls.last['automatic'],false);
    await tester.tap(refresh); await tester.pumpAndSettle();
    expect(find.text('Fixture unavailable'),findsOneWidget); expect(find.text('Updated Manual'),findsOneWidget);
    Navigator.of(tester.element(find.text('Updated Manual'))).pop(); await tester.pumpAndSettle();
    await open(); expect(calls,hasLength(3)); expect(find.text('Updated Manual'),findsOneWidget);
    expect(find.text('Fixture unavailable'),findsNothing);
    Navigator.of(tester.element(find.text('Updated Manual'))).pop(); await tester.pumpAndSettle();
    final sidebar = find.byType(NavigationSidebar);
    await tester.tap(sidebar.evaluate().isEmpty ? find.text('Profiles').last
      : find.descendant(of: sidebar, matching: find.byKey(const ValueKey('Profiles'))));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More').last); await tester.pumpAndSettle();
    expect(find.text('Node sort'), findsOneWidget);
    expect(find.text('Information panels'), findsNothing);
  });

  testWidgets('native module entries preserve JSON resources and expose all capabilities with core script indexes', (tester) async {
    const channel = MethodChannel('test.module-native');
    var revision = 'initial', writes = 0;
    var content = jsonEncode({'route':{'final':'direct'}, 'experimental':{'scripts':{'enabled':true}}});
    final runs = <Json>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Json wire() => {'formatted':content, 'revision':revision};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = json(call.arguments);
      switch (call.method) {
        case 'ready': return {'version':'test', 'coreVersion':'test', 'preferences':{'locale':'en'},
          'profiles':[{'id':7, 'name':'Local'}], 'dashboard':{'status':'Started', 'selectedProfileId':7, 'processingGeneration':1}};
        case 'profiles.config': return wire();
        case 'profiles.moduleDescribe':
          expectSync(json(jsonDecode(args['module'] as String))['content'], _fullSource);
          return jsonEncode(_fullInfo);
        case 'profiles.moduleDetails': return jsonEncode(_fullInfo);
        case 'profiles.moduleCheck':
          expectSync(args['revision'], revision);
          expectSync(args['checkIds'], [rows(jsonDecode(args['modules'] as String)).single['id']]);
          expectSync(rows(jsonDecode(args['modules'] as String)).single['enabled'], false);
          return true;
        case 'profiles.write':
          expectSync(args['revision'], revision);
          content = args['content'] as String; revision = 'write-${++writes}'; return wire();
        case 'scripts.run': runs.add(args); return {'result':'"Ready"', 'logs':[]};
      }
      return null;
    });
    final box = BoxController(channel:channel, events:const Stream.empty()), store = ProfileConfigStore(box, {'id':7});
    await store.load(); await tester.pumpWidget(BoxApp(controller:box)); await tester.pumpAndSettle();
    final actions = ModuleActions(store);
    addTearDown(() async { await tester.pumpWidget(const SizedBox()); actions.dispose(); store.dispose(); messenger.setMockMethodCallHandler(channel,null); });
    await actions.save(tester.element(find.byType(HomePage)), {'content':_fullSource}, revision);
    expect(actions.modules.single['enabled'], false); expect(actions.modules.single['content'], _fullSource);
    final payload = json(jsonDecode(actions.modules.single['content'] as String));
    expect(json(payload['http_rewrite'])['resources'], {'mock':{'data_type':'text', 'data':'{}'}});
    expect(json(payload['scripts'])['resources'], {'task':{'data_type':'text', 'data':r"$done({title: 'B-box', content: 'Ready'});"}});
    expect(store.value(['route']), {'final':'direct'});
    expect(await actions.toggle(tester.element(find.byType(HomePage)), actions.modules.single, true, revision), true);
    expect(writes, 2);
    await tester.pump(const Duration(seconds: 5)); await tester.pumpAndSettle();
    openPage(tester.element(find.byType(HomePage)), BBoxModulesPage(store:store)); await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('All capabilities'));
    await tester.tap(find.text('All capabilities').hitTestable()); await tester.pumpAndSettle();
    final scroll = find.byType(Scrollable).last;
    for (final title in ['DNS servers', 'DNS rules', 'Rule sets', 'Routing rules', 'Hostname', 'URL rewrite',
        'Header rewrite', 'Body rewrite', 'Map local', 'Map Remote', 'Script', 'Panel declarations']) {
      await tester.scrollUntilVisible(find.text(title).last, 140, scrollable:scroll);
      expect(find.text(title), findsOneWidget);
    }
    // The detail toolbar overlays the viewport's leading edge.
    await Scrollable.ensureVisible(tester.element(find.text('Script')), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Script').hitTestable()); await tester.pumpAndSettle();
    for (final title in ['HTTP task', 'Stream task', 'Cron task']) {
      await Scrollable.ensureVisible(tester.element(find.text(title)), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.longPress(find.text(title).hitTestable()); await tester.pumpAndSettle();
      expect(find.text('Run now'), findsNothing);
    }
    await Scrollable.ensureVisible(tester.element(find.text('Generic task')), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Generic task').hitTestable()); await tester.pumpAndSettle();
    await tester.tap(find.text('Run now').hitTestable()); await tester.pumpAndSettle();
    expect(runs.single['type'], 'generic'); expect(runs.single['index'], 3); expect(runs.single['revision'], revision);
    expect(find.byType(ScriptOutputDialog), findsOneWidget); expect(find.text('Ready'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('module details run generic index zero and never infer a missing core index', (tester) async {
    const channel = MethodChannel('test.module-index-zero');
    const info = {'supported':true, 'hasScripts':true, 'lines':{'script':[
      {'text':'Zero task', 'kind':'generic', 'index':0}, {'text':'Missing index', 'kind':'generic'},
    ]}};
    final runs = <Json>[], messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'ready': return {'version':'test', 'coreVersion':'test', 'preferences':{'locale':'en'},
          'profiles':[{'id':7, 'name':'Local'}], 'dashboard':{'status':'Started', 'selectedProfileId':7, 'processingGeneration':1}};
        case 'profiles.config': return {'revision':'zero', 'formatted':jsonEncode({'experimental':{
          'scripts':{'enabled':true}, 'modules':[{'id':'m', 'name':'Zero index', 'content':_scriptsSource, 'enabled':true}],
        }})};
        case 'profiles.moduleDescribe': case 'profiles.moduleDetails': return jsonEncode(info);
        case 'scripts.run': runs.add(json(call.arguments)); return {'result':'"Zero"', 'logs':[]};
      }
      return null;
    });
    final box = BoxController(channel:channel, events:const Stream.empty()), store = ProfileConfigStore(box, {'id':7});
    addTearDown(() async { await tester.pumpWidget(const SizedBox()); store.dispose(); messenger.setMockMethodCallHandler(channel, null); });
    await store.load(); await tester.pumpWidget(BoxApp(controller:box)); await tester.pumpAndSettle();
    openPage(tester.element(find.byType(HomePage)), BBoxModulesPage(store:store)); await tester.pumpAndSettle();
    await tester.tap(find.text('Zero index').hitTestable()); await tester.pumpAndSettle();
    await Scrollable.ensureVisible(tester.element(find.text('Script')), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Script').hitTestable()); await tester.pumpAndSettle();
    await tester.longPress(find.text('Missing index').hitTestable()); await tester.pumpAndSettle();
    expect(find.text('Run now'), findsNothing);
    await tester.longPress(find.text('Zero task').hitTestable()); await tester.pumpAndSettle();
    await tester.tap(find.text('Run now').hitTestable()); await tester.pumpAndSettle();
    expect(runs.single['type'], 'generic'); expect(runs.single['index'], 0); expect(runs.single['revision'], 'zero');
    expect(find.byType(ScriptOutputDialog), findsOneWidget); expect(find.text('Zero'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('first .bbmd file import stages attachments and validates once before saving scripts off', (tester) async {
    const channel = MethodChannel('test.module-draft-attachments');
    final encoded = base64Encode(utf8.encode(r'$done();'));
    var mode = 'cancel', revision = 'initial', writes = 0, checks = 0;
    var content = '{}';
    final failures = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Json wire() => {'formatted':content, 'revision':revision};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = json(call.arguments);
      switch (call.method) {
        case 'ready': return {'version':'test', 'coreVersion':'test', 'preferences':{'locale':'en'}, 'dashboard':{'status':'Stopped'}};
        case 'profiles.config': return wire();
        case 'profiles.moduleFile':
          if (args['attachment'] != true) return {'name':'tools.bbmd', 'content':_attachmentSource};
          if (mode == 'cancel') return null;
          if (mode == 'failure') throw PlatformException(code:'document', message:'Attachment read failed');
          return {'name':'local.js', 'base64':encoded};
        case 'profiles.moduleDescribe':
          final candidate = json(jsonDecode(args['module'] as String));
          expectSync(candidate['content'], _attachmentSource);
          if (json(candidate['attachments']).isEmpty) {
            return jsonEncode({'supported':true, 'hasScripts':true, 'error':'Missing module attachment: local.js', 'lines':{}});
          }
          expectSync(candidate['attachments'], {'local.js':encoded});
          return jsonEncode({'supported':true, 'name':'', 'hasScripts':true,
            'lines':{'script':[{'text':'helper', 'kind':'generic', 'index':0}]}});
        case 'profiles.moduleCheck':
          final candidate = rows(jsonDecode(args['modules'] as String)).single;
          expectSync(args['revision'], revision); expectSync(args['checkIds'], [candidate['id']]);
          expectSync(candidate['enabled'], false); expectSync(candidate['attachments'], {'local.js':encoded}); checks++;
          return true;
        case 'profiles.write':
          expectSync(args['revision'], revision);
          content = args['content'] as String; revision = 'write-${++writes}'; return wire();
      }
      return null;
    });
    final box = BoxController(channel:channel, events:const Stream.empty()), store = ProfileConfigStore(box, {'id':7});
    final subscription = box.messages.stream.listen(failures.add);
    await store.load(); await tester.pumpWidget(BoxApp(controller:box)); await tester.pumpAndSettle();
    addTearDown(() async { await tester.pumpWidget(const SizedBox()); await subscription.cancel(); store.dispose(); messenger.setMockMethodCallHandler(channel,null); });
    openPage(tester.element(find.byType(HomePage)), BBoxModulesPage(store:store)); await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add').hitTestable()); await tester.pumpAndSettle();
    await tester.tap(find.text('Import from file').hitTestable()); await tester.pumpAndSettle();
    String draft() => tester.widget<EditableText>(find.byType(EditableText)).controller.text;
    expect(draft(), _attachmentSource); expect(writes, 0);
    await tester.tap(find.byTooltip('Save').hitTestable()); await tester.pumpAndSettle();
    expect(writes, 0); expect(checks, 0); expect(draft(), _attachmentSource);
    expect(failures.any((message) => message.contains('Missing module attachment')), true);
    Future<void> addAttachment() async {
      final button = find.byKey(const ValueKey('module-draft-add-attachment'));
      await tester.ensureVisible(button); await tester.tap(button); await tester.pumpAndSettle();
    }
    await addAttachment(); expect(writes, 0); expect(draft(), _attachmentSource); expect(find.text('local.js'), findsNothing);
    mode = 'failure'; await addAttachment();
    expect(writes, 0); expect(draft(), _attachmentSource); expect(find.text('local.js'), findsNothing);
    expect(failures.any((message) => message.contains('Attachment read failed')), true);
    mode = 'success'; await addAttachment();
    expect(writes, 0); expect(draft(), _attachmentSource); expect(find.text('local.js'), findsOneWidget);
    await tester.tap(find.byTooltip('Save').hitTestable()); await tester.pumpAndSettle();
    final installed = store.entries(['experimental','modules']).single;
    expect(writes, 1); expect(checks, 1); expect(installed['enabled'], false);
    expect(installed['name'], 'tools.bbmd'); expect(installed['content'], _attachmentSource);
    expect(installed['attachments'], {'local.js':encoded}); expect(tester.takeException(), isNull);
  });

  testWidgets('remote module sources support URL edits, copying and retries; file modules can be sorted and deleted', (tester) async {
    reportFlutterErrors();
    const channel = MethodChannel('test.module-source');
    const original = 'https://example.test/original.bbmd?version=1', replacement = 'https://example.test/new.bbmd?version=2';
    const source = r'{"format":"b-box-module","version":1,"name":"Remote tools","scripts":{"generic":[{"name":"helper","source":"$done();"}]}}';
    const fileSource = r'{"format":"b-box-module","version":1,"name":"file.bbmd","route":{"rules":[{"domain":["local.test"],"action":"reject"}]}}';
    var content = jsonEncode({'experimental': {'modules': [
      {'id':'remote', 'url':original, 'name':'Remote tools', 'content':source, 'enabled':true},
      {'id':'local', 'name':'Local rules', 'content':_rulesSource},
    ]}}), revision = 'initial';
    var writes = 0, reads = 0;
    final fetched = <String>[], copied = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Json wire() => {'formatted':content, 'revision':revision};
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add(json(call.arguments)['text'] as String);
      return null;
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = json(call.arguments);
      switch (call.method) {
        case 'ready': return {'version':'test','coreVersion':'test','dashboard':{'status':'Stopped'}};
        case 'profiles.config': return wire();
        case 'profiles.moduleFetch':
          fetched.add(args['url'] as String);
          if (fetched.last != replacement) throw PlatformException(code:'http', message:'HTTP 404');
          return source;
        case 'profiles.moduleFile': return {'name':'file.bbmd', 'content':fileSource};
        case 'profiles.moduleDescribe':
          final script = json(jsonDecode(args['module'] as String))['content'] == source;
          return jsonEncode({'supported':true, 'name':script ? 'Remote tools' : 'file.bbmd', 'hasScripts':script,
            'lines':script ? {'script':[{'text':'helper', 'kind':'generic', 'index':0}]} : {'rule':[{'text':_routeText}]}});
        case 'profiles.moduleDetails':
          if (++reads == 1) throw PlatformException(code:'read', message:'Unavailable');
          return jsonEncode({'supported':true, 'hasScripts':true, 'lines':{'script':[{'text':'helper', 'kind':'generic', 'index':0}]}});
        case 'profiles.moduleCheck': expectSync(args['revision'], revision); return true;
        case 'profiles.write':
          expectSync(args['revision'], revision);
          content = args['content'] as String; revision = 'write-${++writes}'; return wire();
      }
      return null;
    });
    final box = BoxController(channel:channel,events:const Stream.empty()), store = ProfileConfigStore(box, {'id':7});
    Json remote() => store.entries(['experimental','modules']).first;
    tester.view.physicalSize = const Size(390, 844); tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize); addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox()); store.dispose();
      messenger.setMockMethodCallHandler(channel, null); messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await store.load(); await tester.pumpWidget(BoxApp(controller:box)); await tester.pumpAndSettle();
    openPage(tester.element(find.byType(HomePage)), BBoxModulesPage(store:store)); await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason:'Opening the phone module list');
    Future<void> menu(String name) async { await tester.longPress(find.text(name).hitTestable()); await tester.pumpAndSettle(); }
    Future<void> tap(String label) async { await tester.tap(find.text(label).hitTestable().last); await tester.pumpAndSettle(); }
    Future<void> editUrl(String value) async {
      await menu('Remote tools');
      expect(find.text('Copy URL'), findsNothing);
      expect(find.text('Update').hitTestable(), findsOneWidget); expect(find.text('Delete').hitTestable(), findsOneWidget);
      await tap('Edit URL');
      final input = find.descendant(of: find.byType(InputDialog), matching: find.byType(EditableText));
      expect(tester.widget<EditableText>(input).controller.text, original);
      await tester.enterText(input, value); await tap('Submit');
    }
    await menu('Local rules');
    expect(find.text('Edit').hitTestable(), findsNothing); expect(find.text('Copy URL'), findsNothing);
    await tap('Delete'); await tap('Cancel'); expect(writes, 0);
    await editUrl('https://example.test/missing.bbmd'); expect(remote()['url'], original); expect(writes, 0);
    await tester.pump(const Duration(seconds: 5)); await tester.pumpAndSettle();
    await editUrl(replacement); expect(fetched, ['https://example.test/missing.bbmd', replacement]);
    expect(writes, 1); expect(remote()['url'], replacement); expect(remote()['enabled'], false);
    await tester.pump(const Duration(seconds: 5)); await tester.pumpAndSettle();
    await tap('Remote tools'); await tap('Retry'); expect(reads, 2);
    expect(tester.takeException(), isNull, reason:'Opening and retrying remote module details');
    expect(find.textContaining('Scripts are off in this profile.'), findsOneWidget);
    expect(find.text('Arguments'), findsNothing); expect(find.text('Ignored lines'), findsNothing);
    await tap('Enabled'); expect(writes, 2); expect(remote()['enabled'], true); expect(find.byType(AlertDialog), findsNothing);
    final copyUrl = find.byTooltip('Copy URL');
    await tester.ensureVisible(copyUrl); await tester.tap(copyUrl); await tester.pumpAndSettle();
    expect(copied, [replacement]); expect(writes, 2);
    await tester.pump(const Duration(seconds: 5)); await tester.pumpAndSettle();
    Navigator.of(tester.element(copyUrl)).pop(); await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add').hitTestable()); await tester.pumpAndSettle(); await tap('Import from file');
    expect(tester.takeException(), isNull, reason:'First layout of the phone .bbmd editor');
    await tester.tap(find.byTooltip('Save').hitTestable()); await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason:'Saving and closing the phone .bbmd editor');
    final files = store.entries(['experimental','modules']);
    expect(writes, 3); expect(files.last['name'], 'file.bbmd'); expect(files.last['enabled'], true);
    tester.widget<PrismReorderableListView>(find.byType(PrismReorderableListView)).onReorderItem(2, 0);
    await tester.pumpAndSettle(); expect(store.entries(['experimental','modules']).first['id'], files.last['id']);
    expect(tester.takeException(), isNull, reason:'Reordering phone module rows');
    await menu('file.bbmd'); await tap('Delete'); await tap('Delete');
    expect(writes, 5); expect(store.entries(['experimental','modules']).map((item) => item['id']), ['remote','local']);
    expect(remote()['enabled'], true); expect(tester.takeException(), isNull);
  });

  testWidgets('module presentations retain the FlClash list controls and edits keep the base profile', (tester) async {
    const channel = MethodChannel('test.module-presentations');
    const source = r'{"format":"b-box-module","version":1,"name":"First","route":{"rules":[{"domain":["example.test"],"action":"reject"}]}}';
    const hosts = ['-private.test', '*.example.test', '[2001:db8::1]:8443'];
    var content = jsonEncode({'route': {'final':'kept'}, 'experimental': {'modules': [
      {'id':'one', 'name':'First', 'content':source},
      {'id':'two', 'name':'Second', 'url':'https://example.test/module.bbmd',
        'content':jsonEncode({'format':'b-box-module', 'version':1, 'name':'Second', 'mitm':{'hosts':hosts}}), 'enabled':true},
    ]}}), revision = 'initial';
    int writes = 0;
    Json wire() => {'formatted':content, 'content':content, 'revision':revision};
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'ready': return {'version':'test', 'coreVersion':'test', 'preferences':{'locale':'en'}, 'dashboard':{'status':'Stopped'}};
        case 'profiles.config': return wire();
        case 'profiles.moduleDescribe': return jsonEncode({'supported':true, 'name':'First', 'hasScripts':false, 'lines':{'rule':[{'text':_routeText}]}});
        case 'profiles.moduleDetails':
          if (json(call.arguments)['moduleId'] == 'two') return jsonEncode({'supported':true, 'lines':{'mitm':[for (final host in hosts) {'text':host}]}});
          return jsonEncode({'supported':true, 'description':'Test module', 'lines':{'rule':[{'text':_routeText}]}});
        case 'profiles.write':
          final args = json(call.arguments);
          if (args['revision'] != revision) throw PlatformException(code:'conflict',message:'Stale module revision');
          content = args['content'] as String; revision = 'write-${++writes}'; return wire();
      }
      return null;
    });
    final box = BoxController(channel: channel, events: const Stream.empty()), store = ProfileConfigStore(box, {'id':7});
    final reference = ValueNotifier(true), frame = GlobalKey();
    addTearDown(() async { await tester.pumpWidget(const SizedBox()); reference.dispose(); store.dispose(); messenger.setMockMethodCallHandler(channel, null); });
    await store.load();
    tester.view.physicalSize = const Size(390, 844); tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize); addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(RepaintBoundary(key: frame, child: BoxApp(controller: box)));
    await tester.pumpAndSettle();
    openPage(tester.element(find.byType(HomePage)), ValueListenableBuilder<bool>(valueListenable: reference, builder: (_, upstream, _) =>
      upstream ? const _ModuleListReference() : ListenableBuilder(listenable: store, builder: (_, _) => BBoxModulesPage(store: store))));
    await tester.pumpAndSettle();
    final expected = await _capture(tester, frame, 'reference-list');
    Future<(Uint8List, Uint8List)> drillDown(String prefix) async {
      await tester.tap(find.text('First').hitTestable()); await tester.pumpAndSettle();
      expect(find.text('Test module'), findsOneWidget); expect(find.text('Add local file'), findsOneWidget);
      final detail = await _capture(tester, frame, '$prefix-detail');
      final route = find.text('Routing rules').last;
      await tester.ensureVisible(route); await tester.tap(route); await tester.pumpAndSettle();
      final line = find.text(_routeText); expect(line, findsOneWidget);
      final lines = await _capture(tester, frame, '$prefix-lines');
      Navigator.of(tester.element(line)).pop(); await tester.pumpAndSettle();
      Navigator.of(tester.element(find.text('Test module'))).pop(); await tester.pumpAndSettle();
      return (detail, lines);
    }
    final (referenceDetail, referenceLines) = await drillDown('reference');
    reference.value = false; await tester.pumpAndSettle();
    final actual = await _capture(tester, frame, 'bbox-list');
    expect(listEquals(actual, expected), isTrue, reason: 'Full RGBA list images must match; both PNGs are in the Actions artifacts.');
    final (detail, lines) = await drillDown('bbox');
    expect(listEquals(detail, referenceDetail), isTrue, reason: 'Module detail pixels differ from the reference');
    expect(listEquals(lines, referenceLines), isTrue, reason: 'Module rule line pixels differ from the reference');
    await tester.tap(find.byType(Switch).hitTestable().first); await tester.pumpAndSettle();
    expect(writes, 1); expect(store.entries(['experimental','modules']).first['enabled'], true); expect(store.value(['route']), {'final':'kept'});
    await tester.tap(find.text('Second').hitTestable()); await tester.pumpAndSettle();
    final hostname = find.text('Hostname');
    await tester.ensureVisible(hostname); expect(find.text('3 items'), findsOneWidget);
    await tester.tap(hostname); await tester.pumpAndSettle();
    for (final host in hosts) { expect(find.text(host), findsOneWidget); }
  });

  testWidgets('invalid enabled modules can be toggled off and repaired with attachments, and running panels can be canceled', (tester) async {
    reportFlutterErrors();
    const channel = MethodChannel('test.module-recovery-cancel');
    var revision = 'r1';
    var content = jsonEncode({
      'experimental': {
        'scripts': {'enabled': true},
        'modules': [
          {'id': 'broken', 'name': 'Broken', 'content': _attachmentSource, 'enabled': true},
        ],
      },
    });
    final pendingPanel = Completer<Json>();
    final canceledIds = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Json wire() => {'formatted': content, 'content': content, 'revision': revision};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = json(call.arguments);
      switch (call.method) {
        case 'ready':
          return {
            'version': 'test',
            'coreVersion': 'test',
            'preferences': {'locale': 'en'},
            'profiles': [{'id': 7, 'name': 'Local'}],
            'dashboard': {'status': 'Started', 'selectedProfileId': 7, 'processingGeneration': 1},
          };
        case 'profiles.config': return wire();
        case 'profiles.moduleDetails':
          return jsonEncode({'supported': true, 'error': 'Missing module attachment: local.js', 'lines': {}});
        case 'profiles.modulePanels':
          return jsonEncode([{'moduleId': 'broken', 'name': 'Slow', 'index': 0, 'title': 'Slow panel'}]);
        case 'profiles.write':
          content = args['content'] as String;
          revision = 'r2';
          return wire();
        case 'scripts.run':
          return pendingPanel.future;
        case 'scripts.cancel':
          canceledIds.add(args['requestId'] as String);
          return true;
      }
      return null;
    });
    final box = BoxController(channel: channel, events: const Stream.empty());
    final store = ProfileConfigStore(box, {'id': 7, 'name': 'Local'});
    await store.load();
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      store.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });

    // Open invalid enabled module: attachments section stays editable and Enabled switch can still turn OFF
    openPage(tester.element(find.byType(HomePage)), BBoxModulesPage(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Broken').hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Add local file'), findsOneWidget);
    final enabledSwitch = find.byType(Switch).first;
    expect(tester.widget<Switch>(enabledSwitch).onChanged, isNotNull);
    await tester.tap(enabledSwitch);
    await tester.pumpAndSettle();
    expect(store.entries(['experimental', 'modules']).single['enabled'], isFalse);

    // ModulePanelsPage: cancel running panel script and ignore late output
    openPage(tester.element(find.byType(HomePage, skipOffstage: false)), const ModulePanelsPage());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Refresh').hitTestable());
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byTooltip('Cancel script'), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel script').hitTestable());
    await tester.pump(const Duration(milliseconds: 200));
    expect(canceledIds, hasLength(1));
    pendingPanel.complete({'panel': jsonEncode({'title': 'Late title', 'content': 'Ignored'})});
    await tester.pumpAndSettle();
    expect(find.text('Late title'), findsNothing);
    expect(find.text('Slow panel'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
