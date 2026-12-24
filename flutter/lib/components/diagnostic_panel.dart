import 'package:flutter/services.dart';

import '../widgets.dart';
import 'record.dart';

/// Tinted superellipse glyph badge for diagnostic list entries and headers.
class DiagnosticIconBadge extends StatelessWidget {
  const DiagnosticIconBadge(
    this.glyph, {
    super.key,
    this.tone = RecordTone.accent,
    this.size = 34,
    this.iconSize = 18,
  });

  final Glyph glyph;
  final RecordTone tone;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        color: tone.labelContainerColor(context),
        shape: AppShape.all(10),
      ),
      child: GlyphIcon(
        glyph,
        size: iconSize,
        color: tone.labelColor(context),
      ),
    );
  }
}

/// Tonal banner for service-availability notices and real validation/runtime errors.
class DiagnosticBanner extends StatelessWidget {
  const DiagnosticBanner({
    super.key,
    required this.message,
    required this.tone,
    required this.glyph,
  });

  final String message;
  final RecordTone tone;
  final Glyph glyph;

  @override
  Widget build(BuildContext context) {
    final bg = tone.labelContainerColor(context);
    final fg = tone.labelColor(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: ShapeDecoration(
        color: bg,
        shape: AppShape.xl,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        spacing: 12,
        children: [
          GlyphIcon(glyph, size: 18, color: fg),
          Expanded(
            child: Text(
              message,
              style: AppTextStyle.subheadline.of(context).copyWith(color: fg),
            ),
          ),
        ],
      ),
    );
  }
}

/// Full-width primary action button with inline progress indicator when busy.
class DiagnosticRunButton extends StatelessWidget {
  const DiagnosticRunButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
    this.stop = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final bool stop;

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final foreground = stop ? colors.onError : colors.onPrimary;
    final button = FilledButton(
      onPressed: onPressed,
      style: stop
          ? ButtonStyle(
              backgroundColor: WidgetStatePropertyAll(colors.error),
              foregroundColor: WidgetStatePropertyAll(colors.onError),
            )
          : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 8,
        children: [
          if (busy) ActivityIndicator(size: 16, color: foreground),
          Text(label),
        ],
      ),
    );
    return SizedBox(width: double.infinity, child: button);
  }
}

/// Compact inset telemetry tile for displaying key diagnostic metrics.
class DiagnosticMetricTile extends StatelessWidget {
  const DiagnosticMetricTile({
    super.key,
    required this.label,
    required this.value,
    this.monospace = false,
    this.tone,
    this.copyable = false,
  });

  final String label;
  final String value;
  final bool monospace;
  final RecordTone? tone;
  final bool copyable;

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!context.mounted) return;
    context.box.messages.add(context.tr('Copied'));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final valueColor = tone == null ? colors.onSurface : tone!.labelColor(context);
    final baseValueStyle = AppTextStyle.headline
        .of(context, emphasized: true)
        .toTabular
        .copyWith(color: valueColor);
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.caption1.of(context).copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: monospace ? baseValueStyle.toJetBrainsMono : baseValueStyle,
          ),
        ],
      ),
    );
    final fill = SurfaceLevel.inset.colorOf(colors);
    if (copyable && value.isNotEmpty && value != '—') {
      return PressSurface(
        fill: fill,
        shape: AppShape.lg,
        onPressed: () => _copy(context),
        childFills: true,
        child: content,
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(color: fill, shape: AppShape.lg),
      child: content,
    );
  }
}

/// Responsive two-column grid of [DiagnosticMetricTile]s.
class DiagnosticMetricGrid extends StatelessWidget {
  const DiagnosticMetricGrid({
    super.key,
    required this.tiles,
    this.spacing = 10,
  });

  final List<Widget> tiles;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < tiles.length; i += 2) {
      final hasSecond = i + 1 < tiles.length;
      rows.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: spacing,
            children: [
              Expanded(child: tiles[i]),
              if (hasSecond) Expanded(child: tiles[i + 1]),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: spacing,
      children: rows,
    );
  }
}

/// Single timing segment for [DiagnosticTimingBar].
class DiagnosticTimingStage {
  const DiagnosticTimingStage({
    required this.label,
    required this.ms,
    required this.color,
  });

  final String label;
  final int ms;
  final Color color;
}

/// Proportional stage-latency breakdown bar using Prism's [ProportionBar].
class DiagnosticTimingBar extends StatelessWidget {
  const DiagnosticTimingBar({
    super.key,
    required this.stages,
  });

  final List<DiagnosticTimingStage> stages;

  @override
  Widget build(BuildContext context) {
    if (stages.isEmpty) return const SizedBox.shrink();
    final colors = context.colorScheme;
    final captionStyle = AppTextStyle.caption1.of(context).toTabular.copyWith(
      color: colors.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        ProportionBar(
          segments: [
            for (final stage in stages)
              (value: stage.ms > 0 ? stage.ms : 1, color: stage.color),
          ],
        ),
        Wrap(
          spacing: 12,
          runSpacing: 6,
          children: [
            for (final stage in stages)
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 5,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: stage.color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  Text(
                    '${stage.label} ${stage.ms} ms',
                    style: captionStyle,
                  ),
                ],
              ),
          ],
        ),
      ],
    );
  }
}
