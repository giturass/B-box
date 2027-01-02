import '../widgets.dart';
import '../components/data_subscription.dart';
import 'authentication.dart';
import 'taildrop.dart';
import 'netbird.dart';
import 'terminal.dart';

String endpointName(String kind) => const {
  'tailscale': 'Tailscale', 'vpn': 'VPN', 'usbip': 'USB/IP',
}[kind] ?? kind;

String peerName(Json peer) {
  final dns = peer['dnsName'] as String? ?? '';
  return dns.isNotEmpty ? dns.replaceFirst(RegExp(r'\.$'), '') : (peer['hostName'] ?? peer['id'] ?? '').toString();
}

List<Json> endpointPeers(Json endpoint) => rows(endpoint['userGroups']).expand((group) => rows(group['peers'])).toList();

class EndpointsPage extends StatelessWidget {
  const EndpointsPage({super.key, required this.kind});
  final String kind;
  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.tools);
    final endpoints = rows(box.toolState[kind]);
    return BoxDataSubscription(data: BoxData.tools, child: BoxPage(title: endpointName(kind), children: [
      if (endpoints.isEmpty) const EmptyState('No endpoints'),
      generateGroup([for (final endpoint in endpoints) ListItem.open(
        leading: const GlyphIcon(AppGlyphs.devices),
        title: Text(kind == 'vpn' ? '${endpoint['protocolName']}: ${endpoint['endpointTag']}' : (endpoint['endpointTag'] ?? endpoint['serverTag']).toString()),
        subtitle: Text((endpoint['stateText'] ?? '').toString()),
        widget: EndpointPage(kind: kind, tag: (endpoint['endpointTag'] ?? endpoint['serverTag']).toString(),
          endpointType: endpoint['endpointType'] as String?, session: box.sessionRevision),
      )]),
    ]));
  }
}

class EndpointPage extends StatelessWidget {
  const EndpointPage({super.key, required this.kind, required this.tag, this.endpointType, this.session});
  final String? endpointType;
  final int? session;
  final String kind, tag;
  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.tools);
    final endpoint = session != null && session != box.sessionRevision ? null : rows(box.toolState[kind]).where((item) =>
        (item['endpointTag'] ?? item['serverTag']) == tag && (endpointType == null || endpointType == item['endpointType'])).firstOrNull;
    if (endpoint == null) return BoxDataSubscription(data: BoxData.tools,
      child: BoxPage(title: tag, children: const [EmptyState('Endpoint disconnected')]));
    if (kind == 'vpn' && endpoint['endpointType'] == 'netbird') {
      return NetBirdPage(key: ValueKey((tag, box.sessionRevision)), status: endpoint);
    }
    final challenge = json(endpoint['authChallenge']);
    final running = endpoint['backendState'] == 'Running';
    final authURL = endpoint['authURL'] as String? ?? '';
    return BoxDataSubscription(data: BoxData.tools, child: BoxPage(title: tag, children: [
      if (kind == 'tailscale') ...[
        DetailRows({'Status': endpoint['stateText'], 'Network': endpoint['networkName'],
          'Address': (json(endpoint['selfPeer'])['tailscaleIPs'] as List? ?? []).join('\n')}),
        if (endpoint['backendState'] != 'Stopped' && authURL.isNotEmpty) AuthURL(url: authURL),
        if (endpoint['supportsReauthenticate'] == true && endpoint['keyAuth'] != true &&
            (running || (endpoint['backendState'] == 'NeedsLogin' && authURL.isEmpty)))
          ListItem(title: Text(context.tr('Reauthenticate')),
            onTap: () => box.act('tailscale.reauthenticate', {'endpoint': tag})),
        if (running && endpoint['canShareFiles'] == true) generateSection(title: 'Taildrop', items: [
          ListItem.open(title: Text(context.tr('Received files')), subtitle: Text('${endpoint['waitingFileCount'] ?? 0}'), widget: InboxPage(endpoint: tag)),
          ListItem.open(title: Text(context.tr('Transfers')), widget: const TransfersPage()),
        ]),
        if (running && (endpoint['exitNode'] != null || endpointPeers(endpoint).any((p) => p['exitNodeOption'] == true)))
          generateSection(title: context.tr('Exit node'), items: [
          ListItem<String>.options(title: Text(context.tr('Exit node')),
            options: ['', ...endpointPeers(endpoint).where((p) => p['exitNodeOption'] == true).map((p) => p['stableID'].toString())],
            value: json(endpoint['exitNode'])['stableID'] as String? ?? '',
            textBuilder: (id) => id.isEmpty ? context.tr('None') : peerName(endpointPeers(endpoint).firstWhere((p) => p['stableID'] == id, orElse: () => {'id': id})),
            onChanged: (id) => box.act('tailscale.exit', {'endpoint': tag, 'peer': id})),
        ]),
        if (running) for (final group in rows(endpoint['userGroups'])) generateSection(title: (group['displayName'] ?? group['loginName']).toString(), items: [
          for (final peer in rows(group['peers'])) ListItem.open(
            leading: GlyphIcon(AppGlyphs.devices, color: peer['online'] == true ? context.colorScheme.primary : context.colorScheme.outline),
            title: Text(peerName(peer)), subtitle: Text((peer['tailscaleIPs'] as List? ?? []).join(' · ')),
            widget: PeerPage(endpoint: tag, id: peer['id'].toString()),
          ),
        ]),
        if (running) ListItem(title: Text(context.tr('Sign out')), onTap: () async {
          if (await confirm(context, 'Sign out', action: 'Sign out')) await box.act('tailscale.logout', {'endpoint': tag});
        }),
      ] else if (kind == 'usbip') ...[
        generateSection(title: context.tr('Shared devices'), items: [
          for (final device in rows(endpoint['devices'])) ListItem.open(
            title: Text((device['product'] ?? device['busId']).toString()), subtitle: Text((device['state'] ?? '').toString()),
            widget: BoxPage(title: 'USB/IP', children: [DetailRows(device)])),
        ]),
        if (!box.remote && endpoint['canShareDevices'] == true) ...[
          ListItem(title: Text(context.tr('Attach USB device')), trailing: const GlyphIcon(AppGlyphs.add),
            onTap: () => openForm(context, UsbPicker(server: tag))),
          for (final device in box.usbDevices.where((d) => d['server'] == tag)) ListItem(
            title: Text(device['label'].toString()), subtitle: Text('${device['state']}\n${device['error'] ?? ''}'),
            trailing: IconButton(tooltip: context.tr('Detach'), icon: const GlyphIcon(AppGlyphs.close),
              onPressed: () => box.act('usb.detach', {'id': device['id']})),
          ),
        ],
      ] else ...[
        DetailRows({'Protocol': endpoint['protocolName'], 'Status': endpoint['stateText'],
          if ((endpoint['error'] ?? '') != '') 'Error': endpoint['error'],
          if ((endpoint['lastError'] ?? '') != '') 'Last error': endpoint['lastError'], ...json(endpoint['tunnelInfo'])}),
        if (challenge.isNotEmpty) VPNAuthentication(challenge: challenge),
      ],
    ]));
  }
}

class PeerPage extends StatefulWidget {
  const PeerPage({super.key, required this.endpoint, required this.id});
  final String endpoint, id;
  @override State<PeerPage> createState() => _PeerPageState();
}
class _PeerPageState extends State<PeerPage> {
  BoxController? _box;
  bool _ping = false;
  @override void didChangeDependencies() { super.didChangeDependencies(); _box ??= context.box; }
  @override void dispose() { if (_ping) _box?.act('tailscale.stopPing'); super.dispose(); }
  @override Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.tools);
    context.watchBox(BoxAspect.diagnostics);
    final endpoint = rows(box.toolState['tailscale']).where((e) => e['endpointTag'] == widget.endpoint).firstOrNull;
    final peer = endpoint == null || endpoint['backendState'] != 'Running' ? null : endpointPeers(endpoint).where((p) => p['id'] == widget.id).firstOrNull;
    if (endpoint == null || peer == null) return const BoxDataSubscription(data: BoxData.tools,
      child: BoxPage(title: 'Tailscale', children: [EmptyState('Peer disconnected')]));
    final args = {'endpoint': widget.endpoint, 'peer': widget.id};
    final online = peer['online'] == true && peer['id'] != json(endpoint['selfPeer'])['id'];
    final canPing = online && (peer['tailscaleIPs'] as List? ?? []).isNotEmpty;
    final canSend = online && endpoint['canShareFiles'] == true && peer['canReceiveFiles'] == true;
    return BoxDataSubscription(data: BoxData.tools, child: BoxPage(title: peerName(peer), children: [
      DetailRows({'Address': (peer['tailscaleIPs'] as List? ?? []).join('\n'), 'OS': peer['os'],
        'Status': context.tr(peer['online'] == true ? 'Online' : 'Offline'),
        'Download': bytes(peer['rxBytes'] as num? ?? 0), 'Upload': bytes(peer['txBytes'] as num? ?? 0)}),
      if (canPing || canSend) generateSection(items: [
        if (canPing) ListItem(title: const Text('Ping'), onTap: () { setState(() => _ping = true); box.act('tailscale.ping', args); }),
        if (canPing && (peer['sshHostKeys'] as List? ?? []).isNotEmpty) ListItem.open(
          title: const Text('SSH'), widget: TerminalPage(endpoint: widget.endpoint, peer: widget.id, name: peerName(peer))),
        if (canSend) ListItem(title: Text(context.tr('Send file')), onTap: () async {
          try {
            final id = await box.call('taildrop.send', args);
            if (id != null && context.mounted) await openPage(context, const TransfersPage());
          } catch (error) { box.report(error); }
        }),
      ]),
      if (_ping) ...[
        if (box.ping['isRunning'] == true) const LinearProgressIndicator(),
        DetailRows({'Latency': '${box.ping['latencyMs'] ?? 0} ms',
          'Path': box.ping['isDirect'] == true ? context.tr('Direct') : box.ping['derpRegionCode'],
          if ((box.ping['error'] ?? '') != '') 'Error': box.ping['error']}),
      ],
    ]));
  }
}

class UsbPicker extends StatefulWidget {
  const UsbPicker({super.key, required this.server});
  final String server;
  @override State<UsbPicker> createState() => _UsbPickerState();
}
class _UsbPickerState extends State<UsbPicker> {
  List<Json>? _devices;
  Object? _error;
  bool _loading = false;
  @override void didChangeDependencies() { super.didChangeDependencies(); if (_devices == null && !_loading) _load(); }
  Future<void> _load() async {
    _loading = true;
    try { final devices = rows(await context.box.call('usb.list')); if (mounted) setState(() { _devices = devices; _error = null; }); }
    catch (error) { if (mounted) setState(() => _error = error); }
    finally { _loading = false; }
  }
  @override Widget build(BuildContext context) => BoxPage(title: 'Attach USB device', loading: _loading, children: [
    if (_error != null) ErrorState(_error!, retry: _load),
    if (_devices?.isEmpty == true) const EmptyState('No USB devices'),
    for (final device in _devices ?? <Json>[]) ListItem(title: Text(device['name'].toString()),
      onTap: () async {
        if (await context.box.act('usb.attach', {'server': widget.server, 'device': device['id']}) && context.mounted) Navigator.pop(context);
      }),
  ]);
}
