// Adapted from FlClash v0.9.6-pre.3+1 lib/common/ip_quality.dart (GPL-3.0).
// Two-wave scoring lookup, response parsing, and merging are preserved;
// requests use a cancellable sing-box transport instead of Dio.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'ip_probe.dart';
import 'ip_quality_models.dart';

export 'ip_quality_models.dart';

typedef IpQualityFailure = ({
  IpQualitySource source,
  IpQualitySourceStatus status,
});

class IpQualityLookupException implements Exception {
  const IpQualityLookupException(this.failures);
  final List<IpQualityFailure> failures;
  @override
  String toString() => 'IP quality unavailable';
}

class _SourceFailure implements Exception {
  const _SourceFailure(this.status);
  final IpQualitySourceStatus status;
}

/// [organization] and [asn] merge in this order.
const _scoring = [
  IpQualitySource.ipLocate,
  IpQualitySource.ipQuery,
  IpQualitySource.proxyCheck,
];

const _fallbacks = [
  IpQualitySource.identMe,
  IpQualitySource.ipApiCom,
  IpQualitySource.ipApiIs,
];

typedef _Answer = ({
  IpSourceReport report,
  IpType? type,
  bool assumesResidential,
  String? organization,
  int? asn,
});

/// Waits for every source of a wave rather than taking the first, so that an
/// address scores the same whichever of them is fastest.
Future<IpQuality> lookupIpQuality(
  IpProbeTransport transport,
  String ip, {
  Duration timeout = const Duration(seconds: 8),
}) async {
  final answers = <_Answer>[];
  final failures = <IpQualityFailure>[];
  try {
    for (final wave in const [_scoring, _fallbacks]) {
      if (transport.cancelled) throw const IpProbeCancelled();
      final replies = await Future.wait([
        for (final source in wave)
          _query(transport, source, ip, timeout).then<_Answer?>(
            (answer) => answer,
            onError: (Object error) {
              if (!transport.cancelled) {
                failures.add((source: source, status: _statusOf(error)));
              }
              return null;
            },
          ),
      ]);
      if (transport.cancelled) throw const IpProbeCancelled();
      answers.addAll(replies.nonNulls);
      final quality = _merge(ip, answers);
      if (quality != null) return quality;
    }
    if (transport.cancelled) throw const IpProbeCancelled();
    failures.sort((a, b) => a.source.index.compareTo(b.source.index));
    throw IpQualityLookupException(failures);
  } finally {
    unawaited(transport.close());
  }
}

IpQuality? _merge(String ip, List<_Answer> answers) {
  final stated = answers.map((answer) => answer.type).nonNulls;
  final type = stated.contains(IpType.hosting)
      ? IpType.hosting
      : stated.contains(IpType.mobile)
      ? IpType.mobile
      : stated.firstOrNull ??
            (answers.any((answer) => answer.assumesResidential)
                ? IpType.residential
                : null);
  if (type == null) return null;
  return IpQuality(
    ip: ip,
    type: type,
    reports: [for (final answer in answers) answer.report],
    organization: answers
        .map((answer) => answer.organization)
        .nonNulls
        .firstOrNull,
    asn: answers.map((answer) => answer.asn).nonNulls.firstOrNull,
  );
}

Future<_Answer> _query(
  IpProbeTransport transport,
  IpQualitySource source,
  String ip,
  Duration timeout,
) async {
  final response = await transport
      .get(_urlOf(source, ip), timeout)
      .timeout(timeout);
  if (response.status == HttpStatus.tooManyRequests) {
    throw const _SourceFailure(IpQualitySourceStatus.rateLimited);
  }
  if (response.status != HttpStatus.ok) {
    throw const _SourceFailure(IpQualitySourceStatus.failed);
  }
  final json = jsonDecode(response.body) as Map<String, dynamic>;
  final answer = _parse(source, ip, json);
  if (answer == null) {
    throw const _SourceFailure(IpQualitySourceStatus.noType);
  }
  return answer;
}

IpQualitySourceStatus _statusOf(Object error) => switch (error) {
  _SourceFailure(:final status) => status,
  TimeoutException() => IpQualitySourceStatus.timeout,
  _ => IpQualitySourceStatus.failed,
};

String _urlOf(IpQualitySource source, String ip) {
  return switch (source) {
    IpQualitySource.identMe => 'https://ident.me/json',
    // ip-api.com serves HTTPS only on its paid plan.
    IpQualitySource.ipApiCom =>
      'http://ip-api.com/json/$ip?fields=status,isp,org,as,mobile,proxy,hosting',
    IpQualitySource.ipQuery => 'https://api.ipquery.io/$ip?format=json',
    IpQualitySource.ipLocate => 'https://iplocate.io/api/lookup/$ip',
    IpQualitySource.proxyCheck => 'https://proxycheck.io/v3/$ip',
    IpQualitySource.ipApiIs => 'https://api.ipapi.is/?q=$ip',
  };
}

_Answer? _parse(IpQualitySource source, String ip, Map<String, dynamic> json) {
  return switch (source) {
    IpQualitySource.identMe => _fromIdentMe(ip, json),
    IpQualitySource.ipApiCom => _fromIpApiCom(ip, json),
    IpQualitySource.ipQuery => _fromIpQuery(ip, json),
    IpQualitySource.ipLocate => _fromIpLocate(ip, json),
    IpQualitySource.proxyCheck => _fromProxyCheck(ip, json),
    IpQualitySource.ipApiIs => _fromIpApiIs(ip, json),
  };
}

_Answer? _fromIdentMe(String ip, Map<String, dynamic> json) {
  if (json['ip'] != ip) {
    throw const _SourceFailure(IpQualitySourceStatus.ipMismatch);
  }
  return _answer(
    const IpSourceReport(source: IpQualitySource.identMe),
    _declaredType(json['type']),
    organization: _text(json['aso']),
    asn: _asn(json['asn']),
  );
}

_Answer? _fromIpApiCom(String ip, Map<String, dynamic> json) {
  if (json['status'] != 'success') {
    throw const _SourceFailure(IpQualitySourceStatus.failed);
  }
  return _answer(
    IpSourceReport(
      source: IpQualitySource.ipApiCom,
      proxy: _reported(json['proxy']),
    ),
    _pickType(hosting: _flag(json['hosting']), mobile: _flag(json['mobile'])),
    assumesResidential: true,
    organization: _text(json['org']) ?? _text(json['isp']),
    asn: _asn(json['as']),
  );
}

_Answer? _fromIpQuery(String ip, Map<String, dynamic> json) {
  final risk = _required(json['risk']);
  final isp = _object(json['isp']);
  return _answer(
    IpSourceReport(
      source: IpQualitySource.ipQuery,
      vpn: _reported(risk['is_vpn']),
      proxy: _reported(risk['is_proxy']),
      tor: _reported(risk['is_tor']),
    ),
    _pickType(
      hosting: _flag(risk['is_datacenter']),
      mobile: _flag(risk['is_mobile']),
    ),
    assumesResidential: true,
    organization: _text(isp['org']) ?? _text(isp['isp']),
    asn: _asn(isp['asn']),
  );
}

_Answer? _fromIpLocate(String ip, Map<String, dynamic> json) {
  final privacy = _object(json['privacy']);
  final company = _object(json['company']);
  final asn = _object(json['asn']);
  return _answer(
    IpSourceReport(
      source: IpQualitySource.ipLocate,
      vpn: _reported(privacy['is_vpn']),
      proxy: _reported(privacy['is_proxy']),
      tor: _reported(privacy['is_tor']),
      abuser: _reported(privacy['is_abuser']),
    ),
    _pickType(
      hosting: _flag(privacy['is_hosting']),
      declared: _declaredType(company['type']) ?? _declaredType(asn['type']),
    ),
    organization: _text(company['name']) ?? _text(asn['name']),
    asn: _asn(asn['asn']),
  );
}

_Answer? _fromProxyCheck(String ip, Map<String, dynamic> json) {
  final status = json['status'];
  if (status == 'denied') {
    throw const _SourceFailure(IpQualitySourceStatus.rateLimited);
  }
  if (status != 'ok' && status != 'warning') {
    throw const _SourceFailure(IpQualitySourceStatus.failed);
  }
  final result = _required(json[ip]);
  final network = _object(result['network']);
  final detections = _object(result['detections']);
  final networkType = network['type'];
  final compromised = _reported(detections['compromised']);
  final scraper = _reported(detections['scraper']);
  return _answer(
    IpSourceReport(
      source: IpQualitySource.proxyCheck,
      vpn: _reported(detections['vpn']),
      proxy: _reported(detections['proxy']),
      tor: _reported(detections['tor']),
      abuser: compromised == null && scraper == null
          ? null
          : compromised == true || scraper == true,
    ),
    _pickType(
      hosting: _flag(detections['hosting']) || networkType == 'Hosting',
      mobile: networkType == 'Wireless',
      declared: switch (networkType) {
        'Residential' => IpType.residential,
        'Business' => IpType.business,
        _ => null,
      },
    ),
    organization: _text(network['organisation']),
    asn: _asn(network['asn']),
  );
}

_Answer? _fromIpApiIs(String ip, Map<String, dynamic> json) {
  final company = _object(json['company']);
  final asn = _object(json['asn']);
  return _answer(
    IpSourceReport(
      source: IpQualitySource.ipApiIs,
      vpn: _reported(json['is_vpn']),
      proxy: _reported(json['is_proxy']),
      tor: _reported(json['is_tor']),
      abuser: _reported(json['is_abuser']),
    ),
    _pickType(
      hosting: _flag(json['is_datacenter']),
      mobile: _flag(json['is_mobile']),
      declared: _declaredType(company['type']) ?? _declaredType(asn['type']),
    ),
    organization: _text(company['name']) ?? _text(asn['org']),
    asn: _asn(asn['asn']),
  );
}

/// Null for an answer that says nothing about the address. A source that
/// [assumesResidential] reports only hosting and mobile, so its silence on
/// both stands in when no source states a type.
_Answer? _answer(
  IpSourceReport report,
  IpType? type, {
  bool assumesResidential = false,
  String? organization,
  int? asn,
}) {
  final silent =
      type == null &&
      !assumesResidential &&
      report == IpSourceReport(source: report.source);
  if (silent) return null;
  return (
    report: report,
    type: type,
    assumesResidential: assumesResidential,
    organization: organization,
    asn: asn,
  );
}

IpType? _pickType({
  required bool hosting,
  bool mobile = false,
  IpType? declared,
}) {
  if (hosting || declared == IpType.hosting) return IpType.hosting;
  if (mobile) return IpType.mobile;
  return declared;
}

IpType? _declaredType(Object? value) {
  return switch (value) {
    'isp' => IpType.residential,
    'business' || 'education' || 'government' || 'banking' => IpType.business,
    'hosting' => IpType.hosting,
    _ => null,
  };
}

Map<String, dynamic> _object(Object? value) {
  return value is Map<String, dynamic> ? value : const {};
}

Map<String, dynamic> _required(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const _SourceFailure(IpQualitySourceStatus.failed);
  }
  return value;
}

bool _flag(Object? value) => value == true;

bool? _reported(Object? value) => value is bool ? value : null;

String? _text(Object? value) {
  return value is String && value.isNotEmpty ? value : null;
}

int? _asn(Object? value) {
  final asn = switch (value) {
    final int number => number,
    final String text => int.tryParse(
      RegExp(r'\d+').firstMatch(text)?[0] ?? '',
    ),
    _ => null,
  };
  return asn == 0 ? null : asn;
}
