import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:b_box_ui/ui/icons/app_glyphs.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

part 'scaffold_actions.dart';
part 'scaffold_search_motion.dart';
part 'scaffold_search.dart';

class AppBarSearchState {
  const AppBarSearchState({required this.onSearch});

  final ValueChanged<String> onSearch;
}

class ScaffoldKeyword {
  const ScaffoldKeyword({
    required this.key,
    required this.label,
    required this.onDeleted,
  });

  final Object key;
  final String label;
  final VoidCallback onDeleted;
}

class Scaffold extends StatefulWidget {
  final Widget body;
  final Color? backgroundColor;
  final String? title;
  final Widget? titleWidget;
  final List<PopupMenuItem> titleMenuItems;
  final bool isLoading;
  final List<Widget>? actions;

  /// Reports of the page's state that stand before its buttons and never fold,
  /// each with a press of its own.
  final List<Widget> statusActions;

  final IconButtonData? primaryAction;

  /// Folded into the overflow menu once the bar would hold more than three
  /// buttons, as [primaryAction] and [menuItems] are; [actions] never fold.
  final List<IconButtonData> iconActions;
  final List<PopupMenuItem> menuItems;

  /// Answers a form: last in the bar, and in a form sheet the filled default
  /// at its foot beside cancel, where SwiftUI sets one on macOS.
  final IconButtonData? confirmationAction;
  final AppBarSearchState? searchState;
  final List<IconButtonData> searchActions;

  /// Keeps search a button in the bar on a phone page that would dock it at
  /// its foot, for one whose foot carries a bar of its own.
  final bool searchInBar;

  /// Shown searching or not and never folded; the first two share a button
  /// group and any after them stand alone.
  final List<IconButtonData> selectionActions;

  /// Removable chips under the bar, kept by the page that filters by them.
  final ValueListenable<List<ScaffoldKeyword>>? keywords;

  /// A bar of the page's own under the app bar, in place of [keywords].
  final Widget? header;
  final bool? resizeToAvoidBottomInset;

  /// Off, the button that closes a sheet stays and does nothing.
  final bool canClose;
  final VoidCallback? backAction;

  /// Puts the toggle of the sort mode in the bar.
  final bool canSort;

  const Scaffold({
    super.key,
    required this.body,
    this.backgroundColor,
    this.title,
    this.titleWidget,
    this.titleMenuItems = const [],
    this.actions,
    this.statusActions = const [],
    this.isLoading = false,
    this.searchState,
    this.searchActions = const [],
    this.searchInBar = false,
    this.selectionActions = const [],
    this.primaryAction,
    this.iconActions = const [],
    this.menuItems = const [],
    this.confirmationAction,
    this.keywords,
    this.header,
    this.resizeToAvoidBottomInset,
    this.canClose = true,
    this.backAction,
    this.canSort = false,
  });

  @override
  State<Scaffold> createState() => ScaffoldState();
}

class ScaffoldState extends State<Scaffold>
    with SingleTickerProviderStateMixin {
  final _searching = ValueNotifier(false);
  final ValueNotifier<bool> _loadingNotifier = ValueNotifier(false);
  final _textController = TextEditingController();
  final _searchFocusNode = FocusNode();
  late final _searchMotion = _SearchMotion(this);
  late final Animation<double> _titleUnderSearch = _searchMotion.drive(
    (frame) => frame.titleOpacity,
  );
  late final Animation<double> _actionsUnderSearch = _searchMotion.drive(
    (frame) => frame.actionsOpacity,
  );
  late final Animation<double> _searchOverBar = _searchMotion.drive(
    (frame) => frame.fieldOpacity,
  );
  late final Animation<double> _leadingUnderSearch = _searchMotion.drive(
    (frame) => frame.leadingOpacity,
  );
  late final Animation<double> _leadUnderSearch = _searchMotion.drive(
    (frame) => frame.leadOpacity,
  );
  final _searchOrigin = ValueNotifier<_SearchOrigin?>(null);
  final _searchCovered = ValueNotifier(false);
  final _searchButtonKey = GlobalKey();
  final _searchLeadKey = GlobalKey();
  final _searchLeadingKey = GlobalKey();
  final _searchFieldKey = GlobalKey();
  final _barKey = GlobalKey();
  var _searchFillsBar = true;
  var _searchDocked = false;
  var _sorting = false;
  SheetCover? _cover;

  @override
  void initState() {
    super.initState();
    _searchFocusNode.addListener(_handleSearchFocusChange);
    _searchMotion.addStatusListener((status) {
      if (!status.isAnimating) {
        _searchCovered.value = _searching.value;
      }
    });
    HardwareKeyboard.instance.addHandler(_handleSearchShortcut);
  }

  void _handleToSearch() {
    _searchOrigin.value = _measureSearchOrigin();
    _searching.value = true;
    _moveSearch(open: true);
    // The field's autofocus yields to any focus already in the page's scope.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searching.value) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  Rect? _measureInBar(GlobalKey key) {
    final bar = _barKey.currentContext?.findRenderObject();
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || bar is! RenderBox || !box.hasSize) {
      return null;
    }
    return box.localToGlobal(Offset.zero, ancestor: bar) & box.size;
  }

  _SearchOrigin? _measureSearchOrigin() {
    final group = _measureInBar(_searchButtonKey);
    return group == null
        ? null
        : _SearchOrigin.of(
            group,
            lead: _measureInBar(_searchLeadKey),
            leading: _measureInBar(_searchLeadingKey),
          );
  }

  void _moveSearch({required bool open}) {
    _searchCovered.value = false;
    if (context.disableAnimations) {
      _searchMotion.jumpTo(open: open);
      _searchCovered.value = _searching.value;
      return;
    }
    final origin = _searchOrigin.value;
    _searchMotion.moveTo(
      open: open,
      returns: origin == null || !origin.lone
          ? _SearchReturn.group
          : !_searchFillsBar
          ? _SearchReturn.morph
          : origin.leading == null
          ? _SearchReturn.droplet
          : _SearchReturn.pinch,
    );
  }

  // A bar's field at its end folds back once left empty, as a toolbar search
  // field does on macOS; one across the bar waits for its cancel button.
  void _handleSearchFocusChange() {
    if (_searchFocusNode.hasFocus ||
        _searchFillsBar ||
        _textController.text.isNotEmpty) {
      return;
    }
    handleExitSearching();
  }

  void _toggleSorting() {
    setState(() {
      _sorting = !_sorting;
    });
  }

  bool _handleSearchShortcut(KeyEvent event) {
    if (event is! KeyDownEvent ||
        widget.searchState == null ||
        _sorting ||
        !controlSingleActivator(
          LogicalKeyboardKey.keyF,
        ).accepts(event, HardwareKeyboard.instance) ||
        !_isFrontmost) {
      return false;
    }
    if (_searching.value || _searchDocked) {
      _searchFocusNode.requestFocus();
      _textController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _textController.text.length,
      );
    } else {
      _handleToSearch();
    }
    return true;
  }

  // Kept-alive pages and pages under another route stay mounted too.
  bool get _isFrontmost {
    if (!mounted ||
        context.getInheritedWidgetOfExactType<PageActivityScope>()?.isActive ==
            false) {
      return false;
    }
    BuildContext? current = context;
    while (current != null && current.mounted) {
      final route = ModalRoute.of(current);
      if (route == null) {
        return true;
      }
      if (!route.isCurrent) {
        return false;
      }
      current = route.navigator?.context;
    }
    return true;
  }

  bool get _inSheet => ScaffoldSurface.of(context).isModal;

  void _syncLoading([AnimationStatus? _]) {
    _loadingNotifier.value =
        widget.isLoading && !_inSheet && (_cover?.isDismissed ?? true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cover = sheetCoverOf(context);
    if (!identical(cover, _cover)) {
      _cover?.removeStatusListener(_syncLoading);
      _cover = cover..addStatusListener(_syncLoading);
    }
    _syncLoading();
  }

  @override
  void didUpdateWidget(Scaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchState != null && widget.searchState == null) {
      _searching.value = false;
      _searchMotion.jumpTo(open: false);
      _searchCovered.value = false;
    }
    _syncLoading();
    if (oldWidget.canSort && !widget.canSort) {
      _sorting = false;
    }
  }

  void _handleClearInput() {
    _textController.text = '';
    widget.searchState?.onSearch('');
  }

  void handleExitSearching() {
    if (!_searching.value) {
      return;
    }
    final field = _measureInBar(_searchFieldKey);
    _searchOrigin.value = _searchOrigin.value?.withField(field);
    _handleClearInput();
    _searchFocusNode.unfocus();
    _searching.value = false;
    _moveSearch(open: false);
    // The covered bar, search button included, returns with the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchOrigin.value =
            _measureSearchOrigin()?.withField(field) ?? _searchOrigin.value;
      }
    });
  }

  void _handleCancelDockedSearch() {
    _handleClearInput();
    _searchFocusNode.unfocus();
  }

  void _handleExitAppBarLayer() {
    handleExitSearching();
    if (_sorting) {
      _toggleSorting();
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleSearchShortcut);
    _searching.dispose();
    _textController.dispose();
    _searchFocusNode.dispose();
    _searchMotion.dispose();
    _searchOrigin.dispose();
    _searchCovered.dispose();
    _cover?.removeStatusListener(_syncLoading);
    _loadingNotifier.dispose();
    super.dispose();
  }

  VoidCallback? get _closeSheet => !widget.canClose
      ? null
      : SheetProvider.of(context)?.onClose ?? () => context.safeNestedPop();

  Widget? _buildLeading(_SheetPop? pop) {
    final button = _buildLeadingButton(
      context,
      backAction: widget.backAction,
      closeSheet: _closeSheet,
      pop: pop,
    );
    if (button == null) {
      return null;
    }
    final hidden = _sorting;
    return Center(
      child: ExcludeFocus(
        excluding: hidden,
        child: ExcludeSemantics(
          excluding: hidden,
          child: IgnorePointer(
            ignoring: hidden,
            child: AnimatedOpacity(
              opacity: hidden ? 0 : 1,
              duration: context.motionDuration(kThemeAnimationDuration),
              child: BarItemPresence(child: ElasticPress(child: button)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTitle({required bool compact}) {
    return BarItemPresence.title(
      child:
          widget.titleWidget ??
          (widget.titleMenuItems.isEmpty
              ? Text(widget.title!)
              : PopupAnchor(
                  placement: PopupPlacement.overAnchorStart,
                  bare: true,
                  targetBuilder: (open) => _TitleMenuButton(
                    title: widget.title!,
                    compact: compact,
                    onPressed: open,
                  ),
                  popupBuilder: (_) => PopupMenu(items: widget.titleMenuItems),
                )),
    );
  }

  List<Widget> _buildActions(
    bool hasSearch,
    IconButtonData? primaryAction,
    _SheetForm form,
  ) {
    if (_sorting) {
      return genActions([
        if (widget.canSort)
          ElasticPress(
            child: AppBarActionButton(
              data: sortModeAction(
                context,
                sorting: true,
                onPressed: _toggleSorting,
              ),
            ),
          ),
      ]);
    }
    final lead = hasSearch && !form.hasDockedSearch
        ? IconButtonData(
            glyph: Glyphs.search,
            tooltip: UiLocalizations.of(context).search,
            onPressed: _handleToSearch,
          )
        : null;
    final widgets = widget.actions ?? const <Widget>[];
    final selection = _SelectionButtons(widget.selectionActions);
    final atFoot = form.pop?.atFoot == true;
    final fold = _foldBarActions(
      context,
      hasLead: lead != null,
      primary: primaryAction,
      icons: [
        if (widget.canSort)
          sortModeAction(context, sorting: false, onPressed: _toggleSorting),
        ...widget.iconActions,
      ],
      confirmation: atFoot ? null : widget.confirmationAction,
      widgetCount:
          widget.statusActions.length + widgets.length + selection.slots,
      menuItems: widget.menuItems,
    );
    final shown = [?lead, ...fold.shown];
    final busySlot = _markBusy(
      shown,
      loading: widget.isLoading && _inSheet && !atFoot,
      lastIsButton:
          widgets.isEmpty && selection.slots + fold.overflow.length == 0,
    );
    final separateSearch =
        lead != null &&
        (shown.length == 1 ||
            (shown.length > _maxGroupedActions && fold.overflow.isNotEmpty));
    final buttons = separateSearch ? shown.skip(1) : shown;
    final grouped = buttons.length > 1
        ? buttons.take(_maxGroupedActions)
        : null;
    final actions = [
      if (separateSearch)
        _barButton(
          lead,
          icon: _SearchGlyph(
            motion: _searchMotion,
            child: GlyphIcon(lead.glyph),
          ),
        ),
      if (grouped != null)
        TonalButtonGroup(
          children: [
            for (final data in grouped)
              identical(data, lead)
                  ? _SearchLead(
                      key: _searchLeadKey,
                      motion: _searchMotion,
                      child: AppBarActionButton(data: data),
                    )
                  : AppBarActionButton(data: data, icon: data.dotted),
          ],
        ),
      for (final data in buttons.skip(grouped?.length ?? 0)) _barButton(data),
      ...selection.build(),
      for (final action in widgets) ElasticPress(child: action),
      if (fold.overflow.isNotEmpty)
        ElasticPress(child: _OverflowMenuButton(items: fold.overflow)),
      if (busySlot) const _BusySlot(),
    ];
    if (lead != null) {
      final groupedSearch = grouped != null && !separateSearch;
      actions.first = KeyedSubtree(
        key: _searchButtonKey,
        child: _SearchSwell(
          motion: _searchMotion,
          width:
              (groupedSearch ? grouped.length : 1) * TonalButtonSize.bar.button,
          slotWidth: groupedSearch ? TonalButtonSize.bar.button : 0,
          droplet: groupedSearch ? null : _searchOrigin,
          liftOf: (frame) => frame.glassLift + frame.groupSwell,
          child: actions.first,
        ),
      );
    }
    return genActions([...widget.statusActions, ...actions]);
  }

  Widget _buildBarSearch({required bool fills}) {
    final selection = _SelectionButtons(widget.selectionActions);
    final fold = _foldBarActions(
      context,
      hasLead: fills,
      icons: widget.searchActions,
      widgetCount: selection.slots,
    );
    final colorScheme = context.colorScheme;
    final actions = [
      ...selection.build(),
      for (final data in fold.shown) _barButton(data),
      if (fold.overflow.isNotEmpty)
        ElasticPress(child: _OverflowMenuButton(items: fold.overflow)),
    ];
    final buttonCount =
        selection.buttons + fold.shown.length + (fold.overflow.isEmpty ? 0 : 1);
    return _BarSearch(
      motion: _searchMotion,
      opacity: _searchOverBar,
      origin: _searchOrigin,
      fieldKey: _searchFieldKey,
      searching: _searching.value,
      actions: actions,
      actionsWidth:
          buttonCount * TonalButtonSize.bar.button +
          math.max(0, actions.length - 1) * barButtonGap,
      cancel: fills
          ? _barButton(
              IconButtonData(
                glyph: Glyphs.close,
                tooltip: UiLocalizations.of(context).cancel,
                // Not a navigator pop: before BackLayerScope's entry lands,
                // that would pop the page itself.
                onPressed: _handleExitAppBarLayer,
              ),
            )
          : null,
      glass: LiquidGlassScope.of(context)
          ? LiquidGlassStyle.regular(colorScheme)
          : null,
      color: context.raisedSurfaceLevel.colorOf(colorScheme),
      // The field's own buttons stay off the bar's button fills and glass.
      field: ButtonTheme(
        data: ButtonTheme.of(context),
        child: SearchField(
          autofocus: true,
          controller: _textController,
          focusNode: _searchFocusNode,
          onChanged: (value) => widget.searchState?.onSearch(value),
        ),
      ),
    );
  }

  Widget _buildAppBarWrap(Widget appBar, {required bool barSearch}) {
    return TonalButtonTheme(
      glass: LiquidGlassScope.of(context),
      child: Stack(
        key: _barKey,
        fit: StackFit.passthrough,
        children: [
          appBar,
          if (barSearch)
            Positioned.fill(child: _buildBarSearch(fills: _searchFillsBar)),
          if (_searching.value || _sorting)
            BackLayerScope(
              onBack: _handleExitAppBarLayer,
              child: const SizedBox.shrink(),
            ),
        ],
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(_SheetForm form) {
    final isCompact = form.isCompact;
    final isMobileView = ViewScope.isMobileOf(context);
    final pushed =
        form.pop == null &&
        isMobileView &&
        ModalRoute.of(context)?.impliesAppBarDismissal == true;
    final compactTitle = isCompact || pushed;
    final titleEndInset = appBarActionInset(context, isCompactBar(context));
    // Under a sheet the bar drops its actions, so none reads as the sheet's.
    final uncovered = ReverseAnimation(sheetCoverOf(context));
    return ScaffoldBar(
      isCompact: isCompact,
      backgroundColor: widget.backgroundColor,
      loading: _loadingNotifier,
      listenable: Listenable.merge([_searching, _searchCovered]),
      builder: (_) {
        final searchState = widget.searchState;
        final leading = _buildLeading(form.pop);
        final barSearch = searchState != null && !form.hasDockedSearch;
        final covered = barSearch && _searchCovered.value;
        final hidesBar = covered && _searchFillsBar;
        Widget underSearch(Widget child, Animation<double> opacity) => barSearch
            ? _UnderBarSearch(
                opacity: opacity,
                searching: _searching.value,
                child: child,
              )
            : child;
        Widget? underField(Widget? child, Animation<double> opacity) =>
            child == null || !_searchFillsBar
            ? child
            : underSearch(child, opacity);
        final searchLeading = barSearch && _searchFillsBar && leading != null
            ? KeyedSubtree(
                key: _searchLeadingKey,
                child: _SearchSwell(
                  motion: _searchMotion,
                  width: TonalButtonSize.bar.button,
                  liftOf: (frame) => frame.glassLift,
                  child: leading,
                ),
              )
            : leading;
        final appBar = AppBar(
          clipBehavior: Clip.none,
          toolbarHeight: isCompact ? sheetToolbarHeight : null,
          centerTitle: isCompact,
          titleTextStyle: compactTitle
              ? AppTextStyle.headline.of(context)
              : AppTextStyle.pageTitle.of(context),
          leading: hidesBar
              ? null
              : underField(searchLeading, _leadingUnderSearch),
          // The leading slot already trails its button by a margin.
          titleSpacing: leading == null ? null : 0,
          title: hidesBar
              ? null
              : underField(
                  leading == null || isCompact
                      ? _buildTitle(compact: compactTitle)
                      : Padding(
                          padding: EdgeInsetsDirectional.only(
                            end: titleEndInset,
                          ),
                          child: _buildTitle(compact: compactTitle),
                        ),
                  _titleUnderSearch,
                ),
          actions: [
            if (!covered)
              for (final action in _buildActions(
                searchState != null,
                widget.primaryAction,
                form,
              ))
                _presentAction(
                  FadeTransition(
                    opacity: uncovered,
                    child: underSearch(
                      action,
                      action.key == _searchButtonKey
                          ? _leadUnderSearch
                          : _actionsUnderSearch,
                    ),
                  ),
                  gap: action is SizedBox || action is ActionEdgeGap,
                ),
          ],
        );
        return _buildAppBarWrap(appBar, barSearch: barSearch);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    assert(widget.title != null || widget.titleWidget != null);
    final form = _SheetForm.of(
      context,
      searchState: widget.searchState,
      searchInBar: widget.searchInBar,
      hasConfirmationAction: widget.confirmationAction != null,
    );
    _searchFillsBar = isCompactBar(context);
    _searchDocked = form.hasDockedSearch;
    final keywords = widget.keywords;
    final header = widget.header;
    final docked = form.dockedSearch;
    return PrismScaffold(
      bar: _buildAppBar(form),
      body: SortModeScope(sorting: _sorting, child: widget.body),
      headerListenable: keywords,
      headerBuilder: header != null
          ? (_) => header
          : keywords == null
          ? null
          : (_) => keywords.value.isEmpty
                ? null
                : Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 16),
                    child: _KeywordStrip(keywords: keywords.value),
                  ),
      foot: docked == null
          ? null
          : _buildDockedSearch(
              context,
              searchState: docked,
              controller: _textController,
              focusNode: _searchFocusNode,
              onCancel: _handleCancelDockedSearch,
            ),
      footHidden: _sorting,
      footInset: BottomInsetScope.dockedSearchInset,
      footActions: form.pop?.atFoot == true
          ? _buildFootActions(
              context,
              confirmation: widget.confirmationAction!,
              loading: widget.isLoading,
              onCancel: _closeSheet,
            )
          : null,
      backgroundColor: widget.backgroundColor,
      resizeToAvoidBottomInset: widget.resizeToAvoidBottomInset,
    );
  }
}
