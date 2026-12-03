import 'dart:math' as math;

import '../box.dart';
import 'network_activity.dart';

class TrafficStatusCounts {
  const TrafficStatusCounts({
    this.s2xx = 0,
    this.s3xx = 0,
    this.s4xx = 0,
    this.s5xx = 0,
    this.failed = 0,
    this.active = 0,
    this.other = 0,
  });

  final int s2xx;
  final int s3xx;
  final int s4xx;
  final int s5xx;
  final int failed;
  final int active;
  final int other;

  int get total => s2xx + s3xx + s4xx + s5xx + failed + active + other;
}

class HostTrafficSummary {
  const HostTrafficSummary({
    required this.host,
    required this.requests,
    required this.errors,
    required this.bytes,
    required this.avgDurationMs,
    required this.maxDurationMs,
  });

  final String host;
  final int requests;
  final int errors;
  final int bytes;
  final int avgDurationMs;
  final int maxDurationMs;
}

class TypeTrafficSummary {
  const TypeTrafficSummary({
    required this.label,
    required this.requests,
    required this.bytes,
  });

  final String label;
  final int requests;
  final int bytes;
}

class MethodTrafficSummary {
  const MethodTrafficSummary({
    required this.method,
    required this.requests,
  });

  final String method;
  final int requests;
}

class SlowRequestSummary {
  const SlowRequestSummary({
    required this.id,
    required this.method,
    required this.url,
    required this.host,
    required this.status,
    required this.durationMs,
    required this.bytes,
    required this.error,
  });

  final String id;
  final String method;
  final String url;
  final String host;
  final int status;
  final int durationMs;
  final int bytes;
  final String error;
}

class TrafficAnalytics {
  const TrafficAnalytics({
    required this.totalRequests,
    required this.domainOnlyCount,
    required this.completedRequests,
    required this.activeRequests,
    required this.errorRequests,
    required this.successRate,
    required this.totalBytes,
    required this.avgDurationMs,
    required this.p50DurationMs,
    required this.p95DurationMs,
    required this.maxDurationMs,
    required this.statusCounts,
    required this.methods,
    required this.types,
    required this.hosts,
    required this.slowest,
  });

  final int totalRequests;
  final int domainOnlyCount;
  final int completedRequests;
  final int activeRequests;
  final int errorRequests;
  final double successRate;
  final int totalBytes;
  final int avgDurationMs;
  final int p50DurationMs;
  final int p95DurationMs;
  final int maxDurationMs;
  final TrafficStatusCounts statusCounts;
  final List<MethodTrafficSummary> methods;
  final List<TypeTrafficSummary> types;
  final List<HostTrafficSummary> hosts;
  final List<SlowRequestSummary> slowest;

  bool get isEmpty => totalRequests == 0;

  String toReportText({String scope = ''}) {
    final lines = <String>[
      'B-box Traffic Analytics',
      if (scope.trim().isNotEmpty) 'Scope: ${scope.trim()}',
      'Requests: $totalRequests (completed: $completedRequests, active: $activeRequests, errors: $errorRequests)',
      if (completedRequests > 0) 'Success Rate: ${successRate.toStringAsFixed(1)}%',
      'Total Body Bytes: ${_formatBytes(totalBytes)}',
      if (maxDurationMs > 0 || avgDurationMs > 0)
        'Latency: avg $avgDurationMs ms · p50 $p50DurationMs ms · p95 $p95DurationMs ms · max $maxDurationMs ms',
      'Status: 2xx=${statusCounts.s2xx}, 3xx=${statusCounts.s3xx}, 4xx=${statusCounts.s4xx}, '
          '5xx=${statusCounts.s5xx}, failed=${statusCounts.failed}, active=${statusCounts.active}',
    ];
    if (hosts.isNotEmpty) {
      lines.add('');
      lines.add('Top Hosts:');
      for (final h in hosts) {
        lines.add('- ${h.host}: ${h.requests} req, ${h.errors} err, ${_formatBytes(h.bytes)}, avg ${h.avgDurationMs} ms');
      }
    }
    if (slowest.isNotEmpty) {
      lines.add('');
      lines.add('Slowest Requests:');
      for (final s in slowest) {
        final code = s.status > 0 ? '${s.status}' : (s.error.isNotEmpty ? 'ERR' : '—');
        lines.add('- ${s.durationMs} ms · ${s.method} $code · ${s.url}');
      }
    }
    return lines.join('\n');
  }

  static String _formatBytes(int value) {
    if (value < 1024) return '$value B';
    if (value < 1024 * 1024) return '${(value / 1024).toStringAsFixed(1)} KB';
    return '${(value / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

class _HostAcc {
  int requests = 0;
  int errors = 0;
  int bytes = 0;
  int durationSum = 0;
  int durationCount = 0;
  int maxDuration = 0;
}

class _TypeAcc {
  int requests = 0;
  int bytes = 0;
}

String _typeLabel(String? contentType, String protocol) {
  final category = contentTypeCategory(contentType, protocol: protocol);
  return switch (category) {
    'json' => 'JSON',
    'html' => 'HTML',
    'xml' => 'XML',
    'js' => 'JS',
    'css' => 'CSS',
    'form' => 'Form',
    'sse' => 'SSE',
    'image' => 'Image',
    'media' => 'Media',
    'font' => 'Font',
    'text' => 'Text',
    'ws' => 'WebSocket',
    'tcp' => 'TCP',
    _ => 'Other',
  };
}

int _percentile(List<int> sorted, double p) {
  if (sorted.isEmpty) return 0;
  final index = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
  return sorted[index];
}

TrafficAnalytics computeTrafficAnalytics(
  Iterable<Json> items, {
  int topHosts = 10,
  int topSlowest = 5,
}) {
  var totalRequests = 0;
  var domainOnlyCount = 0;
  var completedRequests = 0;
  var activeRequests = 0;
  var errorRequests = 0;
  var totalBytes = 0;

  var s2xx = 0;
  var s3xx = 0;
  var s4xx = 0;
  var s5xx = 0;
  var failed = 0;
  var active = 0;
  var other = 0;

  final durations = <int>[];
  final methodCounts = <String, int>{};
  final typeAcc = <String, _TypeAcc>{};
  final hostAcc = <String, _HostAcc>{};
  final slowCandidates = <SlowRequestSummary>[];

  for (final item in items) {
    if (item['domainOnly'] == true) {
      domainOnlyCount++;
      continue;
    }
    totalRequests++;

    final id = item['id']?.toString() ?? '';
    final url = item['url']?.toString() ?? '';
    final method = (item['method']?.toString() ?? '').trim();
    final protocol = item['protocol']?.toString() ?? '';
    final status = (item['status'] as num?)?.toInt() ?? 0;
    final complete = item['complete'] == true;
    final error = (item['error'] as String? ?? '').trim();
    final durationMs = math.max(0, (item['durationMs'] as num?)?.toInt() ?? 0);
    final sizeBytes = math.max(0, (item['bytes'] as num?)?.toInt() ?? 0);
    final direction = item['direction']?.toString() ?? '';
    final isStreamFrame = direction == 'client' || direction == 'server';
    final isStreamProtocol = const ['TCP', 'TLS/TCP', 'WebSocket'].contains(protocol);

    totalBytes += sizeBytes;

    final isError = status >= 400 ||
        error.isNotEmpty ||
        (complete && status == 0 && !isStreamProtocol);

    if (complete) {
      completedRequests++;
    } else {
      activeRequests++;
    }
    if (isError) {
      errorRequests++;
    }

    if (!complete && status == 0) {
      active++;
    } else if (status >= 200 && status < 300) {
      s2xx++;
    } else if (status >= 300 && status < 400) {
      s3xx++;
    } else if (status >= 400 && status < 500) {
      s4xx++;
    } else if (status >= 500 && status < 600) {
      s5xx++;
    } else if (isError) {
      failed++;
    } else {
      other++;
    }

    if (method.isNotEmpty) {
      methodCounts[method] = (methodCounts[method] ?? 0) + 1;
    }

    final type = _typeLabel(item['contentType']?.toString(), protocol);
    final t = typeAcc.putIfAbsent(type, _TypeAcc.new);
    t.requests++;
    t.bytes += sizeBytes;

    final host = ActivityEntry(capture: item).host;
    final h = hostAcc.putIfAbsent(host, _HostAcc.new);
    h.requests++;
    if (isError) h.errors++;
    h.bytes += sizeBytes;

    if (complete && !isStreamFrame) {
      durations.add(durationMs);
      h.durationSum += durationMs;
      h.durationCount++;
      if (durationMs > h.maxDuration) h.maxDuration = durationMs;
      if (id.isNotEmpty && durationMs > 0) {
        slowCandidates.add(SlowRequestSummary(
          id: id,
          method: method.isEmpty ? protocol : method,
          url: url.isEmpty ? host : url,
          host: host,
          status: status,
          durationMs: durationMs,
          bytes: sizeBytes,
          error: error,
        ));
      }
    }
  }

  durations.sort();
  final avgDurationMs = durations.isEmpty
      ? 0
      : (durations.fold<int>(0, (sum, v) => sum + v) / durations.length).round();
  final p50DurationMs = _percentile(durations, 0.50);
  final p95DurationMs = _percentile(durations, 0.95);
  final maxDurationMs = durations.isEmpty ? 0 : durations.last;

  final completedErrors = errorRequests.clamp(0, completedRequests);
  final successRate = completedRequests == 0
      ? 0.0
      : ((completedRequests - completedErrors) * 100.0) / completedRequests;

  final methods = methodCounts.entries
      .map((e) => MethodTrafficSummary(method: e.key, requests: e.value))
      .toList()
    ..sort((a, b) {
      final byCount = b.requests.compareTo(a.requests);
      return byCount != 0 ? byCount : a.method.compareTo(b.method);
    });

  final types = typeAcc.entries
      .map((e) => TypeTrafficSummary(label: e.key, requests: e.value.requests, bytes: e.value.bytes))
      .toList()
    ..sort((a, b) {
      final byCount = b.requests.compareTo(a.requests);
      if (byCount != 0) return byCount;
      final byBytes = b.bytes.compareTo(a.bytes);
      return byBytes != 0 ? byBytes : a.label.compareTo(b.label);
    });

  final hosts = hostAcc.entries
      .map((e) => HostTrafficSummary(
            host: e.key,
            requests: e.value.requests,
            errors: e.value.errors,
            bytes: e.value.bytes,
            avgDurationMs: e.value.durationCount == 0
                ? 0
                : (e.value.durationSum / e.value.durationCount).round(),
            maxDurationMs: e.value.maxDuration,
          ))
      .toList()
    ..sort((a, b) {
      final byCount = b.requests.compareTo(a.requests);
      if (byCount != 0) return byCount;
      final byBytes = b.bytes.compareTo(a.bytes);
      return byBytes != 0 ? byBytes : a.host.compareTo(b.host);
    });

  slowCandidates.sort((a, b) {
    final byDuration = b.durationMs.compareTo(a.durationMs);
    return byDuration != 0 ? byDuration : b.bytes.compareTo(a.bytes);
  });

  return TrafficAnalytics(
    totalRequests: totalRequests,
    domainOnlyCount: domainOnlyCount,
    completedRequests: completedRequests,
    activeRequests: activeRequests,
    errorRequests: errorRequests,
    successRate: successRate,
    totalBytes: totalBytes,
    avgDurationMs: avgDurationMs,
    p50DurationMs: p50DurationMs,
    p95DurationMs: p95DurationMs,
    maxDurationMs: maxDurationMs,
    statusCounts: TrafficStatusCounts(
      s2xx: s2xx,
      s3xx: s3xx,
      s4xx: s4xx,
      s5xx: s5xx,
      failed: failed,
      active: active,
      other: other,
    ),
    methods: methods,
    types: types,
    hosts: hosts.take(topHosts).toList(growable: false),
    slowest: slowCandidates.take(topSlowest).toList(growable: false),
  );
}
