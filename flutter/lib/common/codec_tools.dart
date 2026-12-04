import 'dart:convert';

import 'http_message.dart';

enum CodecTool {
  base64,
  url,
  json,
  jwt,
  hex,
  unicode,
  timestamp,
}

class CodecResult {
  const CodecResult({
    this.output = '',
    this.error,
    this.detail = '',
  });

  final String output;
  final String? error;
  final String detail;

  bool get hasError => error != null && error!.isNotEmpty;
}

extension CodecToolMeta on CodecTool {
  String get label => switch (this) {
    CodecTool.base64 => 'Base64',
    CodecTool.url => 'URL',
    CodecTool.json => 'JSON',
    CodecTool.jwt => 'JWT',
    CodecTool.hex => 'Hex',
    CodecTool.unicode => 'Unicode',
    CodecTool.timestamp => 'Timestamp',
  };

  bool get bidirectional => switch (this) {
    CodecTool.jwt || CodecTool.timestamp => false,
    _ => true,
  };

  String get decodeLabel => switch (this) {
    CodecTool.json => 'Format',
    _ => 'Decode',
  };

  String get encodeLabel => switch (this) {
    CodecTool.json => 'Minify',
    _ => 'Encode',
  };

  String get hint => switch (this) {
    CodecTool.base64 => 'SGVsbG8gQi1ib3g=',
    CodecTool.url => 'hello%20world%3Ffoo%3Dbar',
    CodecTool.json => '{"hello":"world","items":[1,2]}',
    CodecTool.jwt => 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.sig',
    CodecTool.hex => '48 65 6c 6c 6f',
    CodecTool.unicode => '\\u4f60\\u597d',
    CodecTool.timestamp => '1700000000 or 2026-06-01T12:00:00Z',
  };
}

String _bytesToHex(List<int> bytes, {String separator = ' '}) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(separator);

CodecResult _runBase64(String input, {required bool encode}) {
  if (encode) {
    final encodedBytes = utf8.encode(input);
    return CodecResult(
      output: base64.encode(encodedBytes),
      detail: '${encodedBytes.length} B',
    );
  }
  final compact = input.replaceAll(RegExp(r'\s+'), '');
  if (compact.isEmpty) return const CodecResult();
  final normalized = compact.replaceAll('-', '+').replaceAll('_', '/');
  final rem = normalized.length % 4;
  if (rem == 1) {
    return const CodecResult(error: 'Invalid Base64 length');
  }
  final padded = rem == 0 ? normalized : normalized.padRight(normalized.length + (4 - rem), '=');
  try {
    final decoded = base64.decode(padded);
    try {
      return CodecResult(
        output: utf8.decode(decoded),
        detail: '${decoded.length} B',
      );
    } on FormatException {
      return CodecResult(
        output: _bytesToHex(decoded),
        detail: 'Binary (${decoded.length} B)',
      );
    }
  } on FormatException {
    return const CodecResult(error: 'Invalid Base64 input');
  }
}

CodecResult _runUrl(String input, {required bool encode}) {
  if (encode) {
    return CodecResult(output: Uri.encodeComponent(input));
  }
  try {
    return CodecResult(output: Uri.decodeComponent(input));
  } on ArgumentError {
    return const CodecResult(error: 'Invalid URL percent-encoding');
  }
}

CodecResult _runJson(String input, {required bool encode}) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return const CodecResult();
  try {
    final parsed = jsonDecode(trimmed);
    if (encode) {
      return CodecResult(output: jsonEncode(parsed));
    }
    final formatted = formatCapturedJson(trimmed) ?? const JsonEncoder.withIndent('  ').convert(parsed);
    return CodecResult(output: formatted);
  } on FormatException {
    return const CodecResult(error: 'Invalid JSON input');
  }
}

CodecResult _runJwt(String input, {DateTime? now}) {
  final token = parseJwt(input);
  if (token == null) {
    return const CodecResult(error: 'Invalid JWT token');
  }
  final reference = (now ?? DateTime.now()).toUtc();
  final lines = <String>[
    '=== Header ===',
    token.headerJson,
    '',
    '=== Payload ===',
    token.payloadJson,
  ];
  final meta = <String>[];
  void add(String label, String value) {
    if (value.isNotEmpty) meta.add('$label: $value');
  }
  add('Algorithm', token.algorithm);
  add('Type', token.tokenType);
  add('Key ID', token.keyId);
  add('Issuer', token.issuer);
  add('Subject', token.subject);
  add('Audience', token.audience);
  if (token.issuedAt != null) add('Issued At', token.issuedAt!.toUtc().toIso8601String());
  if (token.notBefore != null) add('Not Before', token.notBefore!.toUtc().toIso8601String());
  if (token.expiresAt != null) {
    final status = token.isExpiredAt(reference)
        ? 'Expired'
        : token.isNotYetValidAt(reference)
            ? 'Not yet valid'
            : 'Valid';
    add('Expires At', '${token.expiresAt!.toUtc().toIso8601String()} ($status)');
  }
  if (token.signature.isNotEmpty) add('Signature', token.signature);
  if (meta.isNotEmpty) {
    lines
      ..add('')
      ..add('=== Claims ===')
      ..addAll(meta);
  }
  return CodecResult(
    output: lines.join('\n'),
    detail: token.algorithm,
  );
}

CodecResult _runHex(String input, {required bool encode}) {
  if (encode) {
    final data = utf8.encode(input);
    return CodecResult(
      output: _bytesToHex(data),
      detail: '${data.length} B',
    );
  }
  final cleaned = input
      .replaceAll(RegExp(r'0[xX]'), '')
      .replaceAll(RegExp(r'[\s:,\-_]+'), '');
  if (cleaned.isEmpty) return const CodecResult();
  if (cleaned.length.isOdd || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(cleaned)) {
    return const CodecResult(error: 'Invalid hexadecimal input');
  }
  final bytes = <int>[];
  for (var i = 0; i < cleaned.length; i += 2) {
    bytes.add(int.parse(cleaned.substring(i, i + 2), radix: 16));
  }
  try {
    return CodecResult(output: utf8.decode(bytes), detail: '${bytes.length} B');
  } on FormatException {
    return CodecResult(output: latin1.decode(bytes), detail: 'Binary (${bytes.length} B)');
  }
}

CodecResult _runUnicode(String input, {required bool encode}) {
  if (encode) {
    final buffer = StringBuffer();
    for (final unit in input.codeUnits) {
      if (unit >= 0x20 && unit <= 0x7E) {
        buffer.writeCharCode(unit);
      } else {
        buffer.write(r'\u');
        buffer.write(unit.toRadixString(16).padLeft(4, '0'));
      }
    }
    return CodecResult(output: buffer.toString());
  }
  final regex = RegExp(r'\\u([0-9a-fA-F]{4})');
  final units = <int>[];
  var cursor = 0;
  for (final match in regex.allMatches(input)) {
    if (match.start > cursor) {
      units.addAll(input.substring(cursor, match.start).codeUnits);
    }
    units.add(int.parse(match.group(1)!, radix: 16));
    cursor = match.end;
  }
  if (cursor < input.length) {
    units.addAll(input.substring(cursor).codeUnits);
  }
  return CodecResult(output: String.fromCharCodes(units));
}

CodecResult _runTimestamp(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return const CodecResult();
  DateTime? dt;
  String detected = '';
  if (RegExp(r'^-?\d+$').hasMatch(trimmed)) {
    final value = int.tryParse(trimmed);
    if (value == null) return const CodecResult(error: 'Invalid timestamp');
    final isMillis = value.abs() >= 100000000000;
    final ms = isMillis ? value : value * 1000;
    if (ms.abs() > 8640000000000000) {
      return const CodecResult(error: 'Timestamp out of range');
    }
    dt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    detected = isMillis ? 'Milliseconds' : 'Seconds';
  } else {
    dt = DateTime.tryParse(trimmed)?.toUtc();
    if (dt == null) return const CodecResult(error: 'Enter Unix epoch or ISO-8601 date');
    detected = 'ISO-8601';
  }
  final seconds = (dt.millisecondsSinceEpoch / 1000).floor();
  final localStr = dt.toLocal().toString().split('.').first;
  return CodecResult(
    output: [
      'UTC: ${dt.toUtc().toIso8601String()}',
      'Local: $localStr',
      'Seconds: $seconds',
      'Milliseconds: ${dt.millisecondsSinceEpoch}',
    ].join('\n'),
    detail: detected,
  );
}

CodecResult runCodecTool(
  CodecTool tool,
  String input, {
  required bool encode,
  DateTime? now,
}) {
  if (input.isEmpty) return const CodecResult();
  return switch (tool) {
    CodecTool.base64 => _runBase64(input, encode: encode),
    CodecTool.url => _runUrl(input, encode: encode),
    CodecTool.json => _runJson(input, encode: encode),
    CodecTool.jwt => _runJwt(input, now: now),
    CodecTool.hex => _runHex(input, encode: encode),
    CodecTool.unicode => _runUnicode(input, encode: encode),
    CodecTool.timestamp => _runTimestamp(input),
  };
}
