import '../widgets.dart';
import '../components/record.dart';
import '../components/data_subscription.dart';

class LogsPage extends StatefulWidget {
  const LogsPage({super.key});
  @override State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  String _query = '', _level = 'Default';
  late final _keywords = RecordKeywords()..addListener(_keywordsChanged);
  void _keywordsChanged() => setState(() {});
  static const _priorities = {
    'panic': 0, 'fatal': 1, 'error': 2, 'warn': 3, 'warning': 3,
    'info': 4, 'debug': 5, 'trace': 6,
  };
  List<Json>? _paused;
  // Records keep their identity between updates, so each is lowered once however often the list is filtered.
  static final _searchText = Expando<String>();
  List<Json>? _filteredFrom, _filtered;
  String? _filteredBy;

  /// The records of [source] that match; kept until the list, the words or the level change.
  List<Json> _filter(List<Json> source, String query, String? defaultLevel) {
    final by = '$_level\n$defaultLevel\n$query';
    if (identical(source, _filteredFrom) && by == _filteredBy) return _filtered!;
    final words = query.split(RegExp(r'\s+'));
    _filteredFrom = source;
    _filteredBy = by;
    return _filtered = source.where((item) => _matchesLevel(item, defaultLevel) &&
      words.every((_searchText[item] ??= '${item['level']} ${item['message']}'.toLowerCase()).contains)).toList();
  }
  late final _scroll = ScrollController(initialScrollOffset: double.maxFinite);
  late final _physics = FollowEndScrollPhysics(isFollowing: () => _paused == null);
  @override void dispose() { _keywords.dispose(); _scroll.dispose(); super.dispose(); }

  void _pause() {
    if (_paused == null && context.box.logs.isNotEmpty) setState(() => _paused = List.of(context.box.logs));
  }

  void _resume() {
    if (_paused != null) setState(() => _paused = null);
  }

  bool _matchesLevel(Json item, String? defaultLevel) {
    final level = item['level'].toString().toLowerCase();
    if (_level == 'Default') {
      final threshold = _priorities[defaultLevel?.toLowerCase()];
      // Before the core reports its level, keep received records available.
      if (threshold == null) return true;
      final priority = _priorities[level];
      return priority != null && priority <= threshold;
    }
    return _level == 'All' || level == _level.toLowerCase();
  }

  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.logs);
    final query = _keywords.queryWith(_query);
    final records = _paused ?? box.logs;
    final logs = _filter(records, query.toLowerCase().trim(), box.defaultLogLevel);
    return BoxDataSubscription(data: BoxData.logs, child: Scaffold(
      title: context.tr('Logs'),
      keywords: _keywords,
      searchState: AppBarSearchState(onSearch: (query) => setState(() => _query = query)),
      iconActions: [IconButtonData(glyph: AppGlyphs.export, tooltip: context.tr('Export'), onPressed: logs.isEmpty ? null : () => box.act('document.save', {
        'name': 'B-box.log', 'content': logs.map((line) => '${recordTime(line['receivedAt'])} [${line['level']}] ${line['message']}').join('\n'),
      }))],
      menuItems: [
        PopupMenuItem(glyph: _paused == null ? AppGlyphs.playPause(1) : AppGlyphs.playPause(0),
          label: context.tr(_paused == null ? 'Pause' : 'Resume'), onPressed: records.isEmpty ? null : _paused == null ? _pause : _resume),
        PopupMenuItem(glyph: AppGlyphs.delete, label: context.tr('Clear'), onPressed: records.isEmpty ? null : () async {
          if (await box.act('logs.clear') && mounted) setState(() => _paused = null);
        }),
        for (final level in ['Default', 'All', 'Trace', 'Debug', 'Info', 'Warn', 'Error', 'Fatal', 'Panic'])
          PopupMenuItem(label: level == 'Default'
              ? '${context.tr('Follow configuration')}${box.defaultLogLevel == null ? '' : ' (${context.tr(box.defaultLogLevel!)})'}'
              : context.tr(level), checked: _level == level,
            section: level == 'Default' ? PopupMenuSection(title: context.tr('Log level')) : null,
            onPressed: () => setState(() => _level = level)),
      ],
      body: NullStatusSwitcher(
        isEmpty: logs.isEmpty, isSearching: query.trim().isNotEmpty || !['Default', 'All'].contains(_level),
        nullStatus: NullStatus(label: context.tr('No logs'), illustration: NullStatusIllustration.logs),
        child: logs.isEmpty ? const SizedBox.shrink() : Align(
          alignment: Alignment.topCenter,
          child: FloatingScrollbar(
            controller: _scroll,
            hintBuilder: (fraction) => recordTime(logs[(fraction * (logs.length - 1)).round()]['receivedAt']),
            child: ScrollToEndBox(
              controller: _scroll, enable: _paused == null,
              onCancelToEnd: _pause, onResumeToEnd: _resume,
              child: PrismListView(
                controller: _scroll, physics: _physics, reverse: true, shrinkWrap: true,
                anchorAtEnd: true,
                padding: EdgeInsets.only(top: context.contentTopPadding, bottom: 16 + context.bottomInset),
                estimatedItemExtent: 100,
                gap: recordListGap,
                itemCount: logs.length,
                itemBuilder: (context, index) {
                  final log = logs[index];
                  final level = log['level'].toString().toLowerCase();
                  final tone = ['error', 'fatal', 'panic'].contains(level) ? RecordTone.error
                      : ['warn', 'warning'].contains(level) ? RecordTone.warning : RecordTone.neutral;
                  return RecordListItem(
                    key: ValueKey(log['id']), onTap: () {},
                    header: RecordHeader(children: [
                      if ((log['receivedAt'] as num? ?? 0) > 0) RecordTimestamp(recordTime(log['receivedAt'])),
                      RecordLabel(label: level, tone: tone, onPressed: () => _keywords.add(level)),
                    ]),
                    body: SelectableText(log['message'].toString(), style: RecordTextStyles.of(context).primary),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    ));
  }
}
