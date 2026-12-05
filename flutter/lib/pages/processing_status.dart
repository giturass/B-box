import '../widgets.dart';
import '../components/capture_poll.dart';
import 'configuration.dart';
import 'mitm_certificate.dart';

/// The core evaluates ordered host patterns, including module contributions.
class RewriteMitmNotice extends StatelessWidget {
  const RewriteMitmNotice({super.key, required this.store, this.url});
  final ProfileConfigStore store;
  final String? url;
  Widget _status(BuildContext context, Json? status, Object? error, VoidCallback retry) {
    final enabled = status?['enabled'] == true;
    final message = error != null ? BoxController.describe(error)
      : status == null ? 'Checking HTTPS decryption'
      : !enabled ? 'HTTPS decryption is disabled in this profile.'
      : url == null ? 'HTTPS rules apply only to the configured decryption domains.'
      : status['matched'] == true ? 'The captured URL matches the HTTPS decryption scope.'
      : 'The captured URL does not match the HTTPS decryption scope.';
    return generateSection(title: context.tr('HTTPS decryption'), items: [
      ListItem(key: const ValueKey('rewrite-mitm-status'), title: Text(context.tr(message)),
        subtitle: url == null ? null : Text(Uri.tryParse(url!)?.authority ?? url!),
        trailing: error == null ? null : IconButton(tooltip: context.tr('Retry'), icon: const GlyphIcon(AppGlyphs.refresh), onPressed: retry)),
      if (status?['packageRestricted'] == true) ListItem(title: Text(context.tr('Decryption is also limited to the configured applications.')),
        subtitle: Text((status?['packages'] as List? ?? []).join(', '))),
      ListItem.open(key: const ValueKey('rewrite-mitm-settings'), title: Text(context.tr('Decryption settings')),
        widget: MitmConfigPage(store: store)),
      CapturePoll(method: 'capture.ca.snapshot', arguments: const {}, builder: (context, ca, failure, refresh) =>
        ListItem.open(key: const ValueKey('rewrite-mitm-certificate'), title: Text(context.tr('MITM certificate')),
          subtitle: Text(context.tr(failure != null ? 'Unable to check the MITM certificate.' : ca == null ? 'Checking certificate'
            : ca['exists'] != true || ca['valid'] != true || ca['keyAvailable'] != true ? 'A valid MITM certificate and signing key are required.'
            : ca['systemTrusted'] != true && ca['userTrusted'] != true ? 'Install the CA in the target application or its trusted certificate store.'
            : 'The target application must trust this CA; certificate pinning can still prevent decryption.')),
          widget: const MitmCertificatePage())),
    ]);
  }
  @override Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) {
    if (context.box.remote || !store.ready) return const SizedBox.shrink();
    if (url == null) return _status(context, {'enabled': store.value(const ['experimental', 'mitm', 'enabled']) == true}, null, () {});
    return CapturePoll(method: 'profiles.mitmCheck', arguments: {'id': store.profile['id'], 'revision': store.revision, 'url': url},
      identity: (store.profile['id'], store.revision, url, context.box.sessionRevision),
      builder: _status);
  });
}

class ScriptActivity extends StatelessWidget {
  const ScriptActivity({super.key});
  static const _types = {'http': 'HTTP', 'cron': 'Cron', 'event': 'Event', 'generic': 'Generic', 'stream': 'Stream'};
  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.state);
    if (box.remote || !box.running) return const SizedBox.shrink();
    return CapturePoll(method: 'scripts.status', arguments: const {},
      identity: (context.box.selectedProfileId, context.box.dashboard['processingGeneration'], context.box.sessionRevision),
      builder: (context, status, error, refresh) => generateSection(title: context.tr('Active scripts in the local service'), items: [
        if (error != null) ErrorState(error, retry: refresh)
        else if (status == null) ListItem(title: Text(context.tr('Loading')))
        else ...[
          ListItem(key: const ValueKey('script-active-total'), title: Text(context.tr('Total active scripts')),
            trailing: Text('${_types.keys.fold<int>(0, (total, type) => total + ((status['${type}ScriptsRunning'] as num?)?.toInt() ?? 0))}')),
          for (final entry in _types.entries)
            ListItem(key: ValueKey('script-active-${entry.key}'), title: Text(context.tr(entry.value)),
              trailing: Text('${(status['${entry.key}ScriptsRunning'] as num?)?.toInt() ?? 0}')),
        ],
      ]));
  }
}
