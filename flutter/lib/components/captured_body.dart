import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/services.dart';
import '../common/body_content.dart';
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
  late final CapturedBodyReader _reader;
  bool _wrap = true, _structured = true, _pageActive = false;
  int _hexColumns = 16;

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
    super.dispose();
  }

  @override void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted && _syncVisibility()) setState(() {});
  }

  bool _syncVisibility() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return _reader.setActive(_pageActive && (lifecycle == null || lifecycle == AppLifecycleState.resumed));
  }

  Future<void> _copy([String? text]) async {
    if (!_reader.current) return;
    try {
      await Clipboard.setData(ClipboardData(text: text ?? _reader.pageText));
      if (_reader.current) context.box.messages.add(context.tr('Copied'));
    } catch (error) {
      if (_reader.current) context.box.report(error);
    }
  }

  void _resetScroll() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (_horizontal.hasClients) _horizontal.jumpTo(0);
    _transform.value = Matrix4.identity();
  }

  bool get _showingStructured => _reader.view == CapturedBodyView.content &&
    _reader.structuredKind != null && (_structured || _reader.content.kind != CapturedBodyKind.text);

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
      : _showingStructured ? _structuredCopyText() : reader.shownText);
  }

  List<IconButtonData> _actions() {
    final reader = _reader, view = reader.view;
    final canToggleStructured = view == CapturedBodyView.content &&
      reader.structuredKind != null && reader.content.kind == CapturedBodyKind.text;
    return [
      if (view == CapturedBodyView.content && reader.canFormatJson && reader.structuredKind != 'graphql') IconButtonData(glyph: AppGlyphs.code,
        tooltip: context.tr(reader.formatted ? 'Show original' : 'Format JSON'), isSelected: reader.formatted,
        onPressed: reader.loading ? null : reader.toggleFormatted),
      if (canToggleStructured) IconButtonData(glyph: AppGlyphs.code,
        tooltip: context.tr(_structured ? 'Show original' : 'Show parsed'), isSelected: _structured,
        onPressed: () { setState(() => _structured = !_structured); _resetScroll(); }),
      if (view == CapturedBodyView.base64 ||
          view == CapturedBodyView.content && !_showingStructured && (reader.hasDerivedPage || reader.content.kind == CapturedBodyKind.text))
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

  Widget _shown(double maxHeight) {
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
    if (_showingStructured) {
      return switch (reader.structuredKind) {
        'form' => _BodyForm(fields: reader.formFields, maxHeight: maxHeight, scroll: _scroll, onCopy: _copy),
        'multipart' => _BodyMultipart(parts: reader.multipartParts, maxHeight: maxHeight, scroll: _scroll, onCopy: _copy),
        'sse' => _BodySse(events: reader.sseEvents, maxHeight: maxHeight, scroll: _scroll, onCopy: _copy),
        'graphql' => _BodyGraphql(operations: reader.graphqlOperations, maxHeight: maxHeight, scroll: _scroll, onCopy: _copy),
        _ => _BodyText(text: reader.shownText, wrap: _wrap, maxHeight: maxHeight, vertical: _scroll, horizontal: _horizontal),
      };
    }
    return _BodyText(text: reader.shownText, wrap: _wrap, maxHeight: maxHeight, vertical: _scroll, horizontal: _horizontal);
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
    final card = Card(shape: AppShape.xl, padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
        Text(_caption(), style: context.listCaptionStyle),
        if ((reader.pageText.isNotEmpty || reader.hasDerived) && readable) SegmentedControl<CapturedBodyView>(
          segments: [
            if (reader.offersContent) (CapturedBodyView.content, context.tr(reader.contentLabel)),
            (CapturedBodyView.hex, context.tr('Hex')), (CapturedBodyView.base64, 'Base64'),
          ], value: reader.view, onChanged: reader.select,
        ),
        ..._notes(),
        if (readable) _shown(MediaQuery.sizeOf(context).height * .7)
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
  const _BodyText({required this.text, required this.wrap, required this.maxHeight, required this.vertical, required this.horizontal});
  final String text;
  final bool wrap;
  final double maxHeight;
  final ScrollController vertical, horizontal;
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

  @override Widget build(BuildContext context) {
    final style = _monospace(context), scaler = MediaQuery.textScalerOf(context);
    final wrap = widget.wrap;
    return LayoutBuilder(builder: (context, constraints) {
      var width = constraints.maxWidth;
      if (!wrap) width = math.max(width, _measure(style, scaler));
      Widget child = SizedBox(width: width, child: Directionality(textDirection: TextDirection.ltr, child: SelectableText(widget.text,
        key: const ValueKey('captured-body-text'), style: style)));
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
