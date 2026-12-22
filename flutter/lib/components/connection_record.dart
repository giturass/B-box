import 'package:flutter/services.dart';
import '../widgets.dart';
import 'record.dart';

class ConnectionRecord extends StatelessWidget {
  const ConnectionRecord({super.key, required this.connection, required this.onOpen, this.onClose, this.onKeyword});
  final Json connection;
  final VoidCallback onOpen;
  final VoidCallback? onClose;
  final ValueChanged<String>? onKeyword;

  @override
  Widget build(BuildContext context) {
    final c = connection;
    final colors = context.colorScheme;
    final styles = RecordTextStyles.of(context);
    final closed = (c['closedAt'] as num? ?? 0) > 0;
    final network = (c['network']?.toString() ?? '').trim();
    final protocol = (c['protocol']?.toString() ?? '').trim();
    final showProtocol = protocol.isNotEmpty && protocol.toLowerCase() != network.toLowerCase();
    final packages = json(c['process'])['packages'] as List? ?? const [];
    final destination = c['displayDestination']?.toString() ?? c['destination']?.toString() ?? '—';
    final rule = (c['rule'] as String? ?? '').trim();
    final inbound = (c['inbound'] as String? ?? '').trim();
    final routeSource = rule.isNotEmpty ? rule : inbound;
    final outbound = c['outbound']?.toString() ?? '—';
    final sourceText = packages.isNotEmpty ? packages.join(', ') : (c['source']?.toString() ?? '—');
    return RecordListItem(
      onTap: onOpen,
      header: RecordHeader(
        children: [
          RecordTimestamp(recordTime(c['createdAt'])),
          if (network.isNotEmpty) RecordLabel(
            label: network.toUpperCase(),
            onPressed: onKeyword == null ? null : () => onKeyword!(network),
          ),
          if (showProtocol) RecordLabel(
            label: protocol.toUpperCase(),
            tone: RecordTone.accent,
            onPressed: onKeyword == null ? null : () => onKeyword!(protocol),
          ),
          RecordLabel(
            label: context.tr(closed ? 'Closed' : 'Active'),
            tone: closed ? RecordTone.neutral : RecordTone.success,
          ),
        ],
        trailing: onClose == null ? null : Tooltip(
          message: context.tr('Close this connection'),
          child: Semantics(
            button: true,
            child: PressRegion(
              shape: AppShape.circle,
              onTap: onClose,
              child: SizedBox.square(
                dimension: 28,
                child: Center(child: GlyphIcon(AppGlyphs.block, size: 16, color: colors.onSurfaceVariant)),
              ),
            ),
          ),
        ),
      ),
      body: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 5, children: [
        RecordEndpointText(destination, style: styles.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        Row(spacing: 10, crossAxisAlignment: CrossAxisAlignment.center, children: [
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                if (routeSource.isNotEmpty) ...[
                  TextSpan(text: '$routeSource ', style: styles.secondary),
                  TextSpan(text: '→ ', style: styles.secondary.toJetBrainsMono),
                ],
                TextSpan(
                  text: outbound,
                  style: AppTextStyle.footnote.of(context, emphasized: true).copyWith(color: colors.primary),
                ),
              ]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (sourceText.isNotEmpty && sourceText != '—')
            Flexible(
              child: Text(
                sourceText,
                style: styles.secondary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
              ),
            ),
        ]),
        Wrap(spacing: 14, runSpacing: 4, children: [
          for (final upload in [true, false]) _trafficItem(context, c, upload: upload, closed: closed, styles: styles),
        ]),
      ]),
    );
  }

  Widget _trafficItem(BuildContext context, Json c, {
    required bool upload,
    required bool closed,
    required RecordTextStyles styles,
  }) {
    final colors = context.colorScheme;
    final total = c[upload ? 'uploadTotal' : 'downloadTotal'] as num? ?? 0;
    final speed = closed ? 0 : (c[upload ? 'upload' : 'download'] as num? ?? 0);
    final activeSpeed = speed > 0;
    final arrowColor = activeSpeed ? (upload ? colors.primary : colors.success) : colors.onSurfaceVariant;
    final text = activeSpeed ? '${bytes(total)} · ${bytes(speed)}/s' : bytes(total);
    return Row(mainAxisSize: MainAxisSize.min, spacing: 4, children: [
      GlyphIcon(upload ? AppGlyphs.arrowUp : AppGlyphs.arrowDown, size: 12, color: arrowColor),
      Text(text, style: activeSpeed ? styles.secondary.toTabular.copyWith(color: colors.onSurface) : styles.secondary.toTabular),
    ]);
  }
}

Map<String, dynamic> connectionValues(Json c) {
  final packages = json(c['process'])['packages'] as List? ?? const [];
  final chain = (c['chain'] as List? ?? const [])
      .map((item) => item.toString())
      .where((item) => item.isNotEmpty)
      .toList();
  return {
    'Inbound': c['inbound'],
    'Outbound': c['outbound'],
    'Rule matched': c['rule'],
    if (chain.isNotEmpty) 'Chain': chain.join(' → '),
    'Source': c['source'],
    'Destination': c['displayDestination'] ?? c['destination'],
    'Created': localDate(c['createdAt']),
    if ((c['closedAt'] as num? ?? 0) > 0) 'Closed': localDate(c['closedAt']),
    'App': packages.isEmpty ? null : packages.join(', '),
    'Network': c['network'],
    'Protocol': c['protocol'],
    'Upload': bytes(c['uploadTotal'] as num? ?? 0),
    'Download': bytes(c['downloadTotal'] as num? ?? 0),
  };
}

class ConnectionInfo extends StatelessWidget {
  const ConnectionInfo({super.key, required this.connection, required this.present});
  final Json connection;
  final bool present;

  Future<void> _copy(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    context.box.messages.add(context.tr('Copied'));
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _hero(context),
      ..._detailSections(context),
    ],
  );

  Widget _hero(BuildContext context) {
    final c = connection;
    final colors = context.colorScheme;
    final closed = (c['closedAt'] as num? ?? 0) > 0;
    final network = (c['network']?.toString() ?? '').trim();
    final protocol = (c['protocol']?.toString() ?? '').trim();
    final showProtocol = protocol.isNotEmpty && protocol.toLowerCase() != network.toLowerCase();
    final destination = c['displayDestination']?.toString() ?? c['destination']?.toString() ?? '—';
    final statusLabel = context.tr(!present ? 'No longer in recent connections' : closed ? 'Closed' : 'Active');
    final statusTone = !present ? RecordTone.warning : closed ? RecordTone.neutral : RecordTone.success;
    final destinationBox = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, spacing: 8, children: [
        Expanded(child: RecordEndpointText(
          destination,
          style: AppTextStyle.subheadline.of(context, emphasized: true).copyWith(color: colors.onSurface),
        )),
        if (destination != '—') GlyphIcon(AppGlyphs.copy, size: 14, color: colors.onSurfaceVariant),
      ]),
    );
    return Card(
      key: const ValueKey('connection-info-hero'),
      shape: AppShape.xl,
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 12, children: [
        Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          RecordLabel(label: statusLabel, tone: statusTone),
          if (network.isNotEmpty) RecordLabel(label: network.toUpperCase()),
          if (showProtocol) RecordLabel(label: protocol.toUpperCase(), tone: RecordTone.accent),
        ]),
        if (destination == '—')
          DecoratedBox(
            decoration: ShapeDecoration(color: SurfaceLevel.block.colorOf(colors), shape: AppShape.md),
            child: destinationBox,
          )
        else
          PressSurface(
            shape: AppShape.md,
            fill: SurfaceLevel.block.colorOf(colors),
            onPressed: () => _copy(context, destination),
            child: destinationBox,
          ),
        Row(spacing: 8, children: [
          Expanded(child: _trafficTile(context, upload: true, closed: closed)),
          Expanded(child: _trafficTile(context, upload: false, closed: closed)),
        ]),
      ]),
    );
  }

  Widget _trafficTile(BuildContext context, {required bool upload, required bool closed}) {
    final colors = context.colorScheme;
    final total = connection[upload ? 'uploadTotal' : 'downloadTotal'] as num? ?? 0;
    final speed = closed || !present ? 0 : (connection[upload ? 'upload' : 'download'] as num? ?? 0);
    final activeSpeed = speed > 0;
    final accent = upload ? colors.primary : colors.success;
    return DecoratedBox(
      decoration: ShapeDecoration(color: SurfaceLevel.block.colorOf(colors), shape: AppShape.md),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 2, children: [
          Row(spacing: 4, children: [
            GlyphIcon(upload ? AppGlyphs.arrowUp : AppGlyphs.arrowDown, size: 12, color: activeSpeed ? accent : colors.onSurfaceVariant),
            Flexible(child: Text(
              context.tr(upload ? 'Upload' : 'Download'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption1.of(context).copyWith(color: colors.onSurfaceVariant),
            )),
          ]),
          Text(
            bytes(total),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.subheadline.of(context, emphasized: true).toTabular.copyWith(color: colors.onSurface),
          ),
          if (activeSpeed) Text(
            '${bytes(speed)}/s',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.caption1.of(context).toTabular.copyWith(color: accent),
          ),
        ]),
      ),
    );
  }

  List<Widget> _detailSections(BuildContext context) {
    final c = connection;
    final packages = json(c['process'])['packages'] as List? ?? const [];
    final displayDestination = c['displayDestination']?.toString() ?? '';
    final rawDestination = c['destination']?.toString() ?? '';
    final destination = displayDestination.isNotEmpty ? displayDestination : rawDestination;
    final chain = (c['chain'] as List? ?? const []).map((item) => item.toString()).where((item) => item.isNotEmpty).toList();
    final inbound = c['inbound']?.toString() ?? '';
    final outbound = c['outbound']?.toString() ?? '';
    final rule = c['rule']?.toString() ?? '';
    final source = c['source']?.toString() ?? '';
    final closed = (c['closedAt'] as num? ?? 0) > 0;

    final routing = <Widget>[
      if (inbound.isNotEmpty) DetailRow.text(title: context.tr('Inbound'), value: inbound),
      if (outbound.isNotEmpty) DetailRow.text(title: context.tr('Outbound'), value: outbound),
      if (rule.isNotEmpty) DetailRow.text(title: context.tr('Rule matched'), value: rule),
      if (chain.isNotEmpty) DetailRow.text(title: context.tr('Chain'), value: chain.join(' → ')),
    ];
    final endpoints = <Widget>[
      if (source.isNotEmpty) DetailRow.text(title: context.tr('Source'), value: source, monospace: true),
      if (destination.isNotEmpty) DetailRow.text(title: context.tr('Destination'), value: destination, monospace: true),
      if (rawDestination.isNotEmpty && displayDestination.isNotEmpty && rawDestination != displayDestination)
        DetailRow.text(title: context.tr('Resolved destination'), value: rawDestination, monospace: true),
    ];
    final metadata = <Widget>[
      if ((c['createdAt'] as num? ?? 0) > 0) DetailRow.text(title: context.tr('Created'), value: localDate(c['createdAt'])),
      if (closed) DetailRow.text(title: context.tr('Closed'), value: localDate(c['closedAt'])),
      if (packages.isNotEmpty) DetailRow.text(title: context.tr('App'), value: packages.join(', '), stacked: true),
    ];

    final sections = <List<Widget>>[
      if (routing.isNotEmpty) routing,
      if (endpoints.isNotEmpty) endpoints,
      if (metadata.isNotEmpty) metadata,
    ];
    if (sections.isEmpty) {
      sections.add([
        DetailRow.text(title: context.tr('Destination'), value: '—', monospace: true),
      ]);
    }
    return [
      for (final items in sections) generateSection(items: items),
    ];
  }
}
