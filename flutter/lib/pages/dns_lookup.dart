import 'package:flutter/services.dart';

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

  List<Widget> _recordItems(BuildContext context, List<Json> records, String prefix) => [
    for (var i = 0; i < records.length; i++)
      ListItem(
        key: ValueKey('dns-$prefix-$i'),
        title: SelectableText(
          (records[i]['value'] ?? '—').toString(),
          style: AppTextStyle.body.of(context).copyWith(fontFamily: 'JetBrainsMono', fontSize: 13),
        ),
        subtitle: Text(
          '${records[i]['type'] ?? ''} · TTL ${records[i]['ttl'] ?? 0}s · ${records[i]['name'] ?? ''}',
        ),
      ),
  ];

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
        if (!localRunning)
          Card(
            key: const ValueKey('dns-lookup-unavailable'),
            shape: AppShape.xl,
            padding: const EdgeInsets.all(16),
            child: Text(
              context.tr(
                box.remote
                    ? 'DNS lookup is only available for the local service'
                    : 'Start the local service before running DNS queries',
              ),
              style: context.listSubtitleStyle,
            ),
          ),
        generateSection(
          title: context.tr('Query'),
          items: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: BoxField(
                label: context.tr('Domain or IP (for PTR)'),
                child: TextField(
                  key: const ValueKey('dns-lookup-domain'),
                  controller: _domain,
                  enabled: !_busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: _recordType == 'PTR' ? '1.1.1.1' : 'example.com',
                  ),
                  onSubmitted: (_) {
                    if (canRun) _query();
                  },
                ),
              ),
            ),
            ListItem<String>.options(
              title: Text(context.tr('Record type')),
              options: _recordTypes,
              value: _recordType,
              textBuilder: (value) => value,
              onChanged: (value) {
                if (!_busy) setState(() => _recordType = value);
              },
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
              subtitle: Text(context.tr('Bypass DNS cache for this query')),
              value: _disableCache,
              onChanged: _busy ? null : (value) => setState(() => _disableCache = value),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: FilledButton(
            key: const ValueKey('dns-lookup-run'),
            onPressed: canRun ? _query : null,
            child: Text(context.tr(_busy ? 'Querying' : 'Run query')),
          ),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Card(
            key: const ValueKey('dns-lookup-error'),
            shape: AppShape.xl,
            padding: const EdgeInsets.all(16),
            child: Text(
              context.tr(_error!),
              style: context.listSubtitleStyle.copyWith(color: colors.error),
            ),
          ),
        if (result != null) ...[
          generateSection(
            title: context.tr('Summary'),
            items: [
              ListItem(
                key: const ValueKey('dns-lookup-rcode'),
                title: Text(context.tr('Status')),
                subtitle: SelectableText(
                  '${result['rcode'] ?? '—'} · ${durationMs < 1 ? '< 1' : '$durationMs'} ms'
                  '${flags.isEmpty ? '' : ' · ${flags.join(' ')}'}',
                ),
              ),
              ListItem(
                title: Text(context.tr('Question')),
                subtitle: SelectableText(
                  '${result['domain'] ?? '—'} · ${result['recordType'] ?? _recordType}',
                ),
              ),
              ListItem(
                title: Text(context.tr('DNS server')),
                subtitle: Text(
                  serverTag.isEmpty
                      ? context.tr('Auto (DNS router)')
                      : serverType.isEmpty
                          ? serverTag
                          : '$serverTag ($serverType)',
                ),
              ),
            ],
          ),
          generateSection(
            title: '${context.tr('Answers')} (${answers.length})',
            items: [
              if (answers.isEmpty)
                Padding(
                  key: const ValueKey('dns-lookup-empty'),
                  padding: const EdgeInsets.all(16),
                  child: Text(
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
