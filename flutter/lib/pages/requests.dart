import 'dart:async' show unawaited;
import 'dart:convert' show base64, utf8;
import 'dart:math' as math;
import 'package:flutter/services.dart';
import '../widgets.dart';
import '../common/http_message.dart';
import '../common/network_activity.dart';
import '../common/capture_page.dart';
import '../common/diagnostic_target.dart';
import '../common/request_codegen.dart';
import '../common/request_collection.dart';
import '../common/stream_messages.dart';
import '../common/tls_inspector.dart';
import '../components/capture_poll.dart';
import '../components/captured_body.dart';
import '../components/connection_record.dart';
import '../components/data_subscription.dart';
import '../components/form.dart';
import '../components/record.dart';
import 'access.dart';
import 'breakpoints.dart';
import 'codec_tools.dart';
import 'dns_lookup.dart';
import 'endpoint_probe.dart';
import 'request_collection.dart';
import 'request_diff.dart';
import 'request_throttle.dart';
import 'request_replay.dart';
import 'request_rule_actions.dart';
import 'request_settings.dart';
import 'route_match.dart';
import 'route_rule_actions.dart';
import 'stream_injection.dart';

const _pageSize = 50;

bool _isStreamProtocol(dynamic protocol) => const ['TCP', 'TLS/TCP', 'WebSocket'].contains(protocol);
String _directionLabel(String direction) => direction == 'server' ? 'Server to client' : 'Client to server';

class RequestsPage extends StatefulWidget {
  const RequestsPage({super.key});
  @override State<RequestsPage> createState() => _RequestsPageState();
}

/// What one build of the activity list shows.
class _Activity {
  const _Activity({required this.box, required this.session, required this.snapshot, required this.page,
    required this.capturing, required this.error, required this.refresh, required this.query, required this.filter,
    required this.entries, required this.hasMore});
  final BoxController box;
  final int session;
  /// The latest capture reply. A remote session has none, and a local one has none before the first reply.
  final Json? snapshot;
  final Json page;
  final bool capturing;
  final Object? error;
  final VoidCallback? refresh;
  final String query, filter;
  final List<ActivityEntry> entries;
  final bool hasMore;

  bool get loaded => snapshot != null;
}

/// One activity row nested inside an expanded host group.
class _GroupedRow {
  const _GroupedRow({required this.group, required this.entry, required this.position});
  final HostActivityGroup group;
  final ActivityEntry entry;
  final ItemPosition position;
}

class _RequestsPageState extends State<RequestsPage> {
  final _list = ActivityList();
  late final _keywords = RecordKeywords()..addListener(_restart);
  String _query = '', _filter = 'All', _sort = 'Created';
  RequestFilters _filters = const RequestFilters();
  int _limit = _pageSize, _revision = 0;
  bool _busy = false, _groupByHost = false;
  final Set<String> _collapsedHosts = {};

  // A different search, filter or order starts again from the first page.
  void _restart([VoidCallback? change]) => setState(() { change?.call(); _limit = _pageSize; });
  @override void dispose() { _keywords.dispose(); super.dispose(); }

  String _effectiveQuery(BoxController box) {
    final base = _keywords.queryWith(_query);
    return box.remote ? base : _filters.combineWith(base);
  }

  List<String> _observedPackages(_Activity view) {
    final seen = <String>{};
    void addList(dynamic raw) {
      if (raw is! List) return;
      for (final item in raw) {
        final pkg = item?.toString().trim() ?? '';
        if (pkg.isNotEmpty) seen.add(pkg);
      }
    }
    for (final entry in view.entries) {
      addList(entry.capture?['packages']);
      addList(json(entry.connection?['process'])['packages']);
    }
    for (final conn in view.box.connections) {
      addList(json(conn['process'])['packages']);
    }
    return seen.toList();
  }

  Future<void> _openFilters(List<String> observedPackages) async {
    final next = await openForm<RequestFilters>(
      context,
      _RequestFiltersPage(initial: _filters, observedPackages: observedPackages),
    );
    if (mounted && next != null) _restart(() => _filters = next);
  }

  Map<String, String> _parents(BoxController box, String query) =>
      _list.parents(box.connections, includeText: query.trim().isNotEmpty);

  Future<void> _act(String method, [Json arguments = const {}]) async {
    final box = context.box;
    if (_busy || box.remote) return;
    setState(() => _busy = true);
    await box.act(method, arguments);
    if (mounted) setState(() { _busy = false; _revision++; });
  }

  Future<void> _closeAll() async {
    final box = context.box;
    final session = box.sessionRevision;
    if (await confirm(context, 'Close all active connections?', action: 'Close') &&
        mounted && session == box.sessionRevision && box.running) await box.act('connections.closeAll');
  }

  Future<void> _breakpoints() async {
    await openPage(context, const BreakpointsPage());
    if (mounted) setState(() => _revision++);
  }

  Future<void> _throttle() async {
    await openPage(context, const RequestThrottlePage());
    if (mounted) setState(() => _revision++);
  }

  Future<void> _settings() async {
    final box = context.box, session = context.box.sessionRevision;
    setState(() => _busy = true);
    try {
      final source = json(await box.call('capture.settings'));
      if (mounted && !box.remote && session == box.sessionRevision) {
        await openPage(context, RequestSettingsPage(initial: json(source['config']), source: source));
      }
    } catch (error) { if (mounted) box.messages.add(BoxController.describe(error)); }
    finally { if (mounted) setState(() { _busy = false; _revision++; }); }
  }

  Future<void> _exportHar(_Activity view) async {
    if (view.box.remote || view.session != view.box.sessionRevision) return;
    await _act('capture.export', {'format': 'har', 'selection': {
      'query': view.query, 'filter': view.filter, 'sort': _sort, 'parents': _parents(view.box, view.query),
    }});
  }

  Future<void> _clearCaptures(_Activity view) async {
    if (await confirm(context, 'Clear captured requests?', action: 'Clear') &&
        mounted && !view.box.remote && view.session == view.box.sessionRevision) await _act('capture.clear');
  }

  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.connections);
    final query = _effectiveQuery(box);
    return BoxDataSubscription(data: BoxData.connections, child: box.remote
      ? _buildList(context, null, null, null)
      : CapturePoll(method: 'capture.query', load: loadCapturePage, identity: (query, _filter, _sort),
          arguments: {'query': query, 'filter': _filter, 'sort': _sort, 'limit': _limit, 'parents': _parents(box, query)},
          revision: _revision, builder: _buildList));
  }

  Widget _buildList(BuildContext context, Json? snapshot, Object? error, VoidCallback? refresh) {
    final box = context.watchBox(BoxAspect.connections);
    final page = json(snapshot?['page']);
    final query = _effectiveQuery(box);
    // A remote session has no captures to filter by.
    final filter = box.remote && _filter == 'Captured' ? 'All' : _filter;
    // The backend selects a bounded capture window and reports all matching
    // parent IDs; merging its first N captures yields the first N activity rows.
    final matches = _list.select(box.connections, box.remote ? const [] : page['items'] as List<Json>? ?? const [],
      query: query, filter: filter, sort: _sort,
      represented: (page['represented'] as List? ?? const []).cast<String>().toSet());
    final view = _Activity(box: box, session: box.sessionRevision, snapshot: snapshot, page: page,
      capturing: json(snapshot?['state'])['active'] == true, error: error, refresh: refresh, query: query, filter: filter,
      entries: matches.take(_limit).toList(), hasMore: matches.length > _limit || page['hasMore'] == true);
    return Scaffold(
      title: context.tr('Connections and requests'), isLoading: _busy, keywords: _keywords,
      searchState: AppBarSearchState(onSearch: (query) => _restart(() => _query = query)),
      iconActions: [
        if (refresh != null) IconButtonData(glyph: AppGlyphs.refresh, tooltip: context.tr('Refresh'), onPressed: refresh),
      ],
      menuItems: _menuItems(context, view),
      body: Builder(builder: (context) {
        final inset = context.appBarInset, gap = context.contentTopPadding - inset;
        final grouped = _groupByHost ? _flattenGroups(groupActivityByHost(view.entries)) : null;
        final bodyCount = grouped?.length ?? view.entries.length;
        return Padding(padding: EdgeInsets.only(top: inset), child: ListView.builder(
          padding: EdgeInsets.only(top: gap > 0 ? gap : 0, bottom: 24 + context.bottomInset),
          // The header and the footer surround the entries.
          itemCount: bodyCount + 2,
          itemBuilder: (context, index) {
            if (index == 0) return _header(context, view);
            if (index <= bodyCount) {
              if (grouped != null) {
                final item = grouped[index - 1];
                if (item is HostActivityGroup) return _hostGroupHeader(context, item);
                final groupedRow = item as _GroupedRow;
                return ItemPositionProvider(
                  position: groupedRow.position,
                  child: _row(
                    context,
                    view,
                    groupedRow.entry,
                    groupedHost: groupedRow.group.host,
                    groupPosition: groupedRow.position,
                  ),
                );
              }
              return _row(context, view, view.entries[index - 1]);
            }
            if (!view.hasMore) return const SizedBox.shrink();
            return TextButton(onPressed: () => setState(() => _limit += _pageSize), child: Text(context.tr('Show more')));
          },
        ));
      }),
    );
  }

  List<PopupMenuItem> _menuItems(BuildContext context, _Activity view) => [
    PopupMenuItem(glyph: AppGlyphs.sort, label: context.tr('Sort'),
      subtitle: _groupByHost ? '${context.tr(_sort)} · ${context.tr('Group by host')}' : context.tr(_sort),
      subItems: [
        for (final sort in ['Created', 'Duration', 'Status', 'Speed', 'Upload', 'Download'])
          PopupMenuItem(label: context.tr(sort), checked: sort == _sort, onPressed: () => _restart(() => _sort = sort)),
        PopupMenuItem(glyph: AppGlyphs.dns, label: context.tr('Group by host'), checked: _groupByHost,
          onPressed: () => setState(() => _groupByHost = !_groupByHost)),
      ]),
    PopupMenuItem(glyph: AppGlyphs.clearAll, label: context.tr('Close all connections'),
      onPressed: view.box.running ? _closeAll : null),
    if (!view.box.remote) ...[
      PopupMenuItem(glyph: AppGlyphs.sliders, label: context.tr('Capture settings'),
        onPressed: _busy || view.capturing || !view.loaded ? null : _settings),
      PopupMenuItem(glyph: AppGlyphs.playPause(1), label: context.tr('Breakpoints'), onPressed: _breakpoints),
      PopupMenuItem(glyph: AppGlyphs.arrowDown, label: context.tr('Export HAR'),
        onPressed: _busy || (view.page['harCount'] as num? ?? 0) == 0 ? null : () => _exportHar(view)),
      PopupMenuItem(glyph: AppGlyphs.delete, label: context.tr('Clear captured requests'),
        onPressed: _busy || !view.loaded ? null : () => _clearCaptures(view)),
    ],
  ];

  Widget _header(BuildContext context, _Activity view) {
    final remote = view.box.remote;
    final segments = [
      for (final option in ['All', 'Active', if (!remote) 'Captured', 'Finished'])
        (option, context.tr(option)),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 12),
            child: Row(
              spacing: 8,
              children: [
                Expanded(
                  child: SegmentedControl<String>(
                    key: const ValueKey('activity-filter-control'),
                    segments: segments,
                    value: view.filter,
                    onChanged: (option) => _restart(() => _filter = option),
                  ),
                ),
                if (!remote) _structuredFiltersButton(context, view),
              ],
            ),
          ),
          if (!remote && !_filters.isEmpty) _activeFilterChips(context),
          if (remote) Padding(padding: const EdgeInsets.only(bottom: 12),
            child: Text(context.tr('HTTP debugging is only available for the local service'), style: context.listSubtitleStyle))
          else ..._captureStatus(context, view),
          if ((remote || view.loaded) && view.entries.isEmpty) _emptyState(view),
        ],
      ),
    );
  }

  Widget _structuredFiltersButton(BuildContext context, _Activity view) {
    final colors = context.colorScheme;
    final active = !_filters.isEmpty;
    final label = active ? '${context.tr('Filters')} (${_filters.count})' : context.tr('Filters');
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: active,
        label: label,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            PressSurface(
              key: const ValueKey('activity-structured-filters'),
              shape: AppShape.circle,
              fill: active ? colors.primary : context.raisedSurfaceLevel.colorOf(colors),
              onPressed: () => _openFilters(_observedPackages(view)),
              child: SizedBox.square(
                dimension: viewSwitcherHeight,
                child: Center(
                  child: GlyphIcon(
                    AppGlyphs.sliders,
                    size: 20,
                    color: active ? colors.onPrimary : colors.onSurface,
                  ),
                ),
              ),
            ),
            if (active)
              PositionedDirectional(
                top: -2,
                end: -2,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('activity-structured-filters-badge'),
                    decoration: BoxDecoration(
                      color: colors.errorFill,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: SurfaceLevel.page.colorOf(colors),
                        width: 2,
                      ),
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Center(
                          child: Text(
                            '${_filters.count}',
                            style: AppTextStyle.caption2.of(context, emphasized: true).toTabular.copyWith(
                              color: colors.onErrorFill,
                              height: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _activeFilterChips(BuildContext context) {
    final colors = context.colorScheme;
    Widget chip(String key, String label, VoidCallback onRemove) => Chip(
      key: ValueKey('active-filter-$key'),
      label: label,
      onDeleted: onRemove,
    );
    return Padding(padding: const EdgeInsets.only(bottom: 12), child: Wrap(spacing: 8, runSpacing: 8, children: [
      if (_filters.method != null) chip('method', '${context.tr('Method')}: ${_filters.method}',
        () => _restart(() => _filters = _filters.copyWith(method: () => null))),
      if (_filters.status != null) chip('status',
        '${context.tr('Status')}: ${_filters.status == 'err' ? context.tr('Error') : _filters.status}',
        () => _restart(() => _filters = _filters.copyWith(status: () => null))),
      if (_filters.type != null) chip('type', '${context.tr('Type')}: ${_filters.type!.toUpperCase()}',
        () => _restart(() => _filters = _filters.copyWith(type: () => null))),
      if (_filters.minMs != null) chip('min-ms', '>= ${_filters.minMs} ms',
        () => _restart(() => _filters = _filters.copyWith(minMs: () => null))),
      if (_filters.app.trim().isNotEmpty) chip('app', '${context.tr('App')}: ${_filters.app.trim()}',
        () => _restart(() => _filters = _filters.copyWith(app: ''))),
      if (_filters.host.trim().isNotEmpty) chip('host', '${context.tr('Host')}: ${_filters.host.trim()}',
        () => _restart(() => _filters = _filters.copyWith(host: ''))),
      if (_filters.header.trim().isNotEmpty) chip('header', '${context.tr('Header')}: ${_filters.header.trim()}',
        () => _restart(() => _filters = _filters.copyWith(header: ''))),
      if (_filters.body.trim().isNotEmpty) chip('body', '${context.tr('Body')}: ${_filters.body.trim()}',
        () => _restart(() => _filters = _filters.copyWith(body: ''))),
      PressSurface(
        key: const ValueKey('active-filter-clear'),
        shape: AppShape.full,
        fill: colors.primary.opacity15,
        onPressed: () => _restart(() => _filters = const RequestFilters()),
        child: SizedBox(
          height: TonalButtonSize.section.button,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Center(
              child: Text(
                context.tr('Clear filters'),
                style: AppTextStyle.subheadline.of(context, emphasized: true).copyWith(color: colors.primary),
              ),
            ),
          ),
        ),
      ),
    ]));
  }

  List<Widget> _captureStatus(BuildContext context, _Activity view) {
    final colors = context.colorScheme;
    final box = view.box, page = view.page, capturing = view.capturing, error = view.error;
    final pageError = page['error'] as String? ?? '';
    final canToggle = !_busy && view.loaded && box.running && !box.transitioning;
    final state = json(view.snapshot?['state']);
    final rules = state['breakpointRules'] as num? ?? 0, paused = state['pausedMessages'] as num? ?? 0;
    final throttleActive = state['throttleActive'] == true;
    final captureSummary = view.loaded
        ? '${page['capturedTotal'] ?? 0} ${context.tr('Captured')} · ${bytes(page['storedBytes'] as num? ?? 0)}'
        : null;
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: generateGroup([
          ListItem.toggle(
            key: const ValueKey('capture-toggle'),
            title: Text(context.tr('Capture requests')),
            subtitle: captureSummary == null
                ? null
                : Text(captureSummary, style: context.listCaptionStyle.toTabular),
            value: capturing,
            onChanged: canToggle ? (_) => _act(capturing ? 'capture.stop' : 'capture.start') : null,
          ),
          if (rules > 0 || paused > 0) ListItem(
            key: const ValueKey('capture-breakpoints'),
            leading: GlyphIcon(AppGlyphs.playPause(1), size: 20, color: colors.primary),
            title: Text(context.tr('Breakpoints')),
            subtitle: Text('$rules ${context.tr('active rules')} · $paused ${context.tr('paused')}'),
            trailing: GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
            onTap: _breakpoints,
          ),
          if (throttleActive) ListItem(
            key: const ValueKey('capture-throttle'),
            leading: GlyphIcon(AppGlyphs.speed, size: 20, color: colors.primary),
            title: Text(context.tr('Network throttling')),
            subtitle: Text(formatThrottleSummary(
              context,
              downloadKBps: (state['throttleDownloadKBps'] as num? ?? 0).toInt(),
              uploadKBps: (state['throttleUploadKBps'] as num? ?? 0).toInt(),
              latencyMs: (state['throttleLatencyMs'] as num? ?? 0).toInt(),
            )),
            trailing: GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
            onTap: _throttle,
          ),
        ]),
      ),
      if (!box.running) Padding(padding: const EdgeInsets.only(bottom: 12),
        child: Text(context.tr('Start the local service before capturing requests'), style: context.listSubtitleStyle)),
      if (pageError.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 12),
        child: Text(pageError, style: TextStyle(color: colors.error))),
      if (error != null) ErrorState(error, retry: view.refresh),
      if (!view.loaded && error == null) const Center(child: ActivityIndicator()),
    ];
  }

  Widget _emptyState(_Activity view) {
    if (view.query.isNotEmpty) return const EmptyState('No results');
    return EmptyState(_filter == 'Captured' ? 'No captured requests' : 'No network activity');
  }

  List<Object> _flattenGroups(List<HostActivityGroup> groups) {
    final items = <Object>[];
    for (final group in groups) {
      items.add(group);
      if (!_collapsedHosts.contains(group.host)) {
        final count = group.entries.length;
        for (var i = 0; i < count; i++) {
          items.add(_GroupedRow(
            group: group,
            entry: group.entries[i],
            position: ItemPosition.get(i, count),
          ));
        }
      }
    }
    return items;
  }

  Widget _hostGroupHeader(BuildContext context, HostActivityGroup group) {
    final collapsed = _collapsedHosts.contains(group.host);
    final colors = context.colorScheme;
    final summaryParts = <String>[
      if (group.activeCount > 0) '${group.activeCount} ${context.tr('Active')}',
      if (group.errorCount > 0) '${group.errorCount} ${context.tr('Error')}',
      if (group.totalBytes > 0) bytes(group.totalBytes),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Semantics(
        key: ValueKey('host-group:${group.host}'),
        expanded: !collapsed,
        child: DecorationListItem(
          separated: false,
          title: Text(group.host == 'Other' ? context.tr('Other') : group.host,
            maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: Row(mainAxisSize: MainAxisSize.min, spacing: 4, children: [
            Flexible(child: Text(
              ['${group.entries.length}', ...summaryParts].join(' · '),
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: group.errorCount > 0
                  ? AppTextStyle.caption1.of(context, emphasized: true).toTabular.copyWith(color: colors.error)
                  : context.listValueStyle,
            )),
            GlyphIcon(collapsed ? Glyphs.chevronForward : Glyphs.chevronDown,
              size: 20, color: colors.onSurfaceVariant),
          ]),
          onPressed: () => setState(() {
            if (collapsed) {
              _collapsedHosts.remove(group.host);
            } else {
              _collapsedHosts.add(group.host);
            }
          }),
        ),
      ),
    );
  }

  bool _ruleActionOpen = false;

  bool _isHttpRuleCard(Json? capture) =>
      capture != null &&
      capture['domainOnly'] != true &&
      !_isStreamProtocol(capture['protocol']) &&
      (capture['protocol'] as String? ?? '').startsWith('HTTP/');

  Future<void> _addHostToMitm(_Activity view, String host) async {
    final box = view.box;
    if (_busy || _ruleActionOpen || box.remote || host.isEmpty || view.session != box.sessionRevision) return;
    setState(() => _busy = true);
    try {
      await addHostToMitm(context, box, host);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runRuleAction(_Activity view, Future<void> Function(BusyRunner runBusy) action) async {
    final box = view.box;
    if (_busy || _ruleActionOpen || box.remote || view.session != box.sessionRevision) return;
    _ruleActionOpen = true;
    try {
      await action((work) async {
        if (_busy || box.remote || view.session != box.sessionRevision) return;
        setState(() => _busy = true);
        try {
          await work();
        } finally {
          if (mounted) setState(() => _busy = false);
        }
      });
    } finally {
      _ruleActionOpen = false;
    }
  }

  Future<void> _createMapLocalFromCard(_Activity view, Json capture, BusyRunner runBusy) async {
    final box = view.box;
    if (box.remote || view.session != box.sessionRevision) return;
    if (box.selectedProfile == null) {
      box.messages.add(context.tr('Select a profile first'));
      return;
    }
    Json request = capture;
    Json response = {
      if (capture['status'] != null) 'status': capture['status'],
      if ((capture['contentType'] as String? ?? '').isNotEmpty)
        'headers': [{'name': 'Content-Type', 'value': capture['contentType']}],
    };
    Json preview = const {};
    final id = capture['id']?.toString() ?? '';
    if (id.isNotEmpty) {
      await runBusy(() async {
        try {
          final detail = json(await box.call('capture.detail', {'id': id}));
          if (detail.isNotEmpty) {
            final detailReq = json(detail['request']);
            if (detailReq.isNotEmpty) request = detailReq;
            final detailRes = json(detail['response']);
            if (detailRes.isNotEmpty) response = detailRes;
            preview = json(detail['responsePreview']);
          }
        } catch (_) {
          // Fall back to summary fields if detail is no longer available.
        }
      });
    }
    if (!mounted || box.remote || view.session != box.sessionRevision) return;
    await createMapLocalFromRequest(context, box, request, response, preview, runBusy: runBusy);
  }

  String _mitmHost(ActivityEntry entry) {
    final capture = entry.capture;
    if (capture != null) {
      final host = extractCaptureHost(
        {'host': capture['host'], 'destination': capture['destination']},
        {'url': capture['url']},
      );
      if (host.isNotEmpty) return host;
    }
    final conn = entry.connection;
    if (conn != null) {
      for (final field in const ['domain', 'displayDestination', 'destination']) {
        final raw = (conn[field] as String? ?? '').trim();
        if (raw.isEmpty) continue;
        final host = extractCaptureHost({'destination': raw}, const {});
        if (host.isNotEmpty) return host;
      }
    }
    return '';
  }

  Widget _row(
    BuildContext context,
    _Activity view,
    ActivityEntry entry, {
    String? groupedHost,
    ItemPosition? groupPosition,
  }) {
    final box = view.box, capture = entry.capture;
    void open() => openPage(context, RequestDetailPage(id: capture?['id']?.toString(), connection: entry.connection));
    void close() {
      if (view.session == box.sessionRevision) box.act('connections.close', {'id': entry.connectionId});
    }
    final host = box.remote ? '' : _mitmHost(entry);
    final routeSeed = box.remote ? const RouteRuleSeed() : RouteRuleSeed.fromActivity(entry);
    final httpRule = !box.remote && _isHttpRuleCard(capture);
    final showHost = groupedHost == null || groupedHost == 'Other';
    final card = capture != null
      ? _RequestRecord(item: capture, onOpen: open, onKeyword: _keywords.add, showHost: showHost)
      : ConnectionRecord(connection: entry.connection!, onOpen: open,
          onKeyword: _keywords.add, onClose: entry.active && box.running ? close : null);
    final hasMenu = !box.remote && (routeSeed.hasAnyHint || host.isNotEmpty || httpRule);
    final child = !hasMenu ? card : ContextMenuRegion(
      menuBuilder: _busy ? null : (context) => [
        if (routeSeed.hasAnyHint) PopupMenuItem(
          glyph: AppGlyphs.rules,
          label: context.tr('Add routing rule'),
          subtitle: routeSeed.summary.isEmpty ? null : routeSeed.summary,
          onPressed: () => _runRuleAction(view, (runBusy) => createRouteRuleFromSeed(context, box, routeSeed, runBusy: runBusy)),
        ),
        if (httpRule) ...[
          PopupMenuItem(
            glyph: AppGlyphs.playPause(1),
            label: context.tr('Add breakpoint'),
            onPressed: () => _runRuleAction(view, (runBusy) => createBreakpointFromRequest(context, box, capture!, runBusy: runBusy)),
          ),
          PopupMenuItem(
            glyph: AppGlyphs.code,
            label: context.tr('Map Local'),
            onPressed: () => _runRuleAction(view, (runBusy) => _createMapLocalFromCard(view, capture!, runBusy)),
          ),
          PopupMenuItem(
            glyph: AppGlyphs.rules,
            label: context.tr('Map Remote'),
            onPressed: () => _runRuleAction(view, (runBusy) => createMapRemoteFromRequest(context, box, capture!, runBusy: runBusy)),
          ),
        ],
        if (host.isNotEmpty) PopupMenuItem(
          glyph: AppGlyphs.lock,
          label: context.tr('Add to MITM'),
          subtitle: host,
          onPressed: () => _addHostToMitm(view, host),
        ),
      ],
      child: card,
    );
    final bottomGap = groupPosition == null
        ? recordListGap
        : (groupPosition == ItemPosition.end || groupPosition == ItemPosition.startAndEnd ? 8.0 : 0.0);
    return Padding(key: ValueKey(entry.key), padding: EdgeInsets.only(bottom: bottomGap), child: child);
  }
}

class _RequestRecord extends StatelessWidget {
  const _RequestRecord({required this.item, required this.onOpen, this.onKeyword, this.showHost = true});
  final Json item;
  final VoidCallback onOpen;
  final ValueChanged<String>? onKeyword;
  final bool showHost;

  int get _status => (item['status'] as num?)?.toInt() ?? 0;
  bool get _hasStatus => _status > 0;

  String _state(BuildContext context) {
    if (item['domainOnly'] == true) return context.tr('Domain only');
    if (_hasStatus) return '$_status';
    if (item['complete'] != true) return context.tr('Active');
    final ended = _isStreamProtocol(item['protocol']) && (item['error'] as String? ?? '').isEmpty;
    return context.tr(ended ? 'Complete' : 'Error');
  }

  RecordTone get _stateTone {
    if (item['domainOnly'] == true) return RecordTone.neutral;
    if (_hasStatus) return httpStatusTone(_status);
    if (item['complete'] != true) return RecordTone.accent;
    final ended = _isStreamProtocol(item['protocol']) && (item['error'] as String? ?? '').isEmpty;
    return ended ? RecordTone.success : RecordTone.error;
  }

  @override Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final styles = RecordTextStyles.of(context);
    final method = item['method']?.toString() ?? '';
    final protocol = item['protocol']?.toString() ?? '';
    final domainOnly = item['domainOnly'] == true;
    final typeBadge = contentTypeBadge(item['contentType']?.toString());
    final rule = item['rule'] as String? ?? '', error = item['error'] as String? ?? '';
    final outbound = item['outbound'] as String? ?? '';
    final direction = item['direction'] as String? ?? '';
    final packages = item['packages'] as List? ?? const [];
    final packageText = packages.join(', ');
    final hasRoute = rule.isNotEmpty || outbound.isNotEmpty || item['originalUrl'] != null;
    final metaLine = domainOnly
        ? protocol
        : '$protocol${typeBadge == null ? '' : ' · $typeBadge'} · '
            '${context.tr('Body')} ${bytes(item['bytes'] as num? ?? 0)}';
    return RecordListItem(onTap: onOpen, header: RecordHeader(
      children: [
        RecordTimestamp(recordTime(item['startedAt'])),
        if (method.isNotEmpty) RecordLabel(
          label: method,
          tone: httpMethodTone(method),
          onPressed: onKeyword == null ? null : () => onKeyword!(method),
        ),
        RecordLabel(label: _state(context), tone: _stateTone),
        if (item['complete'] != true && _hasStatus) RecordLabel(label: context.tr('Active'), tone: RecordTone.success),
        if (item['injected'] == true) RecordLabel(label: context.tr('Injected'), tone: RecordTone.warning),
        if (item['dropped'] == true) RecordLabel(label: context.tr('Dropped'), tone: RecordTone.error),
      ],
      trailing: Text(
        '${item['durationMs'] ?? 0} ms',
        style: AppTextStyle.caption1.of(context).toTabular.copyWith(color: colors.onSurfaceVariant),
      ),
    ), body: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 5, children: [
      RecordUrlText(
        item['url']?.toString() ?? '',
        showHost: showHost,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: styles.title,
      ),
      if (metaLine.isNotEmpty) Text(metaLine, style: styles.secondary.toTabular),
      if (direction == 'client' || direction == 'server')
        Row(spacing: 4, children: [
          GlyphIcon(
            direction == 'client' ? AppGlyphs.arrowUp : AppGlyphs.arrowDown,
            size: 12,
            color: direction == 'client' ? colors.primary : colors.success,
          ),
          Expanded(child: Text(
            '${context.tr(_directionLabel(direction))}'
            '${protocol == 'WebSocket' ? ' · ${context.tr(item['opcode'] == 2 ? 'Binary message' : 'Text message')}' : ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: styles.secondary,
          )),
        ]),
      if (hasRoute)
        Text.rich(
          TextSpan(children: [
            if (item['originalUrl'] != null) TextSpan(
              text: '${context.tr('Original connection')}${rule.isNotEmpty || outbound.isNotEmpty ? ' · ' : ''}',
              style: styles.secondary,
            ),
            if (rule.isNotEmpty) ...[
              TextSpan(text: '$rule ', style: styles.secondary),
              TextSpan(text: '→ ', style: styles.secondary.toJetBrainsMono),
            ],
            TextSpan(
              text: outbound.isEmpty ? '—' : outbound,
              style: AppTextStyle.footnote.of(context, emphasized: true).copyWith(color: colors.primary),
            ),
          ]),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      if (packageText.isNotEmpty)
        Row(spacing: 5, children: [
          GlyphIcon(AppGlyphs.appsList, size: 12, color: colors.onSurfaceVariant),
          Expanded(child: Text(packageText, maxLines: 1, overflow: TextOverflow.ellipsis, style: styles.secondary)),
        ]),
      if (error.isNotEmpty)
        Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 5, children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: GlyphIcon(AppGlyphs.error, size: 12, color: colors.error)),
          Expanded(child: Text(error, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: styles.secondary.copyWith(color: colors.error))),
        ]),
    ]));
  }
}

class RequestDetailPage extends StatefulWidget {
  const RequestDetailPage({super.key, this.id, this.connection}) : assert(id != null || connection != null);
  final String? id;
  final Json? connection;
  @override State<RequestDetailPage> createState() => _RequestDetailPageState();
}

/// A reading of one capture detail. Every part is empty until the first reply arrives.
class _Capture {
  _Capture(this.detail) : metadata = json(detail?['metadata']), request = json(detail?['request']);
  final Json? detail;
  final Json metadata, request;

  /// A domain-only observation holds no HTTP message.
  bool get domainOnly => detail?['domainOnly'] == true || request['method'] == 'TLS';
  bool get rawTCP => metadata['rawTCP'] == true || const ['TCP', 'TLS/TCP'].contains(request['protocol']);
  bool get websocket => request['protocol'] == 'WebSocket';
  bool get websocketFlow => websocket || message(response: true)['status'] == 101 &&
    rows(message(response: true)['headers']).any((header) =>
      header['name']?.toString().toLowerCase() == 'upgrade' &&
      header['value']?.toString().trim().toLowerCase() == 'websocket');
  bool get stream => rawTCP || websocket;
  String get direction => metadata['direction'] as String? ?? '';
  bool get streamMessage => stream && (direction == 'client' || direction == 'server');
  bool get streamParent => !domainOnly && !streamMessage && (websocketFlow || rawTCP);
  String get streamId => metadata['streamId'] as String? ?? '';
  String get parentId => metadata['parentId'] as String? ?? '';
  bool get streamActive => detail?['streamActive'] == true;
  bool get complete => detail?['complete'] != false;
  num? get startedAt => detail?['startedAt'] as num?;
  String get connectionId => metadata['connectionId']?.toString() ?? '';
  TlsInspection? get tlsInspection => parseTlsInspection(json(metadata['tls']));
  Json? get timings => detail?['timings'] is Map ? json(detail?['timings']) : null;
  int get durationMs => (detail?['durationMs'] as num?)?.toInt() ?? 0;
  int get status => (message(response: true)['status'] as num?)?.toInt() ?? 0;
  String get method => request['method']?.toString() ?? '';
  String get protocol => request['protocol']?.toString() ?? '';
  String get url => request['url']?.toString() ?? '';
  String get originalUrl => detail?['originalUrl']?.toString() ?? '';
  String get errorText => detail?['error'] as String? ?? '';
  String get noteText => detail?['note'] as String? ?? '';
  int get requestBytes => (request['bodyBytes'] as num?)?.toInt() ?? (request['capturedBytes'] as num?)?.toInt() ?? 0;
  int get responseBytes {
    final resp = message(response: true);
    return (resp['bodyBytes'] as num?)?.toInt() ?? (resp['capturedBytes'] as num?)?.toInt() ?? 0;
  }
  List<Json> get requestHeaders => rows(request['headers']);
  List<Json> get responseHeaders => rows(message(response: true)['headers']);
  List<CapturedCookie> get requestCookies => capturedCookies(requestHeaders, response: false);
  List<CapturedCookie> get responseCookies => capturedCookies(responseHeaders, response: true);
  int get totalCookies => requestCookies.length + responseCookies.length;

  String? get contentTypeBadgeText {
    String? findContentType(Json msg) {
      for (final header in rows(msg['headers'])) {
        if (header['name']?.toString().toLowerCase() == 'content-type') {
          return contentTypeBadge(header['value']?.toString());
        }
      }
      return null;
    }
    return findContentType(message(response: true)) ?? findContentType(request);
  }

  Json message({required bool response}) => json(detail?[response ? 'response' : 'request']);
  Json preview({required bool response}) => json(detail?[response ? 'responsePreview' : 'requestPreview']);

  /// A replay can replace truncated headers or an incomplete body, so any parsed HTTP request qualifies.
  bool get replayable => detail != null && !domainOnly && !stream && !websocketFlow &&
      (request['protocol'] as String? ?? '').startsWith('HTTP/');

  /// cURL export needs the whole request and cannot express trailers.
  bool get exportable => detail != null && !domainOnly && !stream && request['bodyComplete'] == true &&
      (request['protocol'] as String? ?? '').startsWith('HTTP/') &&
      request['bodyTruncated'] != true && request['headersTruncated'] != true &&
      rows(request['trailers']).isEmpty && request['trailersTruncated'] != true;

  /// Non-empty metadata rows complementing the hero summary card.
  Map<String, dynamic> get detailMetadata {
    final original = detail?['originalUrl'], socket = json(metadata['socket']);
    final packages = (metadata['packages'] as List? ?? const [])
        .map((item) => item.toString())
        .where((item) => item.isNotEmpty)
        .join(', ');
    final chain = (metadata['chain'] as List? ?? const [])
        .map((item) => item.toString())
        .where((item) => item.isNotEmpty)
        .toList();
    final result = <String, dynamic>{};
    void put(String key, dynamic value) {
      if (value == null) return;
      if (value is String && value.trim().isEmpty) return;
      result[key] = value;
    }
    put('Inbound', metadata['inbound']);
    put(original != null ? 'Original outbound' : 'Outbound', metadata['outbound']);
    put(original != null ? 'Original rule matched' : 'Rule matched', metadata['rule']);
    if (chain.isNotEmpty) put('Chain', chain.join(' → '));
    put('Source', metadata['source']);
    put('Destination', metadata['destination']);
    if (startedAt != null && startedAt! > 0) put('Created', localDate(startedAt));
    if ((detail?['closedAt'] as num? ?? 0) > 0) put('Closed', localDate(detail?['closedAt']));
    put('App', packages);
    if (streamMessage) put('Direction', _directionLabel(direction));
    if (websocket) put('Message type', metadata['opcode'] == 2 ? 'Binary message' : 'Text message');
    put('Stream ID', streamId);
    put('Parent record ID', parentId);
    put('UID', metadata['uid']);
    put('PID', metadata['pid']);
    if (socket.isNotEmpty) {
      put('Socket FD', socket['fd']);
      put('Socket inode', socket['inode']);
    }
    return result;
  }
}

class _RequestDetailPageState extends State<RequestDetailPage> {
  // The summary rows whose values may be too long to share a line with the title.
  static const _stackedRows = ['URL', 'Original URL', 'Stream ID', 'Parent record ID', 'App', 'Error', 'Note'];
  static const _monospaceRows = ['Stream ID', 'Parent record ID', 'Source', 'Destination', 'UID', 'PID', 'Socket FD', 'Socket inode'];
  static const _copyBodyLimit = 256 * 1024;

  final _scrollController = ScrollController();
  String _part = 'Overview';
  bool _busy = false;
  int _copySequence = 0;
  int? _session;
  late Json? _cachedConnection = widget.connection;

  @override void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _selectPart(String part) {
    if (_part == part) return;
    setState(() => _part = part);
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _session ??= context.box.sessionRevision;
  }

  bool _resolveConnection(String id) {
    if (_cachedConnection?['id'] != id) _cachedConnection = null;
    for (final connection in context.box.connections) {
      if (connection['id'] == id) { _cachedConnection = connection; return true; }
    }
    return false;
  }

  // Only a connection that the running service still holds open can be closed.
  static bool _canClose(BoxController box, Json? connection, bool present) =>
      box.running && present && (connection?['closedAt'] as num? ?? 0) <= 0;

  Future<void> _closeConnection(String id, {bool shared = false}) async {
    final box = context.box;
    if (shared && !await confirm(context, 'Close the underlying connection? All requests using it will be interrupted.',
        action: 'Close')) return;
    if (!mounted || _session != box.sessionRevision || !box.running) return;
    if (box.connections.any((connection) => connection['id'] == id && (connection['closedAt'] as num? ?? 0) <= 0)) {
      await box.act('connections.close', {'id': id});
    }
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) context.box.messages.add(context.tr('Copied'));
  }

  Future<void> _exportCurl() async {
    final box = context.box;
    if (_busy || box.remote || _session != box.sessionRevision) return;
    setState(() => _busy = true);
    await box.act('capture.export', {'format': 'curl', 'id': widget.id});
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _copyAs(RequestCodeFormat format, _Capture capture) async {
    final box = context.box;
    if (_busy || box.remote || _session != box.sessionRevision) return;
    final request = capture.request;
    final preview = capture.preview(response: false);
    final previewText = preview['text'] as String? ?? '';
    final previewEncoding = preview['encoding'] as String? ?? 'text';
    final declaredBytes = (request['bodyBytes'] as num?)?.toInt() ?? 0;
    final hasBody = declaredBytes > 0 || previewText.isNotEmpty;

    List<int>? bodyBytes;
    var bodyOmitted = false;

    if (hasBody) {
      if (request['bodyComplete'] != true || request['bodyTruncated'] == true || declaredBytes > _copyBodyLimit) {
        bodyOmitted = true;
      } else if (preview['hasMore'] != true && previewText.isNotEmpty) {
        bodyBytes = previewEncoding == 'base64' ? base64.decode(previewText) : utf8.encode(previewText);
      } else if (widget.id != null) {
        final readerId = 'copy-body-${DateTime.now().microsecondsSinceEpoch}-${++_copySequence}';
        setState(() => _busy = true);
        try {
          final collected = <int>[];
          var offset = 0;
          while (collected.length <= _copyBodyLimit) {
            final page = json(await box.call('capture.body', {
              'readerId': readerId, 'id': widget.id, 'direction': 'request', 'offset': offset, 'source': 'decoded',
            }));
            if (!mounted || box.remote || _session != box.sessionRevision) return;
            final pageError = page['error'] as String? ?? '';
            if (pageError.isNotEmpty) {
              bodyOmitted = true;
              break;
            }
            final text = page['text'] as String? ?? '';
            final encoding = page['encoding'] as String? ?? 'text';
            final chunk = encoding == 'base64' ? base64.decode(text) : utf8.encode(text);
            if (collected.length + chunk.length > _copyBodyLimit) {
              bodyOmitted = true;
              break;
            }
            collected.addAll(chunk);
            final hasMore = page['hasMore'] == true;
            final nextOffset = (page['nextOffset'] as num?)?.toInt() ?? offset;
            if (!hasMore || nextOffset <= offset) break;
            offset = nextOffset;
          }
          if (!bodyOmitted) bodyBytes = collected;
        } catch (_) {
          bodyOmitted = true;
        } finally {
          unawaited(box.call('capture.body.close', {'readerId': readerId}).catchError((_) => false));
          if (mounted) setState(() => _busy = false);
        }
        if (!mounted || box.remote || _session != box.sessionRevision) return;
      } else {
        bodyOmitted = true;
      }
    }

    final code = generateRequestCode(format, RequestCodeInput.fromCapture(request, bodyBytes: bodyBytes));
    await Clipboard.setData(ClipboardData(text: code));
    if (mounted) {
      box.messages.add(context.tr(bodyOmitted ? 'Copied (body omitted)' : 'Copied'));
    }
  }

  Future<void> _saveToCollection(_Capture capture) async {
    final box = context.box;
    if (_busy || box.remote || _session != box.sessionRevision) return;
    final request = capture.request;
    final preview = capture.preview(response: false);
    final previewText = preview['text'] as String? ?? '';
    final previewEncoding = preview['encoding'] as String? ?? 'text';
    final declaredBytes = (request['bodyBytes'] as num?)?.toInt() ?? 0;
    final hasBody = declaredBytes > 0 || previewText.isNotEmpty;

    List<int>? bodyBytes;
    if (hasBody) {
      if (request['bodyComplete'] == true && request['bodyTruncated'] != true && declaredBytes <= _copyBodyLimit) {
        if (preview['hasMore'] != true && previewText.isNotEmpty) {
          bodyBytes = previewEncoding == 'base64' ? base64.decode(previewText) : utf8.encode(previewText);
        } else if (widget.id != null) {
          final readerId = 'save-body-${DateTime.now().microsecondsSinceEpoch}-${++_copySequence}';
          setState(() => _busy = true);
          try {
            final collected = <int>[];
            var offset = 0;
            while (collected.length <= _copyBodyLimit) {
              final page = json(await box.call('capture.body', {
                'readerId': readerId, 'id': widget.id, 'direction': 'request', 'offset': offset, 'source': 'decoded',
              }));
              if (!mounted || box.remote || _session != box.sessionRevision) return;
              if ((page['error'] as String? ?? '').isNotEmpty) break;
              final text = page['text'] as String? ?? '';
              final encoding = page['encoding'] as String? ?? 'text';
              final chunk = encoding == 'base64' ? base64.decode(text) : utf8.encode(text);
              if (collected.length + chunk.length > _copyBodyLimit) break;
              collected.addAll(chunk);
              final hasMore = page['hasMore'] == true;
              final nextOffset = (page['nextOffset'] as num?)?.toInt() ?? offset;
              if (!hasMore || nextOffset <= offset) break;
              offset = nextOffset;
            }
            bodyBytes = collected;
          } catch (_) {
            bodyBytes = null;
          } finally {
            unawaited(box.call('capture.body.close', {'readerId': readerId}).catchError((_) => false));
            if (mounted) setState(() => _busy = false);
          }
          if (!mounted || box.remote || _session != box.sessionRevision) return;
        }
      }
    }

    var bodyFormat = savedRequestNoBody;
    var bodyText = '';
    if (bodyBytes != null && bodyBytes.isNotEmpty) {
      try {
        bodyText = utf8.decode(bodyBytes);
        bodyFormat = savedRequestTextBody;
      } on FormatException {
        bodyText = base64.encode(bodyBytes);
        bodyFormat = 'Base64';
      }
    }
    final input = RequestCodeInput.fromCapture(request, bodyBytes: bodyBytes);
    final draft = SavedRequestTemplate(
      id: '',
      name: SavedRequestTemplate.defaultName(input.method, input.url),
      method: input.method,
      url: input.url,
      headers: input.headers,
      bodyFormat: bodyFormat,
      body: bodyText,
    );
    final saved = await openForm<SavedRequestTemplate>(context, SavedRequestEditorPage(initial: draft));
    if (saved == null || !mounted || box.remote || _session != box.sessionRevision) return;
    await _runBusy(() async {
      await box.call('capture.collection.save', {'item': saved.toJson()});
      if (mounted) box.messages.add(context.tr('Saved to collection'));
    });
  }

  Widget _page({
    required List<Widget> children,
    Widget? header,
    List<IconButtonData> actions = const [],
    List<PopupMenuItem> menuItems = const [],
    bool loading = false,
    String title = 'Request details',
  }) => Scaffold(
    title: context.tr(title), iconActions: actions, menuItems: menuItems, isLoading: loading,
    body: Builder(builder: (context) {
      final inset = context.appBarInset, gap = context.contentTopPadding - inset;
      final list = ListView(
        controller: _scrollController,
        padding: EdgeInsets.fromLTRB(16, header == null && gap > 0 ? gap : 8, 16, 24 + context.bottomInset),
        children: children,
      );
      // Scrolling connection rows must not paint beneath the floating title.
      return Padding(
        padding: EdgeInsets.only(top: inset),
        child: header == null
            ? list
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(16, gap > 0 ? gap : 6, 16, 6),
                  child: header,
                ),
                Expanded(child: list),
              ]),
      );
    }),
  );

  String _summaryValue(String key, dynamic value) => switch (key) {
    'Direction' || 'Message type' => context.tr(value?.toString() ?? '—'),
    'Injected' || 'Dropped' => context.tr(value == true ? 'Yes' : 'No'),
    _ => value?.toString() ?? '—',
  };

  static const _notableHeaders = {
    'content-type', 'content-encoding', 'authorization', 'cookie', 'set-cookie',
    'cache-control', 'location', 'host', 'user-agent', 'origin', 'referer', 'accept',
  };

  Widget _countedSection({
    required String title,
    required int count,
    IconButtonData? action,
    required List<Widget> items,
    String? footer,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ListHeader(
        title: title,
        trailing: Row(mainAxisSize: MainAxisSize.min, spacing: appBarActionSpace, children: [
          if (count > 0) Text('$count', style: context.listCaptionStyle.toTabular),
          if (action != null) TonalButtonTheme(
            size: TonalButtonSize.section,
            child: AppBarActionButton(data: action),
          ),
        ]),
      ),
      generateGroup(items),
      if (footer != null) Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Text(footer, style: context.listCaptionStyle),
      ),
    ],
  );

  Widget _headerRow(String name, String value) {
    final colors = context.colorScheme;
    final notable = _notableHeaders.contains(name.toLowerCase());
    return DecorationListItem(
      onPressed: () => _copy(value),
      title: Text(
        name,
        style: AppTextStyle.footnote.of(context, emphasized: true).toJetBrainsMono.copyWith(
          color: notable ? colors.primary : colors.onSurface,
        ),
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Text(
          value.isEmpty ? context.tr('Empty value') : value,
          style: value.isEmpty
              ? context.listCaptionStyle
              : AppTextStyle.footnote.of(context).toJetBrainsMono.copyWith(color: colors.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _headers(Json message, bool response) {
    final headers = rows(message['headers']);
    return _countedSection(
      title: context.tr(response ? 'Response headers' : 'Request headers'),
      count: headers.length,
      action: IconButtonData(
        glyph: AppGlyphs.copy,
        tooltip: context.tr('Copy headers'),
        onPressed: headers.isEmpty ? null : () => _copy(
          headers.map((header) => '${header['name']}: ${header['value']}').join('\n'),
        ),
      ),
      items: [
        if (headers.isEmpty) ListItem(title: Text(context.tr('No headers captured'))),
        for (final header in headers)
          _headerRow(header['name']?.toString() ?? '', header['value']?.toString() ?? ''),
      ],
      footer: message['headersTruncated'] == true ? context.tr('Headers truncated') : null,
    );
  }

  List<(String, RecordTone)> _cookieFlagBadges(BuildContext context, CapturedCookie cookie) {
    final badges = <(String, RecordTone)>[];
    for (final attr in cookie.attributes) {
      final lower = attr.toLowerCase();
      if (lower == 'httponly') {
        badges.add(('HttpOnly', RecordTone.success));
      } else if (lower == 'secure') {
        badges.add(('Secure', RecordTone.success));
      } else if (lower == 'partitioned') {
        badges.add(('Partitioned', RecordTone.accent));
      } else if (lower.startsWith('samesite=')) {
        final mode = attr.substring(attr.indexOf('=') + 1).trim();
        final tone = switch (mode.toLowerCase()) {
          'strict' => RecordTone.success,
          'lax' => RecordTone.accent,
          _ => RecordTone.warning,
        };
        badges.add(('SameSite=${mode.isEmpty ? '?' : mode}', tone));
      } else if (lower.startsWith('max-age=')) {
        final seconds = int.tryParse(attr.substring(attr.indexOf('=') + 1).trim());
        if (seconds != null && seconds <= 0) {
          badges.add((context.tr('Cleared'), RecordTone.error));
        }
      }
    }
    return badges;
  }

  Widget _cookiesOverview(_Capture capture) {
    final colors = context.colorScheme;
    final reqCount = capture.requestCookies.length;
    final respCount = capture.responseCookies.length;
    Widget tile({required Glyph glyph, required Color accent, required String label, required int count}) => Expanded(
      child: DecoratedBox(
        decoration: ShapeDecoration(color: SurfaceLevel.block.colorOf(colors), shape: AppShape.md),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(spacing: 8, children: [
            GlyphIcon(glyph, size: 14, color: count > 0 ? accent : colors.onSurfaceVariant),
            Expanded(child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption1.of(context).toJetBrainsMono.copyWith(color: colors.onSurfaceVariant),
            )),
            Text(
              '$count',
              style: AppTextStyle.subheadline.of(context, emphasized: true).toTabular.copyWith(
                color: count > 0 ? colors.onSurface : colors.onSurfaceVariant,
              ),
            ),
          ]),
        ),
      ),
    );
    return Card(
      key: const ValueKey('detail-cookies-overview'),
      shape: AppShape.xl,
      padding: const EdgeInsets.all(12),
      child: Row(spacing: 8, children: [
        tile(glyph: AppGlyphs.arrowUp, accent: colors.primary, label: 'Cookie', count: reqCount),
        tile(glyph: AppGlyphs.arrowDown, accent: colors.success, label: 'Set-Cookie', count: respCount),
      ]),
    );
  }

  Widget _cookieItem(CapturedCookie cookie) {
    final colors = context.colorScheme;
    final flags = _cookieFlagBadges(context, cookie);
    return DecorationListItem(
      onPressed: () => _copy(cookie.raw),
      title: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text(
          cookie.name,
          style: AppTextStyle.footnote.of(context, emphasized: true).toJetBrainsMono.copyWith(color: colors.onSurface),
        ),
        for (final (label, tone) in flags) RecordLabel(label: label, tone: tone),
      ]),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 6, children: [
          DecoratedBox(
            decoration: ShapeDecoration(color: SurfaceLevel.block.colorOf(colors), shape: AppShape.sm),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Text(
                cookie.value.isEmpty ? context.tr('Empty value') : cookie.value,
                style: cookie.value.isEmpty
                    ? context.listCaptionStyle
                    : AppTextStyle.footnote.of(context).toJetBrainsMono.copyWith(color: colors.onSurface),
              ),
            ),
          ),
          if (cookie.attributes.isNotEmpty) Text(
            cookie.attributes.join('\n'),
            style: AppTextStyle.caption1.of(context).toJetBrainsMono.copyWith(color: colors.onSurfaceVariant),
          ),
        ]),
      ),
    );
  }

  Widget _cookies(Json message, bool response) {
    final cookies = capturedCookies(rows(message['headers']), response: response);
    return _countedSection(
      title: context.tr(response ? 'Response cookies' : 'Request cookies'),
      count: cookies.length,
      action: IconButtonData(
        glyph: AppGlyphs.copy,
        tooltip: context.tr('Copy cookies'),
        onPressed: cookies.isEmpty ? null : () => _copy(cookies.map((cookie) => cookie.raw).join('\n')),
      ),
      items: [
        if (cookies.isEmpty) ListItem(title: Text(context.tr('No cookies captured'))),
        for (final cookie in cookies) _cookieItem(cookie),
      ],
      footer: message['headersTruncated'] == true ? context.tr('Headers truncated') : null,
    );
  }

  Widget _queryParams(Json request) {
    final colors = context.colorScheme;
    final params = capturedQueryParams(request['url']?.toString());
    if (params.isEmpty) return const SizedBox.shrink();
    return _countedSection(
      title: context.tr('Query parameters'),
      count: params.length,
      action: IconButtonData(
        glyph: AppGlyphs.copy,
        tooltip: context.tr('Copy query parameters'),
        onPressed: () => _copy(params.map((param) => '${param.name}=${param.value}').join('\n')),
      ),
      items: [
        for (final param in params) DecorationListItem(
          onPressed: () => _copy(param.value.isNotEmpty ? param.value : param.raw),
          title: Text(
            param.name.isEmpty ? context.tr('Empty name') : param.name,
            style: param.name.isEmpty
                ? context.listCaptionStyle
                : AppTextStyle.footnote.of(context, emphasized: true).toJetBrainsMono.copyWith(color: colors.primary),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 3, children: [
              Text(
                param.value.isEmpty ? context.tr('Empty value') : param.value,
                style: param.value.isEmpty
                    ? context.listCaptionStyle
                    : AppTextStyle.footnote.of(context).toJetBrainsMono.copyWith(color: colors.onSurface),
              ),
              if (param.value.isNotEmpty && param.raw != '${param.name}=${param.value}')
                Text(
                  '${context.tr('Raw')}: ${param.raw}',
                  style: AppTextStyle.caption1.of(context).toJetBrainsMono.copyWith(color: colors.onSurfaceVariant),
                ),
            ]),
          ),
        ),
      ],
    );
  }

  Widget _timingSection(_Capture capture) {
    final raw = capture.timings;
    if (raw == null) return const SizedBox.shrink();
    int readMs(String key) => (raw[key] as num?)?.toInt() ?? -1;
    final colors = context.colorScheme;
    final phases = [
      (label: 'DNS', ms: readMs('dnsMs'), color: colors.primary.withValues(alpha: 0.65)),
      (label: 'Connect', ms: readMs('connectMs'), color: colors.warning),
      (label: 'TLS', ms: readMs('tlsMs'), color: colors.primary),
      (label: 'Send', ms: readMs('sendMs'), color: colors.success.withValues(alpha: 0.65)),
      (label: 'Wait (TTFB)', ms: readMs('waitMs'), color: colors.success),
      (label: 'Receive', ms: readMs('receiveMs'), color: colors.onSurfaceVariant),
    ].where((phase) => phase.ms >= 0).toList();
    if (phases.isEmpty) return const SizedBox.shrink();
    final reused = readMs('connectMs') < 0 && readMs('tlsMs') < 0 && readMs('waitMs') >= 0;
    final sum = phases.fold<int>(0, (acc, phase) => acc + phase.ms);
    final total = math.max(1, math.max(sum, capture.durationMs));
    final labelStyle = AppTextStyle.caption1.of(context).copyWith(color: colors.onSurfaceVariant);
    final valueStyle = AppTextStyle.caption1.of(context).toTabular.copyWith(color: colors.onSurface);
    final trackColor = SurfaceLevel.block.colorOf(colors);
    var offset = 0;
    final bars = <Widget>[];
    for (final phase in phases) {
      final start = offset;
      offset += phase.ms;
      bars.add(Row(spacing: 8, children: [
        SizedBox(width: 82, child: Text(context.tr(phase.label), style: labelStyle, overflow: TextOverflow.ellipsis)),
        Expanded(child: LayoutBuilder(builder: (context, constraints) {
          final width = constraints.maxWidth;
          final left = width * (start / total);
          final barWidth = math.max(3.0, width * (phase.ms / total)).clamp(0.0, math.max(0.0, width - left)).toDouble();
          return SizedBox(height: 10, child: Stack(children: [
            Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(color: trackColor, borderRadius: BorderRadius.circular(4)))),
            Positioned(left: left, top: 0, bottom: 0, width: barWidth,
              child: DecoratedBox(decoration: BoxDecoration(color: phase.color, borderRadius: BorderRadius.circular(4)))),
          ]));
        })),
        SizedBox(width: 56, child: Text('${phase.ms} ms', textAlign: TextAlign.end, style: valueStyle)),
      ]));
    }
    return Column(key: const ValueKey('request-timing-waterfall'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ListHeader(title: context.tr('Timing'), trailing: Text('${capture.durationMs} ms', style: context.listCaptionStyle)),
      Card(shape: AppShape.xl, padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: [
        ...bars,
        if (reused) Text(context.tr('Connection reused'), style: context.listCaptionStyle),
      ])),
    ]);
  }

  Widget _trailers(Json message) {
    final trailers = rows(message['trailers']);
    return _countedSection(
      title: context.tr('Trailers'),
      count: trailers.length,
      items: [
        for (final trailer in trailers)
          _headerRow(trailer['name']?.toString() ?? '', trailer['value']?.toString() ?? ''),
      ],
      footer: message['trailersTruncated'] == true ? context.tr('Headers truncated') : null,
    );
  }

  String? _previewTextForJwt(Json preview) {
    if (preview['displayText'] is String) return preview['displayText'] as String;
    if (preview['encoding'] == 'text' && preview['text'] is String) return preview['text'] as String;
    return null;
  }

  String _formatJwtTime(DateTime utc) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${utc.year}-${two(utc.month)}-${two(utc.day)} ${two(utc.hour)}:${two(utc.minute)}:${two(utc.second)} UTC';
  }

  Widget _jwtSection(Json message, Json preview, bool response) {
    final tokens = extractCapturedJwts(
      headers: rows(message['headers']),
      response: response,
      url: response ? null : message['url']?.toString(),
      bodyText: _previewTextForJwt(preview),
    );
    if (tokens.isEmpty) return const SizedBox.shrink();
    final now = DateTime.now().toUtc();
    final colors = context.colorScheme;
    final mono = AppTextStyle.footnote.of(context).toJetBrainsMono.copyWith(height: 1.5, color: colors.onSurface);
    final titleStyle = AppTextStyle.footnote.of(context, emphasized: true).copyWith(color: colors.onSurface);
    final labelStyle = AppTextStyle.caption1.of(context, emphasized: true).copyWith(color: colors.onSurfaceVariant);
    final divider = colors.outlineVariant;
    return Column(key: const ValueKey('request-jwt-section'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ListHeader(title: 'JWT', trailing: Text('${tokens.length}', style: context.listCaptionStyle)),
      Card(shape: AppShape.xl, padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (var i = 0; i < tokens.length; i++)
          DecoratedBox(
            decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: divider, width: 0.5))),
            child: Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 12, bottom: i == tokens.length - 1 ? 0 : 12),
              child: Builder(builder: (context) {
                final token = tokens[i];
                final expired = token.isExpiredAt(now);
                final notYet = !expired && token.isNotYetValidAt(now);
                final hasWindow = token.expiresAt != null || token.notBefore != null;
                final statusLabel = expired ? 'Expired' : notYet ? 'Not yet valid' : 'Valid';
                final statusColor = expired ? colors.error : notYet ? colors.warning : colors.success;
                final meta = [
                  token.algorithm,
                  if (token.tokenType.isNotEmpty) token.tokenType,
                  if (token.keyId.isNotEmpty) 'kid=${token.keyId}',
                ].join(' · ');
                final claims = <(String, String)>[
                  if (token.subject.isNotEmpty) ('Subject', token.subject),
                  if (token.issuer.isNotEmpty) ('Issuer', token.issuer),
                  if (token.audience.isNotEmpty) ('Audience', token.audience),
                  if (token.issuedAt != null) ('Issued at', _formatJwtTime(token.issuedAt!)),
                  if (token.notBefore != null) ('Not before', _formatJwtTime(token.notBefore!)),
                  if (token.expiresAt != null) ('Expires at', _formatJwtTime(token.expiresAt!)),
                ];
                return Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
                  Row(spacing: 8, children: [
                    Expanded(child: SelectableText(token.source.isEmpty ? 'JWT #${i + 1}' : token.source, style: titleStyle)),
                    if (hasWindow) Text(
                      context.tr(statusLabel),
                      style: AppTextStyle.caption1.of(context, emphasized: true).copyWith(color: statusColor),
                    ),
                    GestureDetector(
                      onTap: () => _copy(token.raw),
                      child: GlyphIcon(AppGlyphs.copy, size: 14, color: colors.onSurfaceVariant),
                    ),
                  ]),
                  Text(meta, style: context.listCaptionStyle),
                  if (claims.isNotEmpty)
                    Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 2, children: [
                      for (final (label, value) in claims)
                        SelectableText('${context.tr(label)}: $value', style: context.listCaptionStyle),
                    ]),
                  Row(spacing: 8, children: [
                    Expanded(child: Text(context.tr('Header'), style: labelStyle)),
                    GestureDetector(
                      onTap: () => _copy(token.headerJson),
                      child: GlyphIcon(AppGlyphs.copy, size: 14, color: colors.onSurfaceVariant),
                    ),
                  ]),
                  Directionality(textDirection: TextDirection.ltr, child: SelectableText(token.headerJson, style: mono)),
                  Row(spacing: 8, children: [
                    Expanded(child: Text(context.tr('Payload'), style: labelStyle)),
                    GestureDetector(
                      onTap: () => _copy(token.payloadJson),
                      child: GlyphIcon(AppGlyphs.copy, size: 14, color: colors.onSurfaceVariant),
                    ),
                  ]),
                  Directionality(textDirection: TextDirection.ltr, child: SelectableText(token.payloadJson, style: mono)),
                  Text(
                    '${context.tr('Signature')}: ${token.signature.isEmpty ? context.tr('Unsigned') : token.signature}',
                    style: context.listCaptionStyle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ]);
              }),
            ),
          ),
      ])),
    ]);
  }

  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.connections);
    if (widget.id != null && box.remote) {
      return _page(children: const [EmptyState('HTTP debugging is only available for the local service')]);
    }
    if (_session != box.sessionRevision) {
      return _page(children: const [EmptyState('Session changed; reopen this activity from the current list')]);
    }
    return BoxDataSubscription(data: BoxData.connections, child: widget.id == null
      ? _connectionDetail(box)
      : CapturePoll(method: 'capture.detail', arguments: {'id': widget.id}, untilComplete: true,
          builder: (context, detail, error, refresh) => _captureDetail(box, _Capture(detail), error, refresh)));
  }

  /// The page of an ordinary connection that was opened without a captured request.
  Widget _connectionDetail(BoxController box) {
    final id = widget.connection!['id'].toString();
    final present = _resolveConnection(id), connection = _cachedConnection!;
    final target = DiagnosticTarget.fromConnection(connection);
    return _page(loading: _busy, actions: [
      IconButtonData(glyph: AppGlyphs.copy, tooltip: context.tr('Copy'), onPressed: () => _copy(
        connectionValues(connection).entries.map((e) => '${context.tr(e.key)}: ${e.value ?? '—'}').join('\n'))),
      IconButtonData(glyph: AppGlyphs.close, tooltip: context.tr('Close this connection'),
        onPressed: _canClose(box, connection, present) ? () => _closeConnection(id) : null),
    ], menuItems: [
      if (!box.remote && target.isValid) ...[
        PopupMenuItem(
          glyph: AppGlyphs.target,
          label: context.tr('Test route match'),
          onPressed: () => openPage(
            context,
            RouteMatchPage(
              initialTarget: target.host,
              initialNetwork: target.network,
              initialPort: target.port,
              initialProtocol: target.protocol,
              initialPackage: target.package,
            ),
          ),
        ),
        PopupMenuItem(
          glyph: AppGlyphs.dns,
          label: context.tr('DNS lookup'),
          onPressed: () => openPage(
            context,
            DnsLookupPage(
              initialDomain: target.host,
              initialRecordType: target.defaultDnsRecordType,
            ),
          ),
        ),
        PopupMenuItem(
          glyph: AppGlyphs.lock,
          label: context.tr('Endpoint & TLS probe'),
          onPressed: () => openPage(
            context,
            EndpointProbePage(
              initialTarget: target.host,
              initialPort: target.port,
            ),
          ),
        ),
      ],
    ], children: [
      ConnectionInfo(connection: connection, present: present),
      _RelatedRequests(connectionId: id, connection: connection),
    ]);
  }

  Future<void> _replay(_Capture capture) async {
    final box = context.box;
    final id = await openPage<String>(context, RequestReplayPage(
      id: widget.id!,
      request: capture.request,
      onOpenRecord: (ctx, recordId) {
        if (!box.remote && _session == box.sessionRevision) openPage(ctx, RequestDetailPage(id: recordId));
      },
    ));
    if (id != null && mounted && !box.remote && _session == box.sessionRevision) openPage(context, RequestDetailPage(id: id));
  }

  Future<void> _compare() async {
    final box = context.box;
    final currentId = widget.id;
    if (currentId == null || _busy || box.remote || _session != box.sessionRevision) return;
    final otherId = await openPage<String>(context, RequestComparePickerPage(excludeId: currentId));
    if (otherId != null && otherId.isNotEmpty && mounted && !box.remote && _session == box.sessionRevision) {
      openPage(context, RequestDiffPage(leftId: currentId, rightId: otherId));
    }
  }

  Future<void> _runBusy(Future<void> Function() action) async {
    final box = context.box;
    if (_busy || box.remote || _session != box.sessionRevision) return;
    setState(() => _busy = true);
    try { await action(); }
    finally { if (mounted) setState(() => _busy = false); }
  }

  Widget _captureDetail(BoxController box, _Capture capture, Object? error, VoidCallback refresh) {
    final loaded = capture.detail != null;
    final connectionId = capture.connectionId, linked = connectionId.isNotEmpty;
    final present = linked && _resolveConnection(connectionId);
    final connection = linked ? _cachedConnection : null;
    final diagTarget = loaded
        ? DiagnosticTarget.fromCapture(capture.metadata, capture.request, connection: connection)
        : const DiagnosticTarget();
    final codecSeed = loaded && !capture.domainOnly
        ? DiagnosticTarget.codecSeedForCapture(capture.request)
        : null;
    final diagnosticActions = <PopupMenuItem>[
      if (!box.remote && diagTarget.isValid) ...[
        PopupMenuItem(
          glyph: AppGlyphs.target,
          label: context.tr('Test route match'),
          onPressed: !_busy
              ? () => openPage(
                    context,
                    RouteMatchPage(
                      initialTarget: diagTarget.host,
                      initialNetwork: diagTarget.network,
                      initialPort: diagTarget.port,
                      initialProtocol: diagTarget.protocol,
                      initialPackage: diagTarget.package,
                    ),
                  )
              : null,
        ),
        PopupMenuItem(
          glyph: AppGlyphs.dns,
          label: context.tr('DNS lookup'),
          onPressed: !_busy
              ? () => openPage(
                    context,
                    DnsLookupPage(
                      initialDomain: diagTarget.host,
                      initialRecordType: diagTarget.defaultDnsRecordType,
                    ),
                  )
              : null,
        ),
        PopupMenuItem(
          glyph: AppGlyphs.lock,
          label: context.tr('Endpoint & TLS probe'),
          onPressed: !_busy
              ? () {
                  final captureUrl = (capture.request['url'] ?? '').toString().trim();
                  openPage(
                    context,
                    EndpointProbePage(
                      initialTarget: captureUrl.contains('://') ? captureUrl : diagTarget.host,
                      initialPort: captureUrl.contains('://') ? '' : diagTarget.port,
                    ),
                  );
                }
              : null,
        ),
      ],
      if (codecSeed != null)
        PopupMenuItem(
          glyph: AppGlyphs.code,
          label: context.tr('Open in Codec'),
          onPressed: !_busy
              ? () => openPage(
                    context,
                    CodecToolsPage(
                      initialTool: codecSeed.tool,
                      initialInput: codecSeed.input,
                    ),
                  )
              : null,
        ),
    ];
    final httpRuleTarget = loaded && !capture.domainOnly && !capture.stream &&
      (capture.request['protocol'] as String? ?? '').startsWith('HTTP/');
    return _page(
      loading: _busy,
      title: capture.streamMessage ? 'Message details' : 'Request details',
      header: loaded ? _partTabs(capture, linked) : null,
      actions: [
      IconButtonData(glyph: AppGlyphs.copy, tooltip: context.tr('Copy URL'),
        onPressed: loaded ? () => _copy(capture.request['url']?.toString() ?? '') : null),
      if (!capture.stream) IconButtonData(glyph: AppGlyphs.arrowDown, tooltip: context.tr('Export cURL'),
        onPressed: capture.exportable && !_busy ? _exportCurl : null),
    ], menuItems: [
      if (capture.replayable) PopupMenuItem(glyph: AppGlyphs.send, label: context.tr('Replay request'),
        onPressed: !_busy && box.running && !box.transitioning ? () => _replay(capture) : null),
      if (httpRuleTarget) PopupMenuItem(glyph: AppGlyphs.listAdd, label: context.tr('Save to collection'),
        onPressed: !_busy ? () => _saveToCollection(capture) : null),
      if (capture.streamId.isNotEmpty) PopupMenuItem(glyph: AppGlyphs.arrowUp, label: context.tr('Inject message'),
        onPressed: !_busy && box.running && !box.transitioning && capture.streamActive ? () => openPage(context,
          StreamInjectionPage(streamId: capture.streamId, websocket: capture.websocketFlow,
            direction: capture.direction == 'server' ? 'server' : 'client', opcode: (capture.metadata['opcode'] as num?)?.toInt() ?? 1)) : null),
      if (httpRuleTarget) PopupMenuItem(glyph: AppGlyphs.copy, label: context.tr('Copy as'), subItems: [
        PopupMenuItem(label: context.tr('Copy as cURL'), onPressed: !_busy ? () => _copyAs(RequestCodeFormat.curl, capture) : null),
        PopupMenuItem(label: context.tr('Copy as fetch'), onPressed: !_busy ? () => _copyAs(RequestCodeFormat.fetch, capture) : null),
        PopupMenuItem(label: context.tr('Copy as Python requests'), onPressed: !_busy ? () => _copyAs(RequestCodeFormat.pythonRequests, capture) : null),
        PopupMenuItem(label: context.tr('Copy as HTTP raw'), onPressed: !_busy ? () => _copyAs(RequestCodeFormat.rawHttp, capture) : null),
      ]),
      if (httpRuleTarget) PopupMenuItem(glyph: AppGlyphs.split, label: context.tr('Compare with...'),
        onPressed: !_busy ? _compare : null),
      if (diagnosticActions.length == 1) diagnosticActions.single
      else if (diagnosticActions.length > 1) PopupMenuItem(glyph: AppGlyphs.speed, label: context.tr('Diagnostics'), subItems: diagnosticActions),
      if (linked) PopupMenuItem(glyph: AppGlyphs.block, label: context.tr('Close underlying connection'),
        onPressed: _canClose(box, connection, present) ? () => _closeConnection(connectionId, shared: true) : null),
    ], children: [
      if (error != null) ErrorState(error, retry: refresh),
      if (!loaded && error == null) const Center(child: ActivityIndicator()),
      if (loaded) ...[
        if (_part == 'Overview' || capture.domainOnly || capture.streamMessage || capture.rawTCP ||
            _part == 'Connection' || _part == 'TLS' || _part == 'Messages')
          _captureHero(capture),
        ...(_part == 'Connection'
          ? _connectionPart(capture, connection, present)
          : _part == 'TLS' && capture.tlsInspection != null
            ? _tlsPart(capture.tlsInspection!)
          : _part == 'Messages' && capture.streamParent
            ? _messagesPart(box, capture, connection)
          : !capture.domainOnly && !capture.streamMessage && !capture.rawTCP && _part == 'Overview'
            ? _overviewPart(capture)
            : _messagePart(box, capture)),
      ],
    ]);
  }

  Widget _captureHero(_Capture capture) {
    final colors = context.colorScheme;
    final method = capture.method;
    final protocol = capture.protocol;
    final url = capture.url;
    final originalUrl = capture.originalUrl;
    final typeBadge = capture.contentTypeBadgeText;
    final showProtocol = protocol.isNotEmpty && protocol.toUpperCase() != method.toUpperCase();
    final (stateLabel, stateTone) = capture.domainOnly
        ? (context.tr('Domain only'), RecordTone.neutral)
        : capture.status > 0
            ? ('${capture.status}', httpStatusTone(capture.status))
            : !capture.complete
                ? (context.tr('Active'), RecordTone.accent)
                : capture.stream && capture.errorText.isEmpty
                    ? (context.tr('Complete'), RecordTone.success)
                    : capture.errorText.isNotEmpty
                        ? (context.tr('Error'), RecordTone.error)
                        : ('', RecordTone.neutral);
    final showActive = (!capture.complete && capture.status > 0) || (capture.streamParent && capture.streamActive);
    final startedAt = capture.startedAt;
    final metrics = <Widget>[
      if (startedAt != null && startedAt > 0) _heroMetric(AppGlyphs.clock, localDate(startedAt)),
      _heroMetric(AppGlyphs.speed, '${capture.durationMs} ms'),
      if (!capture.domainOnly && capture.requestBytes > 0)
        _heroMetric(AppGlyphs.arrowUp, bytes(capture.requestBytes), iconColor: colors.primary),
      if (!capture.domainOnly && capture.responseBytes > 0)
        _heroMetric(AppGlyphs.arrowDown, bytes(capture.responseBytes), iconColor: colors.success),
    ];
    return Card(
      key: const ValueKey('request-detail-hero'),
      shape: AppShape.xl,
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
        Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (method.isNotEmpty) RecordLabel(label: method, tone: httpMethodTone(method)),
          if (stateLabel.isNotEmpty) RecordLabel(label: stateLabel, tone: stateTone),
          if (showProtocol) RecordLabel(label: protocol),
          if (typeBadge != null) RecordLabel(label: typeBadge),
          if (showActive) RecordLabel(label: context.tr('Active'), tone: RecordTone.success),
          if (capture.metadata['injected'] == true) RecordLabel(label: context.tr('Injected'), tone: RecordTone.warning),
          if (capture.metadata['dropped'] == true) RecordLabel(label: context.tr('Dropped'), tone: RecordTone.error),
        ]),
        if (url.isNotEmpty) PressSurface(
          key: const ValueKey('request-detail-url'),
          shape: AppShape.md,
          fill: SurfaceLevel.block.colorOf(colors),
          onPressed: () => _copy(url),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
              Expanded(child: RecordUrlText(
                url,
                style: AppTextStyle.subheadline.of(context).copyWith(color: colors.onSurface),
              )),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: GlyphIcon(AppGlyphs.copy, size: 14, color: colors.onSurfaceVariant),
              ),
            ]),
          ),
        ),
        if (originalUrl.isNotEmpty && originalUrl != url) PressSurface(
          shape: AppShape.md,
          fill: SurfaceLevel.block.colorOf(colors),
          onPressed: () => _copy(originalUrl),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 2, children: [
                Text(
                  context.tr('Original URL'),
                  style: AppTextStyle.caption1.of(context).copyWith(color: colors.onSurfaceVariant),
                ),
                RecordUrlText(
                  originalUrl,
                  style: AppTextStyle.footnote.of(context).copyWith(color: colors.onSurfaceVariant),
                ),
              ])),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: GlyphIcon(AppGlyphs.copy, size: 13, color: colors.onSurfaceVariant),
              ),
            ]),
          ),
        ),
        Wrap(spacing: 12, runSpacing: 6, children: metrics),
        if (capture.errorText.isNotEmpty) _heroCallout(
          glyph: AppGlyphs.error,
          text: capture.errorText,
          background: colors.errorContainer,
          foreground: colors.onErrorContainer,
        ),
        if (capture.noteText.isNotEmpty) _heroCallout(
          glyph: AppGlyphs.info,
          text: capture.noteText,
          background: colors.warningContainer,
          foreground: colors.onWarningContainer,
        ),
      ]),
    );
  }

  Widget _heroMetric(Glyph glyph, String text, {Color? iconColor}) {
    final colors = context.colorScheme;
    return Row(mainAxisSize: MainAxisSize.min, spacing: 4, children: [
      GlyphIcon(glyph, size: 12, color: iconColor ?? colors.onSurfaceVariant),
      Flexible(child: Text(
        text,
        style: AppTextStyle.caption1.of(context).toTabular.copyWith(color: colors.onSurfaceVariant),
      )),
    ]);
  }

  Widget _heroCallout({
    required Glyph glyph,
    required String text,
    required Color background,
    required Color foreground,
  }) => PressSurface(
    shape: AppShape.md,
    fill: background,
    onPressed: () => _copy(text),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: GlyphIcon(glyph, size: 15, color: foreground),
        ),
        Expanded(child: Text(
          text,
          style: AppTextStyle.footnote.of(context).copyWith(color: foreground),
        )),
      ]),
    ),
  );

  Widget? _partTabs(_Capture capture, bool linked) {
    final cookieCount = capture.totalCookies;
    final viewingSubpart = (_part == 'Connection' && linked) || (_part == 'TLS' && capture.tlsInspection != null);
    final primaryTabs = <(String, String, String?)>[
      if (capture.domainOnly) ...[
        if (viewingSubpart) ...[
          ('Response', context.tr('Details'), null),
          if (capture.tlsInspection != null) ('TLS', 'TLS', null),
          if (linked) ('Connection', context.tr('Connection'), null),
        ],
      ] else if (capture.streamMessage) ...[
        if (viewingSubpart) ...[
          ('Message', context.tr('Message'), null),
          if (capture.tlsInspection != null) ('TLS', 'TLS', null),
          if (linked) ('Connection', context.tr('Connection'), null),
        ],
      ] else if (capture.rawTCP) ...[
        ('Request', context.tr('Client → Server'), null),
        ('Response', context.tr('Server → Client'), null),
        if (capture.streamParent) ('Messages', context.tr('Messages'), null),
      ] else ...[
        ('Overview', context.tr('Overview'), null),
        ('Request', context.tr('Request'), null),
        ('Response', context.tr('Response'), null),
        if (!capture.stream) ('Cookies', context.tr('Cookies'), cookieCount > 0 ? '$cookieCount' : null),
        if (capture.streamParent) ('Messages', context.tr('Messages'), null),
      ],
    ];
    if (primaryTabs.length < 2) return null;
    final colors = context.colorScheme;
    final activePart = _part == 'Connection' && linked
        ? 'Connection'
        : _part == 'TLS' && capture.tlsInspection != null
            ? 'TLS'
            : _part == 'Messages' && capture.streamParent
                ? 'Messages'
                : capture.streamMessage
                    ? 'Message'
                    : capture.domainOnly
                        ? 'Response'
                        : capture.rawTCP && _part == 'Overview'
                            ? 'Response'
                            : _part;
    Widget segmentTab(String part, String label, String? badge, bool selected) => Semantics(
      selected: selected,
      button: true,
      child: PressSurface(
        key: ValueKey('detail-part-$part'),
        shape: AppShape.full,
        fill: selected ? colors.primary : Colors.transparent,
        onPressed: () => _selectPart(part),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 38),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, spacing: 5, children: [
              Flexible(child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.footnote.of(context, emphasized: selected).copyWith(
                  color: selected ? colors.onPrimary : colors.onSurfaceVariant,
                ),
              )),
              if (badge != null) DecoratedBox(
                decoration: ShapeDecoration(
                  color: selected ? colors.onPrimary.withValues(alpha: 0.2) : colors.primary.opacity15,
                  shape: AppShape.full,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    badge,
                    style: AppTextStyle.caption1.of(context, emphasized: true).toTabular.copyWith(
                      fontSize: 11,
                      color: selected ? colors.onPrimary : colors.primary,
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
    return DecoratedBox(
      key: const ValueKey('request-detail-tabs'),
      decoration: ShapeDecoration(color: SurfaceLevel.block.colorOf(colors), shape: AppShape.full),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(
          spacing: 4,
          children: [
            for (final (part, label, badge) in primaryTabs)
              Expanded(child: segmentTab(part, label, badge, activePart == part)),
          ],
        ),
      ),
    );
  }

  Widget _messageOverview(_Capture capture, Json message, bool response) {
    final colors = context.colorScheme;
    final headers = rows(message['headers']);
    final cookies = capturedCookies(headers, response: response);
    final contentType = contentTypeBadge(capturedHeader(headers, 'content-type'));
    final contentEncoding = capturedHeader(headers, 'content-encoding').trim();
    final bodySize = response ? capture.responseBytes : capture.requestBytes;
    final parsed = parseRecordUrl(capture.url);
    final queryCount = response ? 0 : capturedQueryParams(capture.url).length;
    final reason = capture.status > 0 ? httpStatusReason(capture.status) : '';
    final startLine = response
        ? [capture.protocol, if (capture.status > 0) '${capture.status}', if (reason.isNotEmpty) reason]
            .where((part) => part.isNotEmpty)
            .join(' ')
        : [capture.method, parsed.hasScheme ? parsed.pathWithQuery : capture.url, capture.protocol]
            .where((part) => part.isNotEmpty)
            .join(' ');
    final stats = <(String, RecordTone)>[
      ('${context.tr('Headers')} ${headers.length}', RecordTone.neutral),
      if (!response && queryCount > 0) ('${context.tr('Query')} $queryCount', RecordTone.accent),
      if (cookies.isNotEmpty) ('${response ? 'Set-Cookie' : 'Cookie'} ${cookies.length}', RecordTone.accent),
      ('${context.tr('Body')} ${bytes(bodySize)}', RecordTone.neutral),
      if (contentType != null) (contentType, RecordTone.neutral),
      if (response && contentEncoding.isNotEmpty) (contentEncoding, RecordTone.neutral),
    ];
    return Card(
      key: ValueKey('detail-message-overview-${response ? 'response' : 'request'}'),
      shape: AppShape.xl,
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 10, children: [
        if (startLine.isNotEmpty) PressSurface(
          shape: AppShape.md,
          fill: SurfaceLevel.block.colorOf(colors),
          onPressed: () => _copy(startLine),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
              Expanded(child: Text(
                startLine,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.footnote.of(context, emphasized: true).toJetBrainsMono.copyWith(color: colors.onSurface),
              )),
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: GlyphIcon(AppGlyphs.copy, size: 13, color: colors.onSurfaceVariant),
              ),
            ]),
          ),
        ),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final (label, tone) in stats) RecordLabel(label: label, tone: tone),
        ]),
      ]),
    );
  }

  List<Widget> _connectionPart(_Capture capture, Json? connection, bool present) {
    final fallbackRows = capture.detailMetadata;
    return [
      const SizedBox(height: 8),
      if (connection != null) ConnectionInfo(connection: connection, present: present)
      else generateSection(title: context.tr('Connection'), items: [
        if (fallbackRows.isEmpty) ...[
          if (capture.protocol.isNotEmpty) DetailRow.text(title: context.tr('Protocol'), value: capture.protocol),
          if (capture.startedAt != null && capture.startedAt! > 0)
            DetailRow.text(title: context.tr('Created'), value: localDate(capture.startedAt)),
        ] else
          for (final row in fallbackRows.entries)
            DetailRow.text(
              title: context.tr(row.key),
              value: _summaryValue(row.key, row.value),
              stacked: _stackedRows.contains(row.key),
              monospace: _monospaceRows.contains(row.key),
            ),
      ]),
      _RelatedRequests(connectionId: capture.connectionId, connection: connection, currentId: widget.id),
    ];
  }

  List<Widget> _tlsPart(TlsInspection tls) {
    final colors = context.colorScheme;
    final validity = tls.validity();
    final (validityLabel, validityColor) = switch (validity) {
      CertificateValidity.valid => ('Valid', colors.primary),
      CertificateValidity.expiringSoon => ('Expires soon', colors.tertiary),
      CertificateValidity.expired => ('Expired', colors.error),
      CertificateValidity.notYetValid => ('Not yet valid', colors.error),
      CertificateValidity.unknown => ('', colors.onSurfaceVariant),
    };
    final sans = tls.allSans;
    return [
      KeyedSubtree(
        key: const ValueKey('tls-handshake-section'),
        child: generateSection(
          title: context.tr('TLS handshake'),
          items: [
            if (tls.serverName.isNotEmpty)
              DetailRow.text(title: context.tr('Server name (SNI)'), value: tls.serverName, stacked: true, monospace: true),
            if (tls.upstreamServerName.isNotEmpty && tls.upstreamServerName != tls.serverName)
              DetailRow.text(title: context.tr('Upstream SNI'), value: tls.upstreamServerName, stacked: true, monospace: true),
            if (tls.clientVersion.isNotEmpty)
              DetailRow.text(title: context.tr('Client TLS'), value: tls.clientVersion),
            if (tls.clientCipherSuite.isNotEmpty)
              DetailRow.text(title: context.tr('Client cipher'), value: tls.clientCipherSuite, stacked: true, monospace: true),
            if (tls.clientAlpn.isNotEmpty)
              DetailRow.text(title: context.tr('Client ALPN'), value: tls.clientAlpn, monospace: true),
            if (tls.upstreamVersion.isNotEmpty)
              DetailRow.text(title: context.tr('Upstream TLS'), value: tls.upstreamVersion),
            if (tls.upstreamCipherSuite.isNotEmpty)
              DetailRow.text(title: context.tr('Upstream cipher'), value: tls.upstreamCipherSuite, stacked: true, monospace: true),
            if (tls.upstreamAlpnKnown)
              DetailRow.text(
                title: context.tr('Upstream ALPN'),
                value: tls.upstreamAlpn.isEmpty ? context.tr('None') : tls.upstreamAlpn,
                monospace: tls.upstreamAlpn.isNotEmpty,
              ),
            ListItem(
              key: const ValueKey('tls-copy-report'),
              leading: const GlyphIcon(AppGlyphs.copy),
              title: Text(context.tr('Copy TLS report')),
              onTap: () => _copy(tls.toCopyText()),
            ),
          ],
        ),
      ),
      if (tls.hasCertificate)
        KeyedSubtree(
          key: const ValueKey('tls-cert-section'),
          child: generateSection(
            title: context.tr('Upstream certificate'),
            items: [
              if (validityLabel.isNotEmpty)
                DetailRow(
                  title: context.tr('Certificate status'),
                  value: Text(context.tr(validityLabel), style: TextStyle(color: validityColor)),
                  copyText: context.tr(validityLabel),
                ),
              if (tls.subject.isNotEmpty)
                DetailRow.text(title: context.tr('Subject'), value: tls.subject, stacked: true, monospace: true),
              if (tls.issuer.isNotEmpty)
                DetailRow.text(title: context.tr('Issuer'), value: tls.issuer, stacked: true, monospace: true),
              if (tls.notBeforeMs != null && tls.notBeforeMs! > 0)
                DetailRow.text(title: context.tr('Valid from'), value: localDate(tls.notBeforeMs)),
              if (tls.notAfterMs != null && tls.notAfterMs! > 0)
                DetailRow.text(title: context.tr('Valid until'), value: localDate(tls.notAfterMs)),
              if (tls.serialNumber.isNotEmpty)
                DetailRow.text(title: context.tr('Serial number'), value: tls.serialNumber, stacked: true, monospace: true),
              if (tls.publicKeyAlgorithm.isNotEmpty)
                DetailRow.text(title: context.tr('Public key'), value: tls.publicKeyAlgorithm),
              if (tls.signatureAlgorithm.isNotEmpty)
                DetailRow.text(title: context.tr('Signature algorithm'), value: tls.signatureAlgorithm, stacked: true),
              if (tls.chainLength > 0)
                DetailRow.text(title: context.tr('Certificate chain'), value: '${tls.chainLength}'),
              if (tls.formattedFingerprint.isNotEmpty)
                DetailRow.text(
                  key: const ValueKey('tls-cert-sha256'),
                  title: context.tr('SHA-256 fingerprint'),
                  value: tls.formattedFingerprint,
                  stacked: true,
                  monospace: true,
                ),
            ],
          ),
        ),
      if (sans.isNotEmpty)
        KeyedSubtree(
          key: const ValueKey('tls-san-section'),
          child: generateSection(
            title: '${context.tr('Subject Alternative Names')} (${sans.length})',
            items: [
              for (final san in sans)
                ListItem(
                  title: Text(san, style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13)),
                  onTap: () => _copy(san),
                ),
            ],
          ),
        ),
    ];
  }

  List<Widget> _messagesPart(BoxController box, _Capture capture, Json? connection) => [
    _StreamMessages(
      parentId: widget.id!,
      websocket: capture.websocketFlow,
      streamId: capture.streamId,
      streamActive: capture.streamActive,
      parentStartedAt: capture.startedAt,
      connection: connection,
      canInject: !_busy && box.running && !box.transitioning && capture.streamId.isNotEmpty && capture.streamActive,
    ),
  ];

  List<Widget> _overviewPart(_Capture capture) {
    final colors = context.colorScheme;
    final metadataRows = capture.detailMetadata;
    final routingKeys = const ['Inbound', 'Outbound', 'Original outbound', 'Rule matched', 'Original rule matched', 'Chain'];
    final endpointKeys = const ['Source', 'Destination'];
    final timeAppKeys = const ['Created', 'Closed', 'App'];

    Widget buildRow(String key) => DetailRow.text(
      title: context.tr(key),
      value: _summaryValue(key, metadataRows[key]),
      stacked: _stackedRows.contains(key),
      monospace: _monospaceRows.contains(key),
    );

    final routing = [for (final k in routingKeys) if (metadataRows.containsKey(k)) buildRow(k)];
    final endpoints = [for (final k in endpointKeys) if (metadataRows.containsKey(k)) buildRow(k)];
    final timeApp = [for (final k in timeAppKeys) if (metadataRows.containsKey(k)) buildRow(k)];
    final known = {...routingKeys, ...endpointKeys, ...timeAppKeys};
    final extra = [for (final k in metadataRows.keys) if (!known.contains(k)) buildRow(k)];

    final links = <Widget>[
      if (capture.streamParent) ListItem(
        key: const ValueKey('view-stream-messages'),
        leading: GlyphIcon(AppGlyphs.logs, size: 18, color: colors.primary),
        title: Text(context.tr('View messages')),
        trailing: GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
        onTap: () => _selectPart('Messages'),
      ),
      if (capture.parentId.isNotEmpty) ListItem(
        leading: GlyphIcon(AppGlyphs.link, size: 18, color: colors.primary),
        title: Text(context.tr(capture.websocket ? 'View WebSocket handshake' : 'View TCP stream')),
        trailing: GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
        onTap: () => openPage(context, RequestDetailPage(id: capture.parentId)),
      ),
      if (capture.tlsInspection != null) ListItem(
        key: const ValueKey('view-tls-details'),
        leading: GlyphIcon(AppGlyphs.lock, size: 18, color: colors.primary),
        title: Text(context.tr('View TLS & certificate')),
        subtitle: capture.tlsInspection!.summaryBadge.isEmpty ? null : Text(capture.tlsInspection!.summaryBadge),
        trailing: GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
        onTap: () => _selectPart('TLS'),
      ),
      if (capture.connectionId.isNotEmpty) ListItem(
        key: const ValueKey('view-connection-details'),
        leading: GlyphIcon(AppGlyphs.requests, size: 18, color: colors.primary),
        title: Text(context.tr('View connection')),
        trailing: GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
        onTap: () => _selectPart('Connection'),
      ),
    ];

    return [
      if (!capture.stream) _timingSection(capture),
      if (routing.isNotEmpty) generateSection(items: routing),
      if (endpoints.isNotEmpty) generateSection(items: endpoints),
      if (timeApp.isNotEmpty) generateSection(items: timeApp),
      if (extra.isNotEmpty) generateSection(items: extra),
      if (links.isNotEmpty) generateSection(items: links),
    ];
  }

  List<Widget> _messagePart(BoxController box, _Capture capture) {
    final response = capture.streamMessage ? capture.direction == 'server' : _part != 'Request';
    final message = capture.message(response: response);
    final colors = context.colorScheme;
    final topQuickLinks = <Widget>[
      if (capture.streamParent) ListItem(
        key: const ValueKey('view-stream-messages'),
        leading: GlyphIcon(AppGlyphs.logs, size: 18, color: colors.primary),
        title: Text(context.tr('View messages')),
        trailing: GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
        onTap: () => _selectPart('Messages'),
      ),
      if (capture.parentId.isNotEmpty) ListItem(
        leading: GlyphIcon(AppGlyphs.link, size: 18, color: colors.primary),
        title: Text(context.tr(capture.websocket ? 'View WebSocket handshake' : 'View TCP stream')),
        trailing: GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
        onTap: () => openPage(context, RequestDetailPage(id: capture.parentId)),
      ),
    ];
    final tailLinks = <Widget>[
      if (capture.tlsInspection != null) ListItem(
        key: const ValueKey('view-tls-details'),
        leading: GlyphIcon(AppGlyphs.lock, size: 18, color: colors.primary),
        title: Text(context.tr('View TLS & certificate')),
        subtitle: capture.tlsInspection!.summaryBadge.isEmpty ? null : Text(capture.tlsInspection!.summaryBadge),
        trailing: GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
        onTap: () => _selectPart('TLS'),
      ),
      if (capture.connectionId.isNotEmpty) ListItem(
        key: const ValueKey('view-connection-details'),
        leading: GlyphIcon(AppGlyphs.requests, size: 18, color: colors.primary),
        title: Text(context.tr('View connection')),
        trailing: GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
        onTap: () => _selectPart('Connection'),
      ),
    ];
    final metadataRows = capture.detailMetadata;
    final summaryItems = <Widget>[
      ...topQuickLinks,
      for (final row in metadataRows.entries) DetailRow.text(
        title: context.tr(row.key),
        value: _summaryValue(row.key, row.value),
        stacked: _stackedRows.contains(row.key),
        monospace: _monospaceRows.contains(row.key),
      ),
    ];
    final showSummary = capture.domainOnly || capture.streamMessage || (capture.rawTCP && response);
    final showHttpOverview = !capture.domainOnly && !capture.stream && _part != 'Cookies';
    return [
      if (showSummary && summaryItems.isNotEmpty) Padding(
        padding: const EdgeInsets.only(top: 8),
        child: generateGroup(summaryItems),
      ),
      if (capture.domainOnly)
        Padding(padding: const EdgeInsets.all(12), child: Text(context.tr('No HTTP message was captured for this connection')))
      else if (_part == 'Cookies') ...[
        _cookiesOverview(capture),
        _cookies(capture.request, false),
        _cookies(capture.message(response: true), true),
      ] else ...[
        if (showHttpOverview) _messageOverview(capture, message, response),
        if (!capture.stream && !response) _queryParams(capture.request),
        if (!capture.stream) _headers(message, response),
        if (!capture.stream) _jwtSection(message, capture.preview(response: response), response),
        CapturedBody(key: ValueKey('body-${widget.id}-${response ? 'response' : 'request'}'), message: message, preview: capture.preview(response: response),
          captureId: widget.id, direction: response ? 'response' : 'request'),
        if (!capture.stream && rows(message['trailers']).isNotEmpty) _trailers(message),
      ],
      if ((capture.domainOnly || capture.streamMessage || capture.rawTCP) && tailLinks.isNotEmpty) Padding(
        padding: const EdgeInsets.only(top: 12),
        child: generateGroup(tailLinks),
      ),
    ];
  }
}

class _RelatedRequests extends StatefulWidget {
  const _RelatedRequests({required this.connectionId, this.connection, this.currentId});
  final String connectionId;
  final String? currentId;
  final Json? connection;
  @override State<_RelatedRequests> createState() => _RelatedRequestsState();
}

class _RelatedRequestsState extends State<_RelatedRequests> {
  int _limit = _pageSize;

  Widget _item(BuildContext context, Json item) {
    final colors = context.colorScheme;
    final current = item['id'] == widget.currentId;
    final method = item['method']?.toString() ?? '';
    final protocol = item['protocol']?.toString() ?? '';
    final status = (item['status'] as num?)?.toInt() ?? 0;
    final duration = (item['durationMs'] as num?)?.toInt();
    final meta = [
      if (protocol.isNotEmpty) protocol,
      if (duration != null) '$duration ms',
    ].join(' · ');
    return ListItem(
      key: ValueKey('related:${item['id']}'),
      title: RecordUrlText(
        item['url']?.toString() ?? '',
        domainMaxLines: 1,
        pathMaxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTextStyle.subheadline.of(context).copyWith(color: colors.onSurface),
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (method.isNotEmpty) RecordLabel(label: method, tone: httpMethodTone(method)),
          if (status > 0) RecordLabel(label: '$status', tone: httpStatusTone(status)),
          if (meta.isNotEmpty) Text(
            meta,
            style: AppTextStyle.caption1.of(context).toTabular.copyWith(color: colors.onSurfaceVariant),
          ),
          if (current) RecordLabel(label: context.tr('Current request'), tone: RecordTone.accent),
        ]),
      ),
      trailing: current ? null : GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
      onTap: current ? null
        : () => openPage(context, RequestDetailPage(id: item['id'].toString(), connection: widget.connection)),
    );
  }

  @override Widget build(BuildContext context) {
    if (widget.connectionId.isEmpty) return const SizedBox.shrink();
    if (context.box.remote) return Padding(padding: const EdgeInsets.all(12),
      child: Text(context.tr('HTTP debugging is only available for the local service'), style: context.listSubtitleStyle));
    return CapturePoll(method: 'capture.query', load: loadCapturePage, identity: widget.connectionId,
      arguments: {'query': '', 'connectionId': widget.connectionId, 'limit': _limit},
      builder: (context, snapshot, error, refresh) {
        final page = json(snapshot?['page']);
        final items = page['items'] as List<Json>? ?? const [];
        return generateSection(title: context.tr('Related captured requests'), items: [
          if (error != null) ErrorState(error, retry: refresh),
          if (snapshot == null && error == null) const Center(child: ActivityIndicator()),
          if (snapshot != null && items.isEmpty) ListItem(title: Text(context.tr('No captured requests for this connection'))),
          for (final item in items.take(_limit)) _item(context, item),
          if (page['hasMore'] == true)
            TextButton(onPressed: () => setState(() => _limit += _pageSize), child: Text(context.tr('Show more'))),
        ]);
      });
  }
}

class _StreamMessages extends StatefulWidget {
  const _StreamMessages({
    required this.parentId,
    required this.websocket,
    required this.streamId,
    required this.streamActive,
    required this.canInject,
    this.parentStartedAt,
    this.connection,
  });

  final String parentId;
  final bool websocket;
  final String streamId;
  final bool streamActive;
  final bool canInject;
  final num? parentStartedAt;
  final Json? connection;

  @override State<_StreamMessages> createState() => _StreamMessagesState();
}

class _StreamMessagesState extends State<_StreamMessages> {
  final _search = TextEditingController();
  String _direction = '';
  int _opcode = 0;
  bool _oldestFirst = true;
  int _limit = _pageSize;

  @override void dispose() {
    _search.dispose();
    super.dispose();
  }

  Widget _chip({required String keyId, required String label, required bool selected, required VoidCallback onPressed}) {
    final colors = context.colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: PressSurface(
        key: ValueKey(keyId),
        shape: AppShape.full,
        fill: selected ? colors.primary : SurfaceLevel.block.colorOf(colors),
        onPressed: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Text(
            label,
            style: context.listCaptionStyle.copyWith(color: selected ? colors.onPrimary : colors.onSurface),
          ),
        ),
      ),
    );
  }

  Widget _messageItem(BuildContext context, Json item, int sequence) {
    final colors = context.colorScheme;
    final direction = item['direction']?.toString() ?? '';
    final isServer = direction == 'server';
    final opcode = (item['opcode'] as num?)?.toInt() ?? 0;
    final titleParts = <String>[
      '#$sequence',
      context.tr(_directionLabel(direction)),
      if (widget.websocket) context.tr(opcode == 2 ? 'Binary' : 'Text'),
      if (item['injected'] == true) context.tr('Injected'),
      if (item['dropped'] == true) context.tr('Dropped'),
    ];
    final timestamp = formatStreamTimestamp(item['startedAt']);
    final delta = formatStreamDelta(item['startedAt'], widget.parentStartedAt);
    final size = bytes(item['bytes'] as num? ?? 0);
    final errorText = item['error']?.toString() ?? '';
    final subtitleParts = <String>[
      if (timestamp.isNotEmpty) timestamp,
      if (delta.isNotEmpty) delta,
      size,
      if (errorText.isNotEmpty) errorText,
    ];
    return ListItem(
      key: ValueKey('stream-msg:${item['id']}'),
      leading: GlyphIcon(
        isServer ? AppGlyphs.arrowDown : AppGlyphs.arrowUp,
        size: 18,
        color: isServer ? colors.secondary : colors.primary,
      ),
      title: Text(titleParts.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitleParts.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
      onTap: () => openPage(context, RequestDetailPage(id: item['id'].toString(), connection: widget.connection)),
    );
  }

  @override Widget build(BuildContext context) {
    if (widget.parentId.isEmpty) return const SizedBox.shrink();
    if (context.box.remote) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(context.tr('HTTP debugging is only available for the local service'), style: context.listSubtitleStyle),
      );
    }
    final queryText = buildStreamMessageQuery(_search.text);
    final hasFilter = _direction.isNotEmpty || _opcode != 0 || queryText.isNotEmpty;
    final arguments = <String, dynamic>{
      'parentId': widget.parentId,
      'query': queryText,
      'sort': _oldestFirst ? 'Oldest' : 'Created',
      if (_direction.isNotEmpty) 'direction': _direction,
      if (_opcode != 0) 'opcode': _opcode,
      'limit': _limit,
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
      Card(
        key: const ValueKey('stream-messages-controls'),
        shape: AppShape.xl,
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 10, children: [
          TextField(
            key: const ValueKey('stream-messages-search'),
            controller: _search,
            onChanged: (_) => setState(() => _limit = _pageSize),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: context.tr('Search message payloads'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              suffixIcon: _search.text.isEmpty ? null : IconButton(
                tooltip: context.tr('Clear search'),
                icon: const GlyphIcon(AppGlyphs.close, size: 16),
                onPressed: () {
                  _search.clear();
                  setState(() => _limit = _pageSize);
                },
              ),
            ),
          ),
          Wrap(spacing: 8, runSpacing: 8, children: [
            _chip(
              keyId: 'stream-dir-all',
              label: context.tr('All'),
              selected: _direction.isEmpty,
              onPressed: () => setState(() { _direction = ''; _limit = _pageSize; }),
            ),
            _chip(
              keyId: 'stream-dir-client',
              label: '↑ ${context.tr('Client')}',
              selected: _direction == 'client',
              onPressed: () => setState(() { _direction = _direction == 'client' ? '' : 'client'; _limit = _pageSize; }),
            ),
            _chip(
              keyId: 'stream-dir-server',
              label: '↓ ${context.tr('Server')}',
              selected: _direction == 'server',
              onPressed: () => setState(() { _direction = _direction == 'server' ? '' : 'server'; _limit = _pageSize; }),
            ),
            if (widget.websocket) ...[
              _chip(
                keyId: 'stream-opcode-text',
                label: context.tr('Text'),
                selected: _opcode == 1,
                onPressed: () => setState(() { _opcode = _opcode == 1 ? 0 : 1; _limit = _pageSize; }),
              ),
              _chip(
                keyId: 'stream-opcode-binary',
                label: context.tr('Binary'),
                selected: _opcode == 2,
                onPressed: () => setState(() { _opcode = _opcode == 2 ? 0 : 2; _limit = _pageSize; }),
              ),
            ],
            _chip(
              keyId: 'stream-order-toggle',
              label: context.tr(_oldestFirst ? 'Oldest first' : 'Newest first'),
              selected: false,
              onPressed: () => setState(() => _oldestFirst = !_oldestFirst),
            ),
            if (widget.canInject)
              _chip(
                keyId: 'stream-timeline-inject',
                label: context.tr('Inject message'),
                selected: false,
                onPressed: () => openPage(
                  context,
                  StreamInjectionPage(
                    streamId: widget.streamId,
                    websocket: widget.websocket,
                    direction: _direction == 'server' ? 'server' : 'client',
                    opcode: _opcode == 2 ? 2 : 1,
                  ),
                ),
              ),
          ]),
        ]),
      ),
      CapturePoll(
        method: 'capture.query',
        load: loadCapturePage,
        identity: widget.parentId,
        arguments: arguments,
        builder: (context, snapshot, error, refresh) {
          final page = json(snapshot?['page']);
          final items = page['items'] as List<Json>? ?? const [];
          final total = (page['total'] as num?)?.toInt() ?? items.length;
          final stats = summarizeStreamMessages(items, total: total);
          final sectionTitle = snapshot == null
            ? context.tr('Messages')
            : '${context.tr('Messages')} (${stats.total}) · ↑ ${stats.clientCount} · ↓ ${stats.serverCount} · ${bytes(stats.totalBytes)}';
          return generateSection(
            title: sectionTitle,
            items: [
              if (error != null) ErrorState(error, retry: refresh),
              if (snapshot == null && error == null) const Center(child: ActivityIndicator()),
              if (snapshot != null && items.isEmpty)
                ListItem(title: Text(context.tr(hasFilter ? 'No matching messages' : 'No stream messages captured yet'))),
              for (var i = 0; i < items.length && i < _limit; i++)
                _messageItem(context, items[i], _oldestFirst ? i + 1 : math.max(1, total - i)),
              if (page['hasMore'] == true)
                TextButton(
                  key: const ValueKey('stream-messages-more'),
                  onPressed: () => setState(() => _limit += _pageSize),
                  child: Text(context.tr('Show more')),
                ),
            ],
          );
        },
      ),
    ]);
  }
}

class _RequestFiltersPage extends StatefulWidget {
  const _RequestFiltersPage({required this.initial, this.observedPackages = const []});
  final RequestFilters initial;
  final List<String> observedPackages;
  @override State<_RequestFiltersPage> createState() => _RequestFiltersPageState();
}

class _RequestFiltersPageState extends State<_RequestFiltersPage> {
  static const _methods = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'];
  static const _statuses = [('2xx', '2xx'), ('3xx', '3xx'), ('4xx', '4xx'), ('5xx', '5xx'), ('err', 'Error')];
  static const _types = [
    ('json', 'JSON'), ('html', 'HTML'), ('form', 'Form'), ('sse', 'SSE'),
    ('image', 'Image'), ('text', 'Text'), ('ws', 'WebSocket'), ('tcp', 'TCP'),
  ];
  static const _slowThresholds = [(200, '>= 200 ms'), (500, '>= 500 ms'), (1000, '>= 1000 ms')];

  late String? _method = widget.initial.method;
  late String? _status = widget.initial.status;
  late String? _type = widget.initial.type;
  late int? _minMs = widget.initial.minMs;
  late final _app = TextEditingController(text: widget.initial.app);
  late final _host = TextEditingController(text: widget.initial.host);
  late final _header = TextEditingController(text: widget.initial.header);
  late final _body = TextEditingController(text: widget.initial.body);

  @override void dispose() {
    _app.dispose();
    _host.dispose();
    _header.dispose();
    _body.dispose();
    super.dispose();
  }

  List<String> get _selectedApps =>
      _app.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  void _toggleApp(String pkg) {
    final next = _selectedApps;
    if (next.contains(pkg)) {
      next.remove(pkg);
    } else {
      next.add(pkg);
    }
    setState(() => _app.text = next.join(','));
  }

  Future<void> _pickApp() async {
    final picked = await openForm<List<String>>(
      context,
      _AppFilterPickerPage(
        initialSelected: _selectedApps.toSet(),
        observedPackages: widget.observedPackages,
      ),
    );
    if (!mounted || picked == null) return;
    setState(() => _app.text = picked.join(','));
  }

  String _appPickerSummary(BuildContext context) {
    final selected = _selectedApps;
    if (selected.isEmpty) return context.tr('All');
    if (selected.length == 1) return selected.first;
    return '${context.tr('Selected')} ${selected.length}';
  }

  RequestFilters _current() => RequestFilters(
    method: _method,
    status: _status,
    type: _type,
    app: _app.text.trim(),
    host: _host.text.trim(),
    header: _header.text.trim(),
    body: _body.text.trim(),
    minMs: _minMs,
  );

  void _apply() => context.safeNestedPop<RequestFilters>(_current());

  Widget _chipGroup<T>(String title, String prefix, List<(T, String)> options, T? selected, ValueChanged<T?> onChanged) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ListHeader(title: context.tr(title)),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final (value, label) in options)
          Chip(
            key: ValueKey('filter-$prefix-$value'),
            label: context.tr(label),
            selected: selected == value,
            onPressed: () => setState(() => onChanged(selected == value ? null : value)),
          ),
      ]),
    ]);
  }

  @override Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final hasAny = !_current().isEmpty;
    final selectedApps = _selectedApps;
    return FormPage(title: 'Filter requests', onSave: _apply, children: [
      _chipGroup<String>('Method', 'method', [for (final m in _methods) (m, m)], _method, (v) => _method = v),
      _chipGroup<String>('Status', 'status', _statuses, _status, (v) => _status = v),
      _chipGroup<String>('Type', 'type', _types, _type, (v) => _type = v),
      _chipGroup<int>('Slow requests', 'min-ms', _slowThresholds, _minMs, (v) => _minMs = v),
      generateSection(
        title: context.tr('App'),
        items: [
          FormRow(
            key: const ValueKey('filter-app-picker'),
            title: context.tr('Select app'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                Flexible(
                  child: Text(
                    _appPickerSummary(context),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.listSubtitleStyle,
                  ),
                ),
                GlyphIcon(AppGlyphs.chevronForward, size: 16, color: colors.onSurfaceVariant),
              ],
            ),
            onPressed: _pickApp,
          ),
          FormRow(
            title: context.tr('Package name'),
            trailing: FormRowTextField(
              key: const ValueKey('filter-app'),
              controller: _app,
              hintText: 'com.example.app',
              textInputAction: TextInputAction.next,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => setState(() {}),
            ),
          ),
        ],
      ),
      if (widget.observedPackages.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final pkg in widget.observedPackages.take(8))
                Chip(
                  key: ValueKey('filter-app-chip-$pkg'),
                  label: pkg,
                  selected: selectedApps.contains(pkg),
                  onPressed: () => _toggleApp(pkg),
                ),
            ],
          ),
        ),
      generateSection(
        title: context.tr('Match'),
        items: [
          FormRow(title: context.tr('Host'), trailing: FormRowTextField(
            key: const ValueKey('filter-host'), controller: _host,
            hintText: 'api.example.com', keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next, autocorrect: false, enableSuggestions: false,
            onChanged: (_) => setState(() {}),
          )),
          FormRow(title: context.tr('Header'), trailing: FormRowTextField(
            key: const ValueKey('filter-header'), controller: _header,
            hintText: 'Name: Value', textInputAction: TextInputAction.next,
            autocorrect: false, enableSuggestions: false, onChanged: (_) => setState(() {}),
          )),
          FormRow(title: context.tr('Body'), trailing: FormRowTextField(
            key: const ValueKey('filter-body'), controller: _body,
            hintText: context.tr('Text'), textInputAction: TextInputAction.done,
            autocorrect: false, enableSuggestions: false, onChanged: (_) => setState(() {}),
          )),
        ],
      ),
      if (hasAny) generateSection(items: [
        FormRow(key: const ValueKey('filter-reset'), title: context.tr('Reset filters'),
          titleStyle: TextStyle(color: context.colorScheme.error),
          onPressed: () => context.safeNestedPop<RequestFilters>(const RequestFilters())),
      ]),
    ]);
  }
}

class _AppFilterPickerPage extends StatefulWidget {
  const _AppFilterPickerPage({
    required this.initialSelected,
    this.observedPackages = const [],
  });
  final Set<String> initialSelected;
  final List<String> observedPackages;
  @override State<_AppFilterPickerPage> createState() => _AppFilterPickerPageState();
}

class _AppFilterPickerPageState extends State<_AppFilterPickerPage> {
  final _scroll = ScrollController();
  late final Set<String> _selected = Set<String>.of(widget.initialSelected);
  late final Set<String> _observed = widget.observedPackages.toSet();
  Future<List<Json>>? _apps;
  String _query = '';
  bool _system = false;

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _apps ??= _load();
  }

  @override void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<List<Json>> _load({bool refresh = false}) async {
    try {
      return rows(await context.box.call('apps.list', {
        'refresh': refresh,
        'system': _system,
        'nonInternet': false,
      }));
    } catch (_) {
      return const [];
    }
  }

  void _toggle(String package) => setState(() {
    if (!_selected.remove(package)) _selected.add(package);
  });

  List<Json> _mergeAndFilter(List<Json> installed) {
    final byPackage = <String, Json>{};
    for (final app in installed) {
      final pkg = (app['package'] ?? '').toString().trim();
      if (pkg.isEmpty) continue;
      if (!_system && app['system'] == true && !_selected.contains(pkg) && !_observed.contains(pkg)) continue;
      byPackage[pkg] = {'package': pkg, 'name': (app['name'] ?? pkg).toString()};
    }
    for (final pkg in [..._selected, ...widget.observedPackages]) {
      byPackage.putIfAbsent(pkg, () => {'package': pkg, 'name': pkg});
    }
    final words = _query.toLowerCase().trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final list = byPackage.values.where((app) {
      if (words.isEmpty) return true;
      final hay = '${app['name']} ${app['package']}'.toLowerCase();
      return words.every(hay.contains);
    }).toList();
    list.sort((a, b) {
      final aPkg = a['package'] as String, bPkg = b['package'] as String;
      final sel = (_selected.contains(bPkg) ? 1 : 0) - (_selected.contains(aPkg) ? 1 : 0);
      if (sel != 0) return sel;
      final obs = (_observed.contains(bPkg) ? 1 : 0) - (_observed.contains(aPkg) ? 1 : 0);
      if (obs != 0) return obs;
      final name = a['name'].toString().toLowerCase().compareTo(b['name'].toString().toLowerCase());
      return name != 0 ? name : aPkg.compareTo(bPkg);
    });
    return list;
  }

  @override Widget build(BuildContext context) {
    return FutureBuilder<List<Json>>(
      future: _apps,
      builder: (context, snapshot) {
        final loading = !snapshot.hasData;
        final apps = _mergeAndFilter(snapshot.data ?? const []);
        return Scaffold(
          title: context.tr('Select app'),
          isLoading: loading,
          searchInBar: true,
          searchState: AppBarSearchState(onSearch: (query) => setState(() => _query = query)),
          confirmationAction: IconButtonData(
            glyph: AppGlyphs.check,
            tooltip: context.tr('Done'),
            onPressed: () => context.safeNestedPop<List<String>>(_selected.toList()..sort()),
          ),
          menuItems: [
            PopupMenuItem(
              glyph: AppGlyphs.appsList,
              label: context.tr('Show system apps'),
              checked: _system,
              onPressed: () => setState(() {
                _system = !_system;
                _apps = _load();
              }),
            ),
            if (_selected.isNotEmpty)
              PopupMenuItem(
                glyph: AppGlyphs.broom,
                label: context.tr('Clear'),
                onPressed: () => setState(() => _selected.clear()),
              ),
          ],
          body: loading && apps.isEmpty
              ? const Center(child: ActivityIndicator.page())
              : NullStatusSwitcher(
                  isEmpty: apps.isEmpty,
                  isSearching: _query.trim().isNotEmpty,
                  nullStatus: NullStatus(label: context.tr('No results'), illustration: NullStatusIllustration.apps),
                  child: Scrollbar(
                    controller: _scroll,
                    child: ListView.builder(
                      controller: _scroll,
                      itemCount: apps.length,
                      itemExtent: 72 * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.4),
                      padding: EdgeInsets.only(top: context.contentTopPadding, bottom: context.bottomInset),
                      itemBuilder: (context, index) {
                        final app = apps[index], package = app['package'] as String;
                        return ListItem.checkbox(
                          key: ValueKey('app-filter-item-$package'),
                          leading: PackageIcon(package: package),
                          title: Text(app['name'].toString(), maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(package, maxLines: 1, overflow: TextOverflow.ellipsis),
                          value: _selected.contains(package),
                          onChanged: (_) => _toggle(package),
                        );
                      },
                    ),
                  ),
                ),
        );
      },
    );
  }
}
