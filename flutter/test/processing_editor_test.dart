import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:b_box_ui/pages/processing_editor.dart';
import 'package:b_box_ui/pages/configuration.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final root = Platform.environment['FLUTTER_ROOT']!;
    final roboto = await File('$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf').readAsBytes();
    await (FontLoader('Roboto')..addFont(Future.value(ByteData.sublistView(roboto)))).load();
    final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
    await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
  });

  test('resource references include disabled and nested rules but exclude dictionary keys', () {
    expect(processingResourceReferenced({'resources': {'payload': {'data': 'unused'}}}, 'payload'), isFalse);
    expect(processingResourceReferenced({'http': [{'disabled': true, 'resource': 'payload'}]}, 'payload'), isTrue);
    expect(processingResourceReferenced({'map_local': [{'resource': 'other'}]}, 'payload'), isFalse);
  });

  test('processing summaries show nested conditions without embedding script bodies', () {
    final rule = {'phase': 'response', 'source': 'private source', 'match': {'all': [
      {'subject': 'request.method', 'equals': 'GET'}, {'any': [
        {'subject': 'response.status', 'equals': 200}, {'subject': 'url', 'regex': '^https://example.test/'},
      ]},
    ]}};
    final summary = configEntrySummary(rule, processing: true);
    expect(summary, contains('request.method = GET AND (response.status = 200 OR url ~ ^https://example.test/)'));
    expect(summary, isNot(contains('private source')));
    expect(configEntrySummary({'server': 'dns.example.test'}), 'dns.example.test');
  });

  testWidgets('structured edit retains native options and rejected draft', (tester) async {
    const channel = MethodChannel('test.processing-fields');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'ready' ? {
      'version': 'test', 'coreVersion': 'test', 'preferences': {'locale': 'en'}, 'dashboard': {'status': 'Stopped'},
    } : null);
    final box = BoxController(channel: channel, events: const Stream.empty());
    addTearDown(() async { await tester.pumpWidget(const SizedBox()); messenger.setMockMethodCallHandler(channel, null); });
    tester.view.physicalSize = const Size(390, 844); tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final frame = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: frame, child: BoxApp(controller: box)));
    await tester.pumpAndSettle();
    final initial = {'name': 'Example', 'pattern': '(?i)^https://example.test/', 'phase': 'response', 'disabled': true,
      'source': r'$done({body: $response.body});', 'requires_body': true,
      'http_client': {'max_requests': 2}, 'match': {'all': [{'subject': 'request.method', 'equals': 'GET'}]}};
    Json? saved;
    var reject = true;
    openForm(tester.element(find.byType(HomePage)), ProcessingRuleEditor(title: 'Edit', kind: 'scripts/http', initial: initial,
      onSave: (value) async { if (reject) throw StateError('Native validation failed'); saved = json(value); return true; }));
    await tester.pumpAndSettle();
    // Toggle the saved rule without replacing its nested native fields.
    await tester.tap(find.text('Enabled').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').hitTestable());
    await tester.pumpAndSettle();
    expect(find.byType(ProcessingRuleEditor), findsOneWidget);
    expect(find.textContaining('Native validation failed'), findsOneWidget);
    await captureEditor(tester, frame, 'structured-rejected-draft');
    final fields = find.byType(ProcessingRuleEditor);
    final scrollable = find.descendant(of: fields, matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(find.text('Match conditions'), 120, scrollable: scrollable);
    await tester.tap(find.text('Match conditions').hitTestable());
    await tester.pumpAndSettle();
    expect(find.byType(HTTPMatchEditor), findsOneWidget);
    expect(find.descendant(of: find.byType(HTTPMatchEditor), matching: find.textContaining('request.method')), findsOneWidget);
    await captureEditor(tester, frame, 'match-conditions');
    await tester.tap(find.byTooltip('Save').hitTestable().last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Script source'), 120, scrollable: scrollable);
    await tester.tap(find.text('Script source').hitTestable());
    await tester.pumpAndSettle();
    expect(find.byType(ScriptSourceEditor), findsOneWidget);
    final source = tester.widget<TextField>(find.descendant(of: find.byType(ScriptSourceEditor), matching: find.byType(TextField)));
    expect(source.controller!.text, initial['source']);
    await captureEditor(tester, frame, 'script-source');
    await tester.tap(find.byTooltip('Save').hitTestable().last);
    await tester.pumpAndSettle();
    reject = false;
    await tester.tap(find.byTooltip('Save').hitTestable());
    await tester.pumpAndSettle();
    expect(saved, {...initial, 'disabled': false});
    expect(tester.takeException(), isNull);
  });

  testWidgets('line editor accepts unquoted Surge line and regex flags', (tester) async {
    const channel = MethodChannel('test.processing-line');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'ready' ? {
      'version': 'test', 'coreVersion': 'test', 'preferences': {'locale': 'en'}, 'dashboard': {'status': 'Stopped'},
    } : null);
    final box = BoxController(channel: channel, events: const Stream.empty());
    addTearDown(() async { await tester.pumpWidget(const SizedBox()); messenger.setMockMethodCallHandler(channel, null); });
    tester.view.physicalSize = const Size(390, 844); tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final frame = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: frame, child: BoxApp(controller: box))); await tester.pumpAndSettle();
    const line = r'(?i)^https://example.test/ - reject';
    dynamic saved;
    openForm(tester.element(find.byType(HomePage)), ProcessingRuleEditor(title: 'Edit', kind: 'http_rewrite/url_rewrite', initial: line,
      onSave: (value) async { saved = value; return true; }));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, line);
    await captureEditor(tester, frame, 'rule-line');
    const editedLine = r'(?i)^https://example.test/new - reject';
    await tester.enterText(find.byType(TextField), editedLine);
    await tester.tap(find.text('Rule line').hitTestable()); await tester.pumpAndSettle();
    await tester.tap(find.text('Edit JSON').hitTestable()); await tester.pumpAndSettle();
    const jsonDraft = '{"pattern":"draft","action":"reject"}';
    await tester.enterText(find.byType(TextField), jsonDraft);
    await tester.tap(find.text('Rule line').hitTestable()); await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, editedLine);
    await tester.tap(find.text('Rule line').hitTestable()); await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, jsonDraft);
    await tester.tap(find.text('Rule line').hitTestable()); await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').hitTestable()); await tester.pumpAndSettle();
    expect(jsonEncode(saved), jsonEncode(editedLine));
    expect(tester.takeException(), isNull);
  });
}

Future<void> captureEditor(WidgetTester tester, GlobalKey frame, String name) async {
  await tester.runAsync(() async {
    final image = await (frame.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('build/screenshots/processing/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data!.buffer.asUint8List());
    } finally { image.dispose(); }
  });
}
