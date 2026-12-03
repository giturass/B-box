import 'dart:convert';

enum DiffKind { unchanged, added, removed, changed }

enum LineDiffKind { equal, added, removed }

class FieldDiffRow {
  const FieldDiffRow({
    required this.label,
    required this.left,
    required this.right,
    required this.kind,
  });

  final String label;
  final String left;
  final String right;
  final DiffKind kind;
}

class HeaderDiffRow {
  const HeaderDiffRow({
    required this.name,
    required this.left,
    required this.right,
    required this.kind,
  });

  final String name;
  final String left;
  final String right;
  final DiffKind kind;
}

class LineDiffRow {
  const LineDiffRow({
    required this.kind,
    required this.text,
    this.leftLine,
    this.rightLine,
  });

  final LineDiffKind kind;
  final String text;
  final int? leftLine;
  final int? rightLine;
}

class TextDiffResult {
  const TextDiffResult({
    required this.lines,
    required this.addedCount,
    required this.removedCount,
    this.truncated = false,
  });

  final List<LineDiffRow> lines;
  final int addedCount;
  final int removedCount;
  final bool truncated;

  bool get hasChanges => addedCount > 0 || removedCount > 0;
}

Map<String, dynamic> _asMap(Object? value) =>
    value is Map ? value.map((k, v) => MapEntry(k.toString(), v)) : const {};

/// Compares summary metadata fields between two captured HTTP detail records.
List<FieldDiffRow> computeOverviewDiff(Map<String, dynamic> left, Map<String, dynamic> right) {
  final leftReq = _asMap(left['request']), rightReq = _asMap(right['request']);
  final leftRes = _asMap(left['response']), rightRes = _asMap(right['response']);
  final leftMeta = _asMap(left['metadata']), rightMeta = _asMap(right['metadata']);

  String statusText(Map<String, dynamic> res) {
    final status = (res['status'] as num?)?.toInt() ?? 0;
    if (status <= 0) return '';
    final reason = (res['statusText'] as String? ?? '').trim();
    return reason.isEmpty ? '$status' : '$status $reason';
  }

  String durationText(Map<String, dynamic> record) {
    final ms = (record['durationMs'] as num?)?.toDouble();
    if (ms == null || ms < 0) return '';
    return ms >= 1000 ? '${(ms / 1000).toStringAsFixed(2)} s' : '${ms.round()} ms';
  }

  String bytesText(Map<String, dynamic> msg) {
    final total = (msg['bodyBytes'] as num?)?.toInt() ?? (msg['capturedBytes'] as num?)?.toInt();
    if (total == null) return '';
    return '$total B';
  }

  final pairs = <(String, String, String)>[
    ('Method', leftReq['method']?.toString() ?? '', rightReq['method']?.toString() ?? ''),
    ('URL', leftReq['url']?.toString() ?? '', rightReq['url']?.toString() ?? ''),
    ('Protocol', leftReq['protocol']?.toString() ?? '', rightReq['protocol']?.toString() ?? ''),
    ('Status', statusText(leftRes), statusText(rightRes)),
    ('Duration', durationText(left), durationText(right)),
    ('Request size', bytesText(leftReq), bytesText(rightReq)),
    ('Response size', bytesText(leftRes), bytesText(rightRes)),
    ('Host', leftMeta['host']?.toString() ?? '', rightMeta['host']?.toString() ?? ''),
    ('Error', left['error']?.toString() ?? '', right['error']?.toString() ?? ''),
  ];

  final rows = <FieldDiffRow>[];
  for (final (label, a, b) in pairs) {
    if (a.isEmpty && b.isEmpty) continue;
    final kind = a == b
        ? DiffKind.unchanged
        : a.isEmpty
            ? DiffKind.added
            : b.isEmpty
                ? DiffKind.removed
                : DiffKind.changed;
    rows.add(FieldDiffRow(label: label, left: a, right: b, kind: kind));
  }
  return rows;
}

/// Compares request or response header lists case-insensitively while preserving order.
List<HeaderDiffRow> computeHeaderDiff(
  List<Map<String, dynamic>> leftHeaders,
  List<Map<String, dynamic>> rightHeaders,
) {
  final order = <String>[];
  final displayNames = <String, String>{};
  final leftValues = <String, List<String>>{};
  final rightValues = <String, List<String>>{};

  void collect(List<Map<String, dynamic>> source, Map<String, List<String>> target) {
    for (final header in source) {
      final rawName = (header['name']?.toString() ?? '').trim();
      if (rawName.isEmpty) continue;
      final key = rawName.toLowerCase();
      if (!displayNames.containsKey(key)) {
        displayNames[key] = rawName;
        order.add(key);
      }
      target.putIfAbsent(key, () => <String>[]).add(header['value']?.toString() ?? '');
    }
  }

  collect(leftHeaders, leftValues);
  collect(rightHeaders, rightValues);

  final result = <HeaderDiffRow>[];
  for (final key in order) {
    final l = leftValues[key];
    final r = rightValues[key];
    final leftJoined = l == null ? '' : l.join('\n');
    final rightJoined = r == null ? '' : r.join('\n');
    final DiffKind kind;
    if (l == null) {
      kind = DiffKind.added;
    } else if (r == null) {
      kind = DiffKind.removed;
    } else if (leftJoined == rightJoined) {
      kind = DiffKind.unchanged;
    } else {
      kind = DiffKind.changed;
    }
    result.add(HeaderDiffRow(
      name: displayNames[key]!,
      left: leftJoined,
      right: rightJoined,
      kind: kind,
    ));
  }
  return result;
}

/// Optionally pretty-prints JSON text so minified JSON payloads diff cleanly by line.
String formatBodyForDiff(String text, {bool prettyJson = true}) {
  if (!prettyJson) return text;
  final trimmed = text.trim();
  if (trimmed.isEmpty) return text;
  final first = trimmed[0];
  if (first != '{' && first != '[') return text;
  try {
    final decoded = jsonDecode(trimmed);
    return const JsonEncoder.withIndent('  ').convert(decoded);
  } catch (_) {
    return text;
  }
}

/// Computes a unified line-by-line diff between [leftText] and [rightText].
/// Trims common prefix/suffix first and caps DP matrix work for very large bodies.
TextDiffResult computeTextLineDiff(String leftText, String rightText, {int maxLines = 400}) {
  final leftNorm = leftText.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final rightNorm = rightText.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (leftNorm.isEmpty && rightNorm.isEmpty) {
    return const TextDiffResult(lines: [], addedCount: 0, removedCount: 0);
  }
  final leftLines = leftNorm.isEmpty ? const <String>[] : leftNorm.split('\n');
  final rightLines = rightNorm.isEmpty ? const <String>[] : rightNorm.split('\n');

  var prefix = 0;
  final minLen = leftLines.length < rightLines.length ? leftLines.length : rightLines.length;
  while (prefix < minLen && leftLines[prefix] == rightLines[prefix]) {
    prefix++;
  }

  var suffix = 0;
  while (suffix < minLen - prefix &&
      leftLines[leftLines.length - 1 - suffix] == rightLines[rightLines.length - 1 - suffix]) {
    suffix++;
  }

  final rows = <LineDiffRow>[];
  for (var i = 0; i < prefix; i++) {
    rows.add(LineDiffRow(kind: LineDiffKind.equal, leftLine: i + 1, rightLine: i + 1, text: leftLines[i]));
  }

  final leftMidStart = prefix;
  final leftMidEnd = leftLines.length - suffix;
  final rightMidStart = prefix;
  final rightMidEnd = rightLines.length - suffix;
  final m = leftMidEnd - leftMidStart;
  final n = rightMidEnd - rightMidStart;

  var added = 0;
  var removed = 0;
  var truncated = false;

  if (m == 0 && n > 0) {
    for (var j = 0; j < n; j++) {
      rows.add(LineDiffRow(kind: LineDiffKind.added, rightLine: rightMidStart + j + 1, text: rightLines[rightMidStart + j]));
      added++;
    }
  } else if (n == 0 && m > 0) {
    for (var i = 0; i < m; i++) {
      rows.add(LineDiffRow(kind: LineDiffKind.removed, leftLine: leftMidStart + i + 1, text: leftLines[leftMidStart + i]));
      removed++;
    }
  } else if (m > 0 && n > 0) {
    if (m * n <= maxLines * maxLines) {
      // Standard LCS dynamic programming table on the trimmed middle slice.
      final cols = n + 1;
      final dp = List<int>.filled((m + 1) * cols, 0);
      for (var i = m - 1; i >= 0; i--) {
        final li = leftLines[leftMidStart + i];
        final rowOffset = i * cols;
        final nextRowOffset = (i + 1) * cols;
        for (var j = n - 1; j >= 0; j--) {
          if (li == rightLines[rightMidStart + j]) {
            dp[rowOffset + j] = dp[nextRowOffset + j + 1] + 1;
          } else {
            final down = dp[nextRowOffset + j];
            final right = dp[rowOffset + j + 1];
            dp[rowOffset + j] = down >= right ? down : right;
          }
        }
      }
      var i = 0;
      var j = 0;
      while (i < m && j < n) {
        if (leftLines[leftMidStart + i] == rightLines[rightMidStart + j]) {
          rows.add(LineDiffRow(
            kind: LineDiffKind.equal,
            leftLine: leftMidStart + i + 1,
            rightLine: rightMidStart + j + 1,
            text: leftLines[leftMidStart + i],
          ));
          i++;
          j++;
        } else if (dp[(i + 1) * cols + j] >= dp[i * cols + j + 1]) {
          rows.add(LineDiffRow(kind: LineDiffKind.removed, leftLine: leftMidStart + i + 1, text: leftLines[leftMidStart + i]));
          removed++;
          i++;
        } else {
          rows.add(LineDiffRow(kind: LineDiffKind.added, rightLine: rightMidStart + j + 1, text: rightLines[rightMidStart + j]));
          added++;
          j++;
        }
      }
      while (i < m) {
        rows.add(LineDiffRow(kind: LineDiffKind.removed, leftLine: leftMidStart + i + 1, text: leftLines[leftMidStart + i]));
        removed++;
        i++;
      }
      while (j < n) {
        rows.add(LineDiffRow(kind: LineDiffKind.added, rightLine: rightMidStart + j + 1, text: rightLines[rightMidStart + j]));
        added++;
        j++;
      }
    } else {
      truncated = true;
      final leftCap = m < maxLines ? m : maxLines;
      final rightCap = n < maxLines ? n : maxLines;
      for (var i = 0; i < leftCap; i++) {
        rows.add(LineDiffRow(kind: LineDiffKind.removed, leftLine: leftMidStart + i + 1, text: leftLines[leftMidStart + i]));
        removed++;
      }
      for (var j = 0; j < rightCap; j++) {
        rows.add(LineDiffRow(kind: LineDiffKind.added, rightLine: rightMidStart + j + 1, text: rightLines[rightMidStart + j]));
        added++;
      }
    }
  }

  for (var s = 0; s < suffix; s++) {
    final li = leftLines.length - suffix + s;
    final ri = rightLines.length - suffix + s;
    rows.add(LineDiffRow(kind: LineDiffKind.equal, leftLine: li + 1, rightLine: ri + 1, text: leftLines[li]));
  }

  return TextDiffResult(lines: rows, addedCount: added, removedCount: removed, truncated: truncated);
}
