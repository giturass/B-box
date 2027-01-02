import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../widgets.dart';
import '../components/form.dart';
import '../components/profile_card.dart';
import 'profile_details.dart';
import 'profile_editor.dart';
import 'nodes.dart';
import 'proxies.dart';
import 'subscriptions.dart';

// libbox remote_profile.go stores the display name in the URL fragment.
String remoteProfileLink(Json profile) => Uri(
  scheme: 'sing-box', host: 'import-remote-profile',
  queryParameters: {'url': profile['url'].toString()},
  fragment: profile['name'].toString(),
).toString();

class ProfilesPage extends StatefulWidget {
  const ProfilesPage({super.key, this.picker = false});
  final bool picker;
  @override State<ProfilesPage> createState() => _ProfilesPageState();
}
class _ProfilesPageState extends State<ProfilesPage> {
  final _updating = <int>{};
  bool _updatingAll = false;
  Future<void> _update(Json profile) async {
    if (!mounted) return;
    final id = (profile['id'] as num).toInt();
    if (_updating.contains(id)) return;
    setState(() => _updating.add(id));
    try { await updateProfileSubscriptions(context, profile, canContinue: () => mounted); }
    finally { if (mounted) setState(() => _updating.remove(id)); }
  }
  Future<void> _updateAll() async {
    if (!mounted || _updatingAll || _updating.isNotEmpty) return;
    final box = context.box;
    final session = box.sessionRevision;
    final profiles = List<Json>.of(box.profiles).where(profileHasUpdates);
    setState(() => _updatingAll = true);
    try {
      // Native profile writes share a mutex; keep updates serialized.
      for (final profile in profiles) {
        if (!mounted || box.remote || box.sessionRevision != session) break;
        await _update(profile);
      }
    } finally { if (mounted) setState(() => _updatingAll = false); }
  }
  Future<void> _export(Json profile) async {
    final box = context.box;
    try {
      final content = await box.call('profiles.read', {'id': profile['id']});
      await box.call('document.save', {'name': profile['name'].toString() + '.json', 'content': content});
    } catch (error) { box.report(error); }
  }
  Future<void> _share(Json profile) async {
    final box = context.box;
    try {
      final content = profile['remote'] == true ? remoteProfileLink(profile) : await box.call('profiles.read', {'id': profile['id']});
      await box.call('share.text', {'content': content});
    } catch (error) { box.report(error); }
  }
  Future<void> _delete(Json profile) async {
    final box = context.box;
    final id = profile['id'];
    if (box.remote || profile['default'] == true || id == box.selectedProfileId) return;
    if (!await confirm(context, 'Delete this profile?', message: 'This cannot be undone.')) return;
    if (!mounted || box.remote || profile['default'] == true || id == box.selectedProfileId) return;
    await box.act('profiles.delete', {'id': id});
  }
  List<PopupMenuItem> _menu(Json profile) => [
    PopupMenuItem(glyph: AppGlyphs.edit, label: context.tr('Edit'), onPressed: () => openForm(context, ProfileDetailsPage(profile: profile))),
    if (profileHasUpdates(profile))
      PopupMenuItem(glyph: AppGlyphs.sync, label: context.tr('Update'), onPressed: () => _update(profile)),
    if (profile['remote'] == true) ...[
      PopupMenuItem(glyph: AppGlyphs.copy, label: context.tr('Copy link'), onPressed: () async {
        await Clipboard.setData(ClipboardData(text: profile['url'].toString()));
        if (mounted) BannerHost.maybeOf(context)?.show(context.tr('Copied'));
      }),
      PopupMenuItem(glyph: AppGlyphs.qrCode, label: context.tr('QR code'), onPressed: () => openForm(context, BoxPage(title: 'QR code', children: [
        Center(child: QrCodeView(data: remoteProfileLink(profile))),
      ]))),
    ],
    PopupMenuItem(glyph: AppGlyphs.upload, label: context.tr('Share'), onPressed: () => _share(profile)),
    PopupMenuItem(glyph: AppGlyphs.export, label: context.tr('Export'), onPressed: () => _export(profile)),
    PopupMenuItem(danger: true, glyph: AppGlyphs.delete, label: context.tr('Delete'),
      onPressed: profile['default'] == true || profile['id'] == context.box.selectedProfileId ? null : () => _delete(profile)),
  ];

  Widget _card(BuildContext context, Json profile) {
    final box = context.box;
    final selected = profile['id'] == box.selectedProfileId;
    return ProfileCard(
      key: ValueKey(profile['id']), profile: profile,
      selected: selected,
      updating: _updating.contains(profile['id']),
      menuItems: _menu(profile),
      onPressed: box.transitioning ? null : () async {
        if (box.transitioning || box.remote) return;
        if (await box.act('profiles.select', {'id': profile['id']}) && widget.picker && context.mounted) context.safeNestedPop();
      },
    );
  }

  @override Widget build(BuildContext context) {
    final box = context.box;
    final profiles = box.profiles;
    final emptyState = NullStatus(
      label: context.tr('No profiles yet'), illustration: NullStatusIllustration.profile,
      action: AddProfileMenu(builder: (open) => TonalButton(size: TonalButtonSize.bar, glyph: AppGlyphs.addCircle,
        label: context.tr('Add profile'), onPressed: open)),
    );
    if (!widget.picker) {
      final updating = _updatingAll || _updating.isNotEmpty;
      final updatable = profiles.any(profileHasUpdates);
      return ProxiesPage(
        title: 'Profiles',
        emptyState: !box.remote && profiles.isEmpty ? emptyState : null,
        idleAction: box.remote ? null : AddProfileMenu(builder: (open) => TonalButton(size: TonalButtonSize.bar,
          glyph: AppGlyphs.addCircle, label: context.tr('Add nodes'), onPressed: open)),
        actions: box.remote ? const [] : [
          AddProfileMenu(builder: (open) => AppBarActionButton(data: IconButtonData(
            glyph: AppGlyphs.addCircle, tooltip: context.tr('Add profile'), onPressed: open,
          ))),
        ],
        menuItems: box.remote ? const [] : [
          // Subscription sources and legacy remote files, one after another.
          PopupMenuItem(glyph: AppGlyphs.sync, label: context.tr('Update all'),
            onPressed: updating || !updatable ? null : _updateAll),
          PopupMenuItem(glyph: AppGlyphs.sort, label: context.tr('Reorder profiles'),
            onPressed: profiles.length < 2 ? null : () => openForm(context, const ProfileOrderPage())),
        ],
        header: box.remote ? Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(spacing: 8, children: [
            Card(onPressed: () => openForm(context, const ProfileDetailsPage()), child: ListItem(
              leading: const GlyphIcon(AppGlyphs.profiles), title: Text(context.tr('Remote configuration')),
              subtitle: Text(box.dashboard['remote'].toString()), trailing: const GlyphIcon(AppGlyphs.chevronForward),
            )),
            Text(context.tr('Disconnect remote session to edit local profiles'), style: context.listCaptionStyle),
          ]),
        ) : profiles.isEmpty ? null : Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: _ProfileSelector(
            key: const ValueKey('profile-selector'),
            profiles: profiles,
            selectedId: box.selectedProfileId,
            updating: _updating,
            menuBuilder: _menu,
            itemBuilder: _card,
          ),
        ),
      );
    }
    return Scaffold(
      title: context.tr('Profiles'),
      body: box.remote ? NullStatus(label: context.tr('Disconnect remote session to edit local profiles'), illustration: NullStatusIllustration.profile) : NullStatusSwitcher(
        isEmpty: profiles.isEmpty,
        nullStatus: emptyState,
        child: _ProfilesGrid(profiles: profiles, itemBuilder: _card),
      ),
    );
  }
}

const _selectorHeaderInset = 10.0;
const _selectorHeaderButtonInset = 4.0;

double _selectorHeaderHeight(BuildContext context) {
  final measure = MeasureScope.of(context);
  return 20 + measure.textHeight(AppTextStyle.callout) + 2 + measure.textHeight(AppTextStyle.caption1) + 2;
}

class _ProfileSelector extends StatefulWidget {
  const _ProfileSelector({
    super.key,
    required this.profiles,
    required this.selectedId,
    required this.updating,
    required this.menuBuilder,
    required this.itemBuilder,
  });
  final List<Json> profiles;
  final int selectedId;
  final Set<int> updating;
  final List<PopupMenuItem> Function(Json profile) menuBuilder;
  final Widget Function(BuildContext context, Json profile) itemBuilder;
  @override State<_ProfileSelector> createState() => _ProfileSelectorState();
}

class _ProfileSelectorState extends State<_ProfileSelector> with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  late final _controller = AnimationController(vsync: this, value: 0);
  bool _expanded = false;
  (int, int, double)? _revealed;

  @override void initState() {
    super.initState();
    _controller.addStatusListener((_) { if (mounted) setState(() {}); });
  }

  @override void dispose() {
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toggle() {
    _expanded = !_expanded;
    if (!_expanded) _revealed = null;
    UnfoldMotion.run(_controller, open: _expanded, animate: !context.disableAnimations);
    setState(() {});
  }

  @override Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final level = context.raisedSurfaceLevel;
    final radius = AppCorner.xl.ap(context);
    final headerHeight = _selectorHeaderHeight(context);
    final selected = widget.profiles.where((p) => p['id'] == widget.selectedId).firstOrNull ?? widget.profiles.first;
    final selectedUpdating = widget.updating.contains(selected['id']);
    final itemHeight = profileCardHeight(context);
    const gap = 8.0;
    final count = widget.profiles.length;
    final naturalHeight = count * itemHeight + (count > 1 ? (count - 1) * gap : 0.0) + _selectorHeaderInset;
    final viewportCap = (MediaQuery.sizeOf(context).height * 0.42).clamp(itemHeight + _selectorHeaderInset, 420.0);
    final listHeight = naturalHeight < viewportCap ? naturalHeight : viewportCap;
    final active = PageActivityScope.isActiveOf(context);
    final index = widget.profiles.indexWhere((p) => p['id'] == widget.selectedId);
    final selection = (widget.selectedId, index, listHeight);
    if (active && _expanded && index >= 0 && _revealed != selection) {
      _revealed = selection;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_expanded || !_scroll.hasClients || widget.selectedId != selection.$1) return;
        final position = _scroll.position;
        final start = index * (itemHeight + gap), end = start + itemHeight;
        if (start >= position.pixels && end <= position.pixels + position.viewportDimension) return;
        _scroll.jumpTo(((start + end - position.viewportDimension) / 2)
          .clamp(position.minScrollExtent, position.maxScrollExtent));
      });
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: level.colorOf(colors),
        shape: AppShape.all(radius),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ContextMenuRegion(
            menuItems: selectedUpdating ? null : widget.menuBuilder(selected),
            child: SizedBox(
              height: headerHeight,
              child: Padding(
                padding: const EdgeInsets.all(_selectorHeaderButtonInset),
                child: SurfaceScope(
                  level: SurfaceLevel.values[level.index - 1],
                  child: Card(
                    key: const ValueKey('profile-selector-header'),
                    enterActionsOnRight: true,
                    radius: radius - _selectorHeaderButtonInset,
                    onPressed: _toggle,
                    child: Padding(
                      padding: const EdgeInsets.all(_selectorHeaderInset - _selectorHeaderButtonInset),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: Row(children: [
                              LayoutBuilder(builder: (context, constraints) => Container(
                                margin: const EdgeInsets.only(right: 12),
                                child: AspectRatio(
                                  aspectRatio: 1,
                                  child: Container(
                                    alignment: Alignment.center,
                                    padding: EdgeInsets.all(6.ap(context)),
                                    clipBehavior: Clip.antiAlias,
                                    decoration: ShapeDecoration(
                                      color: level.colorOf(colors),
                                      shape: AppShape.all(radius - _selectorHeaderInset),
                                    ),
                                    child: GlyphIcon(
                                      AppGlyphs.profiles,
                                      size: (constraints.maxHeight - 12.ap(context)).clamp(16.0, 32.0),
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              )),
                              Flexible(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    EmojiText(
                                      profileDisplayName(context, selected),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTextStyle.callout.of(context, emphasized: true),
                                    ),
                                    const SizedBox(height: 2),
                                    Flexible(
                                      child: Text(
                                        context.tr(selected['remote'] == true ? 'Remote' : 'Local'),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppTextStyle.caption1.of(context, emphasized: true).toLight,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ]),
                          ),
                          const SizedBox(width: 8),
                          TonalButtonTheme(
                            size: TonalButtonSize.compact,
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              AnimatedSwitcher(
                                duration: context.motionDuration(commonDuration),
                                layoutBuilder: (currentChild, previousChildren) => Stack(
                                  alignment: AlignmentDirectional.centerEnd,
                                  children: [...previousChildren, ?currentChild],
                                ),
                                child: selectedUpdating
                                  ? const ActivityIndicator(key: ValueKey('updating'), size: 18)
                                  : ProfileUpdateTime(
                                      key: const ValueKey('lastUpdate'),
                                      milliseconds: (selected['updatedAt'] as num?)?.toInt(),
                                      style: AppTextStyle.caption1.of(context, emphasized: true).toLight,
                                    ),
                              ),
                              const SizedBox(width: 6),
                              ElasticPress(
                                child: IconButton(
                                  key: const ValueKey('profile-selector-toggle'),
                                  tooltip: context.tr(_expanded ? 'Show less' : 'Show more'),
                                  onPressed: _toggle,
                                  icon: AnimatedRotation(
                                    turns: _expanded ? .5 : 0,
                                    duration: context.motionDuration(const Duration(milliseconds: 200)),
                                    curve: Curves.fastOutSlowIn,
                                    child: const GlyphIcon(Glyphs.caretDown, fill: 1),
                                  ),
                                ),
                              ),
                            ]),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!_controller.isDismissed)
            ClipRect(
              child: SizeTransition(
                sizeFactor: _controller,
                alignment: Alignment.bottomCenter,
                child: SurfaceScope(
                  level: level,
                  child: SizedBox(
                    height: listHeight,
                    child: ListView.separated(
                      key: const PageStorageKey('profile-selector-list'),
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(_selectorHeaderInset, 0, _selectorHeaderInset, _selectorHeaderInset),
                      itemCount: widget.profiles.length,
                      separatorBuilder: (_, _) => const SizedBox(height: gap),
                      itemBuilder: (context, index) => SizedBox(
                        height: itemHeight,
                        child: widget.itemBuilder(context, widget.profiles[index]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ProfilesGrid extends StatefulWidget {
  const _ProfilesGrid({required this.profiles, required this.itemBuilder});
  final List<Json> profiles;
  final Widget Function(BuildContext context, Json profile) itemBuilder;
  @override State<_ProfilesGrid> createState() => _ProfilesGridState();
}

class _ProfilesGridState extends State<_ProfilesGrid> {
  late final _scroll = sheetScrollController(context);

  @override void dispose() { _scroll.dispose(); super.dispose(); }

  @override Widget build(BuildContext context) {
    final spacing = (context.isMobileView ? 8.0 : 12.0).mAp(context);
    final padding = EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 16 + context.bottomInset);
    final height = profileCardHeight(context);
    return LayoutBuilder(builder: (context, constraints) {
      final columns = ((constraints.maxWidth - 32 + spacing) / (300.ap(context) + spacing)).floor().clamp(1, 3);
      return GridView.builder(
        key: const PageStorageKey('profile-picker'),
        controller: _scroll, padding: padding,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: columns,
          mainAxisSpacing: spacing, crossAxisSpacing: spacing, mainAxisExtent: height),
        itemCount: widget.profiles.length,
        itemBuilder: (context, index) => widget.itemBuilder(context, widget.profiles[index]),
      );
    });
  }
}

Future<void> _importProfile(BuildContext context, String source) async {
  if (!context.mounted) return;
  final box = context.box;
  final emptyClipboard = context.tr('Empty clipboard');
  try {
    Json? data;
    switch (source) {
      case 'File':
        final result = await box.call('profiles.importFile');
        if (result != null) data = json(result);
      case 'Clipboard':
        final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
        if (text == null || text.isEmpty) throw StateError(emptyClipboard);
        data = await decodeImport(box, text);
      case 'Scan QR code':
        data = await openPage<Json>(context, const ScanPage());
    }
    if (data != null && context.mounted) await openImport(context, data);
  } catch (error) { box.report(error); }
}

/// Opens what an import decoded: the nodes of a link or a subscription, or the form of a profile.
Future<void> openImport(BuildContext context, Json data, {bool restoreInterruptedIntent = false}) async {
  if (!context.mounted) return;
  final nodes = data['nodes'];
  if (nodes is String) { await openForm(context, NodeImportPage(parsed: nodes)); }
  else if (data['url'] is String && (data['url'] as String).isNotEmpty && data['content'] == null) {
    if (restoreInterruptedIntent) {
      await openSubscriptionIntent(context, data);
    } else {
      await openSubscriptionImport(context, data);
    }
  } else { await openForm(context, ProfileForm(initial: data)); }
}

Future<void> _createProfile(BuildContext context) async {
  if (!context.mounted) return;
  final profile = await openForm<Json>(context, const ProfileForm(initial: {}));
  if (profile != null && context.mounted) await openPage(context, ProfileEditor(profile: profile));
}

class AddProfileMenu extends StatefulWidget {
  const AddProfileMenu({super.key, required this.builder});
  final Widget Function(PopupOpen open) builder;
  @override State<AddProfileMenu> createState() => _AddProfileMenuState();
}

class _AddProfileMenuState extends State<AddProfileMenu> {
  bool _busy = false;
  Future<void> _import(String source) async {
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    try { await _importProfile(context, source); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  @override Widget build(BuildContext context) => AbsorbPointer(absorbing: _busy, child: PopupAnchor(
    targetBuilder: widget.builder,
    popupBuilder: (_) => PopupMenu(items: [
      // What is read is told apart by its content: a configuration is a profile, anything else holds nodes.
      PopupMenuItem(glyph: AppGlyphs.qrCode, label: context.tr('Scan QR code'), onPressed: () => _import('Scan QR code')),
      PopupMenuItem(glyph: AppGlyphs.importFile, label: context.tr('File'), onPressed: () => _import('File')),
      PopupMenuItem(glyph: AppGlyphs.copy, label: context.tr('Clipboard'), onPressed: () => _import('Clipboard')),
      PopupMenuItem(section: PopupMenuSection(title: context.tr('Profile')), glyph: AppGlyphs.cloudDownload,
        label: context.tr('Import from URL'),
        onPressed: () => openSubscriptionImport(context)),
      PopupMenuItem(glyph: AppGlyphs.customize, label: context.tr('New profile'),
        onPressed: () => _createProfile(context)),
      PopupMenuItem(section: PopupMenuSection(title: context.tr('Nodes')), glyph: AppGlyphs.add, label: context.tr('New node'),
        onPressed: () => openForm(context, const NodeEditorPage(tag: ''))),
    ]),
  ));
}

class AddProfilePage extends StatefulWidget {
  const AddProfilePage({super.key});
  @override State<AddProfilePage> createState() => _AddProfilePageState();
}
class _AddProfilePageState extends State<AddProfilePage> {
  bool _loading = false;
  Future<void> _import(String source) async {
    if (!mounted || _loading) return;
    setState(() => _loading = true);
    try { await _importProfile(context, source); }
    finally { if (mounted) setState(() => _loading = false); }
  }
  @override Widget build(BuildContext context) => BoxPage(
    title: 'Add profile', loading: _loading,
    children: [
      generateSection(items: [
        ListItem(leading: const GlyphIcon(AppGlyphs.link), title: Text(context.tr('Import from URL')),
          onTap: _loading ? null : () => openSubscriptionImport(context)),
        for (final item in [('File', AppGlyphs.profiles), ('Clipboard', AppGlyphs.copy), ('Scan QR code', AppGlyphs.qrCode)])
          ListItem(leading: GlyphIcon(item.$2), title: Text(context.tr(item.$1)), onTap: _loading ? null : () => _import(item.$1)),
        ListItem(leading: const GlyphIcon(AppGlyphs.add), title: Text(context.tr('New profile')),
          onTap: _loading ? null : () => _createProfile(context)),
      ]),
    ],
  );
}

Future<Json> decodeImport(BoxController box, String text) async {
  if (text.startsWith('https://') || text.startsWith('http://') || text.startsWith('sing-box://')) {
    return json(await box.call('profiles.decodeIntent', {'uri': text}));
  }
  // Share links and subscription texts hold nodes only; a whole configuration stays a profile.
  final nodes = await box.call('nodes.detect', {'content': text});
  if (nodes is String) return {'nodes': nodes};
  await box.call('config.check', {'content': text});
  return {'name': 'Imported profile', 'content': text};
}

class ProfileForm extends StatefulWidget {
  const ProfileForm({super.key, required this.initial});
  final Json initial;
  @override State<ProfileForm> createState() => _ProfileFormState();
}
class _ProfileFormState extends State<ProfileForm> {
  late final _name = TextEditingController(text: widget.initial['name'] as String? ?? '');
  late final _url = TextEditingController(text: widget.initial['url'] as String? ?? '');
  late final _interval = TextEditingController(text: (widget.initial['interval'] ?? 60).toString());
  late bool _remote = widget.initial['remote'] == true || _url.text.isNotEmpty;
  late bool _auto = widget.initial['autoUpdate'] != false;
  bool _saving = false, _attempted = false;
  bool get _creating => widget.initial.isEmpty;

  ({String field, String message})? get _issue {
    if (_name.text.trim().isEmpty) return (field: 'name', message: context.tr('Name') + ': ' + context.tr('Required'));
    if (!_remote) return null;
    final uri = Uri.tryParse(_url.text.trim());
    if (uri == null || !['http', 'https'].contains(uri.scheme) || uri.host.isEmpty) {
      return (field: 'url', message: context.tr('Configuration or subscription URL'));
    }
    if (_auto && (int.tryParse(_interval.text) ?? 0) < 15) {
      return (field: 'interval', message: context.tr('At least 15 minutes'));
    }
    return null;
  }
  void _changed(String _) { if (_attempted) setState(() {}); }

  @override void dispose() { _name.dispose(); _url.dispose(); _interval.dispose(); super.dispose(); }
  Future<void> _save() async {
    if (_saving) return;
    if (_issue != null) { setState(() => _attempted = true); return; }
    final box = context.box;
    setState(() => _saving = true);
    try {
      final interval = int.tryParse(_interval.text);
      final previousInterval = (widget.initial['interval'] as num?)?.toInt() ?? 60;
      final saved = await box.call('profiles.save', {
        ...widget.initial, 'name': _name.text.trim(), 'url': _remote ? _url.text.trim() : '',
        if (_creating) 'content': '{}',
        'autoUpdate': _remote && _auto,
        'interval': interval != null && interval >= 15 ? interval : previousInterval >= 15 ? previousInterval : 60,
      });
      if (mounted) context.safeNestedPop(_creating ? {
        'id': (saved as num).toInt(), 'name': _name.text.trim(), 'remote': false,
      } : null);
    } catch (error) { box.report(error); }
    if (mounted) setState(() => _saving = false);
  }
  @override Widget build(BuildContext context) {
    final issue = _attempted ? _issue : null;
    final form = FormPage(
      title: widget.initial['id'] == null ? 'Add profile' : 'Edit',
      saving: _saving, onSave: _save, error: issue?.message,
      children: [
        generateSection(items: [
          FormRow(title: context.tr('Name'), invalid: issue?.field == 'name',
            trailing: FormRowTextField(controller: _name, hintText: context.tr('Required'),
              textInputAction: TextInputAction.next, onChanged: _changed)),
          if (widget.initial['default'] != true && (widget.initial['id'] != null || widget.initial['content'] != null))
            FormRow(title: context.tr('Remote'), onPressed: () => setState(() => _remote = !_remote),
            trailing: Switch(value: _remote, onChanged: (value) => setState(() => _remote = value))),
          if (_remote) FormRow(title: context.tr('URL'), invalid: issue?.field == 'url',
            trailing: FormRowTextField(controller: _url, hintText: context.tr('Configuration or subscription URL'),
              keyboardType: TextInputType.url, textInputAction: TextInputAction.next,
              autocorrect: false, enableSuggestions: false, onChanged: _changed)),
        ]),
        if (_remote) generateSection(items: [
          FormRow(title: context.tr('Auto update'), onPressed: () => setState(() => _auto = !_auto),
            trailing: Switch(value: _auto, onChanged: (value) => setState(() => _auto = value))),
          if (_auto) FormRow(title: context.tr('Update interval'), invalid: issue?.field == 'interval',
            trailing: Row(mainAxisSize: MainAxisSize.min, spacing: 4, children: [
              Flexible(child: FormRowTextField(controller: _interval, hintText: context.tr('Required'),
                keyboardType: TextInputType.number, textInputAction: TextInputAction.done,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly], onChanged: _changed)),
              Text(context.tr('minutes'), style: AppTextStyle.subheadline.of(context)),
            ])),
        ], footer: _auto ? context.tr('At least 15 minutes') : null),
        if (widget.initial['id'] != null) generateSection(items: [
          ListItem(title: Text(context.tr('Last updated')), subtitle: Text(
            (widget.initial['updatedAt'] as num? ?? 0) <= 0 ? context.tr('Unknown') : localDate(widget.initial['updatedAt']))),
        ]),
      ],
    );
    return _creating ? BoxEditGuard(dirty: false, busy: _saving, child: form) : form;
  }
}

class ProfileOrderPage extends StatefulWidget {
  const ProfileOrderPage({super.key});
  @override State<ProfileOrderPage> createState() => _ProfileOrderPageState();
}
class _ProfileOrderPageState extends State<ProfileOrderPage> {
  List<Json>? _profiles;
  bool _saving = false;
  Widget _item(int index) => ReorderableDelayedDragStartListener(
    key: ValueKey(_profiles![index]['id']), index: index,
    child: ItemPositionProvider(position: ItemPosition.get(index, _profiles!.length),
      child: DecorationListItem(contentPadding: const EdgeInsets.only(left: 16),
        title: Text(profileDisplayName(context, _profiles![index])), trailing: SortHandle(index: index))),
  );
  @override Widget build(BuildContext context) {
    _profiles ??= List.of(context.box.profiles);
    return Scaffold(title: context.tr('Reorder'),
      confirmationAction: IconButtonData(glyph: AppGlyphs.check, tooltip: context.tr('Save'), isLoading: _saving, onPressed: _saving ? null : () async {
        setState(() => _saving = true);
        final saved = await context.box.act('profiles.reorder', {'ids': _profiles!.map((p) => p['id']).toList()});
        if (!context.mounted) return;
        if (saved) context.safeNestedPop();
        else setState(() => _saving = false);
      }),
      body: AbsorbPointer(absorbing: _saving, child: PrismReorderableListView(
        padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 32 + context.bottomInset),
        itemCount: _profiles!.length,
        proxyDecorator: (child, index, animation) => commonProxyDecorator(_item(index), index, animation),
        onReorderItem: (old, next) => setState(() => _profiles!.insert(next, _profiles!.removeAt(old))),
        itemBuilder: (_, index) => _item(index),
      )),
    );
  }
}

class ScanPage extends StatefulWidget {
  const ScanPage({super.key});
  @override State<ScanPage> createState() => _ScanPageState();
}
class _ScanPageState extends State<ScanPage> {
  final _camera = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  final _session = DateTime.now().microsecondsSinceEpoch.toString();
  BoxController? _box;
  Future<void>? _cameraScan;
  bool _complete = false, _pickingImage = false;
  int _decoded = 0, _total = 0;
  String? _error;
  bool get _canScan => mounted && !_complete && ModalRoute.of(context)?.isCurrent != false;

  TorchState _torch = TorchState.unavailable;
  bool _torchUpdateQueued = false;

  @override void initState() {
    super.initState();
    _camera.addListener(_cameraChanged);
  }

  void _cameraChanged() {
    // MobileScanner can start and notify synchronously while mounting its view.
    if (_torchUpdateQueued) return;
    _torchUpdateQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _torchUpdateQueued = false;
      if (!mounted) return;
      final camera = _camera.value;
      final next = camera.isRunning ? camera.torchState : TorchState.unavailable;
      if (next != _torch) setState(() => _torch = next);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override void didChangeDependencies() { super.didChangeDependencies(); _box ??= context.box; }
  @override void dispose() {
    _box?.act('profiles.scan.close', {'session': _session});
    _camera.removeListener(_cameraChanged);
    _camera.dispose();
    super.dispose();
  }

  Future<void> _scanText(String text) async {
    try {
      final result = json(await _box!.call('profiles.scan', {'session': _session, 'text': text}));
      if (!_canScan) return;
      final profile = result['profile'] is Map ? json(result['profile'])
          : result['text'] is String ? await decodeImport(_box!, result['text'] as String) : null;
      if (!_canScan) return;
      if (profile != null) {
        _complete = true;
        context.safeNestedPop(profile);
      } else {
        setState(() {
          _decoded = (result['decoded'] as num).toInt();
          _total = (result['total'] as num).toInt();
          _error = null;
        });
      }
    } catch (error) {
      if (_canScan) setState(() => _error = BoxController.describe(error));
    }
  }

  Future<void> _scanCamera(BarcodeCapture capture) async {
    if (_pickingImage || _cameraScan != null || !_canScan) return;
    for (final code in capture.barcodes) {
      final text = code.rawValue;
      if (text == null || text.isEmpty) continue;
      final scan = _scanText(text);
      _cameraScan = scan;
      try {
        await scan;
      } finally {
        _cameraScan = null;
      }
      break;
    }
  }

  Future<void> _pickImage() async {
    if (_pickingImage || !_canScan) return;
    setState(() {
      _pickingImage = true;
      _error = null;
    });
    try {
      await _cameraScan;
      if (!_canScan) return;
      final texts = (await _box!.call('profiles.scan.image') as List<Object?>?)?.cast<String>();
      if (texts == null || !_canScan) return;
      if (texts.isEmpty) {
        setState(() => _error = 'No QR code found in the image');
        return;
      }
      for (final text in texts) {
        if (!_canScan) break;
        await _scanText(text);
      }
    } catch (error) {
      if (_canScan) setState(() => _error = BoxController.describe(error));
    } finally {
      if (mounted) setState(() => _pickingImage = false);
    }
  }

  @override Widget build(BuildContext context) => Scaffold(
    title: context.tr('Scan QR code'),
    iconActions: [
      if (!_pickingImage && _torch != TorchState.unavailable)
        IconButtonData(
          glyph: _torch == TorchState.on ? AppGlyphs.torch : AppGlyphs.torchOff,
          tooltip: context.tr('Flash'),
          onPressed: _camera.toggleTorch,
        ),
    ],
    body: Padding(
      padding: EdgeInsets.only(top: context.appBarInset),
      child: Column(children: [
        Expanded(child: MobileScanner(
          controller: _camera,
          onDetect: _scanCamera,
          errorBuilder: (context, error) => ErrorState(error, retry: _camera.start),
        )),
        Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 16 + context.bottomInset),
          child: Column(spacing: 8, children: [
            if (_total > 0) ...[
              LinearProgressIndicator(value: _decoded / _total),
              Text('${context.tr('Scanning configuration')} $_decoded / $_total'),
            ],
            if (_error case final error?) Semantics(
              liveRegion: true,
              child: Text(context.tr(error), textAlign: TextAlign.center),
            ),
            TonalButton(
              glyph: AppGlyphs.photos,
              label: context.tr(_pickingImage ? 'Reading image…' : 'Scan from image'),
              onPressed: _pickingImage ? null : _pickImage,
            ),
          ]),
        ),
      ]),
    ),
  );
}
