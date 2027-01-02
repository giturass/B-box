part of 'scaffold.dart';

Widget _buildPopButton(
  BuildContext context, {
  required bool useCloseIcon,
  required VoidCallback? onPressed,
}) {
  final localizations = UiLocalizations.of(context);
  return AppBarActionButton(
    data: useCloseIcon
        ? IconButtonData(
            glyph: Glyphs.close,
            onPressed: onPressed,
            tooltip: localizations.close,
          )
        : IconButtonData(
            glyph: Glyphs.backFor(defaultTargetPlatform),
            onPressed: onPressed,
            tooltip: localizations.back,
          ),
  );
}

Widget? _buildLeadingButton(
  BuildContext context, {
  required VoidCallback? backAction,
  required VoidCallback? closeSheet,
  required _SheetPop? pop,
}) {
  if (pop != null) {
    if (pop.atFoot) {
      return null;
    }
    return _buildPopButton(
      context,
      useCloseIcon: pop.useCloseIcon,
      onPressed: pop.useCloseIcon
          ? closeSheet
          : backAction ?? () => Navigator.of(context).pop(),
    );
  }
  if (backAction != null) {
    return _buildPopButton(context, useCloseIcon: false, onPressed: backAction);
  }
  final route = ModalRoute.of(context);
  if (route?.impliesAppBarDismissal != true) {
    return null;
  }
  return _buildPopButton(
    context,
    useCloseIcon: route is PageRoute && route.fullscreenDialog,
    onPressed: () => Navigator.maybePop(context),
  );
}

Widget _buildFootActions(
  BuildContext context, {
  required IconButtonData confirmation,
  required bool loading,
  required VoidCallback? onCancel,
}) {
  final busy = loading || confirmation.isLoading;
  return Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
    child: AlertActions(
      actions: [
        TextButton(
          onPressed: onCancel,
          child: Text(UiLocalizations.of(context).cancel),
        ),
        TextButton(
          onPressed: busy ? null : confirmation.onPressed,
          child: busy
              ? ActivityIndicator(size: TonalButtonSize.bar.icon)
              : Text(confirmation.tooltip!),
        ),
      ],
    ),
  );
}

class _KeywordStrip extends StatelessWidget {
  const _KeywordStrip({required this.keywords});

  final List<ScaffoldKeyword> keywords;

  @override
  Widget build(BuildContext context) {
    final inset = context.listInsets.margin;
    return SizedBox(
      height: TonalButtonSize.section.button,
      child: WidthBuilder(
        builder: (_, width) => ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: inset),
          itemCount: keywords.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (_, index) {
            final keyword = keywords[index];
            return ConstrainedBox(
              key: ValueKey(keyword.key),
              constraints: BoxConstraints(
                maxWidth: math.max(0, width - 2 * inset),
              ),
              child: Chip(label: keyword.label, onDeleted: keyword.onDeleted),
            );
          },
        ),
      ),
    );
  }
}

const _maxGroupedActions = 2;

Widget _presentAction(Widget action, {required bool gap}) =>
    gap ? action : BarItemPresence(child: action);

bool _markBusy(
  List<IconButtonData> shown, {
  required bool loading,
  required bool lastIsButton,
}) {
  if (!loading) {
    return false;
  }
  if (!lastIsButton || shown.isEmpty) {
    return true;
  }
  shown.last = shown.last.copyWith(isLoading: true);
  return false;
}

extension on IconButtonData {
  Widget? get dotted => switch (this) {
    DotIconButtonData(:final dot?) => Stack(
      clipBehavior: Clip.none,
      children: [
        GlyphIcon(glyph),
        PositionedDirectional(
          top: -2,
          end: -3,
          child: DecoratedBox(
            decoration: ShapeDecoration(color: dot, shape: AppShape.circle),
            child: const SizedBox.square(dimension: 8),
          ),
        ),
      ],
    ),
    DotIconButtonData(:final tint?) => GlyphIcon(glyph, fill: 1, color: tint),
    _ => null,
  };
}

class _BusySlot extends StatelessWidget {
  const _BusySlot();

  @override
  Widget build(BuildContext context) => const AppBarActionButton(
    data: IconButtonData(glyph: Glyphs.more, onPressed: null, isLoading: true),
  );
}

/// [dot] colors a dot at the glyph's corner; [tint] colors the glyph, filled.
class DotIconButtonData extends IconButtonData {
  const DotIconButtonData({
    required super.glyph,
    required super.onPressed,
    super.tooltip,
    super.isLoading,
    this.dot,
    this.tint,
  });

  final Color? dot;
  final Color? tint;

  @override
  DotIconButtonData copyWith({bool? isLoading}) => DotIconButtonData(
    glyph: glyph,
    onPressed: onPressed,
    tooltip: tooltip,
    isLoading: isLoading ?? this.isLoading,
    dot: dot,
    tint: tint,
  );
}

Widget _barButton(IconButtonData data, {Widget? icon}) => ElasticPress(
  enabled:
      !data.isLoading && (data.onPressed != null || data.menuItems != null),
  child: AppBarActionButton(data: data, icon: icon ?? data.dotted),
);

/// [Scaffold.selectionActions] as the bar shows them, searching or not.
class _SelectionButtons {
  const _SelectionButtons(this.actions);

  final List<IconButtonData> actions;

  Iterable<IconButtonData> get _singles => actions.skip(_maxGroupedActions);

  int get slots => (actions.isEmpty ? 0 : 1) + _singles.length;

  int get buttons => actions.length;

  List<Widget> build() => [
    if (actions.isNotEmpty)
      TonalButtonGroup(
        children: [
          for (final data in actions.take(_maxGroupedActions))
            AppBarActionButton(data: data),
        ],
      ),
    for (final data in _singles) _barButton(data),
  ];
}

({List<IconButtonData> shown, List<PopupMenuItem> overflow}) _foldBarActions(
  BuildContext context, {
  required bool hasLead,
  IconButtonData? primary,
  List<IconButtonData> icons = const [],
  IconButtonData? confirmation,
  int widgetCount = 0,
  List<PopupMenuItem> menuItems = const [],
}) {
  final maxButtons = ViewScope.isMobileOf(context) ? 3 : 4;
  final foldable = [?primary, ...icons];
  final fixed =
      (hasLead ? 1 : 0) + widgetCount + (confirmation == null ? 0 : 1);
  if (fixed + foldable.length + (menuItems.isEmpty ? 0 : 1) <= maxButtons) {
    return (shown: [...foldable, ?confirmation], overflow: menuItems);
  }
  final slots = maxButtons - 1 - fixed;
  final kept = foldable.take(slots < 0 ? 0 : slots).toList();
  bool isKept(IconButtonData data) => kept.any((it) => identical(it, data));
  return (
    shown: [
      for (final data in foldable)
        if (isKept(data)) data,
      ?confirmation,
    ],
    overflow: [
      for (final data in foldable)
        if (!isKept(data))
          PopupMenuItem(
            glyph: data.glyph,
            label: data.tooltip ?? '',
            checked: data.isSelected,
            onPressed: data.isLoading ? null : data.onPressed,
            subItems: data.isLoading
                ? const []
                : data.menuItems?.call() ?? const [],
          ),
      ...menuItems,
    ],
  );
}

class _OverflowMenuButton extends StatelessWidget {
  const _OverflowMenuButton({required this.items});

  final List<PopupMenuItem> items;

  @override
  Widget build(BuildContext context) {
    return PopupAnchor(
      targetBuilder: (open) => IconButton(
        tooltip: UiLocalizations.of(context).more,
        onPressed: open,
        icon: const BarItemGlyph(child: GlyphIcon(Glyphs.more)),
      ),
      popupBuilder: (_) => PopupMenu(items: items),
    );
  }
}

/// What the surface asks of this scaffold's search and pop button: it and a
/// phone page pushed over the one with the tab bar search from a field docked
/// over their foot instead of a button that takes the bar over.
class _SheetForm {
  const _SheetForm({
    required this.isCompact,
    required this.dockedSearch,
    required this.pop,
  });

  factory _SheetForm.of(
    BuildContext context, {
    required AppBarSearchState? searchState,
    required bool searchInBar,
    required bool hasConfirmationAction,
  }) {
    final surface = ScaffoldSurface.of(context);
    // iOS 27 docks the search of a phone page with no tab bar under it at its
    // foot, a glass field in sight at rest.
    final docksSearch =
        surface.isCompact ||
        (!searchInBar &&
            !surface.isModal &&
            ViewScope.isMobileOf(context) &&
            ModalRoute.of(context)?.impliesAppBarDismissal == true);
    return _SheetForm(
      isCompact: surface.isCompact,
      dockedSearch: docksSearch ? searchState : null,
      pop: !surface.isModal
          ? null
          : _SheetPop.of(
              context,
              surface.provider!,
              hasConfirmationAction:
                  hasConfirmationAction && searchState == null,
            ),
    );
  }

  final bool isCompact;
  final AppBarSearchState? dockedSearch;
  final _SheetPop? pop;

  bool get hasDockedSearch => dockedSearch != null;
}

/// How a sheet's own pop button reads: [useCloseIcon] where it dismisses the
/// sheet. It leads the bar wherever it is, as SwiftUI places a close in
/// `.cancellationAction`, unless [atFoot] turns it into a form's cancel.
class _SheetPop {
  const _SheetPop({required this.useCloseIcon, required this.atFoot});

  factory _SheetPop.of(
    BuildContext context,
    SheetProvider provider, {
    required bool hasConfirmationAction,
  }) {
    final useCloseIcon =
        provider.nestedNavigatorPop == null ||
        ModalRoute.of(context)?.impliesAppBarDismissal == false;
    final atFoot =
        useCloseIcon &&
        hasConfirmationAction &&
        provider.type == SheetType.formSheet;
    return _SheetPop(useCloseIcon: useCloseIcon, atFoot: atFoot);
  }

  final bool useCloseIcon;
  final bool atFoot;
}

class _TitleMenuButton extends StatelessWidget {
  const _TitleMenuButton({
    required this.title,
    required this.compact,
    required this.onPressed,
  });

  final String title;
  final bool compact;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    // No ink: the padding it needs would move the title off its place in the
    // bar, and a press turns the title into its menu at once.
    return PressRegion(
      onTap: onPressed,
      shape: AppShape.sm,
      overlay: PressRegion.focusOverlay,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: compact ? 2 : 4,
        children: [
          Flexible(child: Text(title)),
          GlyphIcon(
            Glyphs.chevronDown,
            size: compact ? 16 : 20,
            color: context.colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

class BaseScaffold extends StatelessWidget {
  final String title;
  final Widget body;

  const BaseScaffold({super.key, required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    return Scaffold(body: body, title: title);
  }
}

IconButtonData sortModeAction(
  BuildContext context, {
  required bool sorting,
  required VoidCallback? onPressed,
}) {
  final localizations = UiLocalizations.of(context);
  return IconButtonData(
    glyph: Glyphs.sort,
    selectedGlyph: AppGlyphs.sortDone,
    onPressed: onPressed,
    tooltip: localizations.sort,
    isSelected: sorting,
  );
}
