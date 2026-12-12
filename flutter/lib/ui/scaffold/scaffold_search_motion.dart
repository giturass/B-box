part of 'scaffold.dart';

// iOS 27's bar search, as the simulator shows it. Opening, its button group
// gives up the search button and the field grows out of what is left, about
// 3% over at its peak 0.24 s on; closing, it shrinks back in 0.15 s, and the
// group takes the search button back with a swell. A back button takes the
// field back, the group its cancel button; the glass swells through the change
// as under a press. Each part starts as the last slows, where iOS pauses.
// A lone button takes a field at the bar's end in on a softer spring, then
// swells; past one across the bar it re-forms out of a droplet that starts a
// quarter of the way to the field at a quarter of its size and overshoots,
// or, while a back button takes the field, pinches off the field's end.
final _searchSpring = SpringDescription.withDampingRatio(
  mass: 1,
  stiffness: 390,
  ratio: 0.75,
);
final _searchCloseSpring = SpringDescription.withDampingRatio(
  mass: 1,
  stiffness: 600,
  ratio: 0.75,
);
final _searchMorphSpring = SpringDescription.withDampingRatio(
  mass: 1,
  stiffness: 241,
  ratio: 0.77,
);
final _droplet = SpringSimulation(dropletSpring, 0, 1, 0);
const double _dropletSize = 0.25;
const _searchSettleDuration = Duration(milliseconds: 450);
final _searchCurve = SpringCurve(_searchSpring, seconds: 0.45);

class _SearchFrame {
  const _SearchFrame({
    required this.fieldGrowth,
    required this.slotCollapse,
    required this.fieldOpacity,
    required this.titleOpacity,
    required this.actionsOpacity,
    required this.flankOpacity,
    required this.contentOpacity,
    required this.glyphOpacity,
    required this.groupSwell,
    required this.leadingOpacity,
    required this.towardLeading,
    required this.glassLift,
    required this.leadOpacity,
    required this.fieldGlyphOpacity,
    required this.fieldSwell,
    required this.dropletOffset,
    required this.dropletSize,
    required this.flankScale,
  });

  static const closed = _SearchFrame(
    fieldGrowth: 0,
    slotCollapse: 0,
    fieldOpacity: 0,
    titleOpacity: 1,
    actionsOpacity: 1,
    flankOpacity: 0,
    contentOpacity: 0,
    glyphOpacity: 1,
    groupSwell: 0,
    leadingOpacity: 1,
    towardLeading: 0,
    glassLift: 0,
    leadOpacity: 1,
    fieldGlyphOpacity: 0,
    fieldSwell: 0,
    dropletOffset: 0,
    dropletSize: 1,
    flankScale: 1,
  );

  static const open = _SearchFrame(
    fieldGrowth: 1,
    slotCollapse: 1,
    fieldOpacity: 1,
    titleOpacity: 0,
    actionsOpacity: 0,
    flankOpacity: 1,
    contentOpacity: 1,
    glyphOpacity: 0,
    groupSwell: 0,
    leadingOpacity: 0,
    towardLeading: 0,
    glassLift: 0,
    leadOpacity: 0,
    fieldGlyphOpacity: 0,
    fieldSwell: 0,
    dropletOffset: 0,
    dropletSize: 1,
    flankScale: 1,
  );

  final double fieldGrowth;
  final double slotCollapse;
  final double fieldOpacity;
  final double titleOpacity;
  final double actionsOpacity;
  final double flankOpacity;
  final double contentOpacity;
  final double glyphOpacity;
  final double groupSwell;
  final double leadingOpacity;
  final double towardLeading;
  final double glassLift;
  final double leadOpacity;
  final double fieldGlyphOpacity;
  final double fieldSwell;
  final double dropletOffset;
  final double dropletSize;
  final double flankScale;
}

/// How a closing bar's search gives its button back.
enum _SearchReturn { group, morph, droplet, pinch }

/// One opening or closing of a bar's search, in seconds from its start as
/// iOS 27 times each part.
class _SearchMove {
  _SearchMove({
    required this.opens,
    required this.returns,
    required this.from,
    required Simulation this.growth,
    required this.delay,
  });

  _SearchMove.settled({required this.opens})
    : returns = _SearchReturn.group,
      from = opens ? _SearchFrame.open : _SearchFrame.closed,
      growth = null,
      delay = 0;

  final bool opens;
  final _SearchReturn returns;
  final _SearchFrame from;
  final Simulation? growth;
  final double delay;

  double growthAt(double time) =>
      growth?.x(math.max(0, time - delay)) ?? (opens ? 1 : 0);

  double growthVelocityAt(double time) =>
      time < delay ? 0 : growth?.dx(time - delay) ?? 0;

  bool growthSettledAt(double time) =>
      growth?.isDone(math.max(0, time - delay)) ?? true;

  bool isDoneAt(double time) =>
      time >=
          (opens
              ? 0.29
              : switch (returns) {
                  _SearchReturn.group => 0.55,
                  _SearchReturn.morph => 0.75,
                  _SearchReturn.droplet => 0.8,
                  _SearchReturn.pinch => 0.7,
                }) &&
      growthSettledAt(time);

  static double _step(
    double time,
    double from,
    double target,
    double start,
    double end, [
    Curve curve = Curves.linear,
  ]) {
    final t = ((time - start) / (end - start)).clamp(0.0, 1.0);
    return lerpDouble(from, target, curve.transform(t))!;
  }

  _SearchFrame at(double time) {
    if (isDoneAt(time)) {
      return opens ? _SearchFrame.open : _SearchFrame.closed;
    }
    return opens ? _openingAt(time) : _closingAt(time);
  }

  _SearchFrame _openingAt(double time) {
    final from = this.from;
    final actionsOpacity = _step(time, from.actionsOpacity, 0, 0.02, 0.08);
    return _SearchFrame(
      fieldGrowth: growthAt(time),
      slotCollapse: _step(time, from.slotCollapse, 1, 0, 0.08, Curves.easeOut),
      fieldOpacity: _step(time, from.fieldOpacity, 1, 0, 0.05),
      titleOpacity: _step(time, from.titleOpacity, 0, 0, 0.08),
      actionsOpacity: actionsOpacity,
      flankOpacity: _step(time, from.flankOpacity, 1, 0.08, 0.2),
      contentOpacity: _step(time, from.contentOpacity, 1, 0.07, 0.22),
      glyphOpacity: _step(time, from.glyphOpacity, 0, 0, 0.03),
      groupSwell: _step(time, from.groupSwell, 0, 0, 0.1),
      leadingOpacity: _step(time, from.leadingOpacity, 0, 0, 0.02),
      towardLeading: _step(time, from.towardLeading, 0, 0, 0.08),
      glassLift: _step(
        time,
        _step(time, from.glassLift, 1, 0.02, 0.12, Curves.easeOut),
        0,
        0.16,
        0.29,
        Curves.easeInOut,
      ),
      leadOpacity: _step(time, from.leadOpacity, 0, 0.02, 0.08),
      fieldGlyphOpacity: _step(time, from.fieldGlyphOpacity, 0, 0, 0.03),
      fieldSwell: _step(time, from.fieldSwell, 0, 0, 0.1),
      dropletOffset: _step(time, from.dropletOffset, 0, 0, 0.05),
      dropletSize: _step(time, from.dropletSize, 1, 0, 0.05),
      flankScale: _step(time, from.flankScale, 1, 0, 0.05),
    );
  }

  _SearchFrame _closingAt(double time) {
    final from = this.from;
    final returns = this.returns;
    final grouped = returns == _SearchReturn.group;
    final morphs = returns == _SearchReturn.morph;
    final drips = returns == _SearchReturn.droplet;
    final pinches = returns == _SearchReturn.pinch;
    final actionsOpacity = _step(time, from.actionsOpacity, 1, 0.18, 0.26);
    final swell = grouped
        ? _step(
            time,
            _step(time, from.groupSwell, 1, 0.27, 0.36, Curves.easeOut),
            0,
            0.36,
            0.55,
            Curves.easeInOut,
          )
        : _step(time, from.groupSwell, 0, 0, 0.1) +
              (morphs ? 0.8 * riseAndFall(time - 0.25, 0.26, 18) : 0);
    final droplet = _droplet.x(time);
    return _SearchFrame(
      fieldGrowth: growthAt(time),
      slotCollapse: _step(
        time,
        from.slotCollapse,
        0,
        0.17,
        0.33,
        Curves.easeInOut,
      ),
      fieldOpacity: switch (returns) {
        _SearchReturn.group ||
        _SearchReturn.pinch => _step(time, from.fieldOpacity, 0, 0.19, 0.29),
        _SearchReturn.morph => _step(time, from.fieldOpacity, 0, 0.62, 0.7),
        _SearchReturn.droplet => _step(time, from.fieldOpacity, 0, 0.02, 0.12),
      },
      titleOpacity: _step(time, from.titleOpacity, 1, 0.08, 0.19),
      actionsOpacity: actionsOpacity,
      flankOpacity: drips || pinches
          ? _step(time, from.flankOpacity, 0, 0, 0.03)
          : _step(time, from.flankOpacity, 0, 0.11, 0.2),
      contentOpacity: _step(time, from.contentOpacity, 0, 0, 0.04),
      glyphOpacity: switch (returns) {
        _SearchReturn.group => _step(time, from.glyphOpacity, 1, 0.3, 0.46),
        _SearchReturn.morph => _step(time, from.glyphOpacity, 1, 0, 0.02),
        _SearchReturn.droplet => _step(time, from.glyphOpacity, 1, 0.3, 0.5),
        _SearchReturn.pinch => _step(time, from.glyphOpacity, 1, 0.14, 0.3),
      },
      groupSwell: swell,
      leadingOpacity: _step(time, from.leadingOpacity, 1, 0.16, 0.19),
      towardLeading: _step(
        time,
        _step(time, from.towardLeading, 1, 0, 0.08),
        0,
        0.4,
        0.41,
      ),
      glassLift: grouped || pinches
          ? _step(
              time,
              _step(time, from.glassLift, 1, 0.06, 0.16, Curves.easeOut),
              0,
              0.21,
              0.32,
              Curves.easeInOut,
            )
          : _step(time, from.glassLift, 0, 0, 0.1),
      leadOpacity: switch (returns) {
        _SearchReturn.group => actionsOpacity,
        _SearchReturn.morph => _step(time, from.leadOpacity, 1, 0.61, 0.62),
        _SearchReturn.droplet ||
        _SearchReturn.pinch => _step(time, from.leadOpacity, 1, 0, 0.02),
      },
      fieldGlyphOpacity: morphs
          ? _step(time, from.fieldGlyphOpacity, 1, 0.33, 0.45)
          : _step(time, from.fieldGlyphOpacity, 0, 0, 0.03),
      fieldSwell: morphs ? swell : _step(time, from.fieldSwell, 0, 0, 0.1),
      dropletOffset: switch (returns) {
        _SearchReturn.droplet =>
          _dropletSize * (1 - droplet - 0.71 * riseAndFall(time, 0.19, 5.7)),
        _SearchReturn.pinch => 0.46 * (1 - droplet),
        _ => _step(time, from.dropletOffset, 0, 0, 0.05),
      },
      dropletSize: switch (returns) {
        _SearchReturn.droplet => lerpDouble(
          _dropletSize,
          1,
          _droplet.x(math.max(0, time - 0.31)),
        )!,
        _SearchReturn.pinch => droplet,
        _ => _step(time, from.dropletSize, 1, 0, 0.05),
      },
      flankScale: drips || pinches
          ? _step(time, from.flankScale, 0, 0, 0.05)
          : _step(time, from.flankScale, 1, 0, 0.05),
    );
  }
}

class _SearchClock extends Simulation {
  _SearchClock(this.move);

  final _SearchMove move;

  @override
  double x(double time) => time;

  @override
  double dx(double time) => 1;

  @override
  bool isDone(double time) => move.isDoneAt(time);
}

class _SearchChannel extends Animatable<double> {
  const _SearchChannel(this.motion, this.of);

  final _SearchMotion motion;
  final double Function(_SearchFrame frame) of;

  @override
  double transform(double t) => of(motion.frame);
}

class _SearchMotion {
  _SearchMotion(TickerProvider vsync)
    : _clock = AnimationController.unbounded(vsync: vsync);

  final AnimationController _clock;
  var _move = _SearchMove.settled(opens: false);
  ({_SearchMove move, double time, _SearchFrame frame})? _last;

  Listenable get listenable => _clock;

  bool get isAnimating => _clock.isAnimating;

  _SearchFrame get frame {
    final time = _clock.value;
    final last = _last;
    if (last != null && identical(last.move, _move) && last.time == time) {
      return last.frame;
    }
    final frame = _move.at(time);
    _last = (move: _move, time: time, frame: frame);
    return frame;
  }

  Animation<double> drive(double Function(_SearchFrame frame) of) =>
      _clock.drive(_SearchChannel(this, of));

  void addStatusListener(AnimationStatusListener listener) =>
      _clock.addStatusListener(listener);

  void moveTo({
    required bool open,
    _SearchReturn returns = _SearchReturn.group,
  }) {
    final time = _clock.value;
    final last = _move;
    _move = _SearchMove(
      opens: open,
      returns: returns,
      from: last.at(time),
      growth: SpringSimulation(
        open
            ? _searchSpring
            : switch (returns) {
                _SearchReturn.group => _searchCloseSpring,
                _SearchReturn.morph => _searchMorphSpring,
                _SearchReturn.droplet => dropletSpring,
                _SearchReturn.pinch => _searchCloseSpring,
              },
        last.growthAt(time),
        open ? 1 : 0,
        last.growthVelocityAt(time),
        snapToEnd: true,
      ),
      // A field already moving turns back at once.
      delay: !last.growthSettledAt(time)
          ? 0
          : open
          ? 0.05
          : returns == _SearchReturn.group || returns == _SearchReturn.pinch
          ? 0.04
          : 0,
    );
    _clock.animateWith(_SearchClock(_move));
  }

  void jumpTo({required bool open}) {
    _move = _SearchMove.settled(opens: open);
    _clock.value = 0;
  }

  void dispose() => _clock.dispose();
}

class _SearchOrigin {
  const _SearchOrigin(
    this.group,
    this.withoutSearch,
    this.leading, {
    this.lone = false,
    this.field,
  });

  factory _SearchOrigin.of(
    Rect group, {
    required Rect? lead,
    required Rect? leading,
  }) {
    final button = TonalButtonSize.bar.button;
    final back = leading == null
        ? null
        : Rect.fromCenter(
            center: leading.center,
            width: button,
            height: button,
          );
    if (lead == null) {
      return _SearchOrigin(group, group, back, lone: true);
    }
    return lead.center.dx < group.center.dx
        ? _SearchOrigin(
            Rect.fromLTRB(
              lead.right - button,
              group.top,
              group.right,
              group.bottom,
            ),
            Rect.fromLTRB(lead.right, group.top, group.right, group.bottom),
            back,
          )
        : _SearchOrigin(
            Rect.fromLTRB(
              group.left,
              group.top,
              lead.left + button,
              group.bottom,
            ),
            Rect.fromLTRB(group.left, group.top, lead.left, group.bottom),
            back,
          );
  }

  final Rect group;
  final Rect withoutSearch;
  final Rect? leading;
  final bool lone;
  final Rect? field;

  double get toField => field == null ? 0 : field!.center.dx - group.center.dx;

  _SearchOrigin withField(Rect? field) =>
      _SearchOrigin(group, withoutSearch, leading, lone: lone, field: field);

  Rect at(double slotCollapse) =>
      Rect.lerp(group, withoutSearch, slotCollapse)!;
}
