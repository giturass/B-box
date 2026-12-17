// Frozen FlClash v0.9.6-pre.3+1 presentation oracle (GPL-3.0) with B-box's
// non-circular clover Twemoji country flag and status-pill/Organization column
// alignment adaptations.
// Extracted from current_outbound.dart, card.dart, style.dart and layout.dart.
// Provider reads and actions are replaced by fixtures; rendering is retained.
// Keep independent of B-box's adapted dashboard components.

import 'dart:math' as math;
import 'dart:ui' show clampDouble, lerpDouble;
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:prism_ui/shapes/shapes.dart' hide Cubic;

const _ipMask = '*****';

class FlClashStatusCard extends StatelessWidget {
  const FlClashStatusCard({
    super.key,
    this.running = true,
    this.suspended = false,
    this.hasProfile = true,
    this.info,
    this.quality,
    this.qualityLoading = false,
    this.phase = ProbePhase.fresh,
  });

  final bool running, suspended, hasProfile, qualityLoading;
  final IpInfo? info;
  final IpQuality? quality;
  final ProbePhase phase;

  void _refresh(String? ip) {}

  @override
  Widget build(BuildContext context) {
    final density = DashboardDensityScope.of(context);
    final isStart = running;
    final suspended = this.suspended;
    final ipInfo = info;
    final phase = this.phase;
    final failed = phase == ProbePhase.failed && ipInfo == null;
    final quality = this.quality;
    final loading = ipInfo == null ? !failed : qualityLoading;
    final metrics = _OutboundMetrics.of(density);
    final appLocalizations = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final (chipLabel, chipTone) = suspended
        ? (appLocalizations.suspended, DashboardChipTone.warn)
        : isStart
        ? (appLocalizations.running, DashboardChipTone.ok)
        : (appLocalizations.notRunning, DashboardChipTone.idle);
    return DashboardCard(
      padding: EdgeInsets.zero,
      semanticLabel: appLocalizations.status,
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipPath(
              clipper: ShapeBorderClipper(
                shape: AppShape.all(dashboardCardRadius(density)),
                textDirection: Directionality.of(context),
              ),
              child: _FlClashGlowBackdrop(
                running: isStart,
                centerFromEnd: metrics.buttonEnd + metrics.buttonSlot / 2,
                buttonSize: metrics.buttonSize,
              ),
            ),
          ),
          Padding(
            padding: metrics.padding,
            child: Row(
              spacing: metrics.gap,
              children: [
                Expanded(
                  child: density.isDesktop
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            DashboardCardHeader(
                              glyph: AppGlyphs.status,
                              title: appLocalizations.status,
                              leading: [
                                DashboardChip(
                                  label: chipLabel,
                                  tone: chipTone,
                                  dot: isStart,
                                ),
                              ],
                            ),
                            SizedBox(height: metrics.ipTop),
                            _ExitRow(
                              info: ipInfo,
                              failed: failed,
                              loading: loading,
                              checking: phase == ProbePhase.probing || qualityLoading,
                              onRefresh: () => _refresh(ipInfo?.ip),
                              quality: quality,
                              active: isStart,
                              metrics: metrics,
                              large: false,
                            ),
                            const Spacer(),
                            _Cells(
                              quality: quality,
                              loading: loading,
                              active: isStart && !suspended,
                              gap: metrics.cellGap,
                            ),
                          ],
                        )
                      : _ReferenceStatusColumn(
                          headerHeight: 26 * DashboardDensityScope.scaleOf(context),
                          headerGap: 8,
                          middleTop: metrics.ipTop,
                          cellsTop: 16,
                          cellGap: metrics.cellGap,
                          textDirection: Directionality.of(context),
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                GlyphIcon(
                                  AppGlyphs.status,
                                  size: DashboardCardHeader.glyphSize,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                                Flexible(
                                  child: Text(
                                    appLocalizations.status,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: DashboardText.mobileCardTitle(context),
                                  ),
                                ),
                              ],
                            ),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: AlignmentDirectional.centerStart,
                              child: DashboardChip(
                                label: chipLabel,
                                tone: chipTone,
                                dot: isStart,
                              ),
                            ),
                            _ExitRow(
                              info: ipInfo,
                              failed: failed,
                              loading: loading,
                              checking: phase == ProbePhase.probing || qualityLoading,
                              onRefresh: () => _refresh(ipInfo?.ip),
                              quality: quality,
                              active: isStart,
                              metrics: metrics,
                              large: true,
                            ),
                            _Cell(
                              label: appLocalizations.runTime,
                              value: isStart && !suspended
                                  ? const _RunTimeValue()
                                  : const _Placeholder(),
                            ),
                            _Cell(
                              label: appLocalizations.ipOrganization,
                              value: switch (quality) {
                                IpQuality(organization: final name?) when name.isNotEmpty =>
                                  _CellText(name),
                                IpQuality(asn: final asn?) => _CellText('AS$asn'),
                                _ when loading => SkeletonText(
                                  width: 96,
                                  style: _cellStyle(context),
                                ),
                                _ => const _Placeholder(),
                              },
                            ),
                          ],
                        ),
                ),
                SizedBox(
                  width: metrics.buttonSlot,
                  child: Center(
                    child: FlClashStartToggle(
                      size: metrics.buttonSize,
                      enabled: hasProfile,
                      running: isStart,
                      suspended: suspended,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ReferenceStatusColumn extends MultiChildRenderObjectWidget {
  const _ReferenceStatusColumn({
    required this.headerHeight,
    required this.headerGap,
    required this.middleTop,
    required this.cellsTop,
    required this.cellGap,
    required this.textDirection,
    required super.children,
  });

  final double headerHeight, headerGap, middleTop, cellsTop, cellGap;
  final TextDirection textDirection;

  @override
  _RenderReferenceStatusColumn createRenderObject(BuildContext context) =>
      _RenderReferenceStatusColumn(
        headerHeight: headerHeight,
        headerGap: headerGap,
        middleTop: middleTop,
        cellsTop: cellsTop,
        cellGap: cellGap,
        textDirection: textDirection,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderReferenceStatusColumn renderObject,
  ) {
    renderObject
      ..headerHeight = headerHeight
      ..headerGap = headerGap
      ..middleTop = middleTop
      ..cellsTop = cellsTop
      ..cellGap = cellGap
      ..textDirection = textDirection;
  }
}

class _ReferenceStatusColumnParentData
    extends ContainerBoxParentData<RenderBox> {}

class _RenderReferenceStatusColumn extends RenderBox
    with
        ContainerRenderObjectMixin<
          RenderBox,
          _ReferenceStatusColumnParentData
        >,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          _ReferenceStatusColumnParentData
        > {
  _RenderReferenceStatusColumn({
    required double headerHeight,
    required double headerGap,
    required double middleTop,
    required double cellsTop,
    required double cellGap,
    required TextDirection textDirection,
  }) : _headerHeight = headerHeight,
       _headerGap = headerGap,
       _middleTop = middleTop,
       _cellsTop = cellsTop,
       _cellGap = cellGap,
       _textDirection = textDirection;

  double _headerHeight, _headerGap, _middleTop, _cellsTop, _cellGap;
  TextDirection _textDirection;

  set headerHeight(double value) {
    if (_headerHeight == value) return;
    _headerHeight = value;
    markNeedsLayout();
  }

  set headerGap(double value) {
    if (_headerGap == value) return;
    _headerGap = value;
    markNeedsLayout();
  }

  set middleTop(double value) {
    if (_middleTop == value) return;
    _middleTop = value;
    markNeedsLayout();
  }

  set cellsTop(double value) {
    if (_cellsTop == value) return;
    _cellsTop = value;
    markNeedsLayout();
  }

  set cellGap(double value) {
    if (_cellGap == value) return;
    _cellGap = value;
    markNeedsLayout();
  }

  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ReferenceStatusColumnParentData) {
      child.parentData = _ReferenceStatusColumnParentData();
    }
  }

  double _xFor(double maxWidth, double start, double childWidth) =>
      _textDirection == TextDirection.rtl ? maxWidth - start - childWidth : start;

  @override
  void performLayout() {
    final maxWidth = constraints.maxWidth;
    final headerLeft = firstChild!;
    final headerChip = childAfter(headerLeft)!;
    final middle = childAfter(headerChip)!;
    final runtimeCell = childAfter(middle)!;
    final organizationCell = childAfter(runtimeCell)!;

    runtimeCell.layout(
      BoxConstraints(maxWidth: math.max(0, maxWidth - _cellGap)),
      parentUsesSize: true,
    );
    headerLeft.layout(
      BoxConstraints(maxWidth: math.max(0, maxWidth - _headerGap)),
      parentUsesSize: true,
    );

    final col2Start = math.min(
      maxWidth,
      math.max(runtimeCell.size.width + _cellGap, headerLeft.size.width + _headerGap),
    );
    final col2MaxWidth = math.max(0.0, maxWidth - col2Start);

    headerChip.layout(
      BoxConstraints(maxWidth: col2MaxWidth, maxHeight: _headerHeight),
      parentUsesSize: true,
    );
    middle.layout(BoxConstraints.tightFor(width: maxWidth), parentUsesSize: true);
    organizationCell.layout(
      BoxConstraints(maxWidth: col2MaxWidth),
      parentUsesSize: true,
    );

    (headerLeft.parentData! as _ReferenceStatusColumnParentData).offset = Offset(
      _xFor(maxWidth, 0, headerLeft.size.width),
      (_headerHeight - headerLeft.size.height) / 2,
    );
    (headerChip.parentData! as _ReferenceStatusColumnParentData).offset = Offset(
      _xFor(maxWidth, col2Start, headerChip.size.width),
      (_headerHeight - headerChip.size.height) / 2,
    );

    final middleY = _headerHeight + _middleTop;
    (middle.parentData! as _ReferenceStatusColumnParentData).offset = Offset(0, middleY);

    final cellsY = middleY + middle.size.height + _cellsTop;
    final cellsHeight = math.max(runtimeCell.size.height, organizationCell.size.height);
    (runtimeCell.parentData! as _ReferenceStatusColumnParentData).offset = Offset(
      _xFor(maxWidth, 0, runtimeCell.size.width),
      cellsY + (cellsHeight - runtimeCell.size.height) / 2,
    );
    (organizationCell.parentData! as _ReferenceStatusColumnParentData).offset = Offset(
      _xFor(maxWidth, col2Start, organizationCell.size.width),
      cellsY + (cellsHeight - organizationCell.size.height) / 2,
    );

    size = constraints.constrain(Size(maxWidth, cellsY + cellsHeight));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}

class _OutboundMetrics {
  const _OutboundMetrics({
    required this.padding,
    required this.gap,
    required this.ipTop,
    required this.cellGap,
    required this.badgeSize,
    required this.ip,
    required this.buttonSize,
    required this.buttonSlot,
    required this.buttonEnd,
  });

  factory _OutboundMetrics.of(DashboardDensity density) => switch (density) {
    DashboardDensity.standard => _OutboundMetrics(
      padding: dashboardCardPadding(density),
      gap: 16,
      ipTop: 10,
      cellGap: 28,
      badgeSize: 48,
      ip: AppTextStyle.title1,
      buttonSize: 104,
      buttonSlot: 120,
      buttonEnd: 22,
    ),
    DashboardDensity.compact => _OutboundMetrics(
      padding: dashboardCardPadding(density),
      gap: 16,
      ipTop: 8,
      cellGap: 22,
      badgeSize: 40,
      ip: AppTextStyle.title2,
      buttonSize: 84,
      buttonSlot: 100,
      buttonEnd: 20,
    ),
    DashboardDensity.mobile => const _OutboundMetrics(
      padding: EdgeInsetsDirectional.fromSTEB(20, 18, 18, 18),
      gap: 10,
      ipTop: 12,
      cellGap: 24,
      badgeSize: 48,
      ip: AppTextStyle.title2,
      buttonSize: 100,
      buttonSlot: 100,
      buttonEnd: 18,
    ),
  };

  final EdgeInsetsGeometry padding;
  final double gap;
  final double ipTop;
  final double cellGap;
  final double badgeSize;
  final AppTextStyle ip;
  final double buttonSize;
  final double buttonSlot;
  final double buttonEnd;
}

class _ExitRow extends StatelessWidget {
  const _ExitRow({
    required this.info,
    required this.failed,
    required this.loading,
    required this.checking,
    required this.onRefresh,
    required this.quality,
    required this.active,
    required this.metrics,
    required this.large,
  });

  final IpInfo? info;
  final bool failed;
  final bool loading;
  final bool checking;
  final VoidCallback onRefresh;
  final IpQuality? quality;
  final bool active;
  final _OutboundMetrics metrics;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final style = DashboardText.figure(
      context,
      metrics.ip,
      color: active ? colorScheme.onSurface : colorScheme.onSurfaceVariant,
    ).copyWith(letterSpacing: 0);
    final info = this.info;
    final appLocalizations = context.appLocalizations;
    final Widget ip = info != null
        ? Tooltip(
            message: appLocalizations.details(appLocalizations.outboundIp),
            child: FocusRing(
              shape: AppShape.xs,
              standsOff: true,
              child: PressRegion(
                onTap: () => showIpQualitySheet(context, ip: info.ip),
                shape: AppShape.xs,
                overlay: PressRegion.focusOverlay,
                child: _IpText(ip: info.ip, style: style),
              ),
            ),
          )
        : failed
        ? Text(
            appLocalizations.serviceFailed,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style.copyWith(color: colorScheme.error),
          )
        : SkeletonText(width: 140, style: style);
    return Row(
      spacing: 12,
      children: [
        _CountryBadge(
          countryCode: info?.countryCode,
          size: metrics.badgeSize,
          active: active,
          checking: checking,
          onRefresh: onRefresh,
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height:
                    metrics.ip.leading * DashboardDensityScope.scaleOf(context),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ip,
                ),
              ),
              const SizedBox(height: 4),
              if (failed)
                SizedBox(
                  height: _chipHeight(large),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      appLocalizations.tapIconToRetry,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DashboardText.label(context),
                    ),
                  ),
                )
              else
                _IpChips(quality: quality, loading: loading, large: large),
            ],
          ),
        ),
      ],
    );
  }
}

class _IpText extends StatelessWidget {
  const _IpText({required this.ip, required this.style});

  final String ip;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final hideIp = ReferenceRuntimeScope.hideIpOf(context);
    return DashboardFitText(hideIp ? _ipMask : ip, style: style);
  }
}

double _chipHeight(bool large) => large ? 28 : 24;

const _chipSkeletonWidths = [48.0, 48.0];

class _IpChips extends StatelessWidget {
  const _IpChips({
    required this.quality,
    required this.loading,
    required this.large,
  });

  final IpQuality? quality;
  final bool loading;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final quality = this.quality;
    final height = _chipHeight(large);
    return SizedBox(
      height: height,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: switch (quality) {
              final quality? => [
                DashboardChip(
                  label: quality.type.shortLabel(context),
                  large: large,
                ),
                DashboardChip(
                  label:
                      '${context.appLocalizations.ipQualityShort} ${quality.level.label(context)}',
                  tone: switch (quality.level) {
                    IpQualityLevel.good => DashboardChipTone.ok,
                    IpQualityLevel.normal => DashboardChipTone.warn,
                    IpQualityLevel.risky => DashboardChipTone.error,
                  },
                  large: large,
                ),
              ],
              null when loading => [
                for (final width in _chipSkeletonWidths)
                  SkeletonPill(width: width, height: height),
              ],
              null => [
                DashboardChip(
                  label: context.appLocalizations.ipTypeUnknown,
                  large: large,
                ),
              ],
            },
          ),
        ),
      ),
    );
  }
}

String? _flagEmoji(String? code) {
  if (code == null) return null;
  final trimmed = code.trim().toUpperCase();
  if (trimmed.length != 2) return null;
  final first = trimmed.codeUnitAt(0);
  final second = trimmed.codeUnitAt(1);
  if (first < 0x41 || first > 0x5A || second < 0x41 || second > 0x5A) {
    return null;
  }
  return String.fromCharCodes([
    0x1F1E6 + (first - 0x41),
    0x1F1E6 + (second - 0x41),
  ]);
}

const _spinPeriod = Duration(milliseconds: 1500);

/// The exit's country on a clover that checks the exit again when tapped and
/// turns while it is being checked.
class _CountryBadge extends StatefulWidget {
  const _CountryBadge({
    required this.countryCode,
    required this.size,
    required this.active,
    required this.checking,
    required this.onRefresh,
  });

  final String? countryCode;
  final double size;
  final bool active;
  final bool checking;
  final VoidCallback onRefresh;

  @override
  State<_CountryBadge> createState() => _CountryBadgeState();
}

class _CountryBadgeState extends State<_CountryBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _turns = AnimationController(
    vsync: this,
    duration: _spinPeriod,
  );
  var _hovered = false;
  var _focused = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _spin();
  }

  @override
  void didUpdateWidget(_CountryBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.checking != widget.checking) {
      _spin();
    }
  }

  @override
  void dispose() {
    _turns.dispose();
    super.dispose();
  }

  void _spin() {
    if (context.disableAnimations) {
      _turns.value = 0;
    } else if (widget.checking) {
      _turns.repeat();
    } else {
      // A clover looks the same every quarter turn, so it stops on the next.
      final rest = (_turns.value * 4).ceil() / 4;
      _turns.animateTo(rest, duration: _spinPeriod * (rest - _turns.value));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final foreground = widget.active
        ? colorScheme.onSurface
        : colorScheme.onSurfaceVariant;
    final enabled = !widget.checking;
    final size = widget.size;
    final code = widget.countryCode;
    final tooltip = context.appLocalizations.retry;
    final color = Color.alphaBlend(
      foreground.withValues(alpha: enabled && _hovered ? 0.08 : 0),
      DashboardColors.of(context).tone2,
    );
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        child: PressRegion(
          onTap: enabled ? widget.onRefresh : null,
          onHover: (value) => setState(() => _hovered = value),
          onFocusChange: (value) => setState(() => _focused = value),
          child: ElasticPress(
            enabled: enabled,
            child: AnimatedBuilder(
              animation: _turns,
              builder: (_, child) => ShapeBadge(
                shape: MaterialShapes.clover4Leaf,
                color: color,
                size: size,
                rotation: _turns.value * 2 * math.pi,
                ring: _focused ? focusRingSide(colorScheme) : null,
                child: child,
              ),
              child: switch (_flagEmoji(code)) {
                final flag? => Semantics(
                    label: code!.trim().toUpperCase(),
                    excludeSemantics: true,
                    child: MediaQuery.withNoTextScaling(
                      child: EmojiText(
                        flag,
                        maxLines: 1,
                        style: const TextStyle(fontSize: 22, height: 1),
                      ),
                    ),
                  ),
                null when code != null && code.isNotEmpty => Text(
                    code.toUpperCase(),
                    maxLines: 1,
                    style: AppTextStyle.footnote
                        .of(context, emphasized: true)
                        .copyWith(
                          color: foreground,
                          letterSpacing: 0.04 * AppTextStyle.footnote.size,
                        ),
                  ),
                _ => GlyphIcon(
                    AppGlyphs.proxies,
                    size: size * 0.42,
                    color: foreground,
                  ),
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _Cells extends StatelessWidget {
  const _Cells({
    required this.quality,
    required this.loading,
    required this.active,
    required this.gap,
  });

  final IpQuality? quality;
  final bool loading;
  final bool active;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final organization = switch (quality) {
      IpQuality(organization: final name?) when name.isNotEmpty => name,
      IpQuality(asn: final asn?) => 'AS$asn',
      _ => null,
    };
    return Row(
      spacing: gap,
      children: [
        _Cell(
          label: appLocalizations.runTime,
          value: active ? const _RunTimeValue() : const _Placeholder(),
        ),
        Flexible(
          child: _Cell(
            label: appLocalizations.ipOrganization,
            value: organization != null
                ? _CellText(organization)
                : loading
                ? SkeletonText(width: 96, style: _cellStyle(context))
                : const _Placeholder(),
          ),
        ),
      ],
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell({required this.label, required this.value});

  final String label;
  final Widget value;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: DashboardText.label(context),
        ),
        const SizedBox(height: 2),
        value,
      ],
    );
  }
}

TextStyle _cellStyle(BuildContext context) =>
    AppTextStyle.subheadline.of(context, emphasized: true).toTabular;

class _CellText extends StatelessWidget {
  const _CellText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: _cellStyle(context),
    );
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder();

  @override
  Widget build(BuildContext context) {
    return Text('—', maxLines: 1, style: _cellStyle(context));
  }
}

class _RunTimeValue extends StatelessWidget {
  const _RunTimeValue();

  @override
  Widget build(BuildContext context) {
    return _CellText(ReferenceRuntimeScope.of(context));
  }
}

const _stateDuration = Duration(milliseconds: 150);

final _startMorph = Morph(MaterialShapes.circle, MaterialShapes.cookie9Sided);

Path _morphPath(double progress) => _startMorph.toPath(
  progress: progress,
);

double _morphTurn(double progress) => progress * 2 * math.pi / 9;

const _bloomSpan = Duration(milliseconds: 520);
const _discDelay = Duration(milliseconds: 120);
const _closeDuration = Duration(milliseconds: 360);
const _bloomCurve = Cubic(0.3, 1.25, 0.5, 1);
final _bloomDuration = _bloomSpan + _discDelay;

double _layerAt(double time, [Duration delay = Duration.zero]) {
  final elapsed = time * _bloomDuration.inMicroseconds - delay.inMicroseconds;
  return _bloomCurve.transform(
    clampDouble(elapsed / _bloomSpan.inMicroseconds, 0, 1),
  );
}

class FlClashStartToggle extends StatefulWidget {
  const FlClashStartToggle({
    super.key,
    required this.size,
    required this.enabled,
    required this.running,
    required this.suspended,
  });

  static const closedShare = 0.92;

  final double size;
  final bool enabled;
  final bool running;
  final bool suspended;

  @override
  State<FlClashStartToggle> createState() => FlClashStartToggleState();
}

class FlClashStartToggleState extends State<FlClashStartToggle>
    with SingleTickerProviderStateMixin {
  static const _glyphShare = 0.26;
  static const _glyphOnDisc = 0.6;

  late final _controller = AnimationController(
    vsync: this,
    value: widget.running ? 1 : 0,
  );
  var _hovered = false;
  var _focused = false;

  double get _overlay => !widget.enabled
      ? 0
      : _focused
      ? 0.1
      : _hovered
      ? 0.08
      : 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller
      ..duration = context.motionDuration(_bloomDuration)
      ..reverseDuration = context.motionDuration(_closeDuration);
  }

  @override
  void didUpdateWidget(FlClashStartToggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.running != widget.running) {
      widget.running ? _controller.forward() : _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toggle() {
    // Fixture action.
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final appLocalizations = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final enabled = widget.enabled;
    final card = colors.card;
    final primary = enabled ? colorScheme.primary : colors.tone;
    final ink = enabled ? colorScheme.onPrimary : colorScheme.onSurfaceVariant;
    final size = widget.size;
    final glyph = widget.suspended ? AppGlyphs.wifiOff : AppGlyphs.power;
    final tooltip = widget.suspended
        ? appLocalizations.suspended
        : widget.running
        ? appLocalizations.stop
        : appLocalizations.start;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        child: PressRegion(
          onTap: enabled ? _toggle : null,
          onHover: (value) => setState(() => _hovered = value),
          onFocusChange: (value) => setState(() => _focused = value),
          child: ElasticPress(
            enabled: enabled,
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: _overlay),
              duration: context.motionDuration(_stateDuration),
              builder: (_, overlay, _) => AnimatedBuilder(
                animation: _controller,
                builder: (_, _) {
                  final time = _controller.value;
                  final disc = _layerAt(time, _discDelay);
                  return CustomPaint(
                    painter: _BloomPainter(
                      cookie: _layerAt(time),
                      disc: disc,
                      color: Color.alphaBlend(
                        ink.withValues(alpha: overlay),
                        primary,
                      ),
                      discColor: card,
                      ring: _focused
                          ? focusRingSide(colorScheme, standsOff: true)
                          : null,
                    ),
                    child: SizedBox.square(
                      dimension: size,
                      child: Center(
                        child: GlyphIcon(
                          glyph,
                          size: size * _glyphShare,
                          color: Color.lerp(
                            ink,
                            primary,
                            clampDouble(disc / _glyphOnDisc, 0, 1),
                          ),
                          fill: 1,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BloomPainter extends CustomPainter {
  const _BloomPainter({
    required this.cookie,
    required this.disc,
    required this.color,
    required this.discColor,
    required this.ring,
  });

  static const cookieSize = 1.1;
  static const _discSize = 0.66;
  static const _discShadow = Color(0x29000000);
  static const _discShadowOffset = Offset(0, 2);
  static const _discShadowSigma = 3.0;

  final double cookie;
  final double disc;
  final Color color;
  final Color discColor;
  final BorderSide? ring;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final path = _morphPath(cookie);
    final extent =
        size.width *
        lerpDouble(FlClashStartToggle.closedShare, cookieSize, cookie)!;
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(_morphTurn(cookie))
      ..scale(extent)
      ..translate(-0.5, -0.5)
      ..drawPath(path, Paint()..color = color);
    if (ring != null) {
      strokeUnitShape(canvas, path, extent, ring!);
    }
    canvas.restore();
    if (disc > 0) {
      final radius = size.width * _discSize / 2 * disc;
      canvas
        ..drawCircle(
          center + _discShadowOffset * disc,
          radius,
          Paint()
            ..color = _discShadow
            ..maskFilter = const MaskFilter.blur(
              BlurStyle.normal,
              _discShadowSigma,
            ),
        )
        ..drawCircle(center, radius, Paint()..color = discColor);
    }
  }

  @override
  bool shouldRepaint(_BloomPainter oldDelegate) =>
      oldDelegate.cookie != cookie ||
      oldDelegate.disc != disc ||
      oldDelegate.color != color ||
      oldDelegate.discColor != discColor ||
      oldDelegate.ring != ring;
}

const _glowSpan = Duration(milliseconds: 700);
const _glowTint = Duration(milliseconds: 450);
const _glowClose = Duration(milliseconds: 420);
const _glowCurve = Cubic(0.2, 0.9, 0.3, 1);
const _restRing = 8.0;
const _degree = math.pi / 180;
final _glowMorph = Morph(MaterialShapes.circle, MaterialShapes.cookie6Sided);

class _FlClashGlowBackdrop extends StatefulWidget {
  const _FlClashGlowBackdrop({
    required this.running,
    required this.centerFromEnd,
    required this.buttonSize,
  });

  final bool running;
  final double buttonSize;
  final double centerFromEnd;

  @override
  State<_FlClashGlowBackdrop> createState() => _FlClashGlowBackdropState();
}

class _FlClashGlowBackdropState extends State<_FlClashGlowBackdrop>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    value: widget.running ? 1 : 0,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller
      ..duration = context.motionDuration(_glowSpan)
      ..reverseDuration = context.motionDuration(_glowClose);
  }

  @override
  void didUpdateWidget(_FlClashGlowBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.running != widget.running) {
      widget.running ? _controller.forward() : _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return RepaintBoundary(
      child: CustomPaint(
        painter: _GlowPainter(
          time: _controller,
          color: colorScheme.primary,
          strength: colorScheme.brightness == Brightness.dark ? 1.4 : 1,
          centerFromEnd: widget.centerFromEnd,
          rest:
              widget.buttonSize * FlClashStartToggle.closedShare +
              2 * _restRing,
          textDirection: Directionality.of(context),
        ),
      ),
    );
  }
}

class _GlowPainter extends CustomPainter {
  _GlowPainter({
    required this.time,
    required this.color,
    required this.strength,
    required this.centerFromEnd,
    required this.rest,
    required this.textDirection,
  }) : super(repaint: time);

  static const _openExtent = 1.4;
  static const _openShift = -0.064;
  static const _restTurn = -88 * _degree;
  static const _openTurn = -28 * _degree;
  static const _restCenter = 0.2;
  static const _restEdge = 0.1;
  static const _openCenter = 0.16;
  static const _openEdge = 0.03;

  final Animation<double> time;
  final Color color;
  final double strength;
  final double centerFromEnd;
  final double rest;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final tint = clampDouble(
      time.value * _glowSpan.inMicroseconds / _glowTint.inMicroseconds,
      0,
      1,
    );
    final open = _glowCurve.transform(time.value);
    final rtl = textDirection == TextDirection.rtl;
    final paint = Paint()
      ..shader = RadialGradient(
        radius: 0.5,
        colors: [
          color.withValues(
            alpha: strength * lerpDouble(_restCenter, _openCenter, tint)!,
          ),
          color.withValues(
            alpha: strength * lerpDouble(_restEdge, _openEdge, tint)!,
          ),
        ],
      ).createShader(const Rect.fromLTWH(0, 0, 1, 1));
    canvas
      ..save()
      ..translate(
        rtl ? centerFromEnd : size.width - centerFromEnd,
        size.height / 2,
      )
      ..scale(rtl ? -1 : 1, 1)
      ..translate(_openShift * size.height * open, 0)
      ..rotate(lerpDouble(_restTurn, _openTurn, open)!)
      ..scale(lerpDouble(rest, _openExtent * size.height, open)!)
      ..translate(-0.5, -0.5)
      ..drawPath(_glowMorph.toPath(progress: open), paint)
      ..restore();
  }

  @override
  bool shouldRepaint(_GlowPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.strength != strength ||
      oldDelegate.centerFromEnd != centerFromEnd ||
      oldDelegate.rest != rest ||
      oldDelegate.textDirection != textDirection;
}

EdgeInsets dashboardCardPadding(DashboardDensity density) => switch (density) {
  DashboardDensity.standard => const EdgeInsets.symmetric(
    horizontal: 22,
    vertical: 20,
  ),
  DashboardDensity.compact => const EdgeInsets.symmetric(
    horizontal: 20,
    vertical: 16,
  ),
  DashboardDensity.mobile => const EdgeInsets.symmetric(
    horizontal: 20,
    vertical: 18,
  ),
};

double dashboardCardRadius(DashboardDensity density) => density.isDesktop
    ? DashboardCorner.desktopCard
    : DashboardCorner.mobileCard;

class DashboardCard extends StatelessWidget {
  const DashboardCard({
    super.key,
    this.padding,
    this.onTap,
    this.semanticLabel,
    this.clipBehavior = Clip.none,
    this.side = BorderSide.none,
    required this.child,
  });

  final EdgeInsetsGeometry? padding;
  final VoidCallback? onTap;
  final String? semanticLabel;

  /// Drawn over the content, which may bleed to the card's edge.
  final BorderSide side;

  /// Off by default so a control swelling under an [ElasticPress] can paint
  /// past the card's edge; only a card whose own content bleeds clips.
  final Clip clipBehavior;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final density = DashboardDensityScope.of(context);
    final shape = AppShape.all(dashboardCardRadius(density));
    final content = Padding(
      padding: padding ?? dashboardCardPadding(density),
      child: child,
    );
    final onTap = this.onTap;
    final card = Container(
      clipBehavior: clipBehavior,
      decoration: ShapeDecoration(
        color: DashboardColors.of(context).card,
        shape: shape,
        shadows: DashboardShadows.e1(context),
      ),
      foregroundDecoration: side == BorderSide.none
          ? null
          : ShapeDecoration(shape: shape.copyWith(side: side)),
      child: onTap == null
          ? content
          : PressSurface(
              fill: Colors.transparent,
              shape: shape,
              onPressed: onTap,
              childFills: true,
              child: Semantics(label: semanticLabel, child: content),
            ),
    );
    if (onTap != null) {
      return card;
    }
    return Semantics(container: true, label: semanticLabel, child: card);
  }
}

class DashboardCardHeader extends StatelessWidget {
  const DashboardCardHeader({
    super.key,
    this.glyph,
    required this.title,
    this.leading = const [],
    this.trailing = const [],
    this.chevron = false,
  });

  static const height = 24.0;
  static const glyphSize = 18.0;

  final Glyph? glyph;
  final String title;

  /// Sits right after the title, before the space that pushes [trailing] out.
  final List<Widget> leading;
  final List<Widget> trailing;
  final bool chevron;

  @override
  Widget build(BuildContext context) {
    final mobile = !DashboardDensityScope.of(context).isDesktop;
    final scale = DashboardDensityScope.scaleOf(context);
    final colorScheme = context.colorScheme;
    final iconColor = colorScheme.onSurfaceVariant;
    final style = mobile
        ? DashboardText.mobileCardTitle(context)
        : DashboardText.cardTitle(context);
    final end = [
      ...trailing,
      if (chevron)
        GlyphIcon(
          AppGlyphs.chevronForward,
          size: 18,
          color: colorScheme.onSurfaceVariant,
        ),
    ];
    final start = Row(
      spacing: 8,
      children: [
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        ...leading,
      ],
    );
    return SizedBox(
      height: (mobile ? 26 : height) * scale,
      child: Row(
        spacing: 8,
        children: [
          if (glyph case final glyph?)
            GlyphIcon(glyph, size: glyphSize, color: iconColor),
          Expanded(
            child: end.isEmpty
                ? start
                : DashboardCappedRow(
                    start: start,
                    end: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: end,
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Cut short past [_minScale]: an IPv6 address shrunk any further is unreadable.
class DashboardFitText extends StatelessWidget {
  const DashboardFitText(this.text, {super.key, required this.style});

  static const _minScale = 0.75;

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = MeasureScope.of(context).computeTextSize(Text(text, style: style))
            .width;
        if (width * _minScale <= constraints.maxWidth) {
          return FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(text, maxLines: 1, style: style),
          );
        }
        return TooltipText(
          text: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        );
      },
    );
  }
}

/// Lays [end] out first at its own width, up to [share] of the row and scaled
/// down past that, so long translations or large text never overflow; [start]
/// takes what is left.
class DashboardCappedRow extends StatelessWidget {
  const DashboardCappedRow({
    super.key,
    required this.start,
    required this.end,
    this.share = 0.5,
    this.spacing = 8,
  });

  final Widget start;
  final Widget end;
  final double share;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        spacing: spacing,
        children: [
          Expanded(child: start),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.max(0, constraints.maxWidth - spacing) * share,
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerEnd,
              child: SizedBox(
                height: constraints.hasBoundedHeight
                    ? constraints.maxHeight
                    : null,
                child: end,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum DashboardChipTone { idle, ok, warn, error }

class DashboardChip extends StatelessWidget {
  const DashboardChip({
    super.key,
    required this.label,
    this.tone = DashboardChipTone.idle,
    this.dot = false,
    this.large = false,
  });

  final String label;
  final DashboardChipTone tone;
  final bool dot;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final colors = DashboardColors.of(context);
    final (background, foreground) = switch (tone) {
      DashboardChipTone.idle => (colors.tone, colorScheme.onSurfaceVariant),
      DashboardChipTone.ok => (colors.okContainer, colors.onOkContainer),
      DashboardChipTone.warn => (colors.warnContainer, colors.onWarnContainer),
      DashboardChipTone.error => (colors.errorContainer, colors.onErrorContainer),
    };
    return Container(
      height: large ? 28 : 24,
      padding: EdgeInsets.symmetric(horizontal: large ? 12 : 10),
      decoration: ShapeDecoration(color: background, shape: AppShape.full),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: [
          if (dot)
            DecoratedBox(
              decoration: ShapeDecoration(
                color: foreground,
                shape: AppShape.circle,
              ),
              child: const SizedBox.square(dimension: 6),
            ),
          Text(
            label,
            maxLines: 1,
            style: AppTextStyle.caption1
                .of(context, emphasized: true)
                .toTabular
                .copyWith(color: foreground),
          ),
        ],
      ),
    );
  }
}

class ShapeBadge extends StatelessWidget {
  const ShapeBadge({
    super.key,
    required this.shape,
    required this.color,
    required this.size,
    this.rotation = 0,
    this.ring,
    this.child,
  });

  final RoundedPolygon shape;
  final Color color;
  final double size;

  /// Turns the shape alone, leaving [child] upright.
  final double rotation;
  final BorderSide? ring;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: ShapePainter(
        path: shapePathOf(shape),
        color: color,
        rotation: rotation,
        ring: ring,
      ),
      child: SizedBox.square(
        dimension: size,
        child: child == null ? null : Center(child: child),
      ),
    );
  }
}

final _shapePaths = Expando<Path>();

Path shapePathOf(RoundedPolygon shape) => _shapePaths[shape] ??= shape.toPath();

/// Paints a path laid out in the unit square, the space [MaterialShapes]
/// are normalized to.
class ShapePainter extends CustomPainter {
  const ShapePainter({
    required this.path,
    required this.color,
    this.rotation = 0,
    this.ring,
  });

  final Path path;
  final Color color;
  final double rotation;
  final BorderSide? ring;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..rotate(rotation)
      ..scale(size.width, size.height)
      ..translate(-0.5, -0.5)
      ..drawPath(path, Paint()..color = color);
    if (ring case final ring?) {
      strokeUnitShape(canvas, path, size.width, ring);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(ShapePainter oldDelegate) =>
      oldDelegate.path != path ||
      oldDelegate.color != color ||
      oldDelegate.rotation != rotation ||
      oldDelegate.ring != ring;
}

/// Strokes [side] along a unit-square [path] drawn at [extent], placing it by
/// [BorderSide.strokeAlign] with a scale about the center rather than an offset.
void strokeUnitShape(Canvas canvas, Path path, double extent, BorderSide side) {
  final scale = 1 + side.width * side.strokeAlign / extent;
  canvas
    ..save()
    ..translate(0.5, 0.5)
    ..scale(scale)
    ..translate(-0.5, -0.5)
    ..drawPath(path, side.toPaint()..strokeWidth = side.width / extent / scale)
    ..restore();
}

class DashboardColors {
  const DashboardColors._({
    required this.page,
    required this.card,
    required this.tone,
    required this.tone2,
    required this.track,
    required this.thumb,
    required this.series2,
    required this.ok,
    required this.okContainer,
    required this.onOkContainer,
    required this.warn,
    required this.warnContainer,
    required this.onWarnContainer,
    required this.errorContainer,
    required this.onErrorContainer,
  });

  factory DashboardColors.of(BuildContext context) {
    final colorScheme = context.colorScheme;
    final card = SurfaceLevel.card.colorOf(colorScheme);
    return DashboardColors._(
      page: SurfaceLevel.page.colorOf(colorScheme),
      card: card,
      tone: SurfaceLevel.block.colorOf(colorScheme),
      tone2: SurfaceLevel.inset.colorOf(colorScheme),
      track: colorScheme.surfaceContainerHighest,
      thumb: colorScheme.outline,
      series2: Color.alphaBlend(
        colorScheme.primary.withValues(alpha: 0.45),
        card,
      ),
      ok: colorScheme.success,
      okContainer: colorScheme.successFill,
      onOkContainer: colorScheme.onSuccessFill,
      warn: colorScheme.warning,
      warnContainer: colorScheme.warningFill,
      onWarnContainer: colorScheme.onWarningFill,
      errorContainer: colorScheme.errorFill,
      onErrorContainer: colorScheme.onErrorFill,
    );
  }

  final Color page;
  final Color card;

  final Color tone;

  final Color tone2;
  final Color track;
  final Color thumb;
  final Color series2;
  final Color ok;
  final Color okContainer;
  final Color onOkContainer;
  final Color warn;
  final Color warnContainer;
  final Color onWarnContainer;
  final Color errorContainer;
  final Color onErrorContainer;
}

/// Values are the design's CSS shadows. A CSS blur is twice its sigma while
/// Flutter turns a blur radius r into a sigma of 0.577 r + 0.5, so each one
/// goes through [_blur] or it renders a third heavier.
abstract final class DashboardShadows {
  static List<BoxShadow> e1(BuildContext context) =>
      context.colorScheme.brightness == Brightness.dark ? _e1Dark : _e1Light;

  static List<BoxShadow> e2(BuildContext context) =>
      context.colorScheme.brightness == Brightness.dark ? _e2Dark : _e2Light;

  static BoxShadow _shadow(
    int alpha,
    double y,
    double cssBlur, [
    double spread = 0,
  ]) => BoxShadow(
    color: Color.fromARGB(alpha, 0, 0, 0),
    offset: Offset(0, y),
    blurRadius: _blur(cssBlur),
    spreadRadius: spread,
  );

  static double _blur(double cssBlur) =>
      cssBlur <= 1 ? 0 : (cssBlur / 2 - 0.5) / 0.57735;

  static final _e1Light = [
    _shadow(0x0D, 0.5, 1),
    _shadow(0x0A, 2, 6),
    _shadow(0x17, 12, 32, -6),
  ];

  static final _e1Dark = [_shadow(0x80, 1, 2), _shadow(0x8C, 10, 28, -6)];

  static final _e2Light = [
    _shadow(0x0F, 1, 3),
    _shadow(0x14, 10, 24),
    _shadow(0x38, 32, 64, -12),
  ];

  static final _e2Dark = [_shadow(0x80, 2, 6), _shadow(0xB3, 32, 64, -12)];
}

/// Off the [AppCorner] scale: a dashboard card is taller than any other
/// surface in the app and keeps a larger corner than a sheet.
abstract final class DashboardCorner {
  static const desktopCard = 32.0;
  static const mobileCard = 34.0;
  static const block = 20.0;
  static const mobileBlock = 22.0;
  static const tab = 16.0;
  static const tableHeader = 12.0;
  static const badge = 14.0;
}

abstract final class DashboardText {
  static TextStyle cardTitle(BuildContext context) => AppTextStyle.footnote
      .of(context, emphasized: true)
      .copyWith(color: context.colorScheme.onSurfaceVariant);

  static TextStyle mobileCardTitle(BuildContext context) =>
      AppTextStyle.subheadline.of(context, emphasized: true);

  static TextStyle label(BuildContext context, {Color? color}) => AppTextStyle
      .caption1
      .of(context)
      .toTabular
      .copyWith(color: color ?? context.colorScheme.onSurfaceVariant);

  static TextStyle figure(
    BuildContext context,
    AppTextStyle style, {
    Color? color,
  }) => style
      .of(context, emphasized: true)
      .toTabular
      .copyWith(color: color, letterSpacing: -0.02 * style.size);

  static TextStyle unit(
    BuildContext context, [
    AppTextStyle style = AppTextStyle.subheadline,
  ]) => style
      .of(context, emphasized: true)
      .copyWith(color: context.colorScheme.onSurfaceVariant);

  static TextStyle rowTitle(BuildContext context) =>
      AppTextStyle.subheadline.of(context, emphasized: true);
}
enum DashboardDensity {
  standard,
  compact,
  mobile;

  bool get isDesktop => this != mobile;

  bool get isCompact => this == compact;

  static DashboardDensity of(Size size) {
    if (size.width < _minDesktopWidth) {
      return mobile;
    }
    final narrowColumns =
        dashboardColumnsOf(size.width) == 4 &&
        size.width < _minStandardFourColumnWidth;
    return narrowColumns || size.height < _minStandardHeight
        ? compact
        : standard;
  }
}

const _minDesktopWidth = 640.0;
const _minFourColumnWidth = 860.0;
const _minStandardFourColumnWidth = 1040.0;
const _minStandardHeight = 824.0;

int dashboardColumnsOf(double width) => width < _minFourColumnWidth ? 2 : 4;

/// Every fixed height on the dashboard grows by [scale] so its text fits.
class DashboardDensityScope extends InheritedWidget {
  const DashboardDensityScope({
    super.key,
    required this.density,
    required this.scale,
    required super.child,
  });

  final DashboardDensity density;
  final double scale;

  static DashboardDensityScope? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DashboardDensityScope>();

  static DashboardDensity of(BuildContext context) =>
      _of(context)?.density ?? DashboardDensity.mobile;

  static double scaleOf(BuildContext context) => _of(context)?.scale ?? 1;

  @override
  bool updateShouldNotify(DashboardDensityScope oldWidget) =>
      density != oldWidget.density || scale != oldWidget.scale;
}
extension IpTypeLabel on IpType {
  String label(BuildContext context) {
    final localizations = context.appLocalizations;
    return switch (this) {
      IpType.residential => localizations.ipTypeResidential,
      IpType.mobile => localizations.ipTypeMobile,
      IpType.business => localizations.ipTypeBusiness,
      IpType.hosting => localizations.ipTypeHosting,
    };
  }

  String shortLabel(BuildContext context) {
    final localizations = context.appLocalizations;
    return switch (this) {
      IpType.residential => localizations.ipTypeResidential,
      IpType.mobile => localizations.ipTypeMobileShort,
      IpType.business => localizations.ipTypeBusiness,
      IpType.hosting => localizations.ipTypeHostingShort,
    };
  }
}

extension IpQualityLevelView on IpQualityLevel {
  String label(BuildContext context) {
    final localizations = context.appLocalizations;
    return switch (this) {
      IpQualityLevel.good => localizations.ipQualityGood,
      IpQualityLevel.normal => localizations.ipQualityNormal,
      IpQualityLevel.risky => localizations.ipQualityRisky,
    };
  }

  Color? color(BuildContext context) {
    return switch (this) {
      IpQualityLevel.good => context.colorScheme.success,
      IpQualityLevel.normal => null,
      IpQualityLevel.risky => context.colorScheme.error,
    };
  }
}


enum ProbePhase { fresh, probing, failed }
enum IpType { residential, mobile, business, hosting }
enum IpQualityLevel { good, normal, risky }

class IpInfo {
  const IpInfo(this.ip, this.countryCode);
  final String ip;
  final String? countryCode;
}

class IpQuality {
  const IpQuality({required this.type, required this.level, this.organization, this.asn});
  final IpType type;
  final IpQualityLevel level;
  final String? organization;
  final int? asn;
}

class ReferenceRuntimeScope extends InheritedWidget {
  const ReferenceRuntimeScope({super.key, required this.text, this.hideIp = false, required super.child});
  final String text;
  final bool hideIp;
  static String of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReferenceRuntimeScope>()!.text;
  static bool hideIpOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReferenceRuntimeScope>()!.hideIp;
  @override
  bool updateShouldNotify(ReferenceRuntimeScope oldWidget) => text != oldWidget.text;
}

void showIpQualitySheet(BuildContext context, {required String ip}) {}

extension _ReferenceLocalization on BuildContext {
  _ReferenceStrings get appLocalizations =>
      _ReferenceStrings(Localizations.localeOf(this).languageCode == 'zh');
}

class _ReferenceStrings {
  const _ReferenceStrings(this.chinese);
  final bool chinese;
  String details(String label) => chinese ? '$label详情' : '$label details';
  String get status => chinese ? "状态" : "Status";
  String get running => chinese ? "运行中" : "Running";
  String get notRunning => chinese ? "未运行" : "Not running";
  String get suspended => chinese ? "挂起中…" : "Suspended…";
  String get outboundIp => chinese ? "出站 IP" : "Outbound IP";
  String get serviceFailed => chinese ? "检测失败" : "Check failed";
  String get tapIconToRetry => chinese ? "点击图标重试" : "Tap the icon to retry";
  String get retry => chinese ? "重试" : "Retry";
  String get runTime => chinese ? "运行时长" : "Run time";
  String get ipOrganization => chinese ? "组织" : "Organization";
  String get ipQualityShort => chinese ? "质量" : "Quality";
  String get ipTypeUnknown => chinese ? "类型未知" : "Unknown type";
  String get ipTypeResidential => chinese ? "住宅" : "Residential";
  String get ipTypeMobile => chinese ? "移动网络" : "Mobile network";
  String get ipTypeMobileShort => chinese ? "移动" : "Mobile";
  String get ipTypeBusiness => chinese ? "商业" : "Business";
  String get ipTypeHosting => chinese ? "机房" : "Data center";
  String get ipTypeHostingShort => chinese ? "机房" : "DC";
  String get ipQualityGood => chinese ? "优" : "Good";
  String get ipQualityNormal => chinese ? "普通" : "Normal";
  String get ipQualityRisky => chinese ? "风险" : "Risky";
  String get start => chinese ? "启动" : "Start";
  String get stop => chinese ? "暂停" : "Stop";
}
