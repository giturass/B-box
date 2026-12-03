import '../box.dart';

enum CertificateValidity { valid, expiringSoon, expired, notYetValid, unknown }

/// Parsed view of `metadata.tls` from a captured HTTPS, HTTP/3, or TLS/TCP record.
class TlsInspection {
  const TlsInspection({
    required this.serverName,
    required this.upstreamServerName,
    required this.clientVersion,
    required this.clientCipherSuite,
    required this.clientAlpn,
    required this.upstreamVersion,
    required this.upstreamCipherSuite,
    required this.upstreamAlpn,
    required this.upstreamAlpnKnown,
    required this.sha256Fingerprint,
    required this.subject,
    required this.issuer,
    required this.serialNumber,
    required this.notBeforeMs,
    required this.notAfterMs,
    required this.dnsNames,
    required this.ipAddresses,
    required this.signatureAlgorithm,
    required this.publicKeyAlgorithm,
    required this.isCa,
    required this.chainLength,
  });

  final String serverName;
  final String upstreamServerName;
  final String clientVersion;
  final String clientCipherSuite;
  final String clientAlpn;
  final String upstreamVersion;
  final String upstreamCipherSuite;
  final String upstreamAlpn;
  final bool upstreamAlpnKnown;
  final String sha256Fingerprint;
  final String subject;
  final String issuer;
  final String serialNumber;
  final int? notBeforeMs;
  final int? notAfterMs;
  final List<String> dnsNames;
  final List<String> ipAddresses;
  final String signatureAlgorithm;
  final String publicKeyAlgorithm;
  final bool isCa;
  final int chainLength;

  bool get hasCertificate =>
      sha256Fingerprint.isNotEmpty || subject.isNotEmpty || issuer.isNotEmpty || serialNumber.isNotEmpty;

  List<String> get allSans => [...dnsNames, ...ipAddresses];

  String get formattedFingerprint => formatHexFingerprint(sha256Fingerprint);

  String get summaryBadge {
    final parts = <String>[];
    final version = upstreamVersion.isNotEmpty ? upstreamVersion : clientVersion;
    if (version.isNotEmpty) parts.add(version);
    final alpn = upstreamAlpnKnown && upstreamAlpn.isNotEmpty ? upstreamAlpn : clientAlpn;
    if (alpn.isNotEmpty) parts.add(alpn);
    if (serverName.isNotEmpty) parts.add(serverName);
    return parts.join(' · ');
  }

  CertificateValidity validity({DateTime? now}) {
    if (notBeforeMs == null || notAfterMs == null || notBeforeMs! <= 0 || notAfterMs! <= 0) {
      return CertificateValidity.unknown;
    }
    final currentMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    if (currentMs < notBeforeMs!) return CertificateValidity.notYetValid;
    if (currentMs > notAfterMs!) return CertificateValidity.expired;
    const thirtyDaysMs = 30 * 24 * 60 * 60 * 1000;
    if (notAfterMs! - currentMs <= thirtyDaysMs) return CertificateValidity.expiringSoon;
    return CertificateValidity.valid;
  }

  String toCopyText() {
    final lines = <String>[];
    void add(String label, String value) {
      if (value.isNotEmpty) lines.add('$label: $value');
    }
    add('SNI', serverName);
    if (upstreamServerName.isNotEmpty && upstreamServerName != serverName) {
      add('Upstream SNI', upstreamServerName);
    }
    add('Client TLS', clientVersion);
    add('Client Cipher', clientCipherSuite);
    add('Client ALPN', clientAlpn);
    add('Upstream TLS', upstreamVersion);
    add('Upstream Cipher', upstreamCipherSuite);
    if (upstreamAlpnKnown) add('Upstream ALPN', upstreamAlpn.isEmpty ? 'none' : upstreamAlpn);
    add('Subject', subject);
    add('Issuer', issuer);
    add('Serial Number', serialNumber);
    if (notBeforeMs != null && notBeforeMs! > 0) add('Valid From', _formatTimestamp(notBeforeMs!));
    if (notAfterMs != null && notAfterMs! > 0) add('Valid Until', _formatTimestamp(notAfterMs!));
    add('Public Key', publicKeyAlgorithm);
    add('Signature Algorithm', signatureAlgorithm);
    if (chainLength > 0) add('Chain Length', '$chainLength');
    add('SHA-256', formattedFingerprint);
    if (allSans.isNotEmpty) add('SAN', allSans.join(', '));
    return lines.join('\n');
  }

  static String _formatTimestamp(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms).toLocal().toString().split('.').first;
}

/// Formats a hex digest as colon-separated uppercase byte pairs (`AA:BB:...`).
String formatHexFingerprint(String raw) {
  final clean = raw.trim().replaceAll(':', '').toUpperCase();
  if (clean.length < 2 || clean.length.isOdd) return raw.trim();
  final buffer = StringBuffer();
  for (var i = 0; i < clean.length; i += 2) {
    if (i > 0) buffer.write(':');
    buffer.write(clean.substring(i, i + 2));
  }
  return buffer.toString();
}

/// Parses `metadata.tls` into a [TlsInspection], returning null when empty.
TlsInspection? parseTlsInspection(Json? tls) {
  if (tls == null || tls.isEmpty) return null;
  final cert = json(tls['upstreamCertificateInfo']);
  List<String> stringList(dynamic value) =>
      value is List ? value.map((e) => e.toString()).where((s) => s.isNotEmpty).toList(growable: false) : const [];
  final parsed = TlsInspection(
    serverName: tls['serverName']?.toString() ?? '',
    upstreamServerName: tls['upstreamServerName']?.toString() ?? '',
    clientVersion: tls['clientVersion']?.toString() ?? '',
    clientCipherSuite: tls['clientCipherSuite']?.toString() ?? '',
    clientAlpn: tls['alpn']?.toString() ?? '',
    upstreamVersion: tls['upstreamVersion']?.toString() ?? '',
    upstreamCipherSuite: tls['upstreamCipherSuite']?.toString() ?? '',
    upstreamAlpn: tls['upstreamALPN']?.toString() ?? '',
    upstreamAlpnKnown: tls.containsKey('upstreamALPN') && tls['upstreamALPN'] != null,
    sha256Fingerprint: tls['upstreamCertificate']?.toString() ?? '',
    subject: cert['subject']?.toString() ?? '',
    issuer: cert['issuer']?.toString() ?? '',
    serialNumber: cert['serialNumber']?.toString() ?? '',
    notBeforeMs: (cert['notBefore'] as num?)?.toInt(),
    notAfterMs: (cert['notAfter'] as num?)?.toInt(),
    dnsNames: stringList(cert['dnsNames']),
    ipAddresses: stringList(cert['ipAddresses']),
    signatureAlgorithm: cert['signatureAlgorithm']?.toString() ?? '',
    publicKeyAlgorithm: cert['publicKeyAlgorithm']?.toString() ?? '',
    isCa: cert['isCA'] == true,
    chainLength: (cert['chainLength'] as num?)?.toInt() ?? 0,
  );
  if (parsed.serverName.isEmpty &&
      parsed.clientVersion.isEmpty &&
      parsed.upstreamVersion.isEmpty &&
      parsed.clientAlpn.isEmpty &&
      !parsed.hasCertificate) {
    return null;
  }
  return parsed;
}
