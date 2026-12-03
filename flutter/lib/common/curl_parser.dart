import 'dart:convert';

/// Parsed components of a cURL command for populating the HTTP request composer.
class ParsedCurlRequest {
  const ParsedCurlRequest({
    required this.method,
    required this.url,
    required this.headers,
    required this.body,
  });

  final String method;
  final String url;
  final List<({String name, String value})> headers;
  final String body;
}

const _ignoredValueFlags = <String>{
  '-o', '--output',
  '-w', '--write-out',
  '-m', '--max-time',
  '--connect-timeout',
  '-x', '--proxy',
  '-U', '--proxy-user',
  '--resolve',
  '--connect-to',
  '--interface',
  '--cacert',
  '--capath',
  '--cert',
  '--key',
  '-c', '--cookie-jar',
  '-D', '--dump-header',
  '-r', '--range',
  '-K', '--config',
  '--retry',
  '--retry-delay',
  '--limit-rate',
  '-F', '--form', '--form-string',
  '-T', '--upload-file',
  '--data-file',
};

const _dataFlags = <String>{
  '-d', '--data', '--data-raw', '--data-ascii', '--data-binary', '--data-urlencode',
};

/// Parses a POSIX/DevTools cURL command into method, URL, headers, and body.
/// Throws [FormatException] when the input cannot be tokenized or lacks an HTTP(S) URL.
ParsedCurlRequest parseCurlCommand(String rawInput) {
  var input = rawInput.trim();
  if (input.isEmpty) throw const FormatException('Paste a cURL command');
  if (input.startsWith(r'$ ')) input = input.substring(2).trimLeft();
  final tokens = _tokenizeShell(input);
  if (tokens.isEmpty) throw const FormatException('Paste a cURL command');

  var index = 0;
  final first = tokens.first.toLowerCase();
  if (first == 'curl' || first.endsWith('/curl') || first.endsWith(r'\curl') || first.endsWith('curl.exe')) {
    index = 1;
  }

  String? explicitMethod;
  String? url;
  final headers = <({String name, String value})>[];
  final dataParts = <String>[];
  var forceGet = false;
  var headFlag = false;
  var jsonFlag = false;

  String nextValue(String flag) {
    if (index + 1 >= tokens.length) throw FormatException('Missing value for $flag');
    return tokens[++index];
  }

  void addHeaderLine(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    final colon = trimmed.indexOf(':');
    if (colon <= 0) return;
    final name = trimmed.substring(0, colon).trim();
    final value = trimmed.substring(colon + 1).trim();
    if (name.isEmpty) return;
    headers.add((name: name, value: value));
  }

  bool hasHeader(String target) {
    final lower = target.toLowerCase();
    return headers.any((h) => h.name.toLowerCase() == lower);
  }

  String encodeUrlData(String value) {
    final eq = value.indexOf('=');
    if (eq >= 0) {
      final key = value.substring(0, eq);
      final part = value.substring(eq + 1);
      if (key.isEmpty) return Uri.encodeQueryComponent(part);
      return '$key=${Uri.encodeQueryComponent(part)}';
    }
    return Uri.encodeQueryComponent(value);
  }

  while (index < tokens.length) {
    final token = tokens[index];
    if (token == '--') {
      index++;
      while (index < tokens.length) {
        url ??= tokens[index];
        index++;
      }
      break;
    }

    // Handle --flag=value long form.
    String flag = token;
    String? inlineValue;
    if (token.startsWith('--') && token.contains('=')) {
      final eq = token.indexOf('=');
      flag = token.substring(0, eq);
      inlineValue = token.substring(eq + 1);
    }

    String takeValue() => inlineValue ?? nextValue(flag);

    if (flag == '-X' || flag == '--request') {
      explicitMethod = takeValue().trim().toUpperCase();
    } else if (token.startsWith('-X') && token.length > 2) {
      explicitMethod = token.substring(2).trim().toUpperCase();
    } else if (flag == '-H' || flag == '--header') {
      addHeaderLine(takeValue());
    } else if (flag == '-A' || flag == '--user-agent') {
      headers.add((name: 'User-Agent', value: takeValue()));
    } else if (flag == '-e' || flag == '--referer') {
      headers.add((name: 'Referer', value: takeValue()));
    } else if (flag == '-b' || flag == '--cookie') {
      final cookie = takeValue().trim();
      if (cookie.contains('=')) headers.add((name: 'Cookie', value: cookie));
    } else if (flag == '-u' || flag == '--user') {
      final credentials = takeValue();
      headers.add((name: 'Authorization', value: 'Basic ${base64.encode(utf8.encode(credentials))}'));
    } else if (_dataFlags.contains(flag)) {
      final value = takeValue();
      dataParts.add(flag == '--data-urlencode' ? encodeUrlData(value) : value);
    } else if (flag == '--json') {
      dataParts.add(takeValue());
      jsonFlag = true;
    } else if (flag == '-G' || flag == '--get') {
      forceGet = true;
    } else if (flag == '-I' || flag == '--head') {
      headFlag = true;
    } else if (flag == '--url') {
      url = takeValue().trim();
    } else if (_ignoredValueFlags.contains(flag)) {
      takeValue();
    } else if (token.startsWith('-')) {
      // Ignore boolean / combined short flags such as -sSL, -k, --compressed, --http2.
      if (!token.startsWith('--') && token.length > 2) {
        if (token.contains('G')) forceGet = true;
        if (token.contains('I')) headFlag = true;
      }
    } else {
      if (url == null || (!_looksLikeHttpUrl(url) && _looksLikeHttpUrl(token))) {
        url = token.trim();
      }
    }
    index++;
  }

  if (url == null || url.isEmpty) {
    throw const FormatException('No valid HTTP(S) URL found in cURL command');
  }
  var resolvedUrl = url;
  if (!_looksLikeHttpUrl(resolvedUrl)) {
    resolvedUrl = 'https://$resolvedUrl';
  }
  final parsedUri = Uri.tryParse(resolvedUrl);
  if (parsedUri == null || !(parsedUri.scheme == 'http' || parsedUri.scheme == 'https') || parsedUri.host.isEmpty) {
    throw const FormatException('No valid HTTP(S) URL found in cURL command');
  }

  var body = dataParts.join('&');
  if (forceGet && body.isNotEmpty) {
    final sep = resolvedUrl.contains('?') ? '&' : '?';
    resolvedUrl = '$resolvedUrl$sep$body';
    body = '';
  }

  final method = forceGet
      ? (explicitMethod ?? 'GET')
      : explicitMethod ?? (headFlag ? 'HEAD' : (body.isNotEmpty || jsonFlag ? 'POST' : 'GET'));

  if (jsonFlag) {
    if (!hasHeader('Content-Type')) headers.add((name: 'Content-Type', value: 'application/json'));
    if (!hasHeader('Accept')) headers.add((name: 'Accept', value: 'application/json'));
  } else if (body.isNotEmpty && !hasHeader('Content-Type')) {
    headers.add((name: 'Content-Type', value: 'application/x-www-form-urlencoded'));
  }

  return ParsedCurlRequest(method: method, url: resolvedUrl, headers: headers, body: body);
}

bool _looksLikeHttpUrl(String value) {
  final lower = value.toLowerCase();
  return lower.startsWith('http://') || lower.startsWith('https://');
}

List<String> _tokenizeShell(String input) {
  final tokens = <String>[];
  final current = StringBuffer();
  var inToken = false;
  var i = 0;

  void flush() {
    if (inToken) {
      tokens.add(current.toString());
      current.clear();
      inToken = false;
    }
  }

  while (i < input.length) {
    final ch = input[i];
    // Whitespace separates tokens.
    if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
      flush();
      i++;
      continue;
    }
    // Line continuation: backslash or Windows caret followed by newline.
    if ((ch == r'\' || ch == '^') && i + 1 < input.length && (input[i + 1] == '\n' || input[i + 1] == '\r')) {
      i += 2;
      if (i < input.length && input[i - 1] == '\r' && input[i] == '\n') i++;
      continue;
    }
    // ANSI-C quoting: $'...'
    if (ch == r'$' && i + 1 < input.length && input[i + 1] == "'") {
      inToken = true;
      i += 2;
      var closed = false;
      while (i < input.length) {
        final c = input[i];
        if (c == "'") {
          closed = true;
          i++;
          break;
        }
        if (c == r'\' && i + 1 < input.length) {
          final next = input[++i];
          switch (next) {
            case 'n': current.write('\n');
            case 'r': current.write('\r');
            case 't': current.write('\t');
            case "'": current.write("'");
            case '"': current.write('"');
            case r'\': current.write(r'\');
            case 'x' when i + 2 < input.length:
              final hex = int.tryParse(input.substring(i + 1, i + 3), radix: 16);
              if (hex != null) {
                current.writeCharCode(hex);
                i += 2;
              } else {
                current.write(r'\x');
              }
            case 'u' when i + 4 < input.length:
              final hex = int.tryParse(input.substring(i + 1, i + 5), radix: 16);
              if (hex != null) {
                current.writeCharCode(hex);
                i += 4;
              } else {
                current.write(r'\u');
              }
            default:
              current.write(next);
          }
          i++;
          continue;
        }
        current.write(c);
        i++;
      }
      if (!closed) throw const FormatException('Unterminated quote in cURL command');
      continue;
    }
    // Single-quoted literal string.
    if (ch == "'") {
      inToken = true;
      i++;
      final end = input.indexOf("'", i);
      if (end < 0) throw const FormatException('Unterminated quote in cURL command');
      current.write(input.substring(i, end));
      i = end + 1;
      continue;
    }
    // Double-quoted string with limited shell escaping.
    if (ch == '"') {
      inToken = true;
      i++;
      var closed = false;
      while (i < input.length) {
        final c = input[i];
        if (c == '"') {
          closed = true;
          i++;
          break;
        }
        if (c == r'\' && i + 1 < input.length) {
          final next = input[i + 1];
          if (next == '\n' || next == '\r') {
            i += 2;
            if (i < input.length && next == '\r' && input[i] == '\n') i++;
            continue;
          }
          if (next == '"' || next == r'\' || next == r'$' || next == '`') {
            current.write(next);
            i += 2;
            continue;
          }
        }
        current.write(c);
        i++;
      }
      if (!closed) throw const FormatException('Unterminated quote in cURL command');
      continue;
    }
    // Unquoted backslash escape.
    if (ch == r'\' && i + 1 < input.length) {
      inToken = true;
      current.write(input[i + 1]);
      i += 2;
      continue;
    }
    inToken = true;
    current.write(ch);
    i++;
  }
  flush();
  return tokens;
}
