import 'package:flutter/services.dart' show TextInputAction;

import '../widgets.dart';
import '../components/form.dart';
import 'breakpoints.dart';
import 'configuration.dart';

const _monospace = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.6);

/// Extracts the target hostname from a captured request or domain-only record.
String extractCaptureHost(Json metadata, Json request) {
  final direct = (metadata['host'] as String? ?? '').trim();
  if (direct.isNotEmpty) return _stripHostPort(direct);
  final rawUrl = (request['url'] as String? ?? '').trim();
  final parsed = Uri.tryParse(rawUrl);
  if (parsed != null && parsed.host.isNotEmpty) return parsed.host;
  final destination = (metadata['destination'] as String? ?? '').trim();
  if (destination.isNotEmpty) return _stripHostPort(destination);
  return '';
}

String _stripHostPort(String value) {
  if (value.startsWith('[')) {
    final end = value.indexOf(']');
    if (end > 1) return value.substring(1, end);
  }
  final colon = value.lastIndexOf(':');
  if (colon > 0 && value.indexOf(':') == colon) {
    final port = int.tryParse(value.substring(colon + 1));
    if (port != null && port >= 1 && port <= 65535) return value.substring(0, colon);
  }
  return value;
}

/// Builds a prefilled breakpoint rule matching this request's method and endpoint.
Json buildBreakpointPrefill(Json request) {
  final rawUrl = (request['url'] as String? ?? '').trim();
  var matchUrl = rawUrl;
  final uri = Uri.tryParse(rawUrl);
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty) {
    final port = uri.hasPort ? ':${uri.port}' : '';
    matchUrl = '${uri.scheme}://${uri.host}$port${uri.path}';
  }
  final method = (request['method'] as String? ?? '').trim().toUpperCase();
  return {
    'enabled': true,
    if (matchUrl.isNotEmpty) 'url': matchUrl,
    if (method.isNotEmpty) 'method': method,
    'request': true,
    'response': false,
  };
}

/// Builds an anchored regex matching the request's host and path.
String buildUrlRegexPattern(String rawUrl, {bool captureSuffix = false}) {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
    return r'^https?://example\.com/(.*)';
  }
  final port = uri.hasPort ? ':${uri.port}' : '';
  final path = uri.path.isEmpty ? '/' : uri.path;
  final escaped = RegExp.escape('${uri.host}$port$path');
  return captureSuffix ? '^https?://$escaped(.*)' : '^https?://$escaped(?:\\?.*)?\$';
}

/// Computes prefilled fields for a quick Map Local rule from a captured exchange.
({String pattern, int status, String contentType, String body}) buildMapLocalInitial(
  Json request,
  Json response,
  Json responsePreview,
) {
  final url = request['url'] as String? ?? '';
  final rawStatus = (response['status'] as num?)?.toInt();
  final status = rawStatus != null && rawStatus >= 100 && rawStatus <= 599 ? rawStatus : 200;
  var contentType = '';
  for (final header in rows(response['headers'])) {
    if ((header['name']?.toString() ?? '').toLowerCase() == 'content-type') {
      contentType = (header['value']?.toString() ?? '').trim();
      break;
    }
  }
  if (contentType.isEmpty) contentType = 'application/json';
  final previewText = responsePreview['encoding'] == 'text' ? (responsePreview['text'] as String? ?? '') : '';
  return (
    pattern: buildUrlRegexPattern(url),
    status: status,
    contentType: contentType,
    body: previewText.isNotEmpty ? previewText : '{}',
  );
}

/// Computes prefilled fields for a quick Map Remote rule from a captured request.
({String pattern, String replacement}) buildMapRemoteInitial(Json request) {
  final url = (request['url'] as String? ?? '').trim();
  final uri = Uri.tryParse(url);
  var replacement = url;
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty) {
    final port = uri.hasPort ? ':${uri.port}' : '';
    final path = uri.path.isEmpty ? '/' : uri.path;
    replacement = '${uri.scheme}://${uri.host}$port$path\$1';
  }
  return (pattern: buildUrlRegexPattern(url, captureSuffix: true), replacement: replacement);
}

typedef BusyRunner = Future<void> Function(Future<void> Function() work);

/// Opens a prefilled breakpoint rule editor and appends the saved rule to the local core.
Future<void> createBreakpointFromRequest(
  BuildContext context,
  BoxController box,
  Json request, {
  BusyRunner? runBusy,
}) async {
  if (box.remote) return;
  final session = box.sessionRevision;
  final created = await openForm<Json>(
    context,
    BreakpointRulePage(rule: buildBreakpointPrefill(request), allowDelete: false),
  );
  if (created == null || created['delete'] == true || !context.mounted || box.remote || box.sessionRevision != session) {
    return;
  }
  Future<void> save() async {
    try {
      final current = json(await box.call('capture.breakpoints'));
      if (!context.mounted || box.remote || box.sessionRevision != session) return;
      final config = json(current['config']);
      final nextRules = [...rows(config['rules']), created];
      await box.call('capture.breakpoints.set', {'config': {'enabled': true, 'rules': nextRules}});
      if (context.mounted) box.messages.add(context.tr('Breakpoint added'));
    } catch (failure) {
      if (context.mounted) box.report(failure);
    }
  }
  await (runBusy != null ? runBusy(save) : save());
}

/// Opens a prefilled Map Local editor and appends the rule to the selected profile.
Future<void> createMapLocalFromRequest(
  BuildContext context,
  BoxController box,
  Json request,
  Json response,
  Json responsePreview, {
  BusyRunner? runBusy,
}) async {
  if (box.remote) return;
  final profile = box.selectedProfile;
  if (profile == null) {
    box.messages.add(context.tr('Select a profile first'));
    return;
  }
  final session = box.sessionRevision;
  final initial = buildMapLocalInitial(request, response, responsePreview);
  final result = await openForm<Json>(
    context,
    QuickMapLocalPage(
      pattern: initial.pattern,
      status: initial.status,
      contentType: initial.contentType,
      body: initial.body,
    ),
  );
  if (result == null || !context.mounted || box.remote || box.sessionRevision != session) return;
  Future<void> save() async {
    final saved = await _appendHttpRewriteRule(
      box: box,
      profile: profile,
      listKey: 'map_local',
      rule: json(result['rule']),
      enableRewrite: result['enableRewrite'] == true,
      session: session,
    );
    if (saved && context.mounted) box.messages.add(context.tr('Map Local rule added'));
  }
  await (runBusy != null ? runBusy(save) : save());
}

/// Opens a prefilled Map Remote editor and appends the rule to the selected profile.
Future<void> createMapRemoteFromRequest(
  BuildContext context,
  BoxController box,
  Json request, {
  BusyRunner? runBusy,
}) async {
  if (box.remote) return;
  final profile = box.selectedProfile;
  if (profile == null) {
    box.messages.add(context.tr('Select a profile first'));
    return;
  }
  final session = box.sessionRevision;
  final initial = buildMapRemoteInitial(request);
  final result = await openForm<Json>(
    context,
    QuickMapRemotePage(pattern: initial.pattern, replacement: initial.replacement),
  );
  if (result == null || !context.mounted || box.remote || box.sessionRevision != session) return;
  Future<void> save() async {
    final saved = await _appendHttpRewriteRule(
      box: box,
      profile: profile,
      listKey: 'map_remote',
      rule: json(result['rule']),
      enableRewrite: result['enableRewrite'] == true,
      session: session,
    );
    if (saved && context.mounted) box.messages.add(context.tr('Map Remote rule added'));
  }
  await (runBusy != null ? runBusy(save) : save());
}

/// Adds [host] to `experimental.mitm.hosts` of the currently selected profile.
Future<void> addHostToMitm(BuildContext context, BoxController box, String host) async {
  if (box.remote || host.isEmpty) return;
  final profile = box.selectedProfile;
  if (profile == null) {
    box.messages.add(context.tr('Select a profile first'));
    return;
  }
  final session = box.sessionRevision;
  final store = ProfileConfigStore(box, profile);
  try {
    await store.load();
    if (box.remote || box.sessionRevision != session) return;
    if (!store.ready) {
      if (store.error != null) box.report(store.error!);
      return;
    }
    final mitm = Map<String, dynamic>.of(json(store.value(MitmConfigPage.path)));
    final existing = (mitm['hosts'] as List? ?? const []).map((item) => item.toString()).toList();
    final lower = host.toLowerCase();
    if (existing.any((entry) => entry.trim().toLowerCase() == lower)) {
      if (context.mounted) box.messages.add(context.tr('Domain is already in MITM list'));
      return;
    }
    mitm['hosts'] = [...existing, host];
    final saved = await store.set(MitmConfigPage.path, mitm, expectedRevision: store.revision);
    if (saved && context.mounted) {
      box.messages.add('${context.tr('Added to MITM domains')}: $host');
    }
  } finally {
    store.dispose();
  }
}

Future<bool> _appendHttpRewriteRule({
  required BoxController box,
  required Json profile,
  required String listKey,
  required Json rule,
  required bool enableRewrite,
  required int session,
}) async {
  final store = ProfileConfigStore(box, profile);
  try {
    await store.load();
    if (box.remote || box.sessionRevision != session) return false;
    if (!store.ready) {
      if (store.error != null) box.report(store.error!);
      return false;
    }
    final rewrite = Map<String, dynamic>.of(json(store.value(HttpRewriteConfigPage.path)));
    final existing = store.items([...HttpRewriteConfigPage.path, listKey]);
    rewrite[listKey] = [...existing, rule];
    if (enableRewrite) rewrite['enabled'] = true;
    return await store.set(HttpRewriteConfigPage.path, rewrite, expectedRevision: store.revision);
  } finally {
    store.dispose();
  }
}

class QuickMapLocalPage extends StatefulWidget {
  const QuickMapLocalPage({
    super.key,
    required this.pattern,
    required this.status,
    required this.contentType,
    required this.body,
  });

  final String pattern;
  final int status;
  final String contentType;
  final String body;

  @override State<QuickMapLocalPage> createState() => _QuickMapLocalPageState();
}

class _QuickMapLocalPageState extends State<QuickMapLocalPage> {
  late final _pattern = TextEditingController(text: widget.pattern);
  late final _status = TextEditingController(text: '${widget.status}');
  late final _contentType = TextEditingController(text: widget.contentType);
  late final _body = TextEditingController(text: widget.body);
  bool _enableRewrite = true;
  bool _dirty = false;
  String? _issue;

  @override void dispose() {
    _pattern.dispose();
    _status.dispose();
    _contentType.dispose();
    _body.dispose();
    super.dispose();
  }

  void _changed(VoidCallback update) => setState(() {
    update();
    _dirty = true;
    _issue = null;
  });

  void _save() {
    final pattern = _pattern.text.trim();
    final status = int.tryParse(_status.text.trim());
    final contentType = _contentType.text.trim();
    String? issue;
    if (pattern.isEmpty) {
      issue = 'Enter a valid regular expression';
    } else {
      try { RegExp(pattern); } on FormatException { issue = 'Enter a valid regular expression'; }
    }
    issue ??= (status == null || status < 100 || status > 599) ? 'Status must be between 100 and 599' : null;
    if (issue != null) {
      setState(() => _issue = issue);
      return;
    }
    setState(() => _dirty = false);
    context.safeNestedPop<Json>({
      'enableRewrite': _enableRewrite,
      'rule': {
        'pattern': pattern,
        'status': status,
        'data_type': 'text',
        'data': _body.text,
        if (contentType.isNotEmpty) 'headers': [{'name': 'Content-Type', 'value': contentType}],
      },
    });
  }

  @override Widget build(BuildContext context) => BoxEditGuard(
    dirty: _dirty,
    child: FormPage(
      title: 'Map Local',
      onSave: _save,
      error: _issue == null ? null : context.tr(_issue!),
      children: [
        generateSection(items: [
          FormRow(
            title: context.tr('URL regex'),
            invalid: _issue == 'Enter a valid regular expression',
            trailing: FormRowTextField(
              key: const ValueKey('quick-map-local-pattern'),
              controller: _pattern,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => _changed(() {}),
            ),
          ),
          FormRow(
            title: context.tr('Status'),
            invalid: _issue == 'Status must be between 100 and 599',
            trailing: FormRowTextField(
              key: const ValueKey('quick-map-local-status'),
              controller: _status,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => _changed(() {}),
            ),
          ),
          FormRow(
            title: context.tr('Content-Type'),
            trailing: FormRowTextField(
              key: const ValueKey('quick-map-local-content-type'),
              controller: _contentType,
              textInputAction: TextInputAction.next,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => _changed(() {}),
            ),
          ),
          FormRow(
            key: const ValueKey('quick-map-local-enable-rewrite'),
            title: context.tr('Enable HTTP rewriting'),
            onPressed: () => _changed(() => _enableRewrite = !_enableRewrite),
            trailing: Switch(value: _enableRewrite, onChanged: (value) => _changed(() => _enableRewrite = value)),
          ),
        ]),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: BoxField(
            label: context.tr('Body'),
            borderRadius: AppRadius.md,
            child: TextField(
              key: const ValueKey('quick-map-local-body'),
              controller: _body,
              minLines: 4,
              maxLines: 14,
              keyboardType: TextInputType.multiline,
              autocorrect: false,
              enableSuggestions: false,
              smartDashesType: SmartDashesType.disabled,
              smartQuotesType: SmartQuotesType.disabled,
              style: _monospace,
              onChanged: (_) => _changed(() {}),
            ),
          ),
        ),
      ],
    ),
  );
}

class QuickMapRemotePage extends StatefulWidget {
  const QuickMapRemotePage({super.key, required this.pattern, required this.replacement});
  final String pattern;
  final String replacement;
  @override State<QuickMapRemotePage> createState() => _QuickMapRemotePageState();
}

class _QuickMapRemotePageState extends State<QuickMapRemotePage> {
  late final _pattern = TextEditingController(text: widget.pattern);
  late final _replacement = TextEditingController(text: widget.replacement);
  bool _preserveHost = false;
  bool _enableRewrite = true;
  bool _dirty = false;
  String? _issue;

  @override void dispose() {
    _pattern.dispose();
    _replacement.dispose();
    super.dispose();
  }

  void _changed(VoidCallback update) => setState(() {
    update();
    _dirty = true;
    _issue = null;
  });

  void _save() {
    final pattern = _pattern.text.trim();
    final replacement = _replacement.text.trim();
    String? issue;
    if (pattern.isEmpty) {
      issue = 'Enter a valid regular expression';
    } else {
      try { RegExp(pattern); } on FormatException { issue = 'Enter a valid regular expression'; }
    }
    if (issue == null && !(replacement.startsWith('http://') || replacement.startsWith('https://'))) {
      issue = 'Enter an http:// or https:// target URL';
    }
    if (issue != null) {
      setState(() => _issue = issue);
      return;
    }
    setState(() => _dirty = false);
    context.safeNestedPop<Json>({
      'enableRewrite': _enableRewrite,
      'rule': {
        'pattern': pattern,
        'replacement': replacement,
        if (_preserveHost) 'preserve_host': true,
      },
    });
  }

  @override Widget build(BuildContext context) => BoxEditGuard(
    dirty: _dirty,
    child: FormPage(
      title: 'Map Remote',
      onSave: _save,
      error: _issue == null ? null : context.tr(_issue!),
      children: [
        generateSection(
          footer: context.tr('Captured regex groups like \$1 can be referenced in the target URL.'),
          items: [
            FormRow(
              title: context.tr('URL regex'),
              invalid: _issue == 'Enter a valid regular expression',
              trailing: FormRowTextField(
                key: const ValueKey('quick-map-remote-pattern'),
                controller: _pattern,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) => _changed(() {}),
              ),
            ),
            FormRow(
              title: context.tr('Target URL'),
              invalid: _issue == 'Enter an http:// or https:// target URL',
              trailing: FormRowTextField(
                key: const ValueKey('quick-map-remote-replacement'),
                controller: _replacement,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.done,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) => _changed(() {}),
              ),
            ),
            FormRow(
              key: const ValueKey('quick-map-remote-preserve-host'),
              title: context.tr('Preserve Host header'),
              onPressed: () => _changed(() => _preserveHost = !_preserveHost),
              trailing: Switch(value: _preserveHost, onChanged: (value) => _changed(() => _preserveHost = value)),
            ),
            FormRow(
              key: const ValueKey('quick-map-remote-enable-rewrite'),
              title: context.tr('Enable HTTP rewriting'),
              onPressed: () => _changed(() => _enableRewrite = !_enableRewrite),
              trailing: Switch(value: _enableRewrite, onChanged: (value) => _changed(() => _enableRewrite = value)),
            ),
          ],
        ),
      ],
    ),
  );
}
