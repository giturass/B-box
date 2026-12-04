import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart' show Clipboard;

import '../widgets.dart';
import '../common/byte_input.dart';
import '../common/curl_parser.dart';
import '../common/http_message.dart';
import '../common/request_collection.dart';
import '../components/form.dart';
import 'request_collection.dart';

const _monospace = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.6);
const _noBody = 'None';
const _presetMethods = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'];

/// Composes and sends a standalone HTTP(S) request through the running local service.
/// Pops with the ID of the newly recorded capture exchange on completion.
class RequestComposerPage extends StatefulWidget {
  const RequestComposerPage({
    super.key,
    this.initialTemplateId = '',
    this.initialName = '',
    this.initialFolder = '',
    this.initialMethod = 'GET',
    this.initialUrl = '',
    this.initialHeaders = '',
    this.initialBodyFormat,
    this.initialBody = '',
  });

  final String initialTemplateId;
  final String initialName;
  final String initialFolder;
  final String initialMethod;
  final String initialUrl;
  final String initialHeaders;
  final String? initialBodyFormat;
  final String initialBody;

  @override State<RequestComposerPage> createState() => _RequestComposerPageState();
}

class _RequestComposerPageState extends State<RequestComposerPage> {
  static int _requestSequence = 0;
  late String _templateId = widget.initialTemplateId;
  late String _templateName = widget.initialName;
  late String _templateFolder = widget.initialFolder;
  late final _method = TextEditingController(text: widget.initialMethod);
  late final _url = TextEditingController(text: widget.initialUrl);
  late final _headers = TextEditingController(text: widget.initialHeaders);
  late final _body = TextEditingController(text: widget.initialBody);
  final _cancellations = <String, Future<bool>>{};
  late String _bodyFormat = (widget.initialBodyFormat != null && savedRequestBodyFormats.contains(widget.initialBodyFormat))
      ? widget.initialBodyFormat!
      : (widget.initialBody.isEmpty ? _noBody : byteInputFormats.first);
  bool _busy = false, _dirty = false, _canceling = false;
  String? _error;
  String? _requestId;
  BoxController? _box;
  int? _session;

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _box = context.box;
    _session ??= context.box.sessionRevision;
  }

  @override void dispose() {
    if (_requestId != null) {
      _box?.call('capture.compose.cancel', {'requestId': _requestId}).catchError((_) => false);
    }
    for (final controller in [_method, _url, _headers, _body]) {
      controller.dispose();
    }
    super.dispose();
  }

  Json _buildOptions() {
    final method = _method.text.trim().toUpperCase();
    if (method.isEmpty) throw const FormatException('Enter an HTTP method');
    final url = _url.text.trim();
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
      throw const FormatException('Enter an http:// or https:// URL');
    }
    final headers = _headers.text.trim().isEmpty ? const <Json>[] : parseHeaderLines(_headers.text);
    final options = <String, dynamic>{
      'method': method,
      'url': url,
      if (headers.isNotEmpty) 'headers': headers,
    };
    if (_bodyFormat != _noBody) {
      final bytes = parseByteInput(_bodyFormat, _body.text);
      if (bytes.isNotEmpty) options['body'] = base64.encode(bytes);
    }
    return options;
  }

  Future<void> _send() async {
    final box = context.box;
    if (_busy || box.remote || _session != box.sessionRevision || !box.running || box.transitioning) return;
    Json options;
    try {
      options = _buildOptions();
    } on FormatException catch (failure) {
      setState(() => _error = context.tr(failure.message));
      return;
    }
    final requestId = 'compose-${DateTime.now().microsecondsSinceEpoch}-${++_requestSequence}';
    setState(() { _busy = true; _error = null; _requestId = requestId; _canceling = false; });
    try {
      final result = json(await box.call('capture.compose', {'requestId': requestId, 'options': options}));
      if (!mounted || box.remote || _session != box.sessionRevision) return;
      final failure = result['error'] as String? ?? '';
      setState(() { _dirty = false; _busy = false; });
      Navigator.pop(context, result['id'] as String?);
      box.messages.add(context.tr(failure.isEmpty ? 'Request sent' : failure));
    } catch (failure) {
      final cancellation = _cancellations[requestId];
      final cancelled = cancellation != null && await cancellation;
      if (mounted) {
        setState(() => _error = context.tr(cancelled
            ? 'Request cancelled'
            : failure is FormatException ? failure.message : BoxController.describe(failure)));
      }
    } finally {
      _cancellations.remove(requestId);
      if (mounted && _requestId == requestId) setState(() { _busy = false; _requestId = null; });
    }
  }

  Future<void> _cancel() async {
    final requestId = _requestId;
    if (requestId == null || _canceling) return;
    final completion = Completer<bool>();
    _cancellations[requestId] = completion.future;
    setState(() => _canceling = true);
    try {
      completion.complete(await context.box.call('capture.compose.cancel', {'requestId': requestId}) == true);
    } catch (failure) {
      completion.complete(false);
      if (mounted && _requestId == requestId) setState(() => _error = BoxController.describe(failure));
    } finally {
      if (mounted && _requestId == requestId) setState(() => _canceling = false);
    }
  }

  Future<void> _importCurl() async {
    if (_busy) return;
    final parsed = await openForm<ParsedCurlRequest>(context, const CurlImportPage());
    if (parsed == null || !mounted) return;
    setState(() {
      _templateId = '';
      _templateName = '';
      _templateFolder = '';
      _method.text = parsed.method;
      _url.text = parsed.url;
      _headers.text = parsed.headers.map((h) => '${h.name}: ${h.value}').join('\n');
      if (parsed.body.isNotEmpty) {
        _bodyFormat = byteInputFormats.first;
        _body.text = parsed.body;
      } else {
        _bodyFormat = _noBody;
        _body.text = '';
      }
      _dirty = true;
      _error = null;
    });
    context.box.messages.add(context.tr('cURL imported'));
  }

  Future<void> _loadSavedRequest() async {
    if (_busy) return;
    final selected = await openPage<SavedRequestTemplate>(
      context,
      const RequestCollectionPage(pickMode: true),
    );
    if (selected == null || !mounted) return;
    setState(() {
      _templateId = selected.id;
      _templateName = selected.name;
      _templateFolder = selected.folder;
      _method.text = selected.method;
      _url.text = selected.url;
      _headers.text = selected.headersText;
      _bodyFormat = selected.bodyFormat;
      _body.text = selected.bodyFormat == _noBody ? '' : selected.body;
      _dirty = true;
      _error = null;
    });
    context.box.messages.add(context.tr('Loaded saved request'));
  }

  Future<void> _saveToCollection() async {
    final box = context.box;
    if (_busy || box.remote || _session != box.sessionRevision) return;
    List<({String name, String value})> headers;
    try {
      headers = parseSavedHeadersText(_headers.text);
    } on FormatException catch (failure) {
      setState(() => _error = context.tr(failure.message));
      return;
    }
    final method = _method.text.trim().toUpperCase();
    final url = _url.text.trim();
    final draft = SavedRequestTemplate(
      id: _templateId,
      name: _templateName.isNotEmpty ? _templateName : SavedRequestTemplate.defaultName(method, url),
      folder: _templateFolder,
      method: method.isEmpty ? 'GET' : method,
      url: url,
      headers: headers,
      bodyFormat: _bodyFormat,
      body: _bodyFormat == _noBody ? '' : _body.text,
    );
    final saved = await openForm<SavedRequestTemplate>(
      context,
      SavedRequestEditorPage(initial: draft),
    );
    if (saved == null || !mounted || box.remote || _session != box.sessionRevision) return;
    try {
      final result = json(await box.call('capture.collection.save', {'item': saved.toJson()}));
      if (!mounted) return;
      final stored = SavedRequestTemplate.fromJson(result);
      setState(() {
        _templateId = stored.id;
        _templateName = stored.name;
        _templateFolder = stored.folder;
        _error = null;
      });
      box.messages.add(context.tr('Saved to collection'));
    } catch (failure) {
      if (mounted) setState(() => _error = BoxController.describe(failure));
    }
  }

  void _setBodyFormat(String format) {
    if (_busy || format == _bodyFormat) return;
    String? converted;
    if (_bodyFormat != _noBody && format != _noBody) {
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
      _dirty = true;
      _error = null;
    });
  }

  void _selectMethod(String method) {
    if (_busy) return;
    setState(() {
      _method.text = method;
      _dirty = true;
      _error = null;
    });
  }

  void _edited() {
    if (!_dirty || _error != null) setState(() { _dirty = true; _error = null; });
  }

  Widget _field(String label, String key, TextEditingController controller, {bool multiline = false, String? hint}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: BoxField(
          label: context.tr(label),
          borderRadius: AppRadius.md,
          child: TextField(
            key: ValueKey(key),
            controller: controller,
            readOnly: _busy,
            minLines: multiline ? 4 : 1,
            maxLines: multiline ? 16 : 4,
            keyboardType: multiline ? TextInputType.multiline : TextInputType.url,
            autocorrect: false,
            enableSuggestions: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            style: _monospace,
            decoration: hint == null ? const InputDecoration() : InputDecoration(hintText: hint),
            onChanged: (_) => _edited(),
          ),
        ),
      );

  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.connections);
    if (box.remote) {
      return const BoxPage(
        title: 'Compose request',
        children: [EmptyState('HTTP debugging is only available for the local service')],
      );
    }
    if (_session != box.sessionRevision) {
      return const BoxPage(
        title: 'Compose request',
        children: [EmptyState('Session changed; reopen this activity from the current list')],
      );
    }
    final colors = context.colorScheme;
    final activeMethod = _method.text.trim().toUpperCase();
    return BoxEditGuard(
      dirty: _dirty,
      busy: _busy,
      child: BoxPage(
        title: 'Compose request',
        loading: _busy,
        error: _error,
        actions: [
          if (_busy)
            IconButtonData(
              glyph: AppGlyphs.close,
              tooltip: context.tr('Cancel'),
              isLoading: _canceling,
              onPressed: _canceling ? null : _cancel,
            )
          else
            IconButtonData(
              glyph: AppGlyphs.paste,
              tooltip: context.tr('Import cURL'),
              onPressed: _importCurl,
            ),
        ],
        menuItems: [
          PopupMenuItem(
            glyph: AppGlyphs.star,
            label: context.tr('Load saved request'),
            onPressed: _busy ? null : _loadSavedRequest,
          ),
          PopupMenuItem(
            glyph: AppGlyphs.listAdd,
            label: context.tr('Save to collection'),
            onPressed: _busy ? null : _saveToCollection,
          ),
        ],
        confirmationAction: IconButtonData(
          glyph: AppGlyphs.send,
          tooltip: context.tr('Send'),
          isLoading: _busy,
          onPressed: _busy || !box.running || box.transitioning ? null : _send,
        ),
        children: [
          if (!box.running)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(context.tr('Start the local service before sending a request'), style: context.listSubtitleStyle),
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final method in _presetMethods)
                  PressSurface(
                    key: ValueKey('compose-method-chip-$method'),
                    shape: AppShape.full,
                    fill: activeMethod == method ? colors.primary : context.raisedSurfaceLevel.colorOf(colors),
                    onPressed: _busy ? null : () => _selectMethod(method),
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
          _field('Method', 'compose-method', _method),
          _field('URL', 'compose-url', _url, hint: 'https://example.com/api'),
          _field('Headers', 'compose-headers', _headers, multiline: true, hint: 'Accept: application/json'),
          AbsorbPointer(
            absorbing: _busy,
            child: generateSection(
              items: [
                ListItem<String>.options(
                  key: const ValueKey('compose-body-format'),
                  title: Text(context.tr('Body')),
                  options: const [_noBody, ...byteInputFormats],
                  value: _bodyFormat,
                  textBuilder: context.tr,
                  onChanged: _setBodyFormat,
                ),
              ],
            ),
          ),
          if (_bodyFormat != _noBody) _field('Body', 'compose-body', _body, multiline: true),
          ListFooter(
            text: context.tr('The request is sent through the routing of the running service and saved as a new record. '
                'Rewrites, scripts and breakpoints are not applied, and redirects are not followed.'),
          ),
        ],
      ),
    );
  }
}

/// Modal form for pasting and parsing a cURL command into [ParsedCurlRequest].
class CurlImportPage extends StatefulWidget {
  const CurlImportPage({super.key});
  @override State<CurlImportPage> createState() => _CurlImportPageState();
}

class _CurlImportPageState extends State<CurlImportPage> {
  final _input = TextEditingController();
  String? _issue;

  @override void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (!mounted || text == null || text.isEmpty) return;
    setState(() {
      _input.text = text;
      _issue = null;
    });
  }

  void _import() {
    try {
      final parsed = parseCurlCommand(_input.text);
      context.safeNestedPop<ParsedCurlRequest>(parsed);
    } on FormatException catch (failure) {
      setState(() => _issue = context.tr(failure.message));
    }
  }

  @override Widget build(BuildContext context) => FormPage(
    title: 'Import cURL',
    onSave: _import,
    error: _issue,
    actions: [
      IconButtonData(
        glyph: AppGlyphs.paste,
        tooltip: context.tr('Paste'),
        onPressed: _pasteClipboard,
      ),
    ],
    children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: BoxField(
          label: context.tr('cURL command'),
          borderRadius: AppRadius.md,
          child: TextField(
            key: const ValueKey('curl-import-input'),
            controller: _input,
            minLines: 6,
            maxLines: 16,
            keyboardType: TextInputType.multiline,
            autocorrect: false,
            enableSuggestions: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            style: _monospace,
            decoration: const InputDecoration(
              hintText: "curl -X POST 'https://api.example.com/v1/items' -H 'Content-Type: application/json' -d '{\"ok\":true}'",
            ),
            onChanged: (_) {
              if (_issue != null) setState(() => _issue = null);
            },
          ),
        ),
      ),
      ListFooter(
        text: context.tr('Supports -X, -H, -d/--data-raw/--json, -G, -u, -A, -b, and multiline commands.'),
      ),
    ],
  );
}
