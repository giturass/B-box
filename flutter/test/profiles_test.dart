import 'dart:async';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:b_box_ui/components/profile_card.dart';
import 'package:b_box_ui/components/form.dart';
import 'package:b_box_ui/components/proxy_card.dart';
import 'package:b_box_ui/components/proxy_list.dart';
import 'package:b_box_ui/components/page_switcher.dart';
import 'package:b_box_ui/pages/nodes.dart';
import 'package:b_box_ui/pages/profiles.dart';
import 'package:b_box_ui/pages/profile_details.dart';
import 'package:b_box_ui/pages/profile_editor.dart';
import 'package:b_box_ui/pages/subscriptions.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

const _remote = {'id': 1, 'name': 'Remote A', 'remote': true,
  'url': 'https://example.org/config.json', 'autoUpdate': true, 'interval': 120, 'updatedAt': 1700000000000};
const _local = {'id': 2, 'name': 'Local B', 'remote': false};
const _default = {'id': 3, 'name': 'Profile file', 'remote': false, 'default': true};

class _DeniedCamera extends MobileScannerPlatform {
  @override
  Stream<BarcodeCapture?> get barcodesStream => const Stream.empty();

  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();

  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();

  @override
  Future<MobileScannerViewAttributes> start(StartOptions startOptions) async {
    throw const MobileScannerException(errorCode: MobileScannerErrorCode.permissionDenied);
  }

  @override
  Future<void> dispose() async {}
}

Future<BoxController> _mount(WidgetTester tester, {List<Json> profiles = const [_remote, _local],
  int selected = 1, bool remoteSession = false, StreamController<dynamic>? eventController,
  Json dashboard = const {}, Json preferences = const {}, Json nodes = const {},
  Size size = const Size(360, 800),
  Future<dynamic> Function(MethodCall)? handler}) async {
  tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
  addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  const channel = MethodChannel('test.profiles');
  final events = eventController ?? StreamController<dynamic>.broadcast();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'ready' ? {
    'version': 'test', 'coreVersion': 'test', 'profiles': profiles,
    'preferences': preferences, 'nodes': nodes,
    'dashboard': {'status': 'Stopped', 'selectedProfileId': selected,
      if (remoteSession) ...{'remote': 'Server', 'remoteConnected': true}, ...dashboard},
  } : await handler?.call(call));
  final box = BoxController(channel: channel, events: events.stream);
  await tester.pumpWidget(BoxApp(controller: box));
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    await events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });
  return box;
}

Future<void> _profiles(WidgetTester tester) async {
  final sidebar = find.byType(NavigationSidebar);
  final target = sidebar.evaluate().isEmpty ? find.text('Profiles').last
    : find.descendant(of: sidebar, matching: find.byKey(const ValueKey('Profiles')));
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();
  expect(tester.widget<PageSwitcher>(find.byType(PageSwitcher)).index, 1);
}

Future<void> _toggleProfileSelector(WidgetTester tester) async {
  final header = find.byKey(const ValueKey('profile-selector-header'));
  expect(header.hitTestable(), findsOneWidget);
  await tester.tap(header);
  await tester.pumpAndSettle();
}

Future<void> _revealSwitchProfile(WidgetTester tester) async {
  final tooltip = find.byWidgetPredicate((widget) => widget is Tooltip && widget.message == 'Switch profile');
  final button = find.descendant(of: tooltip, matching: find.byType(IconButton));
  expect(button, findsOneWidget);
  await Scrollable.ensureVisible(tester.element(button), alignment: .5);
  await tester.pumpAndSettle();
}

Future<void> _setSubscriptionInterval(WidgetTester tester, String value) async {
  final form = find.byType(SubscriptionForm);
  final interval = find.descendant(of: form,
    matching: find.byWidgetPredicate((widget) => widget is FormRow && widget.title == 'Update interval'));
  await tester.scrollUntilVisible(interval, 200,
    scrollable: find.descendant(of: form, matching: find.byType(Scrollable)).first);
  await tester.pumpAndSettle();
  expect(interval.hitTestable(), findsOneWidget);
  await tester.enterText(find.descendant(of: interval, matching: find.byType(TextFormField)), value);
}

void main() {
  test('compact update ages preserve unknown values and reference thresholds', () {
    final now = DateTime.utc(2026, 10, 29, 12);
    for (final (age, en, zh) in [
      (const Duration(seconds: 59), 'Just now', '刚刚'),
      (const Duration(minutes: 1), '1m ago', '1 分钟前'),
      (const Duration(hours: 1), '1h ago', '1 小时前'),
      (const Duration(days: 1), '1d ago', '1 天前'),
      (const Duration(days: 30), '1mo ago', '1 个月前'),
      (const Duration(days: 365), '1y ago', '1 年前'),
    ]) {
      final updated = now.subtract(age).millisecondsSinceEpoch;
      expect(profileUpdateLabel(updated, now, chinese: false), en);
      expect(profileUpdateLabel(updated, now, chinese: true), zh);
    }
    expect(profileUpdateLabel(0, now, chinese: false), 'Unknown');
    expect(profileUpdateLabel(null, now, chinese: true), '未知');
    expect(profileUpdateLabel(now.add(const Duration(days: 1)).millisecondsSinceEpoch, now, chinese: false), 'Just now');
  });

  testWidgets('empty state opens the add menu and canceled file import stays on profiles', (tester) async {
    final calls = <String>[];
    await _mount(tester, profiles: [], handler: (call) async { calls.add(call.method); return null; });
    await _profiles(tester);
    await tester.tap(find.text('Add profile').last);
    await tester.pumpAndSettle();
    expect(find.byType(AddProfilePage), findsNothing);
    for (final label in ['Scan QR code', 'File', 'Import from URL', 'Clipboard', 'New profile', 'New node']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Node subscription'), findsNothing);
    await tester.tap(find.text('File'));
    await tester.pumpAndSettle();
    expect(calls.where((method) => method == 'profiles.importFile'), hasLength(1));
    expect(find.byType(ProfileForm), findsNothing);
    expect(calls, isNot(contains('profiles.save')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('new profile requires a name and opens its blank file for revisioned editing', (tester) async {
    final calls = <MethodCall>[];
    final box = await _mount(tester, handler: (call) async {
      calls.add(call);
      return switch (call.method) {
        'profiles.save' => 41,
        'profiles.config' => {'content': '{}', 'revision': 'created-r'},
        'profiles.write' => {'revision': 'edited-r'},
        _ => null,
      };
    });
    await _profiles(tester);
    await tester.tap(find.byTooltip('Add profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New profile'));
    await tester.pumpAndSettle();
    final form = find.byType(ProfileForm);
    final name = find.descendant(of: form, matching: find.byType(TextFormField));
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(find.text('Name: Required'), findsOneWidget);
    await tester.enterText(name, '   ');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'profiles.save'), isEmpty);
    expect(find.byType(ProfileEditor), findsNothing);
    await tester.enterText(name, '  Blank profile  ');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(json(calls.singleWhere((call) => call.method == 'profiles.save').arguments), {
      'name': 'Blank profile', 'url': '', 'content': '{}', 'autoUpdate': false, 'interval': 60,
    });
    expect(json(calls.singleWhere((call) => call.method == 'profiles.config').arguments), {'id': 41});
    expect(tester.widget<ProfileEditor>(find.byType(ProfileEditor)).profile, {
      'id': 41, 'name': 'Blank profile', 'remote': false,
    });
    // Creation uses the returned ID even before any profile-list or selection event arrives.
    expect(box.selectedProfileId, 1);
    expect(box.profiles.map((profile) => profile['id']), [1, 2]);
    expect(form, findsNothing);
    final editor = find.descendant(of: find.byType(ProfileEditor), matching: find.byType(TextField));
    expect(tester.widget<TextField>(editor).controller!.text, '{}');
    const content = '{"log":{"level":"debug"}}';
    await tester.enterText(editor, content);
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(json(calls.singleWhere((call) => call.method == 'profiles.write').arguments), {
      'id': 41, 'content': content, 'revision': 'created-r',
    });
    await tester.tap(find.byTooltip('Back').last);
    await tester.pumpAndSettle();
    expect(find.byType(ProfileEditor), findsNothing);
    expect(form, findsNothing);
    expect(tester.widget<PageSwitcher>(find.byType(PageSwitcher)).index, 1);
    expect(calls.where((call) => call.method == 'profiles.save'), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('add profile page opens a created blank file and returns without the name form', (tester) async {
    final calls = <MethodCall>[];
    await _mount(tester, handler: (call) async {
      calls.add(call);
      return switch (call.method) {
        'profiles.save' => 42,
        'profiles.config' => {'content': '{}', 'revision': 'fallback-r'},
        _ => null,
      };
    });
    openPage(tester.element(find.byType(HomePage)), const AddProfilePage());
    await tester.pumpAndSettle();
    await tester.tap(find.text('New profile'));
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(of: find.byType(ProfileForm), matching: find.byType(TextFormField)), 'Another file');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(json(calls.singleWhere((call) => call.method == 'profiles.save').arguments), {
      'name': 'Another file', 'url': '', 'content': '{}', 'autoUpdate': false, 'interval': 60,
    });
    expect(json(calls.singleWhere((call) => call.method == 'profiles.config').arguments), {'id': 42});
    expect(find.byType(ProfileEditor), findsOneWidget);
    expect(find.byType(ProfileForm), findsNothing);
    await tester.tap(find.byTooltip('Back').last);
    await tester.pumpAndSettle();
    expect(find.byType(AddProfilePage), findsOneWidget);
    expect(find.byType(ProfileEditor), findsNothing);
    expect(find.byType(ProfileForm), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed new profile creation retains the name for retry and opens no editor', (tester) async {
    final saves = <Json>[], reads = <Json>[];
    var fail = true;
    final box = await _mount(tester, handler: (call) async {
      if (call.method == 'profiles.save') {
        saves.add(json(call.arguments));
        if (fail) throw PlatformException(code: 'save', message: 'Could not create profile');
        return 43;
      }
      if (call.method == 'profiles.config') {
        reads.add(json(call.arguments));
        return {'content': '{}', 'revision': 'retry-r'};
      }
      return null;
    });
    final messages = <String>[];
    final listener = box.messages.stream.listen(messages.add);
    addTearDown(listener.cancel);
    await _profiles(tester);
    await tester.tap(find.byTooltip('Add profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New profile'));
    await tester.pumpAndSettle();
    final name = find.descendant(of: find.byType(ProfileForm), matching: find.byType(TextFormField));
    await tester.enterText(name, 'Retry draft');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(messages, ['Could not create profile']);
    expect(tester.widget<TextFormField>(name).controller!.text, 'Retry draft');
    expect(find.byType(ProfileEditor), findsNothing);
    expect(reads, isEmpty);
    fail = false;
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(saves, List.filled(2, {
      'name': 'Retry draft', 'url': '', 'content': '{}', 'autoUpdate': false, 'interval': 60,
    }));
    expect(reads, [{'id': 43}]);
    expect(find.byType(ProfileForm), findsNothing);
    expect(find.byType(ProfileEditor), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('new profile creation blocks repeated confirmation and dismissal while saving', (tester) async {
    final pending = Completer<int>();
    final saves = <Json>[];
    await _mount(tester, handler: (call) async {
      if (call.method == 'profiles.save') {
        saves.add(json(call.arguments));
        return pending.future;
      }
      if (call.method == 'profiles.config') return {'content': '{}', 'revision': 'pending-r'};
      return null;
    });
    await _profiles(tester);
    await tester.tap(find.byTooltip('Add profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New profile'));
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(of: find.byType(ProfileForm), matching: find.byType(TextFormField)), 'One file');
    final save = find.byTooltip('Save').last;
    await tester.tap(save);
    await tester.tap(save);
    await tester.pump();
    expect(saves, hasLength(1));
    expect(tester.widget<FormPage>(find.descendant(of: find.byType(ProfileForm), matching: find.byType(FormPage))).saving, isTrue);
    expect(find.byType(ProfileEditor), findsNothing);
    await tester.tap(find.byTooltip('Close').last);
    await tester.pump();
    expect(find.byType(ProfileForm), findsOneWidget);
    await SheetDismissScope.of(tester.element(find.byType(ProfileForm)))!.value!();
    await tester.pump();
    expect(find.byType(ProfileForm), findsOneWidget);
    expect(find.text('Discard changes?'), findsNothing);
    pending.complete(44);
    await tester.pumpAndSettle();
    expect(saves, hasLength(1));
    expect(tester.widget<ProfileEditor>(find.byType(ProfileEditor)).profile['id'], 44);
    expect(find.byType(ProfileForm), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('canceling the new profile name form creates no file or editor', (tester) async {
    final calls = <String>[];
    await _mount(tester, handler: (call) async { calls.add(call.method); return null; });
    await _profiles(tester);
    await tester.tap(find.byTooltip('Add profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New profile'));
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(of: find.byType(ProfileForm), matching: find.byType(TextFormField)), 'Canceled draft');
    await tester.tap(find.byTooltip('Close').last);
    await tester.pumpAndSettle();
    expect(find.byType(ProfileForm), findsNothing);
    expect(find.byType(ProfileEditor), findsNothing);
    expect(calls, isNot(contains('profiles.save')));
    expect(calls, isNot(contains('profiles.config')));
    expect(tester.widget<PageSwitcher>(find.byType(PageSwitcher)).index, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('QR images open the existing import preview even when camera access is denied', (tester) async {
    final platform = MobileScannerPlatform.instance;
    MobileScannerPlatform.instance = _DeniedCamera();
    addTearDown(() => MobileScannerPlatform.instance = platform);
    final cancelledPick = Completer<List<String>?>();
    final calls = <String>[];
    final scanned = <String>[];
    const url = 'https://example.org/nodes';
    const unrelated = 'Unrelated text';
    var picks = 0;
    await _mount(tester, profiles: [_default], selected: 3,
      nodes: {'profileId': 3, 'profileRevision': 'default-r', 'nodes': []}, handler: (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'profiles.scan.image':
            return switch (++picks) {
              1 => await cancelledPick.future,
              2 => <String>[],
              _ => [unrelated, url],
            };
          case 'profiles.scan':
            final text = json(call.arguments)['text'] as String;
            scanned.add(text);
            return {'text': text};
          case 'profiles.decodeIntent':
            expect(json(call.arguments)['uri'], url);
            return {'name': 'Image subscription', 'url': url};
          case 'config.check':
            throw PlatformException(code: 'invalid_config', message: 'Invalid configuration');
        }
        return null;
      },
    );
    await _profiles(tester);
    await tester.tap(find.byTooltip('Add profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Scan QR code'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);

    final scanImage = find.text('Scan from image');
    final noCode = find.text('No QR code found in the image');
    await tester.tap(scanImage);
    await tester.pumpAndSettle();
    expect(find.text('Reading image…'), findsOneWidget);
    cancelledPick.complete(null);
    await tester.pumpAndSettle();
    expect(scanImage, findsOneWidget);
    expect(noCode, findsNothing);

    await tester.tap(scanImage);
    await tester.pumpAndSettle();
    expect(noCode, findsOneWidget);
    expect(scanned, isEmpty);

    await tester.tap(scanImage);
    await tester.pumpAndSettle();
    expect(scanned, [unrelated, url]);
    expect(find.byType(ScanPage), findsNothing);
    final preview = tester.widget<SubscriptionForm>(find.byType(SubscriptionForm));
    expect(preview.profileId, 3);
    expect(preview.initial['url'], url);
    expect(calls, isNot(contains('subscriptions.import')));
    expect(calls, isNot(contains('profiles.save')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('remote and local menus keep sing-box operations and source link semantics', (tester) async {
    String? copied;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = json(call.arguments)['text'] as String;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _mount(tester);
    await _profiles(tester);
    await _toggleProfileSelector(tester);
    final remoteCard = find.byWidgetPredicate((w) => w is ProfileCard && w.profile['id'] == 1);
    final localCard = find.byWidgetPredicate((w) => w is ProfileCard && w.profile['id'] == 2);
    final remote = tester.widget<ProfileCard>(remoteCard);
    final local = tester.widget<ProfileCard>(localCard);
    expect(remote.menuItems.map((item) => item.label), ['Edit', 'Update', 'Copy link', 'QR code', 'Share', 'Export', 'Delete']);
    expect(local.menuItems.map((item) => item.label), ['Edit', 'Share', 'Export', 'Delete']);
    expect(remote.menuItems.last.danger, isTrue);
    expect(remote.menuItems.last.onPressed, isNull);
    expect(local.menuItems.last.onPressed, isNotNull);
    remote.menuItems.singleWhere((item) => item.label == 'Copy link').onPressed!();
    await tester.pump();
    expect(copied, _remote['url']);
    expect(find.descendant(of: localCard, matching: find.text('Unknown')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('local update times are visible on the dashboard and refresh with native metadata', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    await _mount(tester, selected: 2, eventController: events);
    expect(find.text('Updated Unknown'), findsOneWidget);
    final updatedAt = DateTime.now().millisecondsSinceEpoch;
    events.add({'type': 'profiles', 'value': [_remote, {..._local, 'updatedAt': updatedAt}]});
    await tester.pumpAndSettle();
    expect(find.text('Updated Just now'), findsOneWidget);
    expect(find.byTooltip('Last updated: ${localDate(updatedAt)}'), findsOneWidget);
    final updateTime = find.text('Updated Just now');
    await Scrollable.ensureVisible(tester.element(updateTime), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(updateTime);
    await tester.pumpAndSettle();
    expect(find.text('Last updated: ${localDate(updatedAt)}'), findsOneWidget);
    await _profiles(tester);
    expect(find.descendant(of: find.byKey(const ValueKey('profile-selector-header')), matching: find.text('Just now')), findsOneWidget);
    await _toggleProfileSelector(tester);
    final localCard = find.byWidgetPredicate((w) => w is ProfileCard && w.profile['id'] == 2);
    expect(find.descendant(of: localCard, matching: find.text('Just now')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dashboard switch profile has an independent semantic tap target', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final selections = <dynamic>[];
      await _mount(tester, selected: 2, handler: (call) async {
        if (call.method == 'profiles.select') selections.add(json(call.arguments)['id']);
        return null;
      });
      await _revealSwitchProfile(tester);
      final target = find.bySemanticsLabel('Switch profile').hitTestable();
      expect(target, findsOneWidget);
      final node = tester.getSemantics(target);
      expect(node.getSemanticsData().label, 'Switch profile');
      expect(node.rect.size, const Size.square(32));
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      expect(node.parent!.getSemanticsData().label, isNot(contains('Switch profile')));
      tester.renderObject(target).owner!.semanticsOwner!.performAction(node.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(find.byWidgetPredicate((widget) => widget is ProfilesPage && widget.picker), findsOneWidget);
      await tester.tap(find.text('Remote A').hitTestable());
      await tester.pumpAndSettle();
      expect(selections, [1]);
      expect(find.byWidgetPredicate((widget) => widget is ProfilesPage && widget.picker), findsNothing);
      expect(tester.takeException(), isNull);
    } finally { semantics.dispose(); }
  });

  testWidgets('dashboard switch profile semantic action waits for stable service state', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final events = StreamController<dynamic>.broadcast();
      await _mount(tester, selected: 2, eventController: events);
      await _revealSwitchProfile(tester);
      for (final status in ['Starting', 'Stopped', 'Stopping', 'Stopped']) {
        events.add({'type': 'dashboard', 'value': {'status': status, 'selectedProfileId': 2}});
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final target = find.bySemanticsLabel('Switch profile').hitTestable();
        expect(target, findsOneWidget);
        final node = tester.getSemantics(target);
        expect(node.rect.size, const Size.square(32));
        expect(node.getSemanticsData().hasAction(SemanticsAction.tap), status == 'Stopped');
        expect(find.byWidgetPredicate((widget) => widget is ProfilesPage && widget.picker), findsNothing);
      }
      expect(tester.takeException(), isNull);
    } finally { semantics.dispose(); }
  });

  testWidgets('only enabled automatic updates validate the minimum interval', (tester) async {
    Json? saved;
    await _mount(tester, handler: (call) async {
      if (call.method == 'profiles.save') saved = json(call.arguments);
      return null;
    });
    openForm(tester.element(find.byType(HomePage)), const ProfileForm(initial: _remote));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).at(2), '14');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(saved, isNull);
    expect(find.byType(ProfileForm), findsOneWidget);
    await tester.tap(find.text('Auto update'));
    await tester.pumpAndSettle();
    expect(find.text('Update interval'), findsNothing);
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(saved, {..._remote, 'autoUpdate': false});
    expect(find.byType(ProfileForm), findsNothing);
    expect(find.byType(ProfileEditor), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('normal page reveals selection while picker starts at the top and waits for success', (tester) async {
    var fail = true;
    await _mount(tester, selected: 39,
      profiles: [for (var id = 1; id <= 40; id++) {'id': id, 'name': 'Profile $id', 'remote': false}],
      handler: (call) async {
        if (call.method == 'profiles.select' && fail) throw PlatformException(code: 'apply', message: 'Apply failed');
        return null;
      });
    await _profiles(tester);
    expect(find.descendant(of: find.byKey(const ValueKey('profile-selector-header')), matching: find.text('Profile 39')), findsOneWidget);
    expect(find.byKey(const PageStorageKey('profile-selector-list')), findsNothing);
    await _toggleProfileSelector(tester);
    final selectorList = find.byKey(const PageStorageKey('profile-selector-list'));
    expect(find.descendant(of: selectorList, matching: find.text('Profile 39')).hitTestable(), findsOneWidget);
    expect(find.descendant(of: selectorList, matching: find.text('Profile 1')).hitTestable(), findsNothing);
    openForm(tester.element(find.byType(HomePage)), const ProfilesPage(picker: true));
    await tester.pumpAndSettle();
    expect(find.text('Profile 1').hitTestable(), findsOneWidget);
    final picker = find.byWidgetPredicate((w) => w is ProfilesPage && w.picker);
    await tester.tap(find.text('Profile 1'));
    await tester.pumpAndSettle();
    expect(picker, findsOneWidget);
    fail = false;
    await tester.tap(find.text('Profile 1'));
    await tester.pumpAndSettle();
    expect(picker, findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final layout in ['Tabs', 'List']) {
    testWidgets('collapsible vertical profile selector keeps the primary page and live $layout proxy groups', (tester) async {
      final events = StreamController<dynamic>.broadcast();
      final selections = <dynamic>[], tests = <dynamic>[];
      final preferences = <String, dynamic>{'proxyLayout': layout};
      final box = await _mount(tester, eventController: events, dashboard: {'status': 'Started'},
        preferences: preferences, handler: (call) async {
          if (call.method == 'preferences.set') {
            preferences.addAll(json(json(call.arguments)['value']));
            return preferences;
          }
          if (call.method == 'profiles.select') {
            final id = json(call.arguments)['id'];
            selections.add(id);
            events.add({'type': 'dashboard', 'value': {'status': 'Started', 'selectedProfileId': id}});
          }
          if (call.method == 'groups.test') tests.add(json(call.arguments)['tag']);
          return null;
        });
      events.add({'type': 'groups', 'value': [
        {'tag': 'Live selector', 'selected': 'Node A', 'selectable': true, 'items': [
          {'tag': 'Node A', 'type': 'direct'}, {'tag': 'Node B', 'type': 'direct'},
        ]},
      ]});
      await tester.pumpAndSettle();
      await _profiles(tester);
      final selector = find.byKey(const ValueKey('profile-selector'));
      final proxies = layout == 'List' ? find.byType(ProxyListView) : find.byType(TabBarView);
      expect(tester.getBottomLeft(selector).dy, lessThan(tester.getTopLeft(proxies).dy));
      expect(find.byKey(const PageStorageKey('profile-selector-list')), findsNothing);
      expect(find.descendant(of: find.byKey(const ValueKey('profile-selector-header')), matching: find.text('Remote A')), findsOneWidget);
      expect(find.text('Local B'), findsNothing);
      await _toggleProfileSelector(tester);
      final list = find.byKey(const PageStorageKey('profile-selector-list'));
      expect(tester.widget<ListView>(list).scrollDirection, Axis.vertical);
      expect(tester.getBottomLeft(selector).dy, lessThan(tester.getTopLeft(proxies).dy));
      expect(tester.widget<PageSwitcher>(find.byType(PageSwitcher)).index, 1);
      expect(box.selectedProfileId, 1);
      expect(selections, isEmpty);
      expect(find.text('Local B').hitTestable(), findsOneWidget);
      expect(find.text('Live selector').hitTestable(), findsOneWidget);
      if (layout == 'List') {
        await tester.tap(find.descendant(of: find.byType(ProxyListView), matching: find.byTooltip('Show more')));
        await tester.pumpAndSettle();
      }
      // The group header tests in the list, the toolbar under the tabs.
      await tester.tap(find.byTooltip('Test latency').first);
      await tester.pumpAndSettle();
      expect(tests, ['Live selector']);
      await tester.tap(find.text('Local B').hitTestable());
      await tester.pumpAndSettle();
      expect(selections, [2]);
      expect(box.selectedProfileId, 2);
      expect(tester.widget<PageSwitcher>(find.byType(PageSwitcher)).index, 1);
      await tester.tap(find.byKey(const ValueKey('profile-selector-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const PageStorageKey('profile-selector-list')), findsNothing);
      expect(find.descendant(of: find.byKey(const ValueKey('profile-selector-header')), matching: find.text('Local B')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('stopped groups ignore other profiles and edit nodes through the menu with revisions', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    final calls = <MethodCall>[];
    await _mount(tester, eventController: events, handler: (call) async {
      calls.add(call);
      return call.method == 'nodes.get'
          ? {'origin': 'profile', 'content': '{"type":"vless","tag":"Profile node"}',
            'revision': 'node-r', 'profileId': 1, 'profileRevision': 'profile-r'} : null;
    });
    await _profiles(tester);
    expect(find.text('Add nodes'), findsOneWidget);
    await _toggleProfileSelector(tester);
    expect(find.descendant(of: find.byType(ProfileCard), matching: find.byTooltip('Edit')), findsNothing);
    final selectedCard = find.byWidgetPredicate((widget) => widget is ProfileCard && widget.selected);
    expect(find.descendant(of: selectedCard, matching: find.byType(SelectionBadge)), findsOneWidget);
    await _toggleProfileSelector(tester);
    events.add({'type': 'nodes', 'value': {
      'profileId': 2, 'profileRevision': 'other-r',
      'nodes': [{'tag': 'Other profile node', 'type': 'vless'}],
      'groups': [{'tag': 'Other selector', 'type': 'Selector', 'selectable': true, 'selected': 'Other profile node',
        'items': [{'tag': 'Other profile node', 'type': 'VLESS', 'delay': 0, 'testedAt': 0}]}],
    }});
    await tester.pumpAndSettle();
    expect(find.text('Other profile node'), findsNothing);
    expect(find.text('Other selector'), findsNothing);
    events.add({'type': 'nodes', 'value': {
      'profileId': 1, 'profileRevision': 'profile-r',
      'nodes': [{'tag': 'Profile node', 'type': 'vless', 'server': 'example.org', 'port': 443}],
      'groups': [{'tag': 'Profile selector', 'type': 'Selector', 'selectable': true, 'selected': 'Profile node',
        'items': [{'tag': 'Profile node', 'type': 'VLESS', 'delay': 0, 'testedAt': 0}]}],
    }});
    await tester.pumpAndSettle();
    expect(find.text('Add nodes'), findsNothing);
    expect(find.text('Profile selector').hitTestable(), findsOneWidget);
    expect(find.text('Nodes').hitTestable(), findsNothing);
    expect(tester.widget<ProxyNodeCard>(find.byType(ProxyNodeCard)).onTest, isNotNull);
    await tester.tap(find.byTooltip('More').last);
    await tester.pumpAndSettle();
    expect(find.text('Shared nodes'), findsNothing);
    await tester.tap(find.text('Update all'));
    await tester.pumpAndSettle();
    expect(calls.map((call) => call.method).where((method) => method == 'profiles.update' || method.startsWith('nodes.update')),
      ['profiles.update']);
    await tester.tap(find.text('Profile node'));
    await tester.pumpAndSettle();
    expect(find.byType(NodeEditorPage), findsNothing);
    expect(calls.where((call) => call.method == 'nodes.get' || call.method == 'groups.select'), isEmpty);
    tester.widget<ProxyNodeCard>(find.byType(ProxyNodeCard)).menuItems.singleWhere((item) => item.label == 'Edit').onPressed!();
    await tester.pumpAndSettle();
    expect(find.byType(NodeEditorPage), findsOneWidget);
    expect(calls.where((call) => call.method == 'nodes.get').map((call) => json(call.arguments)),
      [{'tag': 'Profile node', 'profileId': 1}]);
    await tester.enterText(find.byType(TextField).last, '{"type":"vless","tag":"Renamed"}');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(json(calls.singleWhere((call) => call.method == 'nodes.set').arguments), {
      'tag': 'Profile node', 'content': '{"type":"vless","tag":"Renamed"}',
      'revision': 'node-r', 'profileId': 1, 'profileRevision': 'profile-r',
    });
    expect(tester.takeException(), isNull);
  });

  for (final layout in ['Tabs', 'List']) {
    testWidgets('stopped selectors select with revisions and keep their layout after startup ($layout)', (tester) async {
      final events = StreamController<dynamic>.broadcast();
      final calls = <MethodCall>[];
      var rejectSelection = true;
      List<Json> groups(String selected) => [
        {'tag': 'Proxy', 'type': 'Selector', 'selectable': true, 'selected': selected, 'items': [
          {'tag': 'Node A', 'type': 'VLESS', 'delay': 0, 'testedAt': 0},
          {'tag': 'Node B', 'type': 'VLESS', 'delay': 0, 'testedAt': 0},
        ]},
      ];
      Json snapshot(String selected, String revision) => {
        'profileId': 2, 'profileRevision': revision,
        'nodes': [{'tag': 'Node A', 'type': 'vless'}, {'tag': 'Node B', 'type': 'vless'}],
        'groups': groups(selected),
      };
      final preferences = <String, dynamic>{'proxyLayout': layout, 'closeConnectionsOnSelect': true,
        'proxyUnfolded': {'local:2': ['Proxy']}};
      await _mount(tester, selected: 2, eventController: events, nodes: snapshot('Node A', 'profile-r'),
        preferences: preferences, handler: (call) async {
          calls.add(call);
          if (call.method == 'preferences.set') {
            preferences.addAll(json(json(call.arguments)['value']));
            return preferences;
          }
          if (call.method == 'groups.select') {
            if (rejectSelection) throw PlatformException(code: 'conflict', message: 'Configuration changed; reload it before saving');
            final args = json(call.arguments);
            events.add(args.containsKey('profileId')
              ? {'type': 'nodes', 'value': snapshot(args['tag'] as String, 'selected-r')}
              : {'type': 'groups', 'value': groups(args['tag'] as String)});
          }
          return null;
        });
      await _profiles(tester);
      Finder card(String tag) => find.byWidgetPredicate((widget) => widget is ProxyNodeCard && widget.node['tag'] == tag);
      Finder badge(String tag) => find.descendant(of: card(tag), matching: find.byType(SelectionBadge));
      expect(find.text('Proxy').hitTestable(), findsOneWidget);
      expect(find.text('Nodes').hitTestable(), findsNothing);
      expect(badge('Node A'), findsOneWidget);
      expect(badge('Node B'), findsNothing);
      events.add({'type': 'groups', 'value': [
        {'tag': 'Previous selector', 'type': 'Selector', 'selectable': true, 'selected': 'Previous node',
          'items': [{'tag': 'Previous node', 'type': 'VLESS'}]},
      ]});
      await tester.pumpAndSettle();
      expect(find.text('Previous selector'), findsNothing);
      final latency = find.byWidgetPredicate((widget) => widget is IconButton && widget.tooltip == 'Test latency');
      expect(tester.widget<IconButton>(latency.first).onPressed, isNull);
      expect(calls.where((call) => call.method == 'groups.test'), isEmpty);

      for (final status in ['Starting', 'Stopping']) {
        events.add({'type': 'dashboard', 'value': {'status': status, 'selectedProfileId': 2}});
        await tester.pumpAndSettle();
        await tester.tap(find.text('Node B'));
        await tester.pumpAndSettle();
        expect(calls.where((call) => call.method == 'groups.select'), isEmpty);
        expect(badge('Node A'), findsOneWidget);
      }
      events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 2}});
      await tester.pumpAndSettle();
      await tester.tap(find.text('Node B'));
      await tester.pumpAndSettle();
      expect(badge('Node A'), findsOneWidget, reason: 'A failed selection must retain the confirmed choice.');
      expect(badge('Node B'), findsNothing);
      expect(find.byType(NodeEditorPage), findsNothing);
      expect(calls.where((call) => call.method == 'nodes.get'), isEmpty);
      rejectSelection = false;
      await tester.tap(find.text('Node B'));
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.method == 'groups.select').map((call) => json(call.arguments)), [
        {'group': 'Proxy', 'tag': 'Node B', 'profileId': 2, 'profileRevision': 'profile-r'},
        {'group': 'Proxy', 'tag': 'Node B', 'profileId': 2, 'profileRevision': 'profile-r'},
      ]);
      expect(badge('Node A'), findsNothing);
      expect(badge('Node B'), findsOneWidget);
      expect(calls.where((call) => call.method == 'connections.closeAll'), isEmpty);
      final beforeStartup = tester.getRect(card('Node B'));
      events.add({'type': 'groups', 'value': groups('Node B')});
      events.add({'type': 'dashboard', 'value': {'status': 'Started', 'selectedProfileId': 2}});
      await tester.pumpAndSettle();
      expect(find.text('Proxy').hitTestable(), findsOneWidget);
      expect(find.text('Nodes').hitTestable(), findsNothing);
      expect(badge('Node B'), findsOneWidget);
      expect(find.byType(ProxyListView), layout == 'List' ? findsOneWidget : findsNothing);
      expect(tester.getRect(card('Node B')), beforeStartup);
      await tester.tap(find.text('Node A'));
      await tester.pumpAndSettle();
      expect(json(calls.lastWhere((call) => call.method == 'groups.select').arguments), {'group': 'Proxy', 'tag': 'Node A'});
      expect(calls.where((call) => call.method == 'connections.closeAll'), hasLength(1));
      expect(badge('Node A'), findsOneWidget);
      expect(find.byType(NodeEditorPage), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('stopped automatic groups cannot select or open node editors ($layout)', (tester) async {
      final calls = <MethodCall>[];
      await _mount(tester, selected: 2,
        preferences: {'proxyLayout': layout, 'proxyUnfolded': {'local:2': ['Auto']}},
        nodes: {'profileId': 2, 'profileRevision': 'profile-r',
          'nodes': [{'tag': 'Node A', 'type': 'vless'}, {'tag': 'Node B', 'type': 'vless'}],
          'groups': [{'tag': 'Auto', 'type': 'URLTest', 'selectable': false, 'selected': '', 'items': [
            {'tag': 'Node A', 'type': 'VLESS', 'delay': 0, 'testedAt': 0},
            {'tag': 'Node B', 'type': 'VLESS', 'delay': 0, 'testedAt': 0},
          ]}]}, handler: (call) async { calls.add(call); return null; });
      await _profiles(tester);
      expect(find.text('Auto').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Node B'));
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.method == 'groups.select' || call.method == 'nodes.get'), isEmpty);
      expect(find.descendant(of: find.byType(ProxyNodeCard), matching: find.byType(SelectionBadge)), findsNothing);
      expect(find.byType(NodeEditorPage), findsNothing);
      final node = tester.widget<ProxyNodeCard>(find.byWidgetPredicate((widget) => widget is ProxyNodeCard && widget.node['tag'] == 'Node B'));
      expect(node.menuItems.map((item) => item.label), contains('Edit'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('node imports retain their target and preview after a revision conflict', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    final additions = <Json>[];
    var fail = true;
    await _mount(tester, eventController: events,
      nodes: {'profileId': 1, 'profileRevision': 'before-r', 'nodes': []}, handler: (call) async {
        if (call.method == 'nodes.add') {
          additions.add(json(call.arguments));
          if (fail) throw PlatformException(code: 'conflict', message: 'Configuration changed; reload it before saving');
          return {'added': 1};
        }
        return null;
      });
    const parsed = '{"nodes":[{"type":"vless","tag":"Imported","server":"example.org"}]}';
    openForm(tester.element(find.byType(HomePage)), const NodeImportPage(parsed: parsed));
    await tester.pumpAndSettle();
    expect(find.textContaining('Profile: Remote A'), findsOneWidget);
    expect(find.textContaining('Imported nodes are appended to this profile.'), findsOneWidget);
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 2}});
    events.add({'type': 'nodes', 'value': {'profileId': 2, 'profileRevision': 'other-r', 'nodes': []}});
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(find.byType(NodeImportPage), findsOneWidget);
    expect(additions, [{'nodes': parsed, 'profileId': 1, 'profileRevision': 'before-r'}]);
    fail = false;
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 1}});
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(additions.last, additions.first);
    expect(find.byType(NodeImportPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('new node saves into the selected file and runtime groups have no extra node section', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    final writes = <Json>[];
    await _mount(tester, eventController: events,
      nodes: {'profileId': 1, 'profileRevision': 'file-r', 'nodes': [
        {'type': 'vless', 'tag': 'File node'},
      ], 'groups': [{'tag': 'File selector', 'type': 'Selector', 'selectable': true, 'selected': 'File node',
        'items': [{'tag': 'File node', 'type': 'VLESS', 'delay': 0, 'testedAt': 0}]}]}, handler: (call) async {
        if (call.method == 'nodes.set') writes.add(json(call.arguments));
        return null;
      });
    await _profiles(tester);
    await tester.tap(find.byTooltip('Add profile').last);
    await tester.pumpAndSettle();
    final newNode = find.text('New node');
    await Scrollable.ensureVisible(tester.element(newNode), alignment: .5);
    await tester.pumpAndSettle();
    expect(newNode.hitTestable(), findsOneWidget);
    await tester.tap(newNode);
    await tester.pumpAndSettle();
    expect(find.byType(NodeEditorPage), findsOneWidget);
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '{"type":"vless","tag":"New","server":"example.org"}');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(writes, [{
      'tag': '', 'content': '{"type":"vless","tag":"New","server":"example.org"}',
      'revision': '', 'profileId': 1, 'profileRevision': 'file-r',
    }]);
    events.add({'type': 'dashboard', 'value': {'status': 'Started', 'selectedProfileId': 1}});
    events.add({'type': 'groups', 'value': [
      {'tag': 'Live selector', 'selected': 'Live node', 'selectable': true, 'items': [
        {'tag': 'Live node', 'type': 'vless'},
      ]},
    ]});
    await tester.pumpAndSettle();
    expect(find.text('Live selector').hitTestable(), findsOneWidget);
    expect(find.text('File node'), findsNothing);
    expect(find.text('File selector'), findsNothing);
    expect(find.text('Nodes').hitTestable(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('node cards share one QR or multiple links and discard a stale preview', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    final requests = <Json>[], shared = <String>[];
    const first = 'socks5://192.0.2.10:1080#Node%20A';
    const second = 'socks5://192.0.2.20:1080#Node%20B';
    const profileNodes = {
      'profileId': 1, 'profileRevision': 'file-r',
      'nodes': [{'tag': 'Node A', 'type': 'socks'}, {'tag': 'Node B', 'type': 'socks'}],
      'groups': [{'tag': 'Proxy', 'type': 'Selector', 'selectable': true, 'selected': 'Node A',
        'items': [{'tag': 'Node A', 'type': 'socks'}, {'tag': 'Node B', 'type': 'socks'}]}],
    };
    await _mount(tester, eventController: events, nodes: profileNodes, handler: (call) async {
      final args = json(call.arguments);
      if (call.method == 'nodes.share') {
        requests.add(args);
        return (args['tags'] as List).length == 1
            ? '{"nodes":[{"tag":"Node A","link":"$first"}],"json":"[]"}'
            : '{"nodes":[{"tag":"Node A","link":"$first"},{"tag":"Node B","link":"$second"}],"json":"[]"}';
      }
      if (call.method == 'share.text') shared.add(args['content'] as String);
      return null;
    });
    await _profiles(tester);
    Finder card(String tag) => find.byWidgetPredicate((widget) => widget is ProxyNodeCard && widget.node['tag'] == tag);
    await tester.longPress(card('Node A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Share').hitTestable());
    await tester.pumpAndSettle();
    expect(tester.widget<QrCodeView>(find.byType(QrCodeView)).data, first);
    expect(requests.single, {'tags': ['Node A'], 'profileId': 1, 'profileRevision': 'file-r'});
    tester.element(find.byType(NodeSharePage)).safeNestedPop();
    await tester.pumpAndSettle();

    await tester.longPress(card('Node A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select multiple').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(card('Node B'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Share nodes').hitTestable());
    await tester.pumpAndSettle();
    expect(requests.last, {'tags': ['Node A', 'Node B'], 'profileId': 1, 'profileRevision': 'file-r'});
    expect(find.byType(QrCodeView), findsNothing);
    await tester.tap(find.byTooltip('Share').hitTestable());
    await tester.pumpAndSettle();
    expect(shared, ['$first\n$second']);

    events.add({'type': 'nodes', 'value': {...profileNodes, 'profileRevision': 'changed-r'}});
    await tester.pumpAndSettle();
    expect(find.text('Configuration changed. Reopen node sharing.'), findsOneWidget);
    expect(find.byTooltip('Share').hitTestable(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('node delete confirmation keeps the original profile and revision', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    final deletions = <Json>[];
    final box = await _mount(tester, eventController: events,
      nodes: {'profileId': 1, 'profileRevision': 'file-r', 'nodes': [
        {'type': 'vless', 'tag': 'Delete me'},
      ]}, handler: (call) async {
        if (call.method == 'nodes.remove') {
          deletions.add(json(call.arguments));
          throw PlatformException(code: 'conflict', message: 'Selected profile changed');
        }
        return null;
      });
    await _profiles(tester);
    final removed = removeNodes(tester.element(find.byType(ProfilesPage)), ['Delete me']);
    await tester.pumpAndSettle();
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 2}});
    events.add({'type': 'nodes', 'value': {'profileId': 2, 'profileRevision': 'other-r', 'nodes': []}});
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(await removed, isFalse);
    expect(box.selectedProfileId, 2);
    expect(deletions, [{'tags': ['Delete me'], 'profileId': 1, 'profileRevision': 'file-r'}]);
    expect(tester.takeException(), isNull);
  });

  for (final picker in [false, true]) {
    testWidgets('default profile remains available alongside existing files (picker: $picker)', (tester) async {
      Json? saved;
      await _mount(tester, profiles: [_remote, {..._default, if (picker) 'name': 'Default profile'}], handler: (call) async {
        if (call.method == 'profiles.save') saved = json(call.arguments);
        return null;
      });
      if (picker) {
        openForm(tester.element(find.byType(HomePage)), const ProfilesPage(picker: true));
        await tester.pumpAndSettle();
      } else {
        await _profiles(tester);
        await _toggleProfileSelector(tester);
      }
      final defaultCard = find.byWidgetPredicate((w) => w is ProfileCard && w.profile['default'] == true);
      await Scrollable.ensureVisible(tester.element(defaultCard), alignment: .5);
      await tester.pumpAndSettle();
      expect(find.text('Profile file').hitTestable(), findsOneWidget);
      expect(tester.widget<ProfileCard>(defaultCard).menuItems.last.onPressed, isNull);
      tester.widget<ProfileCard>(defaultCard).menuItems.first.onPressed!();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Edit').last);
      await tester.pumpAndSettle();
      expect(find.byType(ProfileForm), findsOneWidget);
      expect(find.text('Remote').hitTestable(), findsNothing);
      await tester.enterText(find.byType(TextFormField).first, 'My default');
      await tester.tap(find.byTooltip('Save').last);
      await tester.pumpAndSettle();
      expect(saved?['name'], 'My default');
      expect(saved?['default'], isTrue);
      expect(saved?['remote'], isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (size, scale) in [(const Size(360, 800), 1.0), (const Size(360, 800), 1.4), (const Size(800, 1000), 1.0)]) {
    testWidgets('profile selector borders align with proxy group edges at $size scale=$scale', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final events = StreamController<dynamic>.broadcast();
      await _mount(tester, size: size, eventController: events, dashboard: {'status': 'Started'});
      events.add({'type': 'groups', 'value': [
        {'tag': 'Selector', 'selected': 'Node 0', 'selectable': true, 'items': [
          for (var i = 0; i < 12; i++) {'tag': 'Node $i', 'type': 'vless'},
        ]},
      ]});
      await tester.pumpAndSettle();
      await _profiles(tester);
      final selector = find.byKey(const ValueKey('profile-selector'));
      final profileBounds = tester.getRect(selector);
      final proxies = find.byType(ProxyNodeCard);
      final proxyBounds = proxies.evaluate().map((element) => tester.getRect(find.byWidget(element.widget)))
        .reduce((before, next) => before.expandToInclude(next));
      expect(profileBounds.left, closeTo(proxyBounds.left, .01));
      expect(profileBounds.right, closeTo(proxyBounds.right, .01));
      await _toggleProfileSelector(tester);
      final expandedBounds = tester.getRect(selector);
      expect(expandedBounds.left, closeTo(proxyBounds.left, .01));
      expect(expandedBounds.right, closeTo(proxyBounds.right, .01));
      expect(expandedBounds.height, greaterThan(profileBounds.height));
      expect(tester.takeException(), isNull);
    });
  }

  for (final picker in [false, true]) {
    testWidgets('selected profiles cannot be deleted, including stale menus and confirmations (picker: $picker)', (tester) async {
      final events = StreamController<dynamic>.broadcast();
      final deletions = <dynamic>[];
      await _mount(tester, eventController: events, handler: (call) async {
        if (call.method == 'profiles.delete') deletions.add(json(call.arguments)['id']);
        return null;
      });
      if (picker) {
        openForm(tester.element(find.byType(HomePage)), const ProfilesPage(picker: true));
        await tester.pumpAndSettle();
      } else {
        await _profiles(tester);
        await _toggleProfileSelector(tester);
      }
      ProfileCard card(int id) => tester.widget<ProfileCard>(
        find.byWidgetPredicate((w) => w is ProfileCard && w.profile['id'] == id));
      final staleDelete = card(2).menuItems.last.onPressed!;
      expect(card(1).menuItems.last.onPressed, isNull);
      for (final status in ['Starting', 'Started', 'Stopping', 'Stopped']) {
        events.add({'type': 'dashboard', 'value': {'status': status, 'selectedProfileId': 2}});
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(card(2).menuItems.last.onPressed, isNull);
        expect(card(1).menuItems.last.onPressed, isNotNull);
        staleDelete();
        await tester.pump();
        expect(find.text('Delete this profile?'), findsNothing);
        expect(deletions, isEmpty);
      }

      events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 1}});
      await tester.pumpAndSettle();
      card(2).menuItems.last.onPressed!();
      await tester.pumpAndSettle();
      expect(find.text('Delete this profile?'), findsOneWidget);
      events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 2}});
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(deletions, isEmpty);

      events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 1}});
      await tester.pumpAndSettle();
      card(2).menuItems.last.onPressed!();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(deletions, [2]);
      expect(tester.takeException(), isNull);
    });

    for (final (blockedStatus, resumedStatus) in [('Starting', 'Started'), ('Starting', 'Stopped'), ('Stopping', 'Stopped')]) {
      testWidgets('profile selection waits for stable service state (picker: $picker, $blockedStatus to $resumedStatus)', (tester) async {
        final events = StreamController<dynamic>.broadcast();
        final selections = <dynamic>[];
        final box = await _mount(tester, eventController: events, handler: (call) async {
          if (call.method == 'profiles.select') selections.add(json(call.arguments)['id']);
          return null;
        });
        if (picker) {
          openForm(tester.element(find.byType(HomePage)), const ProfilesPage(picker: true));
          await tester.pumpAndSettle();
        } else {
          await _profiles(tester);
          await _toggleProfileSelector(tester);
        }
        final localCard = find.byWidgetPredicate((w) => w is ProfileCard && w.profile['id'] == 2);
        await Scrollable.ensureVisible(tester.element(localCard), alignment: .5);
        await tester.pumpAndSettle();
        final stalePress = tester.widget<ProfileCard>(localCard).onPressed!;
        events.add({'type': 'dashboard', 'value': {'status': blockedStatus, 'selectedProfileId': 1}});
        // The starting indicator animates continuously while the picker is open.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Local B').hitTestable());
        stalePress();
        await tester.pump();
        expect(selections, isEmpty);
        expect(box.selectedProfileId, 1);
        expect(localCard, findsOneWidget);
        events.add({'type': 'dashboard', 'value': {'status': resumedStatus, 'selectedProfileId': 1}});
        await tester.pumpAndSettle();
        await tester.tap(find.text('Local B').hitTestable());
        await tester.pumpAndSettle();
        expect(selections, [2]);
        if (picker) expect(find.byWidgetPredicate((w) => w is ProfilesPage && w.picker), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('sort uses final indices and keeps the draft after a native conflict', (tester) async {
    var fail = true;
    final orders = <dynamic>[];
    await _mount(tester, handler: (call) async {
      if (call.method == 'profiles.reorder') {
        orders.add(json(call.arguments)['ids']);
        if (fail) throw PlatformException(code: 'conflict', message: 'Profile list changed; refresh and retry');
      }
      return null;
    });
    await _profiles(tester);
    await tester.tap(find.byTooltip('More').last);
    await tester.pumpAndSettle();
    expect(find.text('Node sort'), findsOneWidget);
    await tester.tap(find.text('Reorder profiles'));
    await tester.pumpAndSettle();
    tester.widget<PrismReorderableListView>(find.byType(PrismReorderableListView)).onReorderItem(0, 1);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(orders, [[2, 1]]);
    expect(find.byType(ProfileOrderPage), findsOneWidget);
    fail = false;
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(orders, [[2, 1], [2, 1]]);
    expect(find.byType(ProfileOrderPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('remote sessions isolate local groups and disable selection after disconnect', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    final selections = <Json>[];
    await _mount(tester, remoteSession: true, eventController: events,
      dashboard: {'profileName': 'Private local profile'}, profiles: [{'id': 1, 'name': 'Private local profile'}],
      nodes: {'profileId': 1, 'profileRevision': 'private-r',
        'nodes': [{'tag': 'Private local node', 'type': 'vless'}],
        'groups': [{'tag': 'Private local selector', 'type': 'Selector', 'selectable': true, 'selected': 'Private local node',
          'items': [{'tag': 'Private local node', 'type': 'VLESS', 'delay': 0, 'testedAt': 0}]}]},
      handler: (call) async {
        if (call.method == 'groups.select') selections.add(json(call.arguments));
        return null;
      });
    expect(find.text('Remote configuration'), findsOneWidget);
    expect(find.text('Private local profile'), findsNothing);
    await _profiles(tester);
    expect(find.text('Disconnect remote session to edit local profiles'), findsOneWidget);
    expect(find.byType(ProfileCard), findsNothing);
    expect(find.byType(AddProfileMenu), findsNothing);
    expect(find.byTooltip('Add profile'), findsNothing);
    expect(find.byTooltip('Update all'), findsNothing);
    events.add({'type': 'groups', 'value': [
      {'tag': 'Remote selector', 'selected': 'Remote A', 'selectable': true, 'items': [
        {'tag': 'Remote A', 'type': 'direct'}, {'tag': 'Remote B', 'type': 'direct'},
      ]},
    ]});
    await tester.pumpAndSettle();
    expect(find.text('Remote selector').hitTestable(), findsOneWidget);
    expect(find.text('Private local profile'), findsNothing);
    expect(find.text('Private local selector'), findsNothing);
    expect(find.text('Private local node'), findsNothing);
    final remoteCard = find.byWidgetPredicate((widget) => widget is ProxyNodeCard && widget.node['tag'] == 'Remote B');
    expect(tester.widget<ProxyNodeCard>(remoteCard).menuItems, isEmpty);
    await tester.tap(find.text('Remote B'));
    await tester.pumpAndSettle();
    expect(selections, [{'group': 'Remote selector', 'tag': 'Remote B'}]);
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 1,
      'remote': 'Server', 'remoteConnected': false}});
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote B'));
    await tester.pumpAndSettle();
    expect(selections, hasLength(1));
    expect(find.text('Private local selector'), findsNothing);
    expect(find.byType(NodeEditorPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('remote profile links preserve names in the sing-box fragment', () {
    const name = '工作 #1 & home';
    const url = 'https://example.com/profile.json?token=a%26b';
    final link = Uri.parse(remoteProfileLink({'name': name, 'url': url}));
    expect(link.scheme, 'sing-box');
    expect(link.host, 'import-remote-profile');
    expect(Uri.decodeComponent(link.fragment), name);
    expect(link.queryParameters, {'url': url});
  });

  testWidgets('imported profiles save the entered name and original sing-box content', (tester) async {
    Json? saved;
    await _mount(tester, handler: (call) async {
      if (call.method == 'profiles.save') saved = json(call.arguments);
      return null;
    });
    openForm(tester.element(find.byType(HomePage)),
      const ProfileForm(initial: {'content': '{"log":{"level":"info"}}'}));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'My profile');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(saved?['name'], 'My profile');
    expect(saved?['content'], '{"log":{"level":"info"}}');
    expect(find.byType(ProfileForm), findsNothing);
    expect(find.byType(ProfileEditor), findsNothing);
  });

  testWidgets('URL imports keep a source in the selected file without creating a profile', (tester) async {
    Json? saved;
    final calls = <String>[];
    await _mount(tester, profiles: [_remote, _local, _default], selected: 3,
      nodes: {'profileId': 3, 'profileRevision': 'default-r', 'nodes': []}, handler: (call) async {
      calls.add(call.method);
      if (call.method == 'subscriptions.import') {
        saved = json(call.arguments);
        return {'added': 2, 'source': {'id': 'source-a'}};
      }
      return null;
    });
    await _profiles(tester);
    await tester.tap(find.byTooltip('Add profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import from URL'));
    await tester.pumpAndSettle();
    expect(find.byType(SubscriptionForm), findsOneWidget);
    expect(find.byType(ProfileForm), findsNothing);
    expect(find.descendant(of: find.byType(SubscriptionForm), matching: find.text('Profile file')), findsOneWidget);
    expect(find.textContaining('sing-box JSON imports as a new remote profile;'), findsOneWidget);
    expect(find.text('This URL must serve a sing-box JSON configuration.'), findsNothing);
    const url = 'https://example.org/subscribe?token=a%26b';
    await tester.enterText(find.byType(TextFormField).at(0), '  Node subscription  ');
    await tester.enterText(find.byType(TextFormField).at(1), ' $url ');
    await _setSubscriptionInterval(tester, '120');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(saved, {'profileId': 3, 'profileRevision': 'default-r', 'name': 'Node subscription', 'url': url,
      'autoUpdate': true, 'interval': 120});
    expect(saved?.containsKey('content'), isFalse);
    expect(calls, isNot(contains('profiles.save')));
    expect(find.byType(SubscriptionForm), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mixed URL subscriptions report imported nodes and unsupported node reasons', (tester) async {
    final messages = <String>[];
    final calls = <MethodCall>[];
    final box = await _mount(tester, profiles: [_default], selected: 3,
      nodes: {'profileId': 3, 'profileRevision': 'mixed-r', 'nodes': []}, handler: (call) async {
      calls.add(call);
      if (call.method == 'subscriptions.import') {
        return {
          'added': 4, 'skipped': 7,
          'warnings': [{'reason': 'the transport of this node is not supported by this core', 'count': 7}],
          'source': {'id': 'mixed-source'},
        };
      }
      return null;
    });
    final listener = box.messages.stream.listen(messages.add);
    addTearDown(listener.cancel);
    openSubscriptionImport(tester.element(find.byType(HomePage)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Unsupported node counts and reasons are shown after importing or updating.'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).at(0), 'Mixed subscription');
    await tester.enterText(find.byType(TextFormField).at(1), 'https://example.org/mixed');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(messages, ['Mixed subscription\nNodes imported: 4, Skipped: 7\nthe transport of this node is not supported by this core: 7']);
    expect(find.byType(SubscriptionForm), findsNothing);
    expect(json(calls.singleWhere((call) => call.method == 'subscriptions.import').arguments)['profileId'], 3);
    expect(calls.map((call) => call.method), isNot(contains('profiles.save')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('subscription report defaults and translated reasons never show absent values', (tester) async {
    await _mount(tester);
    final context = tester.element(find.byType(HomePage));
    expect(subscriptionReportMessage(context, {}), 'Nodes imported: 0, Skipped: 0');
    final report = subscriptionReportMessage(context, {
      'added': 2, 'skipped': 0, 'warnings': [{'reason': null, 'count': 1}, {'count': 1}],
    });
    expect(report, 'Nodes imported: 2, Skipped: 0');
    expect(report, isNot(contains('undefined')));
    expect(report, isNot(contains('null')));
    tester.binding.platformDispatcher.localesTestValue = const [Locale('zh')];
    await tester.pumpAndSettle();
    expect(subscriptionReportMessage(tester.element(find.byType(HomePage)), {
      'added': 4, 'skipped': 7,
      'warnings': [{'reason': 'the transport of this node is not supported by this core', 'count': 7}],
    }), '已导入节点: 4, 已跳过: 7\n当前内核不支持此节点的传输方式: 7');
    expect(subscriptionReportMessage(tester.element(find.byType(HomePage)), {
      'kind': 'profile', 'profileId': 9, 'name': 'Remote Box',
    }), 'Remote Box\n已作为新的远程配置导入。');
    expect(tester.takeException(), isNull);
  });

  testWidgets('sing-box JSON URL imports report new remote profile and SubscriptionsPage imports stay nodes-only', (tester) async {
    final messages = <String>[];
    final imports = <Json>[];
    final box = await _mount(tester, profiles: [_default], selected: 3,
      nodes: {'profileId': 3, 'profileRevision': 'default-r', 'nodes': []}, handler: (call) async {
      if (call.method == 'subscriptions.list') return const [];
      if (call.method == 'subscriptions.import') {
        final args = json(call.arguments);
        imports.add(args);
        if (args['nodesOnly'] == true) {
          return {'kind': 'subscription', 'added': 2, 'skipped': 0, 'warnings': [], 'source': {'id': 'src-1'}};
        }
        return {'kind': 'profile', 'profileId': 9, 'name': args['name']};
      }
      return null;
    });
    final listener = box.messages.stream.listen(messages.add);
    addTearDown(listener.cancel);

    openSubscriptionImport(tester.element(find.byType(HomePage)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).at(0), 'Remote sing-box');
    await tester.enterText(find.byType(TextFormField).at(1), 'https://example.org/config.json');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(imports.last['nodesOnly'], isNull);
    expect(messages.last, 'Remote sing-box\nImported as a new remote profile.');

    openForm(tester.element(find.byType(HomePage)), const SubscriptionsPage(profile: _default));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(SubscriptionsPage), matching: find.byTooltip('Import from URL')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Only proxy nodes are imported from the URL'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).at(0), 'Nodes only');
    await tester.enterText(find.byType(TextFormField).at(1), 'https://example.org/nodes.json');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(imports.last['nodesOnly'], isTrue);
    expect(messages.last, 'Nodes only\nNodes imported: 2, Skipped: 0');
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed URL imports preserve subscription fields and allow retry', (tester) async {
    var fail = true;
    final saves = <Json>[];
    await _mount(tester, selected: 2, nodes: {'profileId': 2, 'profileRevision': 'local-r', 'nodes': []}, handler: (call) async {
      if (call.method == 'subscriptions.import') {
        saves.add(json(call.arguments));
        if (fail) throw PlatformException(code: 'download', message: 'HTTP 503 Service Unavailable');
        return {'added': 1, 'source': {'id': 'retry-source'}};
      }
      return null;
    });
    openSubscriptionImport(tester.element(find.byType(HomePage)));
    await tester.pumpAndSettle();
    const url = 'https://example.org/nodes';
    await tester.enterText(find.byType(TextFormField).at(0), 'Retry subscription');
    await tester.enterText(find.byType(TextFormField).at(1), url);
    await _setSubscriptionInterval(tester, '180');
    await Scrollable.ensureVisible(tester.element(find.text('Auto update')), alignment: .5);
    await tester.pumpAndSettle();
    expect(find.text('Auto update').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Auto update'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    const expected = {'profileId': 2, 'profileRevision': 'local-r', 'name': 'Retry subscription', 'url': url,
      'autoUpdate': false, 'interval': 180};
    expect(saves, [expected]);
    expect(find.byType(SubscriptionForm), findsOneWidget);
    expect(tester.widget<TextFormField>(find.byType(TextFormField).at(0)).controller!.text, 'Retry subscription');
    expect(tester.widget<TextFormField>(find.byType(TextFormField).at(1)).controller!.text, url);
    expect(find.text('Update interval'), findsNothing);
    fail = false;
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(saves, [expected, expected]);
    expect(find.byType(SubscriptionForm), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('URL intents retain the opening file while resolving its revision and on conflict', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    final snapshot = Completer<Json>();
    final reads = <Json>[], imports = <Json>[];
    await _mount(tester, selected: 2, eventController: events, handler: (call) async {
      if (call.method == 'nodes.list') { reads.add(json(call.arguments)); return snapshot.future; }
      if (call.method == 'subscriptions.import') {
        imports.add(json(call.arguments));
        throw PlatformException(code: 'conflict', message: 'Selected profile changed; reopen the import');
      }
      return null;
    });
    openImport(tester.element(find.byType(HomePage)), {'name': 'Pinned source', 'url': 'https://example.org/source'});
    await tester.pump();
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 1}});
    events.add({'type': 'nodes', 'value': {'profileId': 1, 'profileRevision': 'remote-r', 'nodes': []}});
    await tester.pump();
    snapshot.complete({'profileId': 2, 'profileRevision': 'opening-r', 'nodes': []});
    await tester.pumpAndSettle();
    expect(reads, [{'profileId': 2}]);
    expect(find.descendant(of: find.byType(SubscriptionForm), matching: find.text('Local B')), findsOneWidget);
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(imports, [{'profileId': 2, 'profileRevision': 'opening-r', 'name': 'Pinned source',
      'url': 'https://example.org/source', 'autoUpdate': true, 'interval': 60}]);
    expect(find.byType(SubscriptionForm), findsOneWidget);
    expect(tester.widget<TextFormField>(find.byType(TextFormField).first).controller!.text, 'Pinned source');
    expect(tester.takeException(), isNull);
  });

  testWidgets('update all processes sources in local and default files alongside legacy remote profiles', (tester) async {
    final updates = <MethodCall>[];
    await _mount(tester, profiles: [_remote,
      {..._local, 'subscriptions': [
        {'id': 'source-a'}, {'id': 'source-b'},
      ]}, {..._default, 'subscriptions': [{'id': 'source-c'}]}], selected: 3, handler: (call) async {
      if (call.method == 'profiles.update' || call.method == 'subscriptions.update') updates.add(call);
      return null;
    });
    await _profiles(tester);
    await _toggleProfileSelector(tester);
    final defaultCard = tester.widget<ProfileCard>(find.byWidgetPredicate((w) => w is ProfileCard && w.profile['id'] == 3));
    expect(defaultCard.menuItems.map((item) => item.label), contains('Update'));
    await tester.tap(find.byTooltip('More').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update all'));
    await tester.pumpAndSettle();
    expect(updates.map((call) => call.method), ['profiles.update', 'subscriptions.update', 'subscriptions.update', 'subscriptions.update']);
    expect(updates.map((call) => json(call.arguments)), [
      {'id': 1}, {'profileId': 2, 'id': 'source-a'}, {'profileId': 2, 'id': 'source-b'}, {'profileId': 3, 'id': 'source-c'},
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('subscription management edits metadata and updates or removes only the chosen source', (tester) async {
    var sources = <Json>[
      {'id': 'source-a', 'name': 'Source A', 'url': 'https://example.org/a', 'autoUpdate': true,
        'interval': 180, 'updatedAt': 0, 'tags': ['A node']},
      {'id': 'source-b', 'name': 'Source B', 'url': 'https://example.org/b', 'autoUpdate': false,
        'interval': 60, 'updatedAt': 0, 'tags': ['B node']},
    ];
    final calls = <MethodCall>[];
    await _mount(tester, profiles: [_local, _default], selected: 3, handler: (call) async {
      calls.add(call);
      switch (call.method) {
        case 'subscriptions.list': return sources;
        case 'subscriptions.save':
          final metadata = json(call.arguments);
          sources = [for (final source in sources) if (source['id'] == metadata['id']) {...source, ...metadata} else source];
        case 'subscriptions.delete':
          sources = sources.where((source) => source['id'] != json(call.arguments)['id']).toList();
      }
      return null;
    });
    openForm(tester.element(find.byType(HomePage)), const ProfileDetailsPage(profile: _default));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Node subscriptions'));
    await tester.pumpAndSettle();
    expect(find.byType(SubscriptionsPage), findsOneWidget);
    expect(find.text('Source A'), findsOneWidget);
    expect(find.text('Source B'), findsOneWidget);
    expect(json(calls.singleWhere((call) => call.method == 'subscriptions.list').arguments), {'profileId': 3});
    BoxMenu sourceMenu() => tester.widget<BoxMenu>(find.descendant(of: find.byType(SubscriptionsPage), matching: find.byType(BoxMenu)).first);
    sourceMenu().items.singleWhere((item) => item.label == 'Edit').onPressed!();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).at(0), 'Edited A');
    await _setSubscriptionInterval(tester, '14');
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'subscriptions.save'), isEmpty);
    await tester.tap(find.text('Auto update').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(json(calls.singleWhere((call) => call.method == 'subscriptions.save').arguments), {
      'profileId': 3, 'id': 'source-a', 'name': 'Edited A', 'url': 'https://example.org/a', 'autoUpdate': false, 'interval': 180,
    });
    expect(find.byType(SubscriptionForm), findsNothing);
    expect(find.text('Edited A'), findsOneWidget);
    sourceMenu().items.singleWhere((item) => item.label == 'Update').onPressed!();
    await tester.pumpAndSettle();
    expect(json(calls.singleWhere((call) => call.method == 'subscriptions.update').arguments), {'profileId': 3, 'id': 'source-a'});
    sourceMenu().items.singleWhere((item) => item.label == 'Delete').onPressed!();
    await tester.pumpAndSettle();
    expect(find.text('Its nodes will stay in this profile as local nodes.'), findsOneWidget);
    expect(calls.where((call) => call.method == 'subscriptions.delete'), isEmpty);
    await tester.tap(find.text('Delete').hitTestable());
    await tester.pumpAndSettle();
    expect(json(calls.singleWhere((call) => call.method == 'subscriptions.delete').arguments), {'profileId': 3, 'id': 'source-a'});
    expect(find.text('Edited A'), findsNothing);
    expect(find.text('Source B'), findsOneWidget);
    expect(calls.map((call) => call.method), isNot(contains('nodes.remove')));
    expect(calls.map((call) => call.method), isNot(contains('profiles.save')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('subscription lists refresh after native metadata events and hide during remote sessions', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    var sources = <Json>[];
    var reads = 0;
    await _mount(tester, profiles: [_default], selected: 3, eventController: events, handler: (call) async {
      if (call.method == 'subscriptions.list') { reads++; return sources; }
      return null;
    });
    openForm(tester.element(find.byType(HomePage)), const SubscriptionsPage(profile: _default));
    await tester.pumpAndSettle();
    expect(find.text('No node subscriptions'), findsOneWidget);
    sources = [{'id': 'automatic-source', 'name': 'Updated source', 'url': 'https://example.org/nodes', 'tags': []}];
    events.add({'type': 'profiles', 'value': [{..._default, 'subscriptions': sources}]});
    await tester.pumpAndSettle();
    expect(find.text('Updated source'), findsOneWidget);
    expect(reads, 2);
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 3, 'remote': 'Server', 'remoteConnected': true}});
    await tester.pumpAndSettle();
    expect(find.text('Updated source'), findsNothing);
    expect(find.descendant(of: find.byType(SubscriptionsPage), matching: find.byTooltip('Import from URL')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('automatic subscription reports refresh and remain visible when their source is reopened', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    var sources = <Json>[{'id': 'automatic-source', 'name': 'Automatic source',
      'url': 'https://example.org/mixed', 'tags': ['Supported node'], 'skipped': 0, 'warnings': []}];
    var reads = 0, updates = 0;
    await _mount(tester, profiles: [_default], selected: 3, eventController: events, handler: (call) async {
      if (call.method == 'subscriptions.list') { reads++; return sources; }
      if (call.method == 'subscriptions.update') updates++;
      return null;
    });
    void openSources() { openForm(tester.element(find.byType(HomePage)), const SubscriptionsPage(profile: _default)); }
    openSources();
    await tester.pumpAndSettle();
    expect(find.textContaining('Skipped: 7'), findsNothing);
    sources = [{...sources.single, 'skipped': 7,
      'warnings': [{'reason': 'the transport of this node is not supported by this core', 'count': 7}],
      'updatedAt': 1700000000000}];
    events.add({'type': 'profiles', 'value': [{..._default, 'subscriptions': sources}]});
    await tester.pumpAndSettle();
    expect(find.textContaining('Skipped: 7'), findsOneWidget);
    expect(find.textContaining('the transport of this node is not supported by this core: 7'), findsOneWidget);
    tester.element(find.byType(SubscriptionsPage)).safeNestedPop();
    await tester.pumpAndSettle();
    openSources();
    await tester.pumpAndSettle();
    expect(find.textContaining('Skipped: 7'), findsOneWidget);
    expect(find.textContaining('the transport of this node is not supported by this core: 7'), findsOneWidget);
    expect(reads, 3);
    expect(updates, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('manual and batch subscription updates report their counts and continue after a failed source', (tester) async {
    final sources = <Json>[
      {'id': 'source-a', 'name': 'Source A', 'url': 'https://example.org/a', 'tags': []},
      {'id': 'source-b', 'name': 'Source B', 'url': 'https://example.org/b', 'tags': []},
      {'id': 'source-c', 'name': 'Source C', 'url': 'https://example.org/c', 'tags': []},
    ];
    final profile = {..._default, 'subscriptions': sources};
    final messages = <String>[], updates = <String>[];
    final box = await _mount(tester, profiles: [profile], selected: 3, handler: (call) async {
      if (call.method == 'subscriptions.list') return sources;
      if (call.method == 'subscriptions.update') {
        final id = json(call.arguments)['id'] as String;
        updates.add(id);
        if (id == 'source-b') throw PlatformException(code: 'download', message: 'HTTP 503 Service Unavailable');
        if (id == 'source-c') return {'added': 2, 'skipped': 0, 'warnings': []};
        return {'added': 4, 'skipped': 7,
          'warnings': [{'reason': 'the transport of this node is not supported by this core', 'count': 7}]};
      }
      return null;
    });
    final listener = box.messages.stream.listen(messages.add);
    addTearDown(listener.cancel);
    openForm(tester.element(find.byType(HomePage)), SubscriptionsPage(profile: profile));
    await tester.pumpAndSettle();
    final menu = tester.widget<BoxMenu>(find.descendant(of: find.byType(SubscriptionsPage), matching: find.byType(BoxMenu)).first);
    menu.items.singleWhere((item) => item.label == 'Update').onPressed!();
    await tester.pumpAndSettle();
    expect(messages, ['Source A\nNodes imported: 4, Skipped: 7\nthe transport of this node is not supported by this core: 7']);
    await updateProfileSubscriptions(tester.element(find.byType(HomePage)), profile);
    await tester.pumpAndSettle();
    expect(updates, ['source-a', 'source-a', 'source-b', 'source-c']);
    expect(messages.skip(1), [
      'Profile file · Source A\nNodes imported: 4, Skipped: 7\nthe transport of this node is not supported by this core: 7',
      'HTTP 503 Service Unavailable',
      'Profile file · Source C\nNodes imported: 2, Skipped: 0',
    ]);
    expect(messages.every((message) => !message.contains('undefined') && !message.contains('null')), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('subscription lists discard late refreshes and session responses while retaining their file', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    final oldRefresh = Completer<List<Json>>(), oldSession = Completer<List<Json>>();
    final reads = <Json>[];
    final latest = [{'id': 'latest', 'name': 'Latest source', 'url': 'https://example.org/latest', 'tags': []}];
    await _mount(tester, profiles: [_local, _default], selected: 3, eventController: events, handler: (call) async {
      if (call.method == 'subscriptions.list') {
        reads.add(json(call.arguments));
        if (reads.length == 2) return oldRefresh.future;
        if (reads.length == 4) return oldSession.future;
        return latest;
      }
      return null;
    });
    openForm(tester.element(find.byType(HomePage)), const SubscriptionsPage(profile: _default));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Refresh').last);
    await tester.pump();
    events.add({'type': 'profiles', 'value': [_local, {..._default, 'subscriptions': latest}]});
    await tester.pumpAndSettle();
    oldRefresh.complete([{'id': 'stale', 'name': 'Stale refresh', 'tags': []}]);
    await tester.pumpAndSettle();
    expect(find.text('Latest source'), findsOneWidget);
    expect(find.text('Stale refresh'), findsNothing);
    await tester.tap(find.byTooltip('Refresh').last);
    await tester.pump();
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 2, 'remote': 'Server'}});
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 2}});
    oldSession.complete([{'id': 'stale-session', 'name': 'Stale session', 'tags': []}]);
    await tester.pumpAndSettle();
    expect(reads, List.filled(5, {'profileId': 3}));
    expect(find.text('Latest source'), findsOneWidget);
    expect(find.text('Stale session'), findsNothing);
    final page = tester.widget<BoxPage>(find.descendant(of: find.byType(SubscriptionsPage), matching: find.byType(BoxPage)));
    expect(page.actions.singleWhere((action) => action.tooltip == 'Import from URL').onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('subscription writes serialize across sources and late completion after leaving cannot refresh another file', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    final first = Completer<void>(), second = Completer<void>();
    final updates = <Json>[], reads = <Json>[];
    const sources = [
      {'id': 'source-a', 'name': 'Source A', 'url': 'https://example.org/a', 'tags': []},
      {'id': 'source-b', 'name': 'Source B', 'url': 'https://example.org/b', 'tags': []},
    ];
    await _mount(tester, profiles: [_local, _default], selected: 3, eventController: events, handler: (call) async {
      if (call.method == 'subscriptions.list') { reads.add(json(call.arguments)); return sources; }
      if (call.method == 'subscriptions.update') {
        updates.add(json(call.arguments));
        await (updates.length == 1 ? first.future : second.future);
      }
      return null;
    });
    openForm(tester.element(find.byType(HomePage)), const SubscriptionsPage(profile: _default));
    await tester.pumpAndSettle();
    List<BoxMenu> menus() => tester.widgetList<BoxMenu>(find.descendant(of: find.byType(SubscriptionsPage), matching: find.byType(BoxMenu))).toList();
    final staleMenus = menus();
    staleMenus.first.items.singleWhere((item) => item.label == 'Update').onPressed!();
    await tester.pump();
    expect(menus().expand((menu) => menu.items).every((item) => item.onPressed == null), isTrue);
    final page = tester.widget<BoxPage>(find.descendant(of: find.byType(SubscriptionsPage), matching: find.byType(BoxPage)));
    expect(page.actions.singleWhere((action) => action.tooltip == 'Import from URL').onPressed, isNull);
    staleMenus.last.items.singleWhere((item) => item.label == 'Update').onPressed!();
    await tester.pump();
    expect(updates, [{'profileId': 3, 'id': 'source-a'}]);
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 2}});
    first.complete();
    await tester.pumpAndSettle();
    expect(reads, [{'profileId': 3}, {'profileId': 3}]);
    menus().last.items.singleWhere((item) => item.label == 'Update').onPressed!();
    await tester.pump();
    tester.element(find.byType(SubscriptionsPage)).safeNestedPop();
    await tester.pumpAndSettle();
    expect(find.byType(SubscriptionsPage), findsNothing);
    second.complete();
    await tester.pumpAndSettle();
    expect(updates, [{'profileId': 3, 'id': 'source-a'}, {'profileId': 3, 'id': 'source-b'}]);
    expect(reads, [{'profileId': 3}, {'profileId': 3}]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile detail updates reject repeated presses and stop queued sources after a session change', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    final pending = Completer<void>();
    final updates = <Json>[];
    final box = await _mount(tester, profiles: [{..._default, 'subscriptions': [{'id': 'source-a'}, {'id': 'source-b'}]}],
      selected: 3, eventController: events, handler: (call) async {
      if (call.method == 'subscriptions.update') {
        updates.add(json(call.arguments));
        if (updates.length == 1) { await pending.future; }
      }
      return null;
    });
    openForm(tester.element(find.byType(HomePage)), const ProfileDetailsPage(profile: _default));
    await tester.pumpAndSettle();
    IconButtonData updateAction() => tester.widget<BoxPage>(find.descendant(of: find.byType(ProfileDetailsPage),
      matching: find.byType(BoxPage))).actions.singleWhere((action) => action.tooltip == 'Update');
    final staleAction = updateAction();
    staleAction.onPressed!();
    staleAction.onPressed!();
    await tester.pump();
    expect(updateAction().onPressed, isNull);
    expect(updateAction().isLoading, isTrue);
    expect(updates, [{'profileId': 3, 'id': 'source-a'}]);
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 3, 'remote': 'Server'}});
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 3}});
    await tester.pump();
    expect(box.sessionRevision, 2);
    pending.complete();
    await tester.pumpAndSettle();
    expect(updates, [{'profileId': 3, 'id': 'source-a'}]);
    expect(updateAction().isLoading, isFalse);
    updateAction().onPressed!();
    await tester.pumpAndSettle();
    expect(updates, [
      {'profileId': 3, 'id': 'source-a'}, {'profileId': 3, 'id': 'source-a'}, {'profileId': 3, 'id': 'source-b'},
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('update all stops queued files when a remote session was entered and left', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    final pending = Completer<void>();
    final updates = <String>[];
    final box = await _mount(tester, profiles: [_remote, {..._local, 'subscriptions': [{'id': 'source-a'}]}],
      eventController: events, handler: (call) async {
      if (call.method == 'profiles.update') { updates.add(call.method); await pending.future; }
      if (call.method == 'subscriptions.update') updates.add(call.method);
      return null;
    });
    await _profiles(tester);
    await tester.tap(find.byTooltip('More').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update all'));
    // The menu runs its picked action after the returning popup has landed.
    for (var frame = 0; frame < 12 && updates.isEmpty; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(updates, ['profiles.update']);
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 1, 'remote': 'Server'}});
    events.add({'type': 'dashboard', 'value': {'status': 'Stopped', 'selectedProfileId': 1}});
    await tester.pump();
    expect(box.sessionRevision, 2);
    pending.complete();
    await tester.pumpAndSettle();
    expect(updates, ['profiles.update']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('closing the profiles page while its menu returns does not start queued updates', (tester) async {
    final updates = <String>[];
    await _mount(tester, profiles: [_remote, {..._local, 'subscriptions': [{'id': 'source-a'}]}], handler: (call) async {
      if (call.method == 'profiles.update' || call.method == 'subscriptions.update') updates.add(call.method);
      return null;
    });
    await _profiles(tester);
    await tester.tap(find.byTooltip('More').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update all'));
    await tester.pump();
    // Removing the host closes the returning popup and releases its queued action.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(updates, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('subscription drafts can be canceled without writes and saving blocks dismissal until completion', (tester) async {
    final pending = Completer<Json>();
    final imports = <Json>[];
    await _mount(tester, selected: 2, nodes: {'profileId': 2, 'profileRevision': 'local-r', 'nodes': []}, handler: (call) async {
      if (call.method == 'subscriptions.import') { imports.add(json(call.arguments)); return pending.future; }
      return null;
    });
    const initial = {'name': 'Initial source', 'url': 'https://example.org/nodes'};
    openSubscriptionImport(tester.element(find.byType(HomePage)), initial);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Unsaved draft');
    await tester.pump();
    final discard = SheetDismissScope.of(tester.element(find.byType(SubscriptionForm)))!.value!();
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsOneWidget);
    expect(imports, isEmpty);
    await tester.tap(find.text('Discard').hitTestable());
    await tester.pumpAndSettle();
    await discard;
    expect(find.byType(SubscriptionForm), findsNothing);
    expect(imports, isEmpty);
    openSubscriptionImport(tester.element(find.byType(HomePage)), initial);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pump();
    final guard = tester.widget<BoxEditGuard>(find.descendant(of: find.byType(SubscriptionForm), matching: find.byType(BoxEditGuard)));
    expect(guard.busy, isTrue);
    await SheetDismissScope.of(tester.element(find.byType(SubscriptionForm)))!.value!();
    await tester.pump();
    expect(find.byType(SubscriptionForm), findsOneWidget);
    expect(find.text('Discard changes?'), findsNothing);
    pending.complete({'added': 1, 'source': {'id': 'source-a'}});
    await tester.pumpAndSettle();
    expect(find.byType(SubscriptionForm), findsNothing);
    expect(imports, [{'profileId': 2, 'profileRevision': 'local-r', 'name': 'Initial source',
      'url': 'https://example.org/nodes', 'autoUpdate': true, 'interval': 60}]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('binary subscription metadata survives the import form', (tester) async {
    Json? saved;
    await _mount(tester, handler: (call) async {
      if (call.method == 'profiles.save') saved = json(call.arguments);
      return null;
    });
    const imported = {'name': 'Imported subscription', 'content': '{}', 'remote': true,
      'url': 'https://example.com/config.json', 'autoUpdate': false, 'interval': 120, 'updatedAt': 1700000000000};
    openForm(tester.element(find.byType(HomePage)), const ProfileForm(initial: imported));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();
    expect(saved, imported);
    expect(find.byType(ProfileForm), findsNothing);
  });
}
