import 'package:flutter/services.dart';

import '../common/diagnostic_target.dart';
import '../components/data_subscription.dart';
import '../widgets.dart';
import 'dns_lookup.dart';
import 'route_match.dart';

class EndpointProbePage extends StatefulWidget {
  const EndpointProbePage({
    super.key,
    this.initialTarget = '',
    this.initialPort = '',
    this.initialMode = 'auto',
    this.initialOutbound = '',
  });

  final String initialTarget;
  final String initialPort;
  final String initialMode;
  final String initialOutbound;

  @override
  State<EndpointProbePage> createState() => _EndpointProbePageState();
}

class _EndpointProbePageState extends State<EndpointProbePage> {
  static const _modes = ['auto', 'tcp', 'tls', 'http', 'https'];

  late final TextEditingController _target = TextEditingController(text: widget.initialTarget);
  late final TextEditingController _port = TextEditingController(text: widget.initialPort);
  late final TextEditingController _sni = TextEditingController();
  late String _mode = _modes.contains(widget.initialMode) ? widget.initialMode : 'auto';
  late String _outbound = widget.initialOutbound;
  bool _insecure = false;
  bool _busy = false;
  String? _error;
  Json? _result;

  @override
  void dispose() {
    _target.dispose();
    _port.dispose();
    _sni.dispose();
    super.dispose();
  }

  Future<void> _probe() async {
    final target = _target.text.trim();
    if (target.isEmpty) {
      setState(() {
        _error = 'Enter a host, host:port, or URL';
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
      final raw = await box.call('diagnostics.endpointProbe', {
        'target': target,
        'mode': _mode,
        'port': ?port,
        if (_sni.text.trim().isNotEmpty) 'sni': _sni.text.trim(),
        if (_outbound.isNotEmpty) 'outbound': _outbound,
        'insecure': _insecure,
      });
      if (!mounted) return;
      if (raw is Map) {
        setState(() {
          _result = json(raw);
          _busy = false;
        });
      } else {
        setState(() {
          _error = 'Unexpected endpoint probe response';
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

  String _formatReport(Json result) {
    final host = (result['host'] ?? '').toString();
    final port = (result['port'] as num?)?.toInt() ?? 0;
    final mode = (result['mode'] ?? '').toString().toUpperCase();
    final lines = <String>[
      'Endpoint: $host:$port ($mode)',
      'Status: ${result['success'] == true ? 'OK' : 'FAILED (${result['stage'] ?? 'probe'})'}',
      if ((result['error'] ?? '').toString().isNotEmpty) 'Error: ${result['error']}',
      if ((result['outbound'] ?? '').toString().isNotEmpty)
        'Outbound: ${result['outbound']}${(result['outboundType'] ?? '').toString().isEmpty ? '' : ' (${result['outboundType']})'}',
      if ((result['matchedRule'] ?? '').toString().isNotEmpty) 'Matched rule: ${result['matchedRule']}',
      if ((result['remoteAddr'] ?? '').toString().isNotEmpty) 'Remote address: ${result['remoteAddr']}',
      'Total: ${result['totalMs'] ?? 0} ms',
      if (result['dnsMs'] != null) 'DNS: ${result['dnsMs']} ms',
      if (result['tcpMs'] != null) 'TCP: ${result['tcpMs']} ms',
      if (result['tlsMs'] != null) 'TLS: ${result['tlsMs']} ms',
      if (result['httpMs'] != null) 'HTTP: ${result['httpMs']} ms',
      if ((result['tlsVersion'] ?? '').toString().isNotEmpty) 'TLS version: ${result['tlsVersion']}',
      if ((result['cipherSuite'] ?? '').toString().isNotEmpty) 'Cipher suite: ${result['cipherSuite']}',
      if ((result['alpn'] ?? '').toString().isNotEmpty) 'ALPN: ${result['alpn']}',
      if ((result['sni'] ?? '').toString().isNotEmpty) 'SNI: ${result['sni']}',
      if ((result['httpStatusText'] ?? '').toString().isNotEmpty)
        'HTTP: ${result['httpProtocol'] ?? 'HTTP'} ${result['httpStatusText']}',
    ];
    final cert = result['certificate'];
    if (cert is Map) {
      final c = json(cert);
      if ((c['subject'] ?? '').toString().isNotEmpty) lines.add('Cert subject: ${c['subject']}');
      if ((c['issuer'] ?? '').toString().isNotEmpty) lines.add('Cert issuer: ${c['issuer']}');
      if ((c['notBefore'] ?? '').toString().isNotEmpty) lines.add('Valid from: ${c['notBefore']}');
      if ((c['notAfter'] ?? '').toString().isNotEmpty) lines.add('Valid until: ${c['notAfter']}');
      final sans = (c['sans'] as List? ?? const []).map((e) => e.toString()).toList();
      if (sans.isNotEmpty) lines.add('SANs: ${sans.join(', ')}');
      if ((c['sha256'] ?? '').toString().isNotEmpty) lines.add('SHA-256: ${c['sha256']}');
    }
    return lines.join('\n');
  }

  Future<void> _copyReport() async {
    final result = _result;
    if (result == null) return;
    final box = context.box;
    await Clipboard.setData(ClipboardData(text: _formatReport(result)));
    if (mounted) box.messages.add(context.tr('Copied'));
  }

  String _modeLabel(BuildContext context, String mode) => switch (mode) {
    'auto' => context.tr('Auto'),
    'tcp' => 'TCP',
    'tls' => 'TLS',
    'http' => 'HTTP',
    'https' => 'HTTPS',
    _ => mode.toUpperCase(),
  };

  @override
  Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.diagnostics);
    final colors = context.colorScheme;
    final localRunning = !box.remote && box.running;
    final canRun = !_busy && localRunning;
    final outbounds = <String>{
      '',
      if (_outbound.isNotEmpty) _outbound,
      ...box.outbounds.map((o) => (o['tag'] ?? '').toString()).where((tag) => tag.isNotEmpty),
    }.toList();

    final result = _result;
    final success = result?['success'] == true;
    final cert = result?['certificate'] is Map ? json(result!['certificate'] as Map) : null;
    final sans = cert == null
        ? const <String>[]
        : (cert['sans'] as List? ?? const []).map((e) => e.toString()).toList();
    final resolvedIps = result == null
        ? const <String>[]
        : (result['resolvedIps'] as List? ?? const []).map((e) => e.toString()).toList();
    final host = (result?['host'] ?? '').toString();
    final port = (result?['port'] as num?)?.toInt() ?? 0;

    return BoxDataSubscription(
      data: BoxData.outbounds,
      child: BoxPage(
        title: 'Endpoint & TLS probe',
        actions: [
          if (host.isNotEmpty) ...[
            IconButtonData(
              glyph: AppGlyphs.target,
              tooltip: context.tr('Test route match'),
              onPressed: () => openPage(
                context,
                RouteMatchPage(
                  initialTarget: host,
                  initialPort: port > 0 ? port.toString() : '',
                ),
              ),
            ),
            IconButtonData(
              glyph: AppGlyphs.dns,
              tooltip: context.tr('DNS lookup'),
              onPressed: () => openPage(
                context,
                DnsLookupPage(
                  initialDomain: host,
                  initialRecordType: DiagnosticTarget(host: host).defaultDnsRecordType,
                ),
              ),
            ),
          ],
          if (result != null)
            IconButtonData(
              glyph: AppGlyphs.copy,
              tooltip: context.tr('Copy probe report'),
              onPressed: _copyReport,
            ),
        ],
        children: [
          if (!localRunning)
            Card(
              key: const ValueKey('endpoint-probe-unavailable'),
              shape: AppShape.xl,
              padding: const EdgeInsets.all(16),
              child: Text(
                context.tr(
                  box.remote
                      ? 'Endpoint probe is only available for the local service'
                      : 'Start the local service before probing endpoints',
                ),
                style: AppTextStyle.body.of(context).copyWith(color: colors.onSurfaceVariant),
              ),
            ),
          if (!localRunning) const SizedBox(height: 12),
          generateSection(
            items: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    BoxField(
                      label: context.tr('Target host or URL'),
                      child: TextField(
                        key: const ValueKey('endpoint-probe-target'),
                        controller: _target,
                        readOnly: _busy,
                        textInputAction: TextInputAction.search,
                        decoration: const InputDecoration(
                          hintText: 'https://example.com or 1.1.1.1:443',
                        ),
                        onSubmitted: (_) {
                          if (canRun) _probe();
                        },
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: BoxField(
                            label: context.tr('Port'),
                            child: TextField(
                              key: const ValueKey('endpoint-probe-port'),
                              controller: _port,
                              readOnly: _busy,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(hintText: 'Auto'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: BoxField(
                            label: 'SNI',
                            child: TextField(
                              key: const ValueKey('endpoint-probe-sni'),
                              controller: _sni,
                              readOnly: _busy,
                              decoration: const InputDecoration(hintText: 'Auto'),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              ListItem<String>.options(
                key: const ValueKey('endpoint-probe-mode'),
                title: Text(context.tr('Probe mode')),
                options: _modes,
                value: _mode,
                textBuilder: (value) => _modeLabel(context, value),
                onChanged: (value) {
                  if (!_busy) setState(() => _mode = value);
                },
              ),
              if (localRunning)
                ListItem<String>.options(
                  key: const ValueKey('endpoint-probe-outbound'),
                  title: Text(context.tr('Outbound')),
                  options: outbounds,
                  value: outbounds.contains(_outbound) ? _outbound : '',
                  textBuilder: (value) => value.isEmpty ? context.tr('Route rules (Auto)') : value,
                  onChanged: (value) {
                    if (!_busy) setState(() => _outbound = value);
                  },
                ),
              ListItem.toggle(
                key: const ValueKey('endpoint-probe-insecure'),
                title: Text(context.tr('Allow invalid TLS certificate')),
                subtitle: Text(context.tr('Inspect self-signed or mismatched certificates')),
                value: _insecure,
                onChanged: _busy ? null : (value) => setState(() => _insecure = value),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: FilledButton(
              key: const ValueKey('endpoint-probe-run'),
              onPressed: canRun ? _probe : null,
              child: Text(context.tr(_busy ? 'Probing…' : 'Probe endpoint')),
            ),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Card(
              key: const ValueKey('endpoint-probe-error'),
              shape: AppShape.xl,
              padding: const EdgeInsets.all(16),
              child: Text(
                context.tr(_error!),
                style: AppTextStyle.body.of(context).copyWith(color: colors.error),
              ),
            ),
          ],
          if (result != null) ...[
            const SizedBox(height: 12),
            Card(
              key: const ValueKey('endpoint-probe-summary'),
              shape: AppShape.xl,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '$host:$port',
                          style: AppTextStyle.headline.of(context, emphasized: true),
                        ),
                      ),
                      Text(
                        '${result['totalMs'] ?? 0} ms',
                        style: AppTextStyle.caption1.of(context).copyWith(color: colors.onSurfaceVariant),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _ProbeTag(
                        label: success
                            ? context.tr('Reachable')
                            : '${context.tr('Failed')} · ${(result['stage'] ?? 'probe').toString().toUpperCase()}',
                        color: success ? colors.primary : colors.error,
                      ),
                      _ProbeTag(
                        label: (result['mode'] ?? '').toString().toUpperCase(),
                        color: colors.secondary,
                      ),
                      if ((result['outbound'] ?? '').toString().isNotEmpty)
                        _ProbeTag(
                          label: (result['outbound'] ?? '').toString(),
                          color: colors.primary,
                        ),
                      if ((result['tlsVersion'] ?? '').toString().isNotEmpty)
                        _ProbeTag(
                          label: (result['tlsVersion'] ?? '').toString(),
                          color: result['verified'] == true ? colors.primary : colors.error,
                        ),
                      if ((result['httpStatus'] as num?) != null && (result['httpStatus'] as num) > 0)
                        _ProbeTag(
                          label: 'HTTP ${result['httpStatus']}',
                          color: colors.secondary,
                        ),
                    ],
                  ),
                  if ((result['error'] ?? '').toString().isNotEmpty) ...[
                    const SizedBox(height: 10),
                    SelectableText(
                      (result['error'] ?? '').toString(),
                      style: AppTextStyle.body.of(context).copyWith(
                        color: colors.error,
                        fontFamily: 'JetBrainsMono',
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            DetailRows({
              'Outbound': (result['outboundType'] ?? '').toString().isEmpty
                  ? (result['outbound'] ?? '—')
                  : '${result['outbound']} (${result['outboundType']})',
              if ((result['matchedRule'] ?? '').toString().isNotEmpty) 'Matched rule': result['matchedRule'],
              if ((result['remoteAddr'] ?? '').toString().isNotEmpty) 'Remote address': result['remoteAddr'],
              if (resolvedIps.isNotEmpty) 'Resolved IPs': resolvedIps.join(', '),
              if (result['dnsMs'] != null) 'DNS timing': '${result['dnsMs']} ms',
              if (result['tcpMs'] != null) 'TCP connect': '${result['tcpMs']} ms',
              if (result['tlsMs'] != null) 'TLS handshake': '${result['tlsMs']} ms',
              if (result['httpMs'] != null) 'HTTP response': '${result['httpMs']} ms',
              'Total duration': '${result['totalMs'] ?? 0} ms',
            }),
            if ((result['tlsVersion'] ?? '').toString().isNotEmpty || cert != null) ...[
              const SizedBox(height: 12),
              generateSection(
                title: context.tr('TLS & Certificate'),
                items: [
                  for (final entry in <String, dynamic>{
                    if ((result['tlsVersion'] ?? '').toString().isNotEmpty) 'TLS version': result['tlsVersion'],
                    if ((result['cipherSuite'] ?? '').toString().isNotEmpty) 'Cipher suite': result['cipherSuite'],
                    if ((result['alpn'] ?? '').toString().isNotEmpty) 'ALPN': result['alpn'],
                    if ((result['sni'] ?? '').toString().isNotEmpty) 'SNI': result['sni'],
                    'Certificate verification': result['verified'] == true
                        ? context.tr('Verified')
                        : context.tr('Skipped (insecure)'),
                    if (cert != null && (cert['commonName'] ?? '').toString().isNotEmpty)
                      'Common name': cert['commonName'],
                    if (cert != null && (cert['subject'] ?? '').toString().isNotEmpty)
                      'Subject': cert['subject'],
                    if (cert != null && (cert['issuer'] ?? '').toString().isNotEmpty)
                      'Issuer': cert['issuer'],
                    if (cert != null && (cert['notBefore'] ?? '').toString().isNotEmpty)
                      'Valid from': cert['notBefore'],
                    if (cert != null && (cert['notAfter'] ?? '').toString().isNotEmpty)
                      'Valid until': cert['notAfter'],
                    if (cert != null && (cert['chainLength'] as num?) != null)
                      'Chain length': '${cert['chainLength']}',
                    if (sans.isNotEmpty) 'SANs': sans.join(', '),
                    if (cert != null && (cert['sha256'] ?? '').toString().isNotEmpty)
                      'SHA-256': cert['sha256'],
                  }.entries)
                    ListItem(
                      title: Text(context.tr(entry.key)),
                      subtitle: SelectableText(entry.value?.toString() ?? '—'),
                    ),
                ],
              ),
            ],
            if ((result['httpStatus'] as num?) != null && (result['httpStatus'] as num) > 0) ...[
              const SizedBox(height: 12),
              generateSection(
                title: 'HTTP',
                items: [
                  for (final entry in <String, dynamic>{
                    'Status': result['httpStatusText'] ?? result['httpStatus'],
                    if ((result['httpProtocol'] ?? '').toString().isNotEmpty) 'Protocol': result['httpProtocol'],
                    if ((result['path'] ?? '').toString().isNotEmpty) 'Path': result['path'],
                    if ((result['httpServer'] ?? '').toString().isNotEmpty) 'Server': result['httpServer'],
                    if ((result['contentType'] ?? '').toString().isNotEmpty) 'Content-Type': result['contentType'],
                    if ((result['location'] ?? '').toString().isNotEmpty) 'Location': result['location'],
                  }.entries)
                    ListItem(
                      title: Text(context.tr(entry.key)),
                      subtitle: SelectableText(entry.value?.toString() ?? '—'),
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _ProbeTag extends StatelessWidget {
  const _ProbeTag({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      label,
      style: AppTextStyle.caption1.of(context, emphasized: true).copyWith(color: color),
    ),
  );
}
