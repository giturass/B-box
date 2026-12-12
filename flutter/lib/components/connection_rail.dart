// Rail row and vertical timeline/path layout adapted from FlClash v0.9.6-pre.3+1
// views/connection/tracker_detail_parts.dart, tracker_info_detail.dart, and
// tracker_timeline.dart (GPL-3.0). Adapted to sing-box/libbox connection fields
// and local httpdebug capture timings without fabricating Mihomo-only telemetry.
import '../widgets.dart';
import 'record.dart';

/// sing-box's `Connection.chain` is emitted leaf-first (reversed from
/// `metadata.OutboundChain` in `core/common/trafficcontrol/tracker.go`).
/// Reversing restores forwarding order: top group -> nested group -> leaf outbound.
List<String> forwardConnectionChain(Json connection) {
  final raw = (connection['chain'] as List? ?? const [])
      .map((item) => item.toString().trim())
      .where((item) => item.isNotEmpty)
      .toList();
  if (raw.isNotEmpty) {
    return raw.reversed.toList();
  }
  final outbound = (connection['outbound']?.toString() ?? '').trim();
  return outbound.isEmpty ? const [] : [outbound];
}

enum RailMark { step, end, error }

const _railLabelGap = 4.0;

/// A row of a connection's path or timeline, its mark on a continuous vertical
/// rail aligned with the title line.
class ConnectionRailRow extends StatelessWidget {
  const ConnectionRailRow({
    super.key,
    required this.title,
    this.subtitle = '',
    this.labels = const [],
    this.trailing,
    this.mark = RailMark.step,
    this.first = false,
    this.last = false,
    this.onPressed,
  });

  final String title;
  final String subtitle;
  final List<Widget> labels;
  final Widget? trailing;
  final RailMark mark;
  final bool first;
  final bool last;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final subtitleStyle = context.listSubtitleStyle;
    final trailing = this.trailing;
    final insets = context.listInsets;
    final opens = onPressed != null;
    final subtitleLineHeight = subtitle.isEmpty && labels.isEmpty
        ? 0.0
        : MediaQuery.textScalerOf(context).scale(subtitleStyle.fontSize ?? 13) *
                  (subtitleStyle.height ?? 1.35) +
              (labels.isEmpty ? 0.0 : _railLabelGap);
    return CustomPaint(
      foregroundPainter: _RailPainter(
        x: insets.leading + listLeadingSlotWidth / 2,
        subtitleLine: subtitleLineHeight,
        ring: colorScheme.outline,
        line: Divider.colorOf(context),
        fill: switch (mark) {
          RailMark.step => null,
          RailMark.end => colorScheme.primary,
          RailMark.error => colorScheme.error,
        },
        above: !first,
        below: !last,
        textDirection: Directionality.of(context),
      ),
      child: DecorationListItem(
        separated: false,
        onPressed: onPressed,
        contentPadding: opens ? ListItem.chevronPaddingOf(context) : null,
        leading: const SizedBox(width: listLeadingSlotWidth),
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: mark == RailMark.end ? AppTextStyle.emphasis : null,
        ),
        subtitle: subtitle.isEmpty && labels.isEmpty
            ? null
            : DefaultTextStyle.merge(
                style: subtitleStyle.toTabular,
                child: Padding(
                  padding: EdgeInsets.only(top: labels.isEmpty ? 0 : _railLabelGap),
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      if (subtitle.isNotEmpty) Text(subtitle),
                      ...labels,
                    ],
                  ),
                ),
              ),
        trailing: trailing == null && !opens
            ? null
            : DefaultTextStyle.merge(
                style: subtitleStyle.toTabular,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    ?trailing,
                    if (opens) const GlyphIcon(Glyphs.chevronForward),
                  ],
                ),
              ),
      ),
    );
  }
}

class _RailPainter extends CustomPainter {
  const _RailPainter({
    required this.x,
    required this.subtitleLine,
    required this.ring,
    required this.line,
    required this.fill,
    required this.above,
    required this.below,
    required this.textDirection,
  });

  static const _radius = 5.0;
  static const _stroke = 1.7;
  static const _rail = 1.5;
  static const _gap = 3.0;

  final double x;
  final double subtitleLine;
  final Color ring;
  final Color line;
  final Color? fill;
  final bool above;
  final bool below;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final dx = textDirection == TextDirection.rtl ? size.width - x : x;
    final dy = ((size.height - subtitleLine) / 2).clamp(
      _radius,
      size.height - _radius,
    );
    final center = Offset(dx, dy);
    final fill = this.fill;
    if (fill != null) {
      canvas.drawCircle(center, _radius, Paint()..color = fill);
    } else {
      canvas.drawCircle(
        center,
        _radius - _stroke / 2,
        Paint()
          ..color = ring
          ..style = PaintingStyle.stroke
          ..strokeWidth = _stroke,
      );
    }
    final paint = Paint()..color = line;
    if (above && dy - _radius - _gap > 0) {
      canvas.drawRect(
        Rect.fromLTRB(dx - _rail / 2, 0, dx + _rail / 2, dy - _radius - _gap),
        paint,
      );
    }
    if (below && dy + _radius + _gap < size.height) {
      canvas.drawRect(
        Rect.fromLTRB(
          dx - _rail / 2,
          dy + _radius + _gap,
          dx + _rail / 2,
          size.height,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_RailPainter oldDelegate) =>
      x != oldDelegate.x ||
      subtitleLine != oldDelegate.subtitleLine ||
      ring != oldDelegate.ring ||
      line != oldDelegate.line ||
      fill != oldDelegate.fill ||
      above != oldDelegate.above ||
      below != oldDelegate.below ||
      textDirection != oldDelegate.textDirection;
}

class _GroupCatalog {
  _GroupCatalog(List<Json> groups) {
    for (final group in groups) {
      final tag = (group['tag']?.toString() ?? '').trim();
      final type = (group['type']?.toString() ?? '').trim();
      if (tag.isNotEmpty) {
        groupTypes[tag] = type;
      }
      final items = group['items'] as List? ?? const [];
      for (final raw in items) {
        final item = json(raw);
        final itemTag = (item['tag']?.toString() ?? '').trim();
        if (itemTag.isEmpty) continue;
        final itemType = (item['type']?.toString() ?? '').trim();
        if (itemType.isNotEmpty) {
          nodeTypes.putIfAbsent(itemTag, () => itemType);
        }
        final delay = (item['delay'] as num?)?.toInt() ?? 0;
        if (delay > 0) {
          if (tag.isNotEmpty) {
            scopedDelays[(tag, itemTag)] = delay;
          }
          nodeDelays.putIfAbsent(itemTag, () => delay);
        }
      }
    }
  }

  final Map<String, String> groupTypes = {};
  final Map<String, String> nodeTypes = {};
  final Map<(String, String), int> scopedDelays = {};
  final Map<String, int> nodeDelays = {};

  bool isGroup(String tag) => groupTypes.containsKey(tag);

  String? typeOf(String tag) {
    final type = groupTypes[tag] ?? nodeTypes[tag];
    return type != null && type.isNotEmpty ? type : null;
  }

  int? delayOf(String tag, {String? groupTag}) {
    if (groupTag != null) {
      final scoped = scopedDelays[(groupTag, tag)];
      if (scoped != null) return scoped;
    }
    return nodeDelays[tag];
  }
}

class _RailEntry {
  const _RailEntry({
    required this.title,
    this.subtitle = '',
    this.labels = const [],
    this.trailing,
    this.mark = RailMark.step,
    this.onPressed,
  });

  final String title;
  final String subtitle;
  final List<Widget> labels;
  final Widget? trailing;
  final RailMark mark;
  final VoidCallback? onPressed;
}

List<Widget> _buildRailItems(List<_RailEntry> entries) => [
  for (final (index, entry) in entries.indexed)
    ConnectionRailRow(
      title: entry.title,
      subtitle: entry.subtitle,
      labels: entry.labels,
      trailing: entry.trailing,
      mark: index == entries.length - 1 && entry.mark == RailMark.step
          ? RailMark.end
          : entry.mark,
      first: index == 0,
      last: index == entries.length - 1,
      onPressed: entry.onPressed,
    ),
];

/// Forwarding path of a sing-box connection from app/inbound through rule and
/// outbound groups to the exit node.
class ConnectionPathSection extends StatelessWidget {
  const ConnectionPathSection({super.key, required this.connection});

  final Json connection;

  @override
  Widget build(BuildContext context) {
    final groups = context.watchBox(BoxAspect.groups).proxyGroups;
    final catalog = _GroupCatalog(groups);
    final process = json(connection['process']);
    final packages = (process['packages'] as List? ?? const [])
        .map((item) => item.toString().trim())
        .where((item) => item.isNotEmpty)
        .toList();
    final processPath = (process['path']?.toString() ?? '').trim();
    final processUser = (process['user']?.toString() ?? '').trim();
    final inbound = (connection['inbound']?.toString() ?? '').trim();
    final inboundType = (connection['inboundType']?.toString() ?? '').trim();
    final rule = (connection['rule']?.toString() ?? '').trim();
    final outboundType = (connection['outboundType']?.toString() ?? '').trim();
    final hops = forwardConnectionChain(connection);

    final entries = <_RailEntry>[
      if (packages.isNotEmpty || processPath.isNotEmpty)
        _RailEntry(
          title: packages.isNotEmpty ? packages.join(', ') : processPath,
          subtitle: context.tr(packages.isNotEmpty ? 'App' : 'Process'),
          labels: [
            if (processUser.isNotEmpty) RecordLabel(label: processUser),
          ],
        ),
      if (inbound.isNotEmpty)
        _RailEntry(
          title: inbound,
          subtitle: context.tr('Inbound'),
          labels: [
            if (inboundType.isNotEmpty) RecordLabel(label: inboundType),
          ],
        ),
      if (rule.isNotEmpty || hops.isNotEmpty)
        _RailEntry(
          title: rule.isNotEmpty ? rule : context.tr('Default route'),
          subtitle: context.tr('Rule matched'),
        ),
      for (final (step, name) in hops.indexed)
        _hopEntry(
          context,
          catalog: catalog,
          name: name,
          isGroup: catalog.isGroup(name) || step < hops.length - 1,
          parentGroup: step > 0 ? hops[step - 1] : null,
          fallbackType: step == hops.length - 1 ? outboundType : '',
          nodeSubtitle: context.tr(hops.length > 1 ? 'Proxy node' : 'Outbound'),
        ),
    ];
    if (entries.isEmpty) return const SizedBox.shrink();
    return KeyedSubtree(
      key: const ValueKey('connection-path-section'),
      child: generateSection(
        title: context.tr('Connection path'),
        items: _buildRailItems(entries),
      ),
    );
  }
}

/// Lifecycle timeline of a sing-box connection using only facts reported by
/// libbox (`inbound`, `rule`, `chain`, `network`/`protocol`, `createdAt`,
/// `closedAt`, traffic totals) and the active session's cached group metadata.
class ConnectionTimeline extends StatelessWidget {
  const ConnectionTimeline({
    super.key,
    required this.connection,
    required this.present,
  });

  final Json connection;
  final bool present;

  @override
  Widget build(BuildContext context) {
    final groups = context.watchBox(BoxAspect.groups).proxyGroups;
    final catalog = _GroupCatalog(groups);
    final inbound = (connection['inbound']?.toString() ?? '').trim();
    final inboundType = (connection['inboundType']?.toString() ?? '').trim();
    final rule = (connection['rule']?.toString() ?? '').trim();
    final outboundType = (connection['outboundType']?.toString() ?? '').trim();
    final network = (connection['network']?.toString() ?? '').trim();
    final protocol = (connection['protocol']?.toString() ?? '').trim();
    final showProtocol =
        protocol.isNotEmpty && protocol.toLowerCase() != network.toLowerCase();
    final destination = (connection['destination']?.toString() ?? '').trim();
    final displayDestination =
        (connection['displayDestination']?.toString() ?? '').trim();
    final target = destination.isNotEmpty ? destination : displayDestination;
    final createdAt = (connection['createdAt'] as num?)?.toInt() ?? 0;
    final closedAt = (connection['closedAt'] as num?)?.toInt() ?? 0;
    final closed = closedAt > 0;
    final uploadTotal = connection['uploadTotal'] as num? ?? 0;
    final downloadTotal = connection['downloadTotal'] as num? ?? 0;
    final hops = forwardConnectionChain(connection);
    final trafficLabels = [
      RecordLabel(label: '${context.tr('Download')} ${bytes(downloadTotal)}'),
      RecordLabel(label: '${context.tr('Upload')} ${bytes(uploadTotal)}'),
    ];
    final createdText = createdAt > 0 ? recordTime(createdAt) : '';

    final entries = <_RailEntry>[
      if (inbound.isNotEmpty)
        _RailEntry(
          title: inbound,
          subtitle: context.tr('Inbound'),
          labels: [
            if (inboundType.isNotEmpty) RecordLabel(label: inboundType),
          ],
          trailing: createdText.isEmpty ? null : Text(createdText),
        ),
      if (rule.isNotEmpty || hops.isNotEmpty)
        _RailEntry(
          title: rule.isNotEmpty ? rule : context.tr('Default route'),
          subtitle: context.tr('Rule matched'),
          labels: [
            if (hops.isNotEmpty) RecordLabel(label: '→ ${hops.first}'),
          ],
          trailing: inbound.isEmpty && createdText.isNotEmpty
              ? Text(createdText)
              : null,
        ),
      if (hops.length > 1)
        _chainedNodeTimelineEntry(context, catalog, hops, outboundType),
      if (target.isNotEmpty || network.isNotEmpty)
        _RailEntry(
          title: [
            if (network.isNotEmpty) network.toUpperCase(),
            if (target.isNotEmpty) target,
          ].join(' '),
          subtitle: context.tr('Connection'),
          labels: [
            if (showProtocol)
              RecordLabel(
                label: protocol.toUpperCase(),
                tone: RecordTone.accent,
              ),
            if (hops.length == 1 && outboundType.isNotEmpty)
              RecordLabel(label: outboundType),
          ],
          trailing: inbound.isEmpty &&
                  rule.isEmpty &&
                  hops.isEmpty &&
                  createdText.isNotEmpty
              ? Text(createdText)
              : null,
        ),
      if (closed)
        _RailEntry(
          title: _closedTitle(context, createdAt, closedAt),
          subtitle: context.tr('Status'),
          labels: trafficLabels,
          trailing: Text(recordTime(closedAt)),
          mark: RailMark.end,
        )
      else if (!present)
        _RailEntry(
          title: context.tr('No longer in recent connections'),
          subtitle: context.tr('Status'),
          labels: trafficLabels,
          mark: RailMark.end,
        )
      else
        _RailEntry(
          title: context.tr('Active'),
          subtitle: context.tr('Status'),
          labels: trafficLabels,
          trailing: Text(context.tr('Now')),
          mark: RailMark.end,
        ),
    ];
    return KeyedSubtree(
      key: const ValueKey('connection-timeline-section'),
      child: generateSection(
        title: context.tr('Timeline'),
        items: _buildRailItems(entries),
      ),
    );
  }

  _RailEntry _chainedNodeTimelineEntry(
    BuildContext context,
    _GroupCatalog catalog,
    List<String> hops,
    String outboundType,
  ) {
    final leaf = hops.last;
    final parentGroup = hops[hops.length - 2];
    final parentType = catalog.typeOf(parentGroup);
    final nodeType = catalog.typeOf(leaf) ?? outboundType;
    final delay = catalog.delayOf(leaf, groupTag: parentGroup);
    return _RailEntry(
      title: leaf,
      subtitle: context.tr('Proxy node'),
      labels: [
        if (parentType != null && parentType.isNotEmpty)
          RecordLabel(label: parentType)
        else if (nodeType.isNotEmpty)
          RecordLabel(label: nodeType),
        if (delay != null)
          RecordLabel(label: '${context.tr('Delay')} $delay ms'),
      ],
    );
  }

  String _closedTitle(BuildContext context, int createdAt, int closedAt) {
    final base = context.tr('Closed');
    if (createdAt <= 0 || closedAt < createdAt) return base;
    return '$base ${_formatLifetime(closedAt - createdAt)}';
  }
}

/// Forwarding path of a captured request, combining captured routing metadata
/// with the linked sing-box connection's `inbound` and `chain` when available.
class CapturePathSection extends StatelessWidget {
  const CapturePathSection({
    super.key,
    required this.packages,
    this.uid,
    required this.rule,
    required this.outbound,
    required this.original,
    this.connection,
  });

  final List<String> packages;
  final Object? uid;
  final String rule;
  final String outbound;
  final bool original;
  final Json? connection;

  @override
  Widget build(BuildContext context) {
    final linked = connection;
    final inbound = linked == null
        ? ''
        : (linked['inbound']?.toString() ?? '').trim();
    final inboundType = linked == null
        ? ''
        : (linked['inboundType']?.toString() ?? '').trim();
    final outboundType = linked == null
        ? ''
        : (linked['outboundType']?.toString() ?? '').trim();
    final hops = linked != null && forwardConnectionChain(linked).isNotEmpty
        ? forwardConnectionChain(linked)
        : (outbound.isNotEmpty ? [outbound] : const <String>[]);
    final resolvedRule = rule.isNotEmpty
        ? rule
        : (linked?['rule']?.toString() ?? '').trim();

    if (packages.isEmpty &&
        inbound.isEmpty &&
        resolvedRule.isEmpty &&
        hops.isEmpty) {
      return const SizedBox.shrink();
    }

    final groups = context.watchBox(BoxAspect.groups).proxyGroups;
    final catalog = _GroupCatalog(groups);
    final uidText = uid?.toString().trim() ?? '';

    final entries = <_RailEntry>[
      if (packages.isNotEmpty)
        _RailEntry(
          title: packages.join(', '),
          subtitle: context.tr('App'),
          labels: [
            if (uidText.isNotEmpty && uidText != '0')
              RecordLabel(label: 'UID $uidText'),
          ],
        ),
      if (inbound.isNotEmpty)
        _RailEntry(
          title: inbound,
          subtitle: context.tr('Inbound'),
          labels: [
            if (inboundType.isNotEmpty) RecordLabel(label: inboundType),
          ],
        ),
      if (resolvedRule.isNotEmpty)
        _RailEntry(
          title: resolvedRule,
          subtitle: context.tr(
            original ? 'Original rule matched' : 'Rule matched',
          ),
        ),
      for (final (step, name) in hops.indexed)
        _hopEntry(
          context,
          catalog: catalog,
          name: name,
          isGroup: catalog.isGroup(name) || step < hops.length - 1,
          parentGroup: step > 0 ? hops[step - 1] : null,
          fallbackType: step == hops.length - 1 ? outboundType : '',
          nodeSubtitle: context.tr(
            original
                ? 'Original outbound'
                : (hops.length > 1 ? 'Proxy node' : 'Outbound'),
          ),
        ),
    ];
    return KeyedSubtree(
      key: const ValueKey('capture-path-section'),
      child: generateSection(
        title: context.tr('Connection path'),
        items: _buildRailItems(entries),
      ),
    );
  }
}

/// Phase timeline of a captured HTTP/stream exchange built from real local
/// `httpdebug` timings (`dnsMs`, `connectMs`, `tlsMs`, `sendMs`, `waitMs`,
/// `receiveMs`), `startedAt`, `durationMs`, TLS inspection, and completion state.
class CaptureTimeline extends StatelessWidget {
  const CaptureTimeline({
    super.key,
    required this.startedAt,
    required this.durationMs,
    required this.timings,
    required this.tlsBadge,
    required this.status,
    required this.errorText,
    required this.complete,
    required this.streamActive,
  });

  final num? startedAt;
  final int durationMs;
  final Json? timings;
  final String tlsBadge;
  final int status;
  final String errorText;
  final bool complete;
  final bool streamActive;

  @override
  Widget build(BuildContext context) {
    final startMs = startedAt?.toInt() ?? 0;
    final raw = timings;
    int readMs(String key) => raw == null ? -1 : ((raw[key] as num?)?.toInt() ?? -1);
    final phases = [
      (label: 'DNS lookup', ms: readMs('dnsMs'), key: 'dns'),
      (label: 'TCP connect', ms: readMs('connectMs'), key: 'connect'),
      (label: 'TLS handshake', ms: readMs('tlsMs'), key: 'tls'),
      (label: 'Send request', ms: readMs('sendMs'), key: 'send'),
      (label: 'Wait (TTFB)', ms: readMs('waitMs'), key: 'wait'),
      (label: 'Receive response', ms: readMs('receiveMs'), key: 'receive'),
    ].where((phase) => phase.ms >= 0).toList();

    if (phases.isEmpty && startMs <= 0 && durationMs <= 0 && errorText.isEmpty) {
      return const SizedBox.shrink();
    }

    final reused =
        raw != null &&
        readMs('connectMs') < 0 &&
        readMs('tlsMs') < 0 &&
        readMs('waitMs') >= 0;

    final timestamps = <DateTime?>[];
    final entries = <_RailEntry>[];

    if (phases.isNotEmpty) {
      var offset = 0;
      var reusedTagged = false;
      for (final phase in phases) {
        timestamps.add(
          startMs > 0
              ? DateTime.fromMillisecondsSinceEpoch(startMs + offset)
              : null,
        );
        final labels = <Widget>[
          if (phase.key == 'tls' && tlsBadge.isNotEmpty)
            RecordLabel(label: tlsBadge, tone: RecordTone.accent),
          if (reused && !reusedTagged && (phase.key == 'send' || phase.key == 'wait')) ...[
            RecordLabel(label: context.tr('Connection reused')),
          ],
        ];
        if (reused && (phase.key == 'send' || phase.key == 'wait')) {
          reusedTagged = true;
        }
        entries.add(
          _RailEntry(
            title: context.tr(phase.label),
            subtitle: '+${phase.ms} ms',
            labels: labels,
          ),
        );
        offset += phase.ms;
      }
    } else if (startMs > 0) {
      timestamps.add(DateTime.fromMillisecondsSinceEpoch(startMs));
      entries.add(
        _RailEntry(
          title: context.tr('Started'),
          subtitle: context.tr('Request'),
          labels: [
            if (tlsBadge.isNotEmpty)
              RecordLabel(label: tlsBadge, tone: RecordTone.accent),
          ],
        ),
      );
    }

    final failed = errorText.isNotEmpty;
    final inProgress = !failed && (!complete || streamActive);
    final endMs = startMs > 0 && durationMs > 0 ? startMs + durationMs : 0;
    timestamps.add(
      !inProgress && endMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(endMs)
          : null,
    );
    entries.add(
      _RailEntry(
        title: context.tr(
          failed
              ? 'Failed'
              : inProgress
              ? 'In progress'
              : 'Completed',
        ),
        subtitle: context.tr('Status'),
        labels: [
          if (failed)
            RecordLabel(label: errorText, tone: RecordTone.error)
          else if (status > 0)
            RecordLabel(label: '$status', tone: httpStatusTone(status)),
          if (durationMs > 0)
            RecordLabel(label: '${context.tr('Total')} $durationMs ms'),
        ],
        mark: failed ? RailMark.error : RailMark.end,
      ),
    );

    final timeLabels = _railTimeLabels(
      timestamps,
      nowLabel: inProgress ? context.tr('Now') : '',
    );
    final rows = [
      for (final (index, entry) in entries.indexed)
        _RailEntry(
          title: entry.title,
          subtitle: entry.subtitle,
          labels: entry.labels,
          trailing: timeLabels[index].isEmpty ? null : Text(timeLabels[index]),
          mark: entry.mark,
        ),
    ];

    return KeyedSubtree(
      key: const ValueKey('capture-timeline-section'),
      child: generateSection(
        title: context.tr('Timeline'),
        items: _buildRailItems(rows),
      ),
    );
  }
}

_RailEntry _hopEntry(
  BuildContext context, {
  required _GroupCatalog catalog,
  required String name,
  required bool isGroup,
  required String? parentGroup,
  required String fallbackType,
  required String nodeSubtitle,
}) {
  if (isGroup) {
    final type = catalog.typeOf(name);
    return _RailEntry(
      title: name,
      subtitle: context.tr('Proxy group'),
      labels: [
        if (type != null && type.isNotEmpty) RecordLabel(label: type),
      ],
    );
  }
  final type = catalog.typeOf(name) ?? fallbackType;
  final delay = catalog.delayOf(name, groupTag: parentGroup);
  return _RailEntry(
    title: name,
    subtitle: nodeSubtitle,
    labels: [
      if (type.isNotEmpty) RecordLabel(label: type),
    ],
    trailing: delay == null
        ? null
        : Text(
            '$delay ms',
            style: TextStyle(color: context.colorScheme.delayColor(delay))
                .toTabular,
          ),
  );
}

/// Formats each new second as `HH:MM:SS` and subsequent events within the same
/// second as `.mmm`, matching FlClash's timeline labels.
List<String> _railTimeLabels(
  List<DateTime?> times, {
  String nowLabel = '',
}) {
  String two(int n) => n.toString().padLeft(2, '0');
  int? shownSecond;
  final result = <String>[];
  for (var i = 0; i < times.length; i++) {
    final at = times[i]?.toLocal();
    if (at == null) {
      result.add(i == times.length - 1 ? nowLabel : '');
      continue;
    }
    final second = at.millisecondsSinceEpoch ~/ Duration.millisecondsPerSecond;
    result.add(
      second == shownSecond
          ? '.${at.millisecond.toString().padLeft(3, '0')}'
          : '${two(at.hour)}:${two(at.minute)}:${two(at.second)}',
    );
    shownSecond = second;
  }
  return result;
}

String _formatLifetime(int milliseconds) {
  if (milliseconds < 1000) return '${milliseconds}ms';
  final seconds = milliseconds / 1000;
  if (seconds < 60) {
    return '${seconds.toStringAsFixed(seconds < 10 ? 1 : 0)}s';
  }
  final totalSeconds = milliseconds ~/ 1000;
  final minutes = totalSeconds ~/ 60;
  final remSeconds = totalSeconds % 60;
  if (minutes < 60) return '${minutes}m ${remSeconds}s';
  final hours = minutes ~/ 60;
  final remMinutes = minutes % 60;
  return '${hours}h ${remMinutes}m';
}
