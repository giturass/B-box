import 'dart:convert' show JsonEncoder, jsonEncode;

import 'package:flutter/services.dart' show TextInputAction;

import '../common/diagnostic_target.dart';
import '../common/network_activity.dart';
import '../components/form.dart';
import '../widgets.dart';
import 'configuration.dart';
import 'request_rule_actions.dart' show BusyRunner;

const _monospace = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.5);
const _prettyJson = JsonEncoder.withIndent('  ');

/// sing-box official `route.rules[].network` enum values (v1.15).
const singBoxNetworks = ['tcp', 'udp', 'icmp'];

/// sing-box official `route.rules[].protocol` enum values (v1.15).
const singBoxSniffProtocols = [
  'tls',
  'http',
  'quic',
  'dns',
  'stun',
  'bittorrent',
  'dtls',
  'ssh',
  'rdp',
  'ntp',
];

/// sing-box official `reject` rule action `method` enum values (v1.15).
const singBoxRejectMethods = ['default', 'drop', 'reply'];

/// sing-box official `resolve` rule action `strategy` enum values (v1.15).
const singBoxResolveStrategies = ['prefer_ipv4', 'prefer_ipv6', 'ipv4_only', 'ipv6_only'];

const _secondLevelPublicSuffixes = {
  'ac',
  'co',
  'com',
  'edu',
  'gov',
  'mil',
  'ne',
  'net',
  'or',
  'org',
};

enum RouteMatchType {
  domain('domain', 'Domain'),
  domainSuffix('domain_suffix', 'Domain suffix'),
  domainKeyword('domain_keyword', 'Domain keyword'),
  domainRegex('domain_regex', 'Domain regex'),
  ipCidr('ip_cidr', 'IP CIDR'),
  packageName('package_name', 'Package name');

  const RouteMatchType(this.field, this.label);
  final String field;
  final String label;
}

enum RouteRuleActionType {
  route('route', 'Route'),
  reject('reject', 'Reject'),
  bypass('bypass', 'Bypass'),
  hijackDns('hijack-dns', 'Hijack DNS'),
  sniff('sniff', 'Sniff'),
  resolve('resolve', 'Resolve');

  const RouteRuleActionType(this.wire, this.label);
  final String wire;
  final String label;
}

enum RouteRulePosition {
  afterPreamble('After sniff & DNS rules'),
  top('Top of rules'),
  bottom('End of rules');

  const RouteRulePosition(this.label);
  final String label;
}

bool _isIpv4(String value) {
  if (value.isEmpty) return false;
  try {
    Uri.parseIPv4Address(value);
    return true;
  } on FormatException {
    return false;
  }
}

bool _isIpv6(String value) {
  if (value.isEmpty) return false;
  try {
    Uri.parseIPv6Address(value);
    return true;
  } on FormatException {
    return false;
  }
}

bool _isIpAddress(String value) => _isIpv4(value) || _isIpv6(value);

String _cleanHost(String value) {
  var host = value.trim();
  if (host.startsWith('[') && host.endsWith(']') && host.length > 2) {
    host = host.substring(1, host.length - 1);
  }
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  return host;
}

String _toHostCidr(String ip) {
  final cleaned = _cleanHost(ip);
  if (_isIpv4(cleaned)) return '$cleaned/32';
  if (_isIpv6(cleaned)) return '$cleaned/128';
  return '';
}

String _normalizeRouteNetwork(Object? raw) {
  final value = (raw ?? '').toString().trim().toLowerCase();
  if (value.isEmpty) return '';
  if (value.startsWith('tcp')) return 'tcp';
  if (value.startsWith('udp')) return 'udp';
  if (value.startsWith('icmp')) return 'icmp';
  return '';
}

String _normalizeRouteProtocol(Object? raw) {
  final value = (raw ?? '').toString().trim().toLowerCase();
  if (value.isEmpty) return '';
  if (singBoxSniffProtocols.contains(value)) return value;
  if (value.contains('quic') || value.contains('http/3') || value == 'h3') return 'quic';
  if (value.contains('tls') || value.contains('https') || value == 'wss') return 'tls';
  if (value.contains('http') || value == 'ws' || value == 'websocket') return 'http';
  return '';
}

String _firstNonEmptyString(Object? raw) {
  if (raw is List) {
    for (final item in raw) {
      final value = (item ?? '').toString().trim();
      if (value.isNotEmpty) return value;
    }
    return '';
  }
  return (raw ?? '').toString().trim();
}

/// Suggests a registrable/parent suffix for `domain_suffix` rules.
/// In sing-box, `"domain_suffix": "example.com"` matches both `example.com` and `*.example.com`.
String suggestDomainSuffix(String domain) {
  final cleaned = _cleanHost(domain).toLowerCase();
  if (cleaned.isEmpty || _isIpAddress(cleaned)) return '';
  final parts = cleaned.split('.').where((part) => part.isNotEmpty).toList();
  if (parts.length <= 2) return cleaned;
  final tld = parts.last;
  final sld = parts[parts.length - 2];
  if (tld.length == 2 && _secondLevelPublicSuffixes.contains(sld)) {
    return parts.length <= 3 ? cleaned : parts.sublist(parts.length - 3).join('.');
  }
  return parts.sublist(parts.length - 2).join('.');
}

/// Validates a sing-box `ip_cidr` entry (`badoption.Prefixable`: bare IP or IP/prefix).
bool isValidIpOrCidr(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return false;
  final slash = trimmed.indexOf('/');
  if (slash < 0) return _isIpAddress(trimmed);
  if (trimmed.indexOf('/', slash + 1) >= 0) return false;
  final address = trimmed.substring(0, slash);
  final prefix = int.tryParse(trimmed.substring(slash + 1));
  if (prefix == null || prefix < 0) return false;
  if (_isIpv4(address)) return prefix <= 32;
  if (_isIpv6(address)) return prefix <= 128;
  return false;
}

/// Parses comma/whitespace-separated ports (`443`) and ranges (`1000:2000`) into
/// sing-box `port` (`uint16[]`) and `port_range` (`string[]`) values.
({List<int> ports, List<String> portRanges, String? error}) parseRoutePorts(String input) {
  final tokens = input
      .split(RegExp(r'[\s,]+'))
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toList();
  if (tokens.isEmpty) return (ports: const [], portRanges: const [], error: null);
  final ports = <int>[];
  final ranges = <String>[];
  for (final token in tokens) {
    if (token.contains(':')) {
      final parts = token.split(':');
      if (parts.length != 2) {
        return (ports: const [], portRanges: const [], error: 'Enter valid ports (1-65535) or ranges (start:end)');
      }
      final startText = parts[0].trim();
      final endText = parts[1].trim();
      final start = startText.isEmpty ? 0 : int.tryParse(startText);
      final end = endText.isEmpty ? 65535 : int.tryParse(endText);
      if ((startText.isEmpty && endText.isEmpty) ||
          start == null ||
          end == null ||
          start < 0 ||
          end > 65535 ||
          start > end) {
        return (ports: const [], portRanges: const [], error: 'Enter valid ports (1-65535) or ranges (start:end)');
      }
      final normalized = '$startText:$endText';
      if (!ranges.contains(normalized)) ranges.add(normalized);
    } else {
      final port = int.tryParse(token);
      if (port == null || port < 1 || port > 65535) {
        return (ports: const [], portRanges: const [], error: 'Enter valid ports (1-65535) or ranges (start:end)');
      }
      if (!ports.contains(port)) ports.add(port);
    }
  }
  return (ports: ports, portRanges: ranges, error: null);
}

List<String> _splitValues(String raw) {
  final values = <String>[];
  for (final part in raw.split(RegExp(r'[\r\n,]+'))) {
    final trimmed = part.trim();
    if (trimmed.isNotEmpty && !values.contains(trimmed)) values.add(trimmed);
  }
  return values;
}

Object _listable<T>(List<T> items) => items.length == 1 ? items.single as Object : items;

/// Candidate routing rule fields extracted from a connection or captured request card.
class RouteRuleSeed {
  const RouteRuleSeed({
    this.domain = '',
    this.domainSuffix = '',
    this.ipCidr = '',
    this.port = '',
    this.network = '',
    this.protocol = '',
    this.packageName = '',
    this.inbound = '',
    this.currentOutbound = '',
    this.currentRule = '',
  });

  final String domain;
  final String domainSuffix;
  final String ipCidr;
  final String port;
  final String network;
  final String protocol;
  final String packageName;
  final String inbound;
  final String currentOutbound;
  final String currentRule;

  bool get hasAnyHint =>
      domain.isNotEmpty ||
      ipCidr.isNotEmpty ||
      packageName.isNotEmpty ||
      port.isNotEmpty ||
      network.isNotEmpty ||
      protocol.isNotEmpty ||
      inbound.isNotEmpty;

  RouteMatchType get defaultMatchType {
    if (domain.isNotEmpty) return RouteMatchType.domain;
    if (ipCidr.isNotEmpty) return RouteMatchType.ipCidr;
    if (packageName.isNotEmpty) return RouteMatchType.packageName;
    return RouteMatchType.domain;
  }

  String get summary {
    if (domain.isNotEmpty) return domain;
    if (ipCidr.isNotEmpty) return ipCidr;
    if (packageName.isNotEmpty) return packageName;
    if (port.isNotEmpty) return ':$port';
    return '';
  }

  String valueFor(RouteMatchType type) => switch (type) {
    RouteMatchType.domain => domain,
    RouteMatchType.domainSuffix => domainSuffix,
    RouteMatchType.domainKeyword => domain,
    RouteMatchType.domainRegex => domain.isEmpty ? '' : '^${RegExp.escape(domain)}\$',
    RouteMatchType.ipCidr => ipCidr,
    RouteMatchType.packageName => packageName,
  };

  static RouteRuleSeed fromActivity(ActivityEntry entry) {
    final capture = entry.capture;
    final connection = entry.connection;
    if (capture != null) {
      return fromCapture(capture, capture, connection: connection);
    }
    if (connection != null) {
      return fromConnection(connection);
    }
    return const RouteRuleSeed();
  }

  static RouteRuleSeed fromConnection(Json connection) {
    var domain = '';
    var ipCidr = '';
    var port = '';

    void inspectEndpoint(String raw) {
      final (host, parsedPort) = DiagnosticTarget.splitHostPort(raw);
      final cleaned = _cleanHost(host);
      if (cleaned.isNotEmpty) {
        if (_isIpAddress(cleaned)) {
          if (ipCidr.isEmpty) ipCidr = _toHostCidr(cleaned);
        } else if (domain.isEmpty) {
          domain = cleaned.toLowerCase();
        }
      }
      if (port.isEmpty && parsedPort.isNotEmpty) port = parsedPort;
    }

    inspectEndpoint((connection['domain'] ?? '').toString());
    inspectEndpoint((connection['displayDestination'] ?? '').toString());
    inspectEndpoint((connection['destination'] ?? '').toString());

    final packages = json(connection['process'])['packages'];
    final packageName = _firstNonEmptyString(packages);
    final protocol = _normalizeRouteProtocol(connection['protocol']);
    final network = _normalizeRouteNetwork(connection['network']);
    final inbound = (connection['inbound'] ?? '').toString().trim();
    final outbound = (connection['outbound'] ?? '').toString().trim();
    final rule = (connection['rule'] ?? '').toString().trim();

    return RouteRuleSeed(
      domain: domain,
      domainSuffix: suggestDomainSuffix(domain),
      ipCidr: ipCidr,
      port: port,
      network: network,
      protocol: protocol,
      packageName: packageName,
      inbound: inbound,
      currentOutbound: outbound,
      currentRule: rule,
    );
  }

  static RouteRuleSeed fromCapture(Json metadata, Json request, {Json? connection}) {
    final conn = connection != null ? fromConnection(connection) : const RouteRuleSeed();
    var domain = '';
    var ipCidr = '';
    var port = '';

    void inspectEndpoint(String raw) {
      final (host, parsedPort) = DiagnosticTarget.splitHostPort(raw);
      final cleaned = _cleanHost(host);
      if (cleaned.isNotEmpty) {
        if (_isIpAddress(cleaned)) {
          if (ipCidr.isEmpty) ipCidr = _toHostCidr(cleaned);
        } else if (domain.isEmpty) {
          domain = cleaned.toLowerCase();
        }
      }
      if (port.isEmpty && parsedPort.isNotEmpty) port = parsedPort;
    }

    inspectEndpoint((metadata['host'] ?? '').toString());
    inspectEndpoint((request['url'] ?? '').toString());
    inspectEndpoint((metadata['destination'] ?? '').toString());

    if (domain.isEmpty) domain = conn.domain;
    if (ipCidr.isEmpty) ipCidr = conn.ipCidr;
    if (port.isEmpty) port = conn.port;

    final rawUrl = (request['url'] ?? '').toString().trim();
    final parsedUri = rawUrl.contains('://') ? Uri.tryParse(rawUrl) : null;
    final schemeProto = parsedUri != null ? _normalizeRouteProtocol(parsedUri.scheme) : '';
    final reqProto = _normalizeRouteProtocol(request['protocol']);
    final metaProto = _normalizeRouteProtocol(metadata['protocol']);
    final protocol = reqProto == 'quic'
        ? 'quic'
        : schemeProto == 'tls'
            ? 'tls'
            : metaProto.isNotEmpty
                ? metaProto
                : reqProto.isNotEmpty
                    ? reqProto
                    : schemeProto.isNotEmpty
                        ? schemeProto
                        : conn.protocol;

    final network = protocol == 'quic'
        ? 'udp'
        : conn.network.isNotEmpty
            ? conn.network
            : _normalizeRouteNetwork(metadata['network']);

    var packageName = _firstNonEmptyString(metadata['packages']);
    if (packageName.isEmpty) packageName = _firstNonEmptyString(metadata['package']);
    if (packageName.isEmpty) packageName = conn.packageName;

    final inbound = (metadata['inbound'] ?? '').toString().trim().isNotEmpty
        ? (metadata['inbound'] ?? '').toString().trim()
        : conn.inbound;
    final outbound = (metadata['outbound'] ?? '').toString().trim().isNotEmpty
        ? (metadata['outbound'] ?? '').toString().trim()
        : conn.currentOutbound;
    final rule = (metadata['rule'] ?? '').toString().trim().isNotEmpty
        ? (metadata['rule'] ?? '').toString().trim()
        : conn.currentRule;

    return RouteRuleSeed(
      domain: domain,
      domainSuffix: suggestDomainSuffix(domain),
      ipCidr: ipCidr,
      port: port,
      network: network,
      protocol: protocol,
      packageName: packageName,
      inbound: inbound,
      currentOutbound: outbound,
      currentRule: rule,
    );
  }
}

bool _isPreambleRouteRule(Object? item) {
  if (item is! Map) return false;
  final action = (item['action'] ?? '').toString().trim().toLowerCase();
  if (const {'sniff', 'hijack-dns', 'resolve'}.contains(action)) return true;
  if (action.isEmpty || action == 'route') {
    final outbound = (item['outbound'] ?? '').toString().trim().toLowerCase();
    if (outbound == 'dns-out' || outbound == 'dns') return true;
    final protocol = item['protocol'];
    if (protocol == 'dns') return true;
    if (protocol is List && protocol.length == 1 && protocol.single == 'dns') return true;
  }
  return false;
}

/// Computes the insertion index in `route.rules`.
/// By default ([RouteRulePosition.afterPreamble]), routing/blocking rules are placed
/// right after leading `sniff` / `hijack-dns` / `resolve` rules so sniffed domains
/// and DNS hijacking keep working.
int computeRouteRuleInsertIndex(
  List<Object?> existingRules,
  RouteRulePosition position, {
  RouteRuleActionType action = RouteRuleActionType.route,
}) {
  return switch (position) {
    RouteRulePosition.top => 0,
    RouteRulePosition.bottom => existingRules.length,
    RouteRulePosition.afterPreamble => switch (action) {
      RouteRuleActionType.sniff || RouteRuleActionType.hijackDns || RouteRuleActionType.resolve => 0,
      _ => () {
        var index = 0;
        while (index < existingRules.length && _isPreambleRouteRule(existingRules[index])) {
          index++;
        }
        return index;
      }(),
    },
  };
}

/// Builds and validates a sing-box `route.rules[]` default rule JSON object.
({Json? rule, String? error}) buildSingBoxRouteRule({
  required RouteMatchType matchType,
  required String matchValue,
  required RouteRuleActionType action,
  String outbound = '',
  String rejectMethod = 'default',
  bool rejectNoDrop = false,
  String dnsServer = '',
  String resolveStrategy = '',
  String network = '',
  String portInput = '',
  String protocol = '',
  String inbound = '',
  String extraPackageName = '',
  bool invert = false,
}) {
  final rule = <String, dynamic>{};

  if (matchType == RouteMatchType.domainRegex) {
    final regexes = matchValue
        .split(RegExp(r'[\r\n]+'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (regexes.isEmpty) {
      return (rule: null, error: 'Enter a valid regular expression');
    }
    for (final pattern in regexes) {
      try {
        RegExp(pattern);
      } on FormatException {
        return (rule: null, error: 'Enter a valid regular expression');
      }
    }
    rule[matchType.field] = _listable(regexes);
  } else {
    final values = _splitValues(matchValue);
    if (values.isEmpty) {
      return (rule: null, error: 'Enter a match value');
    }
    if (matchType == RouteMatchType.ipCidr) {
      for (final entry in values) {
        if (!isValidIpOrCidr(entry)) {
          return (rule: null, error: 'Enter a valid IP address or CIDR');
        }
      }
      rule[matchType.field] = _listable(values);
    } else {
      for (final entry in values) {
        if (RegExp(r'\s').hasMatch(entry)) {
          return (rule: null, error: 'Match values cannot contain whitespace');
        }
      }
      final normalized = switch (matchType) {
        RouteMatchType.domain || RouteMatchType.domainSuffix || RouteMatchType.domainKeyword =>
          values.map((v) => v.toLowerCase()).toList(),
        _ => values,
      };
      rule[matchType.field] = _listable(normalized);
    }
  }

  final normalizedNetwork = network.trim().toLowerCase();
  if (normalizedNetwork.isNotEmpty) {
    if (!singBoxNetworks.contains(normalizedNetwork)) {
      return (rule: null, error: 'Invalid network');
    }
    rule['network'] = normalizedNetwork;
  }

  final parsedPorts = parseRoutePorts(portInput);
  if (parsedPorts.error != null) {
    return (rule: null, error: parsedPorts.error);
  }
  if (parsedPorts.ports.isNotEmpty) {
    rule['port'] = _listable(parsedPorts.ports);
  }
  if (parsedPorts.portRanges.isNotEmpty) {
    rule['port_range'] = _listable(parsedPorts.portRanges);
  }

  final normalizedProtocol = protocol.trim().toLowerCase();
  if (normalizedProtocol.isNotEmpty) {
    if (!singBoxSniffProtocols.contains(normalizedProtocol)) {
      return (rule: null, error: 'Invalid protocol');
    }
    rule['protocol'] = normalizedProtocol;
  }

  final normalizedInbound = inbound.trim();
  if (normalizedInbound.isNotEmpty) {
    rule['inbound'] = normalizedInbound;
  }

  if (matchType != RouteMatchType.packageName) {
    final extraPackages = _splitValues(extraPackageName);
    for (final pkg in extraPackages) {
      if (RegExp(r'\s').hasMatch(pkg)) {
        return (rule: null, error: 'Package name cannot contain whitespace');
      }
    }
    if (extraPackages.isNotEmpty) {
      rule['package_name'] = _listable(extraPackages);
    }
  }

  if (invert) {
    rule['invert'] = true;
  }

  final trimmedOutbound = outbound.trim();
  switch (action) {
    case RouteRuleActionType.route:
      if (trimmedOutbound.isEmpty) {
        return (rule: null, error: 'Select an outbound');
      }
      rule['action'] = action.wire;
      rule['outbound'] = trimmedOutbound;
    case RouteRuleActionType.reject:
      final method = rejectMethod.trim().toLowerCase();
      if (!singBoxRejectMethods.contains(method)) {
        return (rule: null, error: 'Invalid reject method');
      }
      rule['action'] = action.wire;
      if (method != 'default') rule['method'] = method;
      if (rejectNoDrop && method != 'drop') rule['no_drop'] = true;
    case RouteRuleActionType.bypass:
      rule['action'] = action.wire;
      if (trimmedOutbound.isNotEmpty) rule['outbound'] = trimmedOutbound;
    case RouteRuleActionType.hijackDns:
      rule['action'] = action.wire;
    case RouteRuleActionType.sniff:
      rule['action'] = action.wire;
    case RouteRuleActionType.resolve:
      rule['action'] = action.wire;
      final trimmedServer = dnsServer.trim();
      if (trimmedServer.isNotEmpty) rule['server'] = trimmedServer;
      final trimmedStrategy = resolveStrategy.trim().toLowerCase();
      if (trimmedStrategy.isNotEmpty && singBoxResolveStrategies.contains(trimmedStrategy)) {
        rule['strategy'] = trimmedStrategy;
      }
  }

  return (rule: rule, error: null);
}

Object? _canonicalizeRuleValue(Object? value) {
  if (value is List) {
    if (value.length == 1) return _canonicalizeRuleValue(value.single);
    return [for (final item in value) _canonicalizeRuleValue(item)];
  }
  if (value is Map) {
    final entries = <String, Object?>{};
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    for (final key in keys) {
      entries[key] = _canonicalizeRuleValue(value[key]);
    }
    return entries;
  }
  return value;
}

String _canonicalRuleSignature(Map<Object?, Object?> rule) {
  final normalized = <String, Object?>{};
  for (final entry in rule.entries) {
    final key = entry.key.toString();
    if (entry.value == null) continue;
    if (key == 'invert' && entry.value == false) continue;
    if (key == 'no_drop' && entry.value == false) continue;
    normalized[key] = _canonicalizeRuleValue(entry.value);
  }
  final action = (normalized['action'] as String? ?? '').trim();
  if (action.isEmpty) {
    normalized['action'] = 'route';
  }
  if (normalized['action'] == 'reject' && normalized['method'] == 'default') {
    normalized.remove('method');
  }
  final sorted = <String, Object?>{};
  final keys = normalized.keys.toList()..sort();
  for (final key in keys) {
    sorted[key] = normalized[key];
  }
  return jsonEncode(sorted);
}

/// Returns true if an equivalent sing-box route rule already exists in [existingRules].
bool routeRuleAlreadyExists(List<Object?> existingRules, Json candidate) {
  final target = _canonicalRuleSignature(candidate);
  for (final existing in existingRules) {
    if (existing is Map && _canonicalRuleSignature(existing) == target) {
      return true;
    }
  }
  return false;
}

class _ProfileRouteContext {
  const _ProfileRouteContext({
    required this.outbounds,
    required this.inbounds,
    required this.dnsServers,
    required this.defaultOutbound,
  });

  final List<String> outbounds;
  final List<String> inbounds;
  final List<String> dnsServers;
  final String defaultOutbound;
}

Future<_ProfileRouteContext?> _readProfileRouteContext(
  BoxController box,
  Json profile,
  int session,
) async {
  final store = ProfileConfigStore(box, profile);
  try {
    await store.load();
    if (box.remote || box.sessionRevision != session) return null;
    if (!store.ready) {
      if (store.error != null) box.report(store.error!);
      return null;
    }
    final outbounds = <String>[];
    for (final tag in [...store.tags(const ['outbounds']), ...store.tags(const ['endpoints'])]) {
      if (tag.isNotEmpty && !outbounds.contains(tag)) outbounds.add(tag);
    }
    final inbounds = <String>[];
    for (final tag in store.tags(const ['inbounds'])) {
      if (tag.isNotEmpty && !inbounds.contains(tag)) inbounds.add(tag);
    }
    final dnsServers = <String>[];
    for (final tag in store.tags(const ['dns', 'servers'])) {
      if (tag.isNotEmpty && !dnsServers.contains(tag)) dnsServers.add(tag);
    }
    final finalTag = (store.value(const ['route', 'final']) as String? ?? '').trim();
    final defaultOutbound = outbounds.contains(finalTag)
        ? finalTag
        : (outbounds.isNotEmpty ? outbounds.first : '');
    return _ProfileRouteContext(
      outbounds: outbounds,
      inbounds: inbounds,
      dnsServers: dnsServers,
      defaultOutbound: defaultOutbound,
    );
  } finally {
    store.dispose();
  }
}

/// Opens a prefilled sing-box routing rule editor for a network activity entry
/// (connection card or captured request card) and saves into the selected profile.
Future<void> createRouteRuleFromActivity(
  BuildContext context,
  BoxController box,
  ActivityEntry entry, {
  BusyRunner? runBusy,
}) => createRouteRuleFromSeed(
  context,
  box,
  RouteRuleSeed.fromActivity(entry),
  runBusy: runBusy,
);

/// Opens a prefilled sing-box routing rule editor for [seed] and saves into
/// `route.rules` of the currently selected local profile.
Future<void> createRouteRuleFromSeed(
  BuildContext context,
  BoxController box,
  RouteRuleSeed seed, {
  BusyRunner? runBusy,
}) async {
  if (box.remote) return;
  final profile = box.selectedProfile;
  if (profile == null) {
    box.messages.add(context.tr('Select a profile first'));
    return;
  }
  final session = box.sessionRevision;
  _ProfileRouteContext? meta;
  Future<void> loadMeta() async {
    meta = await _readProfileRouteContext(box, profile, session);
  }
  await (runBusy != null ? runBusy(loadMeta) : loadMeta());
  if (meta == null || !context.mounted || box.remote || box.sessionRevision != session) return;

  final routeMeta = meta!;
  final inbounds = <String>[
    ...routeMeta.inbounds,
    if (seed.inbound.isNotEmpty && !routeMeta.inbounds.contains(seed.inbound)) seed.inbound,
  ];

  Future<bool> commit(Json payload) async {
    var saved = false;
    Future<void> save() async {
      final rule = json(payload['rule']);
      final positionName = payload['position'] as String? ?? RouteRulePosition.afterPreamble.name;
      final position = RouteRulePosition.values.firstWhere(
        (item) => item.name == positionName,
        orElse: () => RouteRulePosition.afterPreamble,
      );
      final actionName = payload['action'] as String? ?? RouteRuleActionType.route.name;
      final action = RouteRuleActionType.values.firstWhere(
        (item) => item.name == actionName,
        orElse: () => RouteRuleActionType.route,
      );
      saved = await _insertRouteRule(
        box: box,
        profile: profile,
        rule: rule,
        position: position,
        action: action,
        session: session,
      );
      if (saved && context.mounted) box.messages.add(context.tr('Routing rule added'));
    }
    await (runBusy != null ? runBusy(save) : save());
    return saved;
  }

  await openForm<Json>(
    context,
    QuickRouteRulePage(
      seed: seed,
      outbounds: routeMeta.outbounds,
      inbounds: inbounds,
      dnsServers: routeMeta.dnsServers,
      defaultOutbound: routeMeta.defaultOutbound,
      onCommit: commit,
    ),
  );
}

Future<bool> _insertRouteRule({
  required BoxController box,
  required Json profile,
  required Json rule,
  required RouteRulePosition position,
  required RouteRuleActionType action,
  required int session,
}) async {
  final store = ProfileConfigStore(box, profile);
  try {
    await store.load();
    if (box.remote || box.sessionRevision != session) return false;
    if (!store.ready) {
      throw StateError(store.error ?? 'Failed to load profile configuration');
    }
    final existing = store.items(const ['route', 'rules']);
    if (routeRuleAlreadyExists(existing, rule)) {
      throw StateError('Routing rule already exists');
    }
    final insertAt = computeRouteRuleInsertIndex(existing, position, action: action);
    final next = List<Object?>.of(existing)..insert(insertAt, rule);
    return await store.set(
      const ['route', 'rules'],
      next,
      expectedRevision: store.revision,
      rethrowFailure: true,
    );
  } finally {
    store.dispose();
  }
}

class QuickRouteRulePage extends StatefulWidget {
  const QuickRouteRulePage({
    super.key,
    required this.seed,
    required this.outbounds,
    this.inbounds = const [],
    this.dnsServers = const [],
    this.defaultOutbound = '',
    this.onCommit,
  });

  final RouteRuleSeed seed;
  final List<String> outbounds;
  final List<String> inbounds;
  final List<String> dnsServers;
  final String defaultOutbound;
  final Future<bool> Function(Json payload)? onCommit;

  @override
  State<QuickRouteRulePage> createState() => _QuickRouteRulePageState();
}

class _QuickRouteRulePageState extends State<QuickRouteRulePage> {
  late RouteMatchType _matchType = widget.seed.defaultMatchType;
  late String _lastAutoValue = widget.seed.valueFor(_matchType);
  late final TextEditingController _matchValue = TextEditingController(text: _lastAutoValue);
  late RouteRuleActionType _action = widget.outbounds.isNotEmpty
      ? RouteRuleActionType.route
      : RouteRuleActionType.reject;
  late String _outbound = widget.defaultOutbound.isNotEmpty
      ? widget.defaultOutbound
      : (widget.outbounds.isNotEmpty ? widget.outbounds.first : '');
  String _bypassOutbound = '';
  String _rejectMethod = 'default';
  bool _rejectNoDrop = false;
  String _dnsServer = '';
  String _resolveStrategy = '';
  RouteRulePosition _position = RouteRulePosition.afterPreamble;
  String _network = '';
  final TextEditingController _port = TextEditingController();
  String _protocol = '';
  String _inbound = '';
  final TextEditingController _extraPackage = TextEditingController();
  bool _invert = false;
  bool _dirty = false;
  bool _saving = false;
  String? _issue;
  String? _saveError;

  @override
  void dispose() {
    _matchValue.dispose();
    _port.dispose();
    _extraPackage.dispose();
    super.dispose();
  }

  void _changed(VoidCallback update) => setState(() {
    update();
    _dirty = true;
    _issue = null;
    _saveError = null;
  });

  void _selectMatchType(RouteMatchType next) {
    if (next == _matchType) return;
    _changed(() {
      final current = _matchValue.text.trim();
      final nextAuto = widget.seed.valueFor(next);
      if (current == _lastAutoValue || current.isEmpty) {
        _matchValue.text = nextAuto;
        _lastAutoValue = nextAuto;
      } else {
        _lastAutoValue = nextAuto;
      }
      _matchType = next;
    });
  }

  ({Json? rule, String? error}) _buildRule() => buildSingBoxRouteRule(
    matchType: _matchType,
    matchValue: _matchValue.text,
    action: _action,
    outbound: _action == RouteRuleActionType.bypass ? _bypassOutbound : _outbound,
    rejectMethod: _rejectMethod,
    rejectNoDrop: _rejectNoDrop,
    dnsServer: _dnsServer,
    resolveStrategy: _resolveStrategy,
    network: _network,
    portInput: _port.text,
    protocol: _protocol,
    inbound: _inbound,
    extraPackageName: _extraPackage.text,
    invert: _invert,
  );

  Future<void> _save() async {
    if (_saving) return;
    final built = _buildRule();
    if (built.error != null || built.rule == null) {
      setState(() {
        _issue = built.error ?? 'Invalid routing rule';
        _saveError = null;
      });
      return;
    }
    final payload = <String, dynamic>{
      'rule': built.rule!,
      'position': _position.name,
      'action': _action.name,
    };
    if (widget.onCommit == null) {
      setState(() => _dirty = false);
      context.safeNestedPop<Json>(payload);
      return;
    }
    setState(() {
      _saving = true;
      _issue = null;
      _saveError = null;
    });
    try {
      final saved = await widget.onCommit!(payload);
      if (mounted && saved) {
        setState(() {
          _dirty = false;
          _saving = false;
        });
        context.safeNestedPop<Json>(payload);
      } else if (mounted) {
        setState(() => _saving = false);
      }
    } catch (failure) {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError = failure is StateError ? failure.message : BoxController.describe(failure);
        });
      }
    }
  }

  String _detectedSummary(BuildContext context) {
    final seed = widget.seed;
    final parts = <String>[
      if (seed.network.isNotEmpty) seed.network.toUpperCase(),
      if (seed.port.isNotEmpty) '${context.tr('Port')} ${seed.port}',
      if (seed.protocol.isNotEmpty) seed.protocol,
      if (seed.inbound.isNotEmpty) '${context.tr('Inbound')}: ${seed.inbound}',
      if (seed.packageName.isNotEmpty) seed.packageName,
      if (seed.currentOutbound.isNotEmpty) '${context.tr('Outbound')}: ${seed.currentOutbound}',
    ];
    if (parts.isEmpty) return '';
    return '${context.tr('Detected from record')}: ${parts.join(' · ')}';
  }

  @override
  Widget build(BuildContext context) {
    final preview = _buildRule();
    final detected = _detectedSummary(context);
    final matchHint = switch (_matchType) {
      RouteMatchType.domain => widget.seed.domain.isNotEmpty ? widget.seed.domain : 'api.example.com',
      RouteMatchType.domainSuffix => widget.seed.domainSuffix.isNotEmpty ? widget.seed.domainSuffix : 'example.com',
      RouteMatchType.domainKeyword => widget.seed.domain.isNotEmpty ? widget.seed.domain : 'example',
      RouteMatchType.domainRegex => r'^api\.example\.com$',
      RouteMatchType.ipCidr => widget.seed.ipCidr.isNotEmpty ? widget.seed.ipCidr : '1.1.1.1/32',
      RouteMatchType.packageName => widget.seed.packageName.isNotEmpty ? widget.seed.packageName : 'com.example.app',
    };
    final actionFooter = switch (_action) {
      RouteRuleActionType.route when widget.outbounds.isEmpty =>
        context.tr('No outbounds or endpoints are defined in this profile.'),
      RouteRuleActionType.bypass =>
        context.tr('Skips sing-box in auto_redirect pre-match; optional outbound is used when matched normally.'),
      RouteRuleActionType.reject =>
        context.tr('Drops or rejects matching connections according to sing-box reject method.'),
      _ => null,
    };

    return BoxEditGuard(
      dirty: _dirty,
      busy: _saving,
      child: FormPage(
        title: 'Add routing rule',
        saving: _saving,
        onSave: _save,
        error: _saveError != null
            ? context.tr(_saveError!)
            : (_issue == null ? null : context.tr(_issue!)),
        children: [
          generateSection(
            title: context.tr('Match'),
            footer: _matchType == RouteMatchType.domainRegex
                ? context.tr('Enter one regular expression per line.')
                : context.tr('Separate multiple values with commas.'),
            items: [
              AbsorbPointer(
                absorbing: _saving,
                child: ListItem<RouteMatchType>.options(
                  key: const ValueKey('quick-route-rule-match-type'),
                  title: Text(context.tr('Match type')),
                  options: RouteMatchType.values,
                  value: _matchType,
                  textBuilder: (value) => context.tr(value.label),
                  onChanged: (value) {
                    if (!_saving) _selectMatchType(value);
                  },
                ),
              ),
              FormRow(
                title: context.tr(_matchType.label),
                invalid: _issue == 'Enter a match value' ||
                    _issue == 'Enter a valid regular expression' ||
                    _issue == 'Enter a valid IP address or CIDR' ||
                    _issue == 'Match values cannot contain whitespace',
                trailing: FormRowTextField(
                  key: const ValueKey('quick-route-rule-value'),
                  controller: _matchValue,
                  hintText: matchHint,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.next,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => _changed(() {}),
                ),
              ),
            ],
          ),
          generateSection(
            title: context.tr('Action'),
            footer: actionFooter,
            items: [
              AbsorbPointer(
                absorbing: _saving,
                child: ListItem<RouteRuleActionType>.options(
                  key: const ValueKey('quick-route-rule-action'),
                  title: Text(context.tr('Rule action')),
                  options: RouteRuleActionType.values,
                  value: _action,
                  textBuilder: (value) => context.tr(value.label),
                  onChanged: (value) {
                    if (!_saving) _changed(() => _action = value);
                  },
                ),
              ),
              if (_action == RouteRuleActionType.route && widget.outbounds.isNotEmpty)
                AbsorbPointer(
                  absorbing: _saving,
                  child: ListItem<String>.options(
                    key: const ValueKey('quick-route-rule-outbound'),
                    title: Text(context.tr('Outbound')),
                    options: widget.outbounds,
                    value: widget.outbounds.contains(_outbound) ? _outbound : widget.outbounds.first,
                    textBuilder: (value) => value,
                    onChanged: (value) {
                      if (!_saving) _changed(() => _outbound = value);
                    },
                  ),
                ),
              if (_action == RouteRuleActionType.bypass)
                AbsorbPointer(
                  absorbing: _saving,
                  child: ListItem<String>.options(
                    key: const ValueKey('quick-route-rule-outbound'),
                    title: Text(context.tr('Outbound')),
                    options: ['', ...widget.outbounds],
                    value: widget.outbounds.contains(_bypassOutbound) ? _bypassOutbound : '',
                    textBuilder: (value) => value.isEmpty ? context.tr('None') : value,
                    onChanged: (value) {
                      if (!_saving) _changed(() => _bypassOutbound = value);
                    },
                  ),
                ),
              if (_action == RouteRuleActionType.reject) ...[
                AbsorbPointer(
                  absorbing: _saving,
                  child: ListItem<String>.options(
                    key: const ValueKey('quick-route-rule-reject-method'),
                    title: Text(context.tr('Reject method')),
                    options: singBoxRejectMethods,
                    value: _rejectMethod,
                    textBuilder: (value) => context.tr(switch (value) {
                      'default' => 'Default',
                      'drop' => 'Drop',
                      'reply' => 'Reply (ICMP)',
                      _ => value,
                    }),
                    onChanged: (value) {
                      if (!_saving) {
                        _changed(() {
                          _rejectMethod = value;
                          if (value == 'drop') _rejectNoDrop = false;
                        });
                      }
                    },
                  ),
                ),
                if (_rejectMethod != 'drop')
                  FormRow(
                    key: const ValueKey('quick-route-rule-reject-no-drop'),
                    title: context.tr('Disable auto drop (no_drop)'),
                    onPressed: _saving ? null : () => _changed(() => _rejectNoDrop = !_rejectNoDrop),
                    trailing: Switch(
                      value: _rejectNoDrop,
                      onChanged: _saving ? null : (value) => _changed(() => _rejectNoDrop = value),
                    ),
                  ),
              ],
              if (_action == RouteRuleActionType.resolve) ...[
                AbsorbPointer(
                  absorbing: _saving,
                  child: ListItem<String>.options(
                    key: const ValueKey('quick-route-rule-dns-server'),
                    title: Text(context.tr('DNS server')),
                    options: ['', ...widget.dnsServers],
                    value: widget.dnsServers.contains(_dnsServer) ? _dnsServer : '',
                    textBuilder: (value) => value.isEmpty ? context.tr('Default') : value,
                    onChanged: (value) {
                      if (!_saving) _changed(() => _dnsServer = value);
                    },
                  ),
                ),
                AbsorbPointer(
                  absorbing: _saving,
                  child: ListItem<String>.options(
                    key: const ValueKey('quick-route-rule-resolve-strategy'),
                    title: Text(context.tr('Domain strategy')),
                    options: ['', ...singBoxResolveStrategies],
                    value: _resolveStrategy,
                    textBuilder: (value) => value.isEmpty ? context.tr('Default') : value,
                    onChanged: (value) {
                      if (!_saving) _changed(() => _resolveStrategy = value);
                    },
                  ),
                ),
              ],
              AbsorbPointer(
                absorbing: _saving,
                child: ListItem<RouteRulePosition>.options(
                  key: const ValueKey('quick-route-rule-position'),
                  title: Text(context.tr('Insert position')),
                  options: RouteRulePosition.values,
                  value: _position,
                  textBuilder: (value) => context.tr(value.label),
                  onChanged: (value) {
                    if (!_saving) _changed(() => _position = value);
                  },
                ),
              ),
            ],
          ),
          generateSection(
            title: context.tr('Optional conditions'),
            footer: detected.isEmpty ? null : detected,
            items: [
              AbsorbPointer(
                absorbing: _saving,
                child: ListItem<String>.options(
                  key: const ValueKey('quick-route-rule-network'),
                  title: Text(context.tr('Network')),
                  options: ['', ...singBoxNetworks],
                  value: _network,
                  textBuilder: (value) => value.isEmpty ? context.tr('Any') : value.toUpperCase(),
                  onChanged: (value) {
                    if (!_saving) _changed(() => _network = value);
                  },
                ),
              ),
              FormRow(
                title: context.tr('Port'),
                invalid: _issue == 'Enter valid ports (1-65535) or ranges (start:end)',
                trailing: FormRowTextField(
                  key: const ValueKey('quick-route-rule-port'),
                  controller: _port,
                  hintText: widget.seed.port.isNotEmpty ? widget.seed.port : '443 / 1000:2000',
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.next,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => _changed(() {}),
                ),
              ),
              AbsorbPointer(
                absorbing: _saving,
                child: ListItem<String>.options(
                  key: const ValueKey('quick-route-rule-protocol'),
                  title: Text(context.tr('Protocol')),
                  options: ['', ...singBoxSniffProtocols],
                  value: _protocol,
                  textBuilder: (value) => value.isEmpty ? context.tr('Any') : value,
                  onChanged: (value) {
                    if (!_saving) _changed(() => _protocol = value);
                  },
                ),
              ),
              if (widget.inbounds.isNotEmpty)
                AbsorbPointer(
                  absorbing: _saving,
                  child: ListItem<String>.options(
                    key: const ValueKey('quick-route-rule-inbound'),
                    title: Text(context.tr('Inbound')),
                    options: ['', ...widget.inbounds],
                    value: _inbound,
                    textBuilder: (value) => value.isEmpty ? context.tr('Any') : value,
                    onChanged: (value) {
                      if (!_saving) _changed(() => _inbound = value);
                    },
                  ),
                ),
              if (_matchType != RouteMatchType.packageName)
                FormRow(
                  title: context.tr('Package name'),
                  invalid: _issue == 'Package name cannot contain whitespace',
                  trailing: FormRowTextField(
                    key: const ValueKey('quick-route-rule-package'),
                    controller: _extraPackage,
                    hintText: widget.seed.packageName.isNotEmpty
                        ? widget.seed.packageName
                        : context.tr('Optional'),
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.done,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (_) => _changed(() {}),
                  ),
                ),
              FormRow(
                key: const ValueKey('quick-route-rule-invert'),
                title: context.tr('Invert match'),
                onPressed: _saving ? null : () => _changed(() => _invert = !_invert),
                trailing: Switch(
                  value: _invert,
                  onChanged: _saving ? null : (value) => _changed(() => _invert = value),
                ),
              ),
            ],
          ),
          if (preview.rule != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: BoxField(
                label: context.tr('Rule JSON'),
                borderRadius: AppRadius.md,
                child: Container(
                  key: const ValueKey('quick-route-rule-preview'),
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: context.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
                    borderRadius: AppRadius.md,
                  ),
                  child: SelectableText(_prettyJson.convert(preview.rule), style: _monospace),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
