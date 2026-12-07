import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:b_box_ui/pages/breakpoints.dart';
import 'package:b_box_ui/pages/request_rule_actions.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late StreamController<dynamic> events;
  late List<MethodCall> calls;
  late Json breakpoints;
  late String profileConfig;
  late String profileRevision;
  Future<dynamic> Function(MethodCall)? extra;

  const defaultHttpCard = <String, dynamic>{
    'id': 'req-1',
    'method': 'POST',
    'url': 'https://api.example.com:8443/v1/users/42?expand=roles',
    'protocol': 'HTTP/2.0',
    'status': 201,
    'contentType': 'application/json; charset=utf-8',
    'complete': true,
  };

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

  setUpAll(() async {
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
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    addTearDown(() async {
      extra = null;
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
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

  Json httpQueryPage([List<Json>? items]) => {
    'state': {'active': false},
    'page': {
      'ids': [for (final item in items ?? const [defaultHttpCard]) item['id']],
      'versions': {for (final item in items ?? const [defaultHttpCard]) item['id'].toString(): '1'},
      'items': items ?? const [defaultHttpCard],
      'represented': const [],
      'hasMore': false,
      'harCount': (items ?? const [defaultHttpCard]).length,
      'capturedTotal': (items ?? const [defaultHttpCard]).length,
      'storedBytes': 128,
    },
  };

  Future<void> chooseCardAction(WidgetTester tester, String cardKey, String label) async {
    await tester.longPress(find.byKey(ValueKey(cardKey)));
    await tester.pumpAndSettle();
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
    test('extractCaptureHost strips domain ports, keeps non-443 IP ports, and falls back across metadata, URL, and IPv6 destination', () {
      expect(extractCaptureHost({'host': 'api.example.com:443'}, const {}), 'api.example.com');
      expect(extractCaptureHost(const {}, {'url': 'https://cdn.example.com:8443/a?b=1'}), 'cdn.example.com');
      expect(extractCaptureHost({'destination': '[2001:db8::1]:443'}, const {}), '2001:db8::1');
      expect(extractCaptureHost({'destination': '[2001:db8::1]:8443'}, const {}), '[2001:db8::1]:8443');
      expect(extractCaptureHost({'destination': '10.0.0.5:443'}, const {}), '10.0.0.5');
      expect(extractCaptureHost({'destination': '10.0.0.5:8080'}, const {}), '10.0.0.5:8080');
      expect(extractCaptureHost(const {}, {'url': 'https://10.0.0.5:8443/api'}), '10.0.0.5:8443');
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

    test('buildMapLocalInitial and buildMapRemoteInitial populate sensible defaults including binary and truncated flags', () {
      final local = buildMapLocalInitial(
        {'url': 'https://api.example.com/v1/status?raw=1'},
        {'status': 202, 'headers': [{'name': 'content-type', 'value': 'text/plain'}]},
        {'encoding': 'text', 'text': 'accepted'},
      );
      expect(local.status, 202);
      expect(local.contentType, 'text/plain');
      expect(local.dataType, 'text');
      expect(local.body, 'accepted');
      expect(local.binary, isFalse);
      expect(local.truncated, isFalse);
      expect(RegExp(local.pattern).hasMatch('https://api.example.com/v1/status'), isTrue);

      final binaryLocal = buildMapLocalInitial(
        {'url': 'https://api.example.com/v1/bin'},
        {'status': 0, 'headers': const [], 'bodyComplete': false},
        {'encoding': 'base64', 'data': 'AAEC', 'truncated': true},
      );
      expect(binaryLocal.status, 200);
      expect(binaryLocal.contentType, 'application/octet-stream');
      expect(binaryLocal.dataType, 'base64');
      expect(binaryLocal.body, 'AAEC');
      expect(binaryLocal.binary, isTrue);
      expect(binaryLocal.truncated, isTrue);

      final emptyLocal = buildMapLocalInitial(
        {'url': 'https://api.example.com/v1/empty'},
        {'status': 204, 'headers': const []},
        {'encoding': 'text', 'text': ''},
      );
      expect(emptyLocal.status, 204);
      expect(emptyLocal.dataType, 'text');
      expect(emptyLocal.body, '');

      final remote = buildMapRemoteInitial({'url': 'https://api.example.com:8443/v1/items?a=1'});
      expect(remote.replacement, r'https://api.example.com:8443/v1/items$1');
      expect(RegExp(remote.pattern).firstMatch('https://api.example.com:8443/v1/items?a=2')?.group(1), '?a=2');
    });
  });

  testWidgets('long-pressing an HTTP request card creates a prefilled breakpoint rule without a delete row', (tester) async {
    await mount(tester);
    extra = (call) async => call.method == 'capture.query' ? httpQueryPage() : null;
    await open(tester, const RequestsPage());
    await chooseCardAction(tester, 'request:req-1', 'Add breakpoint');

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

  testWidgets('long-pressing an HTTP request card validates and writes Map Local and Map Remote rules into the selected profile', (tester) async {
    await mount(tester);
    extra = (call) async => call.method == 'capture.query' ? httpQueryPage() : null;
    await open(tester, const RequestsPage());

    // Map Local
    await chooseCardAction(tester, 'request:req-1', 'Map Local');
    expect(find.byType(QuickMapLocalPage), findsOneWidget);
    expect(fieldText(tester, 'quick-map-local-status'), '201');
    expect(fieldText(tester, 'quick-map-local-content-type'), 'application/json; charset=utf-8');
    expect(fieldText(tester, 'quick-map-local-body'), '{"ok":true}');

    // Invalid status blocks save (sing-box accepts 200..999)
    await enter(tester, 'quick-map-local-status', '199');
    await tapSave(tester);
    expect(find.text('Status must be between 200 and 999'), findsOneWidget);
    expect(calls.where((call) => call.method == 'profiles.write'), isEmpty);

    await enter(tester, 'quick-map-local-status', '200');
    await enter(tester, 'quick-map-local-body', '{"mock":1}');
    await tapSave(tester);
    expect(find.byType(QuickMapLocalPage), findsNothing);
    expect(find.text('Map Local rule added'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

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
    await chooseCardAction(tester, 'request:req-1', 'Map Remote');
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

  testWidgets('RequestDetailPage omits Create rule, Add to MITM, Add routing rule, and part switches from overflow menu', (tester) async {
    await mount(tester);
    await open(tester, const RequestDetailPage(id: 'req-1'));

    // HTTP detail menu no longer shows rule/MITM/part-switching actions
    final httpScaffold = tester.widget<Scaffold>(find.descendant(of: find.byType(RequestDetailPage).last, matching: find.byType(Scaffold)).first);
    for (final removed in const [
      'Create rule', 'Add breakpoint', 'Map Local', 'Map Remote',
      'Add to MITM', 'Add routing rule', 'Connection', 'TLS', 'Request', 'Response', 'Cookies',
    ]) {
      expect(httpScaffold.menuItems.any((item) => item.label == removed), isFalse);
    }
    await openDetailMenu(tester);
    for (final removed in const [
      'Create rule', 'Add breakpoint', 'Map Local', 'Map Remote',
      'Add to MITM', 'Add routing rule', 'Connection', 'TLS',
    ]) {
      expect(find.text(removed), findsNothing);
    }
    expect(find.text('Save to collection'), findsOneWidget);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();

    // Domain-only TLS record also omits rule/MITM/part-switching actions in detail menu
    extra = (call) async => call.method == 'capture.detail' ? {
      'id': 'tls-1',
      'complete': true,
      'domainOnly': true,
      'metadata': {'host': 'secure.example.net', 'destination': 'secure.example.net:443'},
      'request': {'protocol': 'TLS', 'url': 'https://secure.example.net'},
    } : null;
    await open(tester, const RequestDetailPage(id: 'tls-1'));
    final tlsScaffold = tester.widget<Scaffold>(find.descendant(of: find.byType(RequestDetailPage).last, matching: find.byType(Scaffold)).first);
    for (final removed in const [
      'Create rule', 'Add breakpoint', 'Map Local', 'Map Remote',
      'Add to MITM', 'Add routing rule', 'Connection', 'TLS', 'Request', 'Response', 'Cookies',
    ]) {
      expect(tlsScaffold.menuItems.any((item) => item.label == removed), isFalse);
    }
    expect(find.byKey(const ValueKey('request-detail-tabs')), findsNothing);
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
    expect(find.text('/v1/items'), findsOneWidget);
    await tester.tap(find.text('https://api.example.com'));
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
    expect(find.textContaining('HTTPS decryption is off in this profile.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    // Second Add to MITM on the same host detects duplicate without writing again
    final writeCount = calls.where((call) => call.method == 'profiles.write').length;
    await tester.longPress(find.byKey(const ValueKey('request:req-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add to MITM').last);
    await tester.pumpAndSettle();
    expect(find.text('Domain is already in MITM list'), findsOneWidget);
    expect(calls.where((call) => call.method == 'profiles.write').length, writeCount);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    // Long press connection card -> Add to MITM (without HTTP-only breakpoint/map actions)
    await tester.longPress(find.byKey(const ValueKey('connection:conn-1')));
    await tester.pumpAndSettle();
    expect(find.byType(RequestDetailPage), findsNothing);
    expect(find.text('Add breakpoint'), findsNothing);
    expect(find.text('Map Local'), findsNothing);
    expect(find.text('Map Remote'), findsNothing);
    expect(find.text('Add to MITM'), findsOneWidget);
    await tester.tap(find.text('Add to MITM').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Added to MITM domains: stream.example.org'), findsOneWidget);

    final saved = jsonDecode(profileConfig) as Map<String, dynamic>;
    expect(saved['experimental']['mitm']['hosts'], ['stream.example.org', 'api.example.com']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('addHostToMitm removes conflicting exclusion, prepends host, and warns on untrusted CA', (tester) async {
    await mount(tester);
    profileConfig = jsonEncode({
      'experimental': {
        'mitm': {
          'enabled': true,
          'hosts': ['-api.example.com', '-*.example.com'],
        },
      },
    });
    extra = (call) async {
      if (call.method == 'capture.ca.snapshot') {
        return {'exists': true, 'systemTrusted': false, 'userTrusted': false};
      }
      return null;
    };
    await addHostToMitm(tester.element(find.byType(HomePage)), box, 'api.example.com');
    await tester.pumpAndSettle();
    final saved = jsonDecode(profileConfig) as Map<String, dynamic>;
    expect(saved['experimental']['mitm']['hosts'], ['api.example.com', '-*.example.com']);
    expect(find.textContaining('Added to MITM domains: api.example.com'), findsOneWidget);
    expect(find.textContaining('Install and trust the MITM CA certificate to decrypt HTTPS.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('QuickMapLocalPage preserves draft on save failure and supports base64 validation and warnings', (tester) async {
    await mount(tester);
    var failWrite = true;
    extra = (call) async {
      if (call.method == 'capture.query') return httpQueryPage();
      if (call.method == 'capture.detail') {
        return {
          ...httpDetail,
          'response': {'status': 200, 'bodyComplete': false, 'headers': const []},
          'responsePreview': {'encoding': 'base64', 'data': 'AAEC', 'truncated': true},
        };
      }
      if (call.method == 'profiles.write' && failWrite) {
        throw PlatformException(code: 'config', message: 'Invalid rewrite rule');
      }
      return null;
    };
    await open(tester, const RequestsPage());
    await chooseCardAction(tester, 'request:req-1', 'Map Local');
    expect(find.byType(QuickMapLocalPage), findsOneWidget);
    expect(find.textContaining('Captured response body was truncated'), findsOneWidget);
    expect(find.textContaining('Captured response is binary; using Base64 data.'), findsOneWidget);
    expect(find.textContaining('HTTPS URLs require MITM decryption'), findsOneWidget);
    await reveal(tester, find.byKey(const ValueKey('quick-map-local-body')));
    expect(fieldText(tester, 'quick-map-local-body'), 'AAEC');

    // Invalid Base64 blocks save
    await enter(tester, 'quick-map-local-body', 'not valid base64!!!');
    await tapSave(tester);
    expect(find.text('Enter valid Base64 data'), findsOneWidget);
    expect(find.byType(QuickMapLocalPage), findsOneWidget);

    // Valid Base64, but profiles.write fails -> stays open with draft preserved
    await enter(tester, 'quick-map-local-body', 'AQID');
    await tapSave(tester);
    expect(find.byType(QuickMapLocalPage), findsOneWidget);
    expect(find.text('Invalid rewrite rule'), findsOneWidget);
    expect(fieldText(tester, 'quick-map-local-body'), 'AQID');

    // Retry succeeds
    failWrite = false;
    await tapSave(tester);
    expect(find.byType(QuickMapLocalPage), findsNothing);
    final saved = jsonDecode(profileConfig) as Map<String, dynamic>;
    final rule = (saved['experimental']['http_rewrite']['map_local'] as List).single as Map<String, dynamic>;
    expect(rule['data_type'], 'base64');
    expect(rule['data'], 'AQID');
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile-based rule actions ask to select a profile first when none is selected', (tester) async {
    await mount(tester, selectedProfileId: -1);
    extra = (call) async => call.method == 'capture.query' ? httpQueryPage() : null;
    await open(tester, const RequestsPage());
    await chooseCardAction(tester, 'request:req-1', 'Map Local');
    expect(find.text('Select a profile first'), findsOneWidget);
    expect(find.byType(QuickMapLocalPage), findsNothing);
    expect(calls.where((call) => call.method == 'profiles.config' || call.method == 'profiles.write'), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
