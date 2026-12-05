import 'dart:convert';

import '../widgets.dart';

class ScriptStoragePage extends StatefulWidget {
  const ScriptStoragePage({super.key});
  @override State<ScriptStoragePage> createState() => _ScriptStoragePageState();
}
class _ScriptStoragePageState extends State<ScriptStoragePage> {
  Json? data;
  String? error;
  bool busy = false;
  BoxController? box;
  int epoch = 0;
  bool get available => box != null && !box!.remote && box!.dashboard['status'] == 'Stopped';
  @override void didChangeDependencies() {
    super.didChangeDependencies();
    if (box != context.box) { box?.stateChanges.removeListener(changed); box = context.box; box!.stateChanges.addListener(changed); changed(); }
  }
  void changed() {
    epoch++;
    data = null;
    if (mounted) setState(() {});
    if (available && !busy) refresh();
  }
  @override void dispose() { box?.stateChanges.removeListener(changed); super.dispose(); }
  Future<void> refresh({String? clear}) async {
    if (!available || busy) return;
    final generation = epoch, session = box!.sessionRevision;
    setState(() { busy = true; error = null; });
    try {
      if (clear != null && (!await confirm(context, 'Clear script storage?', message: clear.isEmpty ? context.tr('All namespaces') : clear) ||
          !mounted || !available || epoch != generation || session != box!.sessionRevision)) return;
      final result = await box!.call(clear == null ? 'scripts.storage' : 'scripts.storage.clear', clear == null ? null : {'namespace': clear});
      if (mounted && available && epoch == generation && session == box!.sessionRevision) setState(() => data = json(jsonDecode(result as String)));
    } catch (failure) { if (mounted && epoch == generation) setState(() => error = BoxController.describe(failure)); }
    finally { if (mounted) { setState(() => busy = false); if (available && epoch != generation) refresh(); } }
  }
  @override Widget build(BuildContext context) => BoxPage(title: 'Script storage', loading: busy, children: [
    if (!available) const EmptyState('Stop the local service before managing script storage')
    else ...[
      if (error != null) ErrorState(error!, retry: refresh),
      ListItem(title: Text(context.tr('Refresh')), onTap: busy ? null : refresh),
      for (final item in rows(data?['namespaces'])) generateSection(title: item['name'] as String, items: [
        ListItem(title: Text('${item['bytes']} B'), trailing: IconButton(icon: const GlyphIcon(AppGlyphs.delete), tooltip: context.tr('Clear'),
          onPressed: busy ? null : () => refresh(clear: item['name'] as String))),
        for (final entry in json(item['values']).entries) ListItem(title: SelectableText(entry.key), subtitle: SelectableText(entry.value.toString())),
      ]),
      if ((data?['corrupt'] as List? ?? []).isNotEmpty) ListItem(title: Text(context.tr('Quarantined storage files')),
        subtitle: SelectableText((data!['corrupt'] as List).join('\n'))),
      ListItem(title: Text(context.tr('Clear all script storage')), onTap: busy ? null : () => refresh(clear: '')),
    ],
  ]);
}
