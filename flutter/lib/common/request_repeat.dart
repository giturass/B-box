import 'dart:math' as math;

const repeatMinIterations = 1;
const repeatMaxIterations = 100;
const repeatMinConcurrency = 1;
const repeatMaxConcurrency = 10;
const repeatMinIntervalMs = 0;
const repeatMaxIntervalMs = 60000;

class RepeatConfig {
  const RepeatConfig({
    this.iterations = 5,
    this.concurrency = 1,
    this.intervalMs = 0,
  });

  final int iterations;
  final int concurrency;
  final int intervalMs;
}

/// Parses and validates Repeat Advanced fields. Throws a [FormatException] with an
/// untranslated localization key when any value is invalid or out of bounds.
RepeatConfig parseRepeatConfig({
  required String iterationsText,
  required String concurrencyText,
  required String intervalMsText,
}) {
  final iterations = int.tryParse(iterationsText.trim());
  if (iterations == null || iterations < repeatMinIterations || iterations > repeatMaxIterations) {
    throw const FormatException('Enter an iteration count between 1 and 100');
  }
  final concurrency = int.tryParse(concurrencyText.trim());
  if (concurrency == null || concurrency < repeatMinConcurrency || concurrency > repeatMaxConcurrency) {
    throw const FormatException('Enter a concurrency between 1 and 10');
  }
  final intervalText = intervalMsText.trim();
  final intervalMs = intervalText.isEmpty ? 0 : int.tryParse(intervalText);
  if (intervalMs == null || intervalMs < repeatMinIntervalMs || intervalMs > repeatMaxIntervalMs) {
    throw const FormatException('Enter an interval between 0 and 60000 ms');
  }
  return RepeatConfig(
    iterations: iterations,
    concurrency: concurrency,
    intervalMs: intervalMs,
  );
}

class RepeatRunResult {
  const RepeatRunResult({
    required this.index,
    required this.durationMs,
    this.recordId,
    this.status = 0,
    this.error = '',
    this.cancelled = false,
  });

  final int index;
  final int durationMs;
  final String? recordId;
  final int status;
  final String error;
  final bool cancelled;

  bool get isSuccess => !cancelled && error.isEmpty && status >= 200 && status < 400;

  String get bucket {
    if (cancelled) return 'Cancelled';
    if (status >= 200 && status < 300) return '2xx';
    if (status >= 300 && status < 400) return '3xx';
    if (status >= 400 && status < 500) return '4xx';
    if (status >= 500 && status < 600) return '5xx';
    return 'Error';
  }
}

class RepeatSummary {
  const RepeatSummary({
    required this.total,
    required this.completed,
    required this.succeeded,
    required this.failed,
    required this.statusBuckets,
    this.minMs,
    this.avgMs,
    this.p50Ms,
    this.p95Ms,
    this.maxMs,
  });

  final int total;
  final int completed;
  final int succeeded;
  final int failed;
  final Map<String, int> statusBuckets;
  final int? minMs;
  final int? avgMs;
  final int? p50Ms;
  final int? p95Ms;
  final int? maxMs;

  bool get hasLatency => minMs != null;
}

int _nearestRankPercentile(List<int> sorted, double percentile) {
  final rank = (percentile * sorted.length).ceil().clamp(1, sorted.length);
  return sorted[rank - 1];
}

RepeatSummary computeRepeatSummary(List<RepeatRunResult> runs, {required int total}) {
  final buckets = <String, int>{};
  final latencies = <int>[];
  var succeeded = 0;
  var failed = 0;
  var completed = 0;

  for (final run in runs) {
    if (run.cancelled) continue;
    completed++;
    if (run.isSuccess) {
      succeeded++;
    } else {
      failed++;
    }
    final key = run.bucket;
    buckets[key] = (buckets[key] ?? 0) + 1;
    latencies.add(math.max(0, run.durationMs));
  }

  if (latencies.isEmpty) {
    return RepeatSummary(
      total: total,
      completed: completed,
      succeeded: succeeded,
      failed: failed,
      statusBuckets: buckets,
    );
  }

  latencies.sort();
  final sum = latencies.fold<int>(0, (acc, ms) => acc + ms);
  return RepeatSummary(
    total: total,
    completed: completed,
    succeeded: succeeded,
    failed: failed,
    statusBuckets: buckets,
    minMs: latencies.first,
    avgMs: (sum / latencies.length).round(),
    p50Ms: _nearestRankPercentile(latencies, 0.50),
    p95Ms: _nearestRankPercentile(latencies, 0.95),
    maxMs: latencies.last,
  );
}
