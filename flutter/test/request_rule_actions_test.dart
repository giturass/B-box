import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:b_box_ui/pages/breakpoints.dart';
import 'package:b_box_ui/pages/request_rule_actions.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late GlobalKey frame;
  late StreamController<dynamic> events;
  late List<MethodCall> calls;
  late Json breakpoints;
  late String profileConfig;
  late String profileRevision;
  Future<dynamic> Function(MethodCall)? extra;

  const httpDetail = <String, dynamic>{
    'id': 'req-1',
    'complete': true,
    'metadata': {'host': 'api.example.com:8443', 'destination': 'api.example.com:8443'},
    'request': {
      'url': 'https://api.example.com:8443/v1/users/42?expand=roles',
      'method': 'POST',
      'protocol': 'HTTP/2.0',
      'bodyComplete': true,
      'headers': [{'name': 'Accept', 'value': 'application/json'}],
    },
    'response': {
      'status': 201,
      'bodyComplete': true,
      'headers': [{'name': 'Content-Type', 'value': 'application/json; charset=utf-8'}],
    },
    'responsePreview': {'encoding': 'text', 'text': '{"ok":true}'},
  };

  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final root = Platform.environment['FLUTTER_ROOT']!;
    final roboto = await File('$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf').readAsBytes();
    await (FontLoader('Roboto')..addFont(Future.value(ByteData.sublistView(roboto)))).load();
    final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
    await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
  });

  Future<void> mount(WidgetTester tester, {int selectedProfileId = 1, bool remote = false}) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    calls = [];
    breakpoints = {
      'config': {
        'enabled': false,
        'rules': [{'enabled': true, 'url': 'https://existing.test', 'request': true, 'response': false}],
      },
      'paused': [],
    };
    profileConfig = '{}';
    profileRevision = 'rev-1';
    var revisionCounter = 1;
    const channel = MethodChannel('test.request_rule_actions');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'preferences': {'theme': 'light'},
          'profiles': selectedProfileId > 0 ? [{'id': selectedProfileId, 'name': 'Default'}] : [],
          'dashboard': {
            'status': 'Started',
            'selectedProfileId': selectedProfileId,
            if (remote) ...{'remote': 'Server', 'remoteConnected': true},
          },
        };
      }
      if (extra != null) {
        final result = await extra!(call);
        if (result != null) return result;
      }
      if (call.method == 'capture.detail') return httpDetail;
      if (call.method == 'capture.breakpoints') return breakpoints;
      if (call.method == 'capture.breakpoints.set') {
        breakpoints = {...breakpoints, 'config': json(call.arguments)['config']};
        return breakpoints;
      }
      if (call.method == 'profiles.config') {
        return {'content': profileConfig, 'formatted': profileConfig, 'revision': profileRevision};
      }
      if (call.method == 'profiles.write') {
        final args = json(call.arguments);
        expect(args['revision'], profileRevision);
        profileConfig = args['content'] as String;
        profileRevision = 'rev-${++revisionCounter}';
        return {'content': profileConfig, 'formatted': profileConfig, 'revision': profileRevision};
      }
      return null;
    });
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: channel, events: events.stream);
    frame = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: frame, child: BoxApp(controller: box)));
    await tester.pumpAndSettle();
    addTearDown(() async {
      extra = null;
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
  }

  Future<void> captureQuick(WidgetTester tester, String name) async {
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

  Future<void> open(WidgetTester tester, Widget page) async {
    openPage(tester.element(find.byType(HomePage, skipOffstage: false)), page);
    await tester.pumpAndSettle();
  }

  Future<void> reveal(WidgetTester tester, Finder target) async {
    if (target.evaluate().isEmpty) {
      final list = find.byWidgetPredicate((widget) => widget is ListView && widget.scrollDirection == Axis.vertical).last;
      final scrollable = find.descendant(of: list, matching: find.byType(Scrollable)).first;
      tester.state<ScrollableState>(scrollable).position.jumpTo(0);
      await tester.pumpAndSettle();
      if (target.evaluate().isEmpty) {
        await tester.scrollUntilVisible(target, 150, scrollable: scrollable);
      }
    }
    await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
    await tester.pumpAndSettle();
  }

  Future<void> enter(WidgetTester tester, String key, String text) async {
    final field = find.byKey(ValueKey(key));
    await reveal(tester, field);
    await tester.enterText(field, text);
    await tester.pumpAndSettle();
  }

  Future<void> flip(WidgetTester tester, String key) async {
    final row = find.byKey(ValueKey(key));
    await reveal(tester, row);
    await tester.tap(find.descendant(of: row, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
  }

  Future<void> openDetailMenu(WidgetTester tester) async {
    final page = find.byType(RequestDetailPage).last;
    final bar = find.descendant(of: page, matching: find.byType(ScaffoldBar)).first;
    await tester.tap(find.descendant(of: bar, matching: find.byTooltip('More')));
    await tester.pumpAndSettle();
  }

  Future<void> chooseRuleAction(WidgetTester tester, String label) async {
    await openDetailMenu(tester);
    if (find.text('Create rule').evaluate().isNotEmpty) {
      await tester.tap(find.text('Create rule').last);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  String fieldText(WidgetTester tester, String key) => tester
      .widget<EditableText>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText)))
      .controller
      .text;

  Future<void> tapSave(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
  }

  group('pure rule-action helpers', () {
    test('extractCaptureHost preserves nonstandard ports and falls back across metadata, URL, and IPv6 destination', () {
      expect(extractCaptureHost({'host': 'api.example.com:443'}, const {}), 'api.example.com');
      expect(extractCaptureHost(const {}, {'url': 'https://cdn.example.com:8443/a?b=1'}), 'cdn.example.com:8443');
      expect(extractCaptureHost({'destination': '[2001:db8::1]:443'}, const {}), '2001:db8::1');
      expect(extractCaptureHost({'destination': '10.0.0.5:8080'}, const {}), '10.0.0.5:8080');
      expect(extractCaptureHost({'host': 'api.example.com', 'port': 8443}, {'url': 'https://api.example.com/'}), 'api.example.com:8443');
      expect(extractCaptureHost({'host': '2001:db8::1', 'port': 9443}, const {}), '[2001:db8::1]:9443');
      expect(extractCaptureHost({'host': '2001:db8::1', 'port': 443}, const {}), '2001:db8::1');
      expect(extractCaptureHost(const {}, const {}), '');
    });

    test('buildBreakpointPrefill strips query string while keeping scheme, host, port, path, and method', () {
      final prefill = buildBreakpointPrefill({
        'url': 'https://api.example.com:8443/v1/items?page=2#top',
        'method': 'patch',
      });
      expect(prefill, {
        'enabled': true,
        'url': 'https://api.example.com:8443/v1/items',
        'method': 'PATCH',
        'request': true,
        'response': false,
      });
    });

    test('buildUrlRegexPattern escapes host/path and supports optional suffix capture', () {
      final exact = RegExp(buildUrlRegexPattern('https://api.example.com/v1.0/users?id=1'));
      expect(exact.hasMatch('https://api.example.com/v1.0/users'), isTrue);
      expect(exact.hasMatch('https://api.example.com/v1.0/users?id=99'), isTrue);
      expect(exact.hasMatch('https://apiXexample.com/v1.0/users'), isFalse);
      expect(exact.hasMatch('https://api.example.com/v1.0/users/extra'), isFalse);

      final suffix = RegExp(buildUrlRegexPattern('https://api.example.com/v1/users?id=1', captureSuffix: true));
      final match = suffix.firstMatch('https://api.example.com/v1/users?id=2');
      expect(match?.group(1), '?id=2');
    });

    test('IPv6, escaped paths and replacement dollars survive quick actions', () {
      const url = r'https://[2001:db8::1]:8443/a%2Fb/$value?q=1';
      expect(extractCaptureHost({}, {'url': url}), '[2001:db8::1]:8443');
      expect(RegExp(buildUrlRegexPattern(url)).hasMatch(url), isTrue);
      expect(buildMapRemoteInitial({'url': url}).replacement, r'https://[2001:db8::1]:8443/a%2Fb/$$value$1');
      expect(buildBreakpointPrefill({'url': url})['url'], r'https://[2001:db8::1]:8443/a%2Fb/$value');
      expect(buildMapLocalInitial({}, {'status': 999}, {'encoding': 'text', 'text': ''}).status, 999);
    });

    test('buildMapLocalInitial and buildMapRemoteInitial populate sensible defaults', () {
      final local = buildMapLocalInitial(
        {'url': 'https://api.example.com/v1/status?raw=1'},
        {'status': 202, 'headers': [{'name': 'content-type', 'value': 'text/plain'}]},
        {'encoding': 'text', 'text': 'accepted'},
      );
      expect(local.status, 202);
      expect(local.contentType, 'text/plain');
      expect(local.body, 'accepted');
      expect(RegExp(local.pattern).hasMatch('https://api.example.com/v1/status'), isTrue);

      final fallbackLocal = buildMapLocalInitial(
        {'url': 'https://api.example.com/v1/bin'},
        {'status': 0, 'headers': const []},
        {'encoding': 'base64', 'data': 'AAEC'},
      );
      expect(fallbackLocal.status, 200);
      expect(fallbackLocal.contentType, 'application/json');
      expect(fallbackLocal.body, '');

      final remote = buildMapRemoteInitial({'url': 'https://api.example.com:8443/v1/items?a=1'});
      expect(remote.replacement, r'https://api.example.com:8443/v1/items$1');
      expect(RegExp(remote.pattern).firstMatch('https://api.example.com:8443/v1/items?a=2')?.group(1), '?a=2');
    });
  });

  testWidgets('RequestDetailPage creates a prefilled breakpoint rule without a delete row', (tester) async {
    await mount(tester);
    await open(tester, const RequestDetailPage(id: 'req-1'));
    await chooseRuleAction(tester, 'Add breakpoint');

    expect(find.byType(BreakpointRulePage), findsOneWidget);
    expect(fieldText(tester, 'breakpoint-url'), 'https://api.example.com:8443/v1/users/42');
    expect(fieldText(tester, 'breakpoint-method'), 'POST');
    expect(find.byKey(const ValueKey('breakpoint-delete')), findsNothing);

    await tapSave(tester);
    expect(find.byType(BreakpointRulePage), findsNothing);
    expect(find.text('Breakpoint added'), findsOneWidget);

    final setCall = calls.lastWhere((call) => call.method == 'capture.breakpoints.set');
    final config = json(json(setCall.arguments)['config']);
    expect(config['enabled'], isTrue);
    final rules = rows(config['rules']);
    expect(rules, hasLength(2));
    expect(rules.first['url'], 'https://existing.test');
    expect(rules.last['url'], 'https://api.example.com:8443/v1/users/42');
    expect(rules.last['method'], 'POST');
    expect(tester.takeException(), isNull);
  });

  testWidgets('RequestDetailPage validates and writes Map Local and Map Remote rules into the selected profile', (tester) async {
    await mount(tester);
    await open(tester, const RequestDetailPage(id: 'req-1'));

    // Map Local
    await chooseRuleAction(tester, 'Map Local');
    expect(find.byType(QuickMapLocalPage), findsOneWidget);
    expect(fieldText(tester, 'quick-map-local-status'), '201');
    expect(fieldText(tester, 'quick-map-local-content-type'), 'application/json; charset=utf-8');
    expect(fieldText(tester, 'quick-map-local-body'), '{"ok":true}');

    // Invalid status blocks save
    await enter(tester, 'quick-map-local-status', '199');
    await tapSave(tester);
    expect(find.text('Status must be between 200 and 999'), findsOneWidget);
    expect(calls.where((call) => call.method == 'profiles.write'), isEmpty);

    await enter(tester, 'quick-map-local-status', '200');
    await enter(tester, 'quick-map-local-body', '{"mock":1}');
    await tapSave(tester);
    expect(find.byType(QuickMapLocalPage), findsNothing);
    expect(find.text('Map Local rule added'), findsOneWidget);

    final afterLocal = jsonDecode(profileConfig) as Map<String, dynamic>;
    final rewriteAfterLocal = afterLocal['experimental']['http_rewrite'] as Map<String, dynamic>;
    expect(rewriteAfterLocal['enabled'], isTrue);
    final mapLocal = (rewriteAfterLocal['map_local'] as List).cast<Map<String, dynamic>>();
    expect(mapLocal, hasLength(1));
    expect(mapLocal.single['status'], 200);
    expect(mapLocal.single['data_type'], 'text');
    expect(mapLocal.single['data'], '{"mock":1}');
    expect(mapLocal.single['headers'], [{'name': 'Content-Type', 'value': 'application/json; charset=utf-8'}]);

    // Map Remote
    await chooseRuleAction(tester, 'Map Remote');
    expect(find.byType(QuickMapRemotePage), findsOneWidget);

    // Invalid target URL blocks save
    await enter(tester, 'quick-map-remote-replacement', 'ftp://staging.example.com');
    await tapSave(tester);
    expect(find.text('Enter an http:// or https:// target URL'), findsOneWidget);

    await enter(tester, 'quick-map-remote-replacement', r'https://staging.example.com/v1/users/42$1');
    await flip(tester, 'quick-map-remote-preserve-host');
    await tapSave(tester);
    expect(find.byType(QuickMapRemotePage), findsNothing);
    expect(find.text('Map Remote rule added'), findsOneWidget);

    final afterRemote = jsonDecode(profileConfig) as Map<String, dynamic>;
    final rewriteAfterRemote = afterRemote['experimental']['http_rewrite'] as Map<String, dynamic>;
    expect((rewriteAfterRemote['map_local'] as List), hasLength(1));
    final mapRemote = (rewriteAfterRemote['map_remote'] as List).cast<Map<String, dynamic>>();
    expect(mapRemote, hasLength(1));
    expect(mapRemote.single['replacement'], r'https://staging.example.com/v1/users/42$1');
    expect(mapRemote.single['preserve_host'], isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final binary in [false, true]) {
    testWidgets('Quick Map Local warns about ${binary ? 'binary' : 'truncated'} previews and submits replacement bytes', (tester) async {
      await mount(tester);
      extra = (call) async => call.method == 'capture.detail' ? {
        ...httpDetail,
        'response': {...json(httpDetail['response']), 'bodyComplete': false},
        'responsePreview': binary ? {'encoding': 'base64', 'data': 'AP8Q'}
          : {'encoding': 'text', 'text': 'partial', 'hasMore': true},
      } : null;
      await open(tester, const RequestDetailPage(id: 'req-1'));
      await chooseRuleAction(tester, 'Map Local');
      final warning = find.text('The captured preview is incomplete or binary. Supply the complete replacement body.');
      await reveal(tester, warning); expect(warning, findsOneWidget);
      await reveal(tester, find.byKey(const ValueKey('quick-map-local-body')));
      expect(fieldText(tester, 'quick-map-local-body'), binary ? '' : 'partial');
      await reveal(tester, find.text('Body format')); await tester.tap(find.text('Body format')); await tester.pumpAndSettle();
      await tester.tap(find.text(binary ? 'Hex' : 'Base64').last); await tester.pumpAndSettle();
      if (binary) {
        await enter(tester, 'quick-map-local-body', 'zz'); await tapSave(tester);
        expect(find.byType(QuickMapLocalPage), findsOneWidget);
        expect(calls.where((call) => call.method == 'profiles.write'), isEmpty);
        expect(fieldText(tester, 'quick-map-local-body'), 'zz');
      }
      await enter(tester, 'quick-map-local-body', binary ? '00 ff 10' : 'AP8Q'); await tapSave(tester);
      final experimental = json(json(jsonDecode(profileConfig))['experimental']);
      final rule = rows(json(experimental['http_rewrite'])['map_local']).single;
      expect(rule['status'], 201); expect(rule['data_type'], 'base64'); expect(rule['data'], 'AP8Q');
      expect(base64Decode(rule['data'] as String), [0, 255, 16]);
      expect(calls.where((call) => call.method == 'profiles.write'), hasLength(1));
      expect(find.byType(QuickMapLocalPage), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final status in [600, 999]) {
    testWidgets('Quick Map Local saves supported nonstandard status $status', (tester) async {
      await mount(tester); await open(tester, const RequestDetailPage(id: 'req-1'));
      await chooseRuleAction(tester, 'Map Local');
      await enter(tester, 'quick-map-local-status', '1000'); await tapSave(tester);
      expect(find.text('Status must be between 200 and 999'), findsOneWidget);
      expect(calls.where((call) => call.method == 'profiles.write'), isEmpty);
      await enter(tester, 'quick-map-local-status', '$status'); await tapSave(tester);
      final experimental = json(json(jsonDecode(profileConfig))['experimental']);
      final rules = rows(json(experimental['http_rewrite'])['map_local']);
      expect(rules.single['status'], status); expect(rules.single['data'], '{"ok":true}');
      expect(find.byType(QuickMapLocalPage), findsNothing);
      expect(calls.where((call) => call.method == 'profiles.write'), hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('RequestDetailPage adds MITM domains once, supports domain-only records, and guards missing profile', (tester) async {
    await mount(tester);
    await open(tester, const RequestDetailPage(id: 'req-1'));

    // First Add to MITM writes host
    await chooseRuleAction(tester, 'Add to MITM');
    expect(find.textContaining('Added to MITM domains: api.example.com:8443'), findsOneWidget);
    final saved = jsonDecode(profileConfig) as Map<String, dynamic>;
    expect(saved['experimental']['mitm']['hosts'], ['api.example.com:8443']);

    // Second Add to MITM detects duplicate without writing again
    final writeCount = calls.where((call) => call.method == 'profiles.write').length;
    await chooseRuleAction(tester, 'Add to MITM');
    expect(find.text('Domain is already in MITM list'), findsOneWidget);
    expect(calls.where((call) => call.method == 'profiles.write').length, writeCount);

    // Domain-only TLS record hides HTTP rule actions but still allows Add to MITM directly
    extra = (call) async => call.method == 'capture.detail' ? {
      'id': 'tls-1',
      'complete': true,
      'domainOnly': true,
      'metadata': {'host': 'secure.example.net', 'destination': 'secure.example.net:443'},
      'request': {'protocol': 'TLS', 'url': 'https://secure.example.net'},
    } : null;
    await open(tester, const RequestDetailPage(id: 'tls-1'));
    await openDetailMenu(tester);
    expect(find.text('Create rule'), findsNothing);
    expect(find.text('Add breakpoint'), findsNothing);
    expect(find.text('Map Local'), findsNothing);
    expect(find.text('Map Remote'), findsNothing);
    expect(find.text('Add to MITM'), findsOneWidget);
    await tester.tap(find.text('Add to MITM').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Added to MITM domains: secure.example.net'), findsOneWidget);
    final savedAfterTls = jsonDecode(profileConfig) as Map<String, dynamic>;
    expect(savedAfterTls['experimental']['mitm']['hosts'], ['secure.example.net', 'api.example.com:8443']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('RequestsPage long-pressing a request or connection card offers Add to MITM', (tester) async {
    await mount(tester);
    extra = (call) async {
      if (call.method == 'capture.query') {
        return {
          'state': {'active': false},
          'page': {
            'ids': ['req-1'],
            'versions': {'req-1': '1'},
            'items': [
              {
                'id': 'req-1',
                'method': 'GET',
                'url': 'https://api.example.com/v1/items',
                'protocol': 'HTTP/2.0',
                'status': 200,
                'complete': true,
              },
            ],
            'represented': const [],
            'hasMore': false,
            'harCount': 1,
            'capturedTotal': 1,
            'storedBytes': 128,
          },
        };
      }
      return null;
    };
    events.add({
      'type': 'connections',
      'value': [
        {
          'id': 'conn-1',
          'displayDestination': 'stream.example.org:443',
          'destination': 'stream.example.org:443',
          'network': 'tcp',
          'createdAt': 2,
          'outbound': 'direct',
        },
      ],
    });
    await tester.pumpAndSettle();
    await open(tester, const RequestsPage());

    // Normal tap on the request card still opens RequestDetailPage
    await tester.tap(find.text('https://api.example.com/v1/items'));
    await tester.pumpAndSettle();
    expect(find.byType(RequestDetailPage), findsOneWidget);
    Navigator.of(tester.element(find.byType(RequestDetailPage))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(RequestDetailPage), findsNothing);

    // Long press captured request card -> Add to MITM
    await tester.longPress(find.byKey(const ValueKey('request:req-1')));
    await tester.pumpAndSettle();
    expect(find.byType(RequestDetailPage), findsNothing);
    expect(find.text('Add to MITM'), findsOneWidget);
    await tester.tap(find.text('Add to MITM').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Added to MITM domains: api.example.com'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    // Long press connection card -> Add to MITM
    await tester.longPress(find.byKey(const ValueKey('connection:conn-1')));
    await tester.pumpAndSettle();
    expect(find.byType(RequestDetailPage), findsNothing);
    expect(find.text('Add to MITM'), findsOneWidget);
    await tester.tap(find.text('Add to MITM').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Added to MITM domains: stream.example.org'), findsOneWidget);

    final saved = jsonDecode(profileConfig) as Map<String, dynamic>;
    expect(saved['experimental']['mitm']['hosts'], ['stream.example.org', 'api.example.com']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('native rewrite rejection keeps the draft and accepts Go inline flags', (tester) async {
    await mount(tester);
    await open(tester, const RequestDetailPage(id: 'req-1'));
    await chooseRuleAction(tester, 'Map Local');
    await enter(tester, 'quick-map-local-pattern', r'(?i)^https://example\.com/');
    await enter(tester, 'quick-map-local-body', 'keep this draft');
    extra = (call) async { if (call.method == 'profiles.write') throw PlatformException(code: 'conflict', message: 'Revision conflict'); return null; };
    await tapSave(tester);
    expect(find.byType(QuickMapLocalPage), findsOneWidget);
    expect(fieldText(tester, 'quick-map-local-body'), 'keep this draft');
    expect(find.textContaining('Revision conflict'), findsOneWidget);
    expect(calls.where((call) => call.method == 'profiles.write'), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('MITM shortcut places an explicit host ahead of exclusions', (tester) async {
    await mount(tester);
    profileConfig = jsonEncode({'experimental': {'mitm': {'hosts': ['-*.example.com', 'api.example.com:8443']}}});
    await open(tester, const RequestDetailPage(id: 'req-1'));
    await chooseRuleAction(tester, 'Add to MITM');
    expect(jsonDecode(profileConfig)['experimental']['mitm']['hosts'], ['api.example.com:8443', '-*.example.com']);
    expect(find.textContaining('HTTPS decryption is off in this profile.'), findsOneWidget);
  });

  testWidgets('profile-based rule actions ask to select a profile first when none is selected', (tester) async {
    await mount(tester, selectedProfileId: -1);
    await open(tester, const RequestDetailPage(id: 'req-1'));
    await chooseRuleAction(tester, 'Map Local');
    expect(find.text('Select a profile first'), findsOneWidget);
    expect(find.byType(QuickMapLocalPage), findsNothing);
    expect(calls.where((call) => call.method == 'profiles.config' || call.method == 'profiles.write'), isEmpty);
    expect(tester.takeException(), isNull);
  });
  for (final source in ['Transparent GIF', 'Resource']) {
    testWidgets('Quick Map Local saves $source with no conflicting body fields', (tester) async {
      await mount(tester);
      profileConfig = jsonEncode({'experimental': {'http_rewrite': {'resources': {'payload': {'data': 'stored'}}}}});
      await open(tester, const RequestDetailPage(id: 'req-1'));
      await chooseRuleAction(tester, 'Map Local');
      final sourceRow = find.byKey(const ValueKey('quick-map-local-source'));
      await reveal(tester, sourceRow); await tester.tap(sourceRow); await tester.pumpAndSettle();
      await tester.tap(find.text(source).hitTestable().last); await tester.pumpAndSettle();
      if (source == 'Resource') {
        final resource = find.byKey(const ValueKey('quick-map-local-resource'));
        await reveal(tester, resource); await tester.tap(resource); await tester.pumpAndSettle();
        await tester.tap(find.text('payload').hitTestable().last); await tester.pumpAndSettle();
      }
      await captureQuick(tester, source == 'Resource' ? 'quick-map-local-resource' : 'quick-map-local-tiny-gif');
      await tapSave(tester);
      final experimental = json(json(jsonDecode(profileConfig))['experimental']);
      final rule = rows(json(experimental['http_rewrite'])['map_local']).single;
      expect(rule.containsKey('data'), isFalse);
      if (source == 'Resource') { expect(rule['resource'], 'payload'); expect(rule.containsKey('data_type'), isFalse); }
      else { expect(rule['data_type'], 'tiny-gif'); expect(rows(rule['headers']).single['value'], 'image/gif'); }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Quick MITM linking preserves a rejected draft and commits host plus rule atomically', (tester) async {
    await mount(tester);
    profileConfig = jsonEncode({'experimental': {'mitm': {'enabled': false, 'hosts': ['-*.example.com']}, 'cache_file': {'enabled': true}}});
    extra = (call) async => switch (call.method) {
      'profiles.mitmCheck' => {'enabled': false, 'matched': false},
      'capture.ca.snapshot' => {'exists': false},
      _ => null,
    };
    await open(tester, const RequestDetailPage(id: 'req-1')); await chooseRuleAction(tester, 'Map Remote');
    await reveal(tester, find.byKey(const ValueKey('rewrite-mitm-status')));
    expect(find.text('HTTPS decryption is disabled in this profile.'), findsOneWidget);
    await flip(tester, 'quick-map-enable-mitm');
    await captureQuick(tester, 'quick-map-remote-mitm');
    final before = profileConfig;
    extra = (call) async {
      if (call.method == 'profiles.write') throw PlatformException(code: 'conflict', message: 'Revision conflict');
      return switch (call.method) {'profiles.mitmCheck' => {'enabled': false, 'matched': false}, 'capture.ca.snapshot' => {'exists': false}, _ => null};
    };
    await tapSave(tester);
    expect(find.byType(QuickMapRemotePage), findsOneWidget); expect(profileConfig, before);
    await reveal(tester, find.byKey(const ValueKey('quick-map-remote-replacement')));
    expect(fieldText(tester, 'quick-map-remote-replacement'), contains('api.example.com:8443'));
    extra = null; await tapSave(tester);
    final experimental = json(json(jsonDecode(profileConfig))['experimental']);
    expect(json(experimental['mitm']), {'enabled': true, 'hosts': ['api.example.com:8443', '-*.example.com']});
    expect(json(experimental['http_rewrite'])['map_remote'], hasLength(1));
    expect(json(experimental['cache_file'])['enabled'], isTrue);
    expect(calls.where((call) => call.method == 'profiles.write'), hasLength(2));
    expect(tester.takeException(), isNull);
  });

}
