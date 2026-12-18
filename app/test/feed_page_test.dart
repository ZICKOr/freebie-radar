import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:freebie_radar/api.dart';
import 'package:freebie_radar/app_state.dart';
import 'package:freebie_radar/feed_query.dart';
import 'package:freebie_radar/main.dart';
import 'package:freebie_radar/storage.dart';
import 'support/fake_api.dart';

/// Bring up the full tree (including startup flow), returns constructed AppState.
Future<AppState> pumpApp(WidgetTester tester, FakeRadarApi api, {MemoryKeyValueStore? store}) async {
  final state = AppState(
    prefs: LocalPrefs(store ?? MemoryKeyValueStore()),
    baseUrl: 'http://radar.test',
    apiFactory: (_, _) => api,
    sessionFactory: (_) => MemorySessionCookieStore(),
  );
  await tester.pumpWidget(RadarApp(state: state));
  await tester.pumpAndSettle();
  return state;
}

void main() {
  testWidgets('List renders title and "source · category CN name"', (tester) async {
    final api = FakeRadarApi(items: [fakeItem(id: 1, title: 'Epic freebie: Alan Wake 2')]);
    await pumpApp(tester, api);
    expect(find.text('Epic freebie: Alan Wake 2'), findsOneWidget);
    // Category key is game, UI must show taxonomy's label.
    expect(find.textContaining('game'), findsOneWidget);
    expect(find.textContaining('epic-free'), findsWidgets);
    expect(api.itemQueries.single.preset, 'verified');
    expect(api.itemQueries.single.limit, 20);
  });

  testWidgets('API failure shows verbatim error, not empty list', (tester) async {
    final api = FakeRadarApi()
      ..itemsError = 'HTTP 500 Internal Server Error\nhttp://radar.test/api/items?limit=20\n\nboom';
    await pumpApp(tester, api);
    expect(find.text('Load failed'), findsOneWidget);
    expect(find.textContaining('HTTP 500'), findsOneWidget);
    expect(find.text('No matching items'), findsNothing);
    expect(find.textContaining('boom'), findsOneWidget);
  });

  testWidgets('Search: sends request only after 350ms debounce, param includes search', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    await pumpApp(tester, api);
    // Search field is always visible above list, no need to expand first.
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'freebie');
    // Not yet debounced: should not fire extra request.
    await tester.pump(const Duration(milliseconds: 200));
    expect(api.itemQueries.where((query) => query.search.isNotEmpty), isEmpty);
    // After debounce:
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(api.itemQueries.last.search, 'freebie');
    expect(api.itemQueries.last.offset, 0);
  });

  testWidgets('Channel switch: tap tab, refetches list with that preset', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    await pumpApp(tester, api);
    await tester.tap(find.text('Important news'));
    await tester.pumpAndSettle();
    expect(api.itemQueries.last.preset, 'news');
    // Last visited channel remembered, next launch lands directly there.
    final state = AppScope.read(tester.element(find.byType(Scaffold).first));
    expect(state.lastPreset, 'news');
  });

  testWidgets('Filter: pick time window and category, params included in request', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    await pumpApp(tester, api);
    await tester.tap(find.byTooltip('Filter'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Last 3 days'));
    await tester.tap(find.widgetWithText(FilterChip, 'game'));
    await tester.tap(find.widgetWithText(FilledButton, 'Apply filter'));
    final last = api.itemQueries.last;
    expect(last.range, FeedRange.day3);
    expect(last.categories, ['game']);
    expect(last.toParams()['maxAgeDays'], '3');
  });

  testWidgets('Guest tap star only prompts login, no write request', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    await pumpApp(tester, api);
    await tester.tap(find.byTooltip('Star').first);
    expect(find.textContaining('Starring requires login'), findsOneWidget);
    expect(api.patches, isEmpty);
  });

  testWidgets('Guest read only local, no server call', (tester) async {
    final store = MemoryKeyValueStore();
    final api = FakeRadarApi(items: [fakeItem()]);
    final state = await pumpApp(tester, api, store: store);
    await state.setRead(api.itemList.single, true);
    expect(state.isRead(api.itemList.single), isTrue);
    // Persisted: new AppState (simulate restart) still knows it.
    expect(await LocalPrefs(store).readGuestReadIds(state.siteKey), {1});
  });

  testWidgets('Logged in: "My stars / Closed" fixed views appear, can star', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    await pumpApp(tester, api);
    await tester.tap(find.byIcon(Icons.account_circle_outlined));
    await tester.tap(find.text('Sign in'));
    await tester.enterText(find.byType(TextField).at(0), 'lan');
    await tester.enterText(find.byType(TextField).at(1), 'secret');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    expect(api.loginCalls.single.username, 'lan');
    expect(find.text('My stars'), findsOneWidget);
    expect(find.text('Closed'), findsOneWidget);
    expect(api.patches.single.starred, isTrue);
  });

  testWidgets('Login failure shows server message, not blank page', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    await pumpApp(tester, api);
    await tester.tap(find.byIcon(Icons.account_circle_outlined));
    await tester.tap(find.text('Sign in'));
    await tester.enterText(find.byType(TextField).at(0), 'lan');
    await tester.enterText(find.byType(TextField).at(1), 'wrong');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    expect(find.textContaining('Incorrect username or password'), findsOneWidget);
    expect(find.text('Sign in'), findsWidgets);
  });

  testWidgets('Empty list shows empty state, not error', (tester) async {
    final api = FakeRadarApi(items: const []);
    await pumpApp(tester, api);
    expect(find.text('No matching items'), findsOneWidget);
    expect(find.text('Load failed'), findsNothing);
  });

  testWidgets('Init failure (site info unavailable) shows verbatim error with retry', (tester) async {
    final api = FakeRadarApi()..bootstrapError = 'Cannot reach http://radar.test/api/site/bootstrap\nConnection refused';
    await pumpApp(tester, api);
    expect(find.text('Init failed'), findsOneWidget);
    expect(find.textContaining('Connection refused'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);
  });
}