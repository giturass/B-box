import 'dart:convert';

import '../box.dart';

enum RequestCodeFormat { curl, fetch, pythonRequests, rawHttp }

class RequestCodeInput {
  const RequestCodeInput({
    required this.method,
    required this.url,
    this.protocol = 'HTTP/1.1',
    this.headers = const [],
    this.bodyBytes,
  });

  final String method;
  final String url;
  final String protocol;
  final List<({String name, String value})> headers;
  final List<int>? bodyBytes;

  factory RequestCodeInput.fromCapture(Json request, {List<int>? bodyBytes}) {
    final method = (request['method']?.toString().trim() ?? '').toUpperCase();
    final url = request['url']?.toString().trim() ?? '';
    final protocol = request['protocol']?.toString().trim() ?? 'HTTP/1.1';
    final rawHeaders = rows(request['headers']);
    final headers = <({String name, String value})>[];
    for (final header in rawHeaders) {
      final name = header['name']?.toString().trim() ?? '';
      if (name.isEmpty || name.startsWith(':')) continue;
      headers.add((name: name, value: header['value']?.toString() ?? ''));
    }
    return RequestCodeInput(
      method: method.isEmpty ? 'GET' : method,
      url: url,
      protocol: protocol.isEmpty ? 'HTTP/1.1' : protocol,
      headers: headers,
      bodyBytes: bodyBytes,
    );
  }
}

String generateRequestCode(RequestCodeFormat format, RequestCodeInput input) => switch (format) {
  RequestCodeFormat.curl => generateCurlCommand(input),
  RequestCodeFormat.fetch => generateFetchCode(input),
  RequestCodeFormat.pythonRequests => generatePythonRequestsCode(input),
  RequestCodeFormat.rawHttp => generateRawHttpRequest(input),
};

String? _tryUtf8Text(List<int>? bytes) {
  if (bytes == null || bytes.isEmpty) return '';
  if (bytes.any((b) => b == 0)) return null;
  try {
    return utf8.decode(bytes, allowMalformed: false);
  } on FormatException {
    return null;
  }
}

bool _isJsonContentType(List<({String name, String value})> headers) {
  for (final header in headers) {
    if (header.name.toLowerCase() == 'content-type') {
      final value = header.value.toLowerCase();
      if (value.contains('application/json') || value.contains('+json')) return true;
    }
  }
  return false;
}

Map<String, String> _coalesceHeaders(List<({String name, String value})> headers) {
  final result = <String, String>{};
  final canonical = <String, String>{};
  for (final header in headers) {
    final lower = header.name.toLowerCase();
    if (lower == 'content-length') continue;
    final key = canonical.putIfAbsent(lower, () => header.name);
    if (result.containsKey(key)) {
      final sep = lower == 'cookie' ? '; ' : ', ';
      result[key] = '${result[key]}$sep${header.value}';
    } else {
      result[key] = header.value;
    }
  }
  return result;
}

String _shellQuote(String value) => "'${value.replaceAll("'", r"'\''")}'";

String generateCurlCommand(RequestCodeInput input) {
  final parts = <String>['curl'];
  final hasBody = input.bodyBytes != null && input.bodyBytes!.isNotEmpty;
  if (input.method != 'GET' || hasBody) {
    parts.add('-X ${_shellQuote(input.method)}');
  }
  parts.add(_shellQuote(input.url));
  for (final header in input.headers) {
    final lower = header.name.toLowerCase();
    if (lower == 'content-length') continue;
    parts.add('-H ${_shellQuote('${header.name}: ${header.value}')}');
  }
  if (hasBody) {
    final text = _tryUtf8Text(input.bodyBytes);
    if (text != null) {
      parts.add('--data-raw ${_shellQuote(text)}');
    } else {
      final b64 = base64.encode(input.bodyBytes!);
      parts.add('--data-binary "\$(printf \'%s\' ${_shellQuote(b64)} | base64 -d)"');
    }
  }
  if (parts.length <= 2) return parts.join(' ');
  return '${parts.first} ${parts[1]} \\\n  ${parts.skip(2).join(' \\\n  ')}';
}

String generateFetchCode(RequestCodeInput input) {
  final headers = _coalesceHeaders(input.headers);
  final hasBody = input.bodyBytes != null && input.bodyBytes!.isNotEmpty;
  if (input.method == 'GET' && headers.isEmpty && !hasBody) {
    return 'fetch(${jsonEncode(input.url)});';
  }
  final lines = <String>['fetch(${jsonEncode(input.url)}, {'];
  lines.add('  method: ${jsonEncode(input.method)},');
  if (headers.isNotEmpty) {
    lines.add('  headers: {');
    for (final entry in headers.entries) {
      lines.add('    ${jsonEncode(entry.key)}: ${jsonEncode(entry.value)},');
    }
    lines.add('  },');
  }
  if (hasBody) {
    final text = _tryUtf8Text(input.bodyBytes);
    if (text != null) {
      Object? parsedJson;
      var useJson = false;
      if (_isJsonContentType(input.headers)) {
        try {
          parsedJson = jsonDecode(text);
          useJson = true;
        } on FormatException {
          useJson = false;
        }
      }
      if (useJson) {
        final formatted = const JsonEncoder.withIndent('  ').convert(parsedJson);
        final indented = formatted.split('\n').join('\n  ');
        lines.add('  body: JSON.stringify($indented),');
      } else {
        lines.add('  body: ${jsonEncode(text)},');
      }
    } else {
      final b64 = base64.encode(input.bodyBytes!);
      lines.add('  body: Uint8Array.from(atob(${jsonEncode(b64)}), (c) => c.charCodeAt(0)),');
    }
  }
  lines.add('});');
  return lines.join('\n');
}

String _pyLiteral(Object? value, [int indent = 0]) {
  if (value == null) return 'None';
  if (value is bool) return value ? 'True' : 'False';
  if (value is num) return value.toString();
  if (value is String) return jsonEncode(value);
  final pad = ' ' * indent;
  final childPad = ' ' * (indent + 4);
  if (value is List) {
    if (value.isEmpty) return '[]';
    final items = value.map((e) => '$childPad${_pyLiteral(e, indent + 4)},').join('\n');
    return '[\n$items\n$pad]';
  }
  if (value is Map) {
    if (value.isEmpty) return '{}';
    final items = value.entries
        .map((e) => '$childPad${jsonEncode(e.key.toString())}: ${_pyLiteral(e.value, indent + 4)},')
        .join('\n');
    return '{\n$items\n$pad}';
  }
  return jsonEncode(value.toString());
}

bool _isAscii(String value) => value.codeUnits.every((unit) => unit < 128);

String generatePythonRequestsCode(RequestCodeInput input) {
  final headers = _coalesceHeaders(input.headers);
  final hasBody = input.bodyBytes != null && input.bodyBytes!.isNotEmpty;
  final text = hasBody ? _tryUtf8Text(input.bodyBytes) : '';
  final isBinary = hasBody && text == null;

  final lines = <String>[
    if (isBinary) 'import base64',
    'import requests',
    '',
    'url = ${jsonEncode(input.url)}',
  ];
  final callArgs = <String>[jsonEncode(input.method), 'url'];

  if (headers.isNotEmpty) {
    lines.add('headers = ${_pyLiteral(headers)}');
    callArgs.add('headers=headers');
  }
  if (hasBody) {
    if (isBinary) {
      final b64 = base64.encode(input.bodyBytes!);
      lines.add('data = base64.b64decode(${jsonEncode(b64)})');
      callArgs.add('data=data');
    } else {
      Object? parsedJson;
      var useJson = false;
      if (_isJsonContentType(input.headers)) {
        try {
          parsedJson = jsonDecode(text!);
          useJson = true;
        } on FormatException {
          useJson = false;
        }
      }
      if (useJson) {
        lines.add('payload = ${_pyLiteral(parsedJson)}');
        callArgs.add('json=payload');
      } else if (_isAscii(text!)) {
        lines.add('data = ${jsonEncode(text)}');
        callArgs.add('data=data');
      } else {
        lines.add('data = ${jsonEncode(text)}.encode("utf-8")');
        callArgs.add('data=data');
      }
    }
  }

  lines.add('response = requests.request(${callArgs.join(', ')})');
  lines.add('print(response.status_code, response.text)');
  return lines.join('\n');
}

String generateRawHttpRequest(RequestCodeInput input) {
  final uri = Uri.tryParse(input.url);
  final target = uri != null
      ? '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}'
      : (input.url.isEmpty ? '/' : input.url);
  final version = input.protocol == 'HTTP/1.0' ? 'HTTP/1.0' : 'HTTP/1.1';
  final lines = <String>['${input.method} $target $version'];

  final hasHost = input.headers.any((h) => h.name.toLowerCase() == 'host');
  if (!hasHost && uri != null && uri.host.isNotEmpty) {
    final hasNonDefaultPort = uri.hasPort &&
        !((uri.scheme == 'http' && uri.port == 80) || (uri.scheme == 'https' && uri.port == 443));
    final hostHeader = hasNonDefaultPort ? '${uri.host}:${uri.port}' : uri.host;
    lines.add('Host: $hostHeader');
  }
  for (final header in input.headers) {
    lines.add('${header.name}: ${header.value}');
  }

  final hasBody = input.bodyBytes != null && input.bodyBytes!.isNotEmpty;
  if (!hasBody) {
    return '${lines.join('\r\n')}\r\n\r\n';
  }
  final text = _tryUtf8Text(input.bodyBytes);
  final bodyPart = text ?? '<binary body: ${input.bodyBytes!.length} bytes, base64: ${base64.encode(input.bodyBytes!)}>';
  return '${lines.join('\r\n')}\r\n\r\n$bodyPart';
}
