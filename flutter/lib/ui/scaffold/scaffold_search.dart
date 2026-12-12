part of 'scaffold.dart';

const double _searchFieldGap = 12;
const double _regularSearchWidth = 280;
const double _searchBlur = 6;

double _shownAt(double t) => ((t - 0.5) / 0.4).clamp(0.0, 1.0);

Rect _lifted(Rect rect, double lift) {
  final scale = 1 + lift * ElasticPress.growthOf(rect.longestSide);
  return Rect.fromCenter(
    center: rect.center,
    width: rect.width * scale,
    height: rect.height * scale,
  );
}

Widget _blurredIn(double opacity, Widget? child) {
  final sigma = _searchBlur * (1 - opacity);
  return Opacity(
    opacity: opacity,
    child: ImageFiltered(
      enabled: sigma > 0,
      imageFilter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
      child: child,
    ),
  );
}

Widget _buildDockedSearch(
  BuildContext context, {
  required AppBarSearchState searchState,
  required TextEditingController controller,
  required FocusNode focusNode,
  required VoidCallback onCancel,
}) {
  final colorScheme = context.colorScheme;
  final glass = LiquidGlassScope.of(context);
  const height = BottomInsetScope.dockedSearchHeight;
  final rtl = Directionality.of(context) == TextDirection.rtl;
  final field = ElasticPress(
    child: GooPane(
      child: SearchField(
        height: height,
        controller: controller,
        focusNode: focusNode,
        onChanged: searchState.onSearch,
      ),
    ),
  );
  final cancel = TextFieldTapRegion(
    child: TonalButtonTheme(
      size: TonalButtonSize.docked,
      child: _barButton(
        IconButtonData(
          glyph: Glyphs.close,
          tooltip: UiLocalizations.of(context).cancel,
          onPressed: onCancel,
        ),
      ),
    ),
  );
  return Padding(
    padding: const EdgeInsets.only(
      left: BottomInsetScope.dockedSearchMargin,
      right: BottomInsetScope.dockedSearchMargin,
      bottom: BottomInsetScope.dockedSearchMargin,
    ),
    // A surface of its own, so the list runs under it, not a sheet-wide band.
    child: SafeArea(
      left: false,
      top: false,
      right: false,
      child: GooSurface(
        glass: glass ? LiquidGlassStyle.pill(colorScheme) : null,
        color: SurfaceLevel.floatingOf(colorScheme).colorOf(colorScheme),
        shadows: glass ? const [] : dockShadows(colorScheme),
        child: ListenableBuilder(
          listenable: Listenable.merge([focusNode, controller]),
          builder: (context, _) {
            final active = focusNode.hasFocus || controller.text.isNotEmpty;
            // iOS 27 offers the cancel button while its bottom field is in
            // use, drawn out of the field's end.
            return TweenAnimationBuilder<double>(
              tween: Tween(end: active ? 1 : 0),
              duration: context.motionDuration(_searchSettleDuration),
              curve: _searchCurve,
              builder: (_, t, _) {
                final grown = math.max(t, 0.0);
                return SizedBox(
                  height: height,
                  child: Stack(
                    children: [
                      PositionedDirectional(
                        top: 0,
                        end: 0,
                        width: height,
                        height: height,
                        child: ExcludeFocus(
                          excluding: !active,
                          child: ExcludeSemantics(
                            excluding: !active,
                            child: IgnorePointer(
                              ignoring: !active,
                              child: Transform(
                                alignment: AlignmentDirectional.centerStart,
                                transform: Matrix4.translationValues(
                                  (rtl ? -1 : 1) * height / 2 * (1 - t),
                                  0,
                                  0,
                                )..scaleByDouble(grown, grown, 1, 1),
                                child: Opacity(
                                  opacity: _shownAt(t),
                                  child: cancel,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      PositionedDirectional(
                        top: 0,
                        bottom: 0,
                        start: 0,
                        end: (height + _searchFieldGap) * grown,
                        child: field,
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    ),
  );
}

/// The search button of a bar's button group, which gives its place up while
/// the search is open.
class _SearchLead extends StatelessWidget {
  const _SearchLead({super.key, required this.motion, required this.child});

  final _SearchMotion motion;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: motion.listenable,
      builder: (_, child) {
        final frame = motion.frame;
        return ClipRect(
          clipBehavior: frame.slotCollapse > 0 ? Clip.hardEdge : Clip.none,
          child: Align(
            widthFactor: 1 - frame.slotCollapse,
            heightFactor: 1,
            child: _blurredIn(frame.glyphOpacity, child),
          ),
        );
      },
      child: child,
    );
  }
}

/// A button a bar's search grows from or into, swelling as a press does.
class _SearchSwell extends StatelessWidget {
  const _SearchSwell({
    required this.motion,
    required this.width,
    this.slotWidth = 0,
    this.droplet,
    required this.liftOf,
    required this.child,
  });

  final _SearchMotion motion;
  final double width;
  final double slotWidth;

  /// Where a lone button re-forms out of a droplet from.
  final ValueListenable<_SearchOrigin?>? droplet;
  final double Function(_SearchFrame frame) liftOf;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final droplet = this.droplet;
    return AnimatedBuilder(
      animation: Listenable.merge([motion.listenable, ?droplet]),
      builder: (_, child) {
        final frame = motion.frame;
        final width = this.width - slotWidth * frame.slotCollapse;
        final origin = droplet?.value;
        final scale =
            (1 + liftOf(frame) * ElasticPress.growthOf(width)) *
            (origin == null ? 1 : frame.dropletSize);
        final shift = origin == null
            ? 0.0
            : origin.toField * frame.dropletOffset;
        return Transform(
          alignment: Alignment.center,
          transform: Matrix4.translationValues(shift, 0, 0)
            ..scaleByDouble(scale, scale, 1, 1),
          child: child,
        );
      },
      child: child,
    );
  }
}

/// The glyph of a lone search button, which fades back in as it re-forms.
class _SearchGlyph extends StatelessWidget {
  const _SearchGlyph({required this.motion, required this.child});

  final _SearchMotion motion;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: motion.listenable,
      builder: (_, child) => _blurredIn(motion.frame.glyphOpacity, child),
      child: child,
    );
  }
}

/// What a bar's search covers: faded out as the field opens over it, and out
/// of reach while it is open.
class _UnderBarSearch extends StatelessWidget {
  const _UnderBarSearch({
    required this.opacity,
    required this.searching,
    required this.child,
  });

  final Animation<double> opacity;
  final bool searching;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: opacity,
      child: ExcludeFocus(
        excluding: searching,
        child: ExcludeSemantics(
          excluding: searching,
          child: IgnorePointer(ignoring: searching, child: child),
        ),
      ),
    );
  }
}

/// The field a bar's search button opens into, grown out of that button on
/// [motion]: across the bar to a [cancel] button where there is one, as iOS
/// 27 opens one over a page above a tab bar, else at the bar's end, as iPadOS
/// does. The [actions] that still apply while searching lead the field. The
/// buttons beside it grow out of its ends and flow into it under a press, as
/// iOS's do.
class _BarSearch extends StatelessWidget {
  const _BarSearch({
    required this.motion,
    required this.opacity,
    required this.origin,
    required this.fieldKey,
    required this.searching,
    required this.actions,
    required this.actionsWidth,
    required this.cancel,
    required this.glass,
    required this.color,
    required this.field,
  });

  final _SearchMotion motion;
  final Animation<double> opacity;
  final ValueListenable<_SearchOrigin?> origin;
  final GlobalKey fieldKey;
  final bool searching;
  final List<Widget> actions;
  final double actionsWidth;
  final Widget? cancel;
  final LiquidGlassStyle? glass;
  final Color color;
  final Widget field;

  Widget _buildFlank({
    required Rect rest,
    required Widget child,
    required Rect fieldRect,
    required _SearchFrame frame,
    required double height,
    required double grown,
    required bool leads,
    required bool rtl,
    Rect? home,
  }) {
    final facesRight = leads != rtl;
    final reach = lerpDouble(height / 2, -_searchFieldGap, grown)!;
    final anchor = facesRight
        ? fieldRect.left + reach
        : fieldRect.right - reach;
    final size = rest.size * grown;
    var rect = Rect.fromLTWH(
      facesRight ? anchor - size.width : anchor,
      rest.center.dy - size.height / 2,
      size.width,
      size.height,
    );
    if (home != null) {
      rect = Rect.lerp(
        rect,
        Rect.lerp(home, rest, grown),
        frame.towardLeading,
      )!;
    }
    rect = _lifted(rect, frame.glassLift);
    rect = Rect.fromCenter(
      center: rect.center,
      width: rect.width * frame.flankScale,
      height: rect.height * frame.flankScale,
    );
    final scale = rect.width / rest.width;
    return Positioned.fromRect(
      rect: rest,
      child: Transform(
        transform: Matrix4.translationValues(
          rect.left - rest.left,
          rect.top - rest.top,
          0,
        )..scaleByDouble(scale, scale, 1, 1),
        child: _blurredIn(frame.flankOpacity, child),
      ),
    );
  }

  Widget _buildSearchFrame({
    required Widget? content,
    required Widget glyph,
    required Rect slot,
    required Rect actionsRect,
    required Rect fallbackGroup,
    required Rect cancelRect,
    required double height,
    required bool rtl,
  }) {
    if (!searching && !motion.isAnimating) {
      return const SizedBox.shrink();
    }
    final cancel = this.cancel;
    final frame = motion.frame;
    final growth = frame.fieldGrowth;
    final grown = math.max(0.0, growth);
    final measured = origin.value;
    final group = measured?.at(frame.slotCollapse) ?? fallbackGroup;
    final leading = cancel == null ? null : measured?.leading;
    final from = leading == null
        ? group
        : Rect.lerp(group, leading, frame.towardLeading)!;
    final fieldRect = _lifted(
      Rect.lerp(from, slot, growth)!,
      frame.glassLift + frame.fieldSwell,
    );
    return TextFieldTapRegion(
      child: Stack(
        children: [
          Positioned.fromRect(
            rect: fieldRect,
            child: ElasticPress(
              key: fieldKey,
              child: GooPane(
                child: ClipRSuperellipse(
                  borderRadius: AppRadius.full,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      _blurredIn(frame.contentOpacity, content),
                      if (frame.fieldGlyphOpacity > 0)
                        _blurredIn(frame.fieldGlyphOpacity, glyph),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (actions.isNotEmpty)
            _buildFlank(
              rest: actionsRect,
              child: Row(
                children: [
                  ...separatedBy(actions, const SizedBox(width: barButtonGap)),
                ],
              ),
              fieldRect: fieldRect,
              frame: frame,
              height: height,
              grown: grown,
              leads: true,
              rtl: rtl,
            ),
          if (cancel != null)
            _buildFlank(
              rest: cancelRect,
              child: cancel,
              fieldRect: fieldRect,
              frame: frame,
              height: height,
              grown: grown,
              leads: false,
              rtl: rtl,
              home: leading == null ? null : measured?.withoutSearch,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final cancel = this.cancel;
    final inset = appBarActionInset(context, cancel != null);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final height = TonalButtonSize.bar.button;
    final glyph = GlyphIcon(
      Glyphs.search,
      fill: 1,
      size: TonalButtonSize.bar.icon,
      color: context.colorScheme.onSurface,
    );
    return ExcludeFocus(
      excluding: !searching,
      child: IgnorePointer(
        ignoring: !searching,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final top =
                constraints.maxHeight - (pageToolbarHeight + height) / 2;
            final start = (rtl ? padding.right : padding.left) + inset;
            final end = width - (rtl ? padding.left : padding.right) - inset;
            final actionsRoom = actionsWidth > 0
                ? actionsWidth + _searchFieldGap
                : 0.0;
            final fieldEnd = cancel == null
                ? end
                : end - height - _searchFieldGap;
            final fieldStart = cancel == null
                ? math.max(start + actionsRoom, end - _regularSearchWidth)
                : start + actionsRoom;
            final actionsStart = fieldStart - actionsRoom;
            Rect place(double from, double to) => Rect.fromLTRB(
              rtl ? width - to : from,
              top,
              rtl ? width - from : to,
              top + height,
            );
            final slot = place(fieldStart, math.max(fieldStart, fieldEnd));
            final actionsRect = place(
              actionsStart,
              actionsStart + actionsWidth,
            );
            final fallbackGroup = place(fieldEnd - height, fieldEnd);
            final cancelRect = place(end - height, end);
            final search = AnimatedBuilder(
              animation: Listenable.merge([motion.listenable, origin]),
              child: OverflowBox(
                alignment: AlignmentDirectional.centerStart,
                minWidth: slot.width,
                maxWidth: slot.width,
                child: field,
              ),
              builder: (_, content) => _buildSearchFrame(
                content: content,
                glyph: glyph,
                slot: slot,
                actionsRect: actionsRect,
                fallbackGroup: fallbackGroup,
                cancelRect: cancelRect,
                height: height,
                rtl: rtl,
              ),
            );
            return LiquidGlassFade(
              opacity: opacity,
              child: GooSurface(
                glass: glass,
                color: color,
                child: TonalButtonTheme(glass: glass != null, child: search),
              ),
            );
          },
        ),
      ),
    );
  }
}
