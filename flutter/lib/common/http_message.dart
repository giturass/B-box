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