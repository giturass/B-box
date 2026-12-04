import 'dart:convert';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../widgets.dart';
import '../common/byte_input.dart';
import '../common/curl_parser.dart';
import '../common/request_collection.dart';
import '../components/form.dart';
import 'request_composer.dart';

const _monospace = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.55);
const _localOnly = 'HTTP debugging is only available for the local service';
const _allFolders = '__all__';
const _ungroupedFolder = '__ungrouped__';

/// Reusable saved HTTP request templates, organized by optional folders and searchable.
class RequestCollectionPage extends StatefulWidget {
  const RequestCollectionPage({
    super.key,
    this.pickMode = false,
    this.onOpenRecord,
  });

  /// When true, tapping an item pops with that [SavedRequestTemplate] instead of opening the composer.
  final bool pickMode;

  /// Optional callback invoked when a request composed from this collection finishes with a capture record ID.
  final void Function(BuildContext context, String recordId)? onOpenRecord;

  @override State<RequestCollectionPage> createState() => _RequestCollectionPageState();
}

class _RequestCollectionPageState extends State<RequestCollectionPage> {
  List<SavedRequestTemplate>? _items;
  Object? _error;
  bool _loading = false;
  bool _busy = false;
  String _query = '';
  String _folderFilter = _allFolders;
  int? _session;
  bool? _remote;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final box = context.box;
    if (_session != box.sessionRevision || _remote != box.remote) {
      _session = box.sessionRevision;
      _remote = box.remote;
      _items = null;
      _error = null;
      if (!box.remote) _load();
    }
  }

  Future<void> _load() async {
    final box = context.box;
    if (box.remote) return;
    final session = box.sessionRevision;
    setState(() { _loading = true; _error = null; });
    try {
      final raw = json(await box.call('capture.collection.list'));
      if (!mounted || box.remote || session != box.sessionRevision) return;
      final list = rows(raw['items']).map(SavedRequestTemplate.fromJson).toList();
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || session != box.sessionRevision) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _saveTemplate(SavedRequestTemplate template) async {
    final box = context.box;
    if (_busy || box.remote) return;
    setState(() => _busy = true);
    try {
      await box.call('capture.collection.save', {'item': template.toJson()});
      if (!mounted) return;
      box.messages.add(context.tr('Saved to collection'));
      await _load();
    } catch (error) {
      if (mounted) box.report(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createOrEdit([SavedRequestTemplate? initial]) async {
    final result = await openForm<SavedRequestTemplate>(
      context,
      SavedRequestEditorPage(initial: initial),
    );
    if (result != null && mounted) await _saveTemplate(result);
  }

  Future<void> _importCurlTemplate() async {
    final parsed = await openForm<ParsedCurlRequest>(context, const CurlImportPage());
    if (parsed == null || !mounted) return;
    final draft = SavedRequestTemplate(
      id: '',
      name: SavedRequestTemplate.defaultName(parsed.method, parsed.url),
      method: parsed.method,
      url: parsed.url,
      headers: parsed.headers,
      bodyFormat: parsed.body.isEmpty ? savedRequestNoBody : byteInputFormats.first,
      body: parsed.body,
    );
    await _createOrEdit(draft);
  }

  Future<void> _duplicate(SavedRequestTemplate item) async {
    final copy = item.copyWith(
      id: '',
      name: '${item.name} (${context.tr('Copy')})',
    );
    await _saveTemplate(copy);
  }

  Future<void> _delete(SavedRequestTemplate item) async {
    final box = context.box;
    if (_busy || box.remote) return;
    if (!await confirm(context, 'Delete saved request?', message: item.name, action: 'Delete') || !mounted) return;
    setState(() => _busy = true);
    try {
      await box.call('capture.collection.delete', {'id': item.id});
      if (!mounted) return;
      box.messages.add(context.tr('Saved request deleted'));
      await _load();
    } catch (error) {
      if (mounted) box.report(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyCurl(SavedRequestTemplate item) async {
    final box = context.box;
    await Clipboard.setData(ClipboardData(text: item.toCurl()));
    if (mounted) box.messages.add(context.tr('Copied as cURL'));
  }

  Future<void> _exportJson({bool copyOnly = false}) async {
    final box = context.box;
    if (_busy || box.remote) return;
    setState(() => _busy = true);
    try {
      final raw = await box.call('capture.collection.export');
      final content = raw?.toString() ?? '';
      if (!mounted) return;
      if (copyOnly) {
        await Clipboard.setData(ClipboardData(text: content));
        if (mounted) box.messages.add(context.tr('Copied'));
      } else {
        await box.act('document.save', {'name': 'B-box-requests.json', 'content': content});
      }
    } catch (error) {
      if (mounted) box.report(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importJson() async {
    final box = context.box;
    if (_busy || box.remote) return;
    final content = await openForm<String>(context, const _CollectionJsonImportPage());
    if (content == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final result = json(await box.call('capture.collection.import', {'content': content}));
      if (!mounted) return;
      final imported = (result['imported'] as num?)?.toInt() ?? 0;
      box.messages.add(context.tr('Imported saved requests').replaceAll('{count}', '$imported'));
      await _load();
    } catch (error) {
      if (mounted) box.report(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openItem(SavedRequestTemplate item) async {
    if (widget.pickMode) {
      Navigator.pop(context, item);
      return;
    }
    final box = context.box;
    final session = box.sessionRevision;
    final id = await openPage<String>(
      context,
      RequestComposerPage(
        initialTemplateId: item.id,
        initialName: item.name,
        initialFolder: item.folder,
        initialMethod: item.method,
        initialUrl: item.url,
        initialHeaders: item.headersText,
        initialBodyFormat: item.bodyFormat,
        initialBody: item.body,
      ),
    );
    if (!mounted) return;
    await _load();
    if (id != null && id.isNotEmpty && mounted && !box.remote && session == box.sessionRevision) {
      widget.onOpenRecord?.call(context, id);
    }
  }

  Color _methodColor(ColorScheme colors, String method) => switch (method) {
    'GET' || 'HEAD' || 'OPTIONS' => colors.primary,
    'POST' || 'PUT' || 'PATCH' => colors.tertiary,
    'DELETE' => colors.error,
    _ => colors.onSurfaceVariant,
  };

  Widget _folderChip(BuildContext context, String value, String label, {required bool selected}) {
    final colors = context.colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: PressSurface(
        key: ValueKey('collection-folder-$value'),
        shape: AppShape.full,
        fill: selected ? colors.primary : context.raisedSurfaceLevel.colorOf(colors),
        onPressed: () => setState(() => _folderFilter = value),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(
            label,
            style: context.listCaptionStyle.copyWith(
              color: selected ? colors.onPrimary : colors.onSurface,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.connections);
    if (box.remote) {
      return const BoxPage(title: 'Saved requests', children: [EmptyState(_localOnly)]);
    }
    final all = _items ?? const <SavedRequestTemplate>[];
    final folders = extractCollectionFolders(all);
    final hasUngrouped = all.any((item) => item.folder.isEmpty);
    final activeFolder = (_folderFilter == _allFolders ||
            (_folderFilter == _ungroupedFolder && hasUngrouped && folders.isNotEmpty) ||
            folders.contains(_folderFilter))
        ? _folderFilter
        : _allFolders;
    final filtered = all.where((item) {
      if (activeFolder == _ungroupedFolder && item.folder.isNotEmpty) return false;
      if (activeFolder != _allFolders && activeFolder != _ungroupedFolder && item.folder != activeFolder) return false;
      return item.matchesQuery(_query);
    }).toList();
    final colors = context.colorScheme;
    final searching = _query.trim().isNotEmpty || activeFolder != _allFolders;

    return Scaffold(
      title: context.tr(widget.pickMode ? 'Load saved request' : 'Saved requests'),
      isLoading: _loading || _busy,
      searchState: AppBarSearchState(onSearch: (query) => setState(() => _query = query)),
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.add,
          tooltip: context.tr('New saved request'),
          onPressed: _busy ? null : () => _createOrEdit(),
        ),
      ],
      menuItems: [
        PopupMenuItem(
          glyph: AppGlyphs.paste,
          label: context.tr('Import cURL'),
          onPressed: _busy ? null : _importCurlTemplate,
        ),
        PopupMenuItem(
          glyph: AppGlyphs.importFile,
          label: context.tr('Import JSON'),
          onPressed: _busy ? null : _importJson,
        ),
        PopupMenuItem(
          glyph: AppGlyphs.export,
          label: context.tr('Export JSON'),
          onPressed: _busy || all.isEmpty ? null : () => _exportJson(),
        ),
        PopupMenuItem(
          glyph: AppGlyphs.copy,
          label: context.tr('Copy collection JSON'),
          onPressed: _busy || all.isEmpty ? null : () => _exportJson(copyOnly: true),
        ),
      ],
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 16 + context.bottomInset),
        children: [
          if (folders.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _folderChip(context, _allFolders, context.tr('All'), selected: activeFolder == _allFolders),
                  for (final folder in folders)
                    _folderChip(context, folder, folder, selected: activeFolder == folder),
                  if (hasUngrouped)
                    _folderChip(context, _ungroupedFolder, context.tr('Ungrouped'), selected: activeFolder == _ungroupedFolder),
                ],
              ),
            ),
          if (_error != null) ErrorState(_error!, retry: _load),
          if (_items == null && _error == null) const Padding(padding: EdgeInsets.symmetric(vertical: 48), child: Center(child: ActivityIndicator())),
          if (_items != null && filtered.isEmpty)
            EmptyState(
              searching ? 'No matching saved requests' : 'No saved requests yet',
              message: searching
                  ? 'Try a different keyword or folder filter'
                  : 'Save requests from the composer or from any captured HTTP request to reuse them anytime',
              glyph: AppGlyphs.star,
              action: searching
                  ? null
                  : FilledButton(
                      onPressed: _busy ? null : () => _createOrEdit(),
                      child: Text(context.tr('New saved request')),
                    ),
            ),
          if (filtered.isNotEmpty)
            generateSection(
              items: [
                for (final item in filtered)
                  ListItem(
                    key: ValueKey('saved-request-${item.id}'),
                    onTap: () => _openItem(item),
                    title: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: _methodColor(colors, item.method).withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            item.method,
                            style: AppTextStyle.caption1.of(context).toJetBrainsMono.copyWith(
                              color: _methodColor(colors, item.method),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    subtitle: Text(
                      item.folder.isEmpty ? item.url : '${item.folder} · ${item.url}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.caption1.of(context).toJetBrainsMono.copyWith(color: colors.onSurfaceVariant),
                    ),
                    trailing: widget.pickMode
                        ? null
                        : PopupAnchor(
                            targetBuilder: (open) => IconButton(
                              key: ValueKey('saved-request-menu-${item.id}'),
                              tooltip: context.tr('More'),
                              onPressed: _busy ? null : open,
                              icon: const GlyphIcon(AppGlyphs.more),
                            ),
                            popupBuilder: (_) => PopupMenu(
                              items: [
                                PopupMenuItem(
                                  glyph: AppGlyphs.compose,
                                  label: context.tr('Open in composer'),
                                  onPressed: () => _openItem(item),
                                ),
                                PopupMenuItem(
                                  glyph: AppGlyphs.edit,
                                  label: context.tr('Edit'),
                                  onPressed: () => _createOrEdit(item),
                                ),
                                PopupMenuItem(
                                  glyph: AppGlyphs.copy,
                                  label: context.tr('Copy as cURL'),
                                  onPressed: () => _copyCurl(item),
                                ),
                                PopupMenuItem(
                                  glyph: AppGlyphs.listAdd,
                                  label: context.tr('Duplicate'),
                                  onPressed: () => _duplicate(item),
                                ),
                                PopupMenuItem(
                                  glyph: AppGlyphs.delete,
                                  label: context.tr('Delete'),
                                  onPressed: () => _delete(item),
                                ),
                              ],
                            ),
                          ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Modal form to create or edit a [SavedRequestTemplate].
class SavedRequestEditorPage extends StatefulWidget {
  const SavedRequestEditorPage({super.key, this.initial});
  final SavedRequestTemplate? initial;
  @override State<SavedRequestEditorPage> createState() => _SavedRequestEditorPageState();
}

class _SavedRequestEditorPageState extends State<SavedRequestEditorPage> {
  late final _name = TextEditingController(text: widget.initial?.name ?? '');
  late final _folder = TextEditingController(text: widget.initial?.folder ?? '');
  late final _method = TextEditingController(text: widget.initial?.method ?? 'GET');
  late final _url = TextEditingController(text: widget.initial?.url ?? '');
  late final _headers = TextEditingController(text: widget.initial?.headersText ?? '');
  late final _body = TextEditingController(text: widget.initial?.body ?? '');
  late String _bodyFormat = widget.initial?.bodyFormat ?? savedRequestNoBody;
  String? _error;

  @override
  void dispose() {
    for (final controller in [_name, _folder, _method, _url, _headers, _body]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _setBodyFormat(String format) {
    if (format == _bodyFormat) return;
    String? converted;
    if (_bodyFormat != savedRequestNoBody && format != savedRequestNoBody && _body.text.isNotEmpty) {
      try {
        converted = formatByteInput(format, parseByteInput(_bodyFormat, _body.text));
      } on FormatException catch (failure) {
        setState(() => _error = context.tr(failure.message));
        return;
      }
      if (converted == null) {
        setState(() => _error = context.tr('This body is not UTF-8 text'));
        return;
      }
    }
    setState(() {
      _bodyFormat = format;
      if (converted != null) _body.text = converted;
      _error = null;
    });
  }

  void _save() {
    try {
      final method = _method.text.trim().toUpperCase();
      if (method.isEmpty || !RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]{1,32}$").hasMatch(method)) {
        throw const FormatException('Enter an HTTP method');
      }
      final url = _url.text.trim();
      final uri = Uri.tryParse(url);
      if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
        throw const FormatException('Enter an http:// or https:// URL');
      }
      final headers = parseSavedHeadersText(_headers.text);
      if (_bodyFormat != savedRequestNoBody && _body.text.isNotEmpty) {
        parseByteInput(_bodyFormat, _body.text);
      }
      final rawName = _name.text.trim();
      final template = SavedRequestTemplate(
        id: widget.initial?.id ?? '',
        name: rawName.isEmpty ? SavedRequestTemplate.defaultName(method, url) : rawName,
        folder: _folder.text.trim(),
        method: method,
        url: url,
        headers: headers,
        bodyFormat: _bodyFormat,
        body: _bodyFormat == savedRequestNoBody ? '' : _body.text,
      );
      context.safeNestedPop<SavedRequestTemplate>(template);
    } on FormatException catch (failure) {
      setState(() => _error = context.tr(failure.message));
    }
  }

  Widget _field(
    String label,
    String key,
    TextEditingController controller, {
    bool multiline = false,
    bool mono = false,
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: BoxField(
      label: context.tr(label),
      borderRadius: AppRadius.md,
      child: TextField(
        key: ValueKey(key),
        controller: controller,
        minLines: multiline ? 3 : 1,
        maxLines: multiline ? 12 : 2,
        keyboardType: multiline ? TextInputType.multiline : TextInputType.text,
        autocorrect: false,
        enableSuggestions: false,
        style: mono ? _monospace : AppTextStyle.body.of(context),
        decoration: hint == null ? const InputDecoration() : InputDecoration(hintText: hint),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final editing = (widget.initial?.id ?? '').isNotEmpty;
    final colors = context.colorScheme;
    final activeMethod = _method.text.trim().toUpperCase();
    return FormPage(
      title: editing ? 'Edit saved request' : 'Save to collection',
      onSave: _save,
      error: _error,
      children: [
        _field('Name', 'saved-req-name', _name, hint: context.tr('Auto-generated if empty')),
        _field('Folder', 'saved-req-folder', _folder, hint: context.tr('Optional folder, e.g. Auth')),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final method in savedRequestPresetMethods)
                PressSurface(
                  key: ValueKey('saved-req-method-$method'),
                  shape: AppShape.full,
                  fill: activeMethod == method ? colors.primary : context.raisedSurfaceLevel.colorOf(colors),
                  onPressed: () => setState(() {
                    _method.text = method;
                    _error = null;
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Text(
                      method,
                      style: context.listCaptionStyle.copyWith(
                        color: activeMethod == method ? colors.onPrimary : colors.onSurface,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        _field('Method', 'saved-req-method', _method, mono: true),
        _field('URL', 'saved-req-url', _url, mono: true, hint: 'https://example.com/api'),
        _field('Headers', 'saved-req-headers', _headers, multiline: true, mono: true, hint: 'Accept: application/json'),
        generateSection(
          items: [
            ListItem<String>.options(
              key: const ValueKey('saved-req-body-format'),
              title: Text(context.tr('Body')),
              options: savedRequestBodyFormats,
              value: _bodyFormat,
              textBuilder: context.tr,
              onChanged: _setBodyFormat,
            ),
          ],
        ),
        if (_bodyFormat != savedRequestNoBody)
          _field('Body', 'saved-req-body', _body, multiline: true, mono: true),
      ],
    );
  }
}

class _CollectionJsonImportPage extends StatefulWidget {
  const _CollectionJsonImportPage();
  @override State<_CollectionJsonImportPage> createState() => _CollectionJsonImportPageState();
}

class _CollectionJsonImportPageState extends State<_CollectionJsonImportPage> {
  final _input = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (!mounted || text == null || text.isEmpty) return;
    setState(() {
      _input.text = text;
      _error = null;
    });
  }

  void _import() {
    final text = _input.text.trim();
    if (text.isEmpty) {
      setState(() => _error = context.tr('Paste collection JSON first'));
      return;
    }
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map && decoded is! List) {
        setState(() => _error = context.tr('Invalid collection JSON'));
        return;
      }
      context.safeNestedPop<String>(text);
    } on FormatException {
      setState(() => _error = context.tr('Invalid collection JSON'));
    }
  }

  @override
  Widget build(BuildContext context) => FormPage(
    title: 'Import JSON',
    onSave: _import,
    error: _error,
    actions: [
      IconButtonData(
        glyph: AppGlyphs.paste,
        tooltip: context.tr('Paste'),
        onPressed: _pasteClipboard,
      ),
    ],
    children: [
      BoxField(
        label: context.tr('Collection JSON'),
        borderRadius: AppRadius.md,
        child: TextField(
          key: const ValueKey('collection-import-json'),
          controller: _input,
          minLines: 6,
          maxLines: 16,
          keyboardType: TextInputType.multiline,
          autocorrect: false,
          enableSuggestions: false,
          style: _monospace,
          decoration: const InputDecoration(hintText: '{"version": 1, "items": [...]}'),
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
        ),
      ),
    ],
  );
}
