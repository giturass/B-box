import 'dart:convert';

import '../widgets.dart';
import '../components/code_editor.dart';
import 'configuration.dart';
import 'request_settings.dart' show CaptureAppsPage;

bool processingResourceReferenced(Object? section, String name) {
  if (section is List) return section.any((value) => processingResourceReferenced(value, name));
  if (section is! Map) return false;
  return section['resource'] == name || section.entries.any((entry) => entry.key != 'resources' && processingResourceReferenced(entry.value, name));
}

Widget? _inputPreview(Object? value) {
  final text = value?.toString() ?? '';
  return text.isEmpty ? null : Text(text, maxLines: 2, overflow: TextOverflow.ellipsis);
}

class ProcessingScope extends StatelessWidget {
  const ProcessingScope({super.key, required this.store, required this.path, this.bodyLimits = const []});
  final ProfileConfigStore store;
  final List<String> path, bodyLimits;
  String _limitLabel(String field) => switch (field) {
    'max_request_body_bytes' => 'Request body limit (bytes)',
    'max_response_body_bytes' => 'Response body limit (bytes)',
    _ => 'Body limit (bytes)',
  };
  @override Widget build(BuildContext context) {
    final revision = store.revision, blocked = store.saving || store.loading || store.updatingRuleSets;
    final packages = (store.value([...path, 'packages']) as List? ?? []).cast<String>();
    final ports = (store.value([...path, 'ports']) as List? ?? []).join(', ');
    return generateSection(title: context.tr('Scope and limits'), items: [
      ListItem.input(title: Text(context.tr('Ports')), dialogTitle: context.tr('Ports'),
        subtitle: _inputPreview(ports), value: ports,
        validator: (value) => (value ?? '').split(RegExp(r'[\s,;]+')).where((item) => item.isNotEmpty).any((item) {
          final port = int.tryParse(item); return port == null || port < 1 || port > 65535;
        }) ? context.tr('Ports must be between 1 and 65535') : null,
        onChanged: (value) { if (!blocked && value != null) store.set([...path, 'ports'],
          value.split(RegExp(r'[\s,;]+')).where((item) => item.isNotEmpty).map(int.parse).toSet().toList(), expectedRevision: revision); }),
      ListItem(title: Text(context.tr('Applications')), subtitle: Text(packages.isEmpty ? context.tr('All applications') : packages.join(', ')),
        onTap: blocked ? null : () async {
          final selected = await openPage<List<String>>(context, CaptureAppsPage(selected: packages));
          if (context.mounted && selected != null) await store.set([...path, 'packages'], selected, expectedRevision: revision);
        }),
      for (final field in bodyLimits) ListItem.input(title: Text(context.tr(_limitLabel(field))), dialogTitle: context.tr(_limitLabel(field)),
        subtitle: _inputPreview(store.value([...path, field]) ?? 0), value: '${store.value([...path, field]) ?? 0}', keyboardType: TextInputType.number,
        validator: (value) => int.tryParse(value ?? '') != null && int.parse(value!) >= -1 ? null : context.tr('Invalid value'),
        onChanged: (value) { if (!blocked && value != null) store.set([...path, field], int.parse(value), expectedRevision: revision); }),
    ]);
  }
}

/// Edits the native fields while retaining fields the form does not understand.
class ProcessingRuleEditor extends StatefulWidget {
  const ProcessingRuleEditor({super.key, required this.title, required this.kind, required this.initial, required this.onSave, this.resources = const []});
  final String title, kind;
  final List<String> resources;
  final dynamic initial;
  final Future<bool> Function(dynamic) onSave;
  @override State<ProcessingRuleEditor> createState() => _ProcessingRuleEditorState();
}
class _ProcessingRuleEditorState extends State<ProcessingRuleEditor> {
  late final initialObject = widget.initial is Map ? widget.initial : <String, dynamic>{};
  late Json value = json(jsonDecode(jsonEncode(initialObject)));
  late final original = jsonEncode(initialObject);
  late final initialJSON = configEncoder.convert(initialObject);
  late final initialLine = widget.initial is String ? widget.initial as String : '';
  late final raw = TextEditingController(text: initialJSON);
  late final line = TextEditingController(text: initialLine);
  late bool lineMode = widget.initial is String;
  bool rawMode = false;
  bool busy = false;
  String? error;
  bool get script => widget.kind.startsWith('scripts/');
  String get type => widget.kind.split('/').last;
  dynamic get candidate => lineMode ? line.text : rawMode ? jsonDecode(raw.text) : value;
  bool get dirty => lineMode != (widget.initial is String) || line.text != initialLine ||
    raw.text != initialJSON || jsonEncode(value) != original;
  @override void dispose() { raw.dispose(); line.dispose(); super.dispose(); }
  void put(String key, dynamic next) => setState(() { if (next == null) { value.remove(key); } else { value[key] = next; } });
  Widget text(String key, String label, {bool number = false}) => ListItem.input(
    key: ValueKey('processing-field-$key'), title: Text(context.tr(label)), dialogTitle: context.tr(label), value: value[key]?.toString() ?? '',
    subtitle: _inputPreview(value[key]),
    keyboardType: number ? TextInputType.number : TextInputType.text,
    validator: number ? (input) => input == null || input.isEmpty || int.tryParse(input) != null ? null : context.tr('Invalid value') : null,
    onChanged: (input) {
      if (input == null) return;
      if (key == 'data' && input.isNotEmpty) put('resource', null);
      put(key, input.isEmpty ? null : number ? int.parse(input) : input);
    });
  Widget toggle(String key, String label) => ListItem.toggle(title: Text(context.tr(label)), value: value[key] == true, onChanged: (next) => put(key, next));
  Widget choice(String key, String label, List<String> options, {String? fallback}) {
    final current = value[key] as String? ?? fallback ?? options.first;
    return ListItem<String>.options(title: Text(context.tr(label)), value: current, options: {...options, current}.toList(),
      textBuilder: context.tr, onChanged: (next) { if (key == 'data_type') put('resource', null); put(key, next); });
  }
  Widget object(String key, String label) => ListItem(title: Text(context.tr(label)),
    subtitle: value[key] == null ? null : Text(jsonEncode(value[key]), maxLines: 2, overflow: TextOverflow.ellipsis),
    onTap: () => openForm(context, ConfigValueEditor(title: label, initial: value[key] ?? (key == 'headers' ? [] : {}),
      onSave: (next) async { put(key, next); return true; })));
  Future<void> save() async {
    if (busy) return;
    setState(() { busy = true; error = null; });
    try { if (await widget.onSave(candidate) && mounted) context.safeNestedPop(); }
    catch (failure) { if (mounted) setState(() => error = BoxController.describe(failure)); }
    finally { if (mounted) setState(() => busy = false); }
  }
  @override Widget build(BuildContext context) => BoxEditGuard(dirty: dirty, busy: busy, child: BoxPage(title: widget.title,
    loading: busy, confirmationAction: IconButtonData(glyph: AppGlyphs.check, tooltip: context.tr('Save'), onPressed: busy ? null : save),
    children: [
      if (error != null) SelectableText(error!, style: TextStyle(color: context.colorScheme.error)),
      if (!script && type != 'map_remote') ListItem.toggle(title: Text(context.tr('Rule line')), value: lineMode, onChanged: busy ? null : (next) {
        setState(() { lineMode = next; error = null; });
      }),
      if (!lineMode) ListItem.toggle(title: Text(context.tr('Edit JSON')), value: rawMode, onChanged: busy ? null : (next) {
        try {
          if (next) { raw.text = configEncoder.convert(value); }
          else { final decoded = jsonDecode(raw.text); if (decoded is! Map) throw const FormatException('JSON object required'); value = json(decoded); }
          setState(() { rawMode = next; error = null; });
        } catch (failure) { setState(() => error = BoxController.describe(failure)); }
      }),
      if (lineMode || rawMode) TextField(controller: lineMode ? line : raw, readOnly: busy, minLines: 12, maxLines: 24, autocorrect: false,
        enableSuggestions: false, onChanged: (_) => setState(() {}), style: const TextStyle(fontFamily: 'JetBrainsMono'))
      else AbsorbPointer(absorbing: busy, child: Column(children: [
        generateSection(items: [
          text('name', 'Name'),
          ListItem.toggle(title: Text(context.tr('Enabled')), value: value['disabled'] != true, onChanged: (next) => put('disabled', !next)),
          if (!script || type == 'http' || type == 'stream') ...[
            text('pattern', 'URL regex'),
            if (type != 'stream') ListItem(title: Text(context.tr('Match conditions')), subtitle: value['match'] == null ? null : Text(jsonEncode(value['match']), maxLines: 2),
              onTap: () => openForm(context, HTTPMatchEditor(initial: json(value['match']), onSave: (next) async { put('match', next.isEmpty ? null : next); return true; }))),
          ],
          if (type == 'http' || type == 'header_rewrite' || type == 'body_rewrite') choice('phase', 'Phase', const ['request', 'response']),
          if (type == 'url_rewrite') choice('action', 'Action', const ['header', '302', '307', 'reject', 'reject-200', 'reject-tinygif', 'reject-dict']),
          if (type == 'header_rewrite') ...[choice('operation', 'Operation', const ['add', 'delete', 'replace', 'replace_regex']), text('header', 'Header'), text('value', 'Value')],
          if (type == 'body_rewrite' || type == 'header_rewrite') text('regex', 'Regular expression'),
          if (const ['url_rewrite', 'header_rewrite', 'body_rewrite', 'map_remote'].contains(type)) text('replacement', 'Replacement'),
          if (type == 'body_rewrite') text('jq', 'jq filter'),
          if (type == 'map_remote') toggle('preserve_host', 'Preserve Host header'),
          if (type == 'map_local') ...[
            text('status', 'Status', number: true), choice('data_type', 'Data type', const ['text', 'base64', 'tiny-gif', 'file']),
            text('data', 'Body or file path'),
            ListItem<String>.options(key: const ValueKey('processing-resource'), title: Text(context.tr('Resource')),
              value: value['resource'] as String? ?? '', options: {'', ...widget.resources, if (value['resource'] is String) value['resource'] as String}.toList(),
              textBuilder: (name) => name.isEmpty ? context.tr('None') : name, onChanged: (name) {
                put('resource', name.isEmpty ? null : name);
                if (name.isNotEmpty) { put('data', null); put('data_type', null); }
              }),
            text('update_interval', 'Update interval (seconds)', number: true),
            ListItem(key: const ValueKey('processing-headers'), title: Text(context.tr('Headers')), subtitle: Text('${rows(value['headers']).length}'),
              onTap: () => openForm(context, ProcessingHeadersEditor(initial: rows(value['headers']),
                onSave: (headers) async { put('headers', headers.isEmpty ? null : headers); return true; }))),
          ],
          if (script) ...[
            ListItem(title: Text(context.tr('Script source')), onTap: () => openForm(context, ScriptSourceEditor(source: value['source'] as String? ?? '',
              onSave: (source) async { put('source', source.isEmpty ? null : source); return true; }))),
            text('script_path', 'Script path or URL'), text('resource', 'Resource'), text('argument', 'Argument'),
            text('timeout_ms', 'Timeout (ms)', number: true), text('script_update_interval', 'Update interval (seconds)', number: true),
            text('storage_namespace', 'Storage namespace'), toggle('debug', 'Debug'), object('http_client', 'HTTP client options'),
            if (type == 'http') ...[toggle('requires_body', 'Read body'), toggle('binary_body', 'Binary body'), toggle('full_headers', 'Full headers'),
              text('max_body_bytes', 'Body limit (bytes)', number: true), choice('grpc_mode', 'gRPC mode', const ['', 'unary'])],
            if (type == 'cron') ...[text('cron', 'Cron expression'), text('timezone', 'Time zone')],
            if (type == 'event') choice('event', 'Event trigger', const ['network-changed', 'engine-started', 'profile-reloaded']),
            if (type == 'stream') ...[toggle('binary_body', 'Binary body'), choice('type', 'Type', const ['websocket', 'tcp']), choice('direction', 'Direction', const ['', 'client', 'server']),
              text('max_body_bytes', 'Body limit (bytes)', number: true)],
          ],
        ]),
      ])),
    ]));
}

class ProcessingHeadersEditor extends StatefulWidget {
  const ProcessingHeadersEditor({super.key, required this.initial, required this.onSave});
  final List<Json> initial;
  final Future<bool> Function(List<Json>) onSave;
  @override State<ProcessingHeadersEditor> createState() => _ProcessingHeadersEditorState();
}
class _ProcessingHeadersEditorState extends State<ProcessingHeadersEditor> {
  late final List<Json> headers = [for (final header in widget.initial) Map<String, dynamic>.of(header)];
  bool busy = false;
  String? error;
  @override Widget build(BuildContext context) => BoxEditGuard(
    dirty: jsonEncode(headers) != jsonEncode(widget.initial), busy: busy,
    child: BoxPage(title: 'Headers', confirmationAction: IconButtonData(glyph: AppGlyphs.check, tooltip: context.tr('Save'), onPressed: busy ? null : () async {
      setState(() { busy = true; error = null; });
      try {
        if (headers.any((header) => (header['name'] as String? ?? '').trim().isEmpty)) throw const FormatException('Header name is required');
        if (await widget.onSave(headers) && mounted) context.safeNestedPop();
      } catch (failure) { if (mounted) setState(() => error = BoxController.describe(failure)); }
      finally { if (mounted) setState(() => busy = false); }
    }), children: [
      if (error != null) SelectableText(error!, style: TextStyle(color: context.colorScheme.error)),
      AbsorbPointer(absorbing: busy, child: Column(children: [
        for (final (index, header) in headers.indexed) generateSection(items: [
          for (final field in const ['name', 'value']) ListItem.input(key: ValueKey('header-$index-$field'),
            title: Text(context.tr(field == 'name' ? 'Name' : 'Value')), dialogTitle: context.tr(field == 'name' ? 'Name' : 'Value'),
            value: header[field] as String? ?? '', subtitle: _inputPreview(header[field]),
            onChanged: (next) { if (next != null) setState(() => header[field] = next); }),
          ListItem(key: ValueKey('header-$index-delete'), title: Text(context.tr('Delete')),
            onTap: () => setState(() => headers.removeAt(index))),
        ]),
        ListItem(key: const ValueKey('header-add'), title: Text(context.tr('Add header')),
          onTap: () => setState(() => headers.add({'name': '', 'value': ''}))),
      ])),
    ]));
}

class ScriptSourceEditor extends StatefulWidget {
  const ScriptSourceEditor({super.key, required this.source, required this.onSave});
  final String source;
  final Future<bool> Function(String) onSave;
  @override State<ScriptSourceEditor> createState() => _ScriptSourceEditorState();
}
class _ScriptSourceEditorState extends State<ScriptSourceEditor> {
  late final source = TextEditingController(text: widget.source);
  final undo = UndoHistoryController();
  bool busy = false;
  @override void dispose() { source.dispose(); undo.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) => ListenableBuilder(listenable: source, builder: (context, _) => BoxEditGuard(
    dirty: source.text != widget.source, busy: busy, child: Scaffold(title: context.tr('Script source'),
      confirmationAction: IconButtonData(glyph: AppGlyphs.check, tooltip: context.tr('Save'), onPressed: busy ? null : () async {
        setState(() => busy = true);
        try { if (await widget.onSave(source.text) && mounted) context.safeNestedPop(); }
        catch (failure) { if (mounted) context.box.report(failure); }
        finally { if (mounted) setState(() => busy = false); }
      }), body: Padding(padding: EdgeInsets.only(top: context.appBarInset, bottom: context.bottomInset),
        child: CodeEditor(controller: source, undoController: undo, readOnly: busy)))));
}

class HTTPMatchEditor extends StatefulWidget {
  const HTTPMatchEditor({super.key, required this.initial, required this.onSave});
  final Json initial;
  final Future<bool> Function(Json) onSave;
  @override State<HTTPMatchEditor> createState() => _HTTPMatchEditorState();
}
class _HTTPMatchEditorState extends State<HTTPMatchEditor> {
  late Json value = json(jsonDecode(jsonEncode(widget.initial)));
  String? error;
  bool busy = false;
  dynamic _matchValue(String input) => !value.containsKey('regex') && value['subject'] == 'response.status' ? int.tryParse(input) ?? input : input;
  String get mode => value.containsKey('all') ? 'all' : value.containsKey('any') ? 'any' : 'condition';
  @override Widget build(BuildContext context) => BoxEditGuard(dirty: jsonEncode(value) != jsonEncode(widget.initial), busy: busy,
    child: BoxPage(title: 'Match conditions', confirmationAction: IconButtonData(glyph: AppGlyphs.check, tooltip: context.tr('Save'), onPressed: busy ? null : () async {
      setState(() => busy = true);
      try { if (await widget.onSave(value) && mounted) context.safeNestedPop(); }
      catch (failure) { if (mounted) setState(() => error = BoxController.describe(failure)); }
      finally { if (mounted) setState(() => busy = false); }
    }), children: [
      if (error != null) SelectableText(error!),
      AbsorbPointer(absorbing: busy, child: generateSection(items: [
        ListItem<String>.options(title: Text(context.tr('Match type')), options: const ['condition', 'all', 'any'], value: mode,
          textBuilder: context.tr, onChanged: (next) => setState(() => value = next == 'condition' ? {} : {next: <dynamic>[]})),
        if (mode != 'condition') ...[
          for (final (index, condition) in rows(value[mode]).indexed) ContextMenuRegion(menuItems: [
            PopupMenuItem(glyph: AppGlyphs.delete, label: context.tr('Delete'), danger: true,
              onPressed: () => setState(() => (value[mode] as List).removeAt(index))),
          ], child: ListItem(title: Text(jsonEncode(condition), maxLines: 3), onTap: () => openForm(context, HTTPMatchEditor(initial: condition,
            onSave: (next) async { setState(() => (value[mode] as List)[index] = next); return true; })))),
          ListItem(title: Text(context.tr('Add condition')), onTap: () => openForm(context, HTTPMatchEditor(initial: const {},
            onSave: (next) async { setState(() => (value[mode] as List).add(next)); return true; }))),
        ] else ...[
          ListItem<String>.options(title: Text(context.tr('Subject')), options: const ['request.method', 'url', 'request.header', 'response.status', 'response.header'],
            value: value['subject'] as String? ?? 'url', textBuilder: context.tr,
            onChanged: (next) => setState(() {
              value['subject'] = next; if (!next.endsWith('.header')) value.remove('header');
              if (value.containsKey('equals')) value['equals'] = _matchValue(value['equals'].toString());
            })),
          if ((value['subject'] as String? ?? '').endsWith('.header')) ListItem.input(title: Text(context.tr('Header')), dialogTitle: context.tr('Header'), value: value['header'] as String? ?? '',
            subtitle: _inputPreview(value['header']),
            onChanged: (next) { if (next != null) setState(() => value['header'] = next); }),
          ListItem.toggle(title: Text(context.tr('Regular expression')), value: value.containsKey('regex'), onChanged: (regex) => setState(() {
            value.putIfAbsent('subject', () => 'url');
            final previous = value.remove(regex ? 'equals' : 'regex')?.toString() ?? '';
            value[regex ? 'regex' : 'equals'] = regex ? previous : _matchValue(previous);
          })),
          ListItem.input(title: Text(context.tr('Value')), dialogTitle: context.tr('Value'), value: (value['regex'] ?? value['equals'] ?? '').toString(),
            subtitle: _inputPreview(value['regex'] ?? value['equals']),
            onChanged: (next) { if (next != null) setState(() {
              value.putIfAbsent('subject', () => 'url');
              value[value.containsKey('regex') ? 'regex' : 'equals'] = _matchValue(next);
            }); }),
        ],
        ListItem(title: Text(context.tr('Clear')), onTap: () => setState(() => value = {})),
      ])),
    ]));
}
