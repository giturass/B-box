import 'package:flutter/services.dart';

import '../common/diagnostic_target.dart';
import '../components/diagnostic_panel.dart';
import '../components/form.dart';
import '../components/record.dart';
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
        'port': ?port,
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

  RecordTone _actionTone(String actionType) => switch (actionType) {
    'route' => RecordTone.success,
    'reject' => RecordTone.error,
    'hijack-dns' || 'bypass' => RecordTone.warning,
    _ => RecordTone.neutral,
  };

  @override
  Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.state);
    final colors = context.colorScheme;
    final localRunning = !box.remote && box.running;
    final canRun = !_busy && localRunning;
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
      loading: _busy,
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
        if (!localRunning) ...[
          DiagnosticBanner(
            key: const ValueKey('route-match-unavailable'),
            tone: RecordTone.warning,
            glyph: AppGlyphs.info,
            message: context.tr(
              box.remote
                  ? 'Route match test is only available for the local service'
                  : 'Start the local service before testing route matching',
            ),
          ),
          const SizedBox(height: 12),
        ],
        generateSection(
          title: context.tr('Target'),
          atTop: localRunning,
          items: [
            AbsorbPointer(
              absorbing: _busy,
              child: FormRow(
                title: context.tr('Target'),
                trailing: FormRowTextField(
                  key: const ValueKey('route-match-target'),
                  controller: _target,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.search,
                  hintText: 'example.com',
                  onFieldSubmitted: (_) {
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
            AbsorbPointer(
              absorbing: _busy,
              child: FormRow(
                title: context.tr('Port'),
                trailing: FormRowTextField(
                  key: const ValueKey('route-match-port'),
                  controller: _port,
                  keyboardType: TextInputType.number,
                  hintText: _network == 'udp' ? '53' : '443',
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
            AbsorbPointer(
              absorbing: _busy,
              child: FormRow(
                title: context.tr('Package name'),
                trailing: FormRowTextField(
                  key: const ValueKey('route-match-package'),
                  controller: _package,
                  autocorrect: false,
                  enableSuggestions: false,
                  hintText: 'com.example.app',
                ),
              ),
            ),
            ListItem.toggle(
              title: Text(context.tr('Resolve DNS')),
              value: _resolveDns,
              onChanged: _busy ? null : (value) => setState(() => _resolveDns = value),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: DiagnosticRunButton(
            key: const ValueKey('route-match-run'),
            label: context.tr(_busy ? 'Testing' : 'Test route'),
            busy: _busy,
            onPressed: canRun ? _run : null,
          ),
        ),
        if (_error != null)
          DiagnosticBanner(
            key: const ValueKey('route-match-error'),
            tone: RecordTone.error,
            glyph: AppGlyphs.error,
            message: context.tr(_error!),
          ),
        if (result != null) ...[
          BoxPanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  spacing: 12,
                  children: [
                    Expanded(
                      child: Text(
                        (result['destination'] ?? '—').toString(),
                        style: AppTextStyle.headline.of(context, emphasized: true).toJetBrainsMono,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      '${durationMs < 1 ? '< 1' : '$durationMs'} ms',
                      style: AppTextStyle.footnote.of(context).toTabular.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    RecordLabel(
                      label: _actionLabel(context, actionType),
                      tone: _actionTone(actionType),
                    ),
                    if (outbound.isNotEmpty)
                      RecordLabel(
                        label: outbound,
                        tone: RecordTone.accent,
                      ),
                    if ((result['network'] ?? '').toString().isNotEmpty)
                      RecordLabel(
                        label: (result['network'] ?? '').toString().toUpperCase(),
                        tone: RecordTone.neutral,
                      ),
                    if ((result['protocol'] ?? '').toString().isNotEmpty)
                      RecordLabel(
                        label: (result['protocol'] ?? '').toString().toUpperCase(),
                        tone: RecordTone.neutral,
                      ),
                  ],
                ),
              ],
            ),
          ),
          generateSection(
            title: context.tr('Match result'),
            items: [
              DetailRow.text(
                key: const ValueKey('route-match-action'),
                title: context.tr('Action'),
                value: '${_actionLabel(context, actionType)} (${result['action'] ?? actionType})',
              ),
              if (outbound.isNotEmpty)
                DetailRow.text(
                  key: const ValueKey('route-match-outbound'),
                  title: context.tr('Outbound'),
                  value: outboundType.isEmpty ? outbound : '$outbound ($outboundType)',
                ),
              DetailRow.text(
                key: const ValueKey('route-match-rule'),
                title: context.tr('Matched rule'),
                value: matchedIndex >= 0
                    ? '#$matchedIndex${matchedRule.isEmpty ? '' : ' · $matchedRule'}'
                    : context.tr('Default'),
                stacked: matchedRule.isNotEmpty,
                monospace: true,
              ),
              if (resolvedIps.isNotEmpty)
                DetailRow.text(
                  key: const ValueKey('route-match-ips'),
                  title: context.tr('Resolved IPs'),
                  value: resolvedIps.join(', '),
                  stacked: resolvedIps.length > 1,
                  monospace: true,
                ),
              if (dnsError.isNotEmpty)
                DetailRow(
                  title: context.tr('DNS lookup'),
                  stacked: true,
                  value: Text(dnsError, style: TextStyle(color: colors.error)),
                ),
              DetailRow.text(
                title: context.tr('Rules evaluated'),
                value: '$totalRules · ${durationMs < 1 ? '< 1' : '$durationMs'} ms',
              ),
            ],
          ),
          if (chain.length > 1)
            generateSection(
              title: context.tr('Outbound chain'),
              items: [
                for (var i = 0; i < chain.length; i++)
                  DecorationListItem(
                    key: ValueKey('route-match-chain-$i'),
                    title: Text(
                      '${i + 1}. ${chain[i]['tag'] ?? '—'}',
                      style: AppTextStyle.body.of(context, emphasized: i == chain.length - 1),
                    ),
                    trailing: RecordLabel(
                      label: (chain[i]['type'] ?? '').toString(),
                      tone: i == chain.length - 1 ? RecordTone.success : RecordTone.neutral,
                    ),
                  ),
              ],
            ),
          if (steps.isNotEmpty)
            generateSection(
              title: context.tr('Matched rule steps'),
              items: [
                for (var i = 0; i < steps.length; i++)
                  DecorationListItem(
                    key: ValueKey('route-match-step-$i'),
                    title: Text(
                      '#${steps[i]['index']} · ${steps[i]['action'] ?? steps[i]['actionType'] ?? ''}',
                      style: AppTextStyle.subheadline.of(context, emphasized: steps[i]['final'] == true),
                    ),
                    subtitle: Text(
                      (steps[i]['rule'] ?? '').toString().isEmpty
                          ? context.tr('Matches all traffic')
                          : (steps[i]['rule'] ?? '').toString(),
                      style: AppTextStyle.footnote.of(context).toJetBrainsMono.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ],
    );
  }
}
