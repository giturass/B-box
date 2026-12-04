import '../box.dart';
import 'byte_input.dart';
import 'http_message.dart';
import 'request_codegen.dart';

const savedRequestNoBody = 'None';
const savedRequestTextBody = 'Text';
const savedRequestBodyFormats = <String>[savedRequestNoBody, ...byteInputFormats];
const savedRequestPresetMethods = <String>['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'];

class SavedRequestTemplate {
  const SavedRequestTemplate({
    required this.id,
    required this.name,
    this.folder = '',
    required this.method,
    required this.url,
    this.headers = const [],
    this.bodyFormat = savedRequestNoBody,
    this.body = '',
    this.updatedAt = 0,
  });

  final String id;
  final String name;
  final String folder;
  final String method;
  final String url;
  final List<({String name, String value})> headers;
  final String bodyFormat;
  final String body;
  final int updatedAt;

  String get headersText => headers.map((header) => '${header.name}: ${header.value}').join('\n');

  static String defaultName(String method, String url) {
    final upper = method.trim().toUpperCase();
    final trimmedUrl = url.trim();
    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null || uri.host.isEmpty) {
      return upper.isEmpty ? trimmedUrl : '$upper $trimmedUrl'.trim();
    }
    final path = uri.path.isEmpty || uri.path == '/' ? '' : uri.path;
    return '${upper.isEmpty ? 'GET' : upper} ${uri.host}$path';
  }

  factory SavedRequestTemplate.fromJson(Json map) {
    final rawHeaders = rows(map['headers']);
    final parsedHeaders = <({String name, String value})>[];
    for (final header in rawHeaders) {
      final name = (header['name'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      parsedHeaders.add((name: name, value: (header['value'] ?? '').toString()));
    }
    final body = (map['body'] ?? '').toString();
    final rawFormat = (map['bodyFormat'] ?? '').toString().trim();
    final normalizedFormat = rawFormat.toUpperCase() == 'UTF-8' ? savedRequestTextBody : rawFormat;
    final format = savedRequestBodyFormats.contains(normalizedFormat)
        ? normalizedFormat
        : (body.isEmpty ? savedRequestNoBody : byteInputFormats.first);
    final method = ((map['method'] ?? 'GET').toString().trim()).toUpperCase();
    final url = (map['url'] ?? '').toString().trim();
    final name = (map['name'] ?? '').toString().trim();
    return SavedRequestTemplate(
      id: (map['id'] ?? '').toString(),
      name: name.isEmpty ? defaultName(method, url) : name,
      folder: (map['folder'] ?? '').toString().trim(),
      method: method.isEmpty ? 'GET' : method,
      url: url,
      headers: parsedHeaders,
      bodyFormat: format,
      body: format == savedRequestNoBody ? '' : body,
      updatedAt: (map['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }

  Json toJson() => <String, dynamic>{
    if (id.isNotEmpty) 'id': id,
    'name': name,
    'folder': folder,
    'method': method,
    'url': url,
    'headers': [
      for (final header in headers) {'name': header.name, 'value': header.value},
    ],
    'bodyFormat': bodyFormat,
    'body': bodyFormat == savedRequestNoBody ? '' : body,
  };

  SavedRequestTemplate copyWith({
    String? id,
    String? name,
    String? folder,
    String? method,
    String? url,
    List<({String name, String value})>? headers,
    String? bodyFormat,
    String? body,
    int? updatedAt,
  }) => SavedRequestTemplate(
    id: id ?? this.id,
    name: name ?? this.name,
    folder: folder ?? this.folder,
    method: method ?? this.method,
    url: url ?? this.url,
    headers: headers ?? this.headers,
    bodyFormat: bodyFormat ?? this.bodyFormat,
    body: body ?? this.body,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  RequestCodeInput toCodeInput() {
    List<int>? bodyBytes;
    if (bodyFormat != savedRequestNoBody && body.isNotEmpty) {
      try {
        bodyBytes = parseByteInput(bodyFormat, body);
      } on FormatException {
        bodyBytes = null;
      }
    }
    return RequestCodeInput(
      method: method,
      url: url,
      headers: headers,
      bodyBytes: bodyBytes,
    );
  }

  String toCurl() => generateRequestCode(RequestCodeFormat.curl, toCodeInput());

  bool matchesQuery(String query) {
    final trimmed = query.trim().toLowerCase();
    if (trimmed.isEmpty) return true;
    final words = trimmed.split(RegExp(r'\s+')).where((word) => word.isNotEmpty);
    final haystack = StringBuffer()
      ..write(name.toLowerCase())
      ..write(' ')
      ..write(folder.toLowerCase())
      ..write(' ')
      ..write(method.toLowerCase())
      ..write(' ')
      ..write(url.toLowerCase());
    for (final header in headers) {
      haystack
        ..write(' ')
        ..write(header.name.toLowerCase())
        ..write(' ')
        ..write(header.value.toLowerCase());
    }
    final text = haystack.toString();
    return words.every(text.contains);
  }
}

List<({String name, String value})> parseSavedHeadersText(String text) {
  if (text.trim().isEmpty) return const [];
  final parsed = parseHeaderLines(text);
  return [
    for (final header in parsed)
      (
        name: (header['name'] ?? '').toString(),
        value: (header['value'] ?? '').toString(),
      ),
  ];
}

List<String> extractCollectionFolders(List<SavedRequestTemplate> items) {
  final folders = <String>{};
  for (final item in items) {
    if (item.folder.isNotEmpty) folders.add(item.folder);
  }
  final sorted = folders.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return sorted;
}
