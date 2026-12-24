import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/pages/route_rule_actions.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BoxController box;
  late StreamController<dynamic> events;
  late List<MethodCall> calls;
  late String profileConfig;
  late String profileRevision;
  Future<dynamic> Function(MethodCall)? extra;

  setUpAll(() async {
    final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
    await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
  });

  String sampleProfileJson() => jsonEncode({
    'inbounds': [
      {'type': 'tun', 'tag': 'tun-in'},
      {'type': 'mixed', 'tag': 'mixed-in'},
    ],
    'outbounds': [
      {'type': 'selector', 'tag': 'proxy'},
      {'type': 'direct', 'tag': 'direct'},
    ],
    'endpoints': [
      {'type': 'wireguard', 'tag': 'wg-ep'},
    ],
    'dns': {
      'servers': [
        {'type': 'https', 'tag': 'dns-remote'},
        {'type': 'local', 'tag': 'dns-local'},
      ],
    },
    'route': {
      'final': 'proxy',
      'rules': [
        {'action': 'sniff'},
        {'protocol': 'dns', 'action': 'hijack-dns'},
        {'ip_is_private': true, 'outbound': 'direct'},
      ],
    },
  });

  Future<void> mount(WidgetTester tester, {int selectedProfileId = 1, bool remote = false}) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    calls = [];
    profileConfig = sampleProfileJson();
    profileRevision = 'rev-1';
    var revisionCounter = 1;
    const channel = MethodChannel('test.route_rule_actions');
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
      final list = find
          .byWidgetPredicate((widget) => widget is ListView && widget.scrollDirection == Axis.vertical)
          .last;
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

  Future<void> choose(WidgetTester tester, String key, String option) async {
    final row = find.byKey(ValueKey(key));
    await reveal(tester, row);
    await tester.tap(row.hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text(option).last.hitTestable());
    await tester.pumpAndSettle();
  }

  String fieldText(WidgetTester tester, String key) => tester
      .widget<EditableText>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText)))
      .controller
      .text;

  Future<void> openDetailMenu(WidgetTester tester) async {
    final page = find.byType(RequestDetailPage).last;
    final bar = find.descendant(of: page, matching: find.byType(ScaffoldBar)).first;
    await tester.tap(find.descendant(of: bar, matching: find.byTooltip('More')));
    await tester.pumpAndSettle();
  }

  group('sing-box route rule helpers', () {
    test('suggestDomainSuffix handles standard TLDs, second-level public suffixes, and IPs', () {
      expect(suggestDomainSuffix('api.v2.example.com'), 'example.com');
      expect(suggestDomainSuffix('api.bbc.co.uk.'), 'bbc.co.uk');
      expect(suggestDomainSuffix('cdn.service.com.cn'), 'service.com.cn');
      expect(suggestDomainSuffix('example.com'), 'example.com');
      expect(suggestDomainSuffix('localhost'), 'localhost');
      expect(suggestDomainSuffix('1.1.1.1'), '');
      expect(suggestDomainSuffix('[2001:db8::1]'), '');
    });

    test('isValidIpOrCidr validates IPv4/IPv6 addresses and prefix bounds', () {
      expect(isValidIpOrCidr('1.1.1.1'), isTrue);
      expect(isValidIpOrCidr('10.0.0.0/8'), isTrue);
      expect(isValidIpOrCidr('1.1.1.1/32'), isTrue);
      expect(isValidIpOrCidr('2001:db8::1'), isTrue);
      expect(isValidIpOrCidr('2001:db8::/32'), isTrue);
      expect(isValidIpOrCidr('2001:db8::1/128'), isTrue);
      expect(isValidIpOrCidr('1.1.1.1/33'), isFalse);
      expect(isValidIpOrCidr('2001:db8::1/129'), isFalse);
      expect(isValidIpOrCidr('example.com'), isFalse);
      expect(isValidIpOrCidr('1.1.1.1/8/16'), isFalse);
    });

    test('parseRoutePorts splits sing-box port and port_range entries', () {
      final parsed = parseRoutePorts('80, 443, 80, 1000:2000, :1024');
      expect(parsed.error, isNull);
      expect(parsed.ports, [80, 443]);
      expect(parsed.portRanges, ['1000:2000', ':1024']);

      expect(parseRoutePorts('0').error, isNotNull);
      expect(parseRoutePorts('70000').error, isNotNull);
      expect(parseRoutePorts('2000:1000').error, isNotNull);
      expect(parseRoutePorts(':').error, isNotNull);
    });

    test('RouteRuleSeed extracts domain, IP CIDR, port, protocol, network, inbound, and package', () {
      final connSeed = RouteRuleSeed.fromConnection({
        'domain': 'API.Example.COM',
        'destination': '93.184.216.34:443',
        'network': 'tcp',
        'protocol': 'tls',
        'inbound': 'tun-in',
        'outbound': 'proxy',
        'process': {
          'packages': ['com.example.app'],
        },
      });
      expect(connSeed.domain, 'api.example.com');
      expect(connSeed.domainSuffix, 'example.com');
      expect(connSeed.ipCidr, '93.184.216.34/32');
      expect(connSeed.port, '443');
      expect(connSeed.network, 'tcp');
      expect(connSeed.protocol, 'tls');
      expect(connSeed.inbound, 'tun-in');
      expect(connSeed.packageName, 'com.example.app');
      expect(connSeed.defaultMatchType, RouteMatchType.domain);

      final ipOnlySeed = RouteRuleSeed.fromConnection({
        'destination': '[2001:db8::1]:53',
        'network': 'udp',
        'protocol': 'dns',
      });
      expect(ipOnlySeed.domain, '');
      expect(ipOnlySeed.ipCidr, '2001:db8::1/128');
      expect(ipOnlySeed.port, '53');
      expect(ipOnlySeed.defaultMatchType, RouteMatchType.ipCidr);

      final captureSeed = RouteRuleSeed.fromCapture(
        {'host': 'edge.service.co.uk:443', 'inbound': 'tun-in', 'packages': ['org.demo.browser']},
        {'url': 'https://edge.service.co.uk/api', 'protocol': 'HTTP/3.0'},
      );
      expect(captureSeed.domain, 'edge.service.co.uk');
      expect(captureSeed.domainSuffix, 'service.co.uk');
      expect(captureSeed.port, '443');
      expect(captureSeed.protocol, 'quic');
      expect(captureSeed.network, 'udp');
      expect(captureSeed.packageName, 'org.demo.browser');
    });

    test('computeRouteRuleInsertIndex skips leading sniff/hijack-dns/resolve preamble rules', () {
      final rules = <Object?>[
        {'action': 'sniff'},
        {'protocol': 'dns', 'action': 'hijack-dns'},
        {'action': 'resolve', 'server': 'dns-local'},
        {'ip_is_private': true, 'outbound': 'direct'},
      ];
      expect(computeRouteRuleInsertIndex(rules, RouteRulePosition.afterPreamble), 3);
      expect(computeRouteRuleInsertIndex(rules, RouteRulePosition.top), 0);
      expect(computeRouteRuleInsertIndex(rules, RouteRulePosition.bottom), 4);
      expect(
        computeRouteRuleInsertIndex(
          rules,
          RouteRulePosition.afterPreamble,
          action: RouteRuleActionType.sniff,
        ),
        0,
      );
    });

    test('buildSingBoxRouteRule produces schema-valid sing-box v1.15 rules for all actions', () {
      final routed = buildSingBoxRouteRule(
        matchType: RouteMatchType.domainSuffix,
        matchValue: 'Example.COM, sub.test.org',
        action: RouteRuleActionType.route,
        outbound: 'proxy',
        network: 'tcp',
        portInput: '443, 8000:8999',
        protocol: 'tls',
        inbound: 'tun-in',
        extraPackageName: 'com.example.app',
        invert: true,
      );
      expect(routed.error, isNull);
      expect(routed.rule, {
        'domain_suffix': ['example.com', 'sub.test.org'],
        'network': 'tcp',
        'port': 443,
        'port_range': '8000:8999',
        'protocol': 'tls',
        'inbound': 'tun-in',
        'package_name': 'com.example.app',
        'invert': true,
        'action': 'route',
        'outbound': 'proxy',
      });

      final rejectDefault = buildSingBoxRouteRule(
        matchType: RouteMatchType.domain,
        matchValue: 'ads.example.com',
        action: RouteRuleActionType.reject,
        rejectMethod: 'default',
        rejectNoDrop: true,
      );
      expect(rejectDefault.rule, {
        'domain': 'ads.example.com',
        'action': 'reject',
        'no_drop': true,
      });

      final rejectDrop = buildSingBoxRouteRule(
        matchType: RouteMatchType.ipCidr,
        matchValue: '198.51.100.1/32',
        action: RouteRuleActionType.reject,
        rejectMethod: 'drop',
        rejectNoDrop: true, // forbidden with method=drop in sing-box core
      );
      expect(rejectDrop.rule, {
        'ip_cidr': '198.51.100.1/32',
        'action': 'reject',
        'method': 'drop',
      });

      final bypass = buildSingBoxRouteRule(
        matchType: RouteMatchType.packageName,
        matchValue: 'com.bank.app',
        action: RouteRuleActionType.bypass,
      );
      expect(bypass.rule, {
        'package_name': 'com.bank.app',
        'action': 'bypass',
      });

      const exitRef = {'tag': 'ts', 'exit_node': 'edge'};
      final exitBypass = buildSingBoxRouteRule(
        matchType: RouteMatchType.domain,
        matchValue: 'example.org',
        action: RouteRuleActionType.bypass,
        outbound: exitRef,
      );
      expect(exitBypass.rule?['outbound'], exitRef);

      final hijack = buildSingBoxRouteRule(
        matchType: RouteMatchType.domain,
        matchValue: 'dns.example.com',
        action: RouteRuleActionType.hijackDns,
      );
      expect(hijack.rule, {
        'domain': 'dns.example.com',
        'action': 'hijack-dns',
      });

      final resolve = buildSingBoxRouteRule(
        matchType: RouteMatchType.domainSuffix,
        matchValue: 'corp.internal',
        action: RouteRuleActionType.resolve,
        dnsServer: 'dns-local',
        resolveStrategy: 'prefer_ipv4',
      );
      expect(resolve.rule, {
        'domain_suffix': 'corp.internal',
        'action': 'resolve',
        'server': 'dns-local',
        'strategy': 'prefer_ipv4',
      });

      expect(
        buildSingBoxRouteRule(
          matchType: RouteMatchType.domainRegex,
          matchValue: '[invalid(',
          action: RouteRuleActionType.reject,
        ).error,
        isNotNull,
      );
      expect(
        buildSingBoxRouteRule(
          matchType: RouteMatchType.domain,
          matchValue: 'example.com',
          action: RouteRuleActionType.route,
          outbound: '',
        ).error,
        'Select an outbound',
      );
    });

    test('routeRuleAlreadyExists matches equivalent scalar/list and implicit route actions', () {
      final existing = <Object?>[
        {'domain': ['api.example.com'], 'outbound': 'proxy'},
        {'domain': 'ads.example.com', 'action': 'reject'},
      ];
      expect(
        routeRuleAlreadyExists(existing, {
          'domain': 'api.example.com',
          'action': 'route',
          'outbound': 'proxy',
        }),
        isTrue,
      );
      expect(
        routeRuleAlreadyExists(existing, {
          'domain': 'ads.example.com',
          'action': 'reject',
          'method': 'default',
        }),
        isTrue,
      );
      expect(
        routeRuleAlreadyExists(existing, {
          'domain': 'api.example.com',
          'action': 'route',
          'outbound': 'direct',
        }),
        isFalse,
      );
    });
  });

  group('RequestsPage & RequestDetailPage routing rule actions', () {
    testWidgets('quick route keeps the default peer and can select the plain endpoint separately', (tester) async {
      await mount(tester);
      const reference = {'tag': 'wg-ep', 'peer': 'blue'};
      final profile = jsonDecode(profileConfig) as Json;
      profile['route']['final'] = reference;
      profileConfig = jsonEncode(profile);

      for (final plain in [false, true]) {
        unawaited(createRouteRuleFromSeed(
          tester.element(find.byType(HomePage)),
          box,
          const RouteRuleSeed(domain: 'example.org', domainSuffix: 'example.org'),
        ));
        await tester.pumpAndSettle();
        expect(find.byType(QuickRouteRulePage), findsOneWidget);
        if (plain) await choose(tester, 'quick-route-rule-outbound', 'wg-ep');
        await tester.tap(find.byTooltip('Save').last);
        await tester.pumpAndSettle();
        expect(find.byType(QuickRouteRulePage), findsNothing);
        final route = jsonDecode(profileConfig)['route'];
        expect(route['final'], reference);
        expect(route['rules'][2]['outbound'], plain ? 'wg-ep' : reference);
        if (plain) expect(route['rules'][3]['outbound'], reference);
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('long-pressing request and IP-only connection cards adds rules into route.rules', (tester) async {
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
            'id': 'conn-ip',
            'displayDestination': '1.1.1.1:443',
            'destination': '1.1.1.1:443',
            'network': 'tcp',
            'createdAt': 2,
            'outbound': 'proxy',
          },
        ],
      });
      await tester.pumpAndSettle();
      await open(tester, const RequestsPage());

      // Long-press HTTP request card -> Add routing rule (defaults to domain + route: proxy after preamble)
      await tester.longPress(find.byKey(const ValueKey('request:req-1')));
      await tester.pumpAndSettle();
      expect(find.text('Add routing rule'), findsOneWidget);
      expect(find.text('Add to MITM'), findsOneWidget);
      await tester.tap(find.text('Add routing rule').last);
      await tester.pumpAndSettle();

      expect(find.byType(QuickRouteRulePage), findsOneWidget);
      await reveal(tester, find.byKey(const ValueKey('quick-route-rule-preview')));
      expect(find.byKey(const ValueKey('quick-route-rule-preview')), findsOneWidget);
      await tester.tap(find.byTooltip('Save').last);
      await tester.pumpAndSettle();

      expect(find.byType(QuickRouteRulePage), findsNothing);
      expect(find.text('Routing rule added'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      var saved = jsonDecode(profileConfig) as Map<String, dynamic>;
      var rules = saved['route']['rules'] as List;
      expect(rules.length, 4);
      expect(rules[0], {'action': 'sniff'});
      expect(rules[1], {'protocol': 'dns', 'action': 'hijack-dns'});
      expect(rules[2], {
        'domain': 'api.example.com',
        'action': 'route',
        'outbound': 'proxy',
      });
      expect(rules[3], {'ip_is_private': true, 'outbound': 'direct'});

      // Long-press IP-only connection card -> offers Add routing rule and Add to MITM without HTTP-only actions
      await tester.longPress(find.byKey(const ValueKey('connection:conn-ip')));
      await tester.pumpAndSettle();
      expect(find.text('Add routing rule'), findsOneWidget);
      expect(find.text('Add to MITM'), findsOneWidget);
      expect(find.text('Add breakpoint'), findsNothing);
      await tester.tap(find.text('Add routing rule').last);
      await tester.pumpAndSettle();

      expect(find.byType(QuickRouteRulePage), findsOneWidget);
      expect(fieldText(tester, 'quick-route-rule-value'), '1.1.1.1/32');

      // Switch action to Reject -> Drop
      await choose(tester, 'quick-route-rule-action', 'Reject');
      await choose(tester, 'quick-route-rule-reject-method', 'Drop');

      await tester.tap(find.byTooltip('Save').last);
      await tester.pumpAndSettle();
      expect(find.byType(QuickRouteRulePage), findsNothing);

      saved = jsonDecode(profileConfig) as Map<String, dynamic>;
      rules = saved['route']['rules'] as List;
      expect(rules.length, 5);
      expect(rules[2], {
        'ip_cidr': '1.1.1.1/32',
        'action': 'reject',
        'method': 'drop',
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('switching match type updates prefilled value and detects duplicate rules', (tester) async {
      await mount(tester);
      unawaited(createRouteRuleFromSeed(
        tester.element(find.byType(HomePage)),
        box,
        RouteRuleSeed.fromConnection({
          'domain': 'sub.service.example.org',
          'destination': '203.0.113.10:443',
          'network': 'tcp',
          'protocol': 'tls',
          'process': {'packages': ['com.demo.client']},
        }),
      ));
      await tester.pumpAndSettle();

      // Switch match type to Domain suffix -> auto-fills example.org
      await choose(tester, 'quick-route-rule-match-type', 'Domain suffix');
      expect(fieldText(tester, 'quick-route-rule-value'), 'example.org');

      await tester.tap(find.byTooltip('Save').last);
      await tester.pumpAndSettle();
      expect(find.byType(QuickRouteRulePage), findsNothing);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      // Re-open with same rule -> duplicate error keeps form open without writing
      final writesBefore = calls.where((c) => c.method == 'profiles.write').length;
      unawaited(createRouteRuleFromSeed(
        tester.element(find.byType(HomePage)),
        box,
        const RouteRuleSeed(domain: 'example.org', domainSuffix: 'example.org'),
      ));
      await tester.pumpAndSettle();
      await choose(tester, 'quick-route-rule-match-type', 'Domain suffix');
      await tester.tap(find.byTooltip('Save').last);
      await tester.pumpAndSettle();

      expect(find.byType(QuickRouteRulePage), findsOneWidget);
      expect(find.text('Routing rule already exists'), findsOneWidget);
      expect(calls.where((c) => c.method == 'profiles.write').length, writesBefore);
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps form draft open when profiles.write fails', (tester) async {
      await mount(tester);
      extra = (call) async {
        if (call.method == 'profiles.write') {
          throw PlatformException(code: 'INVALID_CONFIG', message: 'checkConfig failed');
        }
        return null;
      };
      unawaited(createRouteRuleFromSeed(
        tester.element(find.byType(HomePage)),
        box,
        const RouteRuleSeed(domain: 'fail.example.com', domainSuffix: 'example.com'),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Save').last);
      await tester.pumpAndSettle();
      expect(find.byType(QuickRouteRulePage), findsOneWidget);
      expect(find.textContaining('checkConfig failed'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows message when no profile is selected', (tester) async {
      await mount(tester, selectedProfileId: 0);
      await createRouteRuleFromSeed(
        tester.element(find.byType(HomePage)),
        box,
        const RouteRuleSeed(domain: 'example.com', domainSuffix: 'example.com'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(QuickRouteRulePage), findsNothing);
      expect(find.text('Select a profile first'), findsOneWidget);
      expect(calls.where((c) => c.method == 'profiles.config'), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('hides long-press menu in remote session', (tester) async {
      await mount(tester, remote: true);
      events.add({
        'type': 'connections',
        'value': [
          {
            'id': 'remote-conn',
            'displayDestination': 'remote.example.com:443',
            'destination': 'remote.example.com:443',
            'network': 'tcp',
            'createdAt': 2,
            'outbound': 'proxy',
          },
        ],
      });
      await tester.pumpAndSettle();
      await open(tester, const RequestsPage());
      await tester.longPress(find.byKey(const ValueKey('connection:remote-conn')));
      await tester.pumpAndSettle();
      expect(find.text('Add routing rule'), findsNothing);
      expect(find.text('Add to MITM'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('RequestDetailPage connection menu omits Add routing rule', (tester) async {
      await mount(tester);
      const conn = <String, dynamic>{
        'id': 'conn-detail',
        'domain': 'detail.example.net',
        'displayDestination': 'detail.example.net:443',
        'destination': '198.51.100.2:443',
        'network': 'tcp',
        'protocol': 'tls',
        'createdAt': 10,
        'outbound': 'direct',
      };
      events.add({'type': 'connections', 'value': [conn]});
      await tester.pumpAndSettle();
      await open(tester, const RequestDetailPage(connection: conn));

      await openDetailMenu(tester);
      expect(find.text('Add routing rule'), findsNothing);
      expect(find.text('Test route match'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
