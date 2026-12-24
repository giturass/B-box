import 'package:flutter/services.dart';

import '../common/diagnostic_target.dart';
import '../components/data_subscription.dart';
import '../components/diagnostic_panel.dart';
import '../components/form.dart';
import '../components/record.dart';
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
    final httpStatus = (result?['httpStatus'] as num?)?.toInt() ?? 0;

    final timingStages = result == null
        ? const <DiagnosticTimingStage>[]
        : [
            if (result['dnsMs'] != null)
              DiagnosticTimingStage(
                label: 'DNS',
                ms: (result['dnsMs'] as num).toInt(),
                color: colors.tertiary,
              ),
            if (result['tcpMs'] != null)
              DiagnosticTimingStage(
                label: 'TCP',
                ms: (result['tcpMs'] as num).toInt(),
                color: colors.primary,
              ),
            if (result['tlsMs'] != null)
              DiagnosticTimingStage(
                label: 'TLS',
                ms: (result['tlsMs'] as num).toInt(),
                color: colors.success,
              ),
            if (result['httpMs'] != null)
              DiagnosticTimingStage(
                label: 'HTTP',
                ms: (result['httpMs'] as num).toInt(),
                color: colors.warning,
              ),
          ];

    return BoxDataSubscription(
      data: BoxData.outbounds,
      child: BoxPage(
        title: 'Endpoint & TLS probe',
        loading: _busy,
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
          if (!localRunning) ...[
            DiagnosticBanner(
              key: const ValueKey('endpoint-probe-unavailable'),
              tone: RecordTone.warning,
              glyph: AppGlyphs.info,
              message: context.tr(
                box.remote
                    ? 'Endpoint probe is only available for the local service'
                    : 'Start the local service before probing endpoints',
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
                    key: const ValueKey('endpoint-probe-target'),
                    controller: _target,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.search,
                    hintText: 'https://example.com',
                    onFieldSubmitted: (_) {
                      if (canRun) _probe();
                    },
                  ),
                ),
              ),
              AbsorbPointer(
                absorbing: _busy,
                child: FormRow(
                  title: context.tr('Port'),
                  trailing: FormRowTextField(
                    key: const ValueKey('endpoint-probe-port'),
                    controller: _port,
                    keyboardType: TextInputType.number,
                    hintText: context.tr('Auto'),
                  ),
                ),
              ),
              AbsorbPointer(
                absorbing: _busy,
                child: FormRow(
                  title: 'SNI',
                  trailing: FormRowTextField(
                    key: const ValueKey('endpoint-probe-sni'),
                    controller: _sni,
                    autocorrect: false,
                    enableSuggestions: false,
                    hintText: context.tr('Auto'),
                  ),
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
                value: _insecure,
                onChanged: _busy ? null : (value) => setState(() => _insecure = value),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: DiagnosticRunButton(
              key: const ValueKey('endpoint-probe-run'),
              label: context.tr(_busy ? 'Probing…' : 'Probe endpoint'),
              busy: _busy,
              onPressed: canRun ? _probe : null,
            ),
          ),
          if (_error != null)
            DiagnosticBanner(
              key: const ValueKey('endpoint-probe-error'),
              tone: RecordTone.error,
              glyph: AppGlyphs.error,
              message: context.tr(_error!),
            ),
          if (result != null) ...[
            BoxPanel(
              key: const ValueKey('endpoint-probe-summary'),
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
                          '$host:$port',
                          style: AppTextStyle.headline.of(context, emphasized: true).toJetBrainsMono,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        '${result['totalMs'] ?? 0} ms',
                        style: AppTextStyle.subheadline.of(context, emphasized: true).toTabular.copyWith(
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
                        label: success
                            ? context.tr('Reachable')
                            : '${context.tr('Failed')} · ${(result['stage'] ?? 'probe').toString().toUpperCase()}',
                        tone: success ? RecordTone.success : RecordTone.error,
                      ),
                      RecordLabel(
                        label: (result['mode'] ?? '').toString().toUpperCase(),
                        tone: RecordTone.neutral,
                      ),
                      if ((result['outbound'] ?? '').toString().isNotEmpty)
                        RecordLabel(
                          label: (result['outbound'] ?? '').toString(),
                          tone: RecordTone.accent,
                        ),
                      if ((result['tlsVersion'] ?? '').toString().isNotEmpty)
                        RecordLabel(
                          label: (result['tlsVersion'] ?? '').toString(),
                          tone: result['verified'] == true ? RecordTone.success : RecordTone.warning,
                        ),
                      if (httpStatus > 0)
                        RecordLabel(
                          label: 'HTTP $httpStatus',
                          tone: httpStatusTone(httpStatus),
                        ),
                    ],
                  ),
                  if (timingStages.isNotEmpty)
                    DiagnosticTimingBar(stages: timingStages),
                  if ((result['error'] ?? '').toString().isNotEmpty)
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: ShapeDecoration(
                        color: colors.errorContainer,
                        shape: AppShape.lg,
                      ),
                      child: SelectableText(
                        (result['error'] ?? '').toString(),
                        style: AppTextStyle.footnote.of(context).toJetBrainsMono.copyWith(
                          color: colors.onErrorContainer,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            generateSection(
              title: context.tr('Connection'),
              items: [
                DetailRow.text(
                  title: context.tr('Outbound'),
                  value: (result['outboundType'] ?? '').toString().isEmpty
                      ? (result['outbound'] ?? '—').toString()
                      : '${result['outbound']} (${result['outboundType']})',
                ),
                if ((result['matchedRule'] ?? '').toString().isNotEmpty)
                  DetailRow.text(
                    title: context.tr('Matched rule'),
                    value: (result['matchedRule'] ?? '').toString(),
                    stacked: true,
                    monospace: true,
                  ),
                if ((result['remoteAddr'] ?? '').toString().isNotEmpty)
                  DetailRow.text(
                    title: context.tr('Remote address'),
                    value: (result['remoteAddr'] ?? '').toString(),
                    monospace: true,
                  ),
                if (resolvedIps.isNotEmpty)
                  DetailRow.text(
                    title: context.tr('Resolved IPs'),
                    value: resolvedIps.join(', '),
                    stacked: resolvedIps.length > 1,
                    monospace: true,
                  ),
                DetailRow.text(
                  title: context.tr('Total duration'),
                  value: '${result['totalMs'] ?? 0} ms',
                ),
              ],
            ),
            if ((result['tlsVersion'] ?? '').toString().isNotEmpty || cert != null)
              generateSection(
                title: context.tr('TLS & Certificate'),
                items: [
                  if ((result['tlsVersion'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: context.tr('TLS version'),
                      value: (result['tlsVersion'] ?? '').toString(),
                    ),
                  if ((result['cipherSuite'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: context.tr('Cipher suite'),
                      value: (result['cipherSuite'] ?? '').toString(),
                      stacked: true,
                      monospace: true,
                    ),
                  if ((result['alpn'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: 'ALPN',
                      value: (result['alpn'] ?? '').toString(),
                      monospace: true,
                    ),
                  if ((result['sni'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: 'SNI',
                      value: (result['sni'] ?? '').toString(),
                      monospace: true,
                    ),
                  DetailRow.text(
                    title: context.tr('Certificate verification'),
                    value: result['verified'] == true
                        ? context.tr('Verified')
                        : context.tr('Skipped (insecure)'),
                  ),
                  if (cert != null && (cert['commonName'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: context.tr('Common name'),
                      value: (cert['commonName'] ?? '').toString(),
                      monospace: true,
                    ),
                  if (cert != null && (cert['subject'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: context.tr('Subject'),
                      value: (cert['subject'] ?? '').toString(),
                      stacked: true,
                      monospace: true,
                    ),
                  if (cert != null && (cert['issuer'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: context.tr('Issuer'),
                      value: (cert['issuer'] ?? '').toString(),
                      stacked: true,
                      monospace: true,
                    ),
                  if (cert != null && (cert['notBefore'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: context.tr('Valid from'),
                      value: (cert['notBefore'] ?? '').toString(),
                      monospace: true,
                    ),
                  if (cert != null && (cert['notAfter'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: context.tr('Valid until'),
                      value: (cert['notAfter'] ?? '').toString(),
                      monospace: true,
                    ),
                  if (cert != null && (cert['chainLength'] as num?) != null)
                    DetailRow.text(
                      title: context.tr('Chain length'),
                      value: '${cert['chainLength']}',
                    ),
                  if (sans.isNotEmpty)
                    DetailRow.text(
                      title: context.tr('SANs'),
                      value: sans.join(', '),
                      stacked: true,
                      monospace: true,
                    ),
                  if (cert != null && (cert['sha256'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: 'SHA-256',
                      value: (cert['sha256'] ?? '').toString(),
                      stacked: true,
                      monospace: true,
                    ),
                ],
              ),
            if (httpStatus > 0)
              generateSection(
                title: 'HTTP',
                items: [
                  DetailRow.text(
                    title: context.tr('Status'),
                    value: (result['httpStatusText'] ?? httpStatus).toString(),
                  ),
                  if ((result['httpProtocol'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: context.tr('Protocol'),
                      value: (result['httpProtocol'] ?? '').toString(),
                    ),
                  if ((result['path'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: context.tr('Path'),
                      value: (result['path'] ?? '').toString(),
                      monospace: true,
                    ),
                  if ((result['httpServer'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: context.tr('Server'),
                      value: (result['httpServer'] ?? '').toString(),
                    ),
                  if ((result['contentType'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: 'Content-Type',
                      value: (result['contentType'] ?? '').toString(),
                      monospace: true,
                    ),
                  if ((result['location'] ?? '').toString().isNotEmpty)
                    DetailRow.text(
                      title: context.tr('Location'),
                      value: (result['location'] ?? '').toString(),
                      stacked: true,
                      monospace: true,
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }
}
