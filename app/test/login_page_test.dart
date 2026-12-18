import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:freebie_radar/api.dart';
import 'package:freebie_radar/app_state.dart';
import 'package:freebie_radar/auth_links.dart';
import 'package:freebie_radar/pages/login_page.dart';
import 'package:freebie_radar/storage.dart';

import 'support/fake_api.dart';
import 'support/fake_links.dart';

/// Host page: login page is pushed (2nd route), pops back on success.
class _Host extends StatelessWidget {
  const _Host({this.links, this.openUrl});

  final AuthLinkSource? links;
  final Future<bool> Function(Uri uri)? openUrl;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Builder(
          builder: (inner) => TextButton(
            onPressed: () => Navigator.of(inner).push<bool>(
              MaterialPageRoute(builder: (_) => LoginPage(links: links, openUrl: openUrl)),
            ),
            child: const Text('Open login page'),
          ),
        ),
      ),
    );
  }
}

/// Open login page, returns AppState and list of opened browser URLs.
Future<(AppState, List<Uri>)> pumpLogin(
  WidgetTester tester,
  FakeRadarApi api, {
  AuthLinkSource? links,
  bool browserOpens = true,
  PkceVerifierStore Function(String siteKey)? verifierFactory,
}) async {
  final opened = <Uri>[];
  final state = AppState(
    prefs: LocalPrefs(MemoryKeyValueStore()),
    baseUrl: 'http://radar.test',
    apiFactory: (_, _) => api,
    sessionFactory: (_) => MemorySessionCookieStore(),
    // PKCE verifier kept in memory for tests, avoids flutter_secure_storage platform channel
    verifierFactory: verifierFactory ?? (_) => MemoryPkceVerifierStore(),
  );
  await state.start();
  await tester.pumpWidget(
    AppScope(
      state: state,
      child: MaterialApp(
        home: _Host(
          links: links,
          openUrl: (uri) async {
            opened.add(uri);
            return browserOpens;
          },
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open login page'));
  await tester.pumpAndSettle();
  return (state, opened);
}

void main() {
  testWidgets('Login page: third-party entries only when configured, username/password always shown', (tester) async {
    final api = FakeRadarApi()..oauthConfigured = true..githubConfigured = true;
    await pumpLogin(tester, api);

    expect(find.text('Continue with LINUX DO'), findsOneWidget);
    expect(find.text('Continue with GitHub'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
  });

  testWidgets('No third-party configured: hides broken entries, shows hint to use username/password', (tester) async {
    final api = FakeRadarApi(); // neither enabled by default
    await pumpLogin(tester, api);

    expect(find.text('Continue with LINUX DO'), findsNothing);
    expect(find.text('Continue with GitHub'), findsNothing);
    expect(find.textContaining('This site has not enabled third-party sign-in'), findsOneWidget);
  });

  testWidgets('Tap LINUX DO: browser opens app=1 entry, callback exchanges session and returns', (tester) async {
    final api = FakeRadarApi()..oauthConfigured = true;
    final links = FakeAuthLinkSource([
      Uri.parse('radar://auth/callback?code=one-time-code&provider=linuxdo'),
    ]);
    final (state, opened) = await pumpLogin(tester, api, links: links);

    await tester.tap(find.text('Continue with LINUX DO'));
    await tester.pump();
    final openedUrl = opened.single;
    expect(openedUrl.path, '/api/auth/linuxdo/login');
    expect(openedUrl.queryParameters['app'], '1');
    // PKCE: challenge must be 43-char base64url for server to accept
    final challenge = openedUrl.queryParameters['challenge'] ?? '';
    expect(challenge, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
    // authorization in your browser: page shows explicit state, not silent
    expect(find.textContaining('authorization in your browser'), findsOneWidget);

    // Browser returns deep link: login page picks it up, exchanges session, pops back
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(api.exchangedCodes, ['one-time-code']);
    // Verifier returned during exchange must match the challenge from browser launch
    final sentChallenge = base64Url
        .encode(sha256.convert(utf8.encode(api.exchangedVerifiers.single)).bytes)
        .replaceAll('=', '');
    expect(sentChallenge, challenge);
    expect(state.isLoggedIn, isTrue);
    expect(find.text('Continue with LINUX DO'), findsNothing, reason: 'Login page should close after success');
  });

  testWidgets('Callback with error: translates server rejection to specific reason', (tester) async {
    final api = FakeRadarApi()
      ..oauthConfigured = true
      ..minTrustLevel = 2;
    final links = FakeAuthLinkSource([Uri.parse('radar://auth/callback?error=login-trust')]);
    final (_, _) = await pumpLogin(tester, api, links: links);

    await tester.tap(find.text('Continue with LINUX DO'));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(api.exchangedCodes, isEmpty, reason: 'No code => should not attempt exchange');
    expect(find.textContaining('trust level too low'), findsOneWidget);
    expect(find.textContaining('level 2'), findsOneWidget);
    expect(find.textContaining('authorization in your browser'), findsNothing, reason: 'Should not keep spinning');
  });

  testWidgets('Back to app but no callback: shows cancelled and allows retry', (tester) async {
    final api = FakeRadarApi()..oauthConfigured = true;
    final links = FakeAuthLinkSource(); // never returns a link
    await pumpLogin(tester, api, links: links);

    await tester.tap(find.text('Continue with LINUX DO'));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    // Poll 5 times x 200ms, advance time
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    expect(find.textContaining('Third-party sign-in cancelled'), findsOneWidget);
    expect(find.text('Continue with LINUX DO'), findsOneWidget, reason: 'Entry should be tappable again');
  });

  testWidgets('Session exchange fails: shows server message, does not stay in waiting state', (tester) async {
    final api = FakeRadarApi()..oauthConfigured = true;
    final links = FakeAuthLinkSource([Uri.parse('radar://auth/callback?code=expired&provider=linuxdo')]);
    final (state, _) = await pumpLogin(tester, api, links: links);

    await tester.tap(find.text('Continue with LINUX DO'));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(api.exchangedCodes, ['expired']);
    expect(state.isLoggedIn, isFalse);
    expect(find.textContaining('Login credentials expired'), findsOneWidget);
    expect(find.textContaining('authorization in your browser'), findsNothing);
  });

  testWidgets('Browser cannot open: tells user clearly, does not leave them waiting', (tester) async {
    final api = FakeRadarApi()..oauthConfigured = true;
    await pumpLogin(tester, api, browserOpens: false, links: FakeAuthLinkSource());

    await tester.tap(find.text('Continue with LINUX DO'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not open a browser'), findsOneWidget);
    expect(find.textContaining('authorization in your browser'), findsNothing);
  });

  testWidgets('Rapid taps on two entries: only one auth started (one write, one browser)', (tester) async {
    final api = FakeRadarApi()
      ..oauthConfigured = true
      ..githubConfigured = true;
    // Gate verifier write to simulate "first click still writing, user taps second entry"
    final store = GatedVerifierStore();
    final (_, opened) = await pumpLogin(tester, api, verifierFactory: (_) => store, links: FakeAuthLinkSource());

    await tester.tap(find.text('Continue with LINUX DO'));
    await tester.pump();
    expect(store.writes, 1, reason: 'First click already started writing verifier');

    // Second tap while write in flight: must be blocked, no second verifier
    await tester.tap(find.text('Continue with GitHub'));
    await tester.pump();
    expect(store.writes, 1, reason: 'Second click must not write another verifier');

    store.release();
    await tester.pumpAndSettle();

    expect(store.writes, 1, reason: 'One auth = one verifier');
    expect(opened.length, 1, reason: 'One auth = one browser launch');
    expect(opened.single.path, '/api/auth/linuxdo/login', reason: 'Launches the first-clicked provider');
    expect(opened.single.queryParameters['challenge'], hasLength(43));

    // Cleanup: let 3-min auth timeout fire naturally
    await tester.pump(const Duration(minutes: 3, seconds: 1));
    await tester.pumpAndSettle();
    expect(find.textContaining('Authorization timed out'), findsOneWidget);
  });

  testWidgets('Auth start fails: releases state, shows reason, retry works', (tester) async {
    final api = FakeRadarApi()..oauthConfigured = true;
    final store = FlakyVerifierStore();
    final (_, opened) = await pumpLogin(tester, api, verifierFactory: (_) => store, links: FakeAuthLinkSource());

    await tester.tap(find.text('Continue with LINUX DO'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not save login credentials'), findsOneWidget);
    expect(find.textContaining('authorization in your browser'), findsNothing, reason: 'Failure must not leave waiting state');
    expect(opened, isEmpty, reason: 'No verifier saved => no browser launch');

    // State released: same entry can be tapped again and actually starts auth
    await tester.tap(find.text('Continue with LINUX DO'));
    await tester.pumpAndSettle();

    expect(store.writes, 2);
    expect(opened.length, 1, reason: 'Retry launches browser');
    expect(find.textContaining('Could not save login credentials'), findsNothing, reason: 'Old error cleared on retry');

    // Same cleanup: let timeout fire
    await tester.pump(const Duration(minutes: 3, seconds: 1));
    await tester.pumpAndSettle();
  });
}

/// Write gates until release() — simulates "first click still writing to storage".
class GatedVerifierStore implements PkceVerifierStore {
  final _gate = Completer<void>();
  int writes = 0;
  String? _value;

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Future<void> write(String verifier) async {
    writes += 1;
    await _gate.future;
    _value = verifier;
  }

  @override
  Future<String?> take() async {
    final value = _value;
    _value = null;
    return value;
  }
}

/// First write fails, then succeeds — verifies "failure releases state, retry works".
class FlakyVerifierStore implements PkceVerifierStore {
  int writes = 0;
  String? _value;

  @override
  Future<void> write(String verifier) async {
    writes += 1;
    if (writes == 1) throw const ApiFailure('Could not save login credentials (test injection)');
    _value = verifier;
  }

  @override
  Future<String?> take() async {
    final value = _value;
    _value = null;
    return value;
  }
}