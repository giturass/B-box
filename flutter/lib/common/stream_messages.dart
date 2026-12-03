import '../box.dart';

final _structuredStreamQuery = RegExp(
  r'(?:^|\s)-?(?:body|reqbody|resbody|min-bytes|max-bytes|size|min-ms|max-ms|duration):',
  caseSensitive: false,
);

/// Converts a user-typed stream message filter into a `capture.query` string.
///
/// Structured filter prefixes (`body:`, `min-bytes:`, etc.) pass through as-is;
/// plain text is wrapped in `body:...` so searching inside a WebSocket or TCP
/// timeline matches actual message payloads rather than repeating the parent URL.
String buildStreamMessageQuery(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  if (_structuredStreamQuery.hasMatch(trimmed)) return trimmed;
  if (!trimmed.contains('"')) return 'body:"$trimmed"';
  if (!trimmed.contains("'")) return "body:'$trimmed'";
  final words = trimmed.split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  return words.map((w) => 'body:${w.replaceAll('"', '').replaceAll("'", '')}').where((w) => w != 'body:').join(' ');
}

/// Aggregated statistics for a loaded stream message timeline slice.
class StreamTimelineStats {
  const StreamTimelineStats({
    required this.total,
    required this.loaded,
    required this.clientCount,
    required this.serverCount,
    required this.totalBytes,
  });

  final int total;
  final int loaded;
  final int clientCount;
  final int serverCount;
  final int totalBytes;
}

StreamTimelineStats summarizeStreamMessages(List<Json> items, {int? total}) {
  var clientCount = 0;
  var serverCount = 0;
  var totalBytes = 0;
  for (final item in items) {
    final dir = item['direction']?.toString();
    if (dir == 'client') {
      clientCount++;
    } else if (dir == 'server') {
      serverCount++;
    }
    totalBytes += (item['bytes'] as num?)?.toInt() ?? 0;
  }
  return StreamTimelineStats(
    total: total ?? items.length,
    loaded: items.length,
    clientCount: clientCount,
    serverCount: serverCount,
    totalBytes: totalBytes,
  );
}

/// Formats a millisecond Unix timestamp as `HH:mm:ss.SSS` in local time.
String formatStreamTimestamp(dynamic startedAt) {
  if (startedAt is! num || startedAt <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(startedAt.toInt());
  String two(int v) => v.toString().padLeft(2, '0');
  String three(int v) => v.toString().padLeft(3, '0');
  return '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}.${three(dt.millisecond)}';
}

/// Formats elapsed time between a message and its parent stream handshake.
String formatStreamDelta(dynamic startedAt, dynamic baselineMs) {
  if (startedAt is! num || baselineMs is! num || startedAt <= 0 || baselineMs <= 0) return '';
  final delta = startedAt.toInt() - baselineMs.toInt();
  if (delta < 0) return '';
  if (delta < 1000) return '+$delta ms';
  if (delta < 60000) return '+${(delta / 1000).toStringAsFixed(2)} s';
  final minutes = delta ~/ 60000;
  final seconds = ((delta % 60000) / 1000).toStringAsFixed(1);
  return '+${minutes}m ${seconds}s';
}
