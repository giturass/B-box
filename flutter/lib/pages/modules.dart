import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../components/code_editor.dart';
import '../components/form.dart';
import '../components/profile_card.dart';
import '../widgets.dart';
import 'configuration.dart';
import 'module_panels.dart';

const _path = ['experimental', 'modules'];
const _scriptsOff = 'Script module disabled';
const _noLines = 'This module has no configuration entries.';
const _unsupported = 'Invalid Surge module (.sgmodule)';
const _invalidUrl = 'Enter an HTTP, HTTPS or Surge module link';
typedef _PreparedModule = ({Json item, bool scriptsOff});
const _sections = {
  'dns servers': 'DNS servers', 'dns rules': 'DNS rules', 'rule sets': 'Rule sets', 'rule': 'Routing rules',
  'mitm': 'Hostname', 'url rewrite': 'URL rewrite', 'header rewrite': 'Header rewrite',
  'body rewrite': 'Body rewrite', 'map local': 'Map local', 'map remote': 'Map Remote',
  'script': 'Script', 'panel': 'Panel declarations',
};

extension _ModuleLabels on BuildContext {
  String moduleTr(String value) => Localizations.localeOf(this).languageCode == 'zh' ? const {
    'Source':'来源', 'Enabled':'已开启', 'Routing rules':'分流规则', 'Import from URL':'通过URL导入',
  }[value] ?? tr(value) : value;
}

String moduleCount(BuildContext context, int count) => context.tr(count == 1 ? '1 item' : '{count} items').replaceAll('{count}', '$count');

bool _hasApplicableLines(Json lines) => lines.values.any((value) => value is List && value.isNotEmpty);

bool _valid(Json info) => info['supported'] == true && (info['error'] as String? ?? '').isEmpty && _hasApplicableLines(json(info['lines']));

bool _switchArgument(String initial, String value) =>
  (initial == 'true' || initial == 'false') && (value == 'true' || value == 'false');

// Only unwrap an install link once. The source saved in the profile and sent to
// the downloader must always be the underlying HTTP(S) URL.
final _invalidUrlChars = RegExp(r'[\s\x00-\x1F\x7F-\x9F\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]');

List<String> moduleUrls(String text) {
  final urls = <String>{};
  for (final token in text.trim().split(RegExp(r'\s+'))) {
    var url = token;
    var uri = Uri.tryParse(url);
    if (uri != null && uri.scheme == 'surge') {
      final install = (uri.host == 'install-module' && (uri.path.isEmpty || uri.path == '/')) ||
        (uri.host.isEmpty && uri.path == '/install-module');
      final targets = uri.queryParametersAll['url'];
      if (!install || uri.userInfo.isNotEmpty || uri.hasPort || targets == null || targets.length != 1) {
        throw const FormatException(_invalidUrl);
      }
      url = targets.single;
      uri = Uri.tryParse(url);
    }
    if (uri == null || !{'http','https'}.contains(uri.scheme) || uri.host.isEmpty ||
        (uri.hasPort && (uri.port <= 0 || uri.port > 65535)) ||
        uri.userInfo.isNotEmpty || _invalidUrlChars.hasMatch(url)) {
      throw const FormatException(_invalidUrl);
    }
    urls.add(uri.toString());
  }
  return urls.toList();
}

void _validateDescription(BuildContext context, Json info) {
  if (info['error'] case final String error when error.isNotEmpty) throw FormatException(error);
  if (info['supported'] != true) throw FormatException(context.tr(_unsupported));
  if (!_hasApplicableLines(json(info['lines']))) throw FormatException(context.tr(_noLines));
}

Json _overrides(Json defaults, Json values) => {
  for (final entry in values.entries)
    if (defaults.containsKey(entry.key) && defaults[entry.key] != entry.value) entry.key: entry.value,
};

class ModuleActions extends ChangeNotifier {
  ModuleActions(this.store) : session = store.box.sessionRevision;
  final ProfileConfigStore store;
  final int session;
  String? working;
  bool _disposed = false;
  final _descriptions = <String, ({String content, Future<Json> info})>{};
  List<Json> get modules => store.entries(_path);
  bool get local => !_disposed && !store.box.remote && store.box.sessionRevision == session;
  Json? find(String id) => modules.where((item) => item['id'] == id).firstOrNull;

  void check(String revision) {
    if (!local || !store.ready || store.revision != revision || store.loading) throw StateError('Configuration changed; reload it before saving');
  }

  Future<bool> action(String key, Future<void> Function() body) async {
    if (!local || working != null || store.saving || store.loading || !store.ready) return false;
    working = key; notifyListeners();
    try { await body(); return true; }
    catch (failure) { if (local) store.box.report(failure); return false; }
    finally { working = null; if (!_disposed) notifyListeners(); }
  }

  Future<void> write(List<Json> next, String revision, {List<String> checkIds = const []}) async {
    check(revision);
    if (checkIds.isNotEmpty) {
      await store.box.call('profiles.moduleCheck', {'id': store.profile['id'], 'revision': revision,
        'modules': jsonEncode(next), 'checkIds': checkIds});
      check(revision);
    }
    if (!await store.set(_path, next, remove: next.isEmpty, expectedRevision: revision, rethrowFailure: true)) {
      throw StateError('Configuration changed; reload it before saving');
    }
  }

  Future<void> put(Json next, String revision, {bool validate = false}) => write([
    for (final item in modules) item['id'] == next['id'] ? next : item,
    if (find(next['id'] as String) == null) next,
  ], revision, checkIds: validate ? [next['id'] as String] : const []);

  Future<Json> describe(Json item) async => json(jsonDecode(await store.box.call('profiles.moduleDescribe', {'module': jsonEncode(item)}) as String));
  Future<Json> description(Json item) {
    final id = item['id'] as String, content = jsonEncode(item);
    final cached = _descriptions[id];
    if (cached != null && cached.content == content) return cached.info;
    final info = describe(item);
    _descriptions[id] = (content: content, info: info);
    return info;
  }
  Future<Json> details(String id, String revision) async => json(jsonDecode(await store.box.call('profiles.moduleDetails', {
    'id': store.profile['id'], 'revision': revision, 'moduleId': id,
  }) as String));

  Future<Json?> _requestArguments(BuildContext context, Json info) {
    final defaults = json(info['defaults']);
    final values = {...defaults, ...json(info['arguments'])};
    return openForm<Json>(context, StatefulBuilder(builder: (context, setState) => FormPage(
      title: 'Arguments', error: info['error'] as String?,
      onSave: () => Navigator.pop(context, values),
      children: [generateSection(items: [
        for (final entry in defaults.entries)
          if (_switchArgument(entry.value as String, values[entry.key] as String))
            ListItem.toggle(title: Text(entry.key), value: values[entry.key] == 'true',
              onChanged: (value) => setState(() => values[entry.key] = value.toString()))
          else
            FormRow(title: entry.key, trailing: FormRowTextField(
              initialValue: values[entry.key] as String, autocorrect: false, enableSuggestions: false,
              onChanged: (value) => values[entry.key] = value,
            )),
      ])],
    )));
  }

  Future<_PreparedModule?> _prepare(BuildContext context, Json source, String revision, {String? fallback}) async {
    check(revision);
    final candidate = Json.of(source);
    final previous = candidate['id'] == null ? null : find(candidate['id'] as String);
    var info = await describe(candidate);
    check(revision);
    if (!context.mounted) return null;
    final content = candidate['content'] as String;
    // A new or updated source can declare a policy missing from this profile.
    // Let the user choose it before the complete profile is checked.
    while (previous?['content'] != content && info['supported'] == true && json(info['defaults']).isNotEmpty) {
      final values = await _requestArguments(context, info);
      if (!context.mounted || values == null) return null;
      check(revision);
      final overrides = _overrides(json(info['defaults']), values);
      if (mapEquals(overrides, json(candidate['arguments']))) break;
      candidate['arguments'] = overrides;
      info = await describe(candidate);
      check(revision);
      if (!context.mounted) return null;
      if ((info['error'] as String? ?? '').isEmpty) break;
    }
    _validateDescription(context, info);
    final arguments = _overrides(json(info['defaults']), json(candidate.remove('arguments')));
    if (arguments.isNotEmpty) candidate['arguments'] = arguments;
    final enabled = previous == null || previous['enabled'] == true;
    final changed = previous == null || previous['content'] != content || previous['url'] != candidate['url'] ||
      !mapEquals(json(previous['arguments']), arguments) ||
      !mapEquals(json(previous['attachments']), json(candidate['attachments']));
    final name = info['name'] as String? ?? '', hasScripts = info['hasScripts'] as bool;
    final scriptsOff = enabled && changed && hasScripts;
    return (item: <String, dynamic>{...candidate, 'id': candidate['id'] ?? _newId(),
      'name': name.isNotEmpty ? name : (fallback ?? candidate['name'] ?? context.tr('Module')), 'enabled': enabled && !scriptsOff,
      'updated_at': DateTime.now().millisecondsSinceEpoch}, scriptsOff: scriptsOff);
  }

  Future<bool> save(BuildContext context, Json candidate, String revision, {String? fallback}) async {
    final next = await _prepare(context, candidate, revision, fallback: fallback);
    if (next == null) return false;
    await put(next.item, revision, validate: true);
    if (context.mounted) _reportImport(context, [next]);
    return true;
  }

  void _reportImport(BuildContext context, List<_PreparedModule> imported) {
    if (!local) return;
    if (imported.any((entry) => entry.scriptsOff)) store.box.messages.add(context.tr(_scriptsOff));
  }

  String _newId() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  Future<bool> toggle(BuildContext context, Json item, bool enabled, String revision, {bool invalid = false}) => action(item['id'] as String, () async {
    check(revision);
    if (enabled) {
      final info = await describe(item);
      if (!context.mounted) return;
      _validateDescription(context, info);
    } else if (invalid) {
      // Leaving another broken module enabled would fail the same profile
      // validation. Offer one reversible switch change for the affected set.
      final current = modules;
      final broken = <Json>[item];
      for (final other in current) {
        if (other['id'] == item['id'] || other['enabled'] != true) continue;
        final info = await description(other);
        check(revision);
        if (!_valid(info)) broken.add(other);
      }
      if (broken.length > 1) {
        if (!context.mounted || !await confirm(context, 'Disable invalid modules?', action: 'Turn off',
            message: broken.map((entry) => entry['name'] ?? entry['id']).join('\n'))) return;
        final ids = broken.map((entry) => entry['id']).toSet();
        await write([for (final entry in current) ids.contains(entry['id']) ? {...entry, 'enabled': false} : entry], revision);
        return;
      }
    }
    await put({...item, 'enabled': enabled}, revision);
  });

  Future<void> copyUrl(BuildContext context, Json item, String revision) async {
    try {
      check(revision);
      await Clipboard.setData(ClipboardData(text: item['url'] as String));
      if (local && context.mounted) store.box.messages.add(context.tr('Copied'));
    } catch (failure) { if (local) store.box.report(failure); }
  }

  Future<void> update(BuildContext context, Json item, String revision, {bool editUrl = false}) async {
    if (!local || !context.mounted) return;
    var url = item['url'] as String;
    if (editUrl) {
      final value = await showBoxDialog<String>(context: context, builder: (context) => InputDialog(
        title: context.tr('Edit URL'), value: url, keyboardType: TextInputType.url, validator: (value) {
          try {
            final urls = moduleUrls(value ?? '');
            if (urls.length != 1) return context.tr(_invalidUrl);
            if (modules.any((other) => other['id'] != item['id'] && other['url'] == urls.single)) return context.tr('Module already exists');
            return null;
          } on FormatException { return context.tr(_invalidUrl); }
        }));
      if (!context.mounted || value == null) return;
      final next = moduleUrls(value).single;
      if (next == url) return;
      url = next;
    }
    await action(item['id'] as String, () async {
      check(revision);
      final content = await store.box.call('profiles.moduleFetch', {'url': url});
      if (context.mounted) await save(context, {...item, 'url': url, 'content': content}, revision);
    });
  }

  Future<void> importUrls(BuildContext context, String text, String revision) async {
    check(revision);
    final known = modules.map((item) => item['url']).toSet();
    final urls = moduleUrls(text).where((url) => !known.contains(url));
    final added = <_PreparedModule>[];
    for (final url in urls) {
      check(revision);
      if (!context.mounted) return;
      final content = await store.box.call('profiles.moduleFetch', {'url': url});
      if (!context.mounted) return;
      final uri = Uri.parse(url);
      final name = uri.pathSegments.lastOrNull;
      final prepared = await _prepare(context, {'url': url, 'content': content}, revision, fallback: name == null || name.isEmpty ? uri.host : name);
      if (prepared == null) return;
      added.add(prepared);
    }
    if (added.isEmpty) throw const FormatException('Module already exists');
    if (!context.mounted) return;
    await write([...modules, ...added.map((entry) => entry.item)], revision,
      checkIds: [for (final entry in added) entry.item['id'] as String]);
    if (context.mounted) _reportImport(context, added);
  }

  Future<void> edit(BuildContext context, Json? item, String revision, {String? fallback}) => BaseNavigator.push<void>(context,
    _ModuleEditor(actions: this, item: item, revision: revision, fallback: fallback));

  @override void dispose() { _disposed = true; super.dispose(); }
}

class BBoxModulesPage extends StatefulWidget {
  const BBoxModulesPage({super.key, required this.store});
  final ProfileConfigStore store;
  @override State<BBoxModulesPage> createState() => _BBoxModulesPageState();
}

class _BBoxModulesPageState extends State<BBoxModulesPage> {
  late final actions = ModuleActions(widget.store);
  @override void dispose() { actions.dispose(); super.dispose(); }

  Future<void> _import(bool remote) async {
    final revision = widget.store.revision;
    if (remote) {
      final text = await showBoxDialog<String>(context: context, builder: (context) => InputDialog(
        title: context.moduleTr('Import from URL'), value: '', keyboardType: TextInputType.url, validator: (value) {
          try { moduleUrls(value ?? ''); return null; } on FormatException { return context.tr(_invalidUrl); }
        }));
      if (!mounted || text == null) return;
      await actions.action('import', () => actions.importUrls(context, text, revision));
      return;
    }
    Json? draft;
    String? fallback;
    final loaded = await actions.action('import', () async {
      actions.check(revision);
      final file = await widget.store.box.call('profiles.moduleFile');
      if (!mounted || file == null) return;
      actions.check(revision);
      final data = json(file);
      draft = {'content': data['content']};
      fallback = data['name'] as String?;
    });
    if (loaded && mounted && draft != null && actions.local) {
      await actions.edit(context, draft, revision, fallback: fallback);
    }
  }

  @override Widget build(BuildContext context) => ListenableBuilder(listenable: Listenable.merge([actions, widget.store, widget.store.box.stateChanges]), builder: (context, _) {
    if (!actions.local) return const BoxPage(title: 'Modules', children: [EmptyState('Disconnect remote session to edit local profiles')]);
    final modules = actions.modules, revision = widget.store.revision;
    final available = actions.local && actions.working == null && !widget.store.saving && !widget.store.loading;
    Widget row(int index) {
      final item = modules[index], id = item['id'] as String, remote = (item['url'] as String? ?? '').isNotEmpty;
      final source = context.tr(remote ? 'Remote' : 'Local');
      return SortableItem(key: ValueKey(id), index: index, child: ContextMenuRegion(menuItems: !available ? null : [
        if (remote) ...[
          PopupMenuItem(glyph: AppGlyphs.sync, label: context.tr('Update'), onPressed: () => actions.update(context, item, revision)),
          PopupMenuItem(glyph: AppGlyphs.edit, label: context.tr('Edit URL'), onPressed: () => actions.update(context, item, revision, editUrl: true)),
        ],
        PopupMenuItem(danger: true, glyph: AppGlyphs.delete, label: context.tr('Delete'), onPressed: () async {
          if (await confirm(context, 'Tip', message: 'Delete this module?') && context.mounted) {
            await actions.action(id, () => actions.write(actions.modules.where((entry) => entry['id'] != id).toList(), revision));
          }
        }),
      ], child: ItemPositionProvider(position: ItemPosition.get(index, modules.length), child: FutureBuilder<Json>(
        future: actions.description(item), builder: (context, snapshot) {
          final info = snapshot.data;
          final valid = info != null && _valid(info) && !snapshot.hasError;
          final note = snapshot.hasError || (info != null && !valid) ? context.tr('Invalid module')
            : info?['hasScripts'] == true ? context.tr('Script') : '';
          return DecorationListItem(
            contentPadding: const EdgeInsets.only(left: 16), title: Text(item['name'] as String? ?? context.tr('Module'), maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(note.isEmpty ? source : '$source · $note', style: context.listCaptionStyle),
            trailing: Padding(padding: const EdgeInsetsDirectional.only(end: 8), child: actions.working == id || snapshot.connectionState != ConnectionState.done
              ? const Padding(padding: EdgeInsetsDirectional.only(end: 8), child: ActivityIndicator(size: 24))
              : Switch(value: item['enabled'] == true,
                onChanged: available && (valid || item['enabled'] == true) ? (value) => actions.toggle(context, item, value, revision, invalid: !valid) : null)),
            onPressed: () => BaseNavigator.push(context, _ModuleDetail(actions: actions, id: id)),
          );
        }))));
    }
    return Scaffold(title: context.tr('Modules'), canSort: modules.length > 1, isLoading: actions.working == 'import' || widget.store.saving || widget.store.loading,
      actions: [if (widget.store.error != null) IconButton(tooltip: context.tr('Reload'), onPressed: available ? widget.store.load : null, icon: const GlyphIcon(AppGlyphs.refresh)),
        PopupAnchor(targetBuilder: (open) => IconButton(tooltip: context.tr('Add'), onPressed: available ? open : null, icon: const GlyphIcon(AppGlyphs.addCircle)),
        popupBuilder: (_) => PopupMenu(items: [
          PopupMenuItem(glyph: AppGlyphs.compose, label: context.tr('New module'), onPressed: () => actions.edit(context, null, revision)),
          PopupMenuItem(glyph: AppGlyphs.cloudDownload, label: context.moduleTr('Import from URL'), onPressed: () => _import(true)),
          PopupMenuItem(glyph: AppGlyphs.importFile, label: context.tr('Import from file'), onPressed: () => _import(false)),
        ]))],
      body: NullStatusSwitcher(isEmpty: modules.isEmpty, nullStatus: NullStatus(illustration: NullStatusIllustration.scripts, label: context.tr('No module yet')),
        child: PrismReorderableListView(padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 16 + context.bottomInset),
          itemCount: modules.length, itemBuilder: (_, index) => row(index), proxyDecorator: (_, index, animation) => commonProxyDecorator(row(index), index, animation),
          onReorderItem: (old, next) { if (available) actions.action('sort', () { final items = List.of(modules); items.insert(next, items.removeAt(old)); return actions.write(items, revision); }); })));
  });
}

class _ModuleEditor extends StatefulWidget {
  const _ModuleEditor({required this.actions, required this.item, required this.revision, this.fallback});
  final ModuleActions actions;
  final Json? item;
  final String revision;
  final String? fallback;
  @override State<_ModuleEditor> createState() => _ModuleEditorState();
}

class _ModuleEditorState extends State<_ModuleEditor> {
  final undo = UndoHistoryController();
  final query = TextEditingController();
  late final String initial;
  late final TextEditingController text;
  late final Json initialAttachments;
  late final Json attachments;
  bool saving = false, loadingAttachment = false, searching = false, initialized = false;
  bool get busy => saving || loadingAttachment;
  bool get dirty => text.text != initial || !mapEquals(initialAttachments, attachments);
  @override void didChangeDependencies() {
    super.didChangeDependencies(); if (initialized) return; initialized = true;
    initial = widget.item?['content'] as String? ?? '#!name=${context.tr('Module')}\n\n[Rule]\n';
    text = TextEditingController(text: initial);
    attachments = json(widget.item?['attachments']);
    initialAttachments = Map<String, dynamic>.of(attachments);
  }
  @override void dispose() { text.dispose(); undo.dispose(); query.dispose(); super.dispose(); }
  void _nextMatch() {
    if (query.text.isEmpty) return;
    var offset = text.text.indexOf(query.text, text.selection.isValid ? text.selection.end : 0);
    if (offset < 0) offset = text.text.indexOf(query.text);
    if (offset >= 0) text.selection = TextSelection(baseOffset: offset, extentOffset: offset + query.text.length);
  }
  Future<void> _save() async {
    if (busy) return;
    setState(() => saving = true);
    var saved = false;
    await widget.actions.action('editor', () async {
      saved = await widget.actions.save(context,
        {...?widget.item, 'content': text.text, 'attachments': Map<String, dynamic>.of(attachments)}, widget.revision, fallback: widget.fallback);
    });
    if (!mounted) return;
    if (saved) { Navigator.pop(context); } else { setState(() => saving = false); }
  }
  Future<void> _attachment({String? remove}) async {
    if (busy || widget.actions.working != null) return;
    setState(() => loadingAttachment = true);
    try {
      widget.actions.check(widget.revision);
      if (remove != null) {
        attachments.remove(remove);
        return;
      }
      final data = await widget.actions.store.box.call('profiles.moduleFile', {'attachment': true});
      if (!mounted || data == null) return;
      widget.actions.check(widget.revision);
      final file = json(data), name = file['name'] as String;
      if (name.isEmpty || name == '.' || name == '..') throw const FormatException('Invalid attachment name');
      if (attachments.containsKey(name) && !await confirm(context, 'Replace attachment?', message: name, action: 'Replace')) return;
      if (!mounted) return;
      widget.actions.check(widget.revision);
      attachments[name] = file['base64'] as String;
    } catch (failure) {
      if (mounted && widget.actions.local) widget.actions.store.box.report(failure);
    } finally {
      if (mounted) setState(() => loadingAttachment = false);
    }
  }
  @override Widget build(BuildContext context) => ListenableBuilder(listenable: Listenable.merge([text, undo]), builder: (context, _) => BoxEditGuard(dirty: dirty, busy: busy,
    child: Scaffold(title: widget.item?['name'] as String? ?? widget.fallback ?? context.tr('New module'), isLoading: busy,
      confirmationAction: IconButtonData(glyph: AppGlyphs.check, tooltip: context.tr('Save'),
        onPressed: busy || (widget.item?['id'] != null && !dirty) ? null : _save),
      iconActions: [IconButtonData(glyph: AppGlyphs.search, tooltip: context.tr('Search'), onPressed: () => setState(() => searching = !searching))],
      menuItems: [PopupMenuItem(glyph: AppGlyphs.undo, label: context.tr('Undo'), onPressed: !busy && undo.value.canUndo ? undo.undo : null),
        PopupMenuItem(glyph: AppGlyphs.redo, label: context.tr('Redo'), onPressed: !busy && undo.value.canRedo ? undo.redo : null)],
      body: Surface(child: Padding(padding: EdgeInsets.only(top: context.appBarInset, bottom: context.bottomInset), child: LayoutBuilder(builder: (context, constraints) => Column(children: [
        if (searching) SizedBox(height: min(72.0, constraints.maxHeight * .2), child: Padding(padding: const EdgeInsets.all(12),
          child: TextField(controller: query, autofocus: true, onSubmitted: (_) => _nextMatch(),
            decoration: InputDecoration(hintText: context.tr('Search'), suffixIcon: IconButton(icon: const GlyphIcon(AppGlyphs.arrowDown), onPressed: _nextMatch))))),
        Expanded(child: CodeEditor(controller: text, undoController: undo, readOnly: busy)),
        if ((widget.item?['url'] as String? ?? '').isEmpty) SizedBox(height: min(attachments.isEmpty ? 128.0 : 180.0, constraints.maxHeight * .3), child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), children: [generateSection(title: context.tr('Attachments'), items: [
            for (final name in attachments.keys) ContextMenuRegion(menuItems: busy ? null : [PopupMenuItem(danger: true,
              glyph: AppGlyphs.delete, label: context.tr('Delete'), onPressed: () => _attachment(remove: name))], child: ListItem(title: Text(name))),
            ListItem(key: const ValueKey('module-draft-add-attachment'), title: Text(context.tr('Add local file')),
              trailing: loadingAttachment ? const ActivityIndicator(size: 24) : null, onTap: busy ? null : _attachment),
          ])])),
      ])))))));
}

class _ModuleDetail extends StatefulWidget {
  const _ModuleDetail({required this.actions, required this.id});
  final ModuleActions actions;
  final String id;
  @override State<_ModuleDetail> createState() => _ModuleDetailState();
}

class _ModuleDetailState extends State<_ModuleDetail> {
  ModuleActions get actions => widget.actions;
  String? loaded;
  Future<Json>? details;

  Widget _argument(Json item, String revision, String key, String value, String defaultValue) {
    void save(String? next) {
      if (!mounted || next == null || value == next) return;
      actions.action(widget.id, () async {
        await actions.save(context, {...item, 'arguments': {...json(item['arguments']), key: next}}, revision);
      });
    }
    if (_switchArgument(defaultValue, value)) {
      return ListItem.toggle(title: Text(key), value: value == 'true', onChanged: (next) => save(next.toString()));
    }
    return ListItem.input(
      title: Text(key), dialogTitle: key, value: value, resetValue: defaultValue, keyboardType: TextInputType.url,
      trailing: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 160),
        child: Text(value, style: context.listCaptionStyle, maxLines: 1, overflow: TextOverflow.ellipsis)),
      validator: (next) => next != null && next.contains(RegExp(r'[\r\n]')) ? context.tr('Invalid value') : null,
      onChanged: save,
    );
  }

  Future<void> _attachment(Json item, String revision, {String? remove}) async {
    await actions.action(widget.id, () async {
      final attachments = json(item['attachments']);
      if (remove != null) {
        if (!await confirm(context, 'Tip', message: '${context.tr('Delete')} $remove?')) return;
        attachments.remove(remove);
      } else {
        final data = await actions.store.box.call('profiles.moduleFile', {'attachment': true});
        if (data == null || !mounted) return;
        final file = json(data), name = file['name'] as String;
        if (name.isEmpty || name == '.' || name == '..') throw const FormatException('Invalid attachment name');
        if (attachments.containsKey(name) && !await confirm(context, 'Replace attachment?', message: name, action: 'Replace')) return;
        attachments[name] = file['base64'];
      }
      if (mounted) await actions.save(context, {...item, 'attachments': attachments}, revision);
    });
  }

  @override Widget build(BuildContext context) => ListenableBuilder(listenable: Listenable.merge([actions, actions.store, actions.store.box.stateChanges]), builder: (context, _) {
    final item = actions.find(widget.id), revision = actions.store.revision;
    if (!actions.local || item == null) return Scaffold(title: context.tr('Module'), body: NullStatus(label: context.tr('No module yet'), illustration: NullStatusIllustration.scripts));
    if (loaded != revision) { loaded = revision; details = actions.details(widget.id, revision); }
    return FutureBuilder<Json>(future: details, builder: (context, snapshot) {
      if (snapshot.hasError && snapshot.connectionState == ConnectionState.done) return Scaffold(title: context.tr('Module'), body: ErrorState(snapshot.error!, retry: () async {
        await actions.store.load();
        if (mounted && actions.local && loaded == revision && actions.store.revision == revision) setState(() => loaded = null);
      }));
      final refreshing = snapshot.connectionState != ConnectionState.done, info = snapshot.data;
      final validationError = info?['error'] as String? ?? '';
      final valid = info != null && _valid(info);
      final description = info?['description'] as String? ?? '';
      final lines = json(info?['lines']);
      bool hasLines(String section) => lines[section] is List && (lines[section] as List).isNotEmpty;
      final defaults = json(info?['defaults']), arguments = json(info?['arguments']);
      final statuses = [
        if (hasLines('script') && actions.store.value([...ScriptsConfigPage.path, 'enabled']) != true) context.tr('Scripts are off in this profile.'),
        if (hasLines('mitm') && actions.store.value([...MitmConfigPage.path, 'enabled']) != true) context.tr('HTTPS decryption is off in this profile.'),
        if (const ['url rewrite','header rewrite','body rewrite','map local','map remote'].any(hasLines) && actions.store.value([...HttpRewriteConfigPage.path, 'enabled']) != true) context.tr('HTTP rewriting is off in this profile.'),
      ];
      final url = item['url'] as String? ?? '';
      final remote = url.isNotEmpty, busy = refreshing || actions.working != null || actions.store.saving || actions.store.loading;
      return Scaffold(title: item['name'] as String? ?? context.tr('Module'), body: NullStatusSwitcher(isLoading: info == null, child: IgnorePointer(ignoring: refreshing, child: SectionsView(
        children: [
          generateSection(items: [ListItem.toggle(title: Text(context.moduleTr('Enabled')), value: item['enabled'] == true,
            onChanged: busy || (!valid && item['enabled'] != true) ? null : (enabled) => actions.toggle(context, item, enabled, revision, invalid: !valid)),
            if (description.isNotEmpty) ListItem(title: SelectableText(description), minVerticalPadding: 12),
            if (info != null && !valid) ListItem(title: SelectableText(validationError.isEmpty ? context.tr(_unsupported) : validationError,
              style: TextStyle(color: context.colorScheme.error))),
            for (final status in statuses) ListItem(title: Text(status)),
          ]),
          if (defaults.isNotEmpty) IgnorePointer(ignoring: busy, child: generateSection(title: context.tr('Arguments'), items: [
            for (final entry in defaults.entries)
              _argument(item, revision, entry.key, (arguments[entry.key] ?? entry.value) as String, entry.value as String),
          ])),
          generateSection(items: [
            ListItem(title: Text(context.moduleTr('Source')), subtitle: Text(remote ? url : context.tr('Local')),
              trailing: remote ? IconButton(tooltip: context.tr('Copy URL'), icon: const GlyphIcon(AppGlyphs.copy), onPressed: () => actions.copyUrl(context, item, revision)) : null),
            ListItem(title: Text(context.tr('Last updated')), trailing: item['updated_at'] == null ? Text('', style: context.listCaptionStyle)
              : ProfileUpdateTime(milliseconds: item['updated_at'] as int, style: context.listCaptionStyle, compact: false)),
            ListItem(title: Text(context.tr(remote ? 'Update' : 'Edit')), trailing: remote && actions.working == widget.id ? const ActivityIndicator(size: 24) : null,
              onTap: busy ? null : () => remote ? actions.update(context, item, revision) : actions.edit(context, item, revision)),
            if (remote) ListItem(title: Text(context.tr('Edit module content')), onTap: busy ? null : () => actions.edit(context, item, revision)),
          ]),
          if (!remote) generateSection(title: context.tr('Attachments'), items: [
            for (final name in json(item['attachments']).keys) ContextMenuRegion(menuItems: busy ? null : [PopupMenuItem(danger: true, glyph: AppGlyphs.delete,
              label: context.tr('Delete'), onPressed: () => _attachment(item, revision, remove: name))], child: ListItem(title: Text(name))),
            ListItem(title: Text(context.tr('Add local file')), onTap: busy ? null : () => _attachment(item, revision)),
          ]),
          if (valid) generateSection(title: context.tr('Configuration entries'), items: [
            if (hasLines('panel') && item['enabled'] == true && actions.store.box.selectedProfileId == actions.store.profile['id'])
              ListItem.open(title: Text(context.tr('Information panels')), widget: ModulePanelsPage(moduleId: widget.id, profileId: actions.store.box.selectedProfileId)),
            for (final entry in _sections.entries) if (lines[entry.key] case final List section when section.isNotEmpty)
              ListItem.open(title: Text(context.moduleTr(entry.value)), subtitle: Text(moduleCount(context, section.length)),
                widget: _ModuleLines(actions: actions, id: widget.id, revision: revision, title: entry.value, lines: section.cast<Json>())),
          ]),
        ]))));
    });
  });
}

class _ModuleLines extends StatefulWidget {
  const _ModuleLines({required this.actions, required this.id, required this.revision, required this.title, required this.lines});
  final ModuleActions actions;
  final String id, revision, title;
  final List<Json> lines;
  @override State<_ModuleLines> createState() => _ModuleLinesState();
}

class _ModuleLinesState extends State<_ModuleLines> with WidgetsBindingObserver {
  final invalidation = ValueNotifier(0);
  final requests = <String>{};
  final canceled = <String>{};
  static int sequence = 0;
  bool visible = false;
  Object? identity;
  ProfileConfigStore get store => widget.actions.store;
  bool get current => widget.actions.local && store.revision == widget.revision;
  @override void initState() { super.initState(); store.addListener(_changed); store.box.stateChanges.addListener(_changed); WidgetsBinding.instance.addObserver(this); identity = _identity(); }
  Object _identity() => (store.revision, store.box.sessionRevision, store.box.profilesRevision, store.box.selectedProfileId, store.box.dashboard['status'],
    store.box.dashboard['processingGeneration'], store.box.dashboard['processingApplying'], store.box.serviceSettingsChanging, store.saving, store.loading);
  void _invalidate() {
    invalidation.value++;
    for (final request in requests.toList()) {
      canceled.add(request);
      unawaited(store.cancelScript(request).catchError((Object _) {}));
    }
  }
  void _changed() {
    final next = _identity(); if (identity != next) { identity = next; _invalidate(); }
    if (mounted) setState(() {});
  }
  void _visibility() {
    final state = WidgetsBinding.instance.lifecycleState;
    final active = PageActivityScope.isActiveOf(context) && TickerMode.of(context) && (state == null || state == AppLifecycleState.resumed);
    if (active != visible) { visible = active; _invalidate(); }
  }
  @override void didChangeDependencies() { super.didChangeDependencies(); _visibility(); }
  @override void didChangeAppLifecycleState(AppLifecycleState state) { _visibility(); if (mounted) setState(() {}); }
  @override void dispose() { store.removeListener(_changed); store.box.stateChanges.removeListener(_changed); WidgetsBinding.instance.removeObserver(this); visible = false; _invalidate(); invalidation.dispose(); super.dispose(); }

  Future<void> _run(Json line, String kind, int index, int epoch) async {
    bool valid() => mounted && visible && current && invalidation.value == epoch;
    if (line['disabled'] == true || !valid() || !store.canRunScript(kind, index, moduleRevision: widget.revision)) return;
    final request = 'module-${DateTime.now().microsecondsSinceEpoch}-${++sequence}'; requests.add(request);
    Json? output;
    var wasCanceled = false;
    try { output = await store.runScript(kind, index, requestId: request, moduleRevision: widget.revision); }
    catch (failure) { output = {'error': BoxController.describe(failure)}; }
    finally {
      requests.remove(request);
      wasCanceled = canceled.remove(request);
    }
    if (wasCanceled || !mounted || !valid() || output == null) return;
    await showBoxDialog<void>(context: context, builder: (_) => ScriptOutputDialog(name: line['text'] as String, output: output!, invalidation: invalidation, isValid: valid));
  }

  Future<void> _cancel(String kind, int index, String requestId) async {
    if (!mounted || !visible || !current || !requests.contains(requestId) ||
        store.scriptRequestId(kind, index) != requestId || store.isScriptCanceling(kind, index)) return;
    canceled.add(requestId);
    try { await store.cancelScript(requestId); }
    catch (failure) {
      canceled.remove(requestId);
      if (mounted && widget.actions.local) store.box.report(failure);
    }
  }

  @override Widget build(BuildContext context) => Scaffold(title: context.moduleTr(widget.title), body: !current ? EmptyState('Configuration changed; reload it before saving') : PrismListView(
    padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 16 + context.bottomInset), itemCount: widget.lines.length, itemBuilder: (_, position) {
      final line = widget.lines[position], kind = line['kind'] as String? ?? '', index = line['index'] as int? ?? -1, epoch = invalidation.value;
      final requestId = store.scriptRequestId(kind, index), canRun = line['disabled'] != true && visible &&
        widget.actions.find(widget.id)?['enabled'] == true && store.canRunScript(kind, index, moduleRevision: widget.revision);
      final cancel = requestId != null && requests.contains(requestId) && visible && !store.isScriptCanceling(kind, index)
        ? () => _cancel(kind, index, requestId) : null;
      final menuItems = [
        if (canRun) PopupMenuItem(glyph: AppGlyphs.playPause(0), label: context.tr('Run now'), onPressed: () => _run(line, kind, index, epoch)),
        if (cancel != null) PopupMenuItem(glyph: AppGlyphs.close, label: context.tr('Cancel script'), onPressed: cancel),
      ];
      return ItemPositionProvider(position: ItemPosition.get(position, widget.lines.length), child: ContextMenuRegion(
        menuItems: menuItems.isEmpty ? null : menuItems, child: DecorationListItem(title: Text(line['text'] as String),
        subtitle: line['disabled'] == true ? Text(context.tr('This task is disabled.'), style: context.listCaptionStyle) : null,
        trailing: requestId != null && requests.contains(requestId) ? Row(mainAxisSize: MainAxisSize.min, children: [
          const ActivityIndicator(size: 18),
          IconButton(tooltip: context.tr('Cancel script'), icon: const GlyphIcon(AppGlyphs.close), onPressed: cancel),
        ]) : null)));
    }));
}
