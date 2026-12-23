import 'dart:async';

import 'package:flutter/services.dart';

import '../widgets.dart';

class McpServerPage extends StatefulWidget {
  const McpServerPage({super.key});
  @override
  State<McpServerPage> createState() => _McpServerPageState();
}

class _McpServerPageState extends State<McpServerPage> {
  Json? _snapshot;
  int? _session;
  int _loadEpoch = 0;
  int _appliedEventRevision = -1;
  bool _loading = false;
  bool _busy = false;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final box = context.box;
    if (_session == box.sessionRevision) return;
    _session = box.sessionRevision;
    _loadEpoch++;
    _appliedEventRevision = box.mcp.isNotEmpty ? box.mcpRevision : -1;
    _snapshot = box.mcp.isNotEmpty ? box.mcp : null;
    _error = null;
    if (!box.remote) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_refresh());
      });
    }
  }

  bool _sameSession(BoxController box, int session) =>
      mounted && !box.remote && box.sessionRevision == session;

  Future<void> _refresh() async {
    final box = context.box;
    if (_loading || box.remote) return;
    final session = box.sessionRevision;
    final epoch = ++_loadEpoch;
    final beforeEvent = box.mcpRevision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = json(await box.call('mcp.snapshot'));
      if (!_sameSession(box, session) || epoch != _loadEpoch) return;
      if (box.mcpRevision == beforeEvent) {
        setState(() {
          _snapshot = result;
          _error = result['error'] as String?;
        });
      }
    } catch (error) {
      if (_sameSession(box, session) && epoch == _loadEpoch) {
        setState(() => _error = BoxController.describe(error));
      }
    } finally {
      if (mounted && epoch == _loadEpoch) setState(() => _loading = false);
    }
  }

  Future<void> _mutate(String method, [Json? args]) async {
    final box = context.box;
    if (_busy || box.remote) return;
    final session = box.sessionRevision;
    final beforeEvent = box.mcpRevision;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = json(await box.call(method, args));
      if (!_sameSession(box, session)) return;
      if (box.mcpRevision == beforeEvent) {
        setState(() {
          _snapshot = result;
          _error = result['error'] as String?;
        });
      }
    } catch (error) {
      if (_sameSession(box, session)) {
        setState(() => _error = BoxController.describe(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyCredential(String field, String copiedMessage) async {
    final box = context.box;
    if (_busy || box.remote) return;
    final session = box.sessionRevision;
    try {
      final creds = json(await box.call('mcp.credentials'));
      if (!_sameSession(box, session)) return;
      final value = creds[field]?.toString() ?? '';
      if (value.isEmpty) return;
      await Clipboard.setData(ClipboardData(text: value));
      if (mounted) box.messages.add(context.tr(copiedMessage));
    } catch (error) {
      if (_sameSession(box, session)) {
        setState(() => _error = BoxController.describe(error));
      }
    }
  }

  Future<void> _copyEndpoint(String endpoint) async {
    if (endpoint.isEmpty) return;
    final box = context.box;
    await Clipboard.setData(ClipboardData(text: endpoint));
    if (mounted) box.messages.add(context.tr('Copied'));
  }

  Future<void> _rotateToken() async {
    if (_busy) return;
    final confirmed = await confirm(
      context,
      'Rotate token',
      message: 'Existing MCP clients will be disconnected.',
      action: 'Rotate',
    );
    if (!confirmed || !mounted) return;
    await _mutate('mcp.rotateToken');
    if (mounted && _error == null) {
      context.box.messages.add(context.tr('Token rotated'));
    }
  }

  Future<void> _toggleRedaction(bool value) async {
    if (!value) {
      final confirmed = await confirm(
        context,
        'Disable sensitive data redaction',
        message: 'Credentials, headers, and tokens will be visible to MCP clients.',
        action: 'Disable',
      );
      if (!confirmed || !mounted) return;
    }
    await _mutate('mcp.configure', {'redactSensitiveData': value});
  }

  Future<void> _toggleConfigWrite(bool value) async {
    if (value) {
      final confirmed = await confirm(
        context,
        'Enable configuration editing',
        message: 'MCP clients will be able to modify local sing-box profiles.',
        action: 'Enable',
      );
      if (!confirmed || !mounted) return;
    }
    await _mutate('mcp.configure', {'allowConfigWrite': value});
  }

  String _formatAuditSubtitle(Json entry) {
    final parts = <String>[];
    final ts = localDate(entry['timestamp']);
    if (ts != '—') parts.add(ts);
    final duration = (entry['durationMs'] as num?)?.toInt() ?? 0;
    if (duration > 0) parts.add('${duration}ms');
    final summary = entry['summary']?.toString().trim() ?? '';
    if (summary.isNotEmpty) parts.add(summary);
    return parts.join(' · ');
  }

  String _statusLabel(BuildContext context, String status) => switch (status) {
        'ok' => context.tr('OK'),
        'denied' => context.tr('Denied'),
        'auth_failed' => context.tr('Unauthorized'),
        'error' => context.tr('Error'),
        _ => status,
      };

  @override
  Widget build(BuildContext context) {
    final box = context.watchBox(BoxAspect.tools);
    if (box.remote) {
      return const BoxPage(
        title: 'MCP server',
        children: [EmptyState('MCP server is only available for the local service')],
      );
    }
    if (box.mcp.isNotEmpty && box.mcpRevision != _appliedEventRevision) {
      _appliedEventRevision = box.mcpRevision;
      _snapshot = box.mcp;
    }
    final state = _snapshot ?? const <String, dynamic>{};
    final config = json(state['config']);
    final running = state['running'] == true;
    final port = (config['port'] as num?)?.toInt() ?? 19080;
    final endpoint = config['endpoint']?.toString() ?? 'http://127.0.0.1:$port/mcp';
    final maskedToken = config['maskedToken']?.toString() ?? '••••••••';
    final activeSessions = (state['activeSessions'] as num?)?.toInt() ?? 0;
    final redactSensitiveData = config['redactSensitiveData'] != false;
    final allowCaptureRead = config['allowCaptureRead'] != false;
    final allowConfigRead = config['allowConfigRead'] != false;
    final allowAppControl = config['allowAppControl'] == true;
    final allowConfigWrite = config['allowConfigWrite'] == true;
    final audit = rows(state['audit']);
    final error = _error ?? (state['error'] as String?);

    return BoxPage(
      title: 'MCP server',
      loading: _loading || _busy,
      error: error,
      actions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: context.tr('Refresh'),
          onPressed: _busy ? null : _refresh,
        ),
        if (audit.isNotEmpty)
          IconButtonData(
            glyph: AppGlyphs.clearAll,
            tooltip: context.tr('Clear'),
            onPressed: _busy ? null : () => _mutate('mcp.clearAudit'),
          ),
      ],
      children: [
        generateSection(
          title: context.tr('Server'),
          items: [
            ListItem.toggle(
              key: const ValueKey('mcp-running-toggle'),
              leading: const GlyphIcon(AppGlyphs.sparkle),
              title: Text(context.tr('MCP server')),
              subtitle: Text(running ? '127.0.0.1:$port' : context.tr('Stopped')),
              value: running,
              onChanged: _busy ? null : (value) => _mutate(value ? 'mcp.start' : 'mcp.stop'),
            ),
            ListItem(
              key: const ValueKey('mcp-endpoint'),
              leading: const GlyphIcon(AppGlyphs.link),
              title: Text(context.tr('Endpoint')),
              subtitle: Text(endpoint),
              trailing: const GlyphIcon(AppGlyphs.copy),
              onTap: () => _copyEndpoint(endpoint),
            ),
            ListItem.input(
              key: const ValueKey('mcp-port'),
              leading: const GlyphIcon(AppGlyphs.sliders),
              title: Text(context.tr('Port')),
              dialogTitle: context.tr('Port'),
              value: '$port',
              keyboardType: TextInputType.number,
              validator: (value) {
                final number = int.tryParse(value?.trim() ?? '') ?? 0;
                return number >= 1024 && number <= 65535 ? null : '1024–65535';
              },
              onChanged: (value) {
                final parsed = int.tryParse(value?.trim() ?? '');
                if (parsed != null && parsed != port) {
                  unawaited(_mutate('mcp.configure', {'port': parsed}));
                }
              },
            ),
            ListItem(
              key: const ValueKey('mcp-sessions'),
              leading: const GlyphIcon(AppGlyphs.connections),
              title: Text(context.tr('Active sessions')),
              trailing: Text('$activeSessions'),
            ),
          ],
        ),
        generateSection(
          title: context.tr('Authentication'),
          items: [
            ListItem(
              key: const ValueKey('mcp-token'),
              leading: const GlyphIcon(AppGlyphs.key),
              title: Text(context.tr('Bearer token')),
              subtitle: Text(maskedToken),
              trailing: const GlyphIcon(AppGlyphs.copy),
              onTap: () => _copyCredential('token', 'Token copied'),
            ),
            ListItem(
              key: const ValueKey('mcp-copy-client-config'),
              leading: const GlyphIcon(AppGlyphs.code),
              title: Text(context.tr('Copy client config')),
              trailing: const GlyphIcon(AppGlyphs.copy),
              onTap: () => _copyCredential('clientConfig', 'Client config copied'),
            ),
            ListItem(
              key: const ValueKey('mcp-rotate-token'),
              leading: const GlyphIcon(AppGlyphs.refresh),
              title: Text(context.tr('Rotate token')),
              onTap: _busy ? null : _rotateToken,
            ),
          ],
        ),
        generateSection(
          title: context.tr('Security and permissions'),
          items: [
            ListItem.toggle(
              key: const ValueKey('mcp-redact-toggle'),
              title: Text(context.tr('Sensitive data redaction')),
              value: redactSensitiveData,
              onChanged: _busy ? null : _toggleRedaction,
            ),
            ListItem.toggle(
              key: const ValueKey('mcp-capture-read-toggle'),
              title: Text(context.tr('Network capture analysis')),
              value: allowCaptureRead,
              onChanged: _busy ? null : (value) => _mutate('mcp.configure', {'allowCaptureRead': value}),
            ),
            ListItem.toggle(
              key: const ValueKey('mcp-config-read-toggle'),
              title: Text(context.tr('Configuration reading')),
              value: allowConfigRead,
              onChanged: _busy ? null : (value) => _mutate('mcp.configure', {'allowConfigRead': value}),
            ),
            ListItem.toggle(
              key: const ValueKey('mcp-app-control-toggle'),
              title: Text(context.tr('App and service control')),
              value: allowAppControl,
              onChanged: _busy ? null : (value) => _mutate('mcp.configure', {'allowAppControl': value}),
            ),
            ListItem.toggle(
              key: const ValueKey('mcp-config-write-toggle'),
              title: Text(context.tr('Configuration editing')),
              value: allowConfigWrite,
              onChanged: _busy ? null : _toggleConfigWrite,
            ),
          ],
        ),
        generateSection(
          title: context.tr('Recent activity'),
          items: audit.isEmpty
              ? [ListItem(title: Text(context.tr('No activity')))]
              : [
                  for (final entry in audit)
                    ListItem(
                      title: Text((entry['tool'] ?? entry['method'] ?? '—').toString()),
                      subtitle: Text(_formatAuditSubtitle(entry)),
                      trailing: Text(_statusLabel(context, entry['status']?.toString() ?? '')),
                    ),
                ],
        ),
      ],
    );
  }
}
