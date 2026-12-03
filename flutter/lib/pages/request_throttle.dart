import 'package:flutter/services.dart' show FilteringTextInputFormatter, SmartDashesType, SmartQuotesType;

import '../widgets.dart';
import '../components/form.dart';

const _monospace = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.6);
const _localOnly = 'HTTP debugging is only available for the local service';
const _maxThrottleKBps = 1000000;
const _maxThrottleLatencyMs = 30000;

class ThrottlePreset {
  const ThrottlePreset({
    required this.id,
    required this.label,
    required this.downloadKBps,
    required this.uploadKBps,
    required this.latencyMs,
  });

  final String id;
  final String label;
  final int downloadKBps;
  final int uploadKBps;
  final int latencyMs;
}

const throttlePresets = [
  ThrottlePreset(id: 'slow_3g', label: 'Slow 3G', downloadKBps: 50, uploadKBps: 25, latencyMs: 400),
  ThrottlePreset(id: 'fast_3g', label: 'Fast 3G', downloadKBps: 180, uploadKBps: 80, latencyMs: 150),
  ThrottlePreset(id: '4g', label: '4G', downloadKBps: 1500, uploadKBps: 750, latencyMs: 40),
  ThrottlePreset(id: 'high_latency', label: 'High Latency', downloadKBps: 0, uploadKBps: 0, latencyMs: 800),
];

String formatThrottleSummary(
  BuildContext context, {
  required int downloadKBps,
  required int uploadKBps,
  required int latencyMs,
}) {
  final parts = <String>[
    if (downloadKBps > 0) '↓ $downloadKBps KB/s',
    if (uploadKBps > 0) '↑ $uploadKBps KB/s',
    if (latencyMs > 0) '$latencyMs ms',
  ];
  return parts.isEmpty ? context.tr('No limits set') : parts.join(' · ');
}

/// Process-wide weak-network simulation (bandwidth caps and added RTT latency).
class RequestThrottlePage extends StatefulWidget {
  const RequestThrottlePage({super.key, this.initial});
  final Json? initial;

  @override
  State<RequestThrottlePage> createState() => _RequestThrottlePageState();
}

class _RequestThrottlePageState extends State<RequestThrottlePage> {
  final _download = TextEditingController();
  final _upload = TextEditingController();
  final _latency = TextEditingController();
  final _hosts = TextEditingController();

  bool _loaded = false;
  bool _saving = false;
  bool _enabled = false;
  String _preset = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initial != null) {
      _applyConfig(widget.initial!);
      _loaded = true;
    } else {
      Future<void>.microtask(_load);
    }
  }

  @override
  void dispose() {
    _download.dispose();
    _upload.dispose();
    _latency.dispose();
    _hosts.dispose();
    super.dispose();
  }

  void _applyConfig(Json config) {
    _enabled = config['enabled'] == true;
    final download = (config['downloadKBps'] as num? ?? 0).toInt();
    final upload = (config['uploadKBps'] as num? ?? 0).toInt();
    final latency = (config['latencyMs'] as num? ?? 0).toInt();
    _download.text = download == 0 ? '' : '$download';
    _upload.text = upload == 0 ? '' : '$upload';
    _latency.text = latency == 0 ? '' : '$latency';
    final hosts = (config['hosts'] as List? ?? const []).map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
    _hosts.text = hosts.join('\n');
    final savedPreset = config['preset'] as String? ?? '';
    _preset = savedPreset.isNotEmpty ? savedPreset : _detectPreset(download, upload, latency);
  }

  Future<void> _load() async {
    if (!mounted) return;
    final box = context.box;
    if (box.remote) {
      setState(() => _loaded = true);
      return;
    }
    try {
      final config = json(await box.call('capture.throttle'));
      if (!mounted) return;
      setState(() {
        _applyConfig(config);
        _loaded = true;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _error = BoxController.describe(error);
      });
    }
  }

  int? _parseNonNegativeInt(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 0;
    final value = int.tryParse(trimmed);
    if (value == null || value < 0) return null;
    return value;
  }

  String _detectPreset(int download, int upload, int latency) {
    for (final preset in throttlePresets) {
      if (preset.downloadKBps == download && preset.uploadKBps == upload && preset.latencyMs == latency) {
        return preset.id;
      }
    }
    if (download == 0 && upload == 0 && latency == 0) return '';
    return 'custom';
  }

  void _syncPreset() {
    final download = _parseNonNegativeInt(_download.text) ?? -1;
    final upload = _parseNonNegativeInt(_upload.text) ?? -1;
    final latency = _parseNonNegativeInt(_latency.text) ?? -1;
    final next = download < 0 || upload < 0 || latency < 0 ? 'custom' : _detectPreset(download, upload, latency);
    if (next != _preset || _error != null) {
      setState(() {
        _preset = next;
        _error = null;
      });
    }
  }

  void _selectPreset(ThrottlePreset preset) {
    if (_saving) return;
    setState(() {
      _preset = preset.id;
      _download.text = preset.downloadKBps == 0 ? '' : '${preset.downloadKBps}';
      _upload.text = preset.uploadKBps == 0 ? '' : '${preset.uploadKBps}';
      _latency.text = preset.latencyMs == 0 ? '' : '${preset.latencyMs}';
      _error = null;
    });
  }

  Future<void> _save() async {
    final box = context.box;
    if (_saving || !_loaded || box.remote) return;
    final download = _parseNonNegativeInt(_download.text);
    final upload = _parseNonNegativeInt(_upload.text);
    final latency = _parseNonNegativeInt(_latency.text);
    if (download == null || download > _maxThrottleKBps) {
      setState(() => _error = context.tr('Enter a download limit between 0 and 1000000 KB/s'));
      return;
    }
    if (upload == null || upload > _maxThrottleKBps) {
      setState(() => _error = context.tr('Enter an upload limit between 0 and 1000000 KB/s'));
      return;
    }
    if (latency == null || latency > _maxThrottleLatencyMs) {
      setState(() => _error = context.tr('Enter a latency between 0 and 30000 ms'));
      return;
    }
    final hosts = _hosts.text
        .split(RegExp(r'[\r\n,]+'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    final preset = _detectPreset(download, upload, latency);
    final session = box.sessionRevision;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await box.call('capture.throttle.set', {
        'config': {
          'enabled': _enabled,
          'preset': preset,
          'downloadKBps': download,
          'uploadKBps': upload,
          'latencyMs': latency,
          'hosts': hosts,
        },
      });
      if (!mounted) return;
      if (session == box.sessionRevision && !box.remote) {
        box.messages.add(context.tr(_enabled ? 'Network throttling enabled' : 'Network throttling saved'));
      }
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = BoxController.describe(error);
      });
    }
  }

  Widget _presetChip(BuildContext context, ThrottlePreset preset) {
    final colors = context.colorScheme;
    final selected = _preset == preset.id;
    return Semantics(
      selected: selected,
      button: true,
      child: PressSurface(
        key: ValueKey('throttle-preset-${preset.id}'),
        shape: AppShape.full,
        fill: selected ? colors.primary : context.raisedSurfaceLevel.colorOf(colors),
        onPressed: () => _selectPreset(preset),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Text(
            context.tr(preset.label),
            style: context.listSubtitleStyle.copyWith(
              color: selected ? colors.onPrimary : colors.onSurface,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.connections);
    if (box.remote) {
      return const BoxPage(title: 'Network throttling', children: [EmptyState(_localOnly)]);
    }
    if (!_loaded) {
      return const BoxPage(title: 'Network throttling', children: [Center(child: ActivityIndicator())]);
    }
    return FormPage(
      title: 'Network throttling',
      saving: _saving,
      error: _error,
      onSave: _save,
      children: [
        generateSection(
          items: [
            ListItem.toggle(
              key: const ValueKey('throttle-enabled'),
              title: Text(context.tr('Enable network throttling')),
              subtitle: Text(context.tr(_enabled
                  ? 'Routed connections follow these limits'
                  : 'Routed connections run at full speed')),
              value: _enabled,
              onChanged: (value) => setState(() {
                _enabled = value;
                _error = null;
              }),
            ),
          ],
          footer: context.tr(
            'Applies to new routed TCP connections. Turning this off wakes waiting transfers immediately. '
            'Settings are saved disabled across restarts.',
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
          child: Text(context.tr('Presets'), style: context.listSubtitleStyle),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final preset in throttlePresets) _presetChip(context, preset),
            ],
          ),
        ),
        generateSection(
          title: context.tr('Limits'),
          items: [
            FormRow(
              title: context.tr('Download (KB/s)'),
              trailing: FormRowTextField(
                key: const ValueKey('throttle-download'),
                controller: _download,
                hintText: context.tr('0 = unlimited'),
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: (_) => _syncPreset(),
              ),
            ),
            FormRow(
              title: context.tr('Upload (KB/s)'),
              trailing: FormRowTextField(
                key: const ValueKey('throttle-upload'),
                controller: _upload,
                hintText: context.tr('0 = unlimited'),
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: (_) => _syncPreset(),
              ),
            ),
            FormRow(
              title: context.tr('Latency (ms)'),
              trailing: FormRowTextField(
                key: const ValueKey('throttle-latency'),
                controller: _latency,
                hintText: '0',
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: (_) => _syncPreset(),
              ),
            ),
          ],
          footer: context.tr('Set 0 for no limit on download, upload, or added round-trip latency.'),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: BoxField(
            label: context.tr('Target hosts (optional)'),
            borderRadius: AppRadius.md,
            child: TextField(
              key: const ValueKey('throttle-hosts'),
              controller: _hosts,
              minLines: 3,
              maxLines: 6,
              keyboardType: TextInputType.multiline,
              autocorrect: false,
              enableSuggestions: false,
              smartDashesType: SmartDashesType.disabled,
              smartQuotesType: SmartQuotesType.disabled,
              style: _monospace,
              decoration: InputDecoration(
                hintText: context.tr('Leave empty for all hosts, one per line\n*.example.com'),
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
            ),
          ),
        ),
      ],
    );
  }
}
