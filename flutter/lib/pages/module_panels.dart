import 'dart:async';
import 'dart:convert';

import '../widgets.dart';
import 'configuration.dart';

class ModulePanelsPage extends StatelessWidget {
  const ModulePanelsPage({super.key, this.moduleId, this.profileId});
  final String? moduleId;
  final int? profileId;

  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.state), profile = box.selectedProfile;
    if (box.remote || profile == null || (profileId != null && profileId != box.selectedProfileId)) {
      return Scaffold(title: context.tr('Information panels'), body: NullStatus(illustration: NullStatusIllustration.scripts,
        label: context.tr(box.remote ? 'Disconnect remote session to edit local profiles' : 'No enabled panels')));
    }
    return _Panels(key: ValueKey((box.sessionRevision, box.selectedProfileId, box.profilesRevision, moduleId,
      box.dashboard['processingGeneration'], box.dashboard['processingApplying'], box.serviceSettingsChanging, box.dashboard['status'])),
      box: box, profile: profile, moduleId: moduleId);
  }
}

class _Panels extends StatefulWidget {
  const _Panels({super.key, required this.box, required this.profile, this.moduleId});
  final BoxController box;
  final Json profile;
  final String? moduleId;
  @override State<_Panels> createState() => _PanelsState();
}

class _PanelsState extends State<_Panels> with WidgetsBindingObserver {
  late final store = ProfileConfigStore(widget.box, widget.profile);
  List<Json>? panels;
  Object? loadError;
  final errors = <(String, String), String>{};
  final requests = <(String, String), String>{};
  int epoch = 0;
  static int sequence = 0;
  bool visible = false;
  String? loadedRevision;
  bool loading = false;
  bool reloadPending = false;

  @override void initState() {
    super.initState(); store.addListener(_changed); WidgetsBinding.instance.addObserver(this); unawaited(_load());
  }

  void _changed() {
    if (!mounted) return;
    if (loadedRevision != null && loadedRevision != store.revision) {
      epoch++; loadedRevision = null; panels = null; errors.clear();
      for (final id in requests.values.toList()) { unawaited(store.cancelScript(id).catchError((Object _) {})); }
      requests.clear();
      if (loading) { reloadPending = true; } else { unawaited(_load()); }
    }
    setState(() {});
  }

  Future<void> _load() async {
    if (loading) return;
    loading = true;
    loadedRevision = null;
    setState(() { panels = null; loadError = null; });
    try {
      await store.load();
      if (!mounted) return;
      if (!store.ready || store.error != null) throw StateError(store.error ?? 'No profile');
      final revision = store.revision;
      loadedRevision = revision;
      final result = await store.box.call('profiles.modulePanels', {'id': store.profile['id'], 'revision': revision});
      if (!mounted || reloadPending || loadedRevision != revision || store.revision != revision) return;
      final parsed = rows(jsonDecode(result as String)).where((panel) => widget.moduleId == null || panel['moduleId'] == widget.moduleId).toList();
      setState(() => panels = parsed); _autoOnEntry();
    } catch (failure) { if (mounted && !reloadPending) setState(() => loadError = failure); }
    finally {
      loading = false;
      if (mounted && reloadPending) { reloadPending = false; unawaited(_load()); }
    }
  }

  void _visibility() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final active = PageActivityScope.isActiveOf(context) && TickerMode.of(context) && (lifecycle == null || lifecycle == AppLifecycleState.resumed);
    if (active == visible) return;
    visible = active; epoch++;
    if (visible) { _autoOnEntry(); } else {
      for (final id in requests.values.toList()) { unawaited(store.cancelScript(id).catchError((Object _) {})); }
    }
  }

  @override void didChangeDependencies() { super.didChangeDependencies(); _visibility(); }
  @override void didChangeAppLifecycleState(AppLifecycleState state) { _visibility(); if (mounted) setState(() {}); }
  @override void dispose() { visible = false; epoch++; WidgetsBinding.instance.removeObserver(this); store.removeListener(_changed); store.dispose(); super.dispose(); }

  void _autoOnEntry() {
    final current = panels, generation = epoch;
    if (!visible || current == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      for (final panel in current) {
        if (!mounted || !visible || generation != epoch) return;
        if (panel['disabled'] == true) continue;
        final interval = panel['updateInterval'] as int? ?? 0, last = json(panel['cached'])['updatedAt'] as int? ?? 0;
        if (interval > 0 && (last == 0 || DateTime.now().millisecondsSinceEpoch < last || (DateTime.now().millisecondsSinceEpoch - last) ~/ 1000 >= interval)) {
          unawaited(_refresh(panel, automatic: true));
        }
      }
    });
  }

  Future<void> _refresh(Json panel, {bool automatic = false}) async {
    final index = panel['index'] as int, id = panel['moduleId'] as String, name = panel['name'] as String;
    final key = (id, name), generation = epoch, revision = loadedRevision;
    if (panel['disabled'] == true || !visible || revision == null || revision != store.revision || requests.containsKey(key) || !store.canRunScript('generic', index, moduleRevision: revision)) return;
    final request = 'panel-${DateTime.now().microsecondsSinceEpoch}-${++sequence}';
    setState(() { requests[key] = request; errors.remove(key); });
    try {
      final output = await store.runScript('generic', index, requestId: request, moduleRevision: revision,
        moduleId: id, panelName: name, automatic: automatic);
      if (!mounted || !visible || generation != epoch || output == null) return;
      if (output['error'] case final String error when error.isNotEmpty) { errors[key] = error; return; }
      final value = json(jsonDecode(output['panel'] as String));
      if (value['title'] is! String || (value['title'] as String).trim().isEmpty) { errors[key] = 'Panel script returned no title'; return; }
      panel['cached'] = value;
    } catch (failure) { if (mounted && visible && generation == epoch) errors[key] = BoxController.describe(failure); }
    finally { if (requests[key] == request) requests.remove(key); if (mounted) setState(() {}); }
  }

  Widget? _icon(Json fields) {
    final style = switch (fields['style']) { 'good' => AppGlyphs.checkCircle, 'alert' => AppGlyphs.warning,
      'error' => AppGlyphs.error, 'info' => AppGlyphs.info, _ => null };
    return style == null ? null : GlyphIcon(style);
  }

  @override Widget build(BuildContext context) {
    final current = panels, error = loadError;
    final title = context.tr('Information panels');
    if (error != null) return Scaffold(title: title, body: ErrorState(error, retry: _load));
    if (current == null) return Scaffold(title: title, body: const Center(child: ActivityIndicator.page()));
    if (current.isEmpty) return Scaffold(title: title, body: NullStatus(illustration: NullStatusIllustration.scripts, label: context.tr('No enabled panels')));
    return BoxPage(title: 'Information panels', children: [for (final panel in current) _card(context, panel)]);
  }

  Widget _card(BuildContext context, Json panel) {
    final fields = panel['cached'] == null ? panel : json(panel['cached']);
    final key = (panel['moduleId'] as String, panel['name'] as String), index = panel['index'] as int;
    final disabled = panel['disabled'] == true;
    final running = requests.containsKey(key), canRun = !disabled && visible && loadedRevision == store.revision && store.canRunScript('generic', index, moduleRevision: loadedRevision);
    final title = fields['title'] as String? ?? key.$2;
    return generateSection(title: title == key.$2 ? null : key.$2, items: [ListItem(leading: _icon(fields), title: Text(title),
      subtitle: fields['content'] == null ? null : Text(fields['content'] as String),
      trailing: index < 0 || disabled ? null : running ? IconButton(tooltip: context.tr('Cancel script'), icon: const GlyphIcon(AppGlyphs.close), onPressed: store.isScriptCanceling('generic', index) ? null : () async {
        final request = requests[key];
        if (request != null) { try { await store.cancelScript(request); } catch (failure) { if (mounted) store.box.report(failure); } }
      }) : IconButton(tooltip: context.tr('Refresh'),
        icon: const GlyphIcon(AppGlyphs.refresh), onPressed: canRun ? () => _refresh(panel) : null))],
      footer: disabled ? context.tr('This task is disabled.') : errors[key] != null ? context.tr(errors[key]!) : visible && index >= 0 && !canRun && !store.isScriptRunning('generic', index)
        ? context.tr('Start the local service and enable scripts to refresh this panel.') : null);
  }
}
