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

  testWidgets('dismissal cancels only the full current challenge target', (tester) async {
    await mount(tester, const AuthenticationPage(challenge: {'target': target, 'form': {'fields': []}}));
    Navigator.pop(tester.element(find.byType(AuthenticationPage)));
    await tester.pumpAndSettle();
    expect(calls.singleWhere((call) => call.$1 == 'tools.vpn.cancel').$2, {'target': target});
    expect(calls.where((call) => call.$1 == 'tools.vpn.submit'), isEmpty);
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
