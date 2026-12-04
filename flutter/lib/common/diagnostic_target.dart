import '../box.dart' show Json, json, rows;
import 'codec_tools.dart';
import 'http_message.dart';

/// Normalized destination parameters passed into Route Match and DNS Lookup tools.
class DiagnosticTarget {
  const DiagnosticTarget({
    this.host = '',
    this.network = 'tcp',
    this.port = '',
    this.protocol = '',
    this.package = '',
  });

  final String host;
  final String network;
  final String port;
  final String protocol;
  final String package;

  bool get isValid => host.isNotEmpty;

  bool get isIp => _isIpAddress(host);

  String get defaultDnsRecordType => isIp ? 'PTR' : 'A';

  /// Splits a URL, `host:port`, `[ipv6]:port`, or bare host/IP into `(host, port)`.
  static (String host, String port) splitHostPort(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return ('', '');

    if (trimmed.contains('://')) {
      final parsed = Uri.tryParse(trimmed);
      if (parsed != null && parsed.host.isNotEmpty) {
        final host = _cleanHost(parsed.host);
        final port = parsed.hasPort
            ? parsed.port.toString()
            : _defaultSchemePort(parsed.scheme);
        return (host, port);
      }
    }

    if (trimmed.startsWith('[')) {
      final end = trimmed.indexOf(']');
      if (end > 1) {
        final host = _cleanHost(trimmed.substring(1, end));
        var port = '';
        if (end + 1 < trimmed.length && trimmed[end + 1] == ':') {
          port = _validPort(trimmed.substring(end + 2));
        }
        return (host, port);
      }
    }

    final colon = trimmed.lastIndexOf(':');
    if (colon > 0 && trimmed.indexOf(':') == colon) {
      final port = _validPort(trimmed.substring(colon + 1));
      if (port.isNotEmpty) {
        return (_cleanHost(trimmed.substring(0, colon)), port);
      }
    }

    return (_cleanHost(trimmed), '');
  }

  static String normalizeNetwork(Object? raw) {
    final value = (raw ?? '').toString().trim().toLowerCase();
    return value.startsWith('udp') ? 'udp' : 'tcp';
  }

  static String normalizeProtocol(Object? raw) {
    final value = (raw ?? '').toString().trim().toLowerCase();
    if (value.isEmpty) return '';
    if (value.contains('quic') || value.contains('http/3') || value == 'h3') return 'quic';
    if (value.contains('tls') || value.contains('https') || value == 'wss') return 'tls';
    if (value.contains('http') || value == 'ws') return 'http';
    if (value == 'dns') return 'dns';
    return '';
  }

  static DiagnosticTarget fromConnection(Json connection) {
    final display = (connection['displayDestination'] ?? '').toString().trim();
    final destination = (connection['destination'] ?? '').toString().trim();
    final (host, port) = splitHostPort(display.isNotEmpty ? display : destination);
    final packages = json(connection['process'])['packages'] as List? ?? const [];
    final package = packages.isNotEmpty ? packages.first.toString().trim() : '';
    return DiagnosticTarget(
      host: host,
      network: normalizeNetwork(connection['network']),
      port: port,
      protocol: normalizeProtocol(connection['protocol']),
      package: package,
    );
  }

  static DiagnosticTarget fromCapture(
    Json metadata,
    Json request, {
    Json? connection,
  }) {
    final conn = connection != null ? fromConnection(connection) : null;
    final rawUrl = (request['url'] ?? '').toString().trim();
    var host = '';
    var port = '';
    var schemeProtocol = '';

    if (rawUrl.isNotEmpty) {
      final parsed = Uri.tryParse(rawUrl);
      if (parsed != null && parsed.host.isNotEmpty) {
        host = _cleanHost(parsed.host);
        port = parsed.hasPort
            ? parsed.port.toString()
            : _defaultSchemePort(parsed.scheme);
        schemeProtocol = normalizeProtocol(parsed.scheme);
      } else {
        final split = splitHostPort(rawUrl);
        host = split.$1;
        port = split.$2;
      }
    }

    if (host.isEmpty) {
      final metaHost = (metadata['host'] ?? '').toString().trim();
      final metaDest = (metadata['destination'] ?? '').toString().trim();
      final split = splitHostPort(metaHost.isNotEmpty ? metaHost : metaDest);
      host = split.$1;
      if (port.isEmpty) port = split.$2;
    }

    if (host.isEmpty && conn != null) {
      host = conn.host;
    }
    if (port.isEmpty && conn != null) {
      port = conn.port;
    }

    final reqProto = normalizeProtocol(request['protocol']);
    final metaProto = normalizeProtocol(metadata['protocol']);
    // Prefer TLS/QUIC over generic HTTP/1.1 when scheme indicates encrypted transport.
    final protocol = reqProto == 'quic'
        ? 'quic'
        : schemeProtocol == 'tls'
            ? 'tls'
            : metaProto.isNotEmpty
                ? metaProto
                : reqProto.isNotEmpty
                    ? reqProto
                    : schemeProtocol.isNotEmpty
                        ? schemeProtocol
                        : (conn?.protocol ?? '');

    final network = protocol == 'quic'
        ? 'udp'
        : conn != null
            ? conn.network
            : normalizeNetwork(metadata['network']);

    final package = (metadata['package'] ?? '').toString().trim().isNotEmpty
        ? (metadata['package'] ?? '').toString().trim()
        : (conn?.package ?? '');

    return DiagnosticTarget(
      host: host,
      network: network,
      port: port,
      protocol: protocol,
      package: package,
    );
  }

  /// Picks the most relevant Codec tool and initial input for a captured request.
  static ({CodecTool tool, String input})? codecSeedForCapture(Json request) {
    final url = (request['url'] ?? '').toString().trim();
    final jwts = extractCapturedJwts(
      headers: rows(request['headers']),
      response: false,
      url: url,
    );
    if (jwts.isNotEmpty) {
      return (tool: CodecTool.jwt, input: jwts.first.raw);
    }
    if (url.isNotEmpty) {
      return (tool: CodecTool.url, input: url);
    }
    return null;
  }

  static String _cleanHost(String value) {
    var host = value.trim();
    if (host.startsWith('[') && host.endsWith(']') && host.length > 2) {
      host = host.substring(1, host.length - 1);
    }
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    return host;
  }

  static String _validPort(String value) {
    final port = int.tryParse(value.trim());
    if (port == null || port < 1 || port > 65535) return '';
    return port.toString();
  }

  static String _defaultSchemePort(String scheme) => switch (scheme.toLowerCase()) {
    'https' || 'wss' => '443',
    'http' || 'ws' => '80',
    'dns' => '53',
    _ => '',
  };

  static bool _isIpAddress(String value) {
    if (value.isEmpty) return false;
    try {
      Uri.parseIPv4Address(value);
      return true;
    } catch (_) {}
    try {
      Uri.parseIPv6Address(value);
      return true;
    } catch (_) {}
    return false;
  }
}
