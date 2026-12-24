import 'package:collection/collection.dart';
import '../box.dart';

/// Structured filter controls combined into the shared capture query syntax.
class RequestFilters {
  const RequestFilters({
    this.method,
    this.status,
    this.type,
    this.app = '',
    this.host = '',
    this.header = '',
    this.body = '',
    this.minMs,
  });

  final String? method;
  final String? status;
  final String? type;
  final String app;
  final String host;
  final String header;
  final String body;
  final int? minMs;

  bool get isEmpty => count == 0;

  int get count =>
      (method != null && method!.isNotEmpty ? 1 : 0) +
      (status != null && status!.isNotEmpty ? 1 : 0) +
      (type != null && type!.isNotEmpty ? 1 : 0) +
      (app.trim().isNotEmpty ? 1 : 0) +
      (host.trim().isNotEmpty ? 1 : 0) +
      (header.trim().isNotEmpty ? 1 : 0) +
      (body.trim().isNotEmpty ? 1 : 0) +
      (minMs != null && minMs! > 0 ? 1 : 0);

  RequestFilters copyWith({
    String? Function()? method,
    String? Function()? status,
    String? Function()? type,
    String? app,
    String? host,
    String? header,
    String? body,
    int? Function()? minMs,
  }) => RequestFilters(
    method: method != null ? method() : this.method,
    status: status != null ? status() : this.status,
    type: type != null ? type() : this.type,
    app: app ?? this.app,
    host: host ?? this.host,
    header: header ?? this.header,
    body: body ?? this.body,
    minMs: minMs != null ? minMs() : this.minMs,
  );

  static String _formatToken(String key, String raw) {
    final cleaned = raw.trim().replaceAll('"', '');
    if (cleaned.isEmpty) return '';
    return cleaned.contains(RegExp(r'\s')) ? '$key:"$cleaned"' : '$key:$cleaned';
  }

  String toQuery() {
    final parts = <String>[
      if (method != null && method!.trim().isNotEmpty) _formatToken('method', method!),
      if (status != null && status!.trim().isNotEmpty) _formatToken('status', status!),
      if (type != null && type!.trim().isNotEmpty) _formatToken('type', type!),
      if (app.trim().isNotEmpty) _formatToken('app', app),
      if (host.trim().isNotEmpty) _formatToken('host', host),
      if (header.trim().isNotEmpty) _formatToken('header', header),
      if (body.trim().isNotEmpty) _formatToken('body', body),
      if (minMs != null && minMs! > 0) 'min-ms:$minMs',
    ].where((part) => part.isNotEmpty).toList();
    return parts.join(' ');
  }

  String combineWith(String rawQuery) {
    final base = rawQuery.trim();
    final extra = toQuery();
    if (base.isEmpty) return extra;
    if (extra.isEmpty) return base;
    return '$base $extra';
  }
}

String _normalizeContentType(String? raw) {
  if (raw == null) return '';
  final semi = raw.indexOf(';');
  return (semi >= 0 ? raw.substring(0, semi) : raw).trim().toLowerCase();
}

String contentTypeCategory(String? contentType, {String protocol = ''}) {
  if (protocol == 'WebSocket') return 'ws';
  if (protocol == 'TCP' || protocol == 'TLS/TCP') return 'tcp';
  final ct = _normalizeContentType(contentType);
  if (ct.isEmpty) return 'other';
  if (ct == 'text/event-stream') return 'sse';
  if (ct.contains('json')) return 'json';
  if (ct == 'text/html' || ct == 'application/xhtml+xml') return 'html';
  if (ct.contains('xml')) return 'xml';
  if (ct.contains('javascript') || ct.contains('ecmascript')) return 'js';
  if (ct == 'text/css') return 'css';
  if (ct == 'application/x-www-form-urlencoded' || ct == 'multipart/form-data') return 'form';
  if (ct.startsWith('image/')) return 'image';
  if (ct.startsWith('audio/') || ct.startsWith('video/')) return 'media';
  if (ct.startsWith('font/') || ct.contains('fontobject') || ct.contains('woff')) return 'font';
  if (ct.startsWith('text/')) return 'text';
  return 'other';
}

/// Short display badge for a captured HTTP content type, or null if unknown.
String? contentTypeBadge(String? contentType) {
  final ct = _normalizeContentType(contentType);
  if (ct.isEmpty) return null;
  return switch (contentTypeCategory(ct)) {
    'json' => 'JSON',
    'html' => 'HTML',
    'xml' => 'XML',
    'js' => 'JS',
    'css' => 'CSS',
    'form' => 'Form',
    'sse' => 'SSE',
    'image' => 'Image',
    'media' => 'Media',
    'font' => 'Font',
    'text' => 'Text',
    _ => null,
  };
}

/// One HTTP exchange, stream message or recorded TCP stream, or one ordinary connection.
/// Socket traffic is never attributed to each multiplexed HTTP request.
class ActivityEntry {
  const ActivityEntry({this.connection, this.capture});
  final Json? connection;
  final Json? capture;

  String get key => capture != null ? 'request:${capture!['id']}' : 'connection:${connection!['id']}';
  String get connectionId => (capture != null ? capture!['connectionId'] : connection!['id'])?.toString() ?? '';
  bool get active => capture != null
      ? capture!['complete'] != true && capture!['domainOnly'] != true
      : (connection!['closedAt'] as num? ?? 0) <= 0;
  bool get supportsHAR => capture != null && capture!['domainOnly'] != true &&
      (capture!['protocol'] as String? ?? '').startsWith('HTTP/');

  String get host {
    String cleanHost(String raw) {
      final trimmed = raw.trim().toLowerCase();
      if (trimmed.isEmpty) return '';
      if (trimmed.startsWith('[')) {
        final end = trimmed.indexOf(']');
        if (end > 1) return trimmed.substring(1, end);
      }
      final colon = trimmed.lastIndexOf(':');
      if (colon > 0 && !trimmed.substring(0, colon).contains(':')) {
        return trimmed.substring(0, colon);
      }
      return trimmed;
    }

    if (capture != null) {
      final direct = cleanHost(capture!['host']?.toString() ?? '');
      if (direct.isNotEmpty) return direct;
      final urlHost = cleanHost(Uri.tryParse(capture!['url']?.toString() ?? '')?.host ?? '');
      if (urlHost.isNotEmpty) return urlHost;
      final dest = cleanHost(capture!['destination']?.toString() ?? '');
      if (dest.isNotEmpty) return dest;
      return 'Other';
    }
    final domain = cleanHost(connection!['domain']?.toString() ?? '');
    if (domain.isNotEmpty) return domain;
    final dest = cleanHost(connection!['destination']?.toString() ?? '');
    if (dest.isNotEmpty) return dest;
    return 'Other';
  }

  bool get isError {
    if (capture == null) return false;
    final status = (capture!['status'] as num?)?.toInt() ?? 0;
    if (status >= 400) return true;
    return (capture!['error'] as String? ?? '').isNotEmpty;
  }

  int get totalBytes {
    if (capture != null) {
      return ((capture!['bytes'] as num?) ?? 0).toInt();
    }
    return ((connection!['uploadTotal'] as num? ?? 0) + (connection!['downloadTotal'] as num? ?? 0)).toInt();
  }

  num? rank(String sort) => switch (sort) {
    'Duration' => capture != null
        ? (capture!['durationMs'] as num? ?? 0)
        : ((connection!['closedAt'] as num? ?? 0) > 0 && connection!['createdAt'] is num
            ? (connection!['closedAt'] as num) - (connection!['createdAt'] as num)
            : null),
    'Status' => capture != null && (capture!['status'] as num? ?? 0) > 0
        ? (capture!['status'] as num)
        : null,
    'Speed' => capture == null ? (connection!['upload'] as num? ?? 0) + (connection!['download'] as num? ?? 0) : null,
    'Upload' => (capture != null ? capture!['requestBytes'] : connection!['uploadTotal']) as num?,
    'Download' => (capture != null ? capture!['responseBytes'] : connection!['downloadTotal']) as num?,
    _ => (capture != null ? capture!['startedAt'] : connection!['createdAt']) as num? ?? 0,
  };
}

class HostActivityGroup {
  const HostActivityGroup({
    required this.host,
    required this.entries,
    required this.activeCount,
    required this.errorCount,
    required this.totalBytes,
  });

  final String host;
  final List<ActivityEntry> entries;
  final int activeCount;
  final int errorCount;
  final int totalBytes;
}

/// Groups activity entries by host while preserving the first-seen host order
/// produced by the active sort mode.
List<HostActivityGroup> groupActivityByHost(List<ActivityEntry> entries) {
  final buckets = <String, List<ActivityEntry>>{};
  final order = <String>[];
  for (final entry in entries) {
    final host = entry.host;
    final list = buckets[host];
    if (list == null) {
      order.add(host);
      buckets[host] = [entry];
    } else {
      list.add(entry);
    }
  }
  return [
    for (final host in order)
      () {
        final items = buckets[host]!;
        var activeCount = 0;
        var errorCount = 0;
        var total = 0;
        for (final item in items) {
          if (item.active) activeCount++;
          if (item.isError) errorCount++;
          total += item.totalBytes;
        }
        return HostActivityGroup(
          host: host,
          entries: items,
          activeCount: activeCount,
          errorCount: errorCount,
          totalBytes: total,
        );
      }(),
  ];
}

enum _TermKind { word, method, status, type, host, app, header, body, duration, size }

class _QueryTerm {
  const _QueryTerm({
    required this.kind,
    required this.negated,
    required this.raw,
    this.values = const [],
    this.op = '>=',
    this.bound = 0,
  });

  final _TermKind kind;
  final bool negated;
  final String raw;
  final List<String> values;
  final String op;
  final int bound;
}

List<String> _tokenizeQuery(String input) {
  final tokens = <String>[];
  final current = StringBuffer();
  String? quote;
  var inToken = false;
  void flush() {
    if (!inToken) return;
    tokens.add(current.toString());
    current.clear();
    inToken = false;
  }
  for (var i = 0; i < input.length; i++) {
    final ch = input[i];
    if (quote != null) {
      if (ch == quote) {
        quote = null;
      } else {
        current.write(ch);
      }
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
      inToken = true;
    } else if (ch.trim().isEmpty) {
      flush();
    } else {
      current.write(ch);
      inToken = true;
    }
  }
  flush();
  return tokens;
}

List<String> _splitCsv(String value) =>
    value.split(',').map((part) => part.trim()).where((part) => part.isNotEmpty).toList();

(String, int)? _parseComparison(String value, int? Function(String) parser) {
  var op = '>=';
  var rest = value.trim();
  for (final prefix in const ['>=', '<=', '>', '<', '=']) {
    if (rest.startsWith(prefix)) {
      op = prefix;
      rest = rest.substring(prefix.length).trim();
      break;
    }
  }
  final parsed = parser(rest);
  return parsed == null ? null : (op, parsed);
}

int? _parseDurationMs(String value) {
  var v = value.trim().toLowerCase();
  var mult = 1;
  if (v.endsWith('ms')) {
    v = v.substring(0, v.length - 2).trim();
  } else if (v.endsWith('s')) {
    v = v.substring(0, v.length - 1).trim();
    mult = 1000;
  }
  final n = int.tryParse(v);
  if (n == null || n < 0) return null;
  return n * mult;
}

int? _parseSizeBytes(String value) {
  var v = value.trim().toLowerCase();
  var mult = 1;
  if (v.endsWith('mb')) {
    v = v.substring(0, v.length - 2).trim();
    mult = 1024 * 1024;
  } else if (v.endsWith('m')) {
    v = v.substring(0, v.length - 1).trim();
    mult = 1024 * 1024;
  } else if (v.endsWith('kb')) {
    v = v.substring(0, v.length - 2).trim();
    mult = 1024;
  } else if (v.endsWith('k')) {
    v = v.substring(0, v.length - 1).trim();
    mult = 1024;
  } else if (v.endsWith('b')) {
    v = v.substring(0, v.length - 1).trim();
  }
  final n = int.tryParse(v);
  if (n == null || n < 0) return null;
  return n * mult;
}

bool _compareBound(num actual, String op, int bound) => switch (op) {
  '>' => actual > bound,
  '>=' => actual >= bound,
  '<' => actual < bound,
  '<=' => actual <= bound,
  '=' => actual == bound,
  _ => actual >= bound,
};

List<_QueryTerm> _parseTerms(String rawQuery) {
  final terms = <_QueryTerm>[];
  for (final token in _tokenizeQuery(rawQuery)) {
    if (token.isEmpty) continue;
    var negated = false;
    var body = token;
    if (body.startsWith('-') && body.length > 1) {
      negated = true;
      body = body.substring(1);
    }
    final lowered = body.toLowerCase();
    final colon = lowered.indexOf(':');
    if (colon > 0 && colon + 1 < lowered.length) {
      final key = lowered.substring(0, colon);
      final value = lowered.substring(colon + 1);
      switch (key) {
        case 'method':
        case 'm':
          final values = _splitCsv(value);
          if (values.isNotEmpty) {
            terms.add(_QueryTerm(kind: _TermKind.method, negated: negated, raw: value, values: values));
            continue;
          }
        case 'status':
        case 's':
          final values = _splitCsv(value);
          if (values.isNotEmpty) {
            terms.add(_QueryTerm(kind: _TermKind.status, negated: negated, raw: value, values: values));
            continue;
          }
        case 'type':
        case 't':
          final values = _splitCsv(value);
          if (values.isNotEmpty) {
            terms.add(_QueryTerm(kind: _TermKind.type, negated: negated, raw: value, values: values));
            continue;
          }
        case 'host':
        case 'h':
          final values = _splitCsv(value);
          if (values.isNotEmpty) {
            terms.add(_QueryTerm(kind: _TermKind.host, negated: negated, raw: value, values: values));
            continue;
          }
        case 'app':
        case 'pkg':
        case 'package':
          final values = _splitCsv(value);
          if (values.isNotEmpty) {
            terms.add(_QueryTerm(kind: _TermKind.app, negated: negated, raw: value, values: values));
            continue;
          }
        case 'header':
        case 'hdr':
          terms.add(_QueryTerm(kind: _TermKind.header, negated: negated, raw: value));
          continue;
        case 'body':
        case 'reqbody':
        case 'resbody':
          terms.add(_QueryTerm(kind: _TermKind.body, negated: negated, raw: value));
          continue;
        case 'min-ms':
          final ms = _parseDurationMs(value);
          if (ms != null) {
            terms.add(_QueryTerm(kind: _TermKind.duration, negated: negated, raw: value, op: '>=', bound: ms));
            continue;
          }
        case 'duration':
          final cmp = _parseComparison(value, _parseDurationMs);
          if (cmp != null) {
            terms.add(_QueryTerm(kind: _TermKind.duration, negated: negated, raw: value, op: cmp.$1, bound: cmp.$2));
            continue;
          }
        case 'min-bytes':
          final size = _parseSizeBytes(value);
          if (size != null) {
            terms.add(_QueryTerm(kind: _TermKind.size, negated: negated, raw: value, op: '>=', bound: size));
            continue;
          }
        case 'size':
          final cmp = _parseComparison(value, _parseSizeBytes);
          if (cmp != null) {
            terms.add(_QueryTerm(kind: _TermKind.size, negated: negated, raw: value, op: cmp.$1, bound: cmp.$2));
            continue;
          }
      }
    }
    terms.add(_QueryTerm(kind: _TermKind.word, negated: negated, raw: lowered));
  }
  return terms;
}

bool _matchesStatus(int status, String error, String token) {
  switch (token) {
    case 'err':
    case 'error':
      return status >= 400 || error.isNotEmpty;
    case 'ok':
      return status >= 200 && status < 300;
    case '1xx':
      return status >= 100 && status < 200;
    case '2xx':
      return status >= 200 && status < 300;
    case '3xx':
      return status >= 300 && status < 400;
    case '4xx':
      return status >= 400 && status < 500;
    case '5xx':
      return status >= 500 && status < 600;
  }
  final dash = token.indexOf('-');
  if (dash > 0 && dash + 1 < token.length) {
    final low = int.tryParse(token.substring(0, dash));
    final high = int.tryParse(token.substring(dash + 1));
    if (low != null && high != null) return status >= low && status <= high;
  }
  final exact = int.tryParse(token);
  return exact != null && status == exact;
}

bool _matchesType(ActivityEntry entry, String token) {
  final normalized = switch (token) {
    'websocket' => 'ws',
    'javascript' => 'js',
    'img' => 'image',
    _ => token,
  };
  final capture = entry.capture;
  if (capture == null) {
    final network = entry.connection?['network']?.toString().toLowerCase() ?? '';
    return normalized == 'tcp' && network == 'tcp';
  }
  final ct = _normalizeContentType(capture['contentType']?.toString());
  final category = contentTypeCategory(ct, protocol: capture['protocol']?.toString() ?? '');
  if (category == normalized) return true;
  if (normalized == 'text' && ct.startsWith('text/')) return true;
  return ct.isNotEmpty && ct.contains(normalized);
}

bool _matchesHost(ActivityEntry entry, String token) {
  final capture = entry.capture;
  if (capture != null) {
    for (final raw in [capture['url'], capture['originalUrl']]) {
      final value = raw?.toString() ?? '';
      if (value.isEmpty) continue;
      final host = Uri.tryParse(value)?.host.toLowerCase() ?? '';
      if (host.contains(token)) return true;
    }
    final destination = capture['destination']?.toString().toLowerCase() ?? '';
    if (destination.contains(token)) return true;
  }
  final conn = entry.connection;
  if (conn != null) {
    for (final field in const ['domain', 'displayDestination', 'destination']) {
      final value = conn[field]?.toString().toLowerCase() ?? '';
      if (value.contains(token)) return true;
    }
  }
  return false;
}

bool _matchesApp(ActivityEntry entry, String token) {
  final capturePackages = entry.capture?['packages'] as List?;
  if (capturePackages != null) {
    for (final pkg in capturePackages) {
      if (pkg.toString().toLowerCase().contains(token)) return true;
    }
  }
  final process = entry.connection?['process'];
  if (process is Map) {
    final connPackages = process['packages'] as List?;
    if (connPackages != null) {
      for (final pkg in connPackages) {
        if (pkg.toString().toLowerCase().contains(token)) return true;
      }
    }
    final path = process['path']?.toString().toLowerCase() ?? '';
    if (path.isNotEmpty && path.contains(token)) return true;
  }
  return false;
}

/// Joins a capture query window to current connections. The core reports parent
/// IDs represented even by matches outside that window, keeping pagination exact.
class ActivityList {
  static const _connectionFields = ['id', 'displayDestination', 'destination', 'domain', 'outbound',
    'inbound', 'network', 'protocol', 'rule', 'source', 'process', 'chain'];
  static const _captureFields = ['id', 'connectionId', 'url', 'originalUrl', 'method', 'protocol',
    'status', 'contentType', 'packages', 'source', 'destination', 'outbound', 'inbound', 'rule', 'error',
    'streamId', 'parentId', 'direction', 'opcode'];
  final _entries = <String, ActivityEntry>{};
  final _search = <String, (List<Object?>, String)>{};
  List<Json>? _connections, _captures;
  List<ActivityEntry> _result = [];
  Map<String, num?> _ranks = {};
  String? _query, _filter, _sort;
  Set<String> _represented = const {};
  List<Json>? _parentConnections;
  bool? _parentText;
  Map<String, String> _parents = const {};

  ActivityEntry _entry(String key, Json? connection, Json? capture) {
    final old = _entries[key];
    if (old != null && identical(old.connection, connection) &&
        const DeepCollectionEquality().equals(old.capture, capture)) return old;
    return _entries[key] = ActivityEntry(connection: connection, capture: capture);
  }

  String _searchText(ActivityEntry entry) {
    final fields = <Object?>[
      for (final field in _connectionFields) entry.connection?[field],
      for (final field in _captureFields) entry.capture?[field],
    ];
    final cached = _search[entry.key];
    final text = cached != null && const DeepCollectionEquality().equals(fields, cached.$1)
        ? cached.$2 : fields.where((value) => value != null).join(' ').toLowerCase();
    _search[entry.key] = (fields, text);
    return text;
  }

  Map<String, String> parents(List<Json> connections, {required bool includeText}) {
    if (identical(_parentConnections, connections) && _parentText == includeText) return _parents;
    final next = {for (final connection in connections) connection['id'].toString():
      includeText ? _searchText(ActivityEntry(connection: connection)) : ''};
    if (!const MapEquality<String, String>().equals(_parents, next)) _parents = next;
    _parentConnections = connections;
    _parentText = includeText;
    return _parents;
  }

  bool _matchesTerms(ActivityEntry entry, List<_QueryTerm> terms) {
    if (terms.isEmpty) return true;
    final capture = entry.capture;
    String? cachedText;
    for (final term in terms) {
      bool matched;
      switch (term.kind) {
        case _TermKind.word:
          cachedText ??= _searchText(entry);
          matched = cachedText.contains(term.raw);
        case _TermKind.method:
          final method = capture?['method']?.toString().toLowerCase() ?? '';
          matched = capture != null && term.values.contains(method);
        case _TermKind.status:
          if (capture == null) {
            matched = false;
          } else {
            final status = (capture['status'] as num?)?.toInt() ?? 0;
            final error = capture['error']?.toString() ?? '';
            matched = term.values.any((v) => _matchesStatus(status, error, v));
          }
        case _TermKind.type:
          matched = term.values.any((v) => _matchesType(entry, v));
        case _TermKind.host:
          matched = term.values.any((v) => _matchesHost(entry, v));
        case _TermKind.app:
          matched = term.values.any((v) => _matchesApp(entry, v));
        case _TermKind.header:
        case _TermKind.body:
          // The Go store already evaluated header and body terms against full
          // headers and decoded body prefixes; ordinary connections have neither.
          if (capture != null) continue;
          matched = false;
        case _TermKind.duration:
          final ms = entry.rank('Duration');
          matched = ms != null && _compareBound(ms, term.op, term.bound);
        case _TermKind.size:
          final total = capture != null
              ? (capture['bytes'] as num? ??
                  ((capture['requestBytes'] as num? ?? 0) + (capture['responseBytes'] as num? ?? 0)))
              : ((entry.connection?['uploadTotal'] as num? ?? 0) + (entry.connection?['downloadTotal'] as num? ?? 0));
          matched = _compareBound(total, term.op, term.bound);
      }
      if (term.negated ? matched : !matched) return false;
    }
    return true;
  }

  List<ActivityEntry> select(List<Json> connections, List<Json> captures,
      {String query = '', String filter = 'All', String sort = 'Created', Set<String> represented = const {}}) {
    query = query.trim();
    if (identical(connections, _connections) && identical(captures, _captures) &&
        query == _query && filter == _filter && sort == _sort &&
        const SetEquality<String>().equals(represented, _represented)) return _result;
    final terms = _parseTerms(query);
    final parents = {for (final connection in connections) connection['id'].toString(): connection};
    final retained = <String>{};
    final representedIDs = Set<String>.of(represented);
    final matches = <String, ActivityEntry>{};
    bool include(ActivityEntry entry) => !(filter == 'Active' && !entry.active ||
        filter == 'Finished' && entry.active) && _matchesTerms(entry, terms);

    for (final capture in captures) {
      final key = 'request:${capture['id']}';
      retained.add(key);
      final id = capture['connectionId']?.toString() ?? '';
      final entry = _entry(key, id.isEmpty ? null : parents[id], capture);
      if (!include(entry)) continue;
      matches[key] = entry;
      if (id.isNotEmpty) representedIDs.add(id);
    }
    for (final connection in connections) {
      final id = connection['id'].toString(), key = 'connection:${connection['id']}';
      retained.add(key);
      // Suppress only parents represented in this filtered result. An idle
      // keep-alive socket remains visible in Active after its HTTP work ends.
      if (filter == 'Captured' || representedIDs.contains(id)) continue;
      final entry = _entry(key, connection, null);
      if (include(entry)) matches[key] = entry;
    }
    _entries.removeWhere((key, _) => !retained.contains(key));
    _search.removeWhere((key, _) => !retained.contains(key));
    final ranks = matches.map((key, entry) => MapEntry(key, entry.rank(sort)));
    final sameOrder = sort == _sort && const MapEquality<String, num?>().equals(_ranks, ranks);
    _result = sameOrder ? [for (final old in _result) matches[old.key]!] : (matches.values.toList()
      ..sort((a, b) {
        final ar = ranks[a.key], br = ranks[b.key];
        final order = ar == null ? (br == null ? 0 : 1) : br == null ? -1 : br.compareTo(ar);
        return order != 0 ? order : a.key.compareTo(b.key);
      }));
    _connections = connections;
    _captures = captures;
    _query = query;
    _filter = filter;
    _sort = sort;
    _represented = represented;
    _ranks = ranks;
    return _result;
  }
}
