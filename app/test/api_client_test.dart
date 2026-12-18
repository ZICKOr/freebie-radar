import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:freebie_radar/api.dart';
import 'package:freebie_radar/feed_query.dart';

/// This group uses real sockets: spins up an in-process HttpServer to verify
/// request line, query string, Cookie header — the things that actually break
/// (mocks bypass them).

void main() {
  late HttpServer server;
  late String baseUrl;
  final seenPaths = <String>[];
  final seenCookies = <String?>[];
  var loginSetsCookie = true;
  var redirectBootstrap = false;

  Future<void> serve(HttpRequest request) async {
    seenPaths.add('${request.method} ${request.uri.path}?${request.uri.query}');
    seenCookies.add(request.headers.value(HttpHeaders.cookieHeader));

    Future<void> json(int status, Object? body, {List<String>? setCookies}) async {
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      for (final cookie in setCookies ?? const <String>[]) {
        request.response.headers.add(HttpHeaders.setCookieHeader, cookie);
      }
      request.response.write(jsonEncode(body));
      await request.response.close();
    }

    final path = request.uri.path;
    if (path == '/api/items' && request.method == 'GET') {
      return json(200, {
        'total': 1,
        'limit': 20,
        'offset': 0,
        'items': [
          {
            'id': 1,
            'source_id': 'epic-free',
            'title': 'Epic freebie',
            'summary': 'Limited-time free',
            'category': 'game',
            'tags': ['epic'],
            'published_at': '2026-12-10T08:00:29Z',
            'is_free': 1,
            'dupCount': 2,
          },
        ],
      });
    }
    if (path == '/api/items/999') {
      return json(404, {'error': 'not found'});
    }
    if (path == '/api/auth/password/login') {
      return json(
        200,
        {
          'ok': true,
          'user': {'id': 7, 'username': 'lan', 'name': 'lan'},
        },
        setCookies: loginSetsCookie ? ['radar_session=abc123; Path=/; HttpOnly; SameSite=Lax'] : null,
      );
    }
    if (path == '/api/auth/logout') {
      return json(200, {'ok': true}, setCookies: ['radar_session=; Path=/; Max-Age=0']);
    }
    if (path == '/api/me/items/1' && request.method == 'PATCH') {
      final cookie = request.headers.value(HttpHeaders.cookieHeader);
      if (cookie != 'radar_session=abc123') {
        return json(401, {'error': 'Login required', 'needLogin': true});
      }
      return json(200, {'ok': true, 'id': 1, 'starred': true, 'liked': false, 'read': false, 'hidden': false});
    }
    if (path == '/api/redirect') {
      request.response.statusCode = 302;
      request.response.headers.add(HttpHeaders.locationHeader, '/api/items');
      await request.response.close();
      return;
    }
    if (path == '/api/site/bootstrap') {
      if (redirectBootstrap) {
        request.response.statusCode = 302;
        request.response.headers.add(HttpHeaders.locationHeader, '/api/items');
        await request.response.close();
        return;
      }
      return json(200, {'siteMode': 'selfhost', 'user': null});
    }
    return json(404, {'error': 'no route'});
  }

  setUp(() async {
    seenPaths.clear();
    seenCookies.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(serve);
    baseUrl = 'http://127.0.0.1:${server.port}';
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('List request: query string built from FeedQuery, response parses to RadarItem', () async {
    final api = HttpRadarApi(baseUrl: baseUrl, session: MemorySessionCookieStore());
    final page = await api.items(const FeedQuery(preset: 'verified', search: 'freebie', range: FeedRange.day7));
    expect(seenPaths.single, contains('preset=verified'));
    expect(seenPaths.single, contains('search=freebie'));
    expect(seenPaths.single, contains('maxAgeDays=7'));
    expect(page.total, 1);
    expect(page.items.single.title, 'Epic freebie');
    expect(page.items.single.isFree, isTrue);
    expect(page.items.single.dupCount, 2);
    expect(page.items.single.category, 'game');
  });

  test('4xx/5xx: verbatim error into ApiFailure, with status code and needLogin flag', () async {
    await expectLater(
      api.item(999),
      throwsA(isA<ApiFailure>()
          .having((error) => error.status, 'status', 404)
          .having((error) => error.message, 'message', contains('not found'))),
    );
    // Unauthenticated write: 401 + needLogin, UI uses this to show "sign in" not generic error.
    await expectLater(
      api.patchState(1, starred: true),
      throwsA(isA<ApiFailure>()
          .having((error) => error.needLogin, 'needLogin', isTrue)),
    );
  });

  test('Login gets session Cookie and sends it; logout clears local session', () async {
    final store = MemorySessionCookieStore();
    final api = HttpRadarApi(baseUrl: baseUrl, session: store);
    final user = await api.login('lan', 'secret');
    expect(user.username, 'lan');
    expect(await store.read(), 'abc123');
    // Password only in login request body, never in Cookie/storage.
    expect(await store.read(), isNot(contains('secret')));
    final state = await api.patchState(1, starred: true);
    expect(state.starred, isTrue);
    expect(seenCookies.last, 'radar_session=abc123');
    await api.logout();
    expect(await store.read(), isNull);
  });

  test('Server does not send Cookie => no fake session created', () async {
    loginSetsCookie = false;
    addTearDown(() => loginSetsCookie = true);
    final api = HttpRadarApi(baseUrl: baseUrl, session: MemorySessionCookieStore());
    await api.login('lan', 'secret');
    expect(await store.read(), isNull);
  });

  test('Switching sites (different port) does not carry old session: Cookie stored per site', () async {
    final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    other.listen(serve);
    addTearDown(() => other.close(force: true));

    final store = MemorySessionCookieStore();
    final api = HttpRadarApi(baseUrl: baseUrl, session: store);
    await api.login('lan', 'secret');

    final storeB = MemorySessionCookieStore();
    final apiB = HttpRadarApi(baseUrl: 'http://127.0.0.1:${other.port}', session: storeB);
    await expectLater(apiB.patchState(1, starred: true), throwsA(isA<ApiFailure>()));
    // Last request is B site: no Cookie, server returns 401.
    expect(seenCookies.last, isNull);
  });

  test('302 not auto-followed: returns 3xx as-is, avoids parsing login page HTML as JSON', () async {
    redirectBootstrap = true;
    addTearDown(() => redirectBootstrap = false);
    final api = HttpRadarApi(baseUrl: baseUrl, session: MemorySessionCookieStore());
    await expectLater(
      api.bootstrap(),
      throwsA(isA<ApiFailure>().having((error) => error.status, 'status', 302)),
    );
    // Did not follow to /api/items: request log only has /api/site/bootstrap.
    expect(seenPaths.where((path) => path.contains('/api/items')), isEmpty);
  });
}