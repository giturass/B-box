import '../components/data_subscription.dart';
import '../components/diagnostic_panel.dart';
import '../components/form.dart';
import '../components/record.dart';
import '../widgets.dart';
import 'dns_lookup.dart';
import 'endpoint_probe.dart';
import 'route_match.dart';

class NetworkDiagnosticsPage extends StatelessWidget {
  const NetworkDiagnosticsPage({super.key});

  @override
  Widget build(BuildContext context) => BoxPage(
    title: 'Network diagnostics',
    children: [
      generateSection(
        title: context.tr('Connection'),
        atTop: true,
        items: [
          ListItem.open(
            leading: const DiagnosticIconBadge(AppGlyphs.speed, tone: RecordTone.accent),
            title: Text(context.tr('Network quality')),
            widget: const DiagnosticsPage(quality: true),
          ),
          ListItem.open(
            leading: const DiagnosticIconBadge(AppGlyphs.proxies, tone: RecordTone.success),
            title: Text(context.tr('STUN test')),
            widget: const DiagnosticsPage(quality: false),
          ),
        ],
      ),
      generateSection(
        title: context.tr('Diagnostics'),
        items: [
          ListItem.open(
            leading: const DiagnosticIconBadge(AppGlyphs.target, tone: RecordTone.accent),
            title: Text(context.tr('Route match test')),
            widget: const RouteMatchPage(),
          ),
          ListItem.open(
            leading: const DiagnosticIconBadge(AppGlyphs.dns, tone: RecordTone.warning),
            title: Text(context.tr('DNS lookup')),
            widget: const DnsLookupPage(),
          ),
          ListItem.open(
            leading: const DiagnosticIconBadge(AppGlyphs.lock, tone: RecordTone.success),
            title: Text(context.tr('Endpoint & TLS probe')),
            widget: const EndpointProbePage(),
          ),
        ],
      ),
    ],
  );
}

class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({super.key, required this.quality});
  final bool quality;

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  TextEditingController? _address;
  BoxController? _box;
  String _outbound = '';
  bool _serial = false, _http3 = false, _asking = false;
  int _seconds = 30;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _box ??= context.box;
    final state = widget.quality ? _box!.quality : _box!.stun;
    _address ??= TextEditingController(
      text: state[widget.quality ? 'configURL' : 'server'] as String? ?? '',
    );
  }

  @override
  void dispose() {
    _address?.dispose();
    _box?.act(widget.quality ? 'quality.stop' : 'stun.stop');
    super.dispose();
  }

  Future<void> _start() async {
    final box = context.box;
    await box.act(widget.quality ? 'quality.start' : 'stun.start', {
      if (widget.quality) 'url': _address!.text.trim() else 'server': _address!.text.trim(),
      'outbound': _outbound,
      'serial': _serial,
      'http3': _http3,
      'seconds': _seconds,
    });
  }

  Future<void> _metered() async {
    if (_asking) return;
    _asking = true;
    final result = await confirm(
      context,
      'Network quality',
      message: 'This test transfers data on a metered network. Continue?',
      action: 'Start',
    );
    await _box!.act(result ? 'quality.confirm' : 'quality.dismiss');
    _asking = false;
  }

  @override
  Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.diagnostics);
    final state = widget.quality ? box.quality : box.stun;
    final running = state['isRunning'] == true;
    if (widget.quality && state['showMeteredWarning'] == true && !_asking) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _metered();
      });
    }
    final outbounds = <String>{'', ...box.outbounds.map((o) => o['tag'].toString())}.toList();
    final phase = state['phase'] as num? ?? -1;

    return BoxDataSubscription(
      data: BoxData.outbounds,
      child: BoxPage(
        title: widget.quality ? 'Network quality' : 'STUN test',
        loading: running,
        children: [
          generateSection(
            atTop: true,
            items: [
              AbsorbPointer(
                absorbing: running,
                child: FormRow(
                  title: context.tr(widget.quality ? 'URL' : 'Address'),
                  trailing: FormRowTextField(
                    controller: _address,
                    autocorrect: false,
                    enableSuggestions: false,
                  ),
                ),
              ),
              if (box.running)
                ListItem.options(
                  title: Text(context.tr('Outbound')),
                  options: outbounds,
                  value: outbounds.contains(_outbound) ? _outbound : '',
                  textBuilder: (value) => value.isEmpty ? context.tr('Default') : value,
                  onChanged: (value) {
                    if (!running) setState(() => _outbound = value);
                  },
                ),
              if (widget.quality) ...[
                ListItem.toggle(
                  title: Text(context.tr('Serial test')),
                  value: _serial,
                  onChanged: running ? null : (value) => setState(() => _serial = value),
                ),
                ListItem.toggle(
                  title: const Text('HTTP/3'),
                  value: _http3,
                  onChanged: running ? null : (value) => setState(() => _http3 = value),
                ),
                ListItem<int>.options(
                  title: Text(context.tr('Duration')),
                  options: const [30, 60],
                  value: _seconds,
                  textBuilder: (value) => '$value s',
                  onChanged: (value) {
                    if (!running) setState(() => _seconds = value);
                  },
                ),
              ],
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: DiagnosticRunButton(
              label: context.tr(running ? 'Stop' : 'Start'),
              busy: running,
              stop: running,
              onPressed: running
                  ? () => box.act(widget.quality ? 'quality.stop' : 'stun.stop')
                  : _start,
            ),
          ),
          if (phase >= 0)
            widget.quality ? _buildQualityResult(context, state, running) : _buildStunResult(context, state, running),
        ],
      ),
    );
  }

  Widget _buildQualityResult(BuildContext context, Json state, bool running) {
    final downMbps = ((state['downloadCapacity'] as num? ?? 0) / 1000000).toStringAsFixed(2);
    final upMbps = ((state['uploadCapacity'] as num? ?? 0) / 1000000).toStringAsFixed(2);
    final latency = '${state['idleLatencyMs'] ?? 0} ms';
    return BoxPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          PanelTitle(
            'Result',
            AppGlyphs.speed,
            trailing: RecordLabel(
              label: context.tr(running ? 'Running' : 'Done'),
              tone: running ? RecordTone.accent : RecordTone.success,
            ),
          ),
          DiagnosticMetricGrid(
            tiles: [
              DiagnosticMetricTile(
                label: context.tr('Download'),
                value: '$downMbps Mbps',
                tone: RecordTone.accent,
              ),
              DiagnosticMetricTile(
                label: context.tr('Upload'),
                value: '$upMbps Mbps',
                tone: RecordTone.success,
              ),
              DiagnosticMetricTile(
                label: context.tr('Latency'),
                value: latency,
              ),
              DiagnosticMetricTile(
                label: context.tr('Download RPM'),
                value: (state['downloadRPM'] ?? '—').toString(),
              ),
              DiagnosticMetricTile(
                label: context.tr('Upload RPM'),
                value: (state['uploadRPM'] ?? '—').toString(),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStunResult(BuildContext context, Json state, bool running) {
    final externalAddr = (state['externalAddr'] ?? '—').toString();
    final latency = '${state['latencyMs'] ?? 0} ms';
    return BoxPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          PanelTitle(
            'Result',
            AppGlyphs.proxies,
            trailing: RecordLabel(
              label: running ? context.tr('Running') : latency,
              tone: running ? RecordTone.accent : RecordTone.success,
            ),
          ),
          DiagnosticMetricTile(
            label: context.tr('Address'),
            value: externalAddr,
            monospace: true,
            copyable: true,
          ),
          DiagnosticMetricGrid(
            tiles: [
              DiagnosticMetricTile(
                label: context.tr('Latency'),
                value: latency,
              ),
              if (state['natTypeSupported'] == true) ...[
                DiagnosticMetricTile(
                  label: context.tr('NAT mapping'),
                  value: (state['mapping'] ?? '—').toString(),
                ),
                DiagnosticMetricTile(
                  label: context.tr('NAT filtering'),
                  value: (state['filtering'] ?? '—').toString(),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
