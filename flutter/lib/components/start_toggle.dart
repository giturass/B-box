import 'dart:math' as math;
import 'dart:ui' show clampDouble, lerpDouble;
import 'package:prism_ui/shapes/shapes.dart' hide Cubic;
import '../widgets.dart';
import 'shape_badge.dart';

const _morphDuration = Duration(milliseconds: 450);
const _stateDuration = Duration(milliseconds: 150);

final _startMorph = Morph(MaterialShapes.circle, MaterialShapes.cookie9Sided);

Path _morphPath(double progress) => _startMorph.toPath(
  progress: progress,
);

double _morphTurn(double progress) => progress * 2 * math.pi / 9;

/// A circle with a play glyph while stopped that grows the cookie-9 of a
/// running tunnel, the way the M3 Expressive loader morphs between shapes.
class StartToggle extends StatefulWidget {
  const StartToggle({
    required this.size,
    required this.enabled,
    required this.running,
    required this.suspended,
    required this.onTap,
  });

  final VoidCallback onTap;
  final double size;
  final bool enabled;
  final bool running;
  final bool suspended;

  @override
  State<StartToggle> createState() => _StartToggleState();
}

class _StartToggleState extends State<StartToggle>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _morphDuration,
    value: widget.running ? 1 : 0,
  );
  late final CurvedAnimation _progress = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutBack,
    reverseCurve: Curves.easeInCubic,
  );
  var _hovered = false;
  var _pressed = false;
  var _focused = false;

  /// The M3 state layer, painted inside the shape: the card's decoration
  /// covers the button, so ink on the card would never show.
  double get _overlay => !widget.enabled
      ? 0
      : _focused
      ? 0.1
      : _hovered
      ? 0.08
      : 0;

  @override
  void didUpdateWidget(StartToggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.running != widget.running) {
      widget.running ? _controller.forward() : _controller.reverse();
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _toggle() {
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final glass = LiquidGlassScope.of(context);
    final size = widget.size;
    final enabled = widget.enabled;
    final fill = enabled
        ? colorScheme.primary
        : SurfaceLevel.inset.colorOf(context.colorScheme);
    final ink = enabled ? colorScheme.onPrimary : colorScheme.onSurfaceVariant;
    final tooltip = widget.suspended
        ? context.tr('Remote')
        : widget.running
        ? context.tr('Stop')
        : context.tr('Start');
    final stateDuration = context.motionDuration(_stateDuration);
    return Tooltip(
      message: tooltip,
      triggerMode: TooltipTriggerMode.tap,
      child: Semantics(
        container: true,
        button: true,
        enabled: enabled,
        label: tooltip,
        child: PressRegion(
          onTap: enabled ? _toggle : null,
          onHover: (value) => setState(() => _hovered = value),
          onPressChange: (value) => setState(() => _pressed = value),
          onFocusChange: (value) => setState(() => _focused = value),
          child: ElasticPress(
            enabled: enabled,
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: _overlay),
              duration: stateDuration,
              builder: (_, overlay, child) => AnimatedBuilder(
                animation: _progress,
                builder: (_, child) {
                  final progress = _progress.value;
                  final color = Color.alphaBlend(
                    ink.withValues(alpha: overlay),
                    fill,
                  );
                  return CustomPaint(
                    painter: _MorphPainter(
                      progress: progress,
                      color: glass ? null : color,
                      shadow: enabled
                          ? colorScheme.primary.withValues(alpha: 0.3)
                          : Colors.transparent,
                      ring: _focused
                          ? focusRingSide(colorScheme, standsOff: true)
                          : null,
                    ),
                    child: glass
                        ? ClipPath(
                            clipper: _MorphClipper(progress),
                            child: LiquidGlass(
                              style: LiquidGlassStyle.tinted(colorScheme, color),
                              pressed: _pressed,
                              child: child,
                            ),
                          )
                        : child,
                  );
                },
                child: child,
              ),
              child: SizedBox.square(
                dimension: size,
                child: Center(
                  child: widget.suspended
                      ? GlyphIcon(
                          AppGlyphs.wifiOff,
                          size: size * 0.34,
                          color: ink,
                          fill: 1,
                        )
                      : TweenAnimationBuilder<double>(
                          tween: Tween(end: widget.running ? 1 : 0),
                          duration: _morphDuration,
                          curve: Curves.easeOutBack,
                          builder: (_, progress, _) => GlyphIcon(
                            AppGlyphs.playPause(progress),
                            size: size * 0.34,
                            color: ink,
                            fill: 1,
                          ),
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fills the morph, or with no [color] leaves its inside to glass and casts
/// [shadow] only outside it, as one under glass would show through.
class _MorphPainter extends CustomPainter {
  const _MorphPainter({
    required this.progress,
    required this.color,
    required this.shadow,
    required this.ring,
  });

  static const _shadowOffset = Offset(0, 6);
  static const _shadowBlur = 14.0;

  final double progress;
  final Color? color;
  final Color shadow;
  final BorderSide? ring;

  @override
  void paint(Canvas canvas, Size size) {
    final path = _morphPath(progress);
    final color = this.color;
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..rotate(_morphTurn(progress))
      ..scale(size.width, size.height)
      ..translate(-0.5, -0.5);
    if (shadow.a > 0) {
      canvas.save();
      if (color == null) {
        canvas.clipPath(
          Path()
            ..fillType = PathFillType.evenOdd
            ..addRect(const Rect.fromLTRB(-1, -1, 2, 2))
            ..addPath(path, Offset.zero),
        );
      }
      canvas
        ..translate(
          _shadowOffset.dx / size.width,
          _shadowOffset.dy / size.height,
        )
        ..drawPath(
          path,
          Paint()
            ..color = shadow
            ..maskFilter = MaskFilter.blur(
              BlurStyle.normal,
              _shadowBlur / 2 / size.width,
            ),
        )
        ..restore();
    }
    if (color != null) {
      canvas.drawPath(path, Paint()..color = color);
    }
    if (ring case final ring?) {
      strokeUnitShape(canvas, path, size.width, ring);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MorphPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.shadow != shadow ||
      oldDelegate.ring != ring;
}

class _MorphClipper extends CustomClipper<Path> {
  const _MorphClipper(this.progress);

  final double progress;

  @override
  Path getClip(Size size) {
    final transform =
        Matrix4.translationValues(size.width / 2, size.height / 2, 0)
          ..rotateZ(_morphTurn(progress))
          ..scaleByDouble(size.width, size.height, 1, 1)
          ..translateByDouble(-0.5, -0.5, 0, 1);
    return _morphPath(progress).transform(transform.storage);
  }

  @override
  bool shouldReclip(_MorphClipper oldClipper) =>
      oldClipper.progress != progress;
}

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

/// FlClash v0.9.6-pre.3+1 Bloom start button: a power glyph in a 9-sided
/// cookie that blooms with a card-colored inner disc when running.
class BloomStartToggle extends StatefulWidget {
  const BloomStartToggle({
    super.key,
    required this.size,
    required this.enabled,
    required this.running,
    required this.suspended,
    required this.onTap,
  });

  static const closedShare = 0.92;

  final double size;
  final bool enabled;
  final bool running;
  final bool suspended;
  final VoidCallback onTap;

  @override
  State<BloomStartToggle> createState() => _BloomStartToggleState();
}

class _BloomStartToggleState extends State<BloomStartToggle>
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
  void didUpdateWidget(BloomStartToggle oldWidget) {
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
    final enabled = widget.enabled;
    final card = SurfaceLevel.card.colorOf(colorScheme);
    final primary = enabled
        ? colorScheme.primary
        : SurfaceLevel.block.colorOf(colorScheme);
    final ink = enabled ? colorScheme.onPrimary : colorScheme.onSurfaceVariant;
    final size = widget.size;
    final glyph = widget.suspended ? AppGlyphs.wifiOff : AppGlyphs.power;
    final tooltip = widget.suspended
        ? context.tr('Suspended')
        : widget.running
        ? context.tr('Stop')
        : context.tr('Start');
    return Tooltip(
      message: tooltip,
      triggerMode: TooltipTriggerMode.tap,
      child: Semantics(
        container: true,
        button: true,
        enabled: enabled,
        label: tooltip,
        child: PressRegion(
          onTap: enabled ? widget.onTap : null,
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
        lerpDouble(BloomStartToggle.closedShare, cookieSize, cookie)!;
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

/// FlClash v0.9.6-pre.3+1 Bloom status card backdrop.
class GlowBackdrop extends StatefulWidget {
  const GlowBackdrop({
    super.key,
    required this.running,
    required this.centerFromEnd,
    required this.buttonSize,
  });

  final bool running;
  final double buttonSize;
  final double centerFromEnd;

  @override
  State<GlowBackdrop> createState() => _GlowBackdropState();
}

class _GlowBackdropState extends State<GlowBackdrop>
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
  void didUpdateWidget(GlowBackdrop oldWidget) {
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
              widget.buttonSize * BloomStartToggle.closedShare + 2 * _restRing,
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
