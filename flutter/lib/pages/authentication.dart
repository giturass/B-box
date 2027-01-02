import 'dart:async';
import 'package:flutter/services.dart';
import '../widgets.dart';

bool sameVPNTarget(Json first, Json second) =>
  first['challengeId'] != null && first['endpointType'] == second['endpointType'] &&
  first['endpointTag'] == second['endpointTag'] &&
  first['challengeId'] == second['challengeId'];

class VPNAuthentication extends StatelessWidget {
  const VPNAuthentication({super.key, required this.challenge});
  final Json challenge;

  @override Widget build(BuildContext context) {
    final links = json(challenge['links']);
    final target = json(challenge['target']);
    final input = challenge['form'] is Map || challenge['browser'] is Map;
    if (!input && ['username', 'banner', 'message', 'error'].every((key) => (challenge[key] ?? '') == '') &&
        rows(links['urls']).isEmpty && links['canRequestDeviceCode'] != true) {
      return const SizedBox.shrink();
    }
    return generateSection(title: context.tr('Authentication'), items: [
      if (input)
        ListItem.open(title: Text(context.tr('Authenticate')), widget: AuthenticationPage(challenge: challenge))
      else ...[
        if ((challenge['username'] ?? '') != '')
          ListItem(title: Text(context.tr('Username')), trailing: Text(challenge['username'].toString())),
        for (final key in ['banner', 'message', 'error'])
          if ((challenge[key] ?? '') != '') ListItem(title: SelectableText(challenge[key].toString())),
      ],
      for (final link in rows(links['urls']))
        if ((link['url'] ?? '') != '') AuthURL(
          url: link['url'] as String, local: link['local'] == true, code: link['code'] as String? ?? '',
          deadline: (link['deadline'] as num? ?? 0).toInt(),
        ),
      if (links['canRequestDeviceCode'] == true) _DeviceCodeRequest(
        key: ValueKey((target['endpointType'], target['endpointTag'], target['challengeId'])), target: target),
    ]);
  }
}

class _DeviceCodeRequest extends StatefulWidget {
  const _DeviceCodeRequest({super.key, required this.target});
  final Json target;
  @override State<_DeviceCodeRequest> createState() => _DeviceCodeRequestState();
}

class _DeviceCodeRequestState extends State<_DeviceCodeRequest> {
  bool _busy = false;
  @override Widget build(BuildContext context) => ListItem(
    title: Text(context.tr('Request device code')),
    trailing: _busy ? const ActivityIndicator(size: 20) : null,
    onTap: _busy ? null : () async {
      setState(() => _busy = true);
      await context.box.act('tools.vpn.requestDeviceCode', {'target': widget.target});
      if (mounted) setState(() => _busy = false);
    },
  );
}

class AuthURL extends StatefulWidget {
  const AuthURL({super.key, required this.url, this.local = false, this.code = '', this.deadline = 0});
  final String url, code;
  final bool local;
  final int deadline;
  @override State<AuthURL> createState() => _AuthURLState();
}

class _AuthURLState extends State<AuthURL> {
  Timer? _expiry;
  bool _showQR = false;

  @override void initState() {
    super.initState();
    _scheduleExpiry();
  }
  @override void didUpdateWidget(AuthURL oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.url != oldWidget.url) _showQR = false;
    if (widget.deadline != oldWidget.deadline) _scheduleExpiry();
  }
  void _scheduleExpiry() {
    _expiry?.cancel();
    final remaining = widget.deadline * 1000 - DateTime.now().millisecondsSinceEpoch;
    if (remaining > 0) _expiry = Timer(Duration(milliseconds: remaining), () => setState(() {}));
  }
  @override void dispose() {
    _expiry?.cancel();
    super.dispose();
  }
  Widget _copy(String text) => IconButton(
    tooltip: context.tr('Copy'), icon: const GlyphIcon(AppGlyphs.copy),
    onPressed: () => Clipboard.setData(ClipboardData(text: text)),
  );
  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.state);
    final expires = widget.deadline * 1000;
    if (expires > 0 && expires <= DateTime.now().millisecondsSinceEpoch) {
      return ListItem(title: Text(context.tr('Expired')));
    }
    final copyOnly = widget.local && box.remote;
    final withCode = widget.code.isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (withCode) ListItem(title: Text(widget.code), trailing: _copy(widget.code)),
      ListItem(
        title: Text(context.tr(copyOnly ? 'Local sign-in link' : withCode ? 'Open verification page' : 'Open sign-in page')),
        leading: copyOnly ? null : const GlyphIcon(AppGlyphs.openExternal),
        trailing: _copy(widget.url),
        onTap: copyOnly ? null : () => box.act('url.open', {'url': widget.url}),
      ),
      if (expires > 0) ListItem(title: Text(context.tr('Expires at')), trailing: Text(localDate(expires))),
      if (!widget.local) ...[
        if (!withCode) ListItem(
          title: Text(context.tr('QR code')), leading: const GlyphIcon(AppGlyphs.qrCode),
          onTap: () => setState(() => _showQR = !_showQR),
        ),
        if (withCode || _showQR) Center(child: QrCodeView(data: widget.url)),
      ],
    ]);
  }
}

class AuthenticationPage extends StatefulWidget {
  const AuthenticationPage({super.key, required this.challenge});
  final Json challenge;
  @override State<AuthenticationPage> createState() => _AuthenticationPageState();
}

class _AuthenticationPageState extends State<AuthenticationPage> {
  final _controllers = <String, TextEditingController>{};
  final _values = <String, String>{};
  Timer? _countdown;
  bool _busy = false;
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
  @override void dispose() {
    _countdown?.cancel();
    for (final controller in _controllers.values) { controller.dispose(); }
    super.dispose();
  }
  Future<void> _submit() async {
    setState(() => _busy = true);
    final values = <String, String>{
      for (final field in _fields) field['submissionKey'].toString():
        field['kind'] == 'select' ? _values[field['submissionKey']] ?? '' : _controllers[field['submissionKey']]!.text,
    };
    final ok = await context.box.act('tools.vpn.submit', {'target': _target, 'values': values});
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) Navigator.pop(context);
  }
  @override Widget build(BuildContext context) {
    final challenge = widget.challenge;
    final browser = json(challenge['browser']);
    final hasForm = challenge['form'] is Map;
    final expired = _deadline > 0 && _remaining == 0;
    return BoxEditGuard(dirty: false, busy: _busy, child: BoxPage(title: 'Authentication', loading: _busy, children: [
      for (final key in ['username', 'banner', 'message', 'error'])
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
            await context.box.act('url.open', {'url': browser['url']});
          } else {
            final completed = await openPage<bool>(context, AuthBrowser(target: _target));
            if (completed == true && context.mounted) Navigator.pop(context);
          }
        }),
        ListItem(title: Text(context.tr('Enter authentication response')), onTap: _busy || expired ? null : () async {
          final completed = await openForm<bool>(context, VPNBrowserResponsePage(target: _target, browser: browser));
          if (completed == true && context.mounted) Navigator.pop(context);
        }),
      ]),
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
