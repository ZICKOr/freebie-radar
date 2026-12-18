import 'package:flutter_test/flutter_test.dart';
import 'package:freebie_radar/api.dart';
import 'package:freebie_radar/app_state.dart';
import 'package:freebie_radar/storage.dart';
import 'package:freebie_radar/feed_query.dart';
import 'package:freebie_radar/models.dart';
import 'package:freebie_radar/auth_links.dart';
import 'support/fake_api.dart';

void main() {
  test('Switch base URL: swaps API and session, old site session/guest reads do not leak', () async {
    final store = MemoryKeyValueStore();
    final apis = <String, FakeRadarApi>{};
    final sessions = <String, MemorySessionCookieStore>{};
    final state = AppState(
      prefs: LocalPrefs(store),
      baseUrl: 'http://a.test',
      apiFactory: (baseUrl, _) => apis.putIfAbsent(baseUrl, FakeRadarApi.new),
      sessionFactory: (siteKey) => sessions.putIfAbsent(siteKey, MemorySessionCookieStore.new),
    );
    await state.start();
    // Site A: session and one local read exist.
    await sessions['http://a.test']!.write('session-of-a');
    await state.setRead(fakeItem(id: 7), true);
    expect(state.guestReadIds, {7});
    await state.changeBaseUrl('http://b.test/'); // trailing slash normalized
    expect(state.baseUrl, 'http://b.test');
    expect(state.api, same(apis['http://b.test']));
    expect(await sessions['http://b.test']!.read(), isNull);
    expect(state.guestReadIds, isEmpty);
    // Site A records still there, switching back reads them.
    expect(await LocalPrefs(store).readGuestReadIds('http://a.test'), {7});
  });

  test('Login/logout switches identity; login failure does not change logged-in state', () async {
    final api = FakeRadarApi();
    final state = AppState(
      prefs: LocalPrefs(MemoryKeyValueStore()),
      baseUrl: 'http://radar.test',
      apiFactory: (_, _) => api,
      sessionFactory: (_) => MemorySessionCookieStore(),
    );
    await state.start();
    expect(state.isLoggedIn, isFalse);
    expect(state.isRead(fakeItem(read: true)), isFalse, reason: 'Guest ignores server starred/read');
    await expectLater(
      state.login('lan', 'wrong'),
      throwsA(isA<ApiFailure>().having((error) => error.message, 'message', contains('Incorrect username or password'))),
    );
    await state.login('lan', 'secret');
    expect(state.isLoggedIn, isTrue);
    expect(state.user?.username, 'lan');
    expect(state.isRead(fakeItem(read: true)), isTrue, reason: 'After login uses server state');
    await state.logout();
    expect(api.loggedOutCalls, ['logout']);
  });

  test('Login wall: only blocks when bootstrap says login required and no identity', () async {
    final api = FakeRadarApi(siteMode: 'public');
    // FakeRadarApi loginRequired is false, use wrapper that forces it.
    final state = AppState(
      apiFactory: (_, _) => _LoginRequiredApi(api),
    );
    await state.start();
    expect(state.loginRequired, isTrue);
    await state.login('lan', 'secret');
    expect(state.loginRequired, isFalse);
  });

  test('Third-party login: verifier persisted and sent with exchange; used once then reports missing credential (PKCE replay protection)', () async {
    final verifiers = MemoryPkceVerifierStore();
    final state = AppState(
      prefs: LocalPrefs(MemoryKeyValueStore()),
      baseUrl: 'http://radar.test',
      apiFactory: (_, _) => FakeRadarApi(),
      sessionFactory: (_) => MemorySessionCookieStore(),
      verifierFactory: (_) => verifiers,
    );
    await state.start();
    final url = Uri.parse(await state.beginThirdPartyLogin('linuxdo'));
    expect(url.path, '/api/auth/linuxdo/login');
    expect(url.queryParameters['app'], '1');
    expect(url.queryParameters['challenge'], hasLength(43));
    final user = await state.completeThirdPartyLogin('one-time');
    expect(user.username, 'oauth-user');
    expect(api.exchangedCodes, ['one-time']);
    expect(api.exchangedVerifiers.single, hasLength(43));
    // Same deep link again: local verifier already consumed, exchange must not be sent.
    await expectLater(
      state.completeThirdPartyLogin('one-time'),
      throwsA(isA<ApiFailure>().having((error) => error.message, 'message', contains('PKCE'))),
    );
    expect(api.exchangedCodes, ['one-time'], reason: 'No verifier => exchange call must not fire');
  });
}

/// Wrapper that makes bootstrap report login required; other APIs delegate to FakeRadarApi.
class _LoginRequiredApi implements RadarApi {
  _LoginRequiredApi(this.inner);
  final FakeRadarApi inner;

  @override
  String get baseUrl => inner.baseUrl;

  @override
  Future<SiteBootstrap> bootstrap() async {
    final base = await inner.bootstrap();
    return SiteBootstrap(
      siteMode: base.siteMode,
      loginEnabled: base.loginEnabled,
      loginRequired: base.user == null,
      isAdmin: base.isAdmin,
      user: base.user,
      guestHiddenCategories: base.guestHiddenCategories,
    );
  }

  @override
  Future<Taxonomy> taxonomy() => inner.taxonomy();

  @override
  Future<ItemPage> items(FeedQuery query) => inner.items(query);

  @override
  Future<RadarItem> item(int id) => inner.item(id);

  @override
  Future<List<SourceOption>> sources() => inner.sources();

  @override
  Future<AppUser> login(String username, String password) => inner.login(username, password);

  @override
  Future<AppUser> completeThirdPartyLogin(String code, String verifier) =>
      inner.completeThirdPartyLogin(code, verifier);

  @override
  Future<void> logout() => inner.logout();

  @override
  Future<ItemState> patchState(int id, {bool? starred, bool? read, bool? hidden}) =>
      inner.patchState(id, starred: starred, read: read, hidden: hidden);

  @override
  Future<MyPushConfig> getMyPush() => inner.getMyPush();

  @override
  Future<MyPushConfig> patchMyPush(Map<String, dynamic> patch) => inner.patchMyPush(patch);

  @override
  Future<PushPreview> previewMyPush({int limit = 12}) => inner.previewMyPush(limit: limit);
}