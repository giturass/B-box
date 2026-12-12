// Adapted from FlClash v0.9.6-pre.3+1 views/dashboard/widgets/ip_score.dart
// and views/dashboard/widgets/labels.dart (GPL-3.0).
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../common/ip_quality_models.dart';
import '../widgets.dart';
import 'dashboard_chip.dart';

extension IpQualityLevelView on IpQualityLevel {
  Color statusColor(BuildContext context) => switch (this) {
    IpQualityLevel.good => context.colorScheme.success,
    IpQualityLevel.normal => context.colorScheme.warning,
    IpQualityLevel.risky => context.colorScheme.error,
  };

  Color fill(BuildContext context) => switch (this) {
    IpQualityLevel.good => context.colorScheme.successFill,
    IpQualityLevel.normal => context.colorScheme.warningFill,
    IpQualityLevel.risky => context.colorScheme.errorFill,
  };

  DashboardChipTone get chipTone => switch (this) {
    IpQualityLevel.good => DashboardChipTone.ok,
    IpQualityLevel.normal => DashboardChipTone.warn,
    IpQualityLevel.risky => DashboardChipTone.error,
  };
}

class IpScoreDial extends StatefulWidget {
  const IpScoreDial({super.key, required this.quality, required this.failed});

  final IpQuality? quality;
  final bool failed;

  @override
  State<IpScoreDial> createState() => _IpScoreDialState();
}

class _IpScoreDialState extends State<IpScoreDial>
    with SingleTickerProviderStateMixin {
  static const _figureHeight = 60.0;

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  );
  late final CurvedAnimation _scan = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeInOut,
  );

  bool get _loading => widget.quality == null && !widget.failed;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(IpScoreDial oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    _scan.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _sync() {
    if (!_loading || context.disableAnimations) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final quality = widget.quality;
    final failed = widget.failed;
    final loading = _loading;
    final colorScheme = context.colorScheme;
    final score = quality?.score;
    final level = quality?.level;
    final labelStyle = AppTextStyle.subheadline.of(context, emphasized: true);
    final backdrop = context.surfaceLevel.colorOf(colorScheme);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        heightFactor: 1,
        child: SizedBox.fromSize(
          size: _DialPainter.size,
          child: CustomPaint(
            painter: _DialPainter(
              scan: loading && !context.disableAnimations ? _scan : null,
              highlight: Color.alphaBlend(
                colorScheme.onSurfaceVariant.withValues(alpha: 0.45),
                backdrop,
              ),
              score: score,
              bands: [
                for (final band in IpQualityLevel.values.reversed)
                  band.fill(context),
              ],
              fill: level?.fill(context),
              idle: colorScheme.surfaceContainerHighest,
              knob: backdrop,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(32, 54, 32, 0),
              child: Column(
                children: [
                  if (loading)
                    const SizedBox(
                      height: _figureHeight,
                      child: Center(child: SkeletonPill(width: 72, height: 48)),
                    )
                  else
                    SizedBox(
                      height: _figureHeight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          score?.toString() ?? '—',
                          maxLines: 1,
                          style: AppTextStyle.custom(
                            context,
                            size: 56,
                            leading: _figureHeight,
                            weight: FontWeight.w700,
                          ).toTabular,
                        ),
                      ),
                    ),
                  const SizedBox(height: 4),
                  if (loading)
                    SkeletonText(width: 80, style: labelStyle)
                  else
                    Flexible(
                      child: Text(
                        failed
                            ? context.tr('IP quality unavailable')
                            : level == null
                            ? context.tr('Score unavailable')
                            : '${context.tr('Score')} · ${context.tr(level.label)}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: labelStyle.copyWith(
                          color: failed
                              ? colorScheme.error
                              : level?.statusColor(context) ??
                                    colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DialPainter extends CustomPainter {
  const _DialPainter({
    required this.scan,
    required this.highlight,
    required this.score,
    required this.bands,
    required this.fill,
    required this.idle,
    required this.knob,
  }) : super(repaint: scan);

  static const _scanSpan = 0.64;
  static const _radius = 100.0;
  static const _stroke = 14.0;
  static const _knobRadius = 11.0;
  static const _gap = 6.0;
  static const _start = math.pi * 5 / 6;
  static const _sweep = math.pi * 4 / 3;

  /// The open end hangs half a radius under the center.
  static const size = Size(
    (_radius + _knobRadius) * 2,
    _radius * 1.5 + _knobRadius * 2,
  );

  static const _limits = [0, ipScoreNormal, ipScoreGood, 100];

  final Animation<double>? scan;
  final Color highlight;
  final int? score;

  /// From the lowest scores up.
  final List<Color> bands;
  final Color? fill;
  final Color idle;
  final Color knob;

  double _angle(num score) => _start + _sweep * score / 100;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, _radius + _knobRadius);
    final circle = Rect.fromCircle(center: center, radius: _radius);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round;
    // The round caps reach half a stroke past each end of an arc.
    const inset = (_stroke + _gap) / 2 / _radius;

    void arc(double start, double end, Color color) => canvas.drawArc(
      circle,
      start,
      math.max(0.001, end - start),
      false,
      paint..color = color,
    );

    final score = this.score;
    for (var i = 0; i < bands.length; i++) {
      arc(
        _angle(_limits[i]) + (i == 0 ? 0 : inset),
        _angle(_limits[i + 1]) - (i == bands.length - 1 ? 0 : inset),
        score == null ? idle : bands[i].withValues(alpha: 0.24),
      );
    }
    if (scan case final scan?) {
      final from = _start + (_sweep - _scanSpan) * scan.value;
      arc(from, from + _scanSpan, highlight);
    }
    final fill = this.fill;
    if (score == null || fill == null) {
      return;
    }
    final end = _angle(score);
    arc(_start, end, fill);
    final tip = center + Offset.fromDirection(end, _radius);
    canvas
      ..drawCircle(tip, _knobRadius, Paint()..color = fill)
      ..drawCircle(tip, _knobRadius / 2, Paint()..color = knob);
  }

  @override
  bool shouldRepaint(_DialPainter oldDelegate) =>
      scan != oldDelegate.scan ||
      highlight != oldDelegate.highlight ||
      score != oldDelegate.score ||
      fill != oldDelegate.fill ||
      idle != oldDelegate.idle ||
      knob != oldDelegate.knob ||
      !listEquals(bands, oldDelegate.bands);
}

class IpScoreBreakdown extends StatelessWidget {
  const IpScoreBreakdown({super.key, required this.quality});

  final IpQuality? quality;

  @override
  Widget build(BuildContext context) {
    final quality = this.quality;
    final scored = quality?.score != null;
    final points = {
      if (quality != null && scored)
        for (final (:flag, :points) in quality.deductions) flag: points,
    };
    return generateSection(
      title: context.tr('Score breakdown'),
      items: [
        _ScoreRow(
          title: quality == null
              ? const SkeletonText(width: 48)
              : Text(context.tr(quality.type.label)),
          subtitle: context.tr('IP type'),
          value: switch (points[null]) {
            _ when quality == null => null,
            final points? => '−$points',
            null => scored ? context.tr('No deductions') : '—',
          },
          color: points[null] == null ? null : context.colorScheme.onSurface,
        ),
        for (final flag in IpFlag.values)
          if (quality?.tallyOf(flag) case final tally
              when tally?.reporters != 0)
            _flagRow(context, flag, tally, points[flag]),
      ],
    );
  }

  Widget _flagRow(
    BuildContext context,
    IpFlag flag,
    IpFlagTally? tally,
    int? points,
  ) {
    final title = Text(context.tr(flag.label));
    return switch (tally) {
      null => _ScoreRow(title: title),
      (hits: 0, reporters: _) => _ScoreRow(
        title: title,
        value: context.tr('Clean'),
      ),
      (:final hits, :final reporters) => _ScoreRow(
        title: title,
        subtitle: context
            .tr('{hits} of {reporters} sources')
            .replaceAll('{hits}', '$hits')
            .replaceAll('{reporters}', '$reporters'),
        value: points == null ? '—' : '−$points',
        color: flag == IpFlag.tor || flag == IpFlag.abuser
            ? context.colorScheme.error
            : context.colorScheme.warning,
      ),
    };
  }
}

class _ScoreRow extends StatelessWidget {
  const _ScoreRow({required this.title, this.subtitle, this.value, this.color});

  final Widget title;
  final String? subtitle;

  /// Null while the lookup runs.
  final String? value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final subtitle = this.subtitle;
    final value = this.value;
    final style = context.listValueStyle.toTabular.copyWith(color: color);
    return DecorationListItem(
      title: title,
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: value == null
          ? SkeletonText(width: 40, style: style)
          : Text(value, style: style),
    );
  }
}
