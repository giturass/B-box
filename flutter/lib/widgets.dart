import 'package:flutter/widgets.dart';
import 'box.dart';
import 'l10n.dart';
import 'ui/ui.dart';
import 'ui/icons/icons.dart';

export 'package:flutter/widgets.dart';
export 'package:flutter_localizations/flutter_localizations.dart' show GlobalWidgetsLocalizations;
export 'box.dart';
export 'l10n.dart';
export 'ui/ui.dart';
export 'ui/icons/icons.dart';

class BoxMenu extends StatelessWidget {
  const BoxMenu({super.key, required this.items});
  final List<PopupMenuItem> items;
  @override Widget build(BuildContext context) => PopupAnchor(
    targetBuilder: (open) => IconButton(tooltip: context.tr('More'), onPressed: open, icon: const GlyphIcon(AppGlyphs.more)),
    popupBuilder: (_) => PopupMenu(items: items),
  );
}

class BoxPage extends StatelessWidget {
  const BoxPage({super.key, required this.title, required this.children, this.actions = const [], this.menuItems = const [], this.primaryAction, this.confirmationAction, this.loading = false, this.error});
  final String title;
  final List<Widget> children;
  final List<IconButtonData> actions;
  final List<PopupMenuItem> menuItems;
  final IconButtonData? primaryAction, confirmationAction;
  final bool loading;
  final String? error;
  @override
  Widget build(BuildContext context) => Scaffold(
    title: context.tr(title),
    iconActions: actions,
    menuItems: menuItems,
    primaryAction: primaryAction,
    confirmationAction: confirmationAction,
    isLoading: loading,
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null) Padding(
          padding: EdgeInsets.fromLTRB(28, context.contentTopPadding + 4, 28, 12),
          child: Text(error!, style: TextStyle(color: context.colorScheme.error)),
        ) else const SizedBox.shrink(),
        Expanded(child: ListView(
          padding: EdgeInsets.fromLTRB(16, error == null ? context.contentTopPadding : 0, 16, 24 + context.bottomInset),
          children: children,
        )),
      ],
    ),
  );
}

Future<T?> openPage<T>(BuildContext context, Widget page) => showExtend<T>(context, builder: (_) => page);
Future<T?> openForm<T>(BuildContext context, Widget page) => showFormSheet<T>(context: context, builder: (_) => page);

Future<T?> showBoxDialog<T>({required BuildContext context, required WidgetBuilder builder}) =>
    showFloatingDialog<T>(context: context, child: Builder(builder: builder));

class BoxField extends StatelessWidget {
  const BoxField({super.key, required this.label, required this.child, this.borderRadius = AppRadius.full});
  final String label;
  final Widget child;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 6,
    children: [Text(label, style: context.listSubtitleStyle), FilledInputTheme(borderRadius: borderRadius, child: child)],
  );
}

/// Applies the same edit guard to system back, sheet close and sheet dismissal.
class BoxEditGuard extends StatefulWidget {
  const BoxEditGuard({super.key, required this.dirty, required this.child, this.busy = false});
  final bool dirty, busy;
  final Widget child;
  @override State<BoxEditGuard> createState() => _BoxEditGuardState();
}

class _BoxEditGuardState extends State<BoxEditGuard> {
  ValueNotifier<SheetDismissHandler?>? _dismissHandler;
  SheetDismissHandler? _previousHandler;
  bool _confirming = false;

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    final handler = SheetDismissScope.of(context);
    if (identical(handler, _dismissHandler)) return;
    _release();
    _dismissHandler = handler;
    _previousHandler = handler?.value;
    if (handler != null) handler.value = _dismiss;
  }

  void _release() {
    if (_dismissHandler?.value == _dismiss) _dismissHandler!.value = _previousHandler;
    _dismissHandler = null;
    _previousHandler = null;
  }
  @override void dispose() { _release(); super.dispose(); }

  Future<bool> _canLeave(BuildContext context) async {
    if (widget.busy || _confirming) return false;
    if (!widget.dirty) return true;
    _confirming = true;
    try {
      final discard = await confirm(context, 'Discard changes?', action: 'Discard');
      return mounted && discard && !widget.busy;
    } finally { _confirming = false; }
  }

  Future<void> _dismiss() async {
    if (await _canLeave(context) && mounted) context.safeNestedPop();
  }

  @override Widget build(BuildContext context) {
    final guarded = PopGuard(onPop: widget.dirty || widget.busy ? _canLeave : null, child: widget.child);
    return SheetProvider.of(context)?.copyWith(onClose: _dismiss, child: guarded) ?? guarded;
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState(this.title, {super.key, this.message, this.action, this.glyph = AppGlyphs.info});
  final String title;
  final String? message;
  final Widget? action;
  final Glyph glyph;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 64, horizontal: 24),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      GlyphIcon(glyph, size: 56, color: context.colorScheme.onSurfaceVariant),
      const SizedBox(height: 20),
      Text(context.tr(title), style: AppTextStyle.title3.of(context), textAlign: TextAlign.center),
      if (message != null) Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(context.tr(message!), textAlign: TextAlign.center, style: context.listSubtitleStyle),
      ),
      if (action != null) Padding(padding: const EdgeInsets.only(top: 16), child: action),
    ]),
  );
}

class ErrorState extends StatelessWidget {
  const ErrorState(this.error, {super.key, this.retry});
  final Object error;
  final VoidCallback? retry;
  @override
  Widget build(BuildContext context) => EmptyState(
    'Error',
    // A failure raised in Dart carries an untranslated key; EmptyState translates either text.
    message: switch (error) { FormatException(:final message) => message, _ => BoxController.describe(error) },
    action: retry == null ? null : FilledButton(onPressed: retry, child: Text(context.tr('Retry'))),
  );
}

Future<bool> confirm(BuildContext context, String title, {String? message, String action = 'Delete'}) async =>
    await showBoxDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: context.tr(title),
        child: message == null ? null : Text(context.tr(message)),
        destructive: action == 'Delete' || action == 'Discard',
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.tr('Cancel'))),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(context.tr(action))),
        ],
      ),
    ) ?? false;

class DetailRows extends StatelessWidget {
  const DetailRows(this.values, {super.key});
  final Map<String, dynamic> values;
  @override
  Widget build(BuildContext context) => generateGroup([
    for (final item in values.entries)
      ListItem(title: Text(context.tr(item.key)), subtitle: SelectableText(item.value?.toString() ?? '—')),
  ]);
}

class BoxPanel extends StatelessWidget {
  const BoxPanel({super.key, required this.child, this.onTap, this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 18), this.clipBehavior = Clip.antiAlias});
  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final Clip clipBehavior;
  @override
  Widget build(BuildContext context) {
    final dark = context.colorScheme.brightness == Brightness.dark;
    BoxShadow shadow(int alpha, double y, double blur, [double spread = 0]) => BoxShadow(
      color: Color.fromARGB(alpha, 0, 0, 0), offset: Offset(0, y),
      blurRadius: blur <= 1 ? 0 : (blur / 2 - .5) / .57735, spreadRadius: spread,
    );
    return Container(
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(context.colorScheme),
        shape: AppShape.all(34),
        shadows: dark ? [shadow(0x80, 1, 2), shadow(0x8c, 10, 28, -6)]
            : [shadow(0x0d, .5, 1), shadow(0x0a, 2, 6), shadow(0x17, 12, 32, -6)],
      ),
      child: Surface(
        shape: AppShape.all(34),
        clipBehavior: clipBehavior,
        child: onTap == null ? Padding(padding: padding, child: child) : PressSurface(
          fill: Colors.transparent, shape: AppShape.all(34), onPressed: onTap,
          childFills: true, child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

class PanelTitle extends StatelessWidget {
  const PanelTitle(this.title, this.glyph, {super.key, this.trailing});
  final String title;
  final Glyph glyph;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => SizedBox(height: 26 * MediaQuery.textScalerOf(context).scale(1), child: Row(children: [
    GlyphIcon(glyph, size: 18, color: context.colorScheme.onSurfaceVariant),
    const SizedBox(width: 8),
    Expanded(child: Text(context.tr(title), maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTextStyle.subheadline.of(context, emphasized: true))),
    if (trailing != null) trailing!,
  ]));
}

String localDate(dynamic value) {
  final ms = (value as num?)?.toInt() ?? 0;
  if (ms <= 0) return '—';
  // libbox connection timestamps are milliseconds; do not infer fabricated ages.
  return DateTime.fromMillisecondsSinceEpoch(ms).toLocal().toString().split('.').first;
}
