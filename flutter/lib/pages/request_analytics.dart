import 'dart:async' show unawaited;

import 'package:flutter/services.dart';

import '../common/capture_page.dart';
import '../common/traffic_analytics.dart';
import '../components/record.dart';
import '../widgets.dart';
import 'requests.dart';

const _analyticsSampleLimit = 500;

class RequestAnalyticsPage extends StatefulWidget {
  const RequestAnalyticsPage({
    super.key,
    this.query = '',
    this.filter = 'All',
    this.parents = const {},
  });

  final String query;
  final String filter;
  final Map<String, String> parents;

  @override
  State<RequestAnalyticsPage> createState() => _RequestAnalyticsPageState();
}

class _RequestAnalyticsPageState extends State<RequestAnalyticsPage> {
  Json? _snapshot;
  TrafficAnalytics? _analytics;
  int _capturedTotal = 0;
  int _sampledCount = 0;
  bool _loading = false;
  Object? _error;
  bool _initialized = false;
  int _loadId = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      if (!context.box.remote) {
        unawaited(_load());
      }
    }
  }

  Future<void> _load() async {
    final box = context.box;
    if (box.remote) return;
    final id = ++_loadId;
    final session = box.sessionRevision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final reply = await loadCapturePage(
        box,
        {
          'query': widget.query,
          'filter': widget.filter,
          'sort': 'Created',
          'limit': _analyticsSampleLimit,
          'parents': widget.parents,
        },
        _snapshot,
      );
      if (!mounted || id != _loadId || box.remote || session != box.sessionRevision) return;
      final page = json(reply['page']);
      final items = (page['items'] as List<Json>? ?? const <Json>[]);
      setState(() {
        _snapshot = reply;
        _sampledCount = items.length;
        _capturedTotal = (page['capturedTotal'] as num?)?.toInt() ?? items.length;
        _analytics = computeTrafficAnalytics(items);
        _loading = false;
      });
    } catch (error) {
      if (!mounted || id != _loadId) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  String _scopeText(BuildContext context) {
    final parts = <String>[];
    if (widget.filter != 'All') parts.add(context.tr(widget.filter));
    if (widget.query.trim().isNotEmpty) parts.add(widget.query.trim());
    return parts.join(' · ');
  }

  Future<void> _copy(String text) async {
    final box = context.box;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) box.messages.add(context.tr('Copied'));
  }

  Widget _statusBar(BuildContext context, TrafficStatusCounts counts) {
    final colors = context.colorScheme;
    final segments = <(int, Color)>[
      (counts.s2xx, colors.primary),
      (counts.s3xx, colors.secondary),
      (counts.s4xx, colors.tertiary),
      (counts.s5xx + counts.failed, colors.error),
      (counts.active + counts.other, colors.outline),
    ].where((s) => s.$1 > 0).toList();
    if (segments.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(5),
        child: SizedBox(
          height: 10,
          child: Row(
            children: [
              for (final (count, color) in segments)
                Expanded(
                  flex: count,
                  child: ColoredBox(color: color, child: const SizedBox.expand()),
                ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildBody(BuildContext context, TrafficAnalytics data) {
    final colors = context.colorScheme;
    final scope = _scopeText(context);
    final truncatedSample = _capturedTotal > _sampledCount && _sampledCount >= _analyticsSampleLimit;
    final statusRows = <(String, int, Color?)>[
      if (data.statusCounts.s2xx > 0) ('2xx', data.statusCounts.s2xx, colors.primary),
      if (data.statusCounts.s3xx > 0) ('3xx', data.statusCounts.s3xx, colors.secondary),
      if (data.statusCounts.s4xx > 0) ('4xx', data.statusCounts.s4xx, colors.tertiary),
      if (data.statusCounts.s5xx > 0) ('5xx', data.statusCounts.s5xx, colors.error),
      if (data.statusCounts.failed > 0) (context.tr('Failed'), data.statusCounts.failed, colors.error),
      if (data.statusCounts.active > 0) (context.tr('Active'), data.statusCounts.active, null),
      if (data.statusCounts.other > 0) (context.tr('Other'), data.statusCounts.other, null),
    ];

    return [
      if (scope.isNotEmpty || truncatedSample)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Card(
            key: const ValueKey('analytics-scope'),
            shape: AppShape.xl,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                if (scope.isNotEmpty)
                  Text('${context.tr('Active filter')}: $scope', style: context.listSubtitleStyle),
                if (truncatedSample)
                  Text(
                    context.tr('Analyzing latest {count} of {total} captured requests')
                        .replaceAll('{count}', '$_sampledCount')
                        .replaceAll('{total}', '$_capturedTotal'),
                    style: context.listCaptionStyle,
                  ),
              ],
            ),
          ),
        ),
      KeyedSubtree(
        key: const ValueKey('analytics-overview'),
        child: generateSection(
          title: context.tr('Overview'),
          items: [
            DetailRow.text(title: context.tr('Total requests'), value: '${data.totalRequests}'),
            if (data.completedRequests > 0)
              DetailRow.text(
                title: context.tr('Success rate'),
                value: '${data.successRate.toStringAsFixed(1)}%',
              ),
            DetailRow(
              title: context.tr('Errors'),
              copyText: '${data.errorRequests}',
              value: Text(
                '${data.errorRequests}',
                style: data.errorRequests > 0 ? TextStyle(color: colors.error) : null,
              ),
            ),
            if (data.activeRequests > 0)
              DetailRow.text(title: context.tr('Active'), value: '${data.activeRequests}'),
            DetailRow.text(title: context.tr('Total body size'), value: bytes(data.totalBytes)),
            DetailRow.text(title: context.tr('Average latency'), value: '${data.avgDurationMs} ms'),
            DetailRow.text(
              title: context.tr('Latency percentiles'),
              value: 'P50 ${data.p50DurationMs} ms · P95 ${data.p95DurationMs} ms · Max ${data.maxDurationMs} ms',
              stacked: true,
            ),
            if (data.domainOnlyCount > 0)
              DetailRow.text(title: context.tr('Domain only'), value: '${data.domainOnlyCount}'),
          ],
        ),
      ),
      if (statusRows.isNotEmpty)
        KeyedSubtree(
          key: const ValueKey('analytics-status'),
          child: generateSection(
            title: context.tr('Status breakdown'),
            items: [
              _statusBar(context, data.statusCounts),
              for (final (label, count, color) in statusRows)
                DetailRow(
                  title: label,
                  copyText: '$count',
                  value: Text(
                    '$count (${((count * 100.0) / data.totalRequests).toStringAsFixed(1)}%)',
                    style: color == null ? null : TextStyle(color: color),
                  ),
                ),
            ],
          ),
        ),
      if (data.slowest.isNotEmpty)
        KeyedSubtree(
          key: const ValueKey('analytics-slowest'),
          child: generateSection(
            title: context.tr('Slowest requests'),
            items: [
              for (final req in data.slowest)
                ListItem(
                  key: ValueKey('analytics-slow-${req.id}'),
                  title: Text(
                    req.url,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${req.method} · ${req.status > 0 ? req.status : (req.error.isNotEmpty ? context.tr('Error') : '—')} · ${bytes(req.bytes)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Text(
                    '${req.durationMs} ms',
                    style: AppTextStyle.subheadline.of(context, emphasized: true).copyWith(
                      color: req.durationMs >= 1000 ? colors.error : colors.primary,
                    ),
                  ),
                  onTap: () => openPage(context, RequestDetailPage(id: req.id)),
                ),
            ],
          ),
        ),
      if (data.hosts.isNotEmpty)
        KeyedSubtree(
          key: const ValueKey('analytics-hosts'),
          child: generateSection(
            title: context.tr('Top hosts'),
            items: [
              for (final host in data.hosts)
                ListItem(
                  key: ValueKey('analytics-host-${host.host}'),
                  title: Text(host.host, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    [
                      '${host.requests} ${context.tr('Requests')}',
                      if (host.errors > 0) '${host.errors} ${context.tr('Errors')}',
                      bytes(host.bytes),
                      '${context.tr('Average latency')} ${host.avgDurationMs} ms',
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: host.errors > 0 ? context.listSubtitleStyle.copyWith(color: colors.error) : null,
                  ),
                  onTap: () => _copy(host.host),
                ),
            ],
          ),
        ),
      if (data.types.isNotEmpty)
        KeyedSubtree(
          key: const ValueKey('analytics-types'),
          child: generateSection(
            title: context.tr('Content types'),
            items: [
              for (final type in data.types)
                DetailRow.text(
                  title: type.label,
                  value: '${type.requests} · ${bytes(type.bytes)}',
                ),
            ],
          ),
        ),
      if (data.methods.isNotEmpty)
        KeyedSubtree(
          key: const ValueKey('analytics-methods'),
          child: generateSection(
            title: context.tr('Methods'),
            items: [
              for (final m in data.methods)
                DetailRow.text(title: m.method, value: '${m.requests}'),
            ],
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.connections);
    if (box.remote) {
      return const BoxPage(
        title: 'Traffic analytics',
        children: [EmptyState('HTTP debugging is only available for the local service')],
      );
    }
    final data = _analytics;
    final scope = _scopeText(context);
    return BoxPage(
      title: 'Traffic analytics',
      loading: _loading,
      actions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: context.tr('Refresh'),
          onPressed: _loading ? null : _load,
        ),
        if (data != null && !data.isEmpty)
          IconButtonData(
            glyph: AppGlyphs.copy,
            tooltip: context.tr('Copy analytics report'),
            onPressed: () => _copy(data.toReportText(scope: scope)),
          ),
      ],
      children: [
        if (_error != null)
          ErrorState(_error!, retry: _load)
        else if (data == null)
          const Padding(padding: EdgeInsets.all(32), child: Center(child: ActivityIndicator()))
        else if (data.isEmpty)
          const EmptyState('No captured requests yet')
        else
          ..._buildBody(context, data),
      ],
    );
  }
}
