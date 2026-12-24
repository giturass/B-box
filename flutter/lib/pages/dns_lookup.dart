import 'package:flutter/services.dart';

import '../components/diagnostic_panel.dart';
import '../components/form.dart';
import '../components/record.dart';
import '../widgets.dart';
import 'endpoint_probe.dart';
import 'route_match.dart';

class DnsLookupPage extends StatefulWidget {
  const DnsLookupPage({
    super.key,
    this.initialDomain = '',
    this.initialRecordType = 'A',
  });

  final String initialDomain;
  final String initialRecordType;

  @override
  State<DnsLookupPage> createState() => _DnsLookupPageState();
}

class _DnsLookupPageState extends State<DnsLookupPage> {
  static const _recordTypes = ['A', 'AAAA', 'CNAME', 'TXT', 'MX', 'NS', 'HTTPS', 'SRV', 'PTR'];

  late final TextEditingController _domain = TextEditingController(text: widget.initialDomain);
  late String _recordType = _recordTypes.contains(widget.initialRecordType) ? widget.initialRecordType : 'A';
  String _server = '';
  bool _disableCache = false;
  bool _busy = false;
  bool _clearing = false;
  String? _error;
  Json? _result;
  List<Json> _transports = const [];
  bool _loadedForRunning = false;

  @override
  void dispose() {
    _domain.dispose();
    super.dispose();
  }

  Future<void> _loadTransports() async {
    final box = context.box;
    if (box.remote || !box.running) return;
    try {
      final raw = await box.call('diagnostics.dnsTransports');
      if (!mounted) return;
      if (raw is Map) {
        final list = rows(raw['transports']);
        setState(() {
          _transports = list;
          final tags = list.map((item) => (item['tag'] ?? '').toString()).toSet();
          if (_server.isNotEmpty && !tags.contains(_server)) {
            _server = '';
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _query() async {
    final domain = _domain.text.trim();
    if (domain.isEmpty) {
      setState(() {
        _error = 'Enter a domain name';
        _result = null;
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final box = context.box;
    try {
      final raw = await box.call('diagnostics.dnsLookup', {
        'domain': domain,
        'recordType': _recordType,
        if (_server.isNotEmpty) 'server': _server,
        'disableCache': _disableCache,
      });
      if (!mounted) return;
      if (raw is Map) {
        setState(() {
          _result = json(raw);
          _busy = false;
        });
      } else {
        setState(() {
          _error = 'Unexpected DNS response';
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

  Future<void> _clearCache() async {
    if (_clearing) return;
    setState(() => _clearing = true);
    final box = context.box;
    try {
      await box.call('diagnostics.dnsClearCache');
      if (!mounted) return;
      box.messages.add(context.tr('DNS cache cleared'));
    } on PlatformException catch (error) {
      if (mounted) box.messages.add(error.message ?? error.code);
    } catch (error) {
      if (mounted) box.messages.add(error.toString());
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  Future<void> _copyResult() async {
    final result = _result;
    if (result == null) return;
    final raw = (result['raw'] ?? '').toString().trim();
    final text = raw.isNotEmpty
        ? raw
        : '${result['domain'] ?? ''} ${result['recordType'] ?? ''} -> ${result['rcode'] ?? ''}';
    final box = context.box;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) box.messages.add(context.tr('Copied'));
  }

  Future<void> _copyText(String text) async {
    final box = context.box;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) box.messages.add(context.tr('Copied'));
  }

  RecordTone _rcodeTone(String rcode) => switch (rcode.toUpperCase()) {
    'NOERROR' => RecordTone.success,
    'NXDOMAIN' => RecordTone.warning,
    _ => RecordTone.error,
  };

  List<Widget> _recordItems(BuildContext context, List<Json> records, String prefix) {
    final colors = context.colorScheme;
    return [
      for (var i = 0; i < records.length; i++)
        DecorationListItem(
          key: ValueKey('dns-$prefix-$i'),
          onPressed: () => _copyText((records[i]['value'] ?? '').toString()),
          title: Text(
            (records[i]['value'] ?? '—').toString(),
            style: AppTextStyle.subheadline.of(context, emphasized: true).toJetBrainsMono,
          ),
          subtitle: Text(
            '${records[i]['type'] ?? ''} · TTL ${records[i]['ttl'] ?? 0}s · ${records[i]['name'] ?? ''}',
            style: AppTextStyle.caption1.of(context).toTabular.copyWith(color: colors.onSurfaceVariant),
          ),
          trailing: RecordLabel(
            label: (records[i]['type'] ?? '').toString(),
            tone: RecordTone.accent,
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.state);
    final colors = context.colorScheme;
    final localRunning = !box.remote && box.running;
    if (localRunning && !_loadedForRunning) {
      _loadedForRunning = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadTransports();
      });
    } else if (!localRunning && _loadedForRunning) {
      _loadedForRunning = false;
      _transports = const [];
      _server = '';
    }

    final canRun = !_busy && localRunning;
    final serverTags = <String>[
      '',
      ..._transports.map((item) => (item['tag'] ?? '').toString()).where((tag) => tag.isNotEmpty),
    ];
    final transportTypes = <String, String>{
      for (final item in _transports)
        (item['tag'] ?? '').toString(): (item['type'] ?? '').toString(),
    };
    final result = _result;
    final answers = result == null ? const <Json>[] : rows(result['answers']);
    final authority = result == null ? const <Json>[] : rows(result['authority']);
    final additional = result == null ? const <Json>[] : rows(result['additional']);
    final flags = <String>[
      if (result?['authoritative'] == true) 'AA',
      if (result?['recursionAvailable'] == true) 'RA',
      if (result?['truncated'] == true) 'TC',
    ];
    final rcode = (result?['rcode'] ?? '—').toString();
    final serverTag = (result?['server'] ?? '').toString();
    final serverType = (result?['serverType'] ?? '').toString();
    final durationMs = (result?['durationMs'] as num?)?.toInt() ?? 0;

    final routeTarget = result == null
        ? ''
        : (result['domain'] ?? '').toString().trim().isNotEmpty
            ? (result['domain'] ?? '').toString().trim()
            : _domain.text.trim();

    return BoxPage(
      title: 'DNS lookup',
      loading: _busy,
      actions: [
        if (localRunning)
          IconButtonData(
            glyph: AppGlyphs.broom,
            tooltip: context.tr('Clear DNS cache'),
            onPressed: _clearing ? null : _clearCache,
          ),
        if (result != null)
          IconButtonData(
            glyph: AppGlyphs.copy,
            tooltip: context.tr('Copy DNS response'),
            onPressed: _copyResult,
          ),
      ],
      menuItems: [
        if (routeTarget.isNotEmpty) ...[
          PopupMenuItem(
            glyph: AppGlyphs.target,
            label: context.tr('Test route match'),
            onPressed: () => openPage(
              context,
              RouteMatchPage(initialTarget: routeTarget),
            ),
          ),
          PopupMenuItem(
            glyph: AppGlyphs.lock,
            label: context.tr('Endpoint & TLS probe'),
            onPressed: () => openPage(
              context,
              EndpointProbePage(initialTarget: routeTarget),
            ),
          ),
        ],
      ],
      children: [
        if (!localRunning) ...[
          DiagnosticBanner(
            key: const ValueKey('dns-lookup-unavailable'),
            tone: RecordTone.warning,
            glyph: AppGlyphs.info,
            message: context.tr(
              box.remote
                  ? 'DNS lookup is only available for the local service'
                  : 'Start the local service before running DNS queries',
            ),
          ),
          const SizedBox(height: 12),
        ],
        generateSection(
          title: context.tr('Query'),
          atTop: localRunning,
          items: [
            AbsorbPointer(
              absorbing: _busy,
              child: FormRow(
                title: context.tr('Domain'),
                trailing: FormRowTextField(
                  key: const ValueKey('dns-lookup-domain'),
                  controller: _domain,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.search,
                  hintText: _recordType == 'PTR' ? '1.1.1.1' : 'example.com',
                  onFieldSubmitted: (_) {
                    if (canRun) _query();
                  },
                ),
              ),
            ),
            DecorationListItem(
              title: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final type in _recordTypes)
                    Chip(
                      label: type,
                      selected: _recordType == type,
                      onPressed: _busy ? null : () => setState(() => _recordType = type),
                    ),
                ],
              ),
            ),
            if (localRunning)
              ListItem<String>.options(
                title: Text(context.tr('DNS server')),
                options: serverTags,
                value: serverTags.contains(_server) ? _server : '',
                textBuilder: (value) {
                  if (value.isEmpty) return context.tr('Auto (DNS router)');
                  final type = transportTypes[value] ?? '';
                  return type.isEmpty ? value : '$value ($type)';
                },
                onChanged: (value) {
                  if (!_busy) setState(() => _server = value);
                },
              ),
            ListItem.toggle(
              title: Text(context.tr('Disable cache')),
              value: _disableCache,
              onChanged: _busy ? null : (value) => setState(() => _disableCache = value),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: DiagnosticRunButton(
            key: const ValueKey('dns-lookup-run'),
            label: context.tr(_busy ? 'Querying' : 'Run query'),
            busy: _busy,
            onPressed: canRun ? _query : null,
          ),
        ),
        if (_error != null)
          DiagnosticBanner(
            key: const ValueKey('dns-lookup-error'),
            tone: RecordTone.error,
            glyph: AppGlyphs.error,
            message: context.tr(_error!),
          ),
        if (result != null) ...[
          BoxPanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  spacing: 10,
                  children: [
                    Expanded(
                      child: Text(
                        (result['domain'] ?? '—').toString(),
                        style: AppTextStyle.headline.of(context, emphasized: true).toJetBrainsMono,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    RecordLabel(
                      label: (result['recordType'] ?? _recordType).toString(),
                      tone: RecordTone.accent,
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    RecordLabel(
                      key: const ValueKey('dns-lookup-rcode'),
                      label: '$rcode · ${durationMs < 1 ? '< 1' : '$durationMs'} ms'
                          '${flags.isEmpty ? '' : ' · ${flags.join(' ')}'}',
                      tone: _rcodeTone(rcode),
                    ),
                    Text(
                      serverTag.isEmpty
                          ? context.tr('Auto (DNS router)')
                          : serverType.isEmpty
                              ? serverTag
                              : '$serverTag ($serverType)',
                      style: AppTextStyle.footnote.of(context).copyWith(color: colors.onSurfaceVariant),
                    ),
                  ],
                ),
              ],
            ),
          ),
          generateSection(
            title: '${context.tr('Answers')} (${answers.length})',
            items: [
              if (answers.isEmpty)
                DecorationListItem(
                  key: const ValueKey('dns-lookup-empty'),
                  title: Text(
                    context.tr('No records returned'),
                    style: context.listSubtitleStyle,
                  ),
                )
              else
                ..._recordItems(context, answers, 'answer'),
            ],
          ),
          if (authority.isNotEmpty)
            generateSection(
              title: '${context.tr('Authority')} (${authority.length})',
              items: _recordItems(context, authority, 'authority'),
            ),
          if (additional.isNotEmpty)
            generateSection(
              title: '${context.tr('Additional')} (${additional.length})',
              items: _recordItems(context, additional, 'additional'),
            ),
        ],
      ],
    );
  }
}
