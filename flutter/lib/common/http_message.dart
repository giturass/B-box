import 'dart:convert';
import 'dart:typed_data';

String capturedHeader(Iterable<Map<String, dynamic>> headers, String name) {
  for (final header in headers) {
    if (header['name']?.toString().toLowerCase() == name.toLowerCase()) {
      return header['value']?.toString() ?? '';
    }
  }
  return '';
}

/// One `Name: value` line per header, as the header editors show them.
String headerLines(Iterable<Map<String, dynamic>> headers) =>
    headers.map((header) => '${header['name']}: ${header['value']}').join('\n');

/// Reads [headerLines] back; blank lines are skipped. A [FormatException] carries an untranslated message.
List<Map<String, String>> parseHeaderLines(String text) => [
  for (final line in const LineSplitter().convert(text))
    if (line.trim().isNotEmpty) switch (line.indexOf(':')) {
      > 0 && final separator => {'name': line.substring(0, separator).trim(), 'value': line.substring(separator + 1).trim()},
      _ => throw const FormatException('Enter each header as Name: value'),
    },
];

class CapturedCookie {
  const CapturedCookie({required this.name, required this.value, required this.raw, this.attributes = const []});
  final String name, value, raw;
  final List<String> attributes;
}

List<CapturedCookie> capturedCookies(Iterable<Map<String, dynamic>> headers, {required bool response}) {
  final cookies = <CapturedCookie>[];
  for (final header in headers) {
    if (header['name']?.toString().toLowerCase() != (response ? 'set-cookie' : 'cookie')) continue;
    final raw = header['value']?.toString() ?? '';
    // Set-Cookie headers are separate records. A comma can belong to Expires;
    // neither it nor an equals sign inside a value separates cookies.
    for (final entry in response ? [raw] : raw.split(';')) {
      final parts = entry.split(';');
      final pair = parts.first.trim();
      final separator = pair.indexOf('=');
      if (separator <= 0) continue;
      final name = pair.substring(0, separator).trim();
      if (name.isEmpty) continue;
      cookies.add(CapturedCookie(
        name: name,
        value: pair.substring(separator + 1).trim(),
        raw: response ? raw : pair,
        attributes: parts.skip(1).map((part) => part.trim()).where((part) => part.isNotEmpty).toList(),
      ));
    }
  }
  return cookies;
}

/// Adds whitespace without rewriting numbers, duplicate keys or string escapes.
/// Invalid JSON stays in its raw view.
String? formatCapturedJson(String text, {int? maxOutputLength}) {
  final source = text.trim();
  if (!(source.startsWith('{') || source.startsWith('['))) return null;
  final output = StringBuffer();
  var depth = 0;
  var quoted = false, escaped = false;
  var previous = '';
  bool whitespace(String char) => char == ' ' || char == '\t' || char == '\n' || char == '\r';
  bool newLine() {
    if (maxOutputLength != null && output.length + 1 + depth * 2 > maxOutputLength) return false;
    output.write('\n${'  ' * depth}');
    return true;
  }
  for (var index = 0; index < source.length; index++) {
    if (maxOutputLength != null && output.length > maxOutputLength) return null;
    final char = source[index];
    if (quoted) {
      output.write(char);
      if (escaped) {
        escaped = false;
      } else if (char == '\\') {
        escaped = true;
      } else if (char == '"') {
        quoted = false;
        previous = char;
      }
    } else {
      if (whitespace(char)) continue;
      switch (char) {
        case '"':
          quoted = true;
          output.write(char);
        case '{' || '[':
          depth++;
          output.write(char);
          var next = index + 1;
          while (next < source.length && whitespace(source[next])) { next++; }
          if (next < source.length && source[next] != (char == '{' ? '}' : ']') && !newLine()) return null;
        case '}' || ']':
          depth--;
          if (depth < 0) return null;
          if (previous != '{' && previous != '[' && !newLine()) return null;
          output.write(char);
        case ',':
          output.write(char);
          if (!newLine()) return null;
        case ':':
          output.write(': ');
        default:
          output.write(char);
      }
      previous = char;
    }
  }
  if (quoted || depth != 0 || maxOutputLength != null && output.length > maxOutputLength) return null;
  try {
    jsonDecode(source);
  } on FormatException {
    return null;
  }
  return output.toString();
}

String _decodeQueryPart(String raw) {
  try {
    return Uri.decodeQueryComponent(raw);
  } on ArgumentError {
    return raw;
  }
}

class CapturedQueryParam {
  const CapturedQueryParam({required this.name, required this.value, required this.raw});
  final String name, value, raw;
}

/// Extracts URL query parameters in order, keeping duplicate names and falling
/// back to raw text for invalid percent escapes.
List<CapturedQueryParam> capturedQueryParams(String? rawUrl) {
  if (rawUrl == null || rawUrl.isEmpty) return const [];
  final hash = rawUrl.indexOf('#');
  final withoutFragment = hash >= 0 ? rawUrl.substring(0, hash) : rawUrl;
  final question = withoutFragment.indexOf('?');
  if (question < 0 || question + 1 >= withoutFragment.length) return const [];
  final rawQuery = withoutFragment.substring(question + 1);
  return _parseQueryPairs(rawQuery);
}

List<CapturedQueryParam> _parseQueryPairs(String rawQuery) {
  final result = <CapturedQueryParam>[];
  for (final part in rawQuery.split('&')) {
    if (part.isEmpty) continue;
    final equals = part.indexOf('=');
    final rawName = equals >= 0 ? part.substring(0, equals) : part;
    final rawValue = equals >= 0 ? part.substring(equals + 1) : '';
    result.add(CapturedQueryParam(
      name: _decodeQueryPart(rawName),
      value: _decodeQueryPart(rawValue),
      raw: part,
    ));
  }
  return result;
}

/// Parses an `application/x-www-form-urlencoded` body in parameter order.
List<CapturedQueryParam> parseUrlEncodedForm(String text) {
  final trimmed = text.replaceFirst(RegExp(r'[\r\n]+$'), '');
  if (trimmed.isEmpty) return const [];
  return _parseQueryPairs(trimmed);
}

/// Extracts the `boundary` parameter from a `multipart/*` Content-Type header.
String? multipartBoundary(String contentType) {
  final parts = contentType.split(';');
  final mime = parts.first.trim().toLowerCase();
  if (!mime.startsWith('multipart/')) return null;
  for (final parameter in parts.skip(1)) {
    final equals = parameter.indexOf('=');
    if (equals <= 0) continue;
    if (parameter.substring(0, equals).trim().toLowerCase() != 'boundary') continue;
    var value = parameter.substring(equals + 1).trim();
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.substring(1, value.length - 1);
    }
    return value.isEmpty ? null : value;
  }
  return null;
}

class CapturedMultipartPart {
  const CapturedMultipartPart({
    required this.name,
    required this.filename,
    required this.contentType,
    required this.headers,
    required this.byteLength,
    this.textValue,
  });

  final String name, filename, contentType;
  final List<Map<String, String>> headers;
  final int byteLength;
  final String? textValue;

  bool get isFile => filename.isNotEmpty;
}

const _maxMultipartParts = 256;

/// Splits a `multipart/*` payload into its parts at byte level so binary file
/// attachments stay intact alongside text fields.
List<CapturedMultipartPart> parseMultipartFormData(Uint8List bytes, String boundary) {
  if (bytes.isEmpty || boundary.isEmpty) return const [];
  final marker = ascii.encode('--$boundary');
  final positions = <int>[];
  var cursor = 0;
  while (cursor <= bytes.length - marker.length && positions.length <= _maxMultipartParts) {
    final found = _indexOfBytes(bytes, marker, cursor);
    if (found < 0) break;
    // A valid boundary starts at index 0 or immediately after a line break.
    if (found == 0 || bytes[found - 1] == 0x0a || bytes[found - 1] == 0x0d) {
      positions.add(found);
    }
    cursor = found + marker.length;
  }
  if (positions.isEmpty) return const [];
  final parts = <CapturedMultipartPart>[];
  for (var index = 0; index < positions.length && parts.length < _maxMultipartParts; index++) {
    var start = positions[index] + marker.length;
    if (start + 1 < bytes.length && bytes[start] == 0x2d && bytes[start + 1] == 0x2d) {
      break; // Closing boundary `--boundary--`.
    }
    if (start + 1 < bytes.length && bytes[start] == 0x0d && bytes[start + 1] == 0x0a) {
      start += 2;
    } else if (start < bytes.length && bytes[start] == 0x0a) {
      start += 1;
    } else {
      continue;
    }
    var end = index + 1 < positions.length ? positions[index + 1] : bytes.length;
    if (end >= start + 2 && bytes[end - 2] == 0x0d && bytes[end - 1] == 0x0a) {
      end -= 2;
    } else if (end >= start + 1 && bytes[end - 1] == 0x0a) {
      end -= 1;
    }
    if (end < start) continue;
    var headerEnd = _indexOfBytes(bytes, const [0x0d, 0x0a, 0x0d, 0x0a], start, end);
    var bodyStart = headerEnd >= 0 ? headerEnd + 4 : -1;
    if (headerEnd < 0) {
      headerEnd = _indexOfBytes(bytes, const [0x0a, 0x0a], start, end);
      bodyStart = headerEnd >= 0 ? headerEnd + 2 : -1;
    }
    if (headerEnd < 0 || bodyStart < 0 || bodyStart > end) continue;
    final headerText = utf8.decode(Uint8List.sublistView(bytes, start, headerEnd), allowMalformed: true);
    final headers = <Map<String, String>>[];
    for (final line in const LineSplitter().convert(headerText)) {
      final colon = line.indexOf(':');
      if (colon > 0) {
        headers.add({
          'name': line.substring(0, colon).trim(),
          'value': line.substring(colon + 1).trim(),
        });
      }
    }
    final disposition = capturedHeader(headers, 'content-disposition');
    final contentType = capturedHeader(headers, 'content-type');
    final name = _dispositionParam(disposition, 'name') ?? '';
    final filename = _dispositionFilename(disposition) ?? '';
    final payload = Uint8List.sublistView(bytes, bodyStart, end);
    String? textValue;
    final mime = contentType.split(';').first.trim().toLowerCase();
    final textLike = filename.isEmpty || mime.startsWith('text/') || mime == 'application/json' ||
        mime == 'application/xml' || mime.endsWith('+json') || mime.endsWith('+xml');
    if (textLike) {
      try {
        final decoded = utf8.decode(payload);
        if (_isPrintableText(decoded)) textValue = decoded;
      } on FormatException {
        textValue = null;
      }
    }
    parts.add(CapturedMultipartPart(
      name: name,
      filename: filename,
      contentType: contentType,
      headers: headers,
      byteLength: payload.length,
      textValue: textValue,
    ));
  }
  return parts;
}

int _indexOfBytes(Uint8List haystack, List<int> needle, int start, [int? end]) {
  final limit = (end ?? haystack.length) - needle.length;
  for (var i = start; i <= limit; i++) {
    var matched = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        matched = false;
        break;
      }
    }
    if (matched) return i;
  }
  return -1;
}

String? _dispositionParam(String disposition, String key) {
  final pattern = RegExp('(?:^|;)\\s*${RegExp.escape(key)}\\s*=\\s*(?:"((?:[^"\\\\]|\\\\.)*)"|([^;\\s]*))', caseSensitive: false);
  final match = pattern.firstMatch(disposition);
  if (match == null) return null;
  final quoted = match.group(1);
  if (quoted != null) return quoted.replaceAll(r'\"', '"').replaceAll(r'\\', r'\');
  return match.group(2);
}

String? _dispositionFilename(String disposition) {
  final extended = _dispositionParam(disposition, 'filename*');
  if (extended != null && extended.isNotEmpty) {
    final quotes = extended.indexOf("''");
    final encoded = quotes >= 0 ? extended.substring(quotes + 2) : extended;
    try {
      return Uri.decodeComponent(encoded);
    } on ArgumentError {
      return encoded;
    }
  }
  return _dispositionParam(disposition, 'filename');
}

bool _isPrintableText(String text) {
  for (final code in text.codeUnits) {
    if (code < 0x20 && code != 0x09 && code != 0x0a && code != 0x0d || code == 0x7f) return false;
  }
  return true;
}

class CapturedSseEvent {
  const CapturedSseEvent({
    required this.index,
    required this.data,
    this.event = '',
    this.id = '',
    this.retry,
  });

  final int index;
  final String event, id, data;
  final int? retry;
}

/// Parses a `text/event-stream` (SSE) payload into discrete events.
List<CapturedSseEvent> parseSseEvents(String text) {
  if (text.isEmpty) return const [];
  final events = <CapturedSseEvent>[];
  final dataLines = <String>[];
  var eventName = '';
  var eventId = '';
  int? retry;
  var hasContent = false;

  void flush() {
    if (!hasContent) return;
    events.add(CapturedSseEvent(
      index: events.length + 1,
      event: eventName,
      id: eventId,
      data: dataLines.join('\n'),
      retry: retry,
    ));
    dataLines.clear();
    eventName = '';
    eventId = '';
    retry = null;
    hasContent = false;
  }

  for (final line in const LineSplitter().convert(text)) {
    if (line.isEmpty) {
      flush();
      continue;
    }
    if (line.startsWith(':')) continue;
    final colon = line.indexOf(':');
    final field = colon >= 0 ? line.substring(0, colon) : line;
    var value = colon >= 0 ? line.substring(colon + 1) : '';
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'data':
        dataLines.add(value);
        hasContent = true;
      case 'event':
        eventName = value;
        hasContent = true;
      case 'id':
        if (!value.contains('\u0000')) {
          eventId = value;
          hasContent = true;
        }
      case 'retry':
        final parsed = int.tryParse(value);
        if (parsed != null && parsed >= 0) {
          retry = parsed;
          hasContent = true;
        }
    }
  }
  flush();
  return events;
}

const _maxJwtLength = 32768;
const _maxExtractedJwts = 8;
const _maxJwtBodyScanBytes = 65536;
const _maxJwtJsonNodes = 128;
const _maxJwtJsonDepth = 4;
const _maxEpochSeconds = 253402300799; // 9999-12-31T23:59:59Z
final _base64UrlSegment = RegExp(r'^[A-Za-z0-9_-]+$');
final _jwtPrefix = RegExp(r'^(?:bearer|jwt|token)\s+', caseSensitive: false);
const _prettyJson = JsonEncoder.withIndent('  ');

class CapturedJwt {
  const CapturedJwt({
    required this.source,
    required this.raw,
    required this.header,
    required this.payload,
    required this.headerJson,
    required this.payloadJson,
    required this.signature,
    required this.algorithm,
    this.tokenType = '',
    this.keyId = '',
    this.issuer = '',
    this.subject = '',
    this.audience = '',
    this.issuedAt,
    this.notBefore,
    this.expiresAt,
  });

  final String source, raw, headerJson, payloadJson, signature, algorithm;
  final String tokenType, keyId, issuer, subject, audience;
  final Map<String, dynamic> header, payload;
  final DateTime? issuedAt, notBefore, expiresAt;

  bool isExpiredAt(DateTime now) => expiresAt != null && !now.isBefore(expiresAt!);
  bool isNotYetValidAt(DateTime now) => notBefore != null && now.isBefore(notBefore!);
}

Map<String, dynamic>? _decodeJwtSegment(String segment) {
  if (segment.isEmpty || !_base64UrlSegment.hasMatch(segment)) return null;
  final padded = segment.padRight((segment.length + 3) ~/ 4 * 4, '=');
  try {
    final decoded = utf8.decode(base64Url.decode(padded));
    final parsed = jsonDecode(decoded);
    if (parsed is Map) return Map<String, dynamic>.from(parsed);
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
  return null;
}

DateTime? _jwtTimestamp(dynamic raw) {
  if (raw is! num || !raw.isFinite || raw < 0 || raw > _maxEpochSeconds) return null;
  return DateTime.fromMillisecondsSinceEpoch((raw * 1000).round(), isUtc: true);
}

String _jwtAudience(dynamic raw) {
  if (raw is String) return raw;
  if (raw is List) return raw.map((item) => item?.toString() ?? '').where((s) => s.isNotEmpty).join(', ');
  return '';
}

/// Decodes a compact JWS/JWT token (`header.payload.signature`).
/// Accepts optional leading auth schemes such as `Bearer `.
CapturedJwt? parseJwt(String candidate, {String source = ''}) {
  var token = candidate.trim();
  if (token.isEmpty || token.length > _maxJwtLength) return null;
  token = token.replaceFirst(_jwtPrefix, '').trim();
  if (token.length >= 2 &&
      ((token.startsWith('"') && token.endsWith('"')) || (token.startsWith("'") && token.endsWith("'")))) {
    token = token.substring(1, token.length - 1).trim();
  }
  final parts = token.split('.');
  if (parts.length != 3) return null;
  if (parts[0].isEmpty || parts[1].isEmpty) return null;
  if (parts[2].isNotEmpty && !_base64UrlSegment.hasMatch(parts[2])) return null;
  final header = _decodeJwtSegment(parts[0]);
  if (header == null) return null;
  final alg = header['alg'];
  if (alg is! String || alg.trim().isEmpty) return null;
  final payload = _decodeJwtSegment(parts[1]);
  if (payload == null) return null;
  return CapturedJwt(
    source: source,
    raw: token,
    header: header,
    payload: payload,
    headerJson: _prettyJson.convert(header),
    payloadJson: _prettyJson.convert(payload),
    signature: parts[2],
    algorithm: alg.trim(),
    tokenType: header['typ'] is String ? (header['typ'] as String).trim() : '',
    keyId: header['kid'] is String ? (header['kid'] as String).trim() : '',
    issuer: payload['iss'] is String ? payload['iss'] as String : '',
    subject: payload['sub'] is String ? payload['sub'] as String : '',
    audience: _jwtAudience(payload['aud']),
    issuedAt: _jwtTimestamp(payload['iat']),
    notBefore: _jwtTimestamp(payload['nbf']),
    expiresAt: _jwtTimestamp(payload['exp']),
  );
}

/// Scans headers, cookies, URL query parameters, and bounded JSON/text bodies for JWTs.
List<CapturedJwt> extractCapturedJwts({
  required Iterable<Map<String, dynamic>> headers,
  required bool response,
  String? url,
  String? bodyText,
}) {
  final results = <CapturedJwt>[];
  final seen = <String>{};

  void addCandidate(String value, String source) {
    if (results.length >= _maxExtractedJwts || value.isEmpty) return;
    final parsed = parseJwt(value, source: source);
    if (parsed != null && seen.add(parsed.raw)) {
      results.add(parsed);
    }
  }

  for (final header in headers) {
    if (results.length >= _maxExtractedJwts) break;
    final name = header['name']?.toString() ?? '';
    final lower = name.toLowerCase();
    final value = header['value']?.toString() ?? '';
    if (lower == 'cookie' || lower == 'set-cookie') continue;
    final direct = parseJwt(value, source: name);
    if (direct != null) {
      if (seen.add(direct.raw)) results.add(direct);
    } else if (value.contains(',')) {
      for (final part in value.split(',')) {
        addCandidate(part, name);
      }
    }
  }

  final cookiePrefix = response ? 'Set-Cookie' : 'Cookie';
  for (final cookie in capturedCookies(headers, response: response)) {
    if (results.length >= _maxExtractedJwts) break;
    addCandidate(cookie.value, '$cookiePrefix: ${cookie.name}');
  }

  if (!response && url != null && url.isNotEmpty) {
    for (final param in capturedQueryParams(url)) {
      if (results.length >= _maxExtractedJwts) break;
      addCandidate(param.value, 'Query: ${param.name}');
    }
  }

  if (results.length < _maxExtractedJwts && bodyText != null && bodyText.isNotEmpty && bodyText.length <= _maxJwtBodyScanBytes) {
    final trimmed = bodyText.trim();
    final direct = parseJwt(trimmed, source: 'Body');
    if (direct != null) {
      if (seen.add(direct.raw)) results.add(direct);
    } else if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      try {
        final decoded = jsonDecode(trimmed);
        var visited = 0;
        void walk(dynamic node, String path, int depth) {
          if (results.length >= _maxExtractedJwts || visited >= _maxJwtJsonNodes || depth > _maxJwtJsonDepth) return;
          visited++;
          if (node is String) {
            if (node.contains('.')) {
              addCandidate(node, path.isEmpty ? 'Body' : 'Body: $path');
            }
          } else if (node is Map) {
            for (final entry in node.entries) {
              if (results.length >= _maxExtractedJwts || visited >= _maxJwtJsonNodes) break;
              final key = entry.key.toString();
              walk(entry.value, path.isEmpty ? key : '$path.$key', depth + 1);
            }
          } else if (node is List) {
            for (var i = 0; i < node.length && results.length < _maxExtractedJwts && visited < _maxJwtJsonNodes; i++) {
              walk(node[i], '$path[$i]', depth + 1);
            }
          }
        }
        walk(decoded, '', 0);
      } on FormatException {
        // Non-JSON body; ignore.
      }
    }
  }

  return results;
}

class CapturedGraphqlOperation {
  const CapturedGraphqlOperation({
    required this.operationType,
    required this.operationName,
    required this.query,
    this.variablesJson,
    this.extensionsJson,
  });

  final String operationType;
  final String operationName;
  final String query;
  final String? variablesJson;
  final String? extensionsJson;
}

const _maxGraphqlBatchSize = 32;
final _graphqlLeadingComments = RegExp(r'^(?:\s|#[^\n]*(?:\n|$))+');
final _graphqlOpHeader = RegExp(r'^(query|mutation|subscription)\b(?:\s+([A-Za-z_][A-Za-z0-9_]*))?');
final _graphqlDocStart = RegExp(r'^(?:(?:query|mutation|subscription|fragment)\b|\{)');

bool _looksLikeGraphqlDocument(String query) {
  final stripped = query.replaceFirst(_graphqlLeadingComments, '').trim();
  if (stripped.isEmpty || !_graphqlDocStart.hasMatch(stripped)) return false;
  return stripped.contains('{') && stripped.contains('}');
}

(String, String) _inferGraphqlOperation(String query) {
  final stripped = query.replaceFirst(_graphqlLeadingComments, '').trim();
  final match = _graphqlOpHeader.firstMatch(stripped);
  if (match != null) {
    return (match.group(1)!, match.group(2) ?? '');
  }
  return ('query', '');
}

CapturedGraphqlOperation? _parseGraphqlMap(dynamic node) {
  if (node is! Map) return null;
  if (node.length > 6) return null;
  final rawQuery = node['query'];
  if (rawQuery is! String) return null;
  final query = rawQuery.trim();
  if (!_looksLikeGraphqlDocument(query)) return null;

  final rawOpName = node['operationName'];
  if (rawOpName != null && rawOpName is! String) return null;
  final (opType, inferredName) = _inferGraphqlOperation(query);
  final explicitName = (rawOpName as String?)?.trim() ?? '';
  final operationName = explicitName.isNotEmpty ? explicitName : inferredName;

  String? variablesJson;
  final rawVars = node['variables'];
  if (rawVars != null) {
    if (rawVars is Map) {
      if (rawVars.isNotEmpty) variablesJson = _prettyJson.convert(rawVars);
    } else if (rawVars is String) {
      final trimmedVars = rawVars.trim();
      if (trimmedVars.isNotEmpty) {
        try {
          final parsedVars = jsonDecode(trimmedVars);
          if (parsedVars is Map) {
            if (parsedVars.isNotEmpty) variablesJson = _prettyJson.convert(parsedVars);
          } else {
            return null;
          }
        } on FormatException {
          return null;
        }
      }
    } else {
      return null;
    }
  }

  String? extensionsJson;
  final rawExt = node['extensions'];
  if (rawExt != null) {
    if (rawExt is! Map) return null;
    if (rawExt.isNotEmpty) extensionsJson = _prettyJson.convert(rawExt);
  }

  return CapturedGraphqlOperation(
    operationType: opType,
    operationName: operationName,
    query: query,
    variablesJson: variablesJson,
    extensionsJson: extensionsJson,
  );
}

/// Parses a GraphQL HTTP request body: either `application/graphql` raw query text,
/// a single JSON GraphQL payload, or a batched JSON array of GraphQL operations.
List<CapturedGraphqlOperation> parseGraphqlBody(String text, {String mime = ''}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return const [];
  final lowerMime = mime.split(';').first.trim().toLowerCase();
  if (lowerMime == 'application/graphql') {
    if (!_looksLikeGraphqlDocument(trimmed)) return const [];
    final (opType, opName) = _inferGraphqlOperation(trimmed);
    return [CapturedGraphqlOperation(operationType: opType, operationName: opName, query: trimmed)];
  }
  final jsonLikeMime = lowerMime.isEmpty || lowerMime == 'application/json' || lowerMime == 'text/json' || lowerMime.endsWith('+json');
  if (!jsonLikeMime || !(trimmed.startsWith('{') || trimmed.startsWith('['))) return const [];
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is Map) {
      final op = _parseGraphqlMap(decoded);
      return op == null ? const [] : [op];
    }
    if (decoded is List && decoded.isNotEmpty && decoded.length <= _maxGraphqlBatchSize) {
      final ops = <CapturedGraphqlOperation>[];
      for (final item in decoded) {
        final op = _parseGraphqlMap(item);
        if (op == null) return const [];
        ops.add(op);
      }
      return ops;
    }
  } on FormatException {
    return const [];
  }
  return const [];
}