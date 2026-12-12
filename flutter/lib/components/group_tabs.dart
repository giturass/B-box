import 'dart:math';

import 'package:collection/collection.dart';
import '../widgets.dart';
import 'package:flutter/foundation.dart' show ValueListenable;

const _stripInset = 16.0;
const _tabSpacing = 8.0;
const _tabPadding = 16.0;

/// The group chips over the proxies tab view. Only the chips in view are
/// built: each chip's width comes from its label, so the strip can scroll to
/// one it has not built.
class GroupTabs extends StatefulWidget {
  const GroupTabs({super.key, required this.controller, required this.groups, this.onSelected});

  final TabController controller;
  final List<Json> groups;
  final ValueChanged<int>? onSelected;

  @override
  State<GroupTabs> createState() => _GroupTabsState();
}

class _GroupTabsState extends State<GroupTabs> {
  static const _fadeExtent = 24.0;

  // A sheet's controller would hand the strip's drags to the sheet.
  final _scrollController = ScrollController();
  final _hasMore = ValueNotifier(false);
  final _fade = ValueNotifier(0.0);
  late final _selected = ValueNotifier(widget.controller.index);
  _TabExtents? _extents;

  @override
  void initState() {
    super.initState();
    _follow(widget.controller);
  }

  @override
  void didUpdateWidget(GroupTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.animation?.removeListener(_handleAnimation);
      _follow(widget.controller);
    }
  }

  @override
  void dispose() {
    widget.controller.animation?.removeListener(_handleAnimation);
    _scrollController.dispose();
    _hasMore.dispose();
    _fade.dispose();
    _selected.dispose();
    super.dispose();
  }

  void _follow(TabController controller) {
    _selected.value = controller.index;
    controller.animation!.addListener(_handleAnimation);
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(jump: true));
  }

  // A tap animates across every tab between; only a swipe's passes count.
  void _handleAnimation() {
    final controller = widget.controller;
    final index = controller.indexIsChanging
        ? controller.index
        : controller.animation!.value.round();
    if (index == _selected.value) {
      return;
    }
    _selected.value = index;
    widget.onSelected?.call(index);
    _reveal();
  }

  void _reveal({bool jump = false}) {
    final extents = _extents;
    if (!mounted || extents == null || !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    final index = _selected.value;
    if (!position.hasContentDimensions ||
        index < 0 ||
        index >= extents.widths.length) {
      return;
    }
    final center =
        _stripInset + extents.starts[index] + extents.widths[index] / 2;
    final target = (center - position.viewportDimension / 2).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (jump) {
      position.jumpTo(target);
    } else {
      position.animateTo(
        target,
        duration: commonDuration,
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _select(int index) {
    widget.controller.animateTo(index);
  }

  bool _handleMetrics(ScrollMetrics metrics) {
    _fade.value = (metrics.extentAfter / _fadeExtent).clamp(0.0, 1.0);
    final hasMore = metrics.maxScrollExtent > 0;
    if (hasMore != _hasMore.value) {
      _hasMore.value = hasMore;
      // The more button narrows the tabs it overflows.
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(jump: true));
    }
    return false;
  }

  Widget _buildMoreButton() {
    return TonalButtonTheme(
      size: TonalButtonSize.section,
      child: ElasticPress(
        child: PopupAnchor(
          targetBuilder: (open) => IconButton(
            tooltip: context.tr('Proxy groups'),
            onPressed: open,
            icon: const GlyphIcon(AppGlyphs.chevronDown),
          ),
          popupBuilder: (_) => PopupMenu(
            maxVisibleItems: 7,
            items: [
              for (final (index, group) in widget.groups.indexed)
                PopupMenuItem(
                  label: group['tag'].toString(),
                  checked: index == widget.controller.index,
                  onPressed: () => _select(index),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTabs(_TabExtents extents, bool hasMore) {
    final groups = widget.groups;
    final last = groups.length - 1;
    return ListView.custom(
      controller: _scrollController,
      scrollDirection: Axis.horizontal,
      padding: EdgeInsetsDirectional.only(
        start: _stripInset,
        end: hasMore ? 0 : _stripInset,
      ),
      itemExtentBuilder: (index, _) => index < extents.widths.length
          ? extents.widths[index] + (index < last ? _tabSpacing : 0)
          : null,
      childrenDelegate: _TabsDelegate(
        (_, index) => Padding(
          padding: EdgeInsetsDirectional.only(
            end: index < last ? _tabSpacing : 0,
          ),
          child: _GroupTab(
            name: groups[index]['tag'].toString(),
            index: index,
            selected: _selected,
            onPressed: () => _select(index),
          ),
        ),
        childCount: groups.length,
        extent: extents.total,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final extents = _extents = _TabExtents.of(context, widget.groups, _extents);
    return SizedBox(
      height: TonalButtonSize.section.button,
      child: ValueListenableBuilder(
        valueListenable: _hasMore,
        builder: (_, hasMore, moreButton) {
          return Row(
            children: [
              Expanded(
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: (notification) =>
                      _handleMetrics(notification.metrics),
                  child: NotificationListener<ScrollUpdateNotification>(
                    onNotification: (notification) =>
                        _handleMetrics(notification.metrics),
                    child: CustomPaint(
                      foregroundPainter: _EdgeFadePainter(
                        // Overlays tabs, so it must match the backdrop behind.
                        color: Theme.of(context).scaffoldBackgroundColor,
                        fade: _fade,
                        extent: _fadeExtent,
                        textDirection: Directionality.of(context),
                      ),
                      child: _buildTabs(extents, hasMore),
                    ),
                  ),
                ),
              ),
              if (hasMore)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 8, end: 16),
                  child: moreButton,
                ),
            ],
          );
        },
        child: _buildMoreButton(),
      ),
    );
  }
}

/// The width each chip lays its label out at, worked out the way a
/// [Card]'s button sizes itself.
class _TabExtents {
  _TabExtents._(this._key, this.widths) : starts = _startsOf(widths);

  final Object _key;
  final List<double> widths;
  final List<double> starts;

  double get total => widths.isEmpty ? 0 : starts.last + widths.last;

  static List<double> _startsOf(List<double> widths) {
    final starts = <double>[];
    var start = 0.0;
    for (final width in widths) {
      starts.add(start);
      start += width + _tabSpacing;
    }
    return starts;
  }

  static _TabExtents of(
    BuildContext context,
    List<Json> groups,
    _TabExtents? previous,
  ) {
    final style = AppTextStyle.subheadline.of(context, emphasized: true);
    final minWidth = Card.minimumOf(context).minWidth;
    final padding = Card.paddingOf(
      context,
      const EdgeInsets.symmetric(horizontal: _tabPadding),
    ).horizontal;
    final names = [for (final group in groups) group['tag'].toString()];
    final key = (
      _NamesKey(names),
      style,
      MediaQuery.boldTextOf(context),
      MediaQuery.textScalerOf(context),
      Directionality.of(context),
      Localizations.maybeLocaleOf(context),
      minWidth,
      padding,
    );
    if (previous != null && previous._key == key) {
      return previous;
    }
    return _TabExtents._(key, [
      for (final name in names)
        max(
          minWidth,
          min(
                EmojiText.widthOf(context, name, style),
                PopupMenu.labelMaxWidth,
              ).ceilToDouble() +
              padding,
        ),
    ]);
  }
}

/// Reports the strip's whole extent, which a list of varied extents would
/// otherwise extrapolate from the chips it has built.
class _TabsDelegate extends SliverChildBuilderDelegate {
  _TabsDelegate(
    super.builder, {
    required super.childCount,
    required this.extent,
  }) : super(addAutomaticKeepAlives: false);

  final double extent;

  @override
  double? estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) => extent;
}

class _NamesKey {
  const _NamesKey(this.names);

  final List<String> names;

  @override
  bool operator ==(Object other) =>
      other is _NamesKey && const ListEquality<String>().equals(names, other.names);

  @override
  int get hashCode => const ListEquality<String>().hash(names);
}

/// Rebuilds only when it gains or loses the selection, so a swipe across
/// hundreds of groups rebuilds two tabs per step instead of the strip.
class _GroupTab extends StatefulWidget {
  const _GroupTab({
    required this.name,
    required this.index,
    required this.selected,
    required this.onPressed,
  });

  final String name;
  final int index;
  final ValueListenable<int> selected;
  final VoidCallback onPressed;

  @override
  State<_GroupTab> createState() => _GroupTabState();
}

class _GroupTabState extends State<_GroupTab> {
  late bool _isSelected;

  @override
  void initState() {
    super.initState();
    _isSelected = widget.selected.value == widget.index;
    widget.selected.addListener(_handleSelected);
  }

  @override
  void didUpdateWidget(_GroupTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      oldWidget.selected.removeListener(_handleSelected);
      widget.selected.addListener(_handleSelected);
    }
    _isSelected = widget.selected.value == widget.index;
  }

  @override
  void dispose() {
    widget.selected.removeListener(_handleSelected);
    super.dispose();
  }

  void _handleSelected() {
    final isSelected = widget.selected.value == widget.index;
    if (isSelected != _isSelected) {
      setState(() => _isSelected = isSelected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = _isSelected;
    final colorScheme = context.colorScheme;
    return Card(
      isSelected: selected,
      fillsSelection: true,
      shape: AppShape.full,
      padding: const EdgeInsets.symmetric(horizontal: _tabPadding),
      onPressed: widget.onPressed,
      child: AnimatedDefaultTextStyle(
        duration: midDuration,
        style: AppTextStyle.subheadline
            .of(context, emphasized: true)
            .copyWith(
              color: selected
                  ? colorScheme.onPrimary
                  : colorScheme.onSurfaceVariant,
            ),
        child: EmojiText(
          widget.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}

class _EdgeFadePainter extends CustomPainter {
  const _EdgeFadePainter({
    required this.color,
    required this.fade,
    required this.extent,
    required this.textDirection,
  }) : super(repaint: fade);

  final Color color;
  final ValueListenable<double> fade;
  final double extent;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final opacity = fade.value;
    if (opacity <= 0 || size.width <= 0 || size.height <= 0) {
      return;
    }
    final width = min(extent, size.width);
    final isLtr = textDirection == TextDirection.ltr;
    final rect = isLtr
        ? Rect.fromLTWH(size.width - width, 0, width, size.height)
        : Rect.fromLTWH(0, 0, width, size.height);
    final shader = LinearGradient(
      begin: isLtr ? Alignment.centerLeft : Alignment.centerRight,
      end: isLtr ? Alignment.centerRight : Alignment.centerLeft,
      colors: [
        color.withValues(alpha: 0),
        color.withValues(alpha: opacity),
      ],
    ).createShader(rect);
    canvas.drawRect(rect, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_EdgeFadePainter oldDelegate) =>
      oldDelegate.color != color ||
      !identical(oldDelegate.fade, fade) ||
      oldDelegate.extent != extent ||
      oldDelegate.textDirection != textDirection;
}
