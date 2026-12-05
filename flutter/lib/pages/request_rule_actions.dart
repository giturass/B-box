import 'dart:convert';

import 'package:flutter/services.dart' show TextInputAction;

import '../widgets.dart';
import '../components/form.dart';
import '../common/byte_input.dart';
import 'breakpoints.dart';
import 'configuration.dart';
import 'processing_status.dart';

const _monospace = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.6);

/// Keeps a nonstandard port, including on IP literals without TLS SNI.
String extractCaptureHost(Json metadata, Json request) {
  final url = Uri.tryParse((request['url'] as String? ?? '').trim());
  final direct = (metadata['host'] as String? ?? '').trim();
  final destination = (metadata['destination'] as String? ?? '').trim();
  final target = direct.isNotEmpty ? direct : url?.host.isNotEmpty == true ? url!.host : destination;
  if (target.isEmpty) return '';
  Uri? endpoint(String value) => Uri.tryParse('https://${!value.startsWith('[') && ':'.allMatches(value).length > 1 ? '[$value]' : value}');
  final parsed = endpoint(target);
  final fallback = endpoint(destination);
  final host = parsed?.host.isNotEmpty == true ? parsed!.host : target;
  final metadataPort = (metadata['port'] as num?)?.toInt();
  final port = parsed?.hasPort == true ? parsed!.port : metadataPort != null && metadataPort > 0 && metadataPort <= 65535 ? metadataPort
    : url?.hasPort == true ? url!.port : fallback?.hasPort == true ? fallback!.port : url?.scheme == 'http' ? 80 : 443;
  final bare = host.startsWith('[') && host.endsWith(']') ? host.substring(1, host.length - 1) : host;
  return port == 443 ? bare : '${bare.contains(':') ? '[$bare]' : bare}:$port';
}

String _urlEndpoint(Uri uri) {
  // Work with the serialized URI so percent escapes and IPv6 brackets survive.
  final text = uri.replace(userInfo: '').toString().split('#').first.split('?').first;
  return uri.path.isEmpty ? '$text/' : text;
}

/// Builds a prefilled breakpoint rule matching this request's method and endpoint.
Json buildBreakpointPrefill(Json request) {
  final rawUrl = (request['url'] as String? ?? '').trim();
  var matchUrl = rawUrl;
  final uri = Uri.tryParse(rawUrl);
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty) {
    matchUrl = _urlEndpoint(uri);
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
  final escaped = RegExp.escape(_urlEndpoint(uri).substring('${uri.scheme}://'.length));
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
  final status = rawStatus != null && rawStatus >= 200 && rawStatus <= 999 ? rawStatus : 200;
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
    body: previewText,
  );
}

/// Computes prefilled fields for a quick Map Remote rule from a captured request.
({String pattern, String replacement}) buildMapRemoteInitial(Json request) {
  final url = (request['url'] as String? ?? '').trim();
  final uri = Uri.tryParse(url);
  var replacement = url;
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty) {
    replacement = '${_urlEndpoint(uri).replaceAll(r'$', r'$$')}\$1';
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

/// Retains the draft and uses the shared editor revision for the native write.
Future<void> _createRewrite(BuildContext context, BoxController box, String listKey,
    Widget Function(Future<bool> Function(Json), ProfileConfigStore) editor) async {
  if (box.remote) return;
  final profile = box.selectedProfile;
  if (profile == null) { box.messages.add(context.tr('Select a profile first')); return; }
  final session = box.sessionRevision;
  final store = ProfileConfigStore(box, profile);
  try {
    await store.load();
    if (!context.mounted || box.remote || box.sessionRevision != session) return;
    if (!store.ready) throw StateError(store.error ?? 'No profile');
    await openForm<Json>(context, editor((result) async {
      if (box.remote || box.sessionRevision != session || box.selectedProfileId != profile['id']) {
        throw StateError('Configuration changed; reload it before saving');
      }
      final rewrite = Map<String, dynamic>.of(json(store.value(HttpRewriteConfigPage.path)));
      rewrite[listKey] = [...store.items([...HttpRewriteConfigPage.path, listKey]), json(result['rule'])];
      if (result['enableRewrite'] == true) rewrite['enabled'] = true;
      final experimental = Map<String, dynamic>.of(json(store.value(const ['experimental'])))..['http_rewrite'] = rewrite;
      if (result['enableMitmHost'] case final String host when host.isNotEmpty) {
        final mitm = Map<String, dynamic>.of(json(experimental['mitm']));
        mitm['enabled'] = true;
        mitm['hosts'] = [host, ...((mitm['hosts'] as List?) ?? []).where((value) => value != host)];
        experimental['mitm'] = mitm;
      }
      final saved = await store.set(const ['experimental'], experimental, expectedRevision: store.revision, rethrowFailure: true);
      if (saved && context.mounted) box.messages.add(context.tr(listKey == 'map_local' ? 'Map Local rule added' : 'Map Remote rule added'));
      return saved;
    }, store));
  } catch (failure) { if (context.mounted) box.report(failure); }
  finally { store.dispose(); }
}

Future<void> createMapLocalFromRequest(BuildContext context, BoxController box,
    Json request, Json response, Json responsePreview, {BusyRunner? runBusy}) async {
  final initial = buildMapLocalInitial(request, response, responsePreview);
  await _createRewrite(context, box, 'map_local', (save, store) => QuickMapLocalPage(
    store: store, url: request['url'] as String?, resources: json(store.value(const ['experimental', 'http_rewrite', 'resources'])).keys.toList(),
    pattern: initial.pattern, status: initial.status, contentType: initial.contentType,
    body: initial.body, onSave: save,
    previewIncomplete: responsePreview['hasMore'] == true || responsePreview['truncated'] == true || response['bodyTruncated'] == true || response['bodyComplete'] == false ||
      (responsePreview['encoding'] != null && responsePreview['encoding'] != 'text'),
    https: (request['url'] as String? ?? '').startsWith('https://')));
}

Future<void> createMapRemoteFromRequest(BuildContext context, BoxController box,
    Json request, {BusyRunner? runBusy}) async {
  final initial = buildMapRemoteInitial(request);
  await _createRewrite(context, box, 'map_remote', (save, store) => QuickMapRemotePage(
    store: store, url: request['url'] as String?,
    pattern: initial.pattern, replacement: initial.replacement, onSave: save,
    https: (request['url'] as String? ?? '').startsWith('https://')));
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
    if (existing.isNotEmpty && existing.first.trim().toLowerCase() == lower) {
      if (context.mounted) box.messages.add(context.tr('Domain is already in MITM list'));
      return;
    }
    mitm['hosts'] = [host, ...existing.where((entry) => entry.trim().toLowerCase() != lower)];
    final saved = await store.set(MitmConfigPage.path, mitm, expectedRevision: store.revision);
    if (saved && context.mounted) {
      final notices = ['${context.tr('Added to MITM domains')}: $host'];
      if (mitm['enabled'] != true) notices.add(context.tr('HTTPS decryption is off in this profile.'));
      try {
        final ca = json(await box.call('capture.ca.snapshot'));
        if (ca['exists'] != true || ca['valid'] != true || ca['keyAvailable'] != true) notices.add(context.tr('Generate a valid MITM CA in MITM certificate settings.'));
      } catch (_) { notices.add(context.tr('Check the MITM certificate in certificate settings.')); }
      if (context.mounted && !box.remote && box.sessionRevision == session) box.messages.add(notices.join('\n'));
    }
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
    this.onSave, this.previewIncomplete = false, this.https = false, this.store, this.url, this.resources = const [],
  });

  final String pattern;
  final int status;
  final String contentType;
  final String body;
  final Future<bool> Function(Json)? onSave;
  final bool previewIncomplete, https;
  final ProfileConfigStore? store;
  final String? url;
  final List<String> resources;

  @override State<QuickMapLocalPage> createState() => _QuickMapLocalPageState();
}

class _QuickMapLocalPageState extends State<QuickMapLocalPage> {
  late final _pattern = TextEditingController(text: widget.pattern);
  late final _status = TextEditingController(text: '${widget.status}');
  late final _contentType = TextEditingController(text: widget.contentType);
  late final _body = TextEditingController(text: widget.body);
  String _format = 'Text';
  String _bodySource = 'Inline body';
  String? _resource;
  bool _enableMitmHost = false;
  bool _enableRewrite = true;
  bool _dirty = false;
  bool _saving = false;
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

  Future<void> _save() async {
    if (_saving) return;
    final pattern = _pattern.text.trim();
    final status = int.tryParse(_status.text.trim());
    final contentType = _contentType.text.trim();
    String? issue;
    if (pattern.isEmpty) {
      issue = 'Enter a valid regular expression';
    }
    if (_bodySource == 'Resource' && !widget.resources.contains(_resource)) issue ??= 'Choose a resource';
    issue ??= (status == null || status < 200 || status > 999) ? 'Status must be between 200 and 999' : null;
    if (issue != null) {
      setState(() => _issue = issue);
      return;
    }
    setState(() { _saving = true; _issue = null; });
    try {
      final result = <String, dynamic>{
      'enableRewrite': _enableRewrite,
      if (_enableMitmHost && widget.url != null) 'enableMitmHost': extractCaptureHost(const {}, {'url': widget.url}),
      'rule': {
        'pattern': pattern,
        'status': status,
        if (_bodySource == 'Resource') 'resource': _resource
        else if (_bodySource == 'Transparent GIF') 'data_type': 'tiny-gif'
        else ...{'data_type': _format == 'Text' ? 'text' : 'base64',
          'data': _format == 'Text' ? _body.text : base64Encode(parseByteInput(_format, _body.text))},
        if (contentType.isNotEmpty) 'headers': [{'name': 'Content-Type', 'value': contentType}],
      },
      };
      if (widget.onSave != null && !await widget.onSave!(result)) throw StateError('Configuration changed; reload it before saving');
      if (mounted) { setState(() => _dirty = false); context.safeNestedPop<Json>(result); }
    } catch (failure) { if (mounted) setState(() => _issue = BoxController.describe(failure)); }
    finally { if (mounted) setState(() => _saving = false); }
  }

  @override Widget build(BuildContext context) => BoxEditGuard(
    dirty: _dirty, busy: _saving,
    child: FormPage(
      title: 'Map Local',
      onSave: _save, saving: _saving,
      error: _issue == null ? null : context.tr(_issue!),
      children: [
        if (widget.previewIncomplete) ListFooter(text: context.tr('The captured preview is incomplete or binary. Supply the complete replacement body.')),
        ListItem<String>.options(key: const ValueKey('quick-map-local-source'), title: Text(context.tr('Body source')),
          options: const ['Inline body', 'Transparent GIF', 'Resource'], value: _bodySource, textBuilder: context.tr,
          onChanged: (value) => _changed(() { _bodySource = value; if (value == 'Transparent GIF') _contentType.text = 'image/gif'; })),
        if (_bodySource == 'Resource') ListItem<String>.options(key: const ValueKey('quick-map-local-resource'), title: Text(context.tr('Resource')),
          options: ['', ...widget.resources], value: _resource ?? '', textBuilder: (value) => value.isEmpty ? context.tr('Choose a resource') : value,
          onChanged: (value) => _changed(() => _resource = value.isEmpty ? null : value)),
        if (_bodySource == 'Inline body') ListItem<String>.options(title: Text(context.tr('Body format')), options: byteInputFormats, value: _format,
          textBuilder: context.tr, onChanged: (value) {
            try {
              final next = formatByteInput(value, parseByteInput(_format, _body.text));
              if (next == null) throw const FormatException('Body is not UTF-8 text');
              _changed(() { _format = value; _body.text = next; });
            } catch (failure) { setState(() => _issue = BoxController.describe(failure)); }
          }),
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
        if (_bodySource == 'Inline body') Padding(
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
        if (widget.https) ...[
          if (widget.store != null) RewriteMitmNotice(store: widget.store!, url: widget.url)
          else ListFooter(text: context.tr('HTTPS rules require HTTPS decryption and a trusted MITM certificate for this host.')),
          if (widget.url != null) ListItem.toggle(key: const ValueKey('quick-map-enable-mitm'), title: Text(context.tr('Add captured host and enable HTTPS decryption')),
            subtitle: Text(extractCaptureHost(const {}, {'url': widget.url})), value: _enableMitmHost,
            onChanged: _saving ? null : (value) => _changed(() => _enableMitmHost = value)),
        ],
      ],
    ),
  );
}

class QuickMapRemotePage extends StatefulWidget {
  const QuickMapRemotePage({super.key, required this.pattern, required this.replacement, this.onSave, this.https = false, this.store, this.url});
  final String pattern;
  final String replacement;
  final Future<bool> Function(Json)? onSave;
  final bool https;
  final ProfileConfigStore? store;
  final String? url;
  @override State<QuickMapRemotePage> createState() => _QuickMapRemotePageState();
}

class _QuickMapRemotePageState extends State<QuickMapRemotePage> {
  late final _pattern = TextEditingController(text: widget.pattern);
  late final _replacement = TextEditingController(text: widget.replacement);
  bool _preserveHost = false;
  bool _enableMitmHost = false;
  bool _enableRewrite = true;
  bool _dirty = false;
  bool _saving = false;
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

  Future<void> _save() async {
    if (_saving) return;
    final pattern = _pattern.text.trim();
    final replacement = _replacement.text.trim();
    String? issue;
    if (pattern.isEmpty) {
      issue = 'Enter a valid regular expression';
    }
    if (issue == null && !(replacement.startsWith('http://') || replacement.startsWith('https://'))) {
      issue = 'Enter an http:// or https:// target URL';
    }
    if (issue != null) {
      setState(() => _issue = issue);
      return;
    }
    setState(() { _saving = true; _issue = null; });
    try {
      final result = <String, dynamic>{
      'enableRewrite': _enableRewrite,
      if (_enableMitmHost && widget.url != null) 'enableMitmHost': extractCaptureHost(const {}, {'url': widget.url}),
      'rule': {
        'pattern': pattern,
        'replacement': replacement,
        if (_preserveHost) 'preserve_host': true,
      },
      };
      if (widget.onSave != null && !await widget.onSave!(result)) throw StateError('Configuration changed; reload it before saving');
      if (mounted) { setState(() => _dirty = false); context.safeNestedPop<Json>(result); }
    } catch (failure) { if (mounted) setState(() => _issue = BoxController.describe(failure)); }
    finally { if (mounted) setState(() => _saving = false); }
  }

  @override Widget build(BuildContext context) => BoxEditGuard(
    dirty: _dirty, busy: _saving,
    child: FormPage(
      title: 'Map Remote',
      onSave: _save, saving: _saving,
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
        if (widget.https) ...[
          if (widget.store != null) RewriteMitmNotice(store: widget.store!, url: widget.url)
          else ListFooter(text: context.tr('HTTPS rules require HTTPS decryption and a trusted MITM certificate for this host.')),
          if (widget.url != null) ListItem.toggle(key: const ValueKey('quick-map-enable-mitm'), title: Text(context.tr('Add captured host and enable HTTPS decryption')),
            subtitle: Text(extractCaptureHost(const {}, {'url': widget.url})), value: _enableMitmHost,
            onChanged: _saving ? null : (value) => _changed(() => _enableMitmHost = value)),
        ],
      ],
    ),
  );
}
