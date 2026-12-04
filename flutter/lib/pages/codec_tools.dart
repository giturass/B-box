import 'package:flutter/services.dart';

import '../common/codec_tools.dart';
import '../widgets.dart';

class CodecToolsPage extends StatefulWidget {
  const CodecToolsPage({
    super.key,
    this.initialTool = CodecTool.base64,
    this.initialInput = '',
    this.initialEncode = false,
  });

  final CodecTool initialTool;
  final String initialInput;
  final bool initialEncode;

  @override
  State<CodecToolsPage> createState() => _CodecToolsPageState();
}

class _CodecToolsPageState extends State<CodecToolsPage> {
  late CodecTool _tool = widget.initialTool;
  late bool _encode = widget.initialEncode;
  late final TextEditingController _input = TextEditingController(text: widget.initialInput);

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (!mounted || text == null || text.isEmpty) return;
    setState(() => _input.text = text);
  }

  Future<void> _copy(String text) async {
    if (text.isEmpty) return;
    final box = context.box;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) box.messages.add(context.tr('Copied'));
  }

  void _swap(CodecResult result) {
    if (result.hasError || result.output.isEmpty) return;
    setState(() {
      _input.text = result.output;
      if (_tool.bidirectional) {
        _encode = !_encode;
      }
    });
  }

  void _fillNow() {
    final seconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    setState(() => _input.text = '$seconds');
  }

  Widget _chip({
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onPressed,
  }) {
    final colors = context.colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: PressSurface(
        key: key,
        shape: AppShape.full,
        fill: selected ? colors.primary : SurfaceLevel.block.colorOf(colors),
        onPressed: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(
            label,
            style: context.listSubtitleStyle.copyWith(
              color: selected ? colors.onPrimary : colors.onSurface,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final result = runCodecTool(_tool, _input.text, encode: _encode);
    final hasInput = _input.text.isNotEmpty;
    final canSwap = !result.hasError && result.output.isNotEmpty && _tool.bidirectional;

    return BoxPage(
      title: 'Codec workbench',
      actions: [
        IconButtonData(
          glyph: AppGlyphs.paste,
          tooltip: context.tr('Paste'),
          onPressed: _paste,
        ),
        if (canSwap)
          IconButtonData(
            glyph: AppGlyphs.swap,
            tooltip: context.tr('Swap input and output'),
            onPressed: () => _swap(result),
          ),
        if (hasInput)
          IconButtonData(
            glyph: AppGlyphs.close,
            tooltip: context.tr('Clear'),
            onPressed: () => setState(() => _input.clear()),
          ),
      ],
      children: [
        Card(
          shape: AppShape.xl,
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final tool in CodecTool.values)
                    _chip(
                      key: ValueKey('codec-tool-${tool.name}'),
                      label: context.tr(tool.label),
                      selected: _tool == tool,
                      onPressed: () => setState(() {
                        _tool = tool;
                        if (!tool.bidirectional) _encode = false;
                      }),
                    ),
                ],
              ),
              if (_tool.bidirectional)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _chip(
                      key: const ValueKey('codec-mode-decode'),
                      label: context.tr(_tool.decodeLabel),
                      selected: !_encode,
                      onPressed: () => setState(() => _encode = false),
                    ),
                    _chip(
                      key: const ValueKey('codec-mode-encode'),
                      label: context.tr(_tool.encodeLabel),
                      selected: _encode,
                      onPressed: () => setState(() => _encode = true),
                    ),
                  ],
                )
              else if (_tool == CodecTool.timestamp)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _chip(
                      key: const ValueKey('codec-timestamp-now'),
                      label: context.tr('Current timestamp'),
                      selected: false,
                      onPressed: _fillNow,
                    ),
                  ],
                ),
            ],
          ),
        ),
        generateSection(
          title: context.tr('Input'),
          items: [
            DecorationListItem(
              title: TextField(
                key: const ValueKey('codec-input'),
                controller: _input,
                minLines: 4,
                maxLines: 10,
                keyboardType: TextInputType.multiline,
                autocorrect: false,
                enableSuggestions: false,
                style: AppTextStyle.body.of(context).copyWith(fontFamily: 'JetBrainsMono', fontSize: 13),
                decoration: InputDecoration.collapsed(
                  border: const NoInputBorder(),
                  hintText: _tool.hint,
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
          ],
        ),
        generateSection(
          title: result.detail.isEmpty
              ? context.tr('Output')
              : '${context.tr('Output')} · ${result.detail}',
          actions: [
            IconButtonData(
              glyph: AppGlyphs.copy,
              tooltip: context.tr('Copy output'),
              onPressed: result.hasError || result.output.isEmpty ? null : () => _copy(result.output),
            ),
          ],
          items: [
            if (result.hasError)
              Padding(
                key: const ValueKey('codec-error'),
                padding: const EdgeInsets.all(16),
                child: Text(
                  context.tr(result.error!),
                  style: context.listSubtitleStyle.copyWith(color: colors.error),
                ),
              )
            else if (result.output.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  context.tr('Enter text above to convert'),
                  style: context.listSubtitleStyle,
                ),
              )
            else
              Padding(
                key: const ValueKey('codec-output'),
                padding: const EdgeInsets.all(16),
                child: SelectableText(
                  result.output,
                  style: AppTextStyle.body.of(context).copyWith(fontFamily: 'JetBrainsMono', fontSize: 13),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
