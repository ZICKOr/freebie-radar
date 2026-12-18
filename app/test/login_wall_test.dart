import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:freebie_radar/api.dart';
import 'package:freebie_radar/app_state.dart';
import 'package:freebie_radar/auth_links.dart';
import 'package:freebie_radar/main.dart';
import 'package:freebie_radar/storage.dart';

import 'support/fake_api.dart';
import 'support/fake_links.dart';

/// Login wall (LOGIN_REQUIRED=1) first-screen sequencing:
/// Anonymous `/api/taxonomy` returns 401; if taxonomy loads in parallel first,
/// the first screen lands on "Initialization failed" and user never sees sign-in.
/// Here we pin the sequence.

void main() {
  Future<AppState> pump(
    WidgetTester tester,
    FakeRadarApi api, {
    AuthLinkSource? links,
  }) async {
    final state = AppState(
      prefs: LocalPrefs(MemoryKeyValueStore()),
      baseUrl: 'http://radar.test',
      apiFactory: (_, _) => api,
      sessionFactory: (_) => MemorySessionCookieStore(),
      verifierFactory: (_) => MemoryPkceVerifierStore(),
    );
    await tester.pumpWidget(RadarApp(state: state, links: links));
    await tester.pumpAndSettle();
    return state;
  }

  testWidgets('Login wall + not signed in: shows sign-in page not "Initialization failed", no taxonomy call', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()])..loginWall = true;
    final state = await pump(tester, api);

    expect(find.text('This site requires login'), findsOneWidget);
    expect(find.text('Initialization failed'), findsNothing);
    expect(find.textContaining('HTTP 401'), findsNothing);
    expect(state.loginRequired, isTrue);
    expect(api.taxonomyCalls, 0, reason: 'Guest cannot get taxonomy, should not hit 401 first');
  });

  testWidgets('Login wall + sign-in succeeds: fetches taxonomy then shows list', (tester) async {
    final api = FakeRadarApi(items: [fakeItem(id: 1, title: 'Epic freebie: Alan Wake 2')])..loginWall = true;
    final state = await pump(tester, api);

    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'lan');
    await tester.enterText(find.byType(TextField).at(1), 'secret');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    expect(state.isLoggedIn, isTrue);
    expect(api.taxonomyCalls, 1, reason: 'After login must fetch taxonomy with session');
    expect(find.text('Epic freebie: Alan Wake 2'), findsOneWidget);
    expect(find.text('This site requires login'), findsNothing);
  });

  testWidgets('Login wall + cold-start exchange succeeds: deep link exchange then list', (tester) async {
    final api = FakeRadarApi(items: [fakeItem(id: 2, title: 'Google Play freebie')])..loginWall = true;
    // Simulate "OS killed app, browser callback relaunches": launch with pending callback
    final links = FakeAuthLinkSource([Uri.parse('radar://auth/callback?code=cold-start&provider=linuxdo')]);
    final prefs = LocalPrefs(MemoryKeyValueStore());
    final state = AppState(
      prefs: prefs,
      baseUrl: 'http://radar.test',
      apiFactory: (_, _) => api,
      sessionFactory: (_) => MemorySessionCookieStore(),
      verifierFactory: (_) => MemoryPkceVerifierStore()..write('verifier-of-cold-start'),
    );
    await tester.pumpWidget(RadarApp(state: state, links: links));
    await tester.pumpAndSettle();

    expect(api.exchangedCodes, ['cold-start']);
    expect(api.exchangedVerifiers, ['verifier-of-cold-start']);
    expect(state.isLoggedIn, isTrue);
    expect(api.taxonomyCalls, 1);
    expect(find.text('Google Play freebie'), findsOneWidget);
    expect(find.text('This site requires login'), findsNothing);
  });

  testWidgets('No login wall: taxonomy fetched once', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    final state = await pump(tester, api);

    expect(state.loginRequired, isFalse);
    expect(api.taxonomyCalls, 1);
    expect(find.text('This site requires login'), findsNothing);
  });
}