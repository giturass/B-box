// Adapted from FlClash v0.9.6-pre.3+1 models/ip_quality.dart and enum/enum.dart (GPL-3.0).
import 'dart:math' as math;

enum IpType {
  residential('Residential', 'Residential'),
  mobile('Mobile network', 'Mobile'),
  business('Business', 'Business'),
  hosting('Data center', 'DC');
  const IpType(this.label, this.shortLabel);
  final String label;
  final String shortLabel;
}

enum IpQualityLevel {
  good('Good'),
  normal('Normal'),
  risky('Risky');
  const IpQualityLevel(this.label);
  final String label;
}

enum IpFlag {
  vpn('VPN'),
  proxy('Proxy'),
  tor('Tor'),
  abuser('Abuser');
  const IpFlag(this.label);
  final String label;
}

enum IpQualitySource {
  identMe('ident.me'),
  ipApiCom('ip-api.com'),
  ipQuery('ipquery.io'),
  ipLocate('iplocate.io'),
  proxyCheck('proxycheck.io'),
  ipApiIs('ipapi.is');
  const IpQualitySource(this.label);
  final String label;
}

enum IpQualitySourceStatus {
  noType('No type data'),
  timeout('Timeout'),
  rateLimited('Rate limited'),
  failed('Unavailable'),
  ipMismatch('IP mismatch');
  const IpQualitySourceStatus(this.label);
  final String label;
}

/// What one source says about an address. A null flag is one that source does
/// not report, which is not the same as reporting it clear.
class IpSourceReport {
  const IpSourceReport({
    required this.source,
    this.vpn,
    this.proxy,
    this.tor,
    this.abuser,
  });

  final IpQualitySource source;
  final bool? vpn;
  final bool? proxy;
  final bool? tor;
  final bool? abuser;

  Map<String, Object?> toJson() => {
    'source': source.name,
    if (vpn != null) 'vpn': vpn,
    if (proxy != null) 'proxy': proxy,
    if (tor != null) 'tor': tor,
    if (abuser != null) 'abuser': abuser,
  };

  factory IpSourceReport.fromJson(Map<String, dynamic> json) => IpSourceReport(
    source: IpQualitySource.values.byName(json['source'] as String),
    vpn: json['vpn'] as bool?,
    proxy: json['proxy'] as bool?,
    tor: json['tor'] as bool?,
    abuser: json['abuser'] as bool?,
  );

  @override
  bool operator ==(Object other) =>
      other is IpSourceReport &&
      source == other.source &&
      vpn == other.vpn &&
      proxy == other.proxy &&
      tor == other.tor &&
      abuser == other.abuser;

  @override
  int get hashCode => Object.hash(source, vpn, proxy, tor, abuser);
}

typedef IpFlagTally = ({int hits, int reporters});

typedef IpDeduction = ({IpFlag? flag, int points});

const ipScoreGood = 80;
const ipScoreNormal = 50;

class IpQuality {
  const IpQuality({
    required this.ip,
    required this.type,
    required this.reports,
    this.organization,
    this.asn,
  });

  final String ip;
  final IpType type;
  final List<IpSourceReport> reports;
  final String? organization;
  final int? asn;

  IpFlagTally tallyOf(IpFlag flag) {
    final answers = [
      for (final report in reports)
        switch (flag) {
          IpFlag.vpn => report.vpn,
          IpFlag.proxy => report.proxy,
          IpFlag.tor => report.tor,
          IpFlag.abuser => report.abuser,
        },
    ].nonNulls;
    return (
      hits: answers.where((hit) => hit).length,
      reporters: answers.length,
    );
  }

  List<IpDeduction> get deductions {
    final typePoints = switch (type) {
      IpType.residential || IpType.mobile => 0,
      IpType.business => 10,
      IpType.hosting => 25,
    };
    return [
      if (typePoints > 0) (flag: null, points: typePoints),
      for (final flag in IpFlag.values)
        if (tallyOf(flag) case (:final hits, :final reporters) when hits > 0)
          (
            flag: flag,
            points: switch (flag) {
              IpFlag.vpn => (15 * hits / reporters).round(),
              IpFlag.proxy => (20 * hits / reporters).round(),
              IpFlag.tor => 70,
              IpFlag.abuser => 55,
            },
          ),
    ];
  }

  /// 100 is cleanest. Null unless some source reports VPN, proxy and Tor, as
  /// an address nobody checked would otherwise score as a clean one.
  int? get score {
    final checked = reports.any(
      (report) =>
          report.vpn != null && report.proxy != null && report.tor != null,
    );
    if (!checked) return null;
    return math.max(
      0,
      deductions.fold(100, (score, deduction) => score - deduction.points),
    );
  }

  IpQualityLevel? get level => switch (score) {
    null => null,
    >= ipScoreGood => IpQualityLevel.good,
    >= ipScoreNormal => IpQualityLevel.normal,
    _ => IpQualityLevel.risky,
  };

  Map<String, Object?> toJson() => {
    'ip': ip,
    'type': type.name,
    'reports': [for (final report in reports) report.toJson()],
    'organization': organization,
    'asn': asn,
  };

  factory IpQuality.fromJson(Map<String, dynamic> json) {
    final rawReports = json['reports'];
    if (rawReports is! List || rawReports.isEmpty) {
      throw const FormatException('Missing IP quality reports');
    }
    return IpQuality(
      ip: json['ip'] as String,
      type: IpType.values.byName(json['type'] as String),
      reports: [
        for (final item in rawReports)
          IpSourceReport.fromJson(Map<String, dynamic>.from(item as Map)),
      ],
      organization: json['organization'] as String?,
      asn: json['asn'] as int?,
    );
  }

  Map<String, Object?> toDashboard(DateTime checkedAt) => {
    'organization': organization,
    'asn': asn == null ? null : 'AS$asn',
    'type': type.label,
    'typeShort': type.shortLabel,
    'quality': level?.label,
    'score': score,
    'source': reports.map((report) => report.source.label).join(' · '),
    'qualityCheckedAt': checkedAt.millisecondsSinceEpoch,
  };

  @override
  bool operator ==(Object other) {
    if (other is! IpQuality ||
        ip != other.ip ||
        type != other.type ||
        organization != other.organization ||
        asn != other.asn ||
        reports.length != other.reports.length) {
      return false;
    }
    for (var i = 0; i < reports.length; i++) {
      if (reports[i] != other.reports[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(ip, type, Object.hashAll(reports), organization, asn);
}

class IpQualityRecord {
  const IpQualityRecord(this.quality, this.checkedAt);
  final IpQuality quality;
  final DateTime checkedAt;
  Map<String, Object?> toJson() => {
    'quality': quality.toJson(),
    'checkedAt': checkedAt.millisecondsSinceEpoch,
  };
  factory IpQualityRecord.fromJson(Map<String, dynamic> json) =>
      IpQualityRecord(
        IpQuality.fromJson(Map<String, dynamic>.from(json['quality'] as Map)),
        DateTime.fromMillisecondsSinceEpoch(json['checkedAt'] as int),
      );
}
