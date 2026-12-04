import 'dart:async';
import 'dart:math' as math;

import '../widgets.dart';
import '../common/capture_page.dart';
import '../common/request_diff.dart';
import 'requests.dart';

const _monospace = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, height: 1.5);
const _diffContextLines = 2;

/// Selects a second captured HTTP request to compare against [excludeId].
class RequestComparePickerPage extends StatefulWidget {
  const RequestComparePickerPage({super.key, required this.excludeId});
  final String excludeId;
  @override State<RequestComparePickerPage> createState() => _RequestComparePickerPageState();
}

class _RequestComparePickerPageState extends State<RequestComparePickerPage> {
  List<Json>? _items;
  Object? _error;
  bool _loading = true;
  int? _session;

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    final box = context.box;
    if (_session == null) {
      _session = box.sessionRevision;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final box = context.box;
    if (box.remote) {
      if (mounted) setState(() { _loading = false; _items = const []; });
      return;
    }
    setState(() { _loading = true; _error = null; });
    try {
      final result = await loadCapturePage(
        box,
        const {'query': '', 'filter': 'Captured', 'sort': 'Created', 'limit': 100, 'parents': <String, String>{}},
        null,
      );
      if (!mounted || box.remote || _session != box.sessionRevision) return;
      final page = json(result['page']);
      final all = rows(page['items']);
      final candidates = all.where((item) {
        final id = item['id']?.toString() ?? '';
        if (id.isEmpty || id == widget.excludeId) return false;
        if (item['domainOnly'] == true || item['rawTCP'] == true) return false;
        final protocol = item['protocol']?.toString() ?? '';
        return protocol.startsWith('HTTP/');
      }).toList();
      setState(() { _items = candidates; _loading = false; });
    } catch (failure) {
      if (mounted) setState(() { _error = failure; _loading = false; });
    }
  }

  String _titleOf(Json item) {
    final method = (item['method'] as String? ?? '').trim();
    final url = (item['url'] as String? ?? '').trim();
    final uri = Uri.tryParse(url);
    final label = uri != null && uri.host.isNotEmpty
        ? '${uri.host}${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}'
        : url;
    return method.isEmpty ? label : '$method $label';
  }

  String _subtitleOf(Json item) {
    final parts = <String>[];
    final status = (item['status'] as num?)?.toInt() ?? 0;
    if (status > 0) parts.add('$status');
    final duration = (item['durationMs'] as num?)?.toDouble();
    if (duration != null && duration >= 0) {
      parts.add(duration >= 1000 ? '${(duration / 1000).toStringAsFixed(2)} s' : '${duration.round()} ms');
    }
    final error = (item['error'] as String? ?? '').trim();
    if (error.isNotEmpty) parts.add(error);
    return parts.join(' · ');
  }

  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.connections);
    if (box.remote) {
      return const BoxPage(
        title: 'Compare with',
        children: [EmptyState('HTTP debugging is only available for the local service')],
      );
    }
    if (_session != box.sessionRevision) {
      return const BoxPage(
        title: 'Compare with',
        children: [EmptyState('Session changed; reopen this activity from the current list')],
      );
    }
    final items = _items ?? const <Json>[];
    return BoxPage(
      title: 'Compare with',
      loading: _loading,
      actions: [
        IconButtonData(glyph: AppGlyphs.refresh, tooltip: context.tr('Refresh'), onPressed: _loading ? null : _load),
      ],
      children: [
        if (_error != null) ErrorState(_error!, retry: _load)
        else if (_loading && _items == null) const Center(child: Padding(padding: EdgeInsets.all(24), child: ActivityIndicator()))
        else if (items.isEmpty) const EmptyState('No other captured HTTP requests to compare')
        else generateSection(
          items: [
            for (final item in items)
              ListItem(
                key: ValueKey('diff-pick-${item['id']}'),
                title: Text(_titleOf(item), maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(_subtitleOf(item), maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: const GlyphIcon(AppGlyphs.chevronForward, size: 18),
                onTap: () => Navigator.pop(context, item['id']?.toString()),
              ),
          ],
        ),
      ],
    );
  }
}

/// Side-by-side/unified diff viewer comparing two captured HTTP exchanges.
class RequestDiffPage extends StatefulWidget {
  const RequestDiffPage({super.key, required this.leftId, required this.rightId});
  final String leftId;
  final String rightId;
  @override State<RequestDiffPage> createState() => _RequestDiffPageState();
}

class _RequestDiffPageState extends State<RequestDiffPage> {
  late String _leftId = widget.leftId;
  late String _rightId = widget.rightId;
  Json? _left;
  Json? _right;
  Object? _error;
  bool _loading = true;
  bool _changesOnly = false;
  bool _prettyJson = true;
  String _section = 'Overview';
  int? _session;

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    final box = context.box;
    if (_session == null) {
      _session = box.sessionRevision;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final box = context.box;
    if (box.remote) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    setState(() { _loading = true; _error = null; });
    try {
      final results = await Future.wait([
        box.call('capture.detail', {'id': _leftId}),
        box.call('capture.detail', {'id': _rightId}),
      ]);
      if (!mounted || box.remote || _session != box.sessionRevision) return;
      setState(() {
        _left = json(results[0]);
        _right = json(results[1]);
        _loading = false;
      });
    } catch (failure) {
      if (mounted) setState(() { _error = failure; _loading = false; });
    }
  }

  void _swap() => setState(() {
    final nextLeftId = _rightId;
    _rightId = _leftId;
    _leftId = nextLeftId;
    final nextLeft = _right;
    _right = _left;
    _left = nextLeft;
  });

  String _summaryLine(Json detail) {
    final req = json(detail['request']);
    final res = json(detail['response']);
    final method = (req['method'] as String? ?? '').trim();
    final status = (res['status'] as num?)?.toInt() ?? 0;
    final url = (req['url'] as String? ?? '').trim();
    final uri = Uri.tryParse(url);
    final endpoint = uri != null && uri.host.isNotEmpty
        ? '${uri.host}${uri.path.isEmpty ? '/' : uri.path}'
        : url;
    final prefix = [if (method.isNotEmpty) method, if (status > 0) '$status'].join(' ');
    return prefix.isEmpty ? endpoint : '$prefix · $endpoint';
  }

  Widget _sectionChip(BuildContext context, String option) {
    final colors = context.colorScheme;
    final selected = _section == option;
    return Semantics(
      selected: selected,
      button: true,
      child: PressSurface(
        key: ValueKey('diff-section-$option'),
        shape: AppShape.full,
        fill: selected ? colors.primary : context.raisedSurfaceLevel.colorOf(colors),
        onPressed: () => setState(() => _section = option),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Text(
            context.tr(option),
            style: context.listSubtitleStyle.copyWith(color: selected ? colors.onPrimary : colors.onSurface),
          ),
        ),
      ),
    );
  }

  Widget _headerCard(BuildContext context, Json left, Json right) {
    final colors = context.colorScheme;
    Widget badge(String tag, Color bg, Color fg, String summary) => Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        DecoratedBox(
          decoration: ShapeDecoration(color: bg, shape: AppShape.full),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: Text(tag, style: context.listCaptionStyle.copyWith(color: fg, fontWeight: FontWeight.w600)),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.listSubtitleStyle)),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DecoratedBox(
        decoration: ShapeDecoration(color: SurfaceLevel.block.colorOf(colors), shape: AppShape.md),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              badge('A', colors.error.withValues(alpha: 0.16), colors.error, _summaryLine(left)),
              const SizedBox(height: 6),
              badge('B', colors.primary.withValues(alpha: 0.16), colors.primary, _summaryLine(right)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _overviewSection(BuildContext context, Json left, Json right) {
    final all = computeOverviewDiff(left, right);
    final shown = _changesOnly ? all.where((row) => row.kind != DiffKind.unchanged).toList() : all;
    if (shown.isEmpty) {
      return EmptyState(_changesOnly ? 'No differences in overview' : 'No details available');
    }
    final colors = context.colorScheme;
    return generateSection(
      title: context.tr('Overview'),
      items: [
        for (final row in shown)
          ListItem(
            key: ValueKey('diff-overview-${row.label}'),
            title: Text(context.tr(row.label)),
            subtitle: row.kind == DiffKind.unchanged
                ? Text(row.left, style: _monospace)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (row.left.isNotEmpty)
                        Text('A: ${row.left}', style: _monospace.copyWith(color: colors.error)),
                      if (row.right.isNotEmpty)
                        Text('B: ${row.right}', style: _monospace.copyWith(color: colors.primary)),
                    ],
                  ),
          ),
      ],
    );
  }

  Widget _messageDiffSection(BuildContext context, Json left, Json right, {required bool response}) {
    final msgKey = response ? 'response' : 'request';
    final previewKey = response ? 'responsePreview' : 'requestPreview';
    final leftMsg = json(left[msgKey]), rightMsg = json(right[msgKey]);
    final leftHeaders = rows(leftMsg['headers']), rightHeaders = rows(rightMsg['headers']);
    final allHeaders = computeHeaderDiff(leftHeaders, rightHeaders);
    final shownHeaders = _changesOnly ? allHeaders.where((h) => h.kind != DiffKind.unchanged).toList() : allHeaders;
    final changedHeaderCount = allHeaders.where((h) => h.kind != DiffKind.unchanged).length;
    final colors = context.colorScheme;

    final leftPreview = json(left[previewKey]), rightPreview = json(right[previewKey]);
    final leftEnc = leftPreview['encoding'] as String? ?? '';
    final rightEnc = rightPreview['encoding'] as String? ?? '';
    final leftBinary = leftEnc.isNotEmpty && leftEnc != 'text';
    final rightBinary = rightEnc.isNotEmpty && rightEnc != 'text';

    Widget bodyWidget;
    if (leftBinary || rightBinary) {
      final leftSize = (leftMsg['bodyBytes'] as num?)?.toInt() ?? (leftMsg['capturedBytes'] as num?)?.toInt() ?? 0;
      final rightSize = (rightMsg['bodyBytes'] as num?)?.toInt() ?? (rightMsg['capturedBytes'] as num?)?.toInt() ?? 0;
      bodyWidget = generateSection(
        title: context.tr('Body'),
        items: [
          ListItem(
            title: Text(context.tr('Binary body')),
            subtitle: Text('A: $leftSize B · B: $rightSize B'),
          ),
        ],
      );
    } else {
      final leftRaw = leftEnc == 'text' ? (leftPreview['text'] as String? ?? '') : '';
      final rightRaw = rightEnc == 'text' ? (rightPreview['text'] as String? ?? '') : '';
      if (leftRaw.isEmpty && rightRaw.isEmpty) {
        bodyWidget = generateSection(
          title: context.tr('Body'),
          items: [ListItem(title: Text(context.tr('No body')))],
        );
      } else {
        final leftFmt = formatBodyForDiff(leftRaw, prettyJson: _prettyJson);
        final rightFmt = formatBodyForDiff(rightRaw, prettyJson: _prettyJson);
        final diff = computeTextLineDiff(leftFmt, rightFmt);
        final visibleLines = _changesOnly ? _filterContextLines(diff.lines) : diff.lines;
        final badgeText = diff.hasChanges ? '+${diff.addedCount} / -${diff.removedCount}' : context.tr('Identical');
        bodyWidget = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
              child: Row(
                children: [
                  Expanded(child: Text(context.tr('Body'), style: context.listSubtitleStyle)),
                  Text(badgeText, style: context.listCaptionStyle.copyWith(
                    color: diff.hasChanges ? colors.primary : colors.onSurfaceVariant,
                  )),
                ],
              ),
            ),
            if (!diff.hasChanges && _changesOnly)
              generateSection(items: [ListItem(title: Text(context.tr('Identical')))])
            else
              DecoratedBox(
                key: ValueKey('diff-body-${response ? 'response' : 'request'}'),
                decoration: ShapeDecoration(color: SurfaceLevel.block.colorOf(colors), shape: AppShape.md),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final line in visibleLines) _diffLineRow(context, line),
                    ],
                  ),
                ),
              ),
            if (diff.truncated)
              ListFooter(text: context.tr('Large body diff was truncated for readability.')),
          ],
        );
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (shownHeaders.isEmpty)
          generateSection(
            title: '${context.tr('Headers')} ($changedHeaderCount)',
            items: [ListItem(title: Text(context.tr(_changesOnly ? 'No header differences' : 'No headers')))],
          )
        else
          generateSection(
            title: '${context.tr('Headers')} ($changedHeaderCount ${context.tr('changed')})',
            items: [
              for (final header in shownHeaders)
                ListItem(
                  key: ValueKey('diff-header-${response ? 'res' : 'req'}-${header.name.toLowerCase()}'),
                  title: Text(header.name),
                  subtitle: switch (header.kind) {
                    DiffKind.unchanged => Text(header.left, style: _monospace),
                    DiffKind.added => Text('+ ${header.right}', style: _monospace.copyWith(color: colors.primary)),
                    DiffKind.removed => Text('- ${header.left}', style: _monospace.copyWith(color: colors.error)),
                    DiffKind.changed => Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('- ${header.left}', style: _monospace.copyWith(color: colors.error)),
                          Text('+ ${header.right}', style: _monospace.copyWith(color: colors.primary)),
                        ],
                      ),
                  },
                ),
            ],
          ),
        bodyWidget,
      ],
    );
  }

  List<LineDiffRow> _filterContextLines(List<LineDiffRow> lines) {
    final keep = List<bool>.filled(lines.length, false);
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].kind != LineDiffKind.equal) {
        final start = math.max(0, i - _diffContextLines);
        final end = math.min(lines.length - 1, i + _diffContextLines);
        for (var j = start; j <= end; j++) {
          keep[j] = true;
        }
      }
    }
    return [for (var i = 0; i < lines.length; i++) if (keep[i]) lines[i]];
  }

  Widget _diffLineRow(BuildContext context, LineDiffRow line) {
    final colors = context.colorScheme;
    final (prefix, bg, fg) = switch (line.kind) {
      LineDiffKind.added => ('+', colors.primary.withValues(alpha: 0.14), colors.primary),
      LineDiffKind.removed => ('-', colors.error.withValues(alpha: 0.14), colors.error),
      LineDiffKind.equal => (' ', const Color(0x00000000), colors.onSurface),
    };
    return DecoratedBox(
      decoration: BoxDecoration(color: bg),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
        child: Text(
          '$prefix ${line.text}',
          style: _monospace.copyWith(color: fg),
        ),
      ),
    );
  }

  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.connections);
    if (box.remote) {
      return const BoxPage(
        title: 'Compare requests',
        children: [EmptyState('HTTP debugging is only available for the local service')],
      );
    }
    if (_session != box.sessionRevision) {
      return const BoxPage(
        title: 'Compare requests',
        children: [EmptyState('Session changed; reopen this activity from the current list')],
      );
    }
    final ready = _left != null && _right != null;
    return BoxPage(
      title: 'Compare requests',
      loading: _loading,
      actions: [
        IconButtonData(
          glyph: AppGlyphs.swap,
          tooltip: context.tr('Swap A and B'),
          onPressed: ready ? _swap : null,
        ),
      ],
      menuItems: [
        PopupMenuItem(
          glyph: AppGlyphs.filter,
          label: context.tr('Show changes only'),
          checked: _changesOnly,
          onPressed: () => setState(() => _changesOnly = !_changesOnly),
        ),
        PopupMenuItem(
          glyph: AppGlyphs.code,
          label: context.tr('Pretty-print JSON'),
          checked: _prettyJson,
          onPressed: () => setState(() => _prettyJson = !_prettyJson),
        ),
        PopupMenuItem(
          glyph: AppGlyphs.openExternal,
          label: context.tr('Open request A'),
          onPressed: ready ? () => openPage(context, RequestDetailPage(id: _leftId)) : null,
        ),
        PopupMenuItem(
          glyph: AppGlyphs.openExternal,
          label: context.tr('Open request B'),
          onPressed: ready ? () => openPage(context, RequestDetailPage(id: _rightId)) : null,
        ),
      ],
      children: [
        if (_error != null) ErrorState(_error!, retry: _load)
        else if (!ready) const Center(child: Padding(padding: EdgeInsets.all(24), child: ActivityIndicator()))
        else ...[
          _headerCard(context, _left!, _right!),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final section in const ['Overview', 'Request', 'Response']) _sectionChip(context, section),
              ],
            ),
          ),
          if (_section == 'Overview') _overviewSection(context, _left!, _right!)
          else _messageDiffSection(context, _left!, _right!, response: _section == 'Response'),
        ],
      ],
    );
  }
}
