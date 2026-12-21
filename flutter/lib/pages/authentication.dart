import 'dart:async';
import 'package:flutter/services.dart';
import '../widgets.dart';

bool sameVPNTarget(Json first, Json second) =>
  first['challengeId'] != null && first['endpointType'] == second['endpointType'] &&
  first['endpointTag'] == second['endpointTag'] &&
  first['challengeId'] == second['challengeId'];

class AuthenticationPage extends StatefulWidget {
  const AuthenticationPage({super.key, required this.challenge});
  final Json challenge;
  @override State<AuthenticationPage> createState() => _AuthenticationPageState();
}

class _AuthenticationPageState extends State<AuthenticationPage> {
  final _controllers = <String, TextEditingController>{};
  final _values = <String, String>{};
  Timer? _countdown;
  bool _busy = false, _complete = false;
  BoxController? _box;
  Json get _target => json(widget.challenge['target']);
  List<Json> get _fields => rows(json(widget.challenge['form'])['fields']);
  int get _deadline => (widget.challenge['deadline'] as num? ?? 0).toInt();
  int get _remaining => (_deadline - DateTime.now().millisecondsSinceEpoch ~/ 1000).clamp(0, 1 << 53).toInt();

  @override void initState() {
    super.initState();
    for (final field in _fields) {
      final key = field['submissionKey'].toString();
      _values[key] = field['value'] as String? ?? '';
      _controllers[key] = TextEditingController(text: _values[key]);
    }
    if (_deadline > 0) {
      _countdown = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted || _remaining == 0) timer.cancel();
        if (mounted) setState(() {});
      });
    }
  }
  @override void didChangeDependencies() { super.didChangeDependencies(); _box ??= context.box; }
  @override void dispose() {
    _countdown?.cancel();
    for (final controller in _controllers.values) { controller.dispose(); }
    if (!_complete) _box?.act('tools.vpn.cancel', {'target': _target});
    super.dispose();
  }
  Future<void> _submit() async {
    setState(() => _busy = true);
    final values = <String, String>{
      for (final field in _fields) field['submissionKey'].toString():
        field['kind'] == 'select' ? _values[field['submissionKey']] ?? '' : _controllers[field['submissionKey']]!.text,
    };
    final ok = await _box!.act('tools.vpn.submit', {'target': _target, 'values': values});
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) { _complete = true; Navigator.pop(context); }
  }
  @override Widget build(BuildContext context) {
    final challenge = widget.challenge;
    final browser = json(challenge['browser']);
    final hasForm = challenge['form'] is Map;
    final expired = _deadline > 0 && _remaining == 0;
    return BoxEditGuard(dirty: false, busy: _busy, child: BoxPage(title: 'Authentication', loading: _busy, children: [
      for (final key in ['banner', 'message', 'error'])
        if ((challenge[key] ?? '') != '') Padding(padding: const EdgeInsets.all(16), child: SelectableText(challenge[key].toString())),
      if (_deadline > 0) Padding(padding: const EdgeInsets.all(16),
        child: Text('${_remaining ~/ 60}:${(_remaining % 60).toString().padLeft(2, '0')}')),
      for (final field in _fields)
        if (field['kind'] == 'select') IgnorePointer(ignoring: _busy || expired, child: ListItem<String>.options(
          title: Text((field['label'] ?? field['name']).toString()),
          options: rows(field['options']).map((o) => o['value'].toString()).toList(),
          value: _values[field['submissionKey']] ?? '',
          textBuilder: (value) => rows(field['options']).firstWhere((o) => o['value'] == value, orElse: () => {'label': value})['label'].toString(),
          onChanged: (value) => setState(() => _values[field['submissionKey'].toString()] = value),
        )) else Padding(padding: const EdgeInsets.all(16), child: BoxField(
          label: (field['label'] ?? field['name']).toString(), child: TextField(
          controller: _controllers[field['submissionKey']], obscureText: field['kind'] == 'password',
          enabled: !_busy && !expired, autocorrect: false, enableSuggestions: false,
        ))),
      if (hasForm) Padding(padding: const EdgeInsets.all(16), child: FilledButton(
        onPressed: _busy || expired ? null : _submit,
        child: Text(context.tr(_fields.isEmpty ? 'Continue' : 'Submit')),
      )) else if (browser.isNotEmpty) generateSection(title: context.tr('Authentication'), items: [
        ListItem(title: Text(context.tr('Open sign-in page')), onTap: _busy || expired ? null : () async {
          if (browser['headers'] is Map) {
            await _box!.act('url.open', {'url': browser['url']});
          } else {
            final completed = await openPage<bool>(context, AuthBrowser(target: _target));
            if (completed == true && context.mounted) { _complete = true; Navigator.pop(context); }
          }
        }),
        ListItem(title: Text(context.tr('Enter authentication response')), onTap: _busy || expired ? null : () async {
          final completed = await openForm<bool>(context, VPNBrowserResponsePage(target: _target, browser: browser));
          if (completed == true && context.mounted) { _complete = true; Navigator.pop(context); }
        }),
      ]) else if ((challenge['openURL'] as String? ?? '').isNotEmpty) ListItem(
        title: Text(context.tr('Open sign-in page')), subtitle: SelectableText(challenge['openURL'].toString()),
        onTap: expired ? null : () => _box!.act('url.open', {'url': challenge['openURL']}),
      ),
    ]));
  }
}

class AuthBrowser extends StatefulWidget {
  const AuthBrowser({super.key, required this.target});
  final Json target;
  @override State<AuthBrowser> createState() => _AuthBrowserState();
}
class _AuthBrowserState extends State<AuthBrowser> {
  StreamSubscription<Json>? _subscription;
  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _subscription ??= context.box.browserEvents.stream.listen((event) {
      if (sameVPNTarget(json(event['target']), widget.target) && mounted) Navigator.pop(context, event['success'] == true);
    });
  }
  @override void dispose() { _subscription?.cancel(); super.dispose(); }
  @override Widget build(BuildContext context) => Scaffold(title: context.tr('Authentication'), body: Padding(
    padding: EdgeInsets.only(top: context.contentTopPadding, bottom: context.bottomInset),
    child: AndroidView(viewType: 'io.ericlee.bfa/vpn',
      creationParams: {'target': widget.target},
      creationParamsCodec: const StandardMessageCodec()),
  ));
}

class VPNBrowserResponsePage extends StatefulWidget {
  const VPNBrowserResponsePage({super.key, required this.target, required this.browser});
  final Json target, browser;
  @override State<VPNBrowserResponsePage> createState() => _VPNBrowserResponsePageState();
}
class _VPNBrowserResponsePageState extends State<VPNBrowserResponsePage> {
  final _url = TextEditingController();
  final _cookies = <String, TextEditingController>{};
  final _headers = <String, TextEditingController>{};
  bool _busy = false;
  @override void initState() {
    super.initState();
    final cookies = json(widget.browser['cookies']);
    _url.text = cookies['finalURL'] as String? ?? '';
    for (final name in <String>{
      ...(cookies['names'] as List? ?? []).whereType<String>(),
      ...(cookies['earlyNames'] as List? ?? []).whereType<String>(),
    }) { _cookies[name] = TextEditingController(); }
    final headers = json(widget.browser['headers']);
    for (final name in <String>{
      ...(headers['required'] as List? ?? []).whereType<String>(),
      ...(headers['alternatives'] as List? ?? []).whereType<String>(),
    }) { _headers[name] = TextEditingController(); }
  }
  @override void dispose() {
    _url.dispose();
    for (final controller in [..._cookies.values, ..._headers.values]) { controller.dispose(); }
    super.dispose();
  }
  Future<void> _submit() async {
    setState(() => _busy = true);
    final ok = await context.box.act('tools.vpn.browser', {
      'target': widget.target, 'finalURL': _url.text,
      'cookies': [for (final entry in _cookies.entries) if (entry.value.text.isNotEmpty)
        {'name': entry.key, 'value': entry.value.text}],
      'headers': [for (final entry in _headers.entries) if (entry.value.text.isNotEmpty)
        {'name': entry.key, 'values': entry.value.text.split('\n').where((value) => value.isNotEmpty).toList()}],
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) Navigator.pop(context, true);
  }
  Widget _field(String label, TextEditingController controller, {bool secret = false}) =>
    Padding(padding: const EdgeInsets.all(16), child: BoxField(label: label, child: TextField(
      controller: controller, enabled: !_busy, obscureText: secret,
      autocorrect: false, enableSuggestions: false,
    )));
  @override Widget build(BuildContext context) => BoxEditGuard(dirty: false, busy: _busy,
    child: BoxPage(title: 'Authentication', loading: _busy, children: [
      _field(context.tr('Final URL'), _url),
      if (_cookies.isNotEmpty) generateSection(title: context.tr('Cookies'), items: [
        for (final entry in _cookies.entries) _field(entry.key, entry.value, secret: true),
      ]),
      if (_headers.isNotEmpty) generateSection(title: context.tr('Headers'), items: [
        for (final entry in _headers.entries) _field(entry.key, entry.value, secret: true),
      ]),
      Padding(padding: const EdgeInsets.all(16), child: FilledButton(onPressed: _busy ? null : _submit,
        child: Text(context.tr('Submit')))),
    ]));
}
