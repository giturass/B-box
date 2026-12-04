import 'package:flutter/services.dart';

import '../common/diagnostic_target.dart';
import '../widgets.dart';
import 'dns_lookup.dart';
import 'endpoint_probe.dart';

class RouteMatchPage extends StatefulWidget {
  const RouteMatchPage({
    super.key,
    this.initialTarget = '',
    this.initialNetwork = 'tcp',
    this.initialPort = '',
    this.initialProtocol = '',
    this.initialPackage = '',
  });

  final String initialTarget;
  final String initialNetwork;
  final String initialPort;
  final String initialProtocol;
  final String initialPackage;

  @override
  State<RouteMatchPage> createState() => _RouteMatchPageState();
}

class _RouteMatchPageState extends State<RouteMatchPage> {
  late final TextEditingController _target = TextEditingController(text: widget.initialTarget);
  late final TextEditingController _port = TextEditingController(text: widget.initialPort);
  late final TextEditingController _package = TextEditingController(text: widget.initialPackage);
  late String _network = widget.initialNetwork;
  late String _protocol = widget.initialProtocol;
  bool _resolveDns = true;
  bool _busy = false;
  String? _error;
  Json? _result;

  @override
  void dispose() {
    _target.dispose();
    _port.dispose();
    _package.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final target = _target.text.trim();
    if (target.isEmpty) {
      setState(() {
        _error = 'Enter a domain, IP address, or URL';
        _result = null;
      });
      return;
    }
    int? port;
    final rawPort = _port.text.trim();
    if (rawPort.isNotEmpty) {
      port = int.tryParse(rawPort);
      if (port == null || port < 1 || port > 65535) {
        setState(() {
          _error = 'Port must be between 1 and 65535';
          _result = null;
        });
        return;
      }
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final box = context.box;
    try {
      final raw = await box.call('diagnostics.routeMatch', {
        'target': target,
        'network': _network,
        if (port != null) 'port': port,
        if (_protocol.isNotEmpty) 'protocol': _protocol,
        if (_package.text.trim().isNotEmpty) 'package': _package.text.trim(),
        'resolveDns': _resolveDns,
      });
      if (!mounted) return;
      if (raw is Map) {
        setState(() {
          _result = json(raw);
          _busy = false;
        });
      } else {
        setState(() {
          _error = 'Unexpected route match response';
          _result = null;
          _busy = false;
        });
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message ?? error.code;
        _result = null;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _result = null;
        _busy = false;
      });
    }
  }

  String _formatSummary(Json result) {
    final lines = <String>[
      'Destination: ${result['destination'] ?? '—'}',
      'Network: ${(result['network'] ?? '').toString().toUpperCase()}',
      if ((result['protocol'] ?? '').toString().isNotEmpty) 'Protocol: ${result['protocol']}',
      if ((result['package'] ?? '').toString().isNotEmpty) 'Package: ${result['package']}',
      'Action: ${result['action'] ?? result['actionType'] ?? '—'}',
      if ((result['outbound'] ?? '').toString().isNotEmpty) 'Outbound: ${result['outbound']}',
    ];
    final chain = rows(result['outboundChain']);
    if (chain.isNotEmpty) {
      lines.add('Chain: ${chain.map((node) => '${node['tag']} (${node['type']})').join(' -> ')}');
    }
    final matchedIndex = (result['matchedIndex'] as num?)?.toInt() ?? -1;
    if (matchedIndex >= 0) {
      final ruleText = (result['matchedRule'] ?? '').toString();
      lines.add('Matched rule: #$matchedIndex${ruleText.isEmpty ? '' : ' $ruleText'}');
    } else {
      lines.add('Matched rule: Default');
    }
    final ips = (result['resolvedIps'] as List? ?? const []).map((e) => e.toString()).toList();
    if (ips.isNotEmpty) {
      lines.add('Resolved IPs: ${ips.join(', ')}');
    }
    final dnsError = (result['dnsError'] ?? '').toString();
    if (dnsError.isNotEmpty) {
      lines.add('DNS warning: $dnsError');
    }
    return lines.join('\n');
  }

  Future<void> _copySummary() async {
    final result = _result;
    if (result == null) return;
    final box = context.box;
    await Clipboard.setData(ClipboardData(text: _formatSummary(result)));
    if (mounted) box.messages.add(context.tr('Copied'));
  }

  String _actionLabel(BuildContext context, String actionType) => switch (actionType) {
    'route' => context.tr('Route'),
    'reject' => context.tr('Reject'),
    'hijack-dns' => 'Hijack DNS',
    'bypass' => context.tr('Bypass'),
    'default' => context.tr('Default'),
    _ => actionType.isEmpty ? '—' : actionType,
  };

  @override
  Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.state);
    final colors = context.colorScheme;
    final canRun = !_busy && !box.remote && box.running;
    final result = _result;
    final chain = result == null ? const <Json>[] : rows(result['outboundChain']);
    final steps = result == null ? const <Json>[] : rows(result['steps']);
    final resolvedIps = result == null
        ? const <String>[]
        : (result['resolvedIps'] as List? ?? const []).map((e) => e.toString()).toList();
    final dnsError = (result?['dnsError'] ?? '').toString();
    final matchedIndex = (result?['matchedIndex'] as num?)?.toInt() ?? -1;
    final totalRules = (result?['totalRules'] as num?)?.toInt() ?? 0;
    final durationMs = (result?['durationMs'] as num?)?.toInt() ?? 0;
    final actionType = (result?['actionType'] ?? '').toString();
    final outbound = (result?['outbound'] ?? '').toString();
    final outboundType = (result?['outboundType'] ?? '').toString();
    final matchedRule = (result?['matchedRule'] ?? '').toString();

    final dnsTarget = result == null
        ? ''
        : (result['domain'] ?? '').toString().trim().isNotEmpty
            ? (result['domain'] ?? '').toString().trim()
            : resolvedIps.isNotEmpty
                ? resolvedIps.first
                : DiagnosticTarget.splitHostPort((result['destination'] ?? '').toString()).$1;

    final resultPort = (result?['port'] as num?)?.toInt() ?? 0;

    return BoxPage(
      title: 'Route match test',
      actions: [
        if (dnsTarget.isNotEmpty) ...[
          IconButtonData(
            glyph: AppGlyphs.dns,
            tooltip: context.tr('DNS lookup'),
            onPressed: () => openPage(
              context,
              DnsLookupPage(
                initialDomain: dnsTarget,
                initialRecordType: DiagnosticTarget(host: dnsTarget).defaultDnsRecordType,
              ),
            ),
          ),
          IconButtonData(
            glyph: AppGlyphs.lock,
            tooltip: context.tr('Endpoint & TLS probe'),
            onPressed: () => openPage(
              context,
              EndpointProbePage(
                initialTarget: dnsTarget,
                initialPort: resultPort > 0 ? resultPort.toString() : '',
                initialOutbound: outbound,
              ),
            ),
          ),
        ],
        if (result != null)
          IconButtonData(
            glyph: AppGlyphs.copy,
            tooltip: context.tr('Copy summary'),
            onPressed: _copySummary,
          ),
      ],
      children: [
        if (box.remote || !box.running)
          Card(
            key: const ValueKey('route-match-unavailable'),
            shape: AppShape.xl,
            padding: const EdgeInsets.all(16),
            child: Text(
              context.tr(
                box.remote
                    ? 'Route match test is only available for the local service'
                    : 'Start the local service before testing route matching',
              ),
              style: context.listSubtitleStyle,
            ),
          ),
        generateSection(
          title: context.tr('Target'),
          items: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: BoxField(
                label: context.tr('Domain, IP, or URL'),
                child: TextField(
                  key: const ValueKey('route-match-target'),
                  controller: _target,
                  enabled: !_busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(hintText: 'example.com, 1.1.1.1, or https://...'),
                  onSubmitted: (_) {
                    if (canRun) _run();
                  },
                ),
              ),
            ),
            ListItem<String>.options(
              title: Text(context.tr('Network')),
              options: const ['tcp', 'udp'],
              value: _network,
              textBuilder: (value) => value.toUpperCase(),
              onChanged: (value) {
                if (!_busy) setState(() => _network = value);
              },
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: BoxField(
                label: context.tr('Port'),
                child: TextField(
                  key: const ValueKey('route-match-port'),
                  controller: _port,
                  enabled: !_busy,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    hintText: _network == 'udp' ? 'Auto (53)' : 'Auto (443)',
                  ),
                ),
              ),
            ),
            ListItem<String>.options(
              title: Text(context.tr('Protocol')),
              options: const ['', 'tls', 'http', 'quic', 'dns'],
              value: _protocol,
              textBuilder: (value) => value.isEmpty ? context.tr('Auto') : value.toUpperCase(),
              onChanged: (value) {
                if (!_busy) setState(() => _protocol = value);
              },
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: BoxField(
                label: context.tr('Package name'),
                child: TextField(
                  key: const ValueKey('route-match-package'),
                  controller: _package,
                  enabled: !_busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(hintText: 'com.example.app'),
                ),
              ),
            ),
            ListItem.toggle(
              title: Text(context.tr('Resolve DNS')),
              subtitle: Text(context.tr('Resolve domain via active DNS router to match IP and GeoIP rules')),
              value: _resolveDns,
              onChanged: _busy ? null : (value) => setState(() => _resolveDns = value),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: FilledButton(
            key: const ValueKey('route-match-run'),
            onPressed: canRun ? _run : null,
            child: Text(context.tr(_busy ? 'Testing' : 'Test route')),
          ),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Card(
            key: const ValueKey('route-match-error'),
            shape: AppShape.xl,
            padding: const EdgeInsets.all(16),
            child: Text(
              context.tr(_error!),
              style: context.listSubtitleStyle.copyWith(color: colors.error),
            ),
          ),
        if (result != null) ...[
          generateSection(
            title: context.tr('Match result'),
            items: [
              ListItem(
                key: const ValueKey('route-match-action'),
                title: Text(context.tr('Action')),
                subtitle: SelectableText(
                  '${_actionLabel(context, actionType)} (${result['action'] ?? actionType})',
                ),
              ),
              if (outbound.isNotEmpty)
                ListItem(
                  key: const ValueKey('route-match-outbound'),
                  title: Text(context.tr('Outbound')),
                  subtitle: SelectableText(
                    outboundType.isEmpty ? outbound : '$outbound ($outboundType)',
                  ),
                ),
              ListItem(
                key: const ValueKey('route-match-rule'),
                title: Text(context.tr('Matched rule')),
                subtitle: SelectableText(
                  matchedIndex >= 0
                      ? '#$matchedIndex${matchedRule.isEmpty ? '' : ' · $matchedRule'}'
                      : context.tr('Default'),
                  style: AppTextStyle.footnote.of(context).copyWith(fontFamily: 'JetBrainsMono'),
                ),
              ),
              ListItem(
                title: Text(context.tr('Destination')),
                subtitle: SelectableText(
                  '${result['destination'] ?? '—'} · ${(result['network'] ?? '').toString().toUpperCase()}'
                  '${(result['protocol'] ?? '').toString().isNotEmpty ? ' · ${result['protocol']}' : ''}',
                ),
              ),
              if (resolvedIps.isNotEmpty)
                ListItem(
                  key: const ValueKey('route-match-ips'),
                  title: Text(context.tr('Resolved IPs')),
                  subtitle: SelectableText(resolvedIps.join(', ')),
                ),
              if (dnsError.isNotEmpty)
                ListItem(
                  title: Text(context.tr('DNS lookup')),
                  subtitle: Text(
                    dnsError,
                    style: context.listSubtitleStyle.copyWith(color: colors.error),
                  ),
                ),
              ListItem(
                title: Text(context.tr('Rules evaluated')),
                subtitle: Text('$totalRules · ${durationMs < 1 ? '< 1' : '$durationMs'} ms'),
              ),
            ],
          ),
          if (chain.length > 1)
            generateSection(
              title: context.tr('Outbound chain'),
              items: [
                for (var i = 0; i < chain.length; i++)
                  ListItem(
                    key: ValueKey('route-match-chain-$i'),
                    title: Text('${i + 1}. ${chain[i]['tag'] ?? '—'}'),
                    subtitle: Text((chain[i]['type'] ?? '').toString()),
                  ),
              ],
            ),
          if (steps.isNotEmpty)
            generateSection(
              title: context.tr('Matched rule steps'),
              items: [
                for (var i = 0; i < steps.length; i++)
                  ListItem(
                    key: ValueKey('route-match-step-$i'),
                    title: Text(
                      '#${steps[i]['index']} · ${steps[i]['action'] ?? steps[i]['actionType'] ?? ''}',
                    ),
                    subtitle: Text(
                      (steps[i]['rule'] ?? '').toString().isEmpty
                          ? context.tr('Matches all traffic')
                          : (steps[i]['rule'] ?? '').toString(),
                      style: AppTextStyle.footnote.of(context).copyWith(fontFamily: 'JetBrainsMono'),
                    ),
                  ),
              ],
            ),
        ],
      ],
    );
  }
}
