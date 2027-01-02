import '../widgets.dart';
import 'authentication.dart';

/// The VPN list supplies the initial status. Only the selected endpoint has
/// a detailed stream, and a late pop must not close a newer subscription.
class NetBirdPage extends StatefulWidget {
  const NetBirdPage({super.key, required this.status});
  final Json status;
  @override State<NetBirdPage> createState() => _NetBirdPageState();
}

class _NetBirdPageState extends State<NetBirdPage> {
  static int _nextOwner = 0;
  BoxController? _box;
  late final Json _target;

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    if (_box != null) return;
    final box = context.box;
    _box = box;
    _target = {
      'endpoint': widget.status['endpointTag'],
      'remoteId': box.dashboard['remoteId'] ?? 0,
      'owner': ++_nextOwner,
    };
    box.act('netbird.watch', _target);
  }

  @override void dispose() {
    _box?.act('netbird.unwatch', _target);
    super.dispose();
  }

  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.tools);
    final detail = _matches(box, _target) ? box.netBird : <String, dynamic>{};
    final status = detail['status'] is Map ? json(detail['status']) : widget.status;
    final challenge = json(status['authChallenge']);
    final args = {..._target, 'token': detail['token']};
    final self = json(detail['localPeer']);
    final peers = rows(detail['peers']);
    final networks = rows(detail['networks']);
    final exit = json(detail['exitNode']);
    final names = {for (final peer in peers) peer['publicKey']: peer['name']};
    final options = <(String, String), String>{
      ('default', ''): context.tr('Default'),
      ('disabled', ''): context.tr('Disabled'),
      for (final id in (detail['exitNodes'] as List? ?? []).whereType<String>())
        ('network', id): '${context.tr('Network')} · $id',
      for (final peer in peers)
        if (peer['exitNodeOption'] == true)
          ('peer', peer['publicKey'] as String): '${context.tr('Devices')} · ${peer['name']}',
    };
    final selected = switch (exit['mode']) {
      'network' => ('network', exit['networkID'] as String),
      'peer' => ('peer', exit['publicKey'] as String),
      'disabled' => ('disabled', ''),
      _ => ('default', ''),
    };
    final showExit = options.length > 2 || (exit['defaultExitNode'] ?? '') != '' || !options.containsKey(selected);
    String activeNode(Json active) => [
      if ((active['networkID'] ?? '') != '') active['networkID'],
      names[active['publicKey']] ?? active['publicKey'],
    ].join(' · ');
    Widget peerItem(Json peer, {bool local = false}) => ListItem.open(
      key: ValueKey(peer['publicKey']),
      leading: const GlyphIcon(AppGlyphs.devices),
      title: Text(local ? context.tr('This device') : peer['name'] as String),
      subtitle: Text(local ? peer['name'] as String : [
        _connection(context, peer),
        if (peer['exitNodeOption'] == true) context.tr('Exit node'),
        ...(peer['addresses'] as List? ?? []),
      ].join(' · ')),
      widget: _NetBirdPeer(args: args, publicKey: peer['publicKey'] as String, local: local),
    );

    return BoxPage(title: _target['endpoint'] as String, children: [
      DetailRows({
        'Protocol': status['protocolName'], 'Status': status['stateText'],
        if ((status['error'] ?? '') != '') 'Error': status['error'],
        if ((status['lastError'] ?? '') != '') 'Last error': status['lastError'],
      }),
      if ((detail['error'] ?? '') != '') ErrorState(detail['error']),
      if (detail['registered'] == false && status['state'] == 'error')
        ListItem(title: Text(context.tr('Reauthenticate')), onTap: () => box.act('netbird.login', args)),
      if (challenge.isNotEmpty) VPNAuthentication(challenge: challenge),
      if (self.isNotEmpty) ...[
        generateGroup([
          peerItem(self, local: true),
          if (showExit) ListItem<(String, String)>.options(
            title: Text(context.tr('Exit node')),
            options: options.keys.toList(),
            value: selected,
            textBuilder: (option) => options[option] ?? option.$2,
            onChanged: (option) => box.act('netbird.exit', {...args, 'mode': option.$1, 'id': option.$2}),
          ),
        ]),
        if (showExit && (exit['IPv4'] != null || exit['IPv6'] != null ||
            (exit['error'] ?? '') != '' || (exit['defaultExitNode'] ?? '') != ''))
          DetailRows({
            if ((exit['defaultExitNode'] ?? '') != '') 'Default': exit['defaultExitNode'],
            for (final family in ['IPv4', 'IPv6'])
              if (exit[family] is Map) family: activeNode(json(exit[family])),
            if ((exit['error'] ?? '') != '') 'Error': exit['error'],
          }),
        if (networks.isNotEmpty) generateSection(title: context.tr('Networks'), items: [
          for (final network in networks) ListItem.toggle(
            key: ValueKey(network['id']),
            title: Text(network['id'] as String),
            leading: GlyphIcon(AppGlyphs.devices,
              color: network['active'] == true ? context.colorScheme.primary : context.colorScheme.outline),
            subtitle: (network['routes'] as List).isEmpty ? null : Text((network['routes'] as List).join(' · ')),
            value: network['enabled'] == true,
            onChanged: network['pending'] == true ? null : (enabled) =>
                box.act('netbird.network', {...args, 'id': network['id'], 'enabled': enabled}),
          ),
        ]),
      ],
      if (peers.isNotEmpty) generateSection(title: context.tr('Devices'), items: [
        for (final peer in peers) peerItem(peer),
      ]),
    ]);
  }
}

bool _matches(BoxController box, Json args) =>
    (box.dashboard['remoteId'] ?? 0) == args['remoteId'] &&
    args.entries.every((entry) => box.netBird[entry.key] == entry.value);

String _connection(BuildContext context, Json peer) => context.tr(
  peer['expired'] == true ? 'Expired' : switch (peer['connection']) {
    'connected' => 'Connected',
    'connecting' => 'Connecting',
    'idle' => 'Idle',
    _ => 'Disconnected',
  },
);

class _NetBirdPeer extends StatefulWidget {
  const _NetBirdPeer({required this.args, required this.publicKey, required this.local});
  final Json args;
  final String publicKey;
  final bool local;
  @override State<_NetBirdPeer> createState() => _NetBirdPeerState();
}

class _NetBirdPeerState extends State<_NetBirdPeer> {
  BoxController? _box;
  Json get _args => {...widget.args, 'peer': widget.publicKey};
  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _box ??= context.box;
  }

  @override void dispose() {
    if (!widget.local) _box?.act('netbird.stopPing', _args);
    super.dispose();
  }

  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.tools);
    context.watchBox(BoxAspect.diagnostics);
    final detail = box.netBird;
    final peer = widget.local ? json(detail['localPeer']) :
        rows(detail['peers']).where((peer) => peer['publicKey'] == widget.publicKey).firstOrNull;
    if (!_matches(box, widget.args) || peer == null || peer['publicKey'] != widget.publicKey) {
      return const BoxPage(title: 'NetBird', children: [EmptyState('Peer disconnected')]);
    }
    final ping = box.netBirdPing['token'] == widget.args['token'] && box.netBirdPing['peer'] == widget.publicKey
        ? box.netBirdPing : <String, dynamic>{};
    final running = ping['isRunning'] == true;
    final latency = (ping['latencyHistory'] as List? ?? []).whereType<num>().lastOrNull;
    final direct = ping['isDirect'] as bool? ?? (peer['relayed'] != true);
    final path = direct ? 'endpoint' : 'relayServer';
    return BoxPage(title: peer['name'] as String, children: [
      DetailRows({
        if (!widget.local) 'Status': _connection(context, peer),
        if ((peer['fqdn'] ?? '') != '') 'FQDN': peer['fqdn'],
        'Address': (peer['addresses'] as List).join('\n'),
        'Device public key': widget.publicKey,
        if ((peer['version'] ?? '') != '') 'Version': peer['version'],
        if (!widget.local) ...{
          if (peer['exitNodeOption'] == true) 'Exit node': context.tr(peer['exitNode'] == true ? 'Active' : 'Disabled'),
          if (peer['connection'] == 'connected' || ping['isDirect'] != null)
            'Path': [context.tr(direct ? 'Direct' : 'Relay'), ping[path] ?? peer[path]].whereType<String>().where((s) => s.isNotEmpty).join(' · '),
          'Download': bytes(peer['rxBytes'] as num? ?? 0), 'Upload': bytes(peer['txBytes'] as num? ?? 0),
        },
      }),
      if (widget.local) ListItem(title: Text(context.tr('Sign out')), onTap: () async {
        if (await confirm(context, 'Sign out', action: 'Sign out') && mounted &&
            await box.act('netbird.logout', widget.args) && context.mounted) {
          Navigator.pop(context);
        }
      }) else if (peer['expired'] != true) ...[
        ListItem(title: Text(running ? context.tr('Stop') : 'Ping'),
          onTap: () => box.act(running ? 'netbird.stopPing' : 'netbird.ping', _args)),
        if (running) const LinearProgressIndicator(),
        if (ping.isNotEmpty) DetailRows({
          if (latency != null) 'Latency': '${latency.toStringAsFixed(1)} ms',
          'Samples': ping['sampleCount'],
          if ((ping['error'] ?? '') != '') 'Error': ping['error'],
        }),
      ],
    ]);
  }
}
