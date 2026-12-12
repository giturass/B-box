import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/services.dart';
import 'package:prism_ui/shapes/shapes.dart';
import '../widgets.dart';
import '../pages/profiles.dart';
import 'start_toggle.dart';
import 'shape_badge.dart';
import 'dashboard_chip.dart';
import 'ip_score.dart';
import 'record.dart';
import '../common/ip_quality.dart';
import '../common/ip_quality_cache.dart';
import '../common/routed_ip_probe.dart';

/// Converts a 2-letter ISO 3166-1 alpha-2 country/region code into its
/// Regional Indicator flag emoji, rendered via the bundled Twemoji font.
String? countryFlagEmoji(String? code) {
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

typedef EgressSnapshot = ({
  Json info,
  IpQuality? quality,
  bool checking,
  bool qualityFailed,
  List<IpQualityFailure> failures,
});

/// Mobile layout adapted from FlClash's current_outbound.dart, with sing-box data.
class StatusPanel extends StatefulWidget {
  const StatusPanel({super.key});
  @override State<StatusPanel> createState() => _StatusPanelState();
}

class _StatusPanelState extends State<StatusPanel> with WidgetsBindingObserver {
  // FlClash common/constant.dart and providers/routed_probe.dart.
  static const _throttleDuration = Duration(seconds: 5);
  static const _moveSettleDuration = Duration(milliseconds: 300);
  bool _busy = false, _checking = false, _qualityChecking = false;
  Json? _egress;
  IpQuality? _quality;
  List<IpQualityFailure> _qualityFailures = const [];
  bool _qualityFailed = false;
  String? _error, _qualityError, _stamp;
  BoxController? _box;
  RoutedIpProbe? _probe;
  Timer? _qualityExpiry, _cooldown, _settle;
  final _detailsRevision = ValueNotifier(0);
  int _generation = 0;
  bool _foreground = true, _refreshScheduled = false;
  bool _ipDue = true, _qualityDue = false, _manual = false, _routeChanged = false;

  static bool _visible(AppLifecycleState? state) => state == null ||
      state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground = _visible(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = _visible(state);
    // Like FlClash, visibility alone does not invalidate a successful answer
    // or cancel work already sent. Route changes still cancel stale requests.
    if (_foreground) {
      if (state == AppLifecycleState.resumed && !_checking && (_egress == null || _error != null)) _ipDue = true;
      _scheduleRefresh();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final box = context.box;
    if (!identical(_box, box)) {
      _box?.stateChanges.removeListener(_syncRoute);
      _box = box;
      box.stateChanges.addListener(_syncRoute);
    }
    _syncRoute();
  }

  void _syncRoute() {
    // Paused applications do not render frames. Observe controller events so
    // route changes cancel stale requests without waiting for a widget rebuild.
    final box = _box!;
    final selections = box.groups.map((g) => '${g['tag']}:${g['selected']}').toList()..sort();
    final addresses = box.lanAddresses..sort();
    final route = box.running ? '${box.dashboard['startedAt']}:${box.selectedProfileId}:${box.dashboard['mode']?.toString().toLowerCase()}:${selections.join(',')}' : '';
    final stamp = '${box.dashboard['status']}:${box.running}:${box.remote}:${box.dashboard['remote']}:$route:${box.lan['stamp']}:$addresses';
    if (_stamp == stamp) return;
    final changed = _stamp != null;
    _stamp = stamp;
    _generation++;
    _probe?.cancel();
    _probe = null;
    _qualityExpiry?.cancel();
    setState(() {
      _egress = null;
      _quality = null;
      _qualityFailures = const [];
      _qualityFailed = false;
      _error = null;
      _qualityError = null;
      _checking = false;
      _qualityChecking = false;
      _ipDue = true;
      _qualityDue = false;
      _manual = false;
      _routeChanged = changed;
    });
    _detailsRevision.value++;
    if (changed && _settle == null) {
      _settle = Timer(_moveSettleDuration, () { _settle = null; _scheduleRefresh(); });
    }
    _scheduleRefresh();
  }

  void _scheduleRefresh() {
    if (_refreshScheduled) return;
    _refreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (mounted) _flushRefresh();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _retry() {
    if (_checking || _qualityChecking) return;
    _ipDue = true;
    _manual = true;
    _scheduleRefresh();
  }

  void _retryQuality() {
    if (_checking || _qualityChecking || _egress == null) return;
    _qualityDue = true;
    _manual = true;
    _scheduleRefresh();
  }

  void _flushRefresh() {
    final box = context.box;
    if (!_foreground || _checking || _qualityChecking || box.transitioning || box.remote) return;
    if (_ipDue && !_manual && (_settle != null || (!_routeChanged && _cooldown != null))) return;
    if (_ipDue || _qualityDue) unawaited(_refresh(readIp: _ipDue, manual: _manual));
  }

  Future<void> _refresh({required bool readIp, required bool manual}) async {
    final box = context.box;
    final retryQualityFor = manual && _qualityError != null ? (_egress?['ip']) : null;
    _ipDue = false;
    _qualityDue = false;
    _manual = false;
    _routeChanged = false;
    if (readIp) {
      _cooldown?.cancel();
      _cooldown = Timer(_throttleDuration, () { _cooldown = null; _scheduleRefresh(); });
    }
    final generation = ++_generation;
    _qualityExpiry?.cancel();
    final probe = RoutedIpProbe(box);
    _probe?.cancel();
    _probe = probe;
    setState(() {
      _checking = readIp;
      _qualityChecking = !readIp;
      _error = null;
      _qualityError = null;
      _quality = null;
      _qualityFailures = const [];
      _qualityFailed = false;
    });
    _detailsRevision.value++;
    try {
      final result = readIp ? await probe.egress() : _egress!;
      if (!mounted || generation != _generation) return;
      final ip = result['ip'] as String?;
      setState(() {
        _egress = result.isEmpty ? null : result;
        _checking = false;
        _qualityChecking = ip != null;
      });
      _detailsRevision.value++;
      if (ip == null) return;
      try {
        if (!readIp) await probe.open();
        final record = await box.ipQualities.lookup(probe, ip, refresh: !readIp || ip == retryQualityFor);
        if (!mounted || generation != _generation) return;
        setState(() {
          result.remove('qualityError');
          result.remove('qualityFailures');
          result.addAll(record.quality.toDashboard(record.checkedAt));
          _quality = record.quality;
          _qualityFailures = const [];
          _qualityFailed = false;
          _qualityChecking = false;
        });
        _detailsRevision.value++;
        final remaining = record.checkedAt.add(IpQualityCache.maxAge).difference(DateTime.now());
        _qualityExpiry = Timer(remaining.isNegative ? Duration.zero : remaining, () {
          if (mounted && generation == _generation) {
            _qualityDue = true;
            _scheduleRefresh();
          }
        });
      } catch (error) {
        if (mounted && generation == _generation) {
          setState(() {
            _qualityChecking = false;
            _quality = null;
            _qualityFailed = true;
            _qualityError = BoxController.describe(error);
            result['qualityError'] = _qualityError;
            if (error is IpQualityLookupException) {
              _qualityFailures = error.failures;
              result['qualityFailures'] = [
                for (final failure in error.failures)
                  {'source': failure.source.label, 'status': failure.status.name},
              ];
            } else {
              _qualityFailures = const [];
            }
          });
          _detailsRevision.value++;
        }
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _egress = null;
          _quality = null;
          _qualityFailures = const [];
          _qualityFailed = false;
          _error = BoxController.describe(error);
        });
        _detailsRevision.value++;
      }
    } finally {
      await probe.close();
      if (mounted && generation == _generation) {
        setState(() {
          _checking = false;
          _qualityChecking = false;
          _probe = null;
        });
        _detailsRevision.value++;
        if (_ipDue || _qualityDue) _scheduleRefresh();
      }
    }
  }

  EgressSnapshot _snapshotFor(Json fallback) => (
    info: _egress ?? fallback,
    quality: _quality,
    checking: _checking || _qualityChecking,
    qualityFailed: _qualityFailed,
    failures: _qualityFailures,
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _box?.stateChanges.removeListener(_syncRoute);
    _generation++;
    _probe?.cancel();
    _qualityExpiry?.cancel();
    _cooldown?.cancel();
    _settle?.cancel();
    _detailsRevision.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    final box = context.box;
    if (_busy || box.transitioning) return;
    if (!box.running && box.selectedProfile == null) {
      await openForm(context, const AddProfilePage());
      return;
    }
    setState(() => _busy = true);
    await box.act(box.running ? 'service.stop' : 'service.start');
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final box = context.box, color = context.colorScheme;
    final status = box.transitioning ? box.dashboard['status'].toString() : box.running ? 'Running' : 'Not running';
    final info = _egress;
    final ip = info?['ip'] as String?;
    final quality = _quality;
    final foreground = box.running ? color.onSurface : color.onSurfaceVariant;
    final scale = math.max(1.0, MediaQuery.textScalerOf(context).scale(1));
    final ipStyle = AppTextStyle.title2.of(context, emphasized: true).toTabular.copyWith(color: foreground, letterSpacing: 0);
    final ipLoading = _checking || (_routeChanged && _ipDue && !box.transitioning && !box.remote);
    final loading = (ipLoading && ip == null) || _qualityChecking;
    final organization = (info?['organization'] as String?)?.isNotEmpty == true
        ? info!['organization'] as String
        : info?['asn'] as String?;
    final bloom = box.preferences['statusCardStyle'] != 'classic';
    final buttonSize = bloom ? 100.0 : 88.0;
    final buttonEnd = bloom ? 18.0 : 16.0;
    return Semantics(
      container: true,
      label: context.tr('Status'),
      child: BoxPanel(
        padding: EdgeInsets.zero,
        clipBehavior: Clip.none,
        child: Stack(children: [
          Positioned.fill(
            child: ClipPath(
              clipper: ShapeBorderClipper(shape: AppShape.all(34), textDirection: Directionality.of(context)),
              child: bloom
                  ? GlowBackdrop(running: box.running, centerFromEnd: buttonEnd + buttonSize / 2, buttonSize: buttonSize)
                  : Stack(clipBehavior: Clip.none, children: [
                      PositionedDirectional(
                        end: -60,
                        top: -66,
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(end: box.running ? 1 : 0),
                          duration: context.motionDuration(const Duration(milliseconds: 450)),
                          curve: Curves.easeOutBack,
                          builder: (_, progress, _) => Transform.rotate(
                            angle: math.pi / 6 * progress,
                            child: Transform.scale(
                              scale: 1 + .12 * progress,
                              child: ShapeBadge(
                                shape: MaterialShapes.cookie12Sided,
                                size: 240,
                                color: Color.lerp(
                                  SurfaceLevel.block.colorOf(color),
                                  Color.alphaBlend(color.primary.withValues(alpha: .1), SurfaceLevel.card.colorOf(color)),
                                  progress.clamp(0, 1),
                                )!,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ]),
            ),
          ),
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(20, 18, buttonEnd, 18),
            child: Row(spacing: 10, children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                    height: 26 * scale,
                    child: Row(spacing: 8, children: [
                      GlyphIcon(AppGlyphs.status, size: 18, color: color.onSurfaceVariant),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, constraints) => Row(spacing: 8, children: [
                            Flexible(
                              child: Text(
                                context.tr('Status'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyle.subheadline.of(context, emphasized: true),
                              ),
                            ),
                            ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: math.max(0, constraints.maxWidth - 8)),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: AlignmentDirectional.centerStart,
                                child: DashboardChip(
                                  label: context.tr(status),
                                  tone: box.running ? DashboardChipTone.ok : DashboardChipTone.idle,
                                  dot: box.running,
                                ),
                              ),
                            ),
                          ]),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  Row(spacing: 12, children: [
                    _CountryBadge(
                      country: info?['country'] as String?,
                      active: box.running,
                      checking: ipLoading || _qualityChecking,
                      onRefresh: !box.transitioning && !box.remote && !_checking && !_qualityChecking ? _retry : null,
                    ),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        SizedBox(
                          height: AppTextStyle.title2.leading * scale,
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: ip != null
                                ? Tooltip(
                                    message: context.tr('Outbound IP details'),
                                    triggerMode: TooltipTriggerMode.manual,
                                    child: FocusRing(
                                      shape: AppShape.xs,
                                      standsOff: true,
                                      child: PressRegion(
                                        onTap: () => openForm(
                                          context,
                                          EgressDetails(
                                            info: info!,
                                            updates: _detailsRevision,
                                            snapshot: () => _snapshotFor(info),
                                            onRefresh: !box.transitioning && !box.remote ? _retryQuality : null,
                                          ),
                                        ),
                                        shape: AppShape.xs,
                                        overlay: PressRegion.focusOverlay,
                                        child: _IpText(ip: ip, style: ipStyle),
                                      ),
                                    ),
                                  )
                                : ipLoading
                                ? SkeletonText(width: 140, style: ipStyle)
                                : Text(
                                    _error == null ? '—' : context.tr('Check failed'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ipStyle.copyWith(color: _error == null ? foreground : color.error),
                                  ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        SizedBox(
                          height: 28,
                          child: _error != null && ip == null
                              ? Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Tooltip(
                                    message: _error!,
                                    triggerMode: TooltipTriggerMode.tap,
                                    child: Text(
                                      context.tr('Tap icon to retry'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: _statusLabelStyle(context),
                                    ),
                                  ),
                                )
                              : Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: AlignmentDirectional.centerStart,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      spacing: 6,
                                      children: [
                                        if (loading) ...[
                                          const SkeletonPill(width: 48, height: 28),
                                          const SkeletonPill(width: 48, height: 28),
                                        ] else if (quality != null) ...[
                                          Semantics(
                                            label: context.tr(quality.type.label),
                                            excludeSemantics: true,
                                            child: DashboardChip(
                                              label: context.tr(quality.type.shortLabel),
                                              large: true,
                                            ),
                                          ),
                                          if (quality.level case final level?)
                                            Semantics(
                                              label: '${context.tr('Quality')} ${context.tr(level.label)}',
                                              excludeSemantics: true,
                                              child: DashboardChip(
                                                label: '${context.tr('Quality')} ${context.tr(level.label)}',
                                                tone: level.chipTone,
                                                large: true,
                                              ),
                                            ),
                                        ] else
                                          Tooltip(
                                            message: _qualityError == null ? '' : context.tr('IP quality unavailable'),
                                            triggerMode: TooltipTriggerMode.tap,
                                            child: DashboardChip(
                                              label: context.tr('Unknown type'),
                                              large: true,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                        ),
                      ]),
                    ),
                  ]),
                  const SizedBox(height: 16),
                  LayoutBuilder(
                    builder: (context, constraints) => Row(spacing: 24, children: [
                      ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: math.max(0, constraints.maxWidth - 24)),
                        child: _StatusCell(
                          label: 'Run time',
                          child: _RuntimeValue(startedAt: box.running ? (box.dashboard['startedAt'] as num?)?.toInt() : null),
                        ),
                      ),
                      Flexible(
                        child: _StatusCell(
                          label: 'Organization',
                          child: organization != null
                              ? Text(organization, maxLines: 1, overflow: TextOverflow.ellipsis, style: _statusCellStyle(context))
                              : loading
                              ? SkeletonText(width: 96, style: _statusCellStyle(context))
                              : Text('—', maxLines: 1, style: _statusCellStyle(context)),
                        ),
                      ),
                    ]),
                  ),
                ]),
              ),
              SizedBox(
                width: buttonSize,
                child: Center(
                  child: box.remote
                      ? const GlyphIcon(AppGlyphs.proxies, size: 60)
                      : bloom
                      ? BloomStartToggle(
                          size: buttonSize,
                          enabled: (box.running || box.selectedProfile != null) && !_busy && !box.transitioning,
                          running: box.running,
                          suspended: false,
                          onTap: _toggle,
                        )
                      : StartToggle(
                          size: buttonSize,
                          enabled: (box.running || box.selectedProfile != null) && !_busy && !box.transitioning,
                          running: box.running,
                          suspended: false,
                          onTap: _toggle,
                        ),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// FlClash stops shrinking at 75% so a long IPv6 address remains readable.
class _IpText extends StatelessWidget {
  const _IpText({required this.ip, required this.style});
  final String ip;
  final TextStyle style;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    final width = MeasureScope.of(context).computeTextSize(Text(ip, style: style)).width;
    if (width * .75 <= constraints.maxWidth) {
      return FittedBox(fit: BoxFit.scaleDown, alignment: AlignmentDirectional.centerStart, child: Text(ip, maxLines: 1, style: style));
    }
    return Text(ip, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
  });
}

/// Non-circular clover badge displaying the exit country/region flag via the
/// bundled Twemoji font rather than a circular flag image.
class _CountryBadge extends StatefulWidget {
  const _CountryBadge({this.country, required this.active, required this.checking, this.onRefresh});
  final String? country;
  final bool active, checking;
  final VoidCallback? onRefresh;
  @override State<_CountryBadge> createState() => _CountryBadgeState();
}

class _CountryBadgeState extends State<_CountryBadge> with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));
  bool _hovered = false, _focused = false;

  @override void didChangeDependencies() { super.didChangeDependencies(); _spin(); }

  @override
  void didUpdateWidget(_CountryBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.checking != widget.checking) _spin();
  }

  void _spin() {
    if (context.disableAnimations) {
      _turn.value = 0;
    } else if (widget.checking) {
      _turn.repeat();
    } else {
      final rest = (_turn.value * 4).ceil() / 4;
      _turn.animateTo(rest, duration: const Duration(milliseconds: 1500) * (rest - _turn.value));
    }
  }

  @override void dispose() { _turn.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final color = widget.active ? context.colorScheme.onSurface : context.colorScheme.onSurfaceVariant;
    final enabled = widget.onRefresh != null;
    final background = Color.alphaBlend(
      color.withValues(alpha: enabled && _hovered ? .08 : 0),
      SurfaceLevel.inset.colorOf(context.colorScheme),
    );
    final rawCode = widget.country?.trim();
    final flag = countryFlagEmoji(rawCode);
    final Widget badgeChild = flag != null
        ? Semantics(
            label: rawCode!.toUpperCase(),
            excludeSemantics: true,
            child: MediaQuery.withNoTextScaling(
              child: EmojiText(
                flag,
                maxLines: 1,
                style: const TextStyle(fontSize: 22, height: 1),
              ),
            ),
          )
        : rawCode != null && rawCode.isNotEmpty
        ? Text(
            rawCode.toUpperCase(),
            maxLines: 1,
            style: AppTextStyle.footnote.of(context, emphasized: true).copyWith(
              color: color,
              letterSpacing: .04 * AppTextStyle.footnote.size,
            ),
          )
        : GlyphIcon(AppGlyphs.proxies, size: 48 * .42, color: color);
    return Tooltip(
      message: context.tr('Retry'),
      triggerMode: TooltipTriggerMode.tap,
      child: Semantics(
        button: true,
        label: context.tr('Retry'),
        enabled: enabled,
        child: PressRegion(
          onTap: widget.onRefresh,
          onHover: (value) => setState(() => _hovered = value),
          onFocusChange: (value) => setState(() => _focused = value),
          child: ElasticPress(
            enabled: enabled,
            child: AnimatedBuilder(
              animation: _turn,
              builder: (_, child) => ShapeBadge(
                shape: MaterialShapes.clover4Leaf,
                color: background,
                size: 48,
                rotation: _turn.value * 2 * math.pi,
                ring: _focused ? focusRingSide(context.colorScheme) : null,
                child: child,
              ),
              child: badgeChild,
            ),
          ),
        ),
      ),
    );
  }
}

TextStyle _statusLabelStyle(BuildContext context) => AppTextStyle.caption1.of(context).toTabular.copyWith(color: context.colorScheme.onSurfaceVariant);
TextStyle _statusCellStyle(BuildContext context) => AppTextStyle.subheadline.of(context, emphasized: true).toTabular;

class _StatusCell extends StatelessWidget {
  const _StatusCell({required this.label, required this.child});
  final String label;
  final Widget child;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
    Text(context.tr(label), maxLines: 1, overflow: TextOverflow.ellipsis, style: _statusLabelStyle(context)),
    const SizedBox(height: 2),
    child,
  ]);
}

class _RuntimeValue extends StatefulWidget {
  const _RuntimeValue({this.startedAt});
  final int? startedAt;
  @override State<_RuntimeValue> createState() => _RuntimeValueState();
}

class _RuntimeValueState extends State<_RuntimeValue> {
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.startedAt != null) setState(() {});
    });
  }
  @override void dispose() { _timer?.cancel(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final seconds = widget.startedAt == null ? 0 : math.min(999 * 3600 + 59 * 60 + 59, math.max(0, (DateTime.now().millisecondsSinceEpoch - widget.startedAt!) ~/ 1000));
    final text = widget.startedAt == null ? '—' : [seconds ~/ 3600, seconds ~/ 60 % 60, seconds % 60].map((n) => n.toString().padLeft(2, '0')).join(':');
    return Text(text, maxLines: 1, style: _statusCellStyle(context));
  }
}

class EgressDetails extends StatelessWidget {
  const EgressDetails({
    super.key,
    required this.info,
    this.updates,
    this.snapshot,
    this.onRefresh,
  });

  final Json info;
  final ValueListenable<int>? updates;
  final EgressSnapshot Function()? snapshot;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) => updates == null
      ? _page(context)
      : ValueListenableBuilder<int>(valueListenable: updates!, builder: (context, _, _) => _page(context));

  Widget _page(BuildContext context) {
    final state = snapshot?.call();
    final data = state?.info ?? info;
    final quality = state?.quality;
    final checking = state?.checking ?? false;
    final failed = state?.qualityFailed ?? (quality == null && data['qualityError'] != null);
    final failures = state?.failures ?? const <IpQualityFailure>[];
    final ip = data['ip']?.toString() ?? '—';
    final country = (data['country'] as String?)?.trim();
    final flag = countryFlagEmoji(country);
    final ipSource = data['ipSource']?.toString();
    final checkedAt = data['qualityCheckedAt'] ?? data['checkedAt'];
    final organization = quality?.organization ?? data['organization'] as String?;
    final asn = quality?.asn != null ? 'AS${quality!.asn}' : data['asn'] as String?;
    final sources = quality != null
        ? quality.reports.map((report) => report.source.label).join(' · ')
        : data['source'] as String?;
    final qualityLoading = quality == null && !failed;
    Widget valueOf(String? text, {required double width}) => qualityLoading
        ? SkeletonText(width: width)
        : Text(text != null && text.isNotEmpty ? text : '—');
    return BoxPage(
      title: 'Outbound IP',
      actions: [
        if (onRefresh != null)
          IconButtonData(
            glyph: AppGlyphs.refresh,
            tooltip: context.tr('Refresh'),
            isLoading: checking,
            onPressed: checking ? null : onRefresh,
          ),
        IconButtonData(
          glyph: AppGlyphs.copy,
          tooltip: context.tr('Copy'),
          onPressed: ip == '—' ? null : () => Clipboard.setData(ClipboardData(text: ip)),
        ),
      ],
      children: [
        IpScoreDial(quality: quality, failed: failed),
        if (!failed) IpScoreBreakdown(quality: quality),
        generateSection(
          title: context.tr('Network'),
          items: [
            DetailRow.text(title: 'IP', value: ip, monospace: true),
            if (country != null && country.isNotEmpty)
              DetailRow(
                title: context.tr('Country'),
                copyText: country.toUpperCase(),
                value: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    if (flag != null)
                      MediaQuery.withNoTextScaling(
                        child: EmojiText(flag, maxLines: 1, style: const TextStyle(fontSize: 16, height: 1)),
                      ),
                    Text(country.toUpperCase()),
                  ],
                ),
              ),
            if (!failed) ...[
              DetailRow(
                title: context.tr('Organization'),
                copyText: organization,
                value: valueOf(organization, width: 120),
              ),
              DetailRow(
                title: 'ASN',
                copyText: asn,
                value: valueOf(asn, width: 56),
              ),
            ],
            if (ipSource != null && ipSource.isNotEmpty)
              DetailRow.text(title: context.tr('IP query source'), value: ipSource),
            if (!failed)
              DetailRow(
                title: context.tr('Quality query source'),
                copyText: sources,
                stacked: true,
                value: valueOf(sources, width: 140),
              ),
            if (checkedAt != null)
              DetailRow.text(title: context.tr('Last checked'), value: localDate(checkedAt)),
          ],
        ),
        if (failed && (failures.isNotEmpty || data['qualityError'] != null))
          generateSection(
            title: context.tr('IP quality unavailable'),
            items: failures.isNotEmpty
                ? [
                    for (final failure in failures)
                      DetailRow.text(
                        title: failure.source.label,
                        value: context.tr(failure.status.label),
                      ),
                  ]
                : [
                    for (final failure in rows(data['qualityFailures']))
                      DetailRow.text(
                        title: failure['source'].toString(),
                        value: context.tr(
                          {
                            'noType': 'No type data',
                            'timeout': 'Timeout',
                            'rateLimited': 'Rate limited',
                            'failed': 'Unavailable',
                            'ipMismatch': 'IP mismatch',
                          }[failure['status']] ??
                              'Unavailable',
                        ),
                      ),
                  ],
          ),
        ListFooter(text: context.tr('Detection results are for reference only.'), last: true),
      ],
    );
  }
}
