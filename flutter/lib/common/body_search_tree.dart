import 'dart:convert';

const jsonTreeMaxBytes = 256 * 1024;
const jsonTreeMaxNodes = 4096;
const jsonTreeMaxDepth = 24;

class BodySearchMatch {
  const BodySearchMatch(this.start, this.end);
  final int start;
  final int end;
}

/// Finds non-overlapping case-insensitive occurrences of [query] in [text].
List<BodySearchMatch> findBodyMatches(String text, String query, {int maxMatches = 2000}) {
  if (text.isEmpty || query.isEmpty || maxMatches <= 0) return const [];
  final haystack = text.toLowerCase();
  final needle = query.toLowerCase();
  if (needle.isEmpty) return const [];
  final matches = <BodySearchMatch>[];
  var index = 0;
  while (matches.length < maxMatches) {
    final found = haystack.indexOf(needle, index);
    if (found < 0) break;
    matches.add(BodySearchMatch(found, found + needle.length));
    index = found + needle.length;
  }
  return matches;
}

/// Estimates vertical scroll fraction (`0.0..1.0`) for character [offset] in [text].
double estimateMatchScrollFraction(String text, int offset) {
  if (text.isEmpty || offset <= 0) return 0;
  final bounded = offset.clamp(0, text.length);
  var totalLines = 1;
  var targetLine = 0;
  for (var i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) {
      totalLines++;
      if (i < bounded) targetLine++;
    }
  }
  if (totalLines <= 1) return 0;
  return (targetLine / (totalLines - 1)).clamp(0.0, 1.0);
}

enum JsonNodeKind { object, array, string, number, boolean, nullValue }

class JsonTreeNode {
  const JsonTreeNode({
    required this.path,
    required this.label,
    required this.depth,
    required this.kind,
    this.rawValue,
    this.children = const [],
  });

  final String path;
  final String label;
  final int depth;
  final JsonNodeKind kind;
  final Object? rawValue;
  final List<JsonTreeNode> children;

  bool get isContainer => kind == JsonNodeKind.object || kind == JsonNodeKind.array;

  String get preview => switch (kind) {
    JsonNodeKind.object => children.length == 1 ? '{1 key}' : '{${children.length} keys}',
    JsonNodeKind.array => children.length == 1 ? '[1 item]' : '[${children.length} items]',
    JsonNodeKind.string => jsonEncode(rawValue),
    JsonNodeKind.number || JsonNodeKind.boolean => '$rawValue',
    JsonNodeKind.nullValue => 'null',
  };

  /// Lazily formats this node's value for clipboard copy.
  String toCopyText() => switch (kind) {
    JsonNodeKind.object || JsonNodeKind.array => const JsonEncoder.withIndent('  ').convert(rawValue),
    JsonNodeKind.string => rawValue as String? ?? '',
    JsonNodeKind.number || JsonNodeKind.boolean => '$rawValue',
    JsonNodeKind.nullValue => 'null',
  };
}

final _simpleJsonKey = RegExp(r'^[A-Za-z_\$][A-Za-z0-9_\$]*$');

String _childJsonPath(String parent, Object key) {
  if (key is int) return '$parent[$key]';
  final name = key.toString();
  if (_simpleJsonKey.hasMatch(name)) return '$parent.$name';
  return '$parent[${jsonEncode(name)}]';
}

class _TreeBudget {
  int count = 0;
  bool exceeded = false;
}

JsonTreeNode? _buildJsonNode(dynamic value, {
  required String path,
  required String label,
  required int depth,
  required _TreeBudget budget,
}) {
  if (depth > jsonTreeMaxDepth || budget.count >= jsonTreeMaxNodes) {
    budget.exceeded = true;
    return null;
  }
  budget.count++;

  if (value is Map) {
    final children = <JsonTreeNode>[];
    for (final entry in value.entries) {
      final key = entry.key.toString();
      final child = _buildJsonNode(
        entry.value,
        path: _childJsonPath(path, key),
        label: key,
        depth: depth + 1,
        budget: budget,
      );
      if (child == null) return null;
      children.add(child);
    }
    return JsonTreeNode(
      path: path,
      label: label,
      depth: depth,
      kind: JsonNodeKind.object,
      rawValue: value,
      children: List<JsonTreeNode>.unmodifiable(children),
    );
  }
  if (value is List) {
    final children = <JsonTreeNode>[];
    for (var i = 0; i < value.length; i++) {
      final child = _buildJsonNode(
        value[i],
        path: _childJsonPath(path, i),
        label: '[$i]',
        depth: depth + 1,
        budget: budget,
      );
      if (child == null) return null;
      children.add(child);
    }
    return JsonTreeNode(
      path: path,
      label: label,
      depth: depth,
      kind: JsonNodeKind.array,
      rawValue: value,
      children: List<JsonTreeNode>.unmodifiable(children),
    );
  }
  if (value is String) {
    return JsonTreeNode(
      path: path,
      label: label,
      depth: depth,
      kind: JsonNodeKind.string,
      rawValue: value,
    );
  }
  if (value is num) {
    return JsonTreeNode(
      path: path,
      label: label,
      depth: depth,
      kind: JsonNodeKind.number,
      rawValue: value,
    );
  }
  if (value is bool) {
    return JsonTreeNode(
      path: path,
      label: label,
      depth: depth,
      kind: JsonNodeKind.boolean,
      rawValue: value,
    );
  }
  return JsonTreeNode(
    path: path,
    label: label,
    depth: depth,
    kind: JsonNodeKind.nullValue,
  );
}

/// Parses a JSON object or array into a bounded interactive tree.
/// Returns `null` when [text] is invalid, scalar, or exceeds safety budgets.
JsonTreeNode? parseJsonTree(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty || trimmed.length > jsonTreeMaxBytes) return null;
  final first = trimmed.codeUnitAt(0);
  if (first != 0x7B && first != 0x5B) return null; // '{' or '['
  dynamic decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (_) {
    return null;
  }
  if (decoded is! Map && decoded is! List) return null;
  final budget = _TreeBudget();
  final root = _buildJsonNode(decoded, path: r'$', label: r'$', depth: 0, budget: budget);
  return budget.exceeded ? null : root;
}

class JsonTreeRow {
  const JsonTreeRow({
    required this.node,
    required this.expanded,
    this.matched = false,
  });

  final JsonTreeNode node;
  final bool expanded;
  final bool matched;
}

bool _nodeMatches(JsonTreeNode node, String lowerQuery) {
  if (node.label.toLowerCase().contains(lowerQuery)) return true;
  if (!node.isContainer && node.preview.toLowerCase().contains(lowerQuery)) return true;
  if (node.path.toLowerCase().contains(lowerQuery)) return true;
  return false;
}

/// Flattens [root] into visible rows. When [query] is non-empty, retains only
/// matching nodes and their ancestors (auto-expanded to reveal matches).
List<JsonTreeRow> flattenJsonTree(JsonTreeNode root, Set<String> expandedPaths, {String query = ''}) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) {
    final rows = <JsonTreeRow>[];
    void visit(JsonTreeNode node) {
      final expanded = node.isContainer && expandedPaths.contains(node.path);
      rows.add(JsonTreeRow(node: node, expanded: expanded));
      if (expanded) {
        for (final child in node.children) {
          visit(child);
        }
      }
    }
    visit(root);
    return rows;
  }

  final rows = <JsonTreeRow>[];
  bool collect(JsonTreeNode node) {
    final selfMatch = _nodeMatches(node, needle);
    final childRows = <JsonTreeRow>[];
    var anyChildMatch = false;
    for (final child in node.children) {
      final before = rows.length;
      if (collect(child)) {
        anyChildMatch = true;
        childRows.addAll(rows.sublist(before));
      }
      rows.removeRange(before, rows.length);
    }
    if (!selfMatch && !anyChildMatch) return false;
    final expanded = node.isContainer && (anyChildMatch || expandedPaths.contains(node.path));
    rows.add(JsonTreeRow(node: node, expanded: expanded, matched: selfMatch));
    if (anyChildMatch) {
      rows.addAll(childRows);
    } else if (expanded) {
      for (final child in node.children) {
        rows.add(JsonTreeRow(node: child, expanded: false));
      }
    }
    return true;
  }

  collect(root);
  return rows;
}

Set<String> defaultExpandedJsonPaths(JsonTreeNode root, {int maxDepth = 1, int maxChildren = 40}) {
  final paths = <String>{};
  void visit(JsonTreeNode node) {
    if (!node.isContainer) return;
    if (node.depth == 0) {
      paths.add(node.path);
    } else if (node.depth <= maxDepth && root.children.length <= maxChildren) {
      paths.add(node.path);
    }
    if (node.depth < maxDepth) {
      for (final child in node.children) {
        visit(child);
      }
    }
  }
  visit(root);
  return paths;
}

Set<String> allContainerJsonPaths(JsonTreeNode root) {
  final paths = <String>{};
  void visit(JsonTreeNode node) {
    if (!node.isContainer) return;
    paths.add(node.path);
    for (final child in node.children) {
      visit(child);
    }
  }
  visit(root);
  return paths;
}
