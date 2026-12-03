import 'dart:convert';
import 'dart:typed_data';
import 'package:b_box_ui/common/http_message.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('JSON formatting preserves exact numbers, duplicate keys and escapes', () {
    const source = r'{"id":123456789012345678901234567890,"n":1.2300e+04,"same":1,"same":2,"text":"a\\b\"{},:\u4f60","items":[{},[],true,null]}';
    expect(formatCapturedJson(source), r'''{
  "id": 123456789012345678901234567890,
  "n": 1.2300e+04,
  "same": 1,
  "same": 2,
  "text": "a\\b\"{},:\u4f60",
  "items": [
    {},
    [],
    true,
    null
  ]
}''');
    expect(formatCapturedJson('  { "empty" : [ ] }\r\n'), '{\n  "empty": []\n}');
  });

  test('partial and invalid JSON stays raw', () {
    for (final source in ['{"unfinished":', '[1,]', '{"line":"\n"}', '<html>body</html>', 'plain text']) {
      expect(formatCapturedJson(source), isNull, reason: source);
    }

  });


  test('large and nested captured JSON can be formatted', () {
    for (final source in ['${'[' * 65}0${']' * 65}', '["${'a' * 65536}"]',
      '${'[' * 64}${List.filled(3000, '0').join(',')}${']' * 64}']) {
      final formatted = formatCapturedJson(source);
      expect(formatted, isNotNull);
      expect(formatted!.replaceAll(RegExp(r'\s'), ''), source);
    }
  });

  test('body-page formatting falls back before allocating excessive indentation', () {
    final source = '${'[' * 2048}0${']' * 2048}';
    expect(formatCapturedJson(source, maxOutputLength: 65536), isNull);
    expect(formatCapturedJson('{"ok":true}', maxOutputLength: 65536), '{\n  "ok": true\n}');
  });

  test('request cookies keep repeated names, empty values and embedded equals', () {
    final cookies = capturedCookies([
      {'name': 'cOoKiE', 'value': 'token=abc==; empty=; quoted="a=b"; token=second; invalid'},
      {'name': 'Set-Cookie', 'value': 'ignored=response'},
    ], response: false);
    expect(cookies.map((cookie) => cookie.name), ['token', 'empty', 'quoted', 'token']);
    expect(cookies.map((cookie) => cookie.value), ['abc==', '', '"a=b"', 'second']);
    expect(cookies.first.raw, 'token=abc==');
    expect(cookies.every((cookie) => cookie.attributes.isEmpty), isTrue);
  });

  test('response cookies preserve separate headers and Expires commas', () {
    const first = 'session=abc==; Expires=Wed, 09 Jun 2027 10:18:14 GMT; Path=/; Secure; HttpOnly; SameSite=None';
    const second = 'session=other; Path=/api';
    final cookies = capturedCookies([
      {'name': 'Set-Cookie', 'value': first},
      {'name': 'set-cookie', 'value': second},
      {'name': 'Cookie', 'value': 'ignored=request'},
    ], response: true);
    expect(cookies.map((cookie) => cookie.name), ['session', 'session']);
    expect(cookies.map((cookie) => cookie.raw), [first, second]);
    expect(cookies.first.attributes, ['Expires=Wed, 09 Jun 2027 10:18:14 GMT', 'Path=/', 'Secure', 'HttpOnly', 'SameSite=None']);
    expect(cookies.last.value, 'other');
  });

  test('content type lookup uses case insensitive header names', () {
    expect(capturedHeader([{'name': 'CONTENT-type', 'value': 'application/problem+json; charset=utf-8'}], 'content-type'),
      'application/problem+json; charset=utf-8');
    expect(capturedHeader([], 'Content-Type'), '');
  });

  test('URL query parser preserves order, repeated names, fragments and invalid escapes', () {
    final params = capturedQueryParams('https://api.test/search?q=hello+world&tag=a&tag=b&empty=&flag&bad=%ZZ#section');
    expect(params.map((p) => p.name), ['q', 'tag', 'tag', 'empty', 'flag', 'bad']);
    expect(params.map((p) => p.value), ['hello world', 'a', 'b', '', '', '%ZZ']);
    expect(capturedQueryParams('https://api.test/no-query'), isEmpty);
    expect(capturedQueryParams('https://api.test/path?#frag'), isEmpty);
  });

  test('URL-encoded form parser decodes pairs and trims trailing newlines', () {
    final fields = parseUrlEncodedForm('user=alice%40test&role=admin&role=ops&note=a+b\r\n');
    expect(fields.map((f) => f.name), ['user', 'role', 'role', 'note']);
    expect(fields.map((f) => f.value), ['alice@test', 'admin', 'ops', 'a b']);
    expect(parseUrlEncodedForm(''), isEmpty);
  });

  test('multipart parser extracts text fields and binary file attachments', () {
    const header = 'multipart/form-data; boundary="----WebKitFormBoundary7MA4YWxkTrZu0gW"';
    final boundary = multipartBoundary(header);
    expect(boundary, '----WebKitFormBoundary7MA4YWxkTrZu0gW');
    final payload = BytesBuilder()
      ..add(utf8.encode('------WebKitFormBoundary7MA4YWxkTrZu0gW\r\n'
          'Content-Disposition: form-data; name="meta"\r\n'
          'Content-Type: application/json\r\n\r\n'
          '{"ok":true}\r\n'
          '------WebKitFormBoundary7MA4YWxkTrZu0gW\r\n'
          'Content-Disposition: form-data; name="avatar"; filename="pic.png"\r\n'
          'Content-Type: image/png\r\n\r\n'))
      ..add(const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0xff])
      ..add(utf8.encode('\r\n------WebKitFormBoundary7MA4YWxkTrZu0gW--\r\n'));
    final parts = parseMultipartFormData(payload.toBytes(), boundary!);
    expect(parts, hasLength(2));
    expect(parts.first.name, 'meta');
    expect(parts.first.isFile, isFalse);
    expect(parts.first.textValue, '{"ok":true}');
    expect(parts.last.name, 'avatar');
    expect(parts.last.filename, 'pic.png');
    expect(parts.last.isFile, isTrue);
    expect(parts.last.contentType, 'image/png');
    expect(parts.last.byteLength, 10);
    expect(parts.last.textValue, isNull);
  });

  test('SSE parser splits events, joins multi-line data and skips comments', () {
    const stream = ': keep-alive\n\n'
        'id: 42\n'
        'event: delta\n'
        'retry: 3000\n'
        'data: {"text":"hi"}\n\n'
        'data: line 1\n'
        'data: line 2\n\n';
    final events = parseSseEvents(stream);
    expect(events, hasLength(2));
    expect(events.first.index, 1);
    expect(events.first.id, '42');
    expect(events.first.event, 'delta');
    expect(events.first.retry, 3000);
    expect(events.first.data, '{"text":"hi"}');
    expect(events.last.index, 2);
    expect(events.last.event, '');
    expect(events.last.data, 'line 1\nline 2');
  });
}
