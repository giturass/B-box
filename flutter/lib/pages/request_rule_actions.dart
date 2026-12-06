import 'dart:convert' show base64Decode;

import 'package:flutter/services.dart' show TextInputAction;

import '../widgets.dart';
import '../components/form.dart';
import 'breakpoints.dart';
import 'configuration.dart';

const _monospace = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.6);

bool _isIpAddress(String host) {
  if (host.isEmpty) return false;
  try { Uri.parseIPv4Address(host); return true; } on FormatException {}
  try { Uri.parseIPv6Address(host); return true; } on FormatException {}
  return false;
}

/// Extracts the target MITM host entry from a captured request or domain-only record.
/// Domain names strip any port (SNI matches any port); raw IP addresses keep non-443 ports.
String extractCaptureHost(Json metadata, Json request) {
  final direct = (metadata['host'] as String? ?? '').trim();
  if (direct.isNotEmpty) return _normalizeMitmHost(direct);
  final rawUrl = (request['url'] as String? ?? '').trim();
  final parsed = Uri.tryParse(rawUrl);
  if (parsed != null && parsed.host.isNotEmpty) {
    if (parsed.hasPort && parsed.port != 443 && _isIpAddress(parsed.host)) {
      return parsed.host.contains(':') ? '[${parsed.host}]:${parsed.port}' : '${parsed.host}:${parsed.port}';
    }
    return parsed.host;
  }
  final destination = (metadata['destination'] as String? ?? '').trim();
  if (destination.isNotEmpty) return _normalizeMitmHost(destination);
  return '';
}

String _normalizeMitmHost(String value) {
  if (value.startsWith('[')) {
    final end = value.indexOf(']');
    if (end > 1) {
      final host = value.substring(1, end);
      final rest = value.substring(end + 1);
      if (rest.startsWith(':')) {
        final port = int.tryParse(rest.substring(1));
        if (port != null && port >= 1 && port <= 65535 && port != 443 && _isIpAddress(host)) {
          return '[$host]:$port';
        }
      }
      return host;
    }
  }
  final colon = value.lastIndexOf(':');
  if (colon > 0 && value.indexOf(':') == colon) {
    final host = value.substring(0, colon);
    final port = int.tryParse(value.substring(colon + 1));
    if (port != null && port >= 1 && port <= 65535) {
      return port != 443 && _isIpAddress(host) ? '$host:$port' : host;
    }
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
({String pattern, int status, String contentType, String dataType, String body, bool truncated, bool binary}) buildMapLocalInitial(
  Json request,
  Json response,
  Json responsePreview,
) {
  final url = request['url'] as String? ?? '';
  final rawStatus = (response['status'] as num?)?.toInt();
  final status = rawStatus != null && rawStatus >= 200 && rawStatus <= 999 ? rawStatus : 200;
  var contentType = '';
  for (final header in rows(response['headers'])) {
    if ((header['name']?.toString() ?? '').toLowerCase() == 'content-type') {
      contentType = (header['value']?.toString() ?? '').trim();
      break;
    }
  }
  final encoding = responsePreview['encoding'] as String? ?? '';
  if (contentType.isEmpty) contentType = encoding == 'base64' ? 'application/octet-stream' : 'application/json';
  final truncated = responsePreview['truncated'] == true ||
      responsePreview['hasMore'] == true ||
      response['bodyTruncated'] == true ||
      response['bodyComplete'] == false;
  if (encoding == 'base64') {
    final data = (responsePreview['data'] as String? ?? responsePreview['text'] as String? ?? '').trim();
    return (
      pattern: buildUrlRegexPattern(url),
      status: status,
      contentType: contentType,
      dataType: 'base64',
      body: data,
      truncated: truncated,
      binary: true,
    );
  }
  final previewText = encoding == 'text' ? (responsePreview['text'] as String? ?? '') : '';
  return (
    pattern: buildUrlRegexPattern(url),
    status: status,
    contentType: contentType,
    dataType: 'text',
    body: previewText,
    truncated: truncated,
    binary: false,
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
  final rawUrl = (request['url'] as String? ?? '').trim();
  final httpsTarget = rawUrl.toLowerCase().startsWith('https://');
  final meta = await _readProfileRewriteContext(box, profile, session);
  if (!context.mounted || box.remote || box.sessionRevision != session) return;
  Future<bool> commit(Json payload) async {
    var saved = false;
    Future<void> save() async {
      saved = await _appendHttpRewriteRule(
        box: box,
        profile: profile,
        listKey: 'map_local',
        rule: json(payload['rule']),
        enableRewrite: payload['enableRewrite'] == true,
        session: session,
        rethrowFailure: true,
      );
      if (saved && context.mounted) box.messages.add(context.tr('Map Local rule added'));
    }
    await (runBusy != null ? runBusy(save) : save());
    return saved;
  }
  await openForm<Json>(
    context,
    QuickMapLocalPage(
      pattern: initial.pattern,
      status: initial.status,
      contentType: initial.contentType,
      dataType: initial.dataType,
      body: initial.body,
      truncated: initial.truncated,
      binary: initial.binary,
      httpsTarget: httpsTarget,
      mitmEnabled: meta.mitmEnabled,
      resources: meta.resources,
      onCommit: commit,
    ),
  );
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
  final rawUrl = (request['url'] as String? ?? '').trim();
  final httpsTarget = rawUrl.toLowerCase().startsWith('https://');
  final meta = await _readProfileRewriteContext(box, profile, session);
  if (!context.mounted || box.remote || box.sessionRevision != session) return;
  Future<bool> commit(Json payload) async {
    var saved = false;
    Future<void> save() async {
      saved = await _appendHttpRewriteRule(
        box: box,
        profile: profile,
        listKey: 'map_remote',
        rule: json(payload['rule']),
        enableRewrite: payload['enableRewrite'] == true,
        session: session,
        rethrowFailure: true,
      );
      if (saved && context.mounted) box.messages.add(context.tr('Map Remote rule added'));
    }
    await (runBusy != null ? runBusy(save) : save());
    return saved;
  }
  await openForm<Json>(
    context,
    QuickMapRemotePage(
      pattern: initial.pattern,
      replacement: initial.replacement,
      httpsTarget: httpsTarget,
      mitmEnabled: meta.mitmEnabled,
      onCommit: commit,
    ),
  );
}

Future<({bool mitmEnabled, List<String> resources})> _readProfileRewriteContext(
  BoxController box,
  Json profile,
  int session,
) async {
  final store = ProfileConfigStore(box, profile);
  try {
    await store.load();
    if (box.remote || box.sessionRevision != session || !store.ready) {
      return (mitmEnabled: true, resources: const <String>[]);
    }
    final mitmEnabled = store.value([...MitmConfigPage.path, 'enabled']) == true;
    final resources = json(store.value([...HttpRewriteConfigPage.path, 'resources'])).keys.toList()..sort();
    return (mitmEnabled: mitmEnabled, resources: resources);
  } catch (_) {
    return (mitmEnabled: true, resources: const <String>[]);
  } finally {
    store.dispose();
  }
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
    final excluded = '-$lower';
    if (existing.any((entry) => entry.trim().toLowerCase() == lower)) {
      if (context.mounted) box.messages.add(context.tr('Domain is already in MITM list'));
      return;
    }
    final filtered = existing.where((entry) => entry.trim().toLowerCase() != excluded).toList();
    mitm['hosts'] = [host, ...filtered];
    final saved = await store.set(MitmConfigPage.path, mitm, expectedRevision: store.revision);
    if (saved && context.mounted) {
      final notices = <String>['${context.tr('Added to MITM domains')}: $host'];
      if (mitm['enabled'] != true) {
        notices.add(context.tr('HTTPS decryption is off in this profile.'));
      }
      try {
        final rawCa = await box.call('capture.ca.snapshot');
        if (rawCa is Map) {
          final ca = json(rawCa);
          if (ca['exists'] != true || (ca['systemTrusted'] != true && ca['userTrusted'] != true)) {
            notices.add(context.tr('Install and trust the MITM CA certificate to decrypt HTTPS.'));
          }
        }
      } catch (_) {}
      if (context.mounted) box.messages.add(notices.join('\n'));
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
  bool rethrowFailure = false,
}) async {
  final store = ProfileConfigStore(box, profile);
  try {
    await store.load();
    if (box.remote || box.sessionRevision != session) return false;
    if (!store.ready) {
      if (store.error != null) {
        if (rethrowFailure) throw StateError(store.error!);
        box.report(store.error!);
      }
      return false;
    }
    final rewrite = Map<String, dynamic>.of(json(store.value(HttpRewriteConfigPage.path)));
    final existing = store.items([...HttpRewriteConfigPage.path, listKey]);
    rewrite[listKey] = [...existing, rule];
    if (enableRewrite) rewrite['enabled'] = true;
    return await store.set(
      HttpRewriteConfigPage.path,
      rewrite,
      expectedRevision: store.revision,
      rethrowFailure: rethrowFailure,
    );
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
    this.dataType = 'text',
    this.truncated = false,
    this.binary = false,
    this.httpsTarget = false,
    this.mitmEnabled = true,
    this.resources = const [],
    this.onCommit,
  });

  final String pattern;
  final int status;
  final String contentType;
  final String dataType;
  final String body;
  final bool truncated;
  final bool binary;
  final bool httpsTarget;
  final bool mitmEnabled;
  final List<String> resources;
  final Future<bool> Function(Json payload)? onCommit;

  @override State<QuickMapLocalPage> createState() => _QuickMapLocalPageState();
}

class _QuickMapLocalPageState extends State<QuickMapLocalPage> {
  late final _pattern = TextEditingController(text: widget.pattern);
  late final _status = TextEditingController(text: '${widget.status}');
  late final _contentType = TextEditingController(text: widget.contentType);
  late final _body = TextEditingController(text: widget.body);
  late String _dataType = widget.dataType;
  late String _resource = widget.resources.isNotEmpty ? widget.resources.first : '';
  bool _enableRewrite = true;
  bool _dirty = false;
  bool _saving = false;
  String? _issue;
  String? _saveError;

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
    _saveError = null;
  });

  Future<void> _save() async {
    if (_saving) return;
    final pattern = _pattern.text.trim();
    final status = int.tryParse(_status.text.trim());
    final contentType = _contentType.text.trim();
    String? issue;
    if (pattern.isEmpty) {
      issue = 'Enter a valid regular expression';
    } else {
      try { RegExp(pattern); } on FormatException { issue = 'Enter a valid regular expression'; }
    }
    issue ??= (status == null || status < 200 || status > 999) ? 'Status must be between 200 and 999' : null;
    if (issue == null && _dataType == 'base64') {
      final raw = _body.text.replaceAll(RegExp(r'\s+'), '');
      try { base64Decode(raw); } on FormatException { issue = 'Enter valid Base64 data'; }
    }
    if (issue == null && _dataType == 'resource' && _resource.isEmpty) {
      issue = 'Select a rewrite resource';
    }
    if (issue != null) {
      setState(() { _issue = issue; _saveError = null; });
      return;
    }
    final rule = <String, dynamic>{
      'pattern': pattern,
      'status': status,
      if (_dataType == 'resource')
        'resource': _resource
      else ...{
        'data_type': _dataType,
        if (_dataType == 'text') 'data': _body.text,
        if (_dataType == 'base64') 'data': _body.text.replaceAll(RegExp(r'\s+'), ''),
      },
      if (contentType.isNotEmpty && _dataType != 'tiny-gif') 'headers': [{'name': 'Content-Type', 'value': contentType}],
    };
    final payload = <String, dynamic>{'enableRewrite': _enableRewrite, 'rule': rule};
    if (widget.onCommit == null) {
      setState(() => _dirty = false);
      context.safeNestedPop<Json>(payload);
      return;
    }
    setState(() { _saving = true; _issue = null; _saveError = null; });
    try {
      final saved = await widget.onCommit!(payload);
      if (mounted && saved) {
        setState(() { _dirty = false; _saving = false; });
        context.safeNestedPop<Json>(payload);
      } else if (mounted) {
        setState(() => _saving = false);
      }
    } catch (failure) {
      if (mounted) setState(() { _saving = false; _saveError = BoxController.describe(failure); });
    }
  }

  @override Widget build(BuildContext context) {
    final dataTypes = ['text', 'base64', 'tiny-gif', if (widget.resources.isNotEmpty) 'resource'];
    final notices = <String>[
      if (widget.truncated) context.tr('Captured response body was truncated; verify the mock body before saving.'),
      if (widget.binary) context.tr('Captured response is binary; using Base64 data.'),
      if (widget.httpsTarget && !widget.mitmEnabled) context.tr('HTTPS URLs require MITM decryption for this host to match.'),
    ];
    return BoxEditGuard(
      dirty: _dirty,
      busy: _saving,
      child: FormPage(
        title: 'Map Local',
        saving: _saving,
        onSave: _save,
        error: _saveError ?? (_issue == null ? null : context.tr(_issue!)),
        children: [
          generateSection(
            footer: notices.isEmpty ? null : notices.join('\n'),
            items: [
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
                invalid: _issue == 'Status must be between 200 and 999',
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
              AbsorbPointer(
                absorbing: _saving,
                child: ListItem<String>.options(
                  key: const ValueKey('quick-map-local-data-type'),
                  title: Text(context.tr('Response data type')),
                  options: dataTypes,
                  value: dataTypes.contains(_dataType) ? _dataType : 'text',
                  textBuilder: (value) => context.tr(switch (value) {
                    'text' => 'Text',
                    'base64' => 'Base64',
                    'tiny-gif' => 'Tiny GIF',
                    'resource' => 'Resource',
                    _ => value,
                  }),
                  onChanged: (value) { if (!_saving) _changed(() => _dataType = value); },
                ),
              ),
              if (_dataType == 'resource' && widget.resources.isNotEmpty)
                AbsorbPointer(
                  absorbing: _saving,
                  child: ListItem<String>.options(
                    key: const ValueKey('quick-map-local-resource'),
                    title: Text(context.tr('Resource')),
                    options: widget.resources,
                    value: widget.resources.contains(_resource) ? _resource : widget.resources.first,
                    textBuilder: (value) => value,
                    onChanged: (value) { if (!_saving) _changed(() => _resource = value); },
                  ),
                ),
              if (_dataType != 'tiny-gif')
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
                onPressed: _saving ? null : () => _changed(() => _enableRewrite = !_enableRewrite),
                trailing: Switch(value: _enableRewrite, onChanged: _saving ? null : (value) => _changed(() => _enableRewrite = value)),
              ),
            ],
          ),
          if (_dataType == 'text' || _dataType == 'base64')
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: BoxField(
                label: context.tr(_dataType == 'base64' ? 'Base64 body' : 'Body'),
                borderRadius: AppRadius.md,
                child: TextField(
                  key: const ValueKey('quick-map-local-body'),
                  controller: _body,
                  readOnly: _saving,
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
}

class QuickMapRemotePage extends StatefulWidget {
  const QuickMapRemotePage({
    super.key,
    required this.pattern,
    required this.replacement,
    this.httpsTarget = false,
    this.mitmEnabled = true,
    this.onCommit,
  });
  final String pattern;
  final String replacement;
  final bool httpsTarget;
  final bool mitmEnabled;
  final Future<bool> Function(Json payload)? onCommit;
  @override State<QuickMapRemotePage> createState() => _QuickMapRemotePageState();
}

class _QuickMapRemotePageState extends State<QuickMapRemotePage> {
  late final _pattern = TextEditingController(text: widget.pattern);
  late final _replacement = TextEditingController(text: widget.replacement);
  bool _preserveHost = false;
  bool _enableRewrite = true;
  bool _dirty = false;
  bool _saving = false;
  String? _issue;
  String? _saveError;

  @override void dispose() {
    _pattern.dispose();
    _replacement.dispose();
    super.dispose();
  }

  void _changed(VoidCallback update) => setState(() {
    update();
    _dirty = true;
    _issue = null;
    _saveError = null;
  });

  Future<void> _save() async {
    if (_saving) return;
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
      setState(() { _issue = issue; _saveError = null; });
      return;
    }
    final payload = <String, dynamic>{
      'enableRewrite': _enableRewrite,
      'rule': {
        'pattern': pattern,
        'replacement': replacement,
        if (_preserveHost) 'preserve_host': true,
      },
    };
    if (widget.onCommit == null) {
      setState(() => _dirty = false);
      context.safeNestedPop<Json>(payload);
      return;
    }
    setState(() { _saving = true; _issue = null; _saveError = null; });
    try {
      final saved = await widget.onCommit!(payload);
      if (mounted && saved) {
        setState(() { _dirty = false; _saving = false; });
        context.safeNestedPop<Json>(payload);
      } else if (mounted) {
        setState(() => _saving = false);
      }
    } catch (failure) {
      if (mounted) setState(() { _saving = false; _saveError = BoxController.describe(failure); });
    }
  }

  @override Widget build(BuildContext context) {
    final footers = <String>[
      context.tr('Captured regex groups like \$1 can be referenced in the target URL.'),
      if (widget.httpsTarget && !widget.mitmEnabled) context.tr('HTTPS URLs require MITM decryption for this host to match.'),
    ];
    return BoxEditGuard(
      dirty: _dirty,
      busy: _saving,
      child: FormPage(
        title: 'Map Remote',
        saving: _saving,
        onSave: _save,
        error: _saveError ?? (_issue == null ? null : context.tr(_issue!)),
        children: [
          generateSection(
            footer: footers.join('\n'),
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
                onPressed: _saving ? null : () => _changed(() => _preserveHost = !_preserveHost),
                trailing: Switch(value: _preserveHost, onChanged: _saving ? null : (value) => _changed(() => _preserveHost = value)),
              ),
              FormRow(
                key: const ValueKey('quick-map-remote-enable-rewrite'),
                title: context.tr('Enable HTTP rewriting'),
                onPressed: _saving ? null : () => _changed(() => _enableRewrite = !_enableRewrite),
                trailing: Switch(value: _enableRewrite, onChanged: _saving ? null : (value) => _changed(() => _enableRewrite = value)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
