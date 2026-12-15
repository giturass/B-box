import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:b_box_ui/common/http_message.dart';
import 'package:b_box_ui/main.dart';
import 'package:b_box_ui/pages/requests.dart';
import 'package:b_box_ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

String _makeJwt(Map<String, dynamic> header, Map<String, dynamic> payload, {String signature = 'c2lnbmF0dXJl'}) {
  String encode(Map<String, dynamic> map) => base64Url.encode(utf8.encode(jsonEncode(map))).replaceAll('=', '');
  return '${encode(header)}.${encode(payload)}.$signature';
}

void main() {
  group('JWT parser and extractor', () {
    test('parses Bearer JWT with standard claims and expiry checks', () {
      final token = _makeJwt(
        {'alg': 'RS256', 'typ': 'JWT', 'kid': 'k1'},
        {
          'iss': 'https://auth.example.com',
          'sub': 'user-42',
          'aud': ['api', 'mobile'],
          'iat': 1700000000,
          'nbf': 1700000010,
          'exp': 1700003600,
        },
      );
      final parsed = parseJwt('Bearer $token', source: 'Authorization');
      expect(parsed, isNotNull);
      expect(parsed!.algorithm, 'RS256');
      expect(parsed.tokenType, 'JWT');
      expect(parsed.keyId, 'k1');
      expect(parsed.issuer, 'https://auth.example.com');
      expect(parsed.subject, 'user-42');
      expect(parsed.audience, 'api, mobile');
      expect(parsed.signature, 'c2lnbmF0dXJl');
      expect(parsed.isNotYetValidAt(DateTime.fromMillisecondsSinceEpoch(1700000005 * 1000, isUtc: true)), isTrue);
      expect(parsed.isExpiredAt(DateTime.fromMillisecondsSinceEpoch(1700001000 * 1000, isUtc: true)), isFalse);
      expect(parsed.isExpiredAt(DateTime.fromMillisecondsSinceEpoch(1700003600 * 1000, isUtc: true)), isTrue);
    });

    test('extracts and deduplicates JWTs from headers, cookies, query, and JSON body', () {
      final authJwt = _makeJwt({'alg': 'HS256', 'typ': 'JWT'}, {'sub': 'a'});
      final cookieJwt = _makeJwt({'alg': 'HS256'}, {'sub': 'b'});
      final queryJwt = _makeJwt({'alg': 'ES256'}, {'sub': 'c'});
      final bodyJwt = _makeJwt({'alg': 'none'}, {'sub': 'd'}, signature: '');

      final tokens = extractCapturedJwts(
        headers: [
          {'name': 'Authorization', 'value': 'Bearer $authJwt'},
          {'name': 'X-Duplicate', 'value': authJwt},
          {'name': 'Cookie', 'value': 'session=$cookieJwt; theme=dark'},
        ],
        response: false,
        url: 'https://api.example.com/v1?access_token=$queryJwt&other=1.2.3',
        bodyText: jsonEncode({'data': {'idToken': bodyJwt}, 'ignored': 'not.a.jwt'}),
      );

      expect(tokens.map((t) => t.source).toList(), [
        'Authorization',
        'Cookie: session',
        'Query: access_token',
        'Body: data.idToken',
      ]);
      expect(tokens.last.signature, isEmpty);
    });

    test('rejects non-JWT dotted strings and missing alg', () {
      expect(parseJwt('1.2.3'), isNull);
      expect(parseJwt('not-a-token'), isNull);
      expect(parseJwt(_makeJwt({'typ': 'JWT'}, {'sub': 'missing-alg'})), isNull);
      expect(parseJwt('e30.e30.invalid!sig'), isNull);
    });
  });

  group('GraphQL body parser', () {
    test('parses single JSON GraphQL query with variables and extensions', () {
      final ops = parseGraphqlBody(jsonEncode({
        'operationName': 'GetUser',
        'query': 'query GetUser(\$id: ID!) { user(id: \$id) { id name } }',
        'variables': {'id': '42'},
        'extensions': {'persistedQuery': {'version': 1}},
      }), mime: 'application/json; charset=utf-8');

      expect(ops, hasLength(1));
      expect(ops.single.operationType, 'query');
      expect(ops.single.operationName, 'GetUser');
      expect(ops.single.variablesJson, contains('"id": "42"'));
      expect(ops.single.extensionsJson, contains('"version": 1'));
    });

    test('parses batched operations, raw application/graphql, and stringified variables', () {
      final batched = parseGraphqlBody(jsonEncode([
        {'query': 'mutation SaveItem { save { ok } }', 'variables': '{"x":1}'},
        {'query': '# comment\n{ viewer { login } }'},
      ]), mime: 'application/json');
      expect(batched, hasLength(2));
      expect(batched[0].operationType, 'mutation');
      expect(batched[0].operationName, 'SaveItem');
      expect(batched[0].variablesJson, contains('"x": 1'));
      expect(batched[1].operationType, 'query');
      expect(batched[1].operationName, isEmpty);

      final raw = parseGraphqlBody('subscription OnMessage { messageAdded { id } }', mime: 'application/graphql');
      expect(raw, hasLength(1));
      expect(raw.single.operationType, 'subscription');
      expect(raw.single.operationName, 'OnMessage');
    });

    test('ignores non-GraphQL JSON payloads that happen to contain a query key', () {
      expect(parseGraphqlBody(jsonEncode({'query': 'flutter widgets', 'page': 1}), mime: 'application/json'), isEmpty);
      expect(parseGraphqlBody(jsonEncode({'query': 'SELECT * FROM users'}), mime: 'application/json'), isEmpty);
      expect(parseGraphqlBody('{"not": "graphql"}', mime: 'application/json'), isEmpty);
    });
  });

  group('RequestDetailPage JWT and GraphQL inspectors', () {
    late BoxController box;
    late StreamController<dynamic> events;

    setUpAll(() async {
      final mono = await File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytes();
      await (FontLoader('JetBrainsMono')..addFont(Future.value(ByteData.sublistView(mono)))).load();
    });

    Future<void> mount(WidgetTester tester, Json detail) async {
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      tester.view.physicalSize = const Size(420, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const channel = MethodChannel('test.request_jwt_graphql');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'preferences': {'theme': 'light'},
            'profiles': [{'id': 1, 'name': 'Default'}],
            'dashboard': {'status': 'Started', 'selectedProfileId': 1},
          };
        }
        if (call.method == 'capture.detail') return detail;
        return null;
      });
      events = StreamController<dynamic>.broadcast();
      box = BoxController(channel: channel, events: events.stream);
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await events.close();
        messenger.setMockMethodCallHandler(channel, null);
      });
    }

    testWidgets('renders decoded JWT section and structured GraphQL body with raw toggle', (tester) async {
      final expiredJwt = _makeJwt(
        {'alg': 'HS256', 'typ': 'JWT'},
        {'sub': 'alice', 'iss': 'auth.test', 'exp': 1000000000},
      );
      final validJwt = _makeJwt(
        {'alg': 'RS256', 'typ': 'JWT'},
        {'sub': 'bob', 'exp': 4102444800},
      );
      final reqBody = jsonEncode({
        'operationName': 'GetProfile',
        'query': 'query GetProfile(\$id: ID!) {\n  profile(id: \$id) { name }\n}',
        'variables': {'id': 'alice'},
      });
      final resBody = jsonEncode({'access_token': validJwt});

      await mount(tester, {
        'id': 'req-gql-1',
        'complete': true,
        'durationMs': 18,
        'metadata': {'host': 'api.test', 'protocol': 'https'},
        'request': {
          'method': 'POST',
          'url': 'https://api.test/graphql',
          'protocol': 'HTTP/2.0',
          'headers': [
            {'name': 'Authorization', 'value': 'Bearer $expiredJwt'},
            {'name': 'Content-Type', 'value': 'application/json'},
          ],
          'bodyBytes': reqBody.length,
          'capturedBytes': reqBody.length,
          'bodyComplete': true,
        },
        'requestPreview': {'encoding': 'text', 'text': reqBody, 'offset': 0, 'nextOffset': reqBody.length},
        'response': {
          'status': 200,
          'protocol': 'HTTP/2.0',
          'headers': [
            {'name': 'Content-Type', 'value': 'application/json'},
          ],
          'bodyBytes': resBody.length,
          'capturedBytes': resBody.length,
          'bodyComplete': true,
        },
        'responsePreview': {'encoding': 'text', 'text': resBody, 'offset': 0, 'nextOffset': resBody.length},
      });

      openPage(tester.element(find.byType(HomePage, skipOffstage: false)), const RequestDetailPage(id: 'req-gql-1'));
      await tester.pumpAndSettle();

      // Switch to Response view -> JWT extracted from JSON response body
      await tester.tap(find.byKey(const ValueKey('detail-part-Response')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('request-jwt-section')), findsOneWidget);
      expect(find.text('Body: access_token'), findsOneWidget);
      expect(find.text('RS256 · JWT'), findsOneWidget);
      expect(find.text('Valid'), findsOneWidget);

      // Switch to Request view -> JWT inspector + GraphQL structured body
      await tester.tap(find.byKey(const ValueKey('detail-part-Request')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('request-jwt-section')), findsOneWidget);
      expect(find.text('Authorization'), findsWidgets);
      expect(find.text('HS256 · JWT'), findsOneWidget);
      expect(find.text('Expired'), findsOneWidget);
      expect(find.textContaining('"sub": "alice"'), findsOneWidget);

      expect(find.byKey(const ValueKey('captured-body-graphql')), findsOneWidget);
      expect(find.text('GraphQL'), findsWidgets);
      expect(find.text('QUERY'), findsOneWidget);
      expect(find.text('GetProfile'), findsOneWidget);
      expect(find.text('Variables'), findsOneWidget);

      // Toggle GraphQL parsed view -> original formatted JSON
      await tester.ensureVisible(find.byTooltip('Show original'));
      await tester.tap(find.byTooltip('Show original'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('captured-body-graphql')), findsNothing);
      expect(find.byKey(const ValueKey('captured-body-text')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
