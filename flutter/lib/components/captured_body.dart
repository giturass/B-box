import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/services.dart';
import '../common/body_content.dart';
import '../common/body_search_tree.dart';
import '../common/http_message.dart';
import '../widgets.dart';
import 'captured_body_reader.dart';

TextStyle _monospace(BuildContext context) =>
  AppTextStyle.footnote.of(context).toJetBrainsMono.copyWith(height: 1.5, color: context.colorScheme.onSurface);

class CapturedBody extends StatefulWidget {
  const CapturedBody({super.key, required this.message, required this.preview, this.loadPage,
    this.captureId, this.direction = 'response'});
  final Json message, preview;
  final String? captureId;
  final String direction;
  // Retained for single-page widget fixtures. Production readers belong to
  // this direction's State and are released when the detail is hidden.
  final CapturedBodyPageLoader? loadPage;
  @override State<CapturedBody> createState() => _CapturedBodyState();
}

/// Shows what its [CapturedBodyReader] holds, and tells it when the body is in front.
class _CapturedBodyState extends State<CapturedBody> with AutomaticKeepAliveClientMixin<CapturedBody>, WidgetsBindingObserver {
  final _scroll = ScrollController();
  final _horizontal = ScrollController();
  final _transform = TransformationController();
  final _searchController = TextEditingController();
  late final CapturedBodyReader _reader;
  bool _wrap = true, _structured = true, _pageActive = false, _searchOpen = false, _jsonTree = false;
  int _hexColumns = 16, _activeMatch = 0;
  String _searchQuery = '';
  String? _treeSourceText;
  JsonTreeNode? _treeRoot;
  Set<String> _expandedPaths = {};

  @override bool get wantKeepAlive => true;

  @override void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reader = CapturedBodyReader(message: widget.message, preview: widget.preview, captureId: widget.captureId,
      direction: widget.direction, loadPage: widget.loadPage, onReplaced: _resetScroll)
      ..addListener(() => setState(() {}));
  }
  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _reader.attach(context.box);
    _pageActive = PageActivityScope.isActiveOf(context) && TickerMode.of(context);
    _syncVisibility();
  }
  @override void didUpdateWidget(CapturedBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The detail page's CapturePoll supplies the live direction snapshot.
    _reader.update(message: widget.message, preview: widget.preview, captureId: widget.captureId,
      direction: widget.direction, loadPage: widget.loadPage);
  }
  @override void dispose() {
    _reader.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _scroll.dispose();
    _horizontal.dispose();
    _transform.dispose();
    _searchController.dispose();
    super.dispose();
  }

  @override void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted && _syncVisibility()) setState(() {});
  }

  bool _syncVisibility() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return _reader.setActive(_pageActive && (lifecycle == null || lifecycle == AppLifecycleState.resumed));
  }

  Future<void> _copy([String? text, String messageKey = 'Copied']) async {
    if (!_reader.current) return;
    try {
      await Clipboard.setData(ClipboardData(text: text ?? _reader.pageText));
      if (_reader.current) context.box.messages.add(context.tr(messageKey));
    } catch (error) {
      if (_reader.current) context.box.report(error);
    }
  }

  void _resetScroll() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (_horizontal.hasClients) _horizontal.jumpTo(0);
    _transform.value = Matrix4.identity();
  }

  JsonTreeNode? _ensureJsonTree() {
    final source = _reader.content.text;
    if (_treeSourceText != source) {
      _treeSourceText = source;
      _treeRoot = parseJsonTree(source);
      _expandedPaths = _treeRoot == null ? {} : defaultExpandedJsonPaths(_treeRoot!);
    }
    return _treeRoot;
  }

  bool get _canShowJsonTree => _reader.view == CapturedBodyView.content &&
    _reader.canFormatJson && _reader.structuredKind != 'graphql' && _ensureJsonTree() != null;

  bool get _showingJsonTree => _jsonTree && _canShowJsonTree;

  bool get _showingStructured => !_showingJsonTree && _reader.view == CapturedBodyView.content &&
    _reader.structuredKind != null && (_structured || _reader.content.kind != CapturedBodyKind.text);

  bool get _canSearch => (_reader.pageText.isNotEmpty || _reader.usingDerived) &&
    (_reader.view == CapturedBodyView.base64 ||
      (_reader.view == CapturedBodyView.content && !_reader.showingImage && (_showingJsonTree || !_showingStructured)));

  void _toggleSearch() {
    setState(() {
      _searchOpen = !_searchOpen;
      if (!_searchOpen) {
        _searchController.clear();
        _searchQuery = '';
        _activeMatch = 0;
      }
    });
  }

  void _toggleJsonTree() {
    setState(() {
      _jsonTree = !_jsonTree;
      _activeMatch = 0;
    });
    _resetScroll();
  }

  void _onSearchChanged(String value) {
    setState(() {
      _searchQuery = value;
      _activeMatch = 0;
    });
  }

  void _stepMatch(int delta, int count, List<BodySearchMatch> textMatches) {
    if (count <= 0) return;
    final next = (_activeMatch + delta) % count;
    final normalized = next < 0 ? next + count : next;
    setState(() => _activeMatch = normalized);
    if (!_showingJsonTree && textMatches.isNotEmpty && _scroll.hasClients) {
      final maxExtent = _scroll.position.maxScrollExtent;
      if (maxExtent > 0) {
        final fraction = estimateMatchScrollFraction(_reader.shownText, textMatches[normalized].start);
        _scroll.jumpTo((fraction * maxExtent).clamp(0.0, maxExtent));
      }
    }
  }

  String _structuredCopyText() => switch (_reader.structuredKind) {
    'form' => _reader.formFields.map((field) => '${field.name}: ${field.value}').join('\n'),
    'multipart' => _reader.multipartParts.map((part) {
      final title = part.filename.isNotEmpty ? '${part.name} (${part.filename})' : part.name;
      final value = part.textValue ?? '${part.contentType.isEmpty ? 'binary' : part.contentType} · ${bytes(part.byteLength)}';
      return '$title: $value';
    }).join('\n'),
    'sse' => _reader.sseEvents.map((event) => [
      '#${event.index}${event.event.isNotEmpty ? ' ${event.event}' : ''}${event.id.isNotEmpty ? ' id=${event.id}' : ''}',
      event.data,
    ].join('\n')).join('\n\n'),
    'graphql' => _reader.graphqlOperations.map((op) => [
      '${op.operationType.toUpperCase()}${op.operationName.isNotEmpty ? ' ${op.operationName}' : ''}',
      op.query,
      if (op.variablesJson != null) 'Variables:\n${op.variablesJson}',
      if (op.extensionsJson != null) 'Extensions:\n${op.extensionsJson}',
    ].join('\n\n')).join('\n\n---\n\n'),
    _ => _reader.shownText,
  };

  Future<void> _copyDisplayed() {
    final reader = _reader, contentBytes = reader.content.bytes;
    return _copy(!reader.usingDerived && reader.content.error != null ? reader.pageText
      : reader.view == CapturedBodyView.hex ? [
        for (var offset = 0; offset < contentBytes.length; offset += _hexColumns)
          capturedHexLine(contentBytes, offset, _hexColumns, baseOffset: reader.offset),
      ].join('\n')
      : _showingJsonTree ? (formatCapturedJson(reader.content.text) ?? reader.content.text)
      : _showingStructured ? _structuredCopyText() : reader.shownText);
  }

  List<IconButtonData> _actions() {
    final reader = _reader, view = reader.view;
    final canToggleStructured = !_showingJsonTree && view == CapturedBodyView.content &&
      reader.structuredKind != null && reader.content.kind == CapturedBodyKind.text;
    return [
      if (!_showingJsonTree && view == CapturedBodyView.content && reader.canFormatJson && reader.structuredKind != 'graphql') IconButtonData(glyph: AppGlyphs.code,
        tooltip: context.tr(reader.formatted ? 'Show original' : 'Format JSON'), isSelected: reader.formatted,
        onPressed: reader.loading ? null : reader.toggleFormatted),
      if (canToggleStructured) IconButtonData(glyph: AppGlyphs.code,
        tooltip: context.tr(_structured ? 'Show original' : 'Show parsed'), isSelected: _structured,
        onPressed: () { setState(() => _structured = !_structured); _resetScroll(); }),
      if (view == CapturedBodyView.base64 ||
          view == CapturedBodyView.content && !_showingStructured && !_showingJsonTree && (reader.hasDerivedPage || reader.content.kind == CapturedBodyKind.text))
        IconButtonData(glyph: AppGlyphs.wrap, tooltip: context.tr('Wrap lines'), isSelected: _wrap,
          onPressed: () { setState(() => _wrap = !_wrap); _resetScroll(); }),
      if (reader.showingImage)
        IconButtonData(glyph: AppGlyphs.reset, tooltip: context.tr('Reset zoom'),
          onPressed: () => _transform.value = Matrix4.identity()),
      IconButtonData(glyph: AppGlyphs.copy, tooltip: context.tr('Copy current body page'),
        onPressed: reader.pageText.isEmpty ? null : () => _copy()),
    ];
  }

  List<PopupMenuItem> _menuItems() => [
    PopupMenuItem(glyph: AppGlyphs.copy, label: context.tr('Copy displayed body'),
      onPressed: _reader.pageText.isEmpty && !_reader.usingDerived || _reader.showingImage ? null : _copyDisplayed),
  ];

  Widget _bodyTools() => Wrap(spacing: 8, runSpacing: 4, children: [
    if (_canSearch)
      TextButton(
        key: const ValueKey('captured-body-search-toggle'),
        onPressed: _toggleSearch,
        child: Text(context.tr(_searchOpen ? 'Hide search' : 'Find in body')),
      ),
    if (_canShowJsonTree)
      TextButton(
        key: const ValueKey('captured-body-tree-toggle'),
        onPressed: _toggleJsonTree,
        child: Text(context.tr(_jsonTree ? 'Show JSON text' : 'JSON tree')),
      ),
  ]);

  String _caption() {
    final reader = _reader, content = reader.content, message = reader.message, view = reader.view;
    return [
      if (reader.contentType.isNotEmpty) reader.contentType,
      if (content.charset.isNotEmpty) content.charset,
      '${bytes(message['capturedBytes'] as num? ?? 0)} / ${bytes(message['bodyBytes'] as num? ?? 0)}',
      if (view == CapturedBodyView.base64) 'Base64',
      if (reader.usingDerived) context.tr('Derived view'),
      if (reader.showsFormattedPage && reader.structuredKind != 'graphql') 'JSON',
      if (view == CapturedBodyView.content && (reader.usingDerived || content.format != CapturedBodyFormat.plain || reader.structuredKind != null))
        context.tr(reader.contentLabel),
    ].join(' · ');
  }

  /// What the reader knows about the shown page that its content does not say.
  List<Widget> _notes() {
    final reader = _reader, message = reader.message, page = reader.shownPage;
    final caption = context.listCaptionStyle, subtitle = context.listSubtitleStyle;
    return [
      if (reader.usingDerived)
        Text(context.tr('The original body page is kept for copying and byte views.'), style: caption),
      if (reader.view == CapturedBodyView.content && reader.showsProtobufFields)
        Text(context.tr('Field numbers are shown without a Protobuf schema.'), style: caption),
      if (message['bodyTruncated'] == true) Text(context.tr('Captured body was truncated.'), style: subtitle),
      if (page['truncated'] == true && message['bodyTruncated'] != true)
        Text(context.tr('Body could not be fully decoded.'), style: subtitle),
      if (page['source'] == 'raw') Text(context.tr('Showing saved bytes without decoding.'), style: subtitle),
      if ((page['error'] as String? ?? '').isNotEmpty) Text(page['error'] as String, style: subtitle),
      if (reader.content.error != null) ...[
        Text(context.tr('Body data could not be read.'), style: subtitle),
        Text(context.tr(reader.content.error!), style: caption),
      ],
      if (message['bodyComplete'] != true) Text(context.tr('Body stream is incomplete'), style: subtitle),
    ];
  }

  Widget _searchBar({required int matchCount, required List<BodySearchMatch> textMatches}) {
    final activeDisplay = matchCount == 0 ? 0 : (_activeMatch.clamp(0, matchCount - 1) + 1);
    return KeyedSubtree(
      key: const ValueKey('captured-body-search'),
      child: Row(spacing: 4, children: [
        Expanded(
          child: TextField(
            key: const ValueKey('captured-body-search-input'),
            controller: _searchController,
            onChanged: _onSearchChanged,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _stepMatch(1, matchCount, textMatches),
            decoration: InputDecoration(
              isDense: true,
              hintText: context.tr('Find in body'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              suffixIcon: _searchQuery.isEmpty ? null : IconButton(
                tooltip: context.tr('Clear search'),
                icon: const GlyphIcon(AppGlyphs.close, size: 16),
                onPressed: () {
                  _searchController.clear();
                  _onSearchChanged('');
                },
              ),
            ),
          ),
        ),
        if (_searchQuery.isNotEmpty)
          Text('$activeDisplay / $matchCount', key: const ValueKey('captured-body-search-count'), style: context.listCaptionStyle),
        IconButton(
          tooltip: context.tr('Previous match'),
          icon: const GlyphIcon(AppGlyphs.arrowUp, size: 16),
          onPressed: matchCount > 0 ? () => _stepMatch(-1, matchCount, textMatches) : null,
        ),
        IconButton(
          tooltip: context.tr('Next match'),
          icon: const GlyphIcon(AppGlyphs.arrowDown, size: 16),
          onPressed: matchCount > 0 ? () => _stepMatch(1, matchCount, textMatches) : null,
        ),
      ]),
    );
  }

  Widget _shown(double maxHeight, {
    required List<BodySearchMatch> textMatches,
    required List<JsonTreeRow> treeRows,
    required List<int> treeMatchIndices,
  }) {
    final reader = _reader, content = reader.content;
    if (reader.showingImage) {
      final path = reader.imagePath;
      return _BodyImage(bytes: path == null ? content.bytes : null, path: path, height: maxHeight, transform: _transform,
        onHex: () => reader.select(CapturedBodyView.hex));
    }
    if (reader.pageText.isEmpty && !reader.usingDerived) return Text(context.tr('No body captured'), style: context.listSubtitleStyle);
    if (reader.view == CapturedBodyView.hex) {
      return _BodyHex(bytes: content.bytes, offset: reader.offset, maxHeight: maxHeight, scroll: _scroll,
        onColumns: (columns) => _hexColumns = columns);
    }
    if (_showingJsonTree) {
      final root = _ensureJsonTree()!;
      final activeRowIndex = treeMatchIndices.isEmpty
        ? null
        : treeMatchIndices[_activeMatch.clamp(0, treeMatchIndices.length - 1)];
      return _BodyJsonTree(
        rows: treeRows,
        activeRowIndex: activeRowIndex,
        maxHeight: maxHeight,
        scroll: _scroll,
        onToggle: (path) => setState(() {
          if (!_expandedPaths.remove(path)) _expandedPaths.add(path);
        }),
        onExpandAll: () => setState(() => _expandedPaths = allContainerJsonPaths(root)),
        onCollapseAll: () => setState(() => _expandedPaths = {root.path}),
        onCopyValue: (node) => _copy(node.toCopyText()),
        onCopyPath: (node) => _copy(node.path, 'Copied path'),
      );
    }
    if (_showingStructured) {
      return switch (reader.structuredKind) {
        'form' => _BodyForm(fields: reader.formFields, maxHeight: maxHeight, scroll: _scroll, onCopy: _copy),
        'multipart' => _BodyMultipart(parts: reader.multipartParts, maxHeight: maxHeight, scroll: _scroll, onCopy: _copy),
        'sse' => _BodySse(events: reader.sseEvents, maxHeight: maxHeight, scroll: _scroll, onCopy: _copy),
        'graphql' => _BodyGraphql(operations: reader.graphqlOperations, maxHeight: maxHeight, scroll: _scroll, onCopy: _copy),
        _ => _BodyText(text: reader.shownText, wrap: _wrap, maxHeight: maxHeight, vertical: _scroll, horizontal: _horizontal),
      };
    }
    return _BodyText(
      text: reader.shownText,
      wrap: _wrap,
      maxHeight: maxHeight,
      vertical: _scroll,
      horizontal: _horizontal,
      matches: textMatches,
      activeMatch: textMatches.isEmpty ? 0 : _activeMatch.clamp(0, textMatches.length - 1),
    );
  }

  List<Widget> _pager() {
    final reader = _reader;
    if (!reader.hasNextPage && !reader.hasPreviousPage) return const [];
    return [
      Text('${context.tr(reader.showsDerivedPage ? 'Derived body page' : 'Body page')}: ${reader.pageNumber}', style: context.listCaptionStyle),
      Wrap(spacing: 8, children: [
        if (reader.hasPreviousPage) TextButton(
          onPressed: reader.canTurnBack ? reader.previousPage : null, child: Text(context.tr('Previous page'))),
        if (reader.hasNextPage) TextButton(
          onPressed: reader.canTurnForward ? reader.nextPage : null, child: Text(context.tr('Next page'))),
      ]),
    ];
  }

  @override Widget build(BuildContext context) {
    super.build(context);
    final box = context.watchBox(BoxAspect.connections), reader = _reader;
    if (!reader.belongsTo(box)) return const SizedBox.shrink();
    final readable = reader.content.error == null || reader.usingDerived;
    final showSearch = _searchOpen && _canSearch && readable;
    final query = showSearch ? _searchQuery : '';
    final treeRows = _showingJsonTree
      ? flattenJsonTree(_ensureJsonTree()!, _expandedPaths, query: query)
      : const <JsonTreeRow>[];
    final treeMatchIndices = query.isEmpty
      ? const <int>[]
      : [for (var i = 0; i < treeRows.length; i++) if (treeRows[i].matched) i];
    final textMatches = (!showSearch || _showingJsonTree || _showingStructured || query.isEmpty)
      ? const <BodySearchMatch>[]
      : findBodyMatches(reader.shownText, query);
    final matchCount = _showingJsonTree ? treeMatchIndices.length : textMatches.length;

    final card = Card(shape: AppShape.xl, padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
        Text(_caption(), style: context.listCaptionStyle),
        if ((reader.pageText.isNotEmpty || reader.hasDerived) && readable) SegmentedControl<CapturedBodyView>(
          segments: [
            if (reader.offersContent) (CapturedBodyView.content, context.tr(reader.contentLabel)),
            (CapturedBodyView.hex, context.tr('Hex')), (CapturedBodyView.base64, 'Base64'),
          ], value: reader.view, onChanged: reader.select,
        ),
        if (readable && (_canSearch || _canShowJsonTree)) _bodyTools(),
        if (showSearch) _searchBar(matchCount: matchCount, textMatches: textMatches),
        ..._notes(),
        if (readable) _shown(
          MediaQuery.sizeOf(context).height * .7,
          textMatches: textMatches,
          treeRows: treeRows,
          treeMatchIndices: treeMatchIndices,
        )
        else SelectableText(reader.pageText, key: const ValueKey('captured-body-text'), style: context.listSubtitleStyle),
        if (reader.error != null) Text(context.tr(reader.error!), style: context.listSubtitleStyle),
        if (reader.opening) Text(context.tr('Loading'), style: context.listCaptionStyle),
        if (reader.canRetryView)
          TextButton(onPressed: reader.loading ? null : reader.retryView, child: Text(context.tr('Retry body view'))),
        ..._pager(),
      ]));
    return Column(key: const ValueKey('captured-body'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ListHeader(title: context.tr('Body'), trailing: TonalButtonTheme(size: TonalButtonSize.section,
        child: Row(mainAxisSize: MainAxisSize.min, spacing: appBarActionSpace, children: [
          for (final action in _actions()) AppBarActionButton(data: action),
          BoxMenu(items: _menuItems()),
        ]))),
      card,
    ]);
  }
}

/// One page of text, wrapped to the card or scrolled sideways at its own width.
class _BodyText extends StatefulWidget {
  const _BodyText({
    required this.text,
    required this.wrap,
    required this.maxHeight,
    required this.vertical,
    required this.horizontal,
    this.matches = const [],
    this.activeMatch = 0,
  });
  final String text;
  final bool wrap;
  final double maxHeight;
  final ScrollController vertical, horizontal;
  final List<BodySearchMatch> matches;
  final int activeMatch;
  @override State<_BodyText> createState() => _BodyTextState();
}

class _BodyTextState extends State<_BodyText> {
  // The page's own width is laid out once; the detail page rebuilds on every connection event.
  (String, TextStyle, TextScaler)? _measured;
  double _textWidth = 0;

  double _measure(TextStyle style, TextScaler scaler) {
    final key = (widget.text, style, scaler);
    if (key != _measured) {
      final measure = TextPainter(text: TextSpan(text: widget.text, style: style), textDirection: TextDirection.ltr,
        textScaler: scaler)..layout();
      _textWidth = measure.width + 4;
      measure.dispose();
      _measured = key;
    }
    return _textWidth;
  }

  TextSpan _highlightedSpan(BuildContext context, TextStyle style) {
    final colors = context.colorScheme;
    final passiveBg = colors.primary.withValues(alpha: 0.18);
    final activeBg = colors.primary.withValues(alpha: 0.42);
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (var i = 0; i < widget.matches.length; i++) {
      final m = widget.matches[i];
      if (m.start > cursor) {
        spans.add(TextSpan(text: widget.text.substring(cursor, m.start)));
      }
      final isActive = i == widget.activeMatch;
      spans.add(TextSpan(
        text: widget.text.substring(m.start, m.end),
        style: TextStyle(
          backgroundColor: isActive ? activeBg : passiveBg,
          fontWeight: isActive ? FontWeight.w600 : null,
        ),
      ));
      cursor = m.end;
    }
    if (cursor < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(cursor)));
    }
    return TextSpan(style: style, children: spans);
  }

  @override Widget build(BuildContext context) {
    final style = _monospace(context), scaler = MediaQuery.textScalerOf(context);
    final wrap = widget.wrap;
    return LayoutBuilder(builder: (context, constraints) {
      var width = constraints.maxWidth;
      if (!wrap) width = math.max(width, _measure(style, scaler));
      final Widget textWidget = widget.matches.isEmpty
        ? SelectableText(widget.text, key: const ValueKey('captured-body-text'), style: style)
        : SelectableText.rich(_highlightedSpan(context, style), key: const ValueKey('captured-body-text'));
      Widget child = SizedBox(width: width, child: Directionality(textDirection: TextDirection.ltr, child: textWidget));
      if (!wrap) child = Scrollbar(controller: widget.horizontal,
        child: SingleChildScrollView(controller: widget.horizontal, primary: false, scrollDirection: Axis.horizontal, child: child));
      return ConstrainedBox(constraints: BoxConstraints(maxHeight: widget.maxHeight), child: Scrollbar(controller: widget.vertical,
        child: SingleChildScrollView(controller: widget.vertical, primary: false, child: child)));
    });
  }
}

/// The bytes of one page as hexadecimal lines, with as many bytes per line as fit the card.
class _BodyHex extends StatelessWidget {
  const _BodyHex({required this.bytes, required this.offset, required this.maxHeight, required this.scroll, required this.onColumns});
  final Uint8List bytes;
  /// Where the page starts in the body; lines are numbered from it.
  final int offset;
  final double maxHeight;
  final ScrollController scroll;
  /// Receives the bytes per line in use, so that copying produces the lines on screen.
  final ValueChanged<int> onColumns;

  @override Widget build(BuildContext context) {
    final style = _monospace(context);
    return LayoutBuilder(builder: (context, constraints) {
      final measure = TextPainter(text: TextSpan(text: '0', style: style), textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context))..layout();
      final width = measure.width, lineHeight = measure.height + 2;
      measure.dispose();
      final columns = [16, 8, 4, 2, 1].firstWhere((count) =>
        capturedHexLineLength(bytes.length, count, baseOffset: offset) * width <= constraints.maxWidth,
        orElse: () => 1);
      onColumns(columns);
      final count = (bytes.length / columns).ceil();
      return SizedBox(height: math.min(maxHeight, count * lineHeight), child: Scrollbar(controller: scroll,
        child: ListView.builder(controller: scroll, primary: false, padding: EdgeInsets.zero, itemExtent: lineHeight, itemCount: count,
          itemBuilder: (context, index) => Directionality(textDirection: TextDirection.ltr, child: SelectableText(
            capturedHexLine(bytes, index * columns, columns, baseOffset: offset),
            key: ValueKey('captured-body-hex-line-${offset + index * columns}'),
            style: style, minLines: 1, maxLines: 1,
          ))),
      ));
    });
  }
}

class _BodyImage extends StatefulWidget {
  const _BodyImage({this.bytes, this.path, required this.height, required this.onHex, required this.transform})
    : assert((bytes == null) != (path == null));
  final Uint8List? bytes;
  final String? path;
  final double height;
  final TransformationController transform;
  final VoidCallback onHex;
  @override State<_BodyImage> createState() => _BodyImageState();
}

class _BodyImageState extends State<_BodyImage> {
  ResizeImage? _provider;
  int _width = 0, _height = 0;
  void _evict() { if (_provider != null) unawaited(_provider!.evict()); }
  @override void didUpdateWidget(_BodyImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes) || oldWidget.path != widget.path) { _evict(); _provider = null; }
  }
  @override void dispose() { _evict(); super.dispose(); }
  @override Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final width = (constraints.maxWidth * ratio).ceil().clamp(1, 2048).toInt();
    final height = (widget.height * ratio).ceil().clamp(1, 2048).toInt();
    if (_provider == null || width != _width || height != _height) {
      _evict();
      _width = width; _height = height;
      final ImageProvider<Object> provider = widget.path != null ? FileImage(File(widget.path!)) : MemoryImage(widget.bytes!);
      _provider = ResizeImage(provider, width: width, height: height, policy: ResizeImagePolicy.fit);
    }
    final image = Image(key: const ValueKey('captured-body-image'), image: _provider!, fit: BoxFit.contain,
      width: constraints.maxWidth, height: widget.height, semanticLabel: context.tr('Captured image'),
      errorBuilder: (context, error, stack) => Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(context.tr('Image preview unavailable'), style: context.listSubtitleStyle),
        TextButton(onPressed: widget.onHex, child: Text(context.tr('Show hexadecimal'))),
      ])));
    return ClipRect(child: InteractiveViewer(transformationController: widget.transform, minScale: 1, maxScale: 6, child: image));
  });
}

class _BodyForm extends StatelessWidget {
  const _BodyForm({required this.fields, required this.maxHeight, required this.scroll, required this.onCopy});
  final List<CapturedQueryParam> fields;
  final double maxHeight;
  final ScrollController scroll;
  final Future<void> Function([String?]) onCopy;

  @override Widget build(BuildContext context) {
    final mono = _monospace(context);
    final nameStyle = AppTextStyle.footnote.of(context, emphasized: true).copyWith(color: context.colorScheme.onSurface);
    final divider = context.colorScheme.outlineVariant;
    return ConstrainedBox(
      key: const ValueKey('captured-body-form'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Scrollbar(
        controller: scroll,
        child: SingleChildScrollView(
          controller: scroll,
          primary: false,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var i = 0; i < fields.length; i++)
              DecoratedBox(
                decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: divider, width: 0.5))),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 4, children: [
                    Row(spacing: 8, children: [
                      Expanded(child: SelectableText(fields[i].name.isEmpty ? context.tr('Empty name') : fields[i].name, style: nameStyle)),
                      GestureDetector(
                        onTap: () => onCopy(fields[i].value.isNotEmpty ? fields[i].value : fields[i].raw),
                        child: GlyphIcon(AppGlyphs.copy, size: 14, color: context.colorScheme.onSurfaceVariant),
                      ),
                    ]),
                    SelectableText(
                      fields[i].value.isEmpty ? context.tr('Empty value') : fields[i].value,
                      style: fields[i].value.isEmpty ? context.listCaptionStyle : mono,
                    ),
                  ]),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

class _BodyMultipart extends StatelessWidget {
  const _BodyMultipart({required this.parts, required this.maxHeight, required this.scroll, required this.onCopy});
  final List<CapturedMultipartPart> parts;
  final double maxHeight;
  final ScrollController scroll;
  final Future<void> Function([String?]) onCopy;

  @override Widget build(BuildContext context) {
    final mono = _monospace(context);
    final nameStyle = AppTextStyle.footnote.of(context, emphasized: true).copyWith(color: context.colorScheme.onSurface);
    final divider = context.colorScheme.outlineVariant;
    return ConstrainedBox(
      key: const ValueKey('captured-body-multipart'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Scrollbar(
        controller: scroll,
        child: SingleChildScrollView(
          controller: scroll,
          primary: false,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var i = 0; i < parts.length; i++) ...[
              DecoratedBox(
                decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: divider, width: 0.5))),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Builder(builder: (context) {
                    final part = parts[i];
                    final formattedText = part.textValue == null ? null : (formatCapturedJson(part.textValue!) ?? part.textValue!);
                    final meta = [
                      if (part.filename.isNotEmpty) part.filename,
                      if (part.contentType.isNotEmpty) part.contentType,
                      bytes(part.byteLength),
                    ].join(' · ');
                    return Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 6, children: [
                      Row(spacing: 8, children: [
                        Expanded(child: SelectableText(part.name.isEmpty ? '#${i + 1}' : part.name, style: nameStyle)),
                        if (formattedText != null) GestureDetector(
                          onTap: () => onCopy(formattedText),
                          child: GlyphIcon(AppGlyphs.copy, size: 14, color: context.colorScheme.onSurfaceVariant),
                        ),
                      ]),
                      if (meta.isNotEmpty) Text(meta, style: context.listCaptionStyle),
                      if (formattedText != null)
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: SelectableText(
                            formattedText.isEmpty ? context.tr('Empty value') : formattedText,
                            style: formattedText.isEmpty ? context.listCaptionStyle : mono,
                          ),
                        )
                      else
                        Text(context.tr('Binary part'), style: context.listSubtitleStyle),
                    ]);
                  }),
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}

class _BodySse extends StatelessWidget {
  const _BodySse({required this.events, required this.maxHeight, required this.scroll, required this.onCopy});
  final List<CapturedSseEvent> events;
  final double maxHeight;
  final ScrollController scroll;
  final Future<void> Function([String?]) onCopy;

  @override Widget build(BuildContext context) {
    final mono = _monospace(context);
    final indexStyle = AppTextStyle.caption1.of(context, emphasized: true).toTabular.copyWith(color: context.colorScheme.primary);
    final divider = context.colorScheme.outlineVariant;
    return ConstrainedBox(
      key: const ValueKey('captured-body-sse'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Scrollbar(
        controller: scroll,
        child: SingleChildScrollView(
          controller: scroll,
          primary: false,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var i = 0; i < events.length; i++)
              DecoratedBox(
                decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: divider, width: 0.5))),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Builder(builder: (context) {
                    final event = events[i];
                    final display = formatCapturedJson(event.data) ?? event.data;
                    final meta = [
                      if (event.event.isNotEmpty) event.event,
                      if (event.id.isNotEmpty) 'id=${event.id}',
                      if (event.retry != null) 'retry=${event.retry} ms',
                    ].join(' · ');
                    return Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 6, children: [
                      Row(spacing: 8, children: [
                        Text('#${event.index}', style: indexStyle),
                        if (meta.isNotEmpty) Expanded(child: Text(meta, style: context.listCaptionStyle, overflow: TextOverflow.ellipsis))
                        else const Spacer(),
                        if (display.isNotEmpty) GestureDetector(
                          onTap: () => onCopy(display),
                          child: GlyphIcon(AppGlyphs.copy, size: 14, color: context.colorScheme.onSurfaceVariant),
                        ),
                      ]),
                      if (display.isNotEmpty)
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: SelectableText(display, style: mono),
                        )
                      else
                        Text(context.tr('Empty value'), style: context.listCaptionStyle),
                    ]);
                  }),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

class _BodyGraphql extends StatelessWidget {
  const _BodyGraphql({required this.operations, required this.maxHeight, required this.scroll, required this.onCopy});
  final List<CapturedGraphqlOperation> operations;
  final double maxHeight;
  final ScrollController scroll;
  final Future<void> Function([String?]) onCopy;

  @override Widget build(BuildContext context) {
    final mono = _monospace(context);
    final colors = context.colorScheme;
    final badgeStyle = AppTextStyle.caption1.of(context, emphasized: true).copyWith(color: colors.primary);
    final nameStyle = AppTextStyle.footnote.of(context, emphasized: true).copyWith(color: colors.onSurface);
    final sectionStyle = AppTextStyle.caption1.of(context, emphasized: true).copyWith(color: colors.onSurfaceVariant);
    final divider = colors.outlineVariant;
    final batch = operations.length > 1;
    return ConstrainedBox(
      key: const ValueKey('captured-body-graphql'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Scrollbar(
        controller: scroll,
        child: SingleChildScrollView(
          controller: scroll,
          primary: false,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var i = 0; i < operations.length; i++)
              DecoratedBox(
                decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: divider, width: 0.5))),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Builder(builder: (context) {
                    final op = operations[i];
                    final title = op.operationName.isNotEmpty ? op.operationName : context.tr('Anonymous operation');
                    return Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
                      Row(spacing: 8, children: [
                        if (batch) Text('#${i + 1}', style: context.listCaptionStyle),
                        Text(op.operationType.toUpperCase(), style: badgeStyle),
                        Expanded(child: SelectableText(title, style: nameStyle)),
                        GestureDetector(
                          onTap: () => onCopy(op.query),
                          child: GlyphIcon(AppGlyphs.copy, size: 14, color: colors.onSurfaceVariant),
                        ),
                      ]),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: SelectableText(op.query, style: mono),
                      ),
                      if (op.variablesJson != null) ...[
                        Row(spacing: 8, children: [
                          Expanded(child: Text(context.tr('Variables'), style: sectionStyle)),
                          GestureDetector(
                            onTap: () => onCopy(op.variablesJson!),
                            child: GlyphIcon(AppGlyphs.copy, size: 14, color: colors.onSurfaceVariant),
                          ),
                        ]),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: SelectableText(op.variablesJson!, style: mono),
                        ),
                      ],
                      if (op.extensionsJson != null) ...[
                        Row(spacing: 8, children: [
                          Expanded(child: Text(context.tr('Extensions'), style: sectionStyle)),
                          GestureDetector(
                            onTap: () => onCopy(op.extensionsJson!),
                            child: GlyphIcon(AppGlyphs.copy, size: 14, color: colors.onSurfaceVariant),
                          ),
                        ]),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: SelectableText(op.extensionsJson!, style: mono),
                        ),
                      ],
                    ]);
                  }),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

/// Interactive collapsible JSON tree with search filtering, expand/collapse all, and value/path copy.
class _BodyJsonTree extends StatelessWidget {
  const _BodyJsonTree({
    required this.rows,
    required this.activeRowIndex,
    required this.maxHeight,
    required this.scroll,
    required this.onToggle,
    required this.onExpandAll,
    required this.onCollapseAll,
    required this.onCopyValue,
    required this.onCopyPath,
  });

  final List<JsonTreeRow> rows;
  final int? activeRowIndex;
  final double maxHeight;
  final ScrollController scroll;
  final ValueChanged<String> onToggle;
  final VoidCallback onExpandAll;
  final VoidCallback onCollapseAll;
  final ValueChanged<JsonTreeNode> onCopyValue;
  final ValueChanged<JsonTreeNode> onCopyPath;

  Color _valueColor(BuildContext context, JsonNodeKind kind) {
    final colors = context.colorScheme;
    return switch (kind) {
      JsonNodeKind.object || JsonNodeKind.array => colors.onSurfaceVariant,
      JsonNodeKind.string => colors.tertiary,
      JsonNodeKind.number => colors.secondary,
      JsonNodeKind.boolean => colors.error,
      JsonNodeKind.nullValue => colors.onSurfaceVariant,
    };
  }

  @override Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final mono = _monospace(context);
    final keyStyle = mono.copyWith(color: colors.primary, fontWeight: FontWeight.w500);
    final listWidget = rows.isEmpty
      ? Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(context.tr('No search results'), style: context.listSubtitleStyle),
        )
      : Scrollbar(
          controller: scroll,
          child: ListView.builder(
            controller: scroll,
            primary: false,
            shrinkWrap: rows.length <= 30,
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              final node = row.node;
              final isActive = activeRowIndex == index;
              final bg = isActive
                ? colors.primary.withValues(alpha: 0.24)
                : row.matched
                  ? colors.primary.withValues(alpha: 0.10)
                  : null;
              return Container(
                key: ValueKey('json-tree-row-${node.path}'),
                decoration: bg == null ? null : BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: node.isContainer ? () => onToggle(node.path) : () => onCopyValue(node),
                  onLongPress: () => onCopyPath(node),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(4 + node.depth * 14.0, 5, 4, 5),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 6, children: [
                      if (node.isContainer)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: GlyphIcon(
                            row.expanded ? AppGlyphs.chevronDown : AppGlyphs.chevronForward,
                            size: 14,
                            color: colors.onSurfaceVariant,
                          ),
                        )
                      else
                        const SizedBox(width: 14),
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text.rich(
                            TextSpan(children: [
                              TextSpan(text: node.label, style: keyStyle),
                              TextSpan(text: ': ', style: mono.copyWith(color: colors.onSurfaceVariant)),
                              TextSpan(text: node.preview, style: mono.copyWith(color: _valueColor(context, node.kind))),
                            ]),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => onCopyValue(node),
                        child: Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: GlyphIcon(AppGlyphs.copy, size: 14, color: colors.onSurfaceVariant),
                        ),
                      ),
                    ]),
                  ),
                ),
              );
            },
          ),
        );

    return KeyedSubtree(
      key: const ValueKey('captured-body-json-tree'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: [
        Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          TextButton(onPressed: onExpandAll, child: Text(context.tr('Expand all'))),
          TextButton(onPressed: onCollapseAll, child: Text(context.tr('Collapse all'))),
        ]),
        if (rows.length > 30)
          SizedBox(height: maxHeight, child: listWidget)
        else
          ConstrainedBox(constraints: BoxConstraints(maxHeight: maxHeight), child: listWidget),
      ]),
    );
  }
}
