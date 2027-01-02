import 'dart:async';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/authentication.dart';
import 'package:b_box_ui/pages/endpoints.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const target = {'endpointType': 'openconnect', 'endpointTag': 'work-vpn', 'challengeId': 'opaque-id'};

void main() {
  final calls = <(String, Json)>[];
  late StreamController<dynamic> events;
  late BoxController box;

  Future<void> mount(WidgetTester tester, Widget page, {Json tools = const {}}) async {
    calls.clear();
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    addTearDown(tester.view.reset);
    const channel = MethodChannel('test.vpn_authentication');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments is Map ? Map<String, dynamic>.from(call.arguments as Map) : <String, dynamic>{};
      calls.add((call.method, args));
      if (call.method == 'ready') return {
        'version': 'test', 'coreVersion': 'test', 'preferences': {'theme': 'light'},
        'profiles': [{'id': 1, 'name': 'Default'}],
        'dashboard': {'status': 'Started', 'selectedProfileId': 1}, 'tools': tools,
      };
      return null;
    });
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: channel, events: events.stream);
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    openPage(tester.element(find.byType(HomePage, skipOffstage: false)), page);
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
  }

  testWidgets('unified VPN form sends exact target and values without cancellation after success', (tester) async {
    await mount(tester, const AuthenticationPage(challenge: {
      'target': target, 'message': 'Sign in to Work',
      'form': {'fields': [
        {'submissionKey': 'user', 'name': 'user', 'label': 'Username', 'kind': 'text', 'value': 'initial'},
        {'submissionKey': 'pass', 'name': 'pass', 'label': 'Password', 'kind': 'password', 'value': ''},
        {'submissionKey': 'realm', 'name': 'realm', 'label': 'Realm', 'kind': 'select', 'value': 'staff',
          'options': [{'value': 'staff', 'label': 'Staff'}]},
      ]},
    }));
    await tester.enterText(find.byType(TextField).at(0), 'alice');
    await tester.enterText(find.byType(TextField).at(1), 'new-secret');
    await tester.ensureVisible(find.text('Submit'));
    await tester.tap(find.text('Submit'));
    await tester.pumpAndSettle();
    final submit = calls.singleWhere((call) => call.$1 == 'tools.vpn.submit');
    expect(submit.$2, {'target': target, 'values': {'user': 'alice', 'pass': 'new-secret', 'realm': 'staff'}});
    expect(calls.where((call) => call.$1 == 'tools.vpn.cancel'), isEmpty);
    expect(find.byType(AuthenticationPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty challenge form continues and preserves opaque identity', (tester) async {
    const opaqueTarget = {'endpointType': 'ikev2', 'endpointTag': 'office', 'challengeId': '42'};
    await mount(tester, const AuthenticationPage(challenge: {'target': opaqueTarget, 'form': {'fields': []}}));
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(calls.singleWhere((call) => call.$1 == 'tools.vpn.submit').$2,
      {'target': opaqueTarget, 'values': <String, String>{}});
  });

  testWidgets('dismissal leaves the VPN challenge available', (tester) async {
    await mount(tester, const AuthenticationPage(challenge: {'target': target, 'form': {'fields': []}}));
    Navigator.pop(tester.element(find.byType(AuthenticationPage)));
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.$1 == 'tools.vpn.cancel'), isEmpty);
    expect(calls.where((call) => call.$1 == 'tools.vpn.submit'), isEmpty);
  });

  testWidgets('VPN links expire individually and device-code requests use the current identity', (tester) async {
    await mount(tester, const EndpointPage(kind: 'vpn', tag: 'work-vpn'), tools: {
      'vpn': [
        {'endpointTag': 'work-vpn', 'endpointType': 'openconnect', 'protocolName': 'OpenConnect',
          'stateText': 'Signing in', 'authChallenge': {
            'target': target, 'links': {
              'urls': [
                {'url': 'https://login.test/old', 'deadline': 1, 'code': 'OLD'},
                {'url': 'https://login.test/new', 'code': 'CODE-42'},
              ],
              'canRequestDeviceCode': true,
            },
          },
        },
      ],
    });
    expect(find.text('Expired'), findsOneWidget);
    expect(find.text('OLD'), findsNothing);
    expect(find.text('CODE-42'), findsOneWidget);
    expect(tester.widget<QrCodeView>(find.byType(QrCodeView)).data, 'https://login.test/new');
    await tester.tap(find.text('Open verification page'));
    await tester.pumpAndSettle();
    expect(calls.singleWhere((call) => call.$1 == 'url.open').$2, {'url': 'https://login.test/new'});
    await tester.ensureVisible(find.text('Request device code'));
    await tester.tap(find.text('Request device code'));
    await tester.pumpAndSettle();
    expect(calls.singleWhere((call) => call.$1 == 'tools.vpn.requestDeviceCode').$2, {'target': target});
  });

  testWidgets('remote local-only login links cannot launch on this device', (tester) async {
    await mount(tester, const BoxPage(title: 'VPN', children: [
      AuthURL(url: 'https://login.test/local', local: true),
    ]));
    events.add({'type': 'dashboard', 'value': {'remote': 'Office', 'remoteId': 9, 'remoteConnected': true}});
    await tester.pumpAndSettle();
    expect(find.text('Local sign-in link'), findsOneWidget);
    expect(find.text('Open sign-in page'), findsNothing);
    expect(find.byType(QrCodeView), findsNothing);
    expect(calls.where((call) => call.$1 == 'url.open'), isEmpty);
  });

  testWidgets('NetBird scopes watches and network changes to one endpoint, owner and token', (tester) async {
    const status = {'endpointType': 'netbird', 'endpointTag': 'office', 'protocolName': 'NetBird', 'stateText': 'Connected'};
    await mount(tester, const EndpointPage(kind: 'vpn', tag: 'office', endpointType: 'netbird', session: 0), tools: {
      'vpn': [status],
    });
    final watch = calls.singleWhere((call) => call.$1 == 'netbird.watch').$2;
    expect(watch['remoteId'], 0);
    expect(watch['endpoint'], 'office');
    final detail = {
      ...watch, 'token': 7, 'status': status,
      'localPeer': {'publicKey': 'self', 'name': 'android', 'addresses': ['100.64.0.2']},
      'networks': [{'id': 'office-net', 'routes': ['192.0.2.0/24'], 'enabled': false}],
      'exitNodes': ['wan'], 'exitNode': {'mode': 'default'},
      'peers': [{'publicKey': 'peer', 'name': 'laptop', 'connection': 'connected', 'addresses': ['100.64.0.1']}],
    };
    events.add({'type': 'netbird', 'value': {...detail, 'owner': -1}});
    await tester.pumpAndSettle();
    expect(find.text('office-net'), findsNothing);
    events.add({'type': 'netbird', 'value': detail});
    await tester.pumpAndSettle();
    expect(find.text('Exit node'), findsOneWidget);
    expect(find.text('laptop'), findsOneWidget);
    await tester.tap(find.text('office-net'));
    await tester.pumpAndSettle();
    expect(calls.singleWhere((call) => call.$1 == 'netbird.network').$2,
        {...watch, 'token': 7, 'id': 'office-net', 'enabled': true});
    events.add({'type': 'dashboard', 'value': {'remote': 'Office', 'remoteId': 9, 'remoteConnected': true}});
    await tester.pumpAndSettle();
    expect(find.text('office-net'), findsNothing);
    expect(calls.singleWhere((call) => call.$1 == 'netbird.unwatch').$2, watch);
  });

  testWidgets('Tailscale disables peer actions offline and hides the peer when stopped', (tester) async {
    Json tools(String state, bool online) => {
      'tailscale': [
        {'endpointTag': 'mesh', 'backendState': state, 'canShareFiles': true, 'userGroups': [
          {'peers': [
            {'id': 'pc', 'online': online, 'canReceiveFiles': true, 'sshHostKeys': ['key'], 'tailscaleIPs': ['100.64.1.2']},
          ]},
        ]},
      ],
    };
    await mount(tester, const PeerPage(endpoint: 'mesh', id: 'pc'), tools: tools('Running', true));
    for (final action in ['Ping', 'SSH', 'Send file']) {
      expect(find.text(action), findsOneWidget);
    }
    events.add({'type': 'tools', 'value': tools('Running', false)});
    await tester.pumpAndSettle();
    for (final action in ['Ping', 'SSH', 'Send file']) {
      expect(find.text(action), findsNothing);
    }
    events.add({'type': 'tools', 'value': tools('Stopped', true)});
    await tester.pumpAndSettle();
    expect(find.text('Peer disconnected'), findsOneWidget);
  });

  testWidgets('static USB/IP endpoint hides device-sharing controls', (tester) async {
    await mount(tester, const EndpointPage(kind: 'usbip', tag: 'static'), tools: {
      'usbip': [{'serverTag': 'static', 'canShareDevices': false, 'devices': []}],
    });
    expect(find.text('Attach USB device'), findsNothing);
    expect(find.byType(UsbPicker), findsNothing);
  });

  testWidgets('share-capable USB/IP endpoint keeps device-sharing controls', (tester) async {
    await mount(tester, const EndpointPage(kind: 'usbip', tag: 'dynamic'), tools: {
      'usbip': [{'serverTag': 'dynamic', 'canShareDevices': true, 'devices': []}],
    });
    expect(find.text('Attach USB device'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('manual browser response submits required cookies and headers with exact target', (tester) async {
    await mount(tester, const VPNBrowserResponsePage(target: target, browser: {
      'cookies': {'finalURL': 'https://vpn.example/callback', 'names': ['session']},
      'headers': {'required': ['X-VPN-Token'], 'alternatives': ['X-VPN-Token', 'X-Other-Token']},
    }));
    await tester.enterText(find.byType(TextField).at(1), 'cookie-value');
    await tester.enterText(find.byType(TextField).at(2), 'header-value');
    await tester.ensureVisible(find.text('Submit'));
    await tester.tap(find.text('Submit'));
    await tester.pumpAndSettle();
    expect(calls.singleWhere((call) => call.$1 == 'tools.vpn.browser').$2, {
      'target': target, 'finalURL': 'https://vpn.example/callback',
      'cookies': [{'name': 'session', 'value': 'cookie-value'}],
      'headers': [{'name': 'X-VPN-Token', 'values': ['header-value']}],
    });
    expect(find.byType(VPNBrowserResponsePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('browser completion matches type, endpoint and opaque challenge identity', () {
    expect(sameVPNTarget(target, Map<String, dynamic>.from(target)), isTrue);
    for (final changed in [
      {...target, 'endpointType': 'openvpn'}, {...target, 'endpointTag': 'other'},
      {...target, 'challengeId': 'new-id'}, <String, dynamic>{},
    ]) {
      expect(sameVPNTarget(changed, target), isFalse);
    }
  });
}
