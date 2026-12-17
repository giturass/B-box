import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import '../widgets.dart';
import 'profiles.dart';
import 'profile_editor.dart' show JsonEditorController;
import 'mitm_certificate.dart';
import 'capture_domains.dart';
import '../components/form.dart';
import 'modules.dart';

const configEncoder = JsonEncoder.withIndent('  ');

List<String> ruleSetTags(Object? entry) {
  final tag = json(entry)['tag'];
  return switch (tag) {
    final String value when value.isNotEmpty => [value],
    final List values => values.whereType<String>().where((value) => value.isNotEmpty).toSet().toList(),
    _ => const [],
  };
}

/// Removes only the leading B-box node metadata before Dart's strict JSON parser.
dynamic decodeConfigJson(String content) {
  final marker = RegExp(r'^\s*// b-box-local-nodes: (\[[^\r\n]*\])\r?\n').firstMatch(content);
  if (marker != null) {
    final tags = jsonDecode(marker.group(1)!);
    if (tags is List && tags.every((tag) => tag is String)) content = content.substring(marker.end);
  }
  return jsonDecode(content);
}

class ProfileConfigStore extends ChangeNotifier {
  ProfileConfigStore(this.box, this.profile);
  final BoxController box;
  final Json profile;
  Json root = {}, stats = {};
  String revision = '';
  String? error;
  bool ready = false, saving = false, loading = false, _disposed = false;
  int _generation = 0;
  final _runningScripts = <(String, int), String>{};
  final _cancelingScripts = <String>{};
  final _updatingRuleSets = <String>{};

  bool get updatingRuleSets => _updatingRuleSets.isNotEmpty;
  bool isRuleSetUpdating(String tag) => _updatingRuleSets.contains(tag);

  bool canUpdateRuleSet(String tag) {
    if (_disposed || !ready || loading || saving || revision.isEmpty || box.remote || !box.running ||
        box.transitioning || box.serviceSettingsChanging || box.dashboard['processingApplying'] == true ||
        box.selectedProfileId != profile['id'] || isRuleSetUpdating(tag)) return false;
    return entries(const ['route', 'rule_set']).any((entry) => entry['type'] == 'remote' && ruleSetTags(entry).contains(tag));
  }

  Future<bool> updateRuleSets(List<String> tags, {required String expectedRevision}) async {
    if (tags.isEmpty || revision != expectedRevision || !tags.every(canUpdateRuleSet)) return false;
    final session = box.sessionRevision, generation = box.dashboard['processingGeneration'];
    bool current() => !_disposed && revision == expectedRevision && box.sessionRevision == session &&
      box.dashboard['processingGeneration'] == generation && !box.remote && box.running &&
      !box.transitioning && !box.serviceSettingsChanging && box.dashboard['processingApplying'] != true &&
      box.selectedProfileId == profile['id'];
    _updatingRuleSets.addAll(tags);
    notifyListeners();
    try {
      for (final tag in tags) {
        if (!current()) return false;
        await box.call('profiles.updateRuleSet', {'id': profile['id'], 'revision': expectedRevision, 'tag': tag});
      }
      return current();
    } finally {
      _updatingRuleSets.removeAll(tags);
      if (!_disposed) notifyListeners();
    }
  }

  void _receive(Json data) {
    root = json(decodeConfigJson(data['formatted'] as String));
    stats = json(data['stats']);
    revision = data['revision'] as String;
    ready = true;
  }

  Future<void> load() async {
    if (_disposed || saving || updatingRuleSets) return;
    final generation = ++_generation;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final data = json(await box.call('profiles.config', {'id': profile['id']}));
      if (!_disposed && generation == _generation) _receive(data);
    } catch (failure) {
      if (!_disposed && generation == _generation) error = BoxController.describe(failure);
    } finally {
      if (!_disposed && generation == _generation) { loading = false; notifyListeners(); }
    }
  }

  dynamic value(List<String> path) {
    dynamic result = root;
    for (final key in path) {
      if (result is! Map) return null;
      result = result[key];
    }
    return result;
  }

  List<Json> entries(List<String> path) => rows(value(path));
  /// List items as written: an HTTP rewrite list may hold Surge lines beside objects.
  List<Object?> items(List<String> path) => switch (value(path)) {
    final List list => [for (final item in list) item is String ? item : json(item)],
    _ => [],
  };
  List<String> tags(List<String> path) => entries(path).map((entry) => entry['tag']).whereType<String>().toList();

  bool isScriptRunning(String type, int index) => _runningScripts.containsKey((type, index));
  String? scriptRequestId(String type, int index) => _runningScripts[(type, index)];
  bool isScriptCanceling(String type, int index) => _cancelingScripts.contains(scriptRequestId(type, index));

  bool canRunScript(String type, int index, {String? moduleRevision}) {
    if (_disposed || !ready || loading || saving || revision.isEmpty ||
        !const {'cron', 'event', 'generic'}.contains(type) || box.remote ||
        !box.running || box.transitioning || box.serviceSettingsChanging ||
        box.dashboard['processingApplying'] == true ||
        (box.dashboard['processingGeneration'] as num? ?? 0) <= 0 ||
        box.selectedProfileId != profile['id'] || value([...ScriptsConfigPage.path, 'enabled']) != true ||
        isScriptRunning(type, index)) return false;
    if (moduleRevision != null) return moduleRevision == revision && index >= 0;
    final scripts = entries([...ScriptsConfigPage.path, type]);
    return index >= 0 && index < scripts.length && scripts[index]['disabled'] != true;
  }

  Future<Json?> runScript(String type, int index, {required String requestId, String? moduleRevision,
      String? moduleId, String? panelName, bool automatic = false}) async {
    if (!canRunScript(type, index, moduleRevision: moduleRevision)) return null;
    final key = (type, index);
    _runningScripts[key] = requestId;
    notifyListeners();
    try {
      final output = await box.call('scripts.run', {
        'profileId': profile['id'], 'revision': revision, 'type': type, 'index': index, 'requestId': requestId,
        if (panelName != null) ...{'moduleId': moduleId, 'panelName': panelName, 'automatic': automatic},
      });
      return output == null ? null : json(output);
    } finally {
      _runningScripts.remove(key);
      _cancelingScripts.remove(requestId);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> cancelScript(String requestId) async {
    if (!_runningScripts.containsValue(requestId) || !_cancelingScripts.add(requestId)) return;
    if (!_disposed) notifyListeners();
    try { await box.call('scripts.cancel', {'requestId': requestId}); }
    catch (_) {
      _cancelingScripts.remove(requestId);
      if (!_disposed) notifyListeners();
      rethrow;
    }
  }

  bool _canSave(String? expectedRevision, bool rethrowFailure) {
    if (_disposed || !ready || saving || loading || updatingRuleSets) return false;
    if (expectedRevision != null && expectedRevision != revision) {
      final failure = StateError('Configuration changed; reload it before saving');
      error = BoxController.describe(failure);
      notifyListeners();
      if (rethrowFailure) throw failure;
      box.report(failure);
      return false;
    }
    return true;
  }

  Future<bool> set(List<String> path, dynamic value, {bool remove = false, String? expectedRevision, bool rethrowFailure = false}) async {
    if (!_canSave(expectedRevision, rethrowFailure)) return false;
    // Copy only ancestors of the edited field. All other branches are read-only
    // during serialization, and a rejected write leaves the loaded root intact.
    final candidate = Map<String, dynamic>.of(root);
    Json parent = candidate;
    for (final key in path.take(path.length - 1)) {
      final next = json(parent[key]);
      parent[key] = next;
      parent = next;
    }
    if (remove) { parent.remove(path.last); } else { parent[path.last] = value; }
    return _write('profiles.write', () => {'content': configEncoder.convert(candidate)}, rethrowFailure: rethrowFailure);
  }

  Future<bool> setNode(String tag, Json value, {required String expectedRevision}) async {
    if (!_canSave(expectedRevision, true)) return false;
    return _write('profiles.setNode', () => {'tag': tag, 'content': configEncoder.convert(value)}, rethrowFailure: true);
  }

  Future<bool> removeNode(String tag, {required String expectedRevision}) async {
    if (!_canSave(expectedRevision, false)) return false;
    return _write('profiles.removeNode', () => {'tag': tag});
  }

  Future<bool> _write(String method, Json Function() arguments, {bool rethrowFailure = false}) async {
    saving = true;
    error = null;
    notifyListeners();
    try {
      final data = json(await box.call(method, {'id': profile['id'], 'revision': revision, ...arguments()}));
      if (!_disposed) _receive(data);
      return true;
    } catch (failure) {
      error = BoxController.describe(failure);
      if (rethrowFailure) rethrow;
      box.report(failure);
      return false;
    }
    finally { saving = false; if (!_disposed) notifyListeners(); }
  }

  Future<String?> importResource(String section) async {
    if (_disposed || !ready || saving || loading || updatingRuleSets || box.remote) return null;
    final session = box.sessionRevision;
    saving = true;
    error = null;
    notifyListeners();
    try {
      final result = await box.call('profiles.importResource', {'id': profile['id'], 'revision': revision, 'section': section});
      if (result == null || _disposed || box.remote || box.sessionRevision != session) return null;
      final data = json(result);
      if (!_disposed) _receive(data);
      return json(data['importedResource'])['name'] as String?;
    } catch (failure) {
      if (!_disposed && !box.remote && box.sessionRevision == session) {
        error = BoxController.describe(failure);
        box.report(failure);
      }
      return null;
    } finally { saving = false; if (!_disposed) notifyListeners(); }
  }

  @override void dispose() {
    _disposed = true;
    for (final requestId in _runningScripts.values.toList()) {
      unawaited(cancelScript(requestId).then<void>((_) {}, onError: (Object _) {}));
    }
    super.dispose();
  }
}

enum ProfileConfigSection {
  logs('Logs', AppGlyphs.logs),
  dns('DNS', AppGlyphs.dns),
  ntp('NTP', AppGlyphs.clock),
  certificate('Certificate', AppGlyphs.certificate),
  certificateProviders('Certificate providers', AppGlyphs.verified),
  httpClients('HTTP clients', AppGlyphs.exchanges),
  networkNamespaces('Network namespaces', AppGlyphs.layers),
  network('Network', AppGlyphs.key),
  routing('Routing rules', AppGlyphs.rules),
  ruleSets('Rule sets', AppGlyphs.resources),
  services('Services', AppGlyphs.computer),
  mitm('MITM', AppGlyphs.lock),
  httpRewrite('HTTP rewriting', AppGlyphs.code),
  scripts('Scripts', AppGlyphs.code),
  modules('Modules', AppGlyphs.puzzle);

  const ProfileConfigSection(this.title, this.glyph);
  final String title;
  final Glyph glyph;
}

class ProfileConfigurationPage extends StatefulWidget {
  const ProfileConfigurationPage({super.key, this.profile, required this.section});
  final Json? profile;
  final ProfileConfigSection section;
  @override State<ProfileConfigurationPage> createState() => _ProfileConfigurationPageState();
}

class _ProfileConfigurationPageState extends State<ProfileConfigurationPage> {
  ProfileConfigStore? _store;
  @override void didChangeDependencies() {
    super.didChangeDependencies();
    final profile = widget.profile ?? context.box.selectedProfile;
    if (_store == null && profile != null && !context.box.remote) {
      _store = ProfileConfigStore(context.box, profile);
      _store!.load();
    }
  }
  @override void dispose() { _store?.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) {
    final store = context.box.remote ? null : _store;
    // Certificate access is independent of profile loading.
    if (widget.section == ProfileConfigSection.mitm) return MitmConfigPage(store: store);
    final title = widget.section.title;
    if (store == null) return Scaffold(title: context.tr(title),
      body: NullStatus(label: context.tr(context.box.remote ? 'Disconnect remote session to edit local profiles' : 'No profile'),
        illustration: NullStatusIllustration.profile, action: context.box.remote ? null : TonalButton(size: TonalButtonSize.bar,
          glyph: AppGlyphs.profiles, label: context.tr('Profiles'), onPressed: () => openForm(context, const ProfilesPage(picker: true)))));
    return ListenableBuilder(listenable: store, builder: (context, _) {
      if (!store.ready) return Scaffold(title: context.tr(title),
        body: store.error == null ? const Center(child: ActivityIndicator.page()) : ErrorState(store.error!, retry: store.load));
      return switch (widget.section) {
        ProfileConfigSection.logs => LogConfigPage(store: store),
        ProfileConfigSection.dns => DnsConfigPage(store: store),
        ProfileConfigSection.ntp => NtpConfigPage(store: store),
        ProfileConfigSection.certificate => CertificateConfigPage(store: store),
        ProfileConfigSection.certificateProviders => ConfigListPage(
          store: store,
          title: 'Certificate providers',
          path: const ['certificate_providers'],
          initial: const {'type': 'acme', 'tag': 'new-certificate-provider', 'domain': []},
        ),
        ProfileConfigSection.httpClients => ConfigListPage(
          store: store,
          title: 'HTTP clients',
          path: const ['http_clients'],
          initial: const {'tag': 'new-http-client'},
        ),
        ProfileConfigSection.networkNamespaces => ConfigListPage(
          store: store,
          title: 'Network namespaces',
          path: const ['network_namespaces'],
          initial: const {'type': 'default', 'tag': 'new-netns', 'path': ''},
        ),
        ProfileConfigSection.network => NetworkConfigPage(store: store),
        ProfileConfigSection.routing => RouteConfigPage(store: store),
        ProfileConfigSection.ruleSets => ConfigListPage(store: store, title: 'Rule sets', path: const ['route', 'rule_set'],
          initial: const {'type': 'inline', 'tag': 'new-rules', 'rules': []}),
        ProfileConfigSection.services => ConfigListPage(
          store: store,
          title: 'Services',
          path: const ['services'],
          initial: const {'type': 'resolved', 'tag': 'new-service', 'listen': '127.0.0.53', 'listen_port': 53},
        ),
        ProfileConfigSection.mitm => MitmConfigPage(store: store),
        ProfileConfigSection.httpRewrite => HttpRewriteConfigPage(store: store),
        ProfileConfigSection.scripts => ScriptsConfigPage(store: store),
        ProfileConfigSection.modules => BBoxModulesPage(store: store),
      };
    });
  }
}

class HttpRewriteConfigPage extends StatelessWidget {
  const HttpRewriteConfigPage({super.key, required this.store});
  final ProfileConfigStore store;
  static const path = ['experimental', 'http_rewrite'];

  @override Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) {
    final revision = store.revision;
    final enabled = store.value([...path, 'enabled']) == true;
    final mitmEnabled = store.value([...MitmConfigPage.path, 'enabled']) == true;
    final maxBody = store.value([...path, 'max_body_bytes']);
    final maxReqBody = store.value([...path, 'max_request_body_bytes']);
    final maxResBody = store.value([...path, 'max_response_body_bytes']);
    final hasLimits = maxBody != null || maxReqBody != null || maxResBody != null;
    const pattern = r'^https?://example\.com/(.*)';
    final sections = <(String, String, Json)>[
      ('URL Rewrite', 'url_rewrite', {'action': 'header', 'replacement': r'https://example.com/$1'}),
      ('Header Rewrite', 'header_rewrite', {'phase': 'request', 'operation': 'add', 'header': 'X-B-box', 'value': '1'}),
      ('Body Rewrite', 'body_rewrite', {'phase': 'response', 'regex': 'old', 'replacement': 'new'}),
      ('Map Local / API Mock', 'map_local', {'status': 200, 'data_type': 'text', 'data': '{}', 'headers': [{'name': 'Content-Type', 'value': 'application/json'}]}),
      ('Map Remote', 'map_remote', {'replacement': r'https://example.net/$1'}),
    ];
    // Keep scrolling rule names below the shared floating title.
    final inset = context.appBarInset;
    final contentGap = context.contentTopPadding - inset;
    return Scaffold(title: context.tr('HTTP rewriting'), isLoading: store.saving,
      body: Padding(padding: EdgeInsets.only(top: inset), child: ListView(
        padding: EdgeInsets.fromLTRB(16, contentGap > 0 ? contentGap : 0, 16, 24 + context.bottomInset),
        children: [
      if (store.error != null) SelectableText(store.error!, style: TextStyle(color: context.colorScheme.error)),
      generateSection(
        footer: enabled && !mitmEnabled ? context.tr('HTTPS URLs require MITM decryption to be enabled.') : null,
        items: [
          ListItem.toggle(key: const ValueKey('http-rewrite-enabled'), title: Text(context.tr('Enable HTTP rewriting')),
            value: enabled,
            onChanged: store.saving ? null : (value) => store.set([...path, 'enabled'], value)),
        ],
      ),
      generateSection(items: [
        for (final (title, key, initial) in sections)
          ListItem.open(leading: const GlyphIcon(AppGlyphs.code), title: Text(context.tr(title)), subtitle: Text('${store.items([...path, key]).length}'),
            widget: ConfigListPage(store: store, title: title, path: [...path, key], initial: {'pattern': pattern, 'disabled': true, ...initial},
              allowLines: key != 'map_remote')),
      ]),
      generateSection(items: [
        ListItem.open(key: const ValueKey('http-rewrite-limits'), leading: const GlyphIcon(AppGlyphs.settings), title: Text(context.tr('Body size limits')),
          subtitle: Text(hasLimits ? context.tr('Custom') : context.tr('Default')),
          widget: _RewriteLimitsEditor(store: store)),
      ]),
      generateSection(items: [
        ListItem.open(leading: const GlyphIcon(AppGlyphs.resources), title: Text(context.tr('Rewrite resources')),
          widget: ProcessingResourcesPage(store: store, section: 'http_rewrite')),
        ListItem.open(leading: const GlyphIcon(AppGlyphs.code), title: Text(context.tr('Edit HTTP rewrite options')),
          widget: ConfigValueEditor(title: 'HTTP rewriting', initial: store.value(path) ?? const {'enabled': false},
            onSave: (value) => store.set(path, value, expectedRevision: revision, rethrowFailure: true))),
      ]),
    ])));
  });
}

class MitmPage extends StatelessWidget {
  const MitmPage({super.key, this.store});
  final ProfileConfigStore? store;
  @override Widget build(BuildContext context) => store == null
    ? const ProfileConfigurationPage(section: ProfileConfigSection.mitm) : MitmConfigPage(store: store);
}

class MitmConfigPage extends StatelessWidget {
  const MitmConfigPage({super.key, required this.store});
  final ProfileConfigStore? store;
  static const path = ['experimental', 'mitm'];
  @override Widget build(BuildContext context) {
    final store = this.store;
    return store == null ? _build(context, null)
      : ListenableBuilder(listenable: store, builder: (context, _) => _build(context, store));
  }

  // An option that the profile does not set shows [byDefault].
  Widget _toggle(BuildContext context, ProfileConfigStore store, String key, String title, String option,
      {bool byDefault = false, String? subtitle}) {
    final current = store.value([...path, option]);
    return ListItem.toggle(key: ValueKey(key), title: Text(context.tr(title)),
      subtitle: subtitle == null ? null : Text(context.tr(subtitle)),
      value: byDefault ? current != false : current == true,
      onChanged: store.saving ? null : (value) => store.set([...path, option], value));
  }

  Widget _build(BuildContext context, ProfileConfigStore? store) {
    final revision = store?.revision;
    if (context.box.remote) return const BoxPage(title: 'MITM', children: [EmptyState('Disconnect remote session to edit local profiles')]);
    final h3Enabled = store != null && store.ready && store.value([...path, 'h3']) == true;
    return ProcessingConfigScaffold(title: 'MITM', store: store, showProfileName: false, children: [
      generateSection(items: [
        ListItem.open(leading: const GlyphIcon(AppGlyphs.key), title: Text(context.tr('MITM certificate')), widget: const MitmCertificatePage()),
      ]),
      if (store == null) EmptyState('No profile', glyph: AppGlyphs.profiles,
        action: TonalButton(size: TonalButtonSize.bar, glyph: AppGlyphs.profiles, label: context.tr('Profiles'),
          onPressed: () => openForm(context, const ProfilesPage(picker: true))))
      else if (!store.ready) Padding(padding: const EdgeInsets.symmetric(vertical: 24),
        child: store.error == null ? const Center(child: ActivityIndicator.page())
          : TextButton(onPressed: store.load, child: Text(context.tr('Reload'))))
      else generateSection(items: [
        _toggle(context, store, 'mitm-enabled', 'Decrypt HTTPS', 'enabled'),
        ListItem.open(key: const ValueKey('mitm-hosts'), leading: const GlyphIcon(AppGlyphs.dns), title: Text(context.tr('Decryption domains')),
          widget: MitmHostsEditor(store: store)),
        _toggle(context, store, 'mitm-h2', 'MITM over HTTP/2', 'h2', byDefault: true),
        _toggle(context, store, 'mitm-h3', 'MITM over HTTP/3', 'h3'),
        _toggle(context, store, 'mitm-skip-server-cert-verify', 'Skip server certificate verification', 'skip_server_cert_verify'),
        _toggle(context, store, 'mitm-tcp', 'Decrypt TCP', 'tcp'),
        _toggle(context, store, 'mitm-block-quic', 'Request TCP fallback for QUIC', 'block_quic', byDefault: true,
          subtitle: h3Enabled ? 'Ignored while HTTP/3 MITM is enabled' : null),
      ]),
      if (store != null && store.ready) generateSection(items: [
        ListItem.open(leading: const GlyphIcon(AppGlyphs.code), title: Text(context.tr('Edit MITM options')),
          widget: ConfigValueEditor(title: 'MITM configuration', initial: store.value(path) ?? const {'enabled': false, 'hosts': [], 'tcp': false, 'h2': true, 'h3': false, 'skip_server_cert_verify': false, 'block_quic': true},
            onSave: (value) => store.set(path, value, expectedRevision: revision, rethrowFailure: true))),
      ]),
    ]);
  }
}

class _RewriteLimitsEditor extends StatefulWidget {
  const _RewriteLimitsEditor({required this.store});
  final ProfileConfigStore store;
  @override State<_RewriteLimitsEditor> createState() => _RewriteLimitsEditorState();
}

class _RewriteLimitsEditorState extends State<_RewriteLimitsEditor> {
  late final _maxBody = TextEditingController(text: _text('max_body_bytes'));
  late final _maxReq = TextEditingController(text: _text('max_request_body_bytes'));
  late final _maxRes = TextEditingController(text: _text('max_response_body_bytes'));
  late final String _revision = widget.store.revision;
  bool _busy = false, _dirty = false;
  String? _error;

  String _text(String key) {
    final value = widget.store.value([...HttpRewriteConfigPage.path, key]);
    return value == null ? '' : '$value';
  }

  @override void dispose() {
    _maxBody.dispose();
    _maxReq.dispose();
    _maxRes.dispose();
    super.dispose();
  }

  int? _parseLimit(String raw, String label) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parsed = int.tryParse(trimmed);
    if (parsed == null || parsed < 0) throw FormatException('${context.tr('Invalid value')}: $label');
    return parsed == 0 ? null : parsed;
  }

  Future<void> _save() async {
    if (_busy || context.box.remote) return;
    int? maxBody, maxReq, maxRes;
    try {
      maxBody = _parseLimit(_maxBody.text, 'max_body_bytes');
      maxReq = _parseLimit(_maxReq.text, 'max_request_body_bytes');
      maxRes = _parseLimit(_maxRes.text, 'max_response_body_bytes');
    } on FormatException catch (failure) {
      setState(() => _error = failure.message);
      return;
    }
    final rewrite = Map<String, dynamic>.of(json(widget.store.value(HttpRewriteConfigPage.path)));
    void put(String key, int? value) { if (value == null) rewrite.remove(key); else rewrite[key] = value; }
    put('max_body_bytes', maxBody);
    put('max_request_body_bytes', maxReq);
    put('max_response_body_bytes', maxRes);
    setState(() { _busy = true; _error = null; });
    try {
      final saved = await widget.store.set(HttpRewriteConfigPage.path, rewrite, expectedRevision: _revision, rethrowFailure: true);
      if (saved && mounted) { setState(() { _dirty = false; _busy = false; }); Navigator.pop(context); }
    } catch (error) { if (mounted) setState(() => _error = BoxController.describe(error)); }
    finally { if (mounted) setState(() => _busy = false); }
  }

  @override Widget build(BuildContext context) => BoxEditGuard(dirty: _dirty, busy: _busy, child: FormPage(
    title: 'Body size limits', saving: _busy, error: _error, onSave: _save, children: [
      generateSection(
        footer: context.tr('Maximum body bytes buffered for rewriting. Leave empty for default.'),
        items: [
          FormRow(title: context.tr('Max body bytes'), trailing: FormRowTextField(
            key: const ValueKey('rewrite-max-body'), controller: _maxBody, keyboardType: TextInputType.number,
            autocorrect: false, enableSuggestions: false, onChanged: (_) => setState(() { _dirty = true; _error = null; }))),
          FormRow(title: context.tr('Max request body bytes'), trailing: FormRowTextField(
            key: const ValueKey('rewrite-max-req-body'), controller: _maxReq, keyboardType: TextInputType.number,
            autocorrect: false, enableSuggestions: false, onChanged: (_) => setState(() { _dirty = true; _error = null; }))),
          FormRow(title: context.tr('Max response body bytes'), trailing: FormRowTextField(
            key: const ValueKey('rewrite-max-res-body'), controller: _maxRes, keyboardType: TextInputType.number,
            autocorrect: false, enableSuggestions: false, onChanged: (_) => setState(() { _dirty = true; _error = null; }))),
        ],
      ),
    ],
  ));
}

class MitmHostsEditor extends StatefulWidget {
  const MitmHostsEditor({super.key, required this.store});
  final ProfileConfigStore store;
  @override State<MitmHostsEditor> createState() => _MitmHostsEditorState();
}
class _MitmHostsEditorState extends State<MitmHostsEditor> {
  late final _hosts = TextEditingController(text: (widget.store.value([...MitmConfigPage.path, 'hosts']) as List? ?? []).join('\n'));
  // Read when the editor opens: a lazy read at save time would always match the store.
  late final String _revision;
  bool _busy = false, _dirty = false;
  String? _error;
  @override void initState() { super.initState(); _revision = widget.store.revision; }
  List<String> _lines() => _hosts.text.split(RegExp(r'[\s,;]+')).where((host) => host.isNotEmpty).toSet().toList();
  @override void dispose() { _hosts.dispose(); super.dispose(); }
  Future<void> _save() async {
    if (_busy || context.box.remote) return;
    setState(() { _busy = true; _error = null; });
    try {
      final saved = await widget.store.set([...MitmConfigPage.path, 'hosts'], _lines(), expectedRevision: _revision, rethrowFailure: true);
      if (saved && mounted) { setState(() { _dirty = false; _busy = false; }); Navigator.pop(context); }
    } catch (error) { if (mounted) setState(() => _error = BoxController.describe(error)); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  @override Widget build(BuildContext context) => BoxEditGuard(dirty: _dirty, busy: _busy, child: FormPage(
    title: 'Decryption domains', saving: _busy, error: _error, onSave: _save, children: [
      Semantics(label: context.tr('Decryption domains'),
        child: TextField(key: const ValueKey('mitm-domain-input'), controller: _hosts, minLines: 4, maxLines: 8, readOnly: _busy,
          autocorrect: false, enableSuggestions: false, keyboardType: TextInputType.multiline,
          onChanged: (_) => setState(() => _dirty = true))),
      ListItem(key: const ValueKey('add-https-hosts'), title: Text(context.tr('Add captured domains')), onTap: _busy ? null : () async {
        final selected = await openPage<List<String>>(context, const CaptureDomainsPage(select: true));
        if (selected != null && selected.isNotEmpty && mounted) setState(() { _hosts.text = {..._lines(), ...selected}.join('\n'); _dirty = true; });
      }),
    ],
  ));
}

class ScriptsConfigPage extends StatefulWidget {
  const ScriptsConfigPage({super.key, required this.store});
  final ProfileConfigStore store;
  static const path = ['experimental', 'scripts'];
  @override State<ScriptsConfigPage> createState() => _ScriptsConfigPageState();
}

class _ScriptsConfigPageState extends State<ScriptsConfigPage> {
  Json _runningCounts = const {};
  Object? _snapshotKey;

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    final box = context.watchBox(BoxAspect.state);
    final key = (box.remote, box.running, box.selectedProfileId, box.dashboard['processingGeneration']);
    if (_snapshotKey != key) {
      _snapshotKey = key;
      unawaited(_refreshRunning(box));
    }
  }

  Future<void> _refreshRunning(BoxController box) async {
    if (box.remote || !box.running) {
      if (_runningCounts.isNotEmpty && mounted) setState(() => _runningCounts = const {});
      return;
    }
    try {
      final result = await box.call('capture.snapshot', const {'limit': 0});
      if (!mounted) return;
      final state = json(json(result)['state']);
      setState(() => _runningCounts = {
        'http': (state['httpScriptsRunning'] as num?)?.toInt() ?? 0,
        'stream': (state['streamScriptsRunning'] as num?)?.toInt() ?? 0,
        'cron': (state['cronScriptsRunning'] as num?)?.toInt() ?? 0,
        'event': (state['eventScriptsRunning'] as num?)?.toInt() ?? 0,
        'generic': (state['genericScriptsRunning'] as num?)?.toInt() ?? 0,
      });
    } catch (_) {}
  }

  String _countLabel(BuildContext context, String type, int count) {
    final running = (_runningCounts[type] as num?)?.toInt() ?? 0;
    return running > 0 ? '$count · $running ${context.tr('running')}' : '$count';
  }

  @override Widget build(BuildContext context) {
    final store = widget.store;
    const path = ScriptsConfigPage.path;
    return ListenableBuilder(listenable: store, builder: (context, _) {
      final revision = store.revision;
      if (context.box.remote) return const BoxPage(title: 'Scripts', children: [EmptyState('Disconnect remote session to edit local profiles')]);
      return ProcessingConfigScaffold(title: 'Scripts', store: store, showProfileName: false, children: [
        generateSection(items: [
          ListItem.toggle(key: const ValueKey('scripts-enabled'), title: Text(context.tr('Enable scripts')),
            value: store.value([...path, 'enabled']) == true,
            onChanged: store.saving ? null : (value) => store.set([...path, 'enabled'], value)),
          ListItem.open(key: const ValueKey('generic-scripts'), leading: const GlyphIcon(AppGlyphs.code), title: Text(context.tr('Generic scripts')),
            subtitle: Text(_countLabel(context, 'generic', store.entries([...path, 'generic']).length)),
            widget: ConfigListPage(store: store, title: 'Generic scripts', path: [...path, 'generic'], scriptType: 'generic', initial: const {
              'name': 'Generic script', 'disabled': true, 'timeout_ms': 5000,
              'source': r'$done({title: "B-box", content: "Script completed"});',
            })),
          ListItem.open(leading: const GlyphIcon(AppGlyphs.code), title: Text(context.tr('HTTP scripts')),
            subtitle: Text(_countLabel(context, 'http', store.entries([...path, 'http']).length)),
            widget: ConfigListPage(store: store, title: 'HTTP scripts', path: [...path, 'http'], initial: const {
              'name': 'HTTP script', 'disabled': true, 'pattern': r'^https?://example\.com/', 'phase': 'response',
              'requires_body': true, 'source': r'$done({body: $response.body});',
            })),
          ListItem.open(key: const ValueKey('stream-scripts'), leading: const GlyphIcon(AppGlyphs.requests), title: Text(context.tr('Stream scripts')),
            subtitle: Text(_countLabel(context, 'stream', store.entries([...path, 'stream']).length)),
            widget: ConfigListPage(store: store, title: 'Stream scripts', path: [...path, 'stream'], initial: const {
              'name': 'WebSocket script', 'disabled': true, 'type': 'websocket', 'pattern': r'^wss?://example\.com/',
              'direction': 'server', 'source': r'$done();',
            })),
          ListItem.open(key: const ValueKey('event-scripts'), leading: const GlyphIcon(AppGlyphs.requests), title: Text(context.tr('Event scripts')),
            subtitle: Text(_countLabel(context, 'event', store.entries([...path, 'event']).length)),
            widget: ConfigListPage(store: store, title: 'Event scripts', path: [...path, 'event'], scriptType: 'event', initial: const {
              'name': 'Network change task', 'disabled': true, 'event': 'network-changed', 'timeout_ms': 5000,
              'source': r'$done();',
            })),
          ListItem.open(key: const ValueKey('cron-scripts'), leading: const GlyphIcon(AppGlyphs.logs), title: Text(context.tr('Cron tasks')),
            subtitle: Text(_countLabel(context, 'cron', store.entries([...path, 'cron']).length)),
            widget: ConfigListPage(store: store, title: 'Cron tasks', path: [...path, 'cron'], scriptType: 'cron', initial: const {
              'name': 'Scheduled task', 'disabled': true, 'cron': '0 2 * * *', 'timeout_ms': 5000,
              'source': r'console.log($cronexp); $done();',
            })),
        ]),
        generateSection(items: [
          ListItem.open(leading: const GlyphIcon(AppGlyphs.resources), title: Text(context.tr('Script resources')),
            widget: ProcessingResourcesPage(store: store, section: 'scripts')),
          ListItem.open(key: const ValueKey('script-storage'), leading: const GlyphIcon(AppGlyphs.resources), title: Text(context.tr('Script storage')),
            widget: const ScriptStoragePage()),
          ListItem.open(leading: const GlyphIcon(AppGlyphs.code), title: Text(context.tr('Edit script options')),
            widget: ConfigValueEditor(title: 'Scripts', initial: store.value(path) ?? const {'enabled': false},
              onSave: (value) => store.set(path, value, expectedRevision: revision, rethrowFailure: true))),
        ]),
      ]);
    });
  }
}

class ScriptStoragePage extends StatefulWidget {
  const ScriptStoragePage({super.key});
  @override State<ScriptStoragePage> createState() => _ScriptStoragePageState();
}

class _ScriptStoragePageState extends State<ScriptStoragePage> {
  List<Json>? _entries;
  Object? _error;
  bool _busy = false;
  bool? _remote;

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    final remote = context.watchBox(BoxAspect.state).remote;
    if (_remote != remote) {
      _remote = remote;
      _entries = null;
      _error = null;
      if (!remote) unawaited(_load());
    }
  }

  Future<void> _load() async {
    if (_busy || context.box.remote) return;
    setState(() { _busy = true; _error = null; });
    try {
      final result = await context.box.call('scripts.storage.list');
      if (!mounted) return;
      setState(() => _entries = rows(result));
    } catch (failure) {
      if (mounted) setState(() => _error = failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteKey(String key) async {
    if (_busy || context.box.remote) return;
    if (!await confirm(context, 'Delete', message: key) || !mounted) return;
    setState(() { _busy = true; _error = null; });
    try {
      await context.box.call('scripts.storage.delete', {'key': key});
      if (!mounted) return;
      setState(() => _entries = _entries?.where((entry) => entry['key'] != key).toList());
    } catch (failure) {
      if (mounted) setState(() => _error = failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearAll() async {
    if (_busy || context.box.remote) return;
    if (!await confirm(context, 'Clear script storage', message: context.tr('Remove all stored script key-value entries?'), action: 'Clear') || !mounted) return;
    setState(() { _busy = true; _error = null; });
    try {
      await context.box.call('scripts.storage.clear');
      if (!mounted) return;
      setState(() => _entries = const []);
    } catch (failure) {
      if (mounted) setState(() => _error = failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _inspect(Json entry) async {
    final key = entry['key']?.toString() ?? '';
    final value = entry['value']?.toString() ?? '';
    await showBoxDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
      title: key,
      child: SelectableText(value.isEmpty ? context.tr('Empty') : value,
        style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.5)),
      actions: [
        TextButton(onPressed: () async {
          try {
            await Clipboard.setData(ClipboardData(text: value));
            if (mounted) context.box.messages.add(context.tr('Copied'));
          } catch (failure) { if (mounted) context.box.report(failure); }
        }, child: Text(context.tr('Copy'))),
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(context.tr('Close'))),
      ],
    ));
  }

  @override Widget build(BuildContext context) {
    if (context.box.remote) return const BoxPage(title: 'Script storage', children: [EmptyState('Disconnect remote session to edit local profiles')]);
    final entries = _entries;
    return BoxPage(
      title: 'Script storage',
      loading: _busy,
      actions: [
        IconButtonData(glyph: AppGlyphs.refresh, tooltip: context.tr('Reload'), onPressed: _busy ? null : _load),
        if (entries != null && entries.isNotEmpty)
          IconButtonData(glyph: AppGlyphs.delete, tooltip: context.tr('Clear'), onPressed: _busy ? null : _clearAll),
      ],
      children: [
        if (_error != null) ErrorState(_error!, retry: _load),
        if (entries == null && _error == null) const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Center(child: ActivityIndicator.page())),
        if (entries != null && entries.isEmpty) const EmptyState('No script storage entries'),
        if (entries != null && entries.isNotEmpty) generateSection(items: [
          for (final entry in entries)
            ListItem(
              key: ValueKey('script-storage-${entry['key']}'),
              title: Text(entry['key']?.toString() ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(entry['value']?.toString() ?? '', maxLines: 2, overflow: TextOverflow.ellipsis),
              onTap: () => _inspect(entry),
              trailing: IconButton(
                tooltip: context.tr('Delete'),
                icon: const GlyphIcon(AppGlyphs.delete),
                onPressed: _busy ? null : () => _deleteKey(entry['key']?.toString() ?? ''),
              ),
            ),
        ]),
      ],
    );
  }
}

class ProcessingResourcesPage extends StatelessWidget {
  const ProcessingResourcesPage({super.key, required this.store, required this.section});
  final ProfileConfigStore store;
  final String section;

  int _referenceCount(String name) {
    var count = 0;
    if (section == 'http_rewrite') {
      for (final item in store.items([...HttpRewriteConfigPage.path, 'map_local'])) {
        if (item is Map && item['resource'] == name) count++;
      }
    } else if (section == 'scripts') {
      for (final type in const ['http', 'stream', 'cron', 'event', 'generic']) {
        for (final entry in store.entries([...ScriptsConfigPage.path, type])) {
          if (entry['resource'] == name || entry['script_path'] == name) count++;
        }
      }
    }
    return count;
  }

  Future<void> _deleteResource(BuildContext context, List<String> path, String name, String revision) async {
    final refs = _referenceCount(name);
    final message = refs > 0
      ? '$name\n${context.tr('Referenced by rules in this profile. Deleting it may break validation.')}'
      : name;
    if (!await confirm(context, 'Delete', message: message) || !context.mounted) return;
    await store.set([...path, name], null, remove: true, expectedRevision: revision);
  }

  @override Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) {
    if (context.box.remote) return const BoxPage(title: 'Resources', children: [EmptyState('Disconnect remote session to edit local profiles')]);
    final path = ['experimental', section, 'resources'];
    final resources = json(store.value(path));
    final revision = store.revision;
    return ProcessingConfigScaffold(title: 'Resources', store: store, children: [
      generateSection(items: [
        ListItem(key: const ValueKey('import-processing-resource'), title: Text(context.tr('Import local resource')),
          onTap: store.saving ? null : () async {
            final name = await store.importResource(section);
            if (context.mounted && name != null) context.box.messages.add('${context.tr('Resource imported')}: $name');
          }),
      ]),
      if (resources.isNotEmpty) generateSection(items: [
        for (final entry in resources.entries)
          ListItem.open(
            key: ValueKey('processing-resource-${entry.key}'),
            title: Text(entry.key),
            subtitle: Text(json(entry.value)['data_type']?.toString() ?? 'text'),
            trailing: IconButton(
              key: ValueKey('delete-processing-resource-${entry.key}'),
              tooltip: context.tr('Delete'),
              icon: const GlyphIcon(AppGlyphs.delete),
              onPressed: store.saving ? null : () => _deleteResource(context, path, entry.key, revision),
            ),
            widget: ConfigValueEditor(title: entry.key, initial: entry.value,
              onSave: (value) => store.set([...path, entry.key], value, expectedRevision: revision, rethrowFailure: true)),
          ),
      ]),
      generateSection(items: [
        ListItem.open(leading: const GlyphIcon(AppGlyphs.code), title: Text(context.tr('Edit resources JSON')),
          widget: ConfigValueEditor(title: 'Resources', initial: resources,
            onSave: (value) => store.set(path, value, expectedRevision: revision, rethrowFailure: true))),
      ]),
    ]);
  });
}

class ProcessingConfigScaffold extends StatelessWidget {
  const ProcessingConfigScaffold({super.key, required this.title, required this.store, required this.children,
    this.showProfileName = true});
  final String title;
  final ProfileConfigStore? store;
  final List<Widget> children;
  final bool showProfileName;
  @override Widget build(BuildContext context) {
    final inset = context.appBarInset;
    final gap = context.contentTopPadding - inset;
    final profile = store?.profile;
    final error = store?.error;
    return Scaffold(title: context.tr(title), isLoading: store?.saving ?? false,
      body: Padding(padding: EdgeInsets.only(top: inset), child: ListView(
        padding: EdgeInsets.fromLTRB(16, gap > 0 ? gap : 0, 16, 24 + context.bottomInset), children: [
          if (showProfileName && profile != null) ListFooter(text: profile['name']?.toString() ?? ''),
          if (error != null) SelectableText(error, style: TextStyle(color: context.colorScheme.error)),
          ...children,
        ],
      )));
  }
}

class DnsConfigPage extends StatelessWidget {
  const DnsConfigPage({super.key, required this.store});
  final ProfileConfigStore store;
  @override Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) => BoxPage(title: 'DNS', loading: store.saving, children: [
    generateSection(items: [
      ListItem.open(leading: const GlyphIcon(AppGlyphs.dns), title: Text(context.tr('DNS servers')),
        subtitle: Text('${store.entries(const ['dns', 'servers']).length}'), widget: ConfigListPage(store: store, title: 'DNS servers', path: const ['dns', 'servers'], initial: const {'type': 'local', 'tag': 'new-dns'})),
      ListItem.open(leading: const GlyphIcon(AppGlyphs.rules), title: Text(context.tr('DNS rules')),
        widget: ConfigListPage(store: store, title: 'DNS rules', path: const ['dns', 'rules'], initial: const {})),
      ListItem<String>.options(title: Text(context.tr('Default DNS server')), options: ['', ...store.tags(const ['dns', 'servers'])],
        value: store.value(const ['dns', 'final']) as String? ?? '', textBuilder: (value) => value.isEmpty ? context.tr('Default') : value,
        onChanged: (value) => store.set(const ['dns', 'final'], value, remove: value.isEmpty)),
      ListItem.toggle(title: Text(context.tr('Reverse mapping')), value: store.value(const ['dns', 'reverse_mapping']) == true,
        onChanged: store.saving ? null : (value) => store.set(const ['dns', 'reverse_mapping'], value)),
      ListItem.toggle(title: Text(context.tr('Disable DNS cache')), value: store.value(const ['dns', 'disable_cache']) == true,
        onChanged: store.saving ? null : (value) => store.set(const ['dns', 'disable_cache'], value)),
      ListItem.toggle(title: Text(context.tr('Disable DNS cache expiration')), value: store.value(const ['dns', 'disable_expire']) == true,
        onChanged: store.saving ? null : (value) => store.set(const ['dns', 'disable_expire'], value)),
      ListItem.input(title: Text(context.tr('DNS cache capacity')), dialogTitle: context.tr('DNS cache capacity'),
        value: '${store.value(const ['dns', 'cache_capacity']) ?? 0}', keyboardType: TextInputType.number,
        validator: (value) { final number = int.tryParse(value ?? ''); return number != null && number >= 0 && number <= 0xffffffff ? null : context.tr('Invalid value'); },
        onChanged: (value) { if (value != null) store.set(const ['dns', 'cache_capacity'], int.parse(value)); }),
    ]),
  ]));
}

class RouteConfigPage extends StatelessWidget {
  const RouteConfigPage({super.key, required this.store});
  final ProfileConfigStore store;
  @override Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) {
    final revision = store.revision;
    return BoxPage(title: 'Routing rules', loading: store.saving, children: [
    generateSection(items: [
      ListItem.open(leading: const GlyphIcon(AppGlyphs.rules), title: Text(context.tr('Routing rules')),
        subtitle: Text('${store.entries(const ['route', 'rules']).length}'), widget: ConfigListPage(store: store, title: 'Routing rules', path: const ['route', 'rules'], initial: const {})),
      ListItem<String>.options(title: Text(context.tr('Default outbound')), options: ['', ...store.tags(const ['outbounds']), ...store.tags(const ['endpoints'])],
        value: store.value(const ['route', 'final']) as String? ?? '', textBuilder: (value) => value.isEmpty ? context.tr('Default') : value,
        onChanged: (value) => store.set(const ['route', 'final'], value, remove: value.isEmpty)),
      ListItem.toggle(title: Text(context.tr('Find process')), value: store.value(const ['route', 'find_process']) == true,
        onChanged: store.saving ? null : (value) => store.set(const ['route', 'find_process'], value)),
    ]),
    generateSection(items: [ListItem.open(leading: const GlyphIcon(AppGlyphs.code), title: Text(context.tr('Edit route options')),
      widget: ConfigValueEditor(title: 'Routing rules', initial: store.value(const ['route']) ?? {},
        onSave: (value) => store.set(const ['route'], value, expectedRevision: revision, rethrowFailure: true)))]),
    ]);
  });
}

class NetworkConfigPage extends StatelessWidget {
  const NetworkConfigPage({super.key, required this.store});
  final ProfileConfigStore store;
  @override Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) => BoxPage(title: 'Network', loading: store.saving, children: [
    generateSection(items: [
      ListItem.open(leading: const GlyphIcon(AppGlyphs.devices), title: Text(context.tr('Inbounds')),
        widget: ConfigListPage(store: store, title: 'Inbounds', path: const ['inbounds'], initial: const {'type': 'socks', 'tag': 'new-socks', 'listen': '127.0.0.1', 'listen_port': 2080})),
      ListItem.open(leading: const GlyphIcon(AppGlyphs.proxies), title: Text(context.tr('Outbounds')),
        widget: ConfigListPage(store: store, title: 'Outbounds', path: const ['outbounds'], initial: const {'type': 'direct', 'tag': 'new-direct'})),
      ListItem.open(leading: const GlyphIcon(AppGlyphs.devices), title: Text(context.tr('Endpoints')),
        widget: ConfigListPage(store: store, title: 'Endpoints', path: const ['endpoints'], initial: const {})),
    ]),
  ]));
}

class LogConfigPage extends StatelessWidget {
  const LogConfigPage({super.key, required this.store});
  final ProfileConfigStore store;
  @override Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) => BoxPage(title: 'Logs', loading: store.saving, children: [
    generateSection(items: [
      ListItem.toggle(title: Text(context.tr('Enable logging')), value: store.value(const ['log', 'disabled']) != true,
        onChanged: store.saving ? null : (value) => store.set(const ['log', 'disabled'], !value)),
      ListItem<String>.options(title: Text(context.tr('Log level')), options: const ['trace', 'debug', 'info', 'warn', 'error', 'fatal', 'panic'],
        value: store.value(const ['log', 'level']) as String? ?? 'info', textBuilder: (value) => context.tr('${value[0].toUpperCase()}${value.substring(1)}'),
        onChanged: (value) => store.set(const ['log', 'level'], value)),
      ListItem.toggle(title: Text(context.tr('Log timestamps')), value: store.value(const ['log', 'timestamp']) == true,
        onChanged: store.saving ? null : (value) => store.set(const ['log', 'timestamp'], value)),
    ]),
  ]));
}

List<String> _configStringList(dynamic value) => switch (value) {
  final String text when text.isNotEmpty => [text],
  final List list => list.whereType<String>().where((item) => item.isNotEmpty).toList(),
  _ => const [],
};

class NtpConfigPage extends StatelessWidget {
  const NtpConfigPage({super.key, required this.store});
  final ProfileConfigStore store;

  @override Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) {
    final revision = store.revision;
    final server = store.value(const ['ntp', 'server']) as String? ?? '';
    final port = (store.value(const ['ntp', 'server_port']) as num?)?.toInt();
    final interval = store.value(const ['ntp', 'interval']) as String? ?? '';
    final detour = store.value(const ['ntp', 'detour']) as String? ?? '';
    final outbounds = ['', ...store.tags(const ['outbounds']), ...store.tags(const ['endpoints'])];
    final detourOptions = outbounds.contains(detour) ? outbounds : [detour, ...outbounds];
    return BoxPage(title: 'NTP', loading: store.saving, children: [
      generateSection(items: [
        ListItem.toggle(
          key: const ValueKey('ntp-enabled'),
          title: Text(context.tr('Enable NTP')),
          value: store.value(const ['ntp', 'enabled']) == true,
          onChanged: store.saving ? null : (value) => store.set(const ['ntp', 'enabled'], value),
        ),
        ListItem.input(
          key: const ValueKey('ntp-server'),
          title: Text(context.tr('NTP server')),
          subtitle: Text(server.isEmpty ? '—' : server),
          dialogTitle: context.tr('NTP server'),
          value: server,
          keyboardType: TextInputType.url,
          onChanged: (value) {
            if (value == null || store.saving) return;
            final trimmed = value.trim();
            store.set(const ['ntp', 'server'], trimmed, remove: trimmed.isEmpty);
          },
        ),
        ListItem.input(
          key: const ValueKey('ntp-server-port'),
          title: Text(context.tr('Server port')),
          subtitle: Text(port != null && port > 0 ? '$port' : '123'),
          dialogTitle: context.tr('Server port'),
          value: port != null && port > 0 ? '$port' : '',
          keyboardType: TextInputType.number,
          validator: (value) {
            final trimmed = value?.trim() ?? '';
            if (trimmed.isEmpty) return null;
            final number = int.tryParse(trimmed);
            return number != null && number >= 1 && number <= 65535 ? null : context.tr('Port must be between 1 and 65535');
          },
          onChanged: (value) {
            if (value == null || store.saving) return;
            final trimmed = value.trim();
            store.set(const ['ntp', 'server_port'], trimmed.isEmpty ? null : int.parse(trimmed), remove: trimmed.isEmpty);
          },
        ),
        ListItem.input(
          key: const ValueKey('ntp-interval'),
          title: Text(context.tr('Sync interval')),
          subtitle: Text(interval.isEmpty ? '30m' : interval),
          dialogTitle: context.tr('Sync interval'),
          value: interval,
          onChanged: (value) {
            if (value == null || store.saving) return;
            final trimmed = value.trim();
            store.set(const ['ntp', 'interval'], trimmed, remove: trimmed.isEmpty);
          },
        ),
        ListItem.toggle(
          key: const ValueKey('ntp-write-to-system'),
          title: Text(context.tr('Write to system')),
          value: store.value(const ['ntp', 'write_to_system']) == true,
          onChanged: store.saving ? null : (value) => store.set(const ['ntp', 'write_to_system'], value),
        ),
        ListItem<String>.options(
          key: const ValueKey('ntp-detour'),
          title: Text(context.tr('Detour')),
          options: detourOptions,
          value: detour,
          textBuilder: (value) => value.isEmpty ? context.tr('Default') : value,
          onChanged: (value) {
            if (!store.saving) store.set(const ['ntp', 'detour'], value, remove: value.isEmpty);
          },
        ),
      ]),
      generateSection(items: [
        ListItem.open(
          leading: const GlyphIcon(AppGlyphs.code),
          title: Text(context.tr('Edit NTP options')),
          widget: ConfigValueEditor(
            title: 'NTP',
            initial: store.value(const ['ntp']) ?? const {'enabled': false, 'server': 'time.apple.com', 'server_port': 123, 'interval': '30m'},
            onSave: (value) {
              if (value is! Map) throw const FormatException('JSON object required');
              return store.set(const ['ntp'], value, expectedRevision: revision, rethrowFailure: true);
            },
          ),
        ),
      ]),
    ]);
  });
}

class CertificateConfigPage extends StatelessWidget {
  const CertificateConfigPage({super.key, required this.store});
  final ProfileConfigStore store;

  static const _stores = ['system', 'mozilla', 'chrome', 'none'];

  @override Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) {
    final revision = store.revision;
    final rawStore = store.value(const ['certificate', 'store']) as String? ?? '';
    final currentStore = rawStore.isEmpty ? 'system' : rawStore;
    final storeOptions = _stores.contains(currentStore) ? _stores : [currentStore, ..._stores];
    final certs = _configStringList(store.value(const ['certificate', 'certificate']));
    final certPaths = _configStringList(store.value(const ['certificate', 'certificate_path']));
    final certDirPaths = _configStringList(store.value(const ['certificate', 'certificate_directory_path']));
    return BoxPage(title: 'Certificate', loading: store.saving, children: [
      generateSection(items: [
        ListItem<String>.options(
          key: const ValueKey('certificate-store'),
          title: Text(context.tr('Certificate store')),
          options: storeOptions,
          value: currentStore,
          textBuilder: (value) => switch (value) {
            'system' => context.tr('System CA'),
            'mozilla' => 'Mozilla',
            'chrome' => 'Chrome',
            'none' => context.tr('None'),
            _ => value,
          },
          onChanged: (value) {
            if (!store.saving) store.set(const ['certificate', 'store'], value);
          },
        ),
        ListItem.open(
          key: const ValueKey('certificate-pem'),
          title: Text(context.tr('Certificates')),
          subtitle: Text(certs.isEmpty ? context.tr('None') : context.tr('Custom')),
          widget: _ConfigLinesEditor(
            store: store,
            title: 'Certificates',
            path: const ['certificate', 'certificate'],
            trimLines: false,
          ),
        ),
        ListItem.open(
          key: const ValueKey('certificate-paths'),
          title: Text(context.tr('Certificate paths')),
          subtitle: Text('${certPaths.length}'),
          widget: _ConfigLinesEditor(
            store: store,
            title: 'Certificate paths',
            path: const ['certificate', 'certificate_path'],
          ),
        ),
        ListItem.open(
          key: const ValueKey('certificate-dir-paths'),
          title: Text(context.tr('Certificate directory paths')),
          subtitle: Text('${certDirPaths.length}'),
          widget: _ConfigLinesEditor(
            store: store,
            title: 'Certificate directory paths',
            path: const ['certificate', 'certificate_directory_path'],
          ),
        ),
      ]),
      generateSection(items: [
        ListItem.open(
          leading: const GlyphIcon(AppGlyphs.code),
          title: Text(context.tr('Edit certificate options')),
          widget: ConfigValueEditor(
            title: 'Certificate',
            initial: store.value(const ['certificate']) ?? const {'store': 'system'},
            onSave: (value) {
              if (value is! Map) throw const FormatException('JSON object required');
              return store.set(const ['certificate'], value, expectedRevision: revision, rethrowFailure: true);
            },
          ),
        ),
      ]),
    ]);
  });
}

class _ConfigLinesEditor extends StatefulWidget {
  const _ConfigLinesEditor({required this.store, required this.title, required this.path, this.trimLines = true});
  final ProfileConfigStore store;
  final String title;
  final List<String> path;
  final bool trimLines;
  @override State<_ConfigLinesEditor> createState() => _ConfigLinesEditorState();
}

class _ConfigLinesEditorState extends State<_ConfigLinesEditor> {
  static const _mono = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.5);
  late final _controller = TextEditingController(text: _configStringList(widget.store.value(widget.path)).join('\n'));
  late final String _revision;
  bool _busy = false, _dirty = false;
  String? _error;

  @override void initState() {
    super.initState();
    _revision = widget.store.revision;
  }

  List<String> _lines() => _controller.text
      .split(RegExp(r'\r?\n'))
      .map((line) => widget.trimLines ? line.trim() : line)
      .where((line) => line.trim().isNotEmpty)
      .toList();

  @override void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || context.box.remote) return;
    setState(() { _busy = true; _error = null; });
    try {
      final lines = _lines();
      final saved = await widget.store.set(
        widget.path,
        lines,
        remove: lines.isEmpty,
        expectedRevision: _revision,
        rethrowFailure: true,
      );
      if (saved && mounted) {
        setState(() { _dirty = false; _busy = false; });
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) setState(() => _error = BoxController.describe(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override Widget build(BuildContext context) => BoxEditGuard(
    dirty: _dirty,
    busy: _busy,
    child: FormPage(
      title: widget.title,
      saving: _busy,
      error: _error,
      onSave: _save,
      children: [
        Semantics(
          label: context.tr(widget.title),
          child: BoxField(
            label: context.tr(widget.title),
            borderRadius: AppRadius.md,
            child: TextField(
              key: const ValueKey('config-lines-input'),
              controller: _controller,
              minLines: 6,
              maxLines: 14,
              readOnly: _busy,
              autocorrect: false,
              enableSuggestions: false,
              smartDashesType: SmartDashesType.disabled,
              smartQuotesType: SmartQuotesType.disabled,
              keyboardType: TextInputType.multiline,
              textAlignVertical: TextAlignVertical.top,
              style: _mono,
              onChanged: (_) => setState(() { _dirty = true; _error = null; }),
            ),
          ),
        ),
      ],
    ),
  );
}

class ConfigListPage extends StatefulWidget {
  const ConfigListPage({super.key, required this.store, required this.title, required this.path, required this.initial,
    this.scriptType, this.allowLines = false});
  final ProfileConfigStore store;
  final String title;
  final List<String> path;
  final Json initial;
  /// Items may also be a Surge rule line, kept as a JSON string.
  final bool allowLines;
  final String? scriptType;
  @override State<ConfigListPage> createState() => _ConfigListPageState();
}

class _ConfigListPageState extends State<ConfigListPage> with WidgetsBindingObserver {
  static int _requestSequence = 0;
  final _requests = <String>{}, _canceledRequests = <String>{};
  final _outputInvalidation = ValueNotifier<int>(0);
  final _ruleSetErrors = <String, String>{};
  int _runEpoch = 0;
  bool _visible = false, _editing = false;
  Object? _runContext;
  ProfileConfigStore get store => widget.store;
  List<String> get path => widget.path;
  String get title => widget.title;
  bool get _networkEntries => path.length == 1 && const {'outbounds', 'endpoints'}.contains(path.single);
  bool get _ruleSetEntries => path.length == 2 && path[0] == 'route' && path[1] == 'rule_set';
  bool get _toggleableEntries => path.length == 3 && path[0] == 'experimental' && (path[1] == 'http_rewrite' || path[1] == 'scripts');
  String? get _ruleKind => _toggleableEntries ? '${path[1]}.${path[2]}' : null;
  List<String> get _availableResources => path.length >= 2 && path[0] == 'experimental' && (path[1] == 'http_rewrite' || path[1] == 'scripts')
    ? (json(store.value(['experimental', path[1], 'resources'])).keys.toList()..sort())
    : const [];

  @override void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listen(store);
  }

  void _listen(ProfileConfigStore value) {
    value.addListener(_stateChanged);
    value.box.stateChanges.addListener(_stateChanged);
    _runContext = _contextIdentity();
  }

  void _unlisten(ProfileConfigStore value) {
    value.removeListener(_stateChanged);
    value.box.stateChanges.removeListener(_stateChanged);
  }

  Object _contextIdentity() {
    final box = store.box;
    return (store.revision, store.ready, store.loading, store.saving,
      store.value([...ScriptsConfigPage.path, 'enabled']), box.sessionRevision,
      box.selectedProfileId, box.dashboard['status'], box.profilesRevision,
      box.dashboard['processingGeneration'], box.dashboard['processingApplying'],
      box.serviceSettingsChanging, box.remote);
  }

  void _invalidateRuns() {
    _outputInvalidation.value = ++_runEpoch;
    for (final requestId in _requests) {
      if (_canceledRequests.add(requestId)) {
        unawaited(store.cancelScript(requestId).then<void>((_) {}, onError: (Object _) {}));
      }
    }
  }

  void _stateChanged() {
    final identity = _contextIdentity();
    if (identity != _runContext) {
      _runContext = identity;
      _ruleSetErrors.clear();
      _invalidateRuns();
    }
    if (mounted) setState(() {});
  }

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _syncVisibility();
  }

  void _syncVisibility() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final visible = PageActivityScope.isActiveOf(context) && TickerMode.of(context) &&
      (lifecycle == null || lifecycle == AppLifecycleState.resumed);
    if (visible == _visible) return;
    _visible = visible;
    _invalidateRuns();
  }

  @override void didChangeAppLifecycleState(AppLifecycleState state) {
    _syncVisibility();
    if (mounted) setState(() {});
  }

  @override void didUpdateWidget(ConfigListPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, store)) {
      for (final requestId in _requests) {
        unawaited(oldWidget.store.cancelScript(requestId).then<void>((_) {}, onError: (Object _) {}));
      }
      _unlisten(oldWidget.store);
      _outputInvalidation.value = ++_runEpoch;
      _listen(store);
    } else if (oldWidget.scriptType != widget.scriptType || oldWidget.path.join('.') != path.join('.')) {
      _invalidateRuns();
    }
  }

  @override void dispose() {
    _visible = false;
    _unlisten(store);
    WidgetsBinding.instance.removeObserver(this);
    _invalidateRuns();
    _outputInvalidation.dispose();
    super.dispose();
  }

  String _label(Object? entry, int index) => configEntryName(entry) ?? '${context.tr(title)} ${index + 1}';

  Future<void> _run(int index, {required ProfileConfigStore expectedStore, required String expectedRevision,
    required String expectedType, required int expectedEpoch}) async {
    final type = widget.scriptType;
    if (type == null || type != expectedType || !identical(store, expectedStore) || store.revision != expectedRevision ||
        expectedEpoch != _runEpoch || !_visible || _editing || !store.canRunScript(type, index)) return;
    final epoch = _runEpoch, targetStore = store;
    final label = _label(store.entries(path)[index], index);
    final requestId = '${DateTime.now().microsecondsSinceEpoch}-${++_requestSequence}';
    _requests.add(requestId);
    Json? output;
    var canceled = false;
    try {
      output = await targetStore.runScript(type, index, requestId: requestId);
    } catch (failure) {
      output = {'error': BoxController.describe(failure)};
    } finally {
      _requests.remove(requestId);
      canceled = _canceledRequests.contains(requestId);
      _canceledRequests.remove(requestId);
    }
    bool current() => mounted && _visible && !_editing && epoch == _runEpoch && identical(targetStore, store) && !store.box.remote;
    if (canceled || !current() || output == null) return;
    await showBoxDialog<void>(context: context, builder: (_) => ScriptOutputDialog(name: label, output: output!,
      invalidation: _outputInvalidation, isValid: current));
  }

  Future<void> _cancel(int index, {required ProfileConfigStore expectedStore, required String expectedRequestId}) async {
    final type = widget.scriptType;
    if (type == null || !_visible || _editing || !identical(store, expectedStore)) return;
    final requestId = store.scriptRequestId(type, index);
    if (requestId == null || requestId != expectedRequestId || store.isScriptCanceling(type, index)) return;
    final targetStore = store, epoch = _runEpoch;
    _canceledRequests.add(requestId);
    try { await targetStore.cancelScript(requestId); }
    catch (failure) {
      if (mounted && epoch == _runEpoch && identical(targetStore, store)) {
        _canceledRequests.remove(requestId);
        store.box.report(failure);
      }
    }
  }

  Future<void> _updateRuleSet(List<String> tags, {required ProfileConfigStore expectedStore,
    required String expectedRevision, required int expectedEpoch}) async {
    if (!mounted || !_visible || _editing || !identical(store, expectedStore) || expectedEpoch != _runEpoch ||
        store.revision != expectedRevision || !tags.every(store.canUpdateRuleSet)) return;
    final epoch = _runEpoch;
    bool current() => mounted && _visible && identical(store, expectedStore) && epoch == _runEpoch && !store.box.remote;
    final key = tags.join('\u0000');
    setState(() => _ruleSetErrors.remove(key));
    try {
      if (await expectedStore.updateRuleSets(tags, expectedRevision: expectedRevision) && current()) {
        BannerHost.maybeOf(context)?.show(context.tr('Rule set updated'));
      }
    } catch (failure) {
      if (current()) setState(() => _ruleSetErrors[key] = BoxController.describe(failure));
    }
  }

  bool _canEdit(ProfileConfigStore expectedStore, String expectedRevision) {
    if (!mounted || store.box.remote || !store.ready || store.saving || store.loading || store.updatingRuleSets || _editing ||
        !identical(store, expectedStore)) return false;
    if (store.revision != expectedRevision) {
      store.box.report(StateError('Configuration changed; reload it before saving'));
      return false;
    }
    return true;
  }

  Future<void> _edit(BuildContext context, {int? index, ProfileConfigStore? expectedStore, String? expectedRevision}) async {
    if (!_canEdit(expectedStore ?? store, expectedRevision ?? store.revision)) return;
    final targetStore = store, targetPath = List<String>.of(path), networkEntry = _networkEntries;
    final entries = store.items(path);
    final revision = store.revision;
    if (index != null && (index < 0 || index >= entries.length)) return;
    final value = index == null ? Map<String, dynamic>.of(widget.initial) : entries[index];
    final tag = networkEntry && index != null ? json(value)['tag'] as String? : null;
    if (index == null && value is Json && value['tag'] is String) {
      final base = value['tag'] as String, tags = store.tags(path).toSet();
      var suffix = 2;
      while (tags.contains(value['tag'])) { value['tag'] = '$base-${suffix++}'; }
    }
    _invalidateRuns();
    setState(() => _editing = true);
    try {
      await openForm(context, ConfigValueEditor(title: index == null ? 'Add' : 'Edit', initial: value,
        scriptType: widget.scriptType, allowLines: widget.allowLines, ruleKind: _ruleKind, resources: _availableResources,
        onSave: (value) async {
        final line = widget.allowLines && value is String && value.trim().isNotEmpty;
        if (value is! Map && !line) throw FormatException(widget.allowLines ? 'JSON object or rule line required' : 'JSON object required');
        final next = List<Object?>.of(entries), item = line ? value : json(value);
        if (tag != null && tag.isNotEmpty && item is Json && (item['tag'] as String? ?? '').isNotEmpty) {
          return targetStore.setNode(tag, item, expectedRevision: revision);
        }
        if (index == null) next.add(item); else next[index] = item;
        return targetStore.set(targetPath, next, expectedRevision: revision, rethrowFailure: true);
      }));
    } finally { if (mounted) setState(() => _editing = false); }
  }

  Future<void> _toggleDisabled(int index, {required ProfileConfigStore expectedStore, required String expectedRevision}) async {
    if (!_canEdit(expectedStore, expectedRevision)) return;
    final entries = store.items(path), targetPath = List<String>.of(path);
    if (index < 0 || index >= entries.length || entries[index] is! Map) return;
    final item = Map<String, dynamic>.of(json(entries[index]));
    if (item['disabled'] == true) {
      item.remove('disabled');
    } else {
      item['disabled'] = true;
    }
    final next = List<Object?>.of(entries)..[index] = item;
    _invalidateRuns();
    await expectedStore.set(targetPath, next, expectedRevision: expectedRevision);
  }

  Future<void> _remove(int index, {required ProfileConfigStore expectedStore, required String expectedRevision}) async {
    if (!_canEdit(expectedStore, expectedRevision)) return;
    final entries = store.items(path), targetPath = List<String>.of(path), networkEntry = _networkEntries;
    if (index < 0 || index >= entries.length) return;
    final entry = entries[index], label = _label(entry, index);
    final tag = networkEntry ? json(entry)['tag'] as String? : null;
    _invalidateRuns();
    setState(() => _editing = true);
    try {
      if (!await confirm(context, 'Delete', message: label)) return;
      if (!mounted || !identical(store, expectedStore) || store.box.remote) return;
      if (tag != null && tag.isNotEmpty) {
        await expectedStore.removeNode(tag, expectedRevision: expectedRevision);
      } else {
        final next = List<Object?>.of(entries)..removeAt(index);
        await expectedStore.set(targetPath, next, expectedRevision: expectedRevision);
      }
    } finally { if (mounted) setState(() => _editing = false); }
  }

  Future<void> _reorder() async {
    _invalidateRuns();
    setState(() => _editing = true);
    try { await openForm(context, ConfigOrderPage(store: store, title: title, path: path)); }
    finally { if (mounted) setState(() => _editing = false); }
  }

  @override Widget build(BuildContext context) {
    if (context.box.remote) return BoxPage(title: title, children: const [EmptyState('Disconnect remote session to edit local profiles')]);
    final entries = store.items(path);
    final blocked = !store.ready || store.saving || store.loading || store.updatingRuleSets || _editing;
    final needsStart = _ruleSetEntries && entries.any((entry) => json(entry)['type'] == 'remote') &&
      (!store.box.running || store.box.selectedProfileId != store.profile['id']);
    return PopScope(onPopInvokedWithResult: (didPop, _) {
      if (didPop) { _visible = false; _invalidateRuns(); }
    }, child: Scaffold(title: context.tr(title), isLoading: store.saving || store.loading,
      primaryAction: IconButtonData(glyph: AppGlyphs.add, tooltip: context.tr('Add'), onPressed: blocked ? null : () => _edit(context)),
      iconActions: [
        IconButtonData(glyph: AppGlyphs.refresh, tooltip: context.tr('Reload'), onPressed: blocked ? null : store.load),
        if (entries.length > 1) IconButtonData(glyph: AppGlyphs.sort, tooltip: context.tr('Reorder'),
          onPressed: blocked ? null : _reorder),
      ],
      body: entries.isEmpty ? NullStatus(label: context.tr('No results'), illustration: NullStatusIllustration.profile,
        action: TonalButton(size: TonalButtonSize.bar, glyph: AppGlyphs.add, label: context.tr('Add'), onPressed: blocked ? null : () => _edit(context)))
        : Column(children: [
          if (needsStart)
            Padding(padding: EdgeInsets.fromLTRB(32, context.contentTopPadding, 32, 8),
              child: Text(context.tr('Select and start this profile to update remote rule sets.'), style: context.listCaptionStyle)),
          Expanded(child: ListView.separated(padding: EdgeInsets.fromLTRB(16,
            needsStart ? 8 : context.contentTopPadding,
            16, 16 + context.bottomInset),
            itemCount: entries.length, separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final entry = entries[index];
              final revision = store.revision, targetStore = store, epoch = _runEpoch;
              final label = _label(entry, index), type = widget.scriptType;
              final requestId = type == null ? null : store.scriptRequestId(type, index);
              final running = requestId != null;
              final remoteTags = _ruleSetEntries && json(entry)['type'] == 'remote' ? ruleSetTags(entry) : const <String>[];
              final updatingRuleSet = remoteTags.any(store.isRuleSetUpdating);
              final ruleSetError = _ruleSetErrors[remoteTags.join('\u0000')];
              final isDisabled = _toggleableEntries && entry is Map && entry['disabled'] == true;
              final menu = [
                if (remoteTags.isNotEmpty)
                  PopupMenuItem(glyph: AppGlyphs.sync, label: context.tr('Update'),
                    onPressed: !_visible || _editing || !remoteTags.every(store.canUpdateRuleSet) ? null : () => _updateRuleSet(remoteTags,
                      expectedStore: targetStore, expectedRevision: revision, expectedEpoch: epoch)),
                if (type != null && _visible && !_editing && store.canRunScript(type, index))
                  PopupMenuItem(glyph: AppGlyphs.playPause(0), label: context.tr('Run script'), onPressed: () => _run(index,
                    expectedStore: targetStore, expectedRevision: revision, expectedType: type, expectedEpoch: epoch)),
                if (type != null && requestId != null && _visible && !_editing && !store.isScriptCanceling(type, index))
                  PopupMenuItem(glyph: AppGlyphs.close, label: context.tr('Cancel script'), onPressed: () => _cancel(index,
                    expectedStore: targetStore, expectedRequestId: requestId)),
                if (_toggleableEntries && entry is Map)
                  PopupMenuItem(glyph: isDisabled ? AppGlyphs.toggleOn : AppGlyphs.toggle,
                    label: context.tr(isDisabled ? 'Enable' : 'Disable'),
                    onPressed: blocked ? null : () => _toggleDisabled(index, expectedStore: targetStore, expectedRevision: revision)),
                PopupMenuItem(glyph: AppGlyphs.edit, label: context.tr('Edit'), onPressed: blocked ? null : () =>
                  _edit(context, index: index, expectedStore: targetStore, expectedRevision: revision)),
                PopupMenuItem(glyph: AppGlyphs.delete, label: context.tr('Delete'), danger: true, onPressed: blocked ? null : () =>
                  _remove(index, expectedStore: targetStore, expectedRevision: revision)),
              ];
              final summary = configEntrySummary(entry);
              return ContextMenuRegion(key: ValueKey('config-entry-$index'), menuItems: menu,
                child: Card(radius: AppCorner.xl, onPressed: blocked ? null : () =>
                  _edit(context, index: index, expectedStore: targetStore, expectedRevision: revision), child: ListItem(
                leading: GlyphIcon(type == null ? AppGlyphs.profiles : AppGlyphs.code),
                title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: ruleSetError == null && !isDisabled
                  ? Text(summary, maxLines: 2, overflow: TextOverflow.ellipsis)
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(summary, maxLines: 2, overflow: TextOverflow.ellipsis),
                      if (isDisabled) Text(context.tr('Disabled'), style: context.listCaptionStyle),
                      if (ruleSetError != null) Text(context.tr(ruleSetError), style: context.listCaptionStyle.copyWith(color: context.colorScheme.error)),
                    ]),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (updatingRuleSet) Padding(padding: const EdgeInsets.only(right: 8),
                    child: ActivityIndicator(key: ValueKey('rule-set-updating-$index'), size: 18,
                      semanticLabel: context.tr('Updating rule set'))),
                  if (running) Padding(padding: const EdgeInsets.only(right: 8),
                    child: ActivityIndicator(key: ValueKey('script-running-$index'), size: 18, semanticLabel: context.tr('Running script'))),
                  BoxMenu(items: menu),
                ]),
              )));
            },
          )),
        ]),
    ));
  }
}

/// Reads a panel script's text without exposing its JSON wrapper to the reader.
String? scriptResultText(String result) {
  if (result.isEmpty) return null;
  final Object? value;
  try { value = jsonDecode(result); } on FormatException { return result; }
  return switch (value) {
    null || '' => null,
    final String text => text,
    {'title': final Object title} => [title, if ((value as Map)['content'] case final Object content) content].join('\n'),
    final Map map when map.isEmpty => null,
    _ => result,
  };
}

String scriptOutputText(Json output, {String noOutput = 'No output'}) {
  final error = output['error'] as String? ?? '';
  final result = scriptResultText(output['result'] as String? ?? '');
  final parts = [if (error.isNotEmpty) error, if (result != null) result,
    ...(output['logs'] as List? ?? []).whereType<String>()];
  return parts.isEmpty ? noOutput : parts.join('\n');
}

class ScriptOutputDialog extends StatefulWidget {
  const ScriptOutputDialog({super.key, required this.name, required this.output, this.invalidation, this.isValid});
  final String name;
  final Json output;
  final Listenable? invalidation;
  final bool Function()? isValid;
  @override State<ScriptOutputDialog> createState() => _ScriptOutputDialogState();
}

class _ScriptOutputDialogState extends State<ScriptOutputDialog> {
  bool _closing = false;
  bool get _valid => widget.isValid?.call() != false;

  @override void initState() {
    super.initState();
    widget.invalidation?.addListener(_checkValidity);
  }

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _checkValidity();
  }

  @override void didUpdateWidget(ScriptOutputDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.invalidation, widget.invalidation)) {
      oldWidget.invalidation?.removeListener(_checkValidity);
      widget.invalidation?.addListener(_checkValidity);
    }
    _checkValidity();
  }

  void _checkValidity() {
    if (_closing || _valid) return;
    _closing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      // Remove this result route even if another result or editor is above it.
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override void dispose() {
    widget.invalidation?.removeListener(_checkValidity);
    super.dispose();
  }

  Future<void> _copy(String text) async {
    if (_closing || !_valid) return;
    final box = context.box;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted && _valid) box.messages.add(context.tr('Copied'));
    } catch (failure) { if (mounted && _valid) box.report(failure); }
  }

  @override Widget build(BuildContext context) {
    if (_closing || !_valid) return const SizedBox.shrink();
    final text = scriptOutputText(widget.output, noOutput: context.tr('No output'));
    // Prism alerts bound their content and scroll it while keeping actions fixed.
    return AlertDialog(key: const ValueKey('script-output-dialog'), title: context.tr('Script output'),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SelectableText(widget.name, style: AppTextStyle.headline.of(context)),
        const SizedBox(height: 12),
        SelectableText(text, key: const ValueKey('script-output-text')),
      ]), actions: [
        TextButton(key: const ValueKey('copy-script-output'), onPressed: () => _copy(text), child: Text(context.tr('Copy'))),
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('Close'))),
      ]);
  }
}

/// The name a list entry is known by, when it carries one.
String? configEntryName(Object? entry) {
  if (entry is! Map) return null;
  for (final key in ['name', 'tag', 'action', 'type']) {
    final raw = entry[key];
    final value = raw is List ? raw.join(', ') : raw?.toString();
    if (value != null && value.isNotEmpty) return value;
  }
  return null;
}

String configEntrySummary(Object? entry) => entry is! Map ? '$entry' :
  entry['url']?.toString() ?? entry['path']?.toString() ?? entry['server']?.toString() ?? jsonEncode(entry);

class ConfigOrderPage extends StatefulWidget {
  const ConfigOrderPage({super.key, required this.store, required this.title, required this.path});
  final ProfileConfigStore store;
  final String title;
  final List<String> path;
  @override State<ConfigOrderPage> createState() => _ConfigOrderPageState();
}
class _ConfigOrderPageState extends State<ConfigOrderPage> {
  // Each row has its own identity, so two equal rule lines keep distinct keys.
  late final List<List<Object?>> _entries;
  late final String _original, _revision;
  List<Object?> get _values => [for (final entry in _entries) entry.single];
  bool _saving = false;
  String? _error;
  @override void initState() {
    super.initState();
    _entries = [for (final item in widget.store.items(widget.path)) [item]];
    _original = jsonEncode(_values);
    _revision = widget.store.revision;
  }
  @override Widget build(BuildContext context) => BoxEditGuard(dirty: jsonEncode(_values) != _original, busy: _saving,
    child: Scaffold(title: context.tr('Reorder'), isLoading: _saving,
    confirmationAction: IconButtonData(glyph: AppGlyphs.check, tooltip: context.tr('Save'), onPressed: _saving ? null : () async {
      setState(() => _saving = true);
      try {
        final saved = await widget.store.set(widget.path, _values, expectedRevision: _revision, rethrowFailure: true);
        if (mounted && saved) context.safeNestedPop();
      } catch (failure) { if (mounted) setState(() => _error = BoxController.describe(failure)); }
      finally { if (mounted) setState(() => _saving = false); }
    }),
    body: Column(children: [
      if (_error != null) Padding(padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 8), child: SelectableText(_error!, style: TextStyle(color: context.colorScheme.error))),
      Expanded(child: AbsorbPointer(absorbing: _saving, child: PrismReorderableListView(
        padding: EdgeInsets.fromLTRB(16, _error == null ? context.contentTopPadding : 0, 16, 16 + context.bottomInset),
        itemCount: _entries.length,
        proxyDecorator: commonProxyDecorator,
        onReorderItem: (old, next) { if (!_saving) setState(() => _entries.insert(next, _entries.removeAt(old))); },
        itemBuilder: (context, index) => ReorderDragStartListener(key: ObjectKey(_entries[index]), index: index,
          child: ListItem(trailing: SortHandle(index: index),
            // A position would move with the drag, so an unnamed entry shows its content.
            title: Text(configEntryName(_entries[index].single) ?? configEntrySummary(_entries[index].single), maxLines: 2, overflow: TextOverflow.ellipsis))),
      ))),
    ]),
  ));
}

class ConfigValueEditor extends StatefulWidget {
  const ConfigValueEditor({super.key, required this.title, required this.initial, required this.onSave,
    this.scriptType, this.allowLines = false, this.ruleKind, this.resources = const []});
  final String title;
  final dynamic initial;
  final Future<bool> Function(dynamic value) onSave;
  final String? scriptType;
  final bool allowLines;
  final String? ruleKind;
  final List<String> resources;
  @override State<ConfigValueEditor> createState() => _ConfigValueEditorState();
}

enum _EditorMode { json, line, source, form }

class _ConfigValueEditorState extends State<ConfigValueEditor> {
  static const _mono = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.6);
  late final _original = configEncoder.convert(widget.initial);
  late final _text = JsonEditorController()..text = _original;
  late final _line = TextEditingController(text: widget.initial is String ? widget.initial as String : '');
  late final _source = TextEditingController();
  late String _lastText = _original;
  late _EditorMode _mode = widget.allowLines && widget.initial is String ? _EditorMode.line : _EditorMode.json;
  Json _formMap = {};
  final Map<String, TextEditingController> _formFields = {};
  bool _saving = false;
  String? _error;

  bool get _isScript => widget.ruleKind != null && widget.ruleKind!.startsWith('scripts.');
  bool get _supportsMatch => widget.ruleKind != null &&
    (widget.ruleKind!.startsWith('http_rewrite.') || widget.ruleKind == 'scripts.http');

  List<_EditorMode> get _availableModes => [
    _EditorMode.json,
    if (widget.allowLines) _EditorMode.line,
    if (_isScript) _EditorMode.source,
    if (widget.ruleKind != null) _EditorMode.form,
  ];

  @override void initState() {
    super.initState();
    _text.addListener(_changed);
    _line.addListener(_changed);
    _source.addListener(_changed);
  }

  void _changed() {
    final current = _currentSerialized();
    if (_lastText == current) return;
    _lastText = current;
    if (mounted) setState(() {});
  }

  String _currentSerialized() => switch (_mode) {
    _EditorMode.json => _text.text,
    _EditorMode.line => configEncoder.convert(_line.text),
    _EditorMode.source => configEncoder.convert({..._formMap, 'source': _source.text}),
    _EditorMode.form => configEncoder.convert(_formMap),
  };

  bool get _dirty => _currentSerialized() != _original;

  String _eventName() {
    try { return json(decodeConfigJson(_text.text))['event'] as String? ?? 'network-changed'; }
    catch (_) { return 'network-changed'; }
  }

  void _setEvent(String event) {
    try {
      final value = decodeConfigJson(_text.text);
      if (value is! Map) throw const FormatException('JSON object required');
      final updated = {...json(value), 'event': event};
      _formMap = Map<String, dynamic>.of(updated);
      _text.text = configEncoder.convert(updated);
      setState(() => _error = null);
    } catch (failure) { setState(() => _error = BoxController.describe(failure)); }
  }

  TextEditingController _fieldController(String key, String initial) {
    return _formFields.putIfAbsent(key, () => TextEditingController(text: initial));
  }

  void _syncFormControllers() {
    for (final controller in _formFields.values) { controller.dispose(); }
    _formFields.clear();
  }

  void _switchMode(_EditorMode next) {
    if (next == _mode || _saving) return;
    // Commit current mode to _text first.
    if (_mode == _EditorMode.line) {
      _text.text = configEncoder.convert(_line.text);
    } else if (_mode == _EditorMode.source) {
      final merged = Map<String, dynamic>.of(_formMap);
      merged['source'] = _source.text;
      _formMap = merged;
      _text.text = configEncoder.convert(merged);
    } else if (_mode == _EditorMode.form) {
      _text.text = configEncoder.convert(_formMap);
    }

    // Load next mode from _text.
    try {
      if (next == _EditorMode.line) {
        final decoded = decodeConfigJson(_text.text);
        if (decoded is String) {
          _line.text = decoded;
        } else {
          _line.text = '';
        }
      } else if (next == _EditorMode.source) {
        final decoded = decodeConfigJson(_text.text);
        if (decoded is! Map) throw const FormatException('JSON object required');
        _formMap = json(decoded);
        _source.text = _formMap['source']?.toString() ?? '';
      } else if (next == _EditorMode.form) {
        final decoded = decodeConfigJson(_text.text);
        if (decoded is! Map) throw const FormatException('JSON object required');
        _formMap = json(jsonDecode(jsonEncode(decoded)));
        _syncFormControllers();
      }
      setState(() { _mode = next; _error = null; _lastText = _currentSerialized(); });
    } catch (failure) {
      setState(() => _error = BoxController.describe(failure));
    }
  }

  void _setFormValue(String key, dynamic value, {bool removeWhenEmpty = true}) {
    setState(() {
      if (value == null || (removeWhenEmpty && value is String && value.isEmpty)) {
        _formMap.remove(key);
      } else {
        _formMap[key] = value;
      }
      _text.text = configEncoder.convert(_formMap);
      _lastText = _text.text;
      _error = null;
    });
  }

  void _setFormInt(String key, String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      _setFormValue(key, null);
      return;
    }
    final parsed = int.tryParse(trimmed);
    if (parsed != null) {
      _setFormValue(key, parsed, removeWhenEmpty: false);
    } else {
      setState(() => _error = '${context.tr('Invalid value')}: $key');
    }
  }

  Future<void> _save() async {
    dynamic value;
    try {
      value = switch (_mode) {
        _EditorMode.json => decodeConfigJson(_text.text),
        _EditorMode.line => _line.text,
        _EditorMode.source => {..._formMap, 'source': _source.text},
        _EditorMode.form => Map<String, dynamic>.of(_formMap),
      };
    } catch (failure) {
      setState(() => _error = BoxController.describe(failure));
      return;
    }
    setState(() { _saving = true; _error = null; });
    try {
      final saved = await widget.onSave(value);
      if (mounted && saved) context.safeNestedPop();
    } catch (failure) { if (mounted) setState(() => _error = BoxController.describe(failure)); }
    finally { if (mounted) setState(() => _saving = false); }
  }

  Widget _formTextRow(String key, String label, {TextInputType? keyboardType, bool numeric = false, int maxLines = 1}) {
    final controller = _fieldController(key, _formMap[key]?.toString() ?? '');
    if (maxLines > 1) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: BoxField(
          label: context.tr(label),
          borderRadius: AppRadius.md,
          child: TextField(
            key: ValueKey('form-field-$key'),
            controller: controller,
            readOnly: _saving,
            minLines: 3,
            maxLines: maxLines,
            autocorrect: false,
            enableSuggestions: false,
            style: _mono,
            onChanged: (v) => _setFormValue(key, v, removeWhenEmpty: false),
          ),
        ),
      );
    }
    return FormRow(
      title: context.tr(label),
      trailing: FormRowTextField(
        key: ValueKey('form-field-$key'),
        controller: controller,
        keyboardType: keyboardType ?? (numeric ? TextInputType.number : TextInputType.text),
        autocorrect: false,
        enableSuggestions: false,
        onChanged: (v) => numeric ? _setFormInt(key, v) : _setFormValue(key, v),
      ),
    );
  }

  Widget _formToggleRow(String key, String label) {
    final value = _formMap[key] == true;
    return ListItem.toggle(
      key: ValueKey('form-toggle-$key'),
      title: Text(context.tr(label)),
      value: value,
      onChanged: _saving ? null : (next) => _setFormValue(key, next ? true : null, removeWhenEmpty: false),
    );
  }

  Widget _formOptionsRow(String key, String label, List<String> options, {String fallback = '', String emptyLabel = 'None'}) {
    final current = _formMap[key]?.toString() ?? fallback;
    final list = options.contains(current) ? options : [current, ...options];
    return AbsorbPointer(
      absorbing: _saving,
      child: ListItem<String>.options(
        key: ValueKey('form-options-$key'),
        title: Text(context.tr(label)),
        options: list,
        value: current,
        textBuilder: (v) => v.isEmpty ? context.tr(emptyLabel) : v,
        onChanged: (v) { if (!_saving) _setFormValue(key, v); },
      ),
    );
  }

  List<Widget> _buildFormWidgets(BuildContext context) {
    final kind = widget.ruleKind ?? '';
    final resourceOptions = ['', ...widget.resources];
    final items = <Widget>[
      _formTextRow('name', 'Name'),
      _formToggleRow('disabled', 'Disabled'),
      if (kind.startsWith('http_rewrite.') || kind == 'scripts.http' || kind == 'scripts.stream')
        _formTextRow('pattern', 'URL regex', keyboardType: TextInputType.url),
    ];
    switch (kind) {
      case 'http_rewrite.url_rewrite':
        items.addAll([
          _formOptionsRow('action', 'Action', const ['header', '302', '307', 'reject', 'reject-200', 'reject-dict', 'reject-tinygif'], fallback: 'header'),
          _formTextRow('replacement', 'Replacement', keyboardType: TextInputType.url),
        ]);
      case 'http_rewrite.header_rewrite':
        items.addAll([
          _formOptionsRow('phase', 'Phase', const ['request', 'response'], fallback: 'request'),
          _formOptionsRow('operation', 'Operation', const ['add', 'delete', 'replace', 'replace_regex'], fallback: 'add'),
          _formTextRow('header', 'Header'),
          _formTextRow('value', 'Value'),
          _formTextRow('regex', 'Regex'),
          _formTextRow('replacement', 'Replacement'),
        ]);
      case 'http_rewrite.body_rewrite':
        items.addAll([
          _formOptionsRow('phase', 'Phase', const ['request', 'response'], fallback: 'response'),
          _formTextRow('regex', 'Regex'),
          _formTextRow('replacement', 'Replacement'),
          _formTextRow('jq', 'jq expression'),
        ]);
      case 'http_rewrite.map_local':
        items.addAll([
          _formTextRow('status', 'Status', numeric: true),
          _formOptionsRow('data_type', 'Response data type', const ['', 'text', 'base64', 'tiny-gif', 'file']),
          if (widget.resources.isNotEmpty) _formOptionsRow('resource', 'Resource', resourceOptions),
        ]);
      case 'http_rewrite.map_remote':
        items.addAll([
          _formTextRow('replacement', 'Target URL', keyboardType: TextInputType.url),
          _formToggleRow('preserve_host', 'Preserve Host header'),
        ]);
      case 'scripts.http':
        items.addAll([
          _formOptionsRow('phase', 'Phase', const ['request', 'response'], fallback: 'response'),
          _formToggleRow('requires_body', 'Requires body'),
          _formToggleRow('binary_body', 'Binary body'),
          _formToggleRow('full_headers', 'Full headers'),
          _formOptionsRow('grpc_mode', 'gRPC mode', const ['', 'unary']),
          _formTextRow('max_body_bytes', 'Max body bytes', numeric: true),
          _formTextRow('timeout_ms', 'Timeout (ms)', numeric: true),
          if (widget.resources.isNotEmpty) _formOptionsRow('resource', 'Resource', resourceOptions),
          _formTextRow('argument', 'Argument'),
        ]);
      case 'scripts.stream':
        items.addAll([
          _formOptionsRow('type', 'Stream type', const ['websocket', 'tcp'], fallback: 'websocket'),
          _formOptionsRow('direction', 'Direction', const ['', 'client', 'server'], emptyLabel: 'Both'),
          _formToggleRow('binary_body', 'Binary body'),
          _formTextRow('max_body_bytes', 'Max body bytes', numeric: true),
          _formTextRow('timeout_ms', 'Timeout (ms)', numeric: true),
          if (widget.resources.isNotEmpty) _formOptionsRow('resource', 'Resource', resourceOptions),
          _formTextRow('argument', 'Argument'),
        ]);
      case 'scripts.cron':
        items.addAll([
          _formTextRow('cron', 'Cron expression'),
          _formTextRow('timezone', 'Timezone'),
          _formTextRow('timeout_ms', 'Timeout (ms)', numeric: true),
          if (widget.resources.isNotEmpty) _formOptionsRow('resource', 'Resource', resourceOptions),
          _formTextRow('argument', 'Argument'),
        ]);
      case 'scripts.event':
        items.addAll([
          _formOptionsRow('event', 'Event trigger', const ['network-changed', 'engine-started', 'profile-reloaded'], fallback: 'network-changed'),
          _formTextRow('timeout_ms', 'Timeout (ms)', numeric: true),
          if (widget.resources.isNotEmpty) _formOptionsRow('resource', 'Resource', resourceOptions),
          _formTextRow('argument', 'Argument'),
        ]);
      case 'scripts.generic':
        items.addAll([
          _formTextRow('timeout_ms', 'Timeout (ms)', numeric: true),
          if (widget.resources.isNotEmpty) _formOptionsRow('resource', 'Resource', resourceOptions),
          _formTextRow('argument', 'Argument'),
        ]);
    }
    final allowResponseSubjects = (kind == 'http_rewrite.header_rewrite' || kind == 'http_rewrite.body_rewrite' || kind == 'scripts.http') &&
      _formMap['phase'] == 'response';
    return [
      generateSection(items: items),
      if (kind == 'http_rewrite.map_local') _formTextRow('data', 'Body', maxLines: 10),
      if (_supportsMatch)
        _MatchConditionEditor(
          value: _formMap['match'] is Map ? json(_formMap['match']) : null,
          allowResponseSubjects: allowResponseSubjects,
          disabled: _saving,
          onChanged: (next) => _setFormValue('match', next, removeWhenEmpty: false),
        ),
    ];
  }

  @override void dispose() {
    _text.dispose();
    _line.dispose();
    _source.dispose();
    for (final controller in _formFields.values) { controller.dispose(); }
    super.dispose();
  }

  @override Widget build(BuildContext context) {
    final modes = _availableModes;
    return BoxEditGuard(dirty: _dirty, busy: _saving,
      child: BoxPage(title: widget.title, loading: _saving,
      confirmationAction: IconButtonData(glyph: AppGlyphs.check, tooltip: context.tr('Save'), onPressed: _saving ? null : _save),
      children: [
        if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: SelectableText(_error!, style: TextStyle(color: context.colorScheme.error))),
        if (modes.length > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: AbsorbPointer(
              absorbing: _saving,
              child: ListItem<_EditorMode>.options(
                key: const ValueKey('config-editor-mode'),
                title: Text(context.tr('Editor mode')),
                options: modes,
                value: _mode,
                textBuilder: (mode) => context.tr(switch (mode) {
                  _EditorMode.json => 'JSON',
                  _EditorMode.line => 'Rule line',
                  _EditorMode.source => 'Script source',
                  _EditorMode.form => 'Structured form',
                }),
                onChanged: _switchMode,
              ),
            ),
          ),
        if (widget.scriptType == 'event' && _mode == _EditorMode.json)
          AbsorbPointer(absorbing: _saving, child: ListItem<String>.options(key: const ValueKey('script-event-trigger'), title: Text(context.tr('Event trigger')),
            options: const ['network-changed', 'engine-started', 'profile-reloaded'], value: _eventName(),
            textBuilder: (event) => context.tr(switch (event) {
              'network-changed' => 'Network changes', 'engine-started' => 'Engine startup', 'profile-reloaded' => 'Configuration reload', _ => event,
            }), onChanged: (event) { if (!_saving) _setEvent(event); })),
        if (_mode == _EditorMode.json)
          BoxField(label: context.tr('Configuration'), borderRadius: AppRadius.md,
            child: TextField(controller: _text, readOnly: _saving, maxLines: 16, minLines: 8, autocorrect: false, enableSuggestions: false,
            smartDashesType: SmartDashesType.disabled, smartQuotesType: SmartQuotesType.disabled,
            textAlignVertical: TextAlignVertical.top,
            style: _mono,
          ))
        else if (_mode == _EditorMode.line)
          BoxField(label: context.tr('Rule line'), borderRadius: AppRadius.md,
            child: TextField(key: const ValueKey('config-line-editor'), controller: _line, readOnly: _saving, maxLines: 8, minLines: 3,
            autocorrect: false, enableSuggestions: false,
            smartDashesType: SmartDashesType.disabled, smartQuotesType: SmartQuotesType.disabled,
            textAlignVertical: TextAlignVertical.top,
            style: _mono,
          ))
        else if (_mode == _EditorMode.source)
          BoxField(label: context.tr('Script source'), borderRadius: AppRadius.md,
            child: TextField(key: const ValueKey('config-source-editor'), controller: _source, readOnly: _saving, maxLines: 20, minLines: 10,
            autocorrect: false, enableSuggestions: false,
            smartDashesType: SmartDashesType.disabled, smartQuotesType: SmartQuotesType.disabled,
            textAlignVertical: TextAlignVertical.top,
            style: _mono,
          ))
        else
          ..._buildFormWidgets(context),
      ],
    ));
  }
}

class _MatchConditionEditor extends StatelessWidget {
  const _MatchConditionEditor({
    required this.value,
    required this.allowResponseSubjects,
    required this.disabled,
    required this.onChanged,
  });
  final Json? value;
  final bool allowResponseSubjects;
  final bool disabled;
  final ValueChanged<Json?> onChanged;

  static const _requestSubjects = ['url', 'request.method', 'request.header'];
  static const _responseSubjects = ['url', 'request.method', 'request.header', 'response.status', 'response.header'];
  static const _operators = ['equals', 'regex'];

  List<String> get _subjects => allowResponseSubjects ? _responseSubjects : _requestSubjects;

  static Json _defaultLeaf() => {'subject': 'request.method', 'equals': 'GET'};
  static Json _defaultGroup(String kind) => {kind: [_defaultLeaf()]};

  static String _nodeKind(Json node) {
    if (node['all'] is List) return 'all';
    if (node['any'] is List) return 'any';
    return 'leaf';
  }

  static String _leafOperator(Json node) => node.containsKey('regex') ? 'regex' : 'equals';

  Widget _buildNode(BuildContext context, Json node, int depth, String nodePath, ValueChanged<Json> onUpdate, VoidCallback? onRemove) {
    final kind = _nodeKind(node);
    final indent = depth * 12.0;
    if (kind == 'all' || kind == 'any') {
      final children = (node[kind] as List? ?? const []).map((item) => json(item)).toList();
      return Padding(
        padding: EdgeInsets.only(left: indent, top: 8),
        child: Card(radius: AppCorner.lg, child: Padding(padding: const EdgeInsets.all(8), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(child: AbsorbPointer(
                absorbing: disabled,
                child: ListItem<String>.options(
                  title: Text(context.tr('Match group')),
                  options: const ['all', 'any', 'leaf'],
                  value: kind,
                  textBuilder: (k) => context.tr(switch (k) { 'all' => 'All (AND)', 'any' => 'Any (OR)', _ => 'Condition' }),
                  onChanged: (next) {
                    if (next == kind) return;
                    if (next == 'all' || next == 'any') {
                      onUpdate({next: children.isEmpty ? [_defaultLeaf()] : children});
                    } else {
                      onUpdate(children.isNotEmpty ? children.first : _defaultLeaf());
                    }
                  },
                ),
              )),
              if (onRemove != null)
                IconButton(tooltip: context.tr('Remove'), icon: const GlyphIcon(AppGlyphs.delete), onPressed: disabled ? null : onRemove),
            ]),
            for (var i = 0; i < children.length; i++)
              _buildNode(
                context,
                children[i],
                depth + 1,
                '$nodePath.$i',
                (updated) {
                  final next = List<Json>.of(children)..[i] = updated;
                  onUpdate({kind: next});
                },
                children.length > 1 ? () {
                  final next = List<Json>.of(children)..removeAt(i);
                  onUpdate({kind: next});
                } : null,
              ),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 4, children: [
              TonalButton(label: context.tr('Add condition'), onPressed: disabled ? null : () => onUpdate({kind: [...children, _defaultLeaf()]})),
              TonalButton(label: context.tr('Add group'), onPressed: disabled ? null : () => onUpdate({kind: [...children, _defaultGroup(kind == 'all' ? 'any' : 'all')]})),
            ]),
          ],
        ))),
      );
    }
    // Leaf predicate
    final rawSubject = node['subject']?.toString() ?? 'url';
    final subjectOptions = _subjects.contains(rawSubject) ? _subjects : [rawSubject, ..._subjects];
    final subject = rawSubject.isEmpty ? 'url' : rawSubject;
    final op = _leafOperator(node);
    final needsHeader = subject == 'request.header' || subject == 'response.header';
    final header = node['header']?.toString() ?? '';
    final val = node[op]?.toString() ?? '';
    return Padding(
      padding: EdgeInsets.only(left: indent, top: 8),
      child: Card(radius: AppCorner.lg, child: Padding(padding: const EdgeInsets.all(8), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(child: AbsorbPointer(
              absorbing: disabled,
              child: ListItem<String>.options(
                title: Text(context.tr('Subject')),
                options: subjectOptions,
                value: subject,
                textBuilder: (s) => s,
                onChanged: (next) {
                  final updated = Map<String, dynamic>.of(node)..['subject'] = next;
                  if (next != 'request.header' && next != 'response.header') updated.remove('header');
                  if (next == 'response.status' && op == 'equals') {
                    final parsed = int.tryParse(val.trim());
                    updated['equals'] = parsed ?? 200;
                  } else if (op == 'equals' && updated['equals'] is int) {
                    updated['equals'] = updated['equals'].toString();
                  }
                  onUpdate(updated);
                },
              ),
            )),
            if (onRemove != null)
              IconButton(tooltip: context.tr('Remove'), icon: const GlyphIcon(AppGlyphs.delete), onPressed: disabled ? null : onRemove),
          ]),
          if (needsHeader)
            AbsorbPointer(
              absorbing: disabled,
              child: FormRow(
                title: context.tr('Header'),
                trailing: FormRowTextField(
                  key: ValueKey('match-header-$nodePath-$subject'),
                  initialValue: header,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (v) => onUpdate({...node, 'header': v}),
                ),
              ),
            ),
          AbsorbPointer(
            absorbing: disabled,
            child: ListItem<String>.options(
              title: Text(context.tr('Operator')),
              options: _operators,
              value: op,
              textBuilder: (o) => o,
              onChanged: (next) {
                if (next == op) return;
                final updated = Map<String, dynamic>.of(node);
                updated.remove('equals');
                updated.remove('regex');
                updated[next] = subject == 'response.status' && next == 'equals' ? (int.tryParse(val.trim()) ?? 200) : val;
                onUpdate(updated);
              },
            ),
          ),
          AbsorbPointer(
            absorbing: disabled,
            child: FormRow(
              title: context.tr('Value'),
              trailing: FormRowTextField(
                key: ValueKey('match-val-$nodePath-$subject-$op'),
                initialValue: val,
                keyboardType: subject == 'response.status' && op == 'equals' ? TextInputType.number : TextInputType.text,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (v) {
                  final dynamic typed = subject == 'response.status' && op == 'equals' ? (int.tryParse(v.trim()) ?? v) : v;
                  onUpdate({...node, op: typed});
                },
              ),
            ),
          ),
        ],
      ))),
    );
  }

  @override Widget build(BuildContext context) {
    final current = value;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          generateSection(
            title: context.tr('Match conditions'),
            items: [
              if (current == null)
                ListItem(
                  key: const ValueKey('add-match-conditions'),
                  title: Text(context.tr('Add match conditions')),
                  trailing: const GlyphIcon(AppGlyphs.add),
                  onTap: disabled ? null : () => onChanged(_defaultGroup('all')),
                )
              else
                ListItem(
                  key: const ValueKey('clear-match-conditions'),
                  title: Text(context.tr('Clear match conditions')),
                  trailing: const GlyphIcon(AppGlyphs.delete),
                  onTap: disabled ? null : () => onChanged(null),
                ),
            ],
          ),
          if (current != null) _buildNode(context, current, 0, 'root', onChanged, null),
        ],
      ),
    );
  }
}
