// Adapted from FlClash v0.9.6-pre.3+1 test/common/ip_quality_test.dart (GPL-3.0).
import 'package:b_box_ui/common/ip_probe.dart';
import 'package:b_box_ui/common/ip_quality.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/ip_probe.dart';

const _ip = '203.0.113.9';

const _hosts = {
  IpQualitySource.identMe: 'ident.me',
  IpQualitySource.ipApiCom: 'ip-api.com',
  IpQualitySource.ipQuery: 'api.ipquery.io',
  IpQualitySource.ipLocate: 'iplocate.io',
  IpQualitySource.proxyCheck: 'proxycheck.io',
  IpQualitySource.ipApiIs: 'api.ipapi.is',
};

typedef _Reply = ProbeReply;

_Reply _ok(Object body, [Duration delay = Duration.zero]) =>
    (status: 200, body: body, delay: delay);

_Reply _status(int status) =>
    (status: status, body: null, delay: Duration.zero);

({FakeIpProbe adapter, Future<IpQuality> result}) _lookup(
  Map<String, _Reply> replies, {
  Duration timeout = const Duration(seconds: 8),
}) {
  final adapter = FakeIpProbe(replies);
  addTearDown(adapter.close);
  return (
    adapter: adapter,
    result: lookupIpQuality(adapter, _ip, timeout: timeout),
  );
}

void main() {
  final samples = <IpQualitySource, (Object, IpQuality)>{
    IpQualitySource.identMe: (
      {
        'ip': _ip,
        'aso': 'Example Broadband',
        'asn': 64500,
        'type': 'isp',
        'cc': 'GB',
      },
      const IpQuality(
        ip: _ip,
        type: IpType.residential,
        reports: [IpSourceReport(source: IpQualitySource.identMe)],
        organization: 'Example Broadband',
        asn: 64500,
      ),
    ),
    IpQualitySource.ipApiCom: (
      {
        'status': 'success',
        'isp': 'Example Hosting',
        'org': 'Example Cloud',
        'as': 'AS64501 Example Hosting',
        'mobile': false,
        'proxy': true,
        'hosting': true,
      },
      const IpQuality(
        ip: _ip,
        type: IpType.hosting,
        reports: [
          IpSourceReport(source: IpQualitySource.ipApiCom, proxy: true),
        ],
        organization: 'Example Cloud',
        asn: 64501,
      ),
    ),
    IpQualitySource.ipQuery: (
      {
        'ip': _ip,
        'isp': {'asn': 'AS64502', 'org': 'Example Mobile', 'isp': 'Example'},
        'risk': {
          'is_mobile': true,
          'is_vpn': false,
          'is_tor': true,
          'is_proxy': false,
          'is_datacenter': false,
          'risk_score': 0,
        },
      },
      const IpQuality(
        ip: _ip,
        type: IpType.mobile,
        reports: [
          IpSourceReport(
            source: IpQualitySource.ipQuery,
            vpn: false,
            proxy: false,
            tor: true,
          ),
        ],
        organization: 'Example Mobile',
        asn: 64502,
      ),
    ),
    IpQualitySource.ipLocate: (
      {
        'ip': _ip,
        'asn': {'asn': 'AS64503', 'name': 'Example Broadband', 'type': 'isp'},
        'privacy': {
          'is_abuser': false,
          'is_hosting': true,
          'is_proxy': false,
          'is_tor': false,
          'is_vpn': false,
        },
        'company': {'name': 'Example Leasing', 'type': 'hosting'},
      },
      const IpQuality(
        ip: _ip,
        type: IpType.hosting,
        reports: [
          IpSourceReport(
            source: IpQualitySource.ipLocate,
            vpn: false,
            proxy: false,
            tor: false,
            abuser: false,
          ),
        ],
        organization: 'Example Leasing',
        asn: 64503,
      ),
    ),
    IpQualitySource.proxyCheck: (
      {
        'status': 'ok',
        _ip: {
          'network': {
            'asn': 'AS64504',
            'organisation': 'Example Business',
            'type': 'Business',
          },
          'detections': {
            'proxy': false,
            'vpn': true,
            'tor': false,
            'hosting': false,
            'compromised': false,
            'scraper': false,
            'risk': 0,
          },
        },
      },
      const IpQuality(
        ip: _ip,
        type: IpType.business,
        reports: [
          IpSourceReport(
            source: IpQualitySource.proxyCheck,
            vpn: true,
            proxy: false,
            tor: false,
            abuser: false,
          ),
        ],
        organization: 'Example Business',
        asn: 64504,
      ),
    ),
    IpQualitySource.ipApiIs: (
      {
        'ip': _ip,
        'is_datacenter': true,
        'is_mobile': false,
        'is_vpn': false,
        'is_proxy': false,
        'is_tor': true,
        'is_abuser': true,
        'company': {'name': 'VPS ACE', 'type': 'business'},
        'asn': {'asn': 36352, 'org': 'HostPapa', 'type': 'hosting'},
      },
      const IpQuality(
        ip: _ip,
        type: IpType.hosting,
        reports: [
          IpSourceReport(
            source: IpQualitySource.ipApiIs,
            vpn: false,
            proxy: false,
            tor: true,
            abuser: true,
          ),
        ],
        organization: 'VPS ACE',
        asn: 36352,
      ),
    ),
  };

  for (final MapEntry(key: source, value: (body, expected))
      in samples.entries) {
    test('reads the type and report from ${source.label}', () async {
      final lookup = _lookup({_hosts[source]!: _ok(body)});
      expect(await lookup.result, expected);
    });
  }

  test('looks up the target address instead of the caller', () async {
    final lookup = _lookup({});
    await expectLater(lookup.result, throwsA(isA<IpQualityLookupException>()));
    expect(
      lookup.adapter.requested.map((uri) => uri.toString()),
      unorderedEquals([
        'https://ident.me/json',
        'http://ip-api.com/json/$_ip?fields=status,isp,org,as,mobile,proxy,hosting',
        'https://api.ipquery.io/$_ip?format=json',
        'https://iplocate.io/api/lookup/$_ip',
        'https://proxycheck.io/v3/$_ip',
        'https://api.ipapi.is/?q=$_ip',
      ]),
    );
  });

  test('applies an eight-second default timeout to every source', () async {
    final lookup = _lookup({});
    await expectLater(lookup.result, throwsA(isA<IpQualityLookupException>()));
    expect(lookup.adapter.timeouts, everyElement(const Duration(seconds: 8)));
  });

  test('user cancellation stops the lookup without launching later waves', () async {
    final lookup = _lookup({
      'iplocate.io': _ok(
        {'company': {'type': 'business'}},
        const Duration(seconds: 2),
      ),
    });
    final assertion = expectLater(lookup.result, throwsA(isA<IpProbeCancelled>()));
    lookup.adapter.cancel();
    await assertion;
    expect(lookup.adapter.requested, hasLength(3));
    expect(lookup.adapter.cancelledHosts, contains('iplocate.io'));
  });

  test('a string flag is not treated as a declared hosting type', () async {
    final lookup = _lookup({
      'api.ipquery.io': _ok({'risk': {'is_datacenter': 'true', 'is_tor': 'true'}}),
    });
    final quality = await lookup.result;
    expect(quality.type, IpType.residential);
    expect(quality.reports, const [IpSourceReport(source: IpQualitySource.ipQuery)]);
    expect(quality.score, isNull);
    expect(quality.level, isNull);
    expect(lookup.adapter.requested, hasLength(3));
  });

  test('malformed JSON remains a failed source', () async {
    final lookup = _lookup({'iplocate.io': _ok('<html>captcha</html>')});
    await expectLater(
      lookup.result,
      throwsA(
        isA<IpQualityLookupException>().having(
          (error) => error.failures,
          'failures',
          contains((
            source: IpQualitySource.ipLocate,
            status: IpQualitySourceStatus.failed,
          )),
        ),
      ),
    );
  });

  test('waits for every source in the scoring wave and merges reports', () async {
    final lookup = _lookup({
      'iplocate.io': _ok({
        'asn': {'asn': 'AS64503', 'name': 'Locate ISP', 'type': 'business'},
        'company': {'name': 'Locate Corp', 'type': 'business'},
        'privacy': {
          'is_vpn': true,
          'is_proxy': false,
          'is_tor': false,
          'is_abuser': false,
          'is_hosting': false,
        },
      }, const Duration(milliseconds: 40)),
      'api.ipquery.io': _ok({
        'isp': {'asn': 'AS64502', 'org': 'Query Cloud'},
        'risk': {
          'is_datacenter': true,
          'is_mobile': false,
          'is_vpn': false,
          'is_proxy': false,
          'is_tor': false,
        },
      }, const Duration(milliseconds: 10)),
      'proxycheck.io': _ok({
        'status': 'ok',
        _ip: {
          'network': {
            'asn': 'AS64504',
            'organisation': 'ProxyCheck Org',
            'type': 'Residential',
          },
          'detections': {
            'vpn': true,
            'proxy': true,
            'tor': false,
            'hosting': false,
            'compromised': true,
            'scraper': false,
          },
        },
      }, const Duration(milliseconds: 20)),
    });

    final quality = await lookup.result;

    expect(
      lookup.adapter.requested.map((uri) => uri.host),
      unorderedEquals(['iplocate.io', 'api.ipquery.io', 'proxycheck.io']),
    );
    expect(quality.type, IpType.hosting);
    expect(quality.organization, 'Locate Corp');
    expect(quality.asn, 64503);
    expect(quality.reports, hasLength(3));
    expect(quality.tallyOf(IpFlag.vpn), (hits: 2, reporters: 3));
    expect(quality.tallyOf(IpFlag.proxy), (hits: 1, reporters: 3));
    expect(quality.tallyOf(IpFlag.tor), (hits: 0, reporters: 3));
    expect(quality.tallyOf(IpFlag.abuser), (hits: 1, reporters: 2));
    // 100 - 25 (hosting) - 10 (2/3 vpn) - 7 (1/3 proxy) - 55 (abuser) = 3.
    expect(quality.score, 3);
    expect(quality.level, IpQualityLevel.risky);
    expect(IpQuality.fromJson(quality.toJson()), quality);
  });

  test('asks the fallback wave only when the scoring wave yields no type', () async {
    final lookup = _lookup({
      'ident.me': _ok({'ip': _ip, 'type': 'business', 'aso': 'Fallback Org', 'asn': 64510}),
    });

    final quality = await lookup.result;

    expect(quality.type, IpType.business);
    expect(quality.organization, 'Fallback Org');
    expect(quality.asn, 64510);
    expect(quality.score, isNull);
    expect(quality.level, isNull);
    expect(lookup.adapter.requested, hasLength(6));
  });

  test('falls back to an inferred residential type when no source states one', () async {
    final lookup = _lookup({
      'ip-api.com': _ok({
        'status': 'success',
        'isp': 'Example Broadband',
        'hosting': false,
        'mobile': false,
        'proxy': false,
      }),
    });

    final quality = await lookup.result;

    expect(quality.type, IpType.residential);
    expect(quality.organization, 'Example Broadband');
    expect(quality.score, isNull);
    expect(lookup.adapter.requested, hasLength(6));
  });

  for (final (type, vpn, proxy, tor, abuser, expectedScore, expectedLevel) in [
    (IpType.residential, false, false, false, false, 100, IpQualityLevel.good),
    (IpType.mobile, false, false, false, false, 100, IpQualityLevel.good),
    (IpType.business, false, false, false, false, 90, IpQualityLevel.good),
    (IpType.hosting, false, false, false, false, 75, IpQualityLevel.normal),
    (IpType.residential, true, false, false, false, 85, IpQualityLevel.good),
    (IpType.business, true, true, false, false, 55, IpQualityLevel.normal),
    (IpType.residential, false, false, true, false, 30, IpQualityLevel.risky),
    (IpType.hosting, false, false, false, true, 20, IpQualityLevel.risky),
    (IpType.hosting, true, true, true, true, 0, IpQualityLevel.risky),
  ]) {
    test(
      'scoring and serialization: $type vpn=$vpn proxy=$proxy tor=$tor abuser=$abuser',
      () {
        final quality = IpQuality(
          ip: _ip,
          type: type,
          reports: [
            IpSourceReport(
              source: IpQualitySource.ipLocate,
              vpn: vpn,
              proxy: proxy,
              tor: tor,
              abuser: abuser,
            ),
          ],
        );
        expect(quality.score, expectedScore);
        expect(quality.level, expectedLevel);
        expect(IpQuality.fromJson(quality.toJson()), quality);
      },
    );
  }

  test('rejects legacy cached JSON without source reports', () {
    expect(
      () => IpQuality.fromJson({
        'ip': _ip,
        'source': 'identMe',
        'type': 'business',
        'organization': 'Legacy Org',
        'asn': 64500,
      }),
      throwsA(isA<FormatException>()),
    );
  });

  test('lists why each source failed when none determines a type', () async {
    final lookup = _lookup({
      'ident.me': _ok({'ip': '198.51.100.1', 'type': 'isp'}),
      'ip-api.com': _ok({'status': 'fail', 'message': 'private range'}),
      'api.ipquery.io': _status(429),
      'iplocate.io': _ok({
        'company': {'name': 'Example Leasing'},
      }),
      'proxycheck.io': _ok({'status': 'denied', 'message': 'limit reached'}),
      'api.ipapi.is': _ok({
        'is_datacenter': true,
      }, const Duration(milliseconds: 300)),
    }, timeout: const Duration(milliseconds: 100));

    await expectLater(
      lookup.result,
      throwsA(
        isA<IpQualityLookupException>().having(
          (error) => error.failures,
          'failures',
          [
            (
              source: IpQualitySource.identMe,
              status: IpQualitySourceStatus.ipMismatch,
            ),
            (
              source: IpQualitySource.ipApiCom,
              status: IpQualitySourceStatus.failed,
            ),
            (
              source: IpQualitySource.ipQuery,
              status: IpQualitySourceStatus.rateLimited,
            ),
            (
              source: IpQualitySource.ipLocate,
              status: IpQualitySourceStatus.noType,
            ),
            (
              source: IpQualitySource.proxyCheck,
              status: IpQualitySourceStatus.rateLimited,
            ),
            (
              source: IpQualitySource.ipApiIs,
              status: IpQualitySourceStatus.timeout,
            ),
          ],
        ),
      ),
    );
  });
}
