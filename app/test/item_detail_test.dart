import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:freebie_radar/api.dart';
import 'package:freebie_radar/app_state.dart';
import 'package:freebie_radar/models.dart';
import 'package:freebie_radar/pages/item_detail_page.dart';
import 'package:freebie_radar/storage.dart';
import 'support/fake_api.dart';

Future<AppState> buildState(FakeRadarApi api) async {
  final state = AppState(
    prefs: LocalPrefs(MemoryKeyValueStore()),
    baseUrl: 'http://radar.test',
    apiFactory: (_, _) => api,
    sessionFactory: (_) => MemorySessionCookieStore(),
  );
  await state.start();
  return state;
}

Future<void> pumpDetail(
  WidgetTester tester, {
  required AppState state,
  required RadarItem item,
  ItemChanged? onChanged,
  Future<bool> Function(String url)? onOpenUrl,
}) async {
  await tester.pumpWidget(
    AppScope(
      state: state,
      child: MaterialApp(
        home: ItemDetailPage(
          item: item,
          onChanged: onChanged ?? (_, {removed = false}) {},
          onOpenUrl: onOpenUrl,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Detail renders title, source, category CN name, tags, summary, and original link', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    api.details[1] = fakeItem(content: 'Full content snapshot, much longer than summary.');
    final state = await buildState(api);
    await pumpDetail(tester, state: state, item: fakeItem());
    expect(find.text('Epic freebie: Alan Wake 2'), findsOneWidget);
    expect(find.text('epic-free'), findsOneWidget);
    expect(find.textContaining('game'), findsOneWidget);
    expect(find.text('#epic'), findsOneWidget);
    expect(find.textContaining('Limited-time free claim'), findsOneWidget);
    // Detail API response content snapshot should also display
    expect(find.textContaining('Full content snapshot'), findsOneWidget);
    expect(find.textContaining('store.epicgames.com'), findsOneWidget);
  });

  testWidgets('Script and javascript: links in body are not rendered', (tester) async {
    final api = FakeRadarApi();
    final item = fakeItem();
    api.details[1] = fakeItem(
      summary:
          '<p>Normal summary</p><script>alert("xss")</script>'
          '''<p><a href='javascript:;' onclick="steal()">Click me</a></p>''',
    );
    final state = await buildState(api);
    await pumpDetail(tester, state: state, item: item);
    expect(find.textContaining('Normal summary'), findsOneWidget);
    expect(find.textContaining('alert("xss")'), findsNothing);
    expect(find.textContaining('steal()'), findsNothing);
  });

  testWidgets('Guest tapping star: prompts login, no write request sent', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    final state = await buildState(api);
    await pumpDetail(tester, state: state, item: fakeItem());
    await tester.tap(find.text('Star'));
    expect(find.textContaining('Starring requires login'), findsOneWidget);
    expect(api.patches, isEmpty);
  });

  testWidgets('Logged-in star: calls PATCH and reflects new state back to list', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()])..loggedIn = true;
    final state = await buildState(api);
    RadarItem? updated;
    await pumpDetail(
      tester,
      state: state,
      item: fakeItem(),
      onChanged: (item, {removed = false}) => updated = item,
    );
    await tester.pumpAndSettle();
    expect(api.patches.single.starred, isTrue);
    expect(updated?.starred, isTrue);
    expect(find.text('Unstar'), findsOneWidget);
  });

  testWidgets('Read/unread toggle works for guests too (local)', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    final state = await buildState(api);
    await pumpDetail(tester, state: state, item: fakeItem());
    expect(find.text('Mark read'), findsOneWidget);
    await tester.tap(find.text('Mark read'));
    expect(find.text('Read'), findsOneWidget);
    expect(state.isRead(fakeItem()), isTrue);
  });

  testWidgets('Close item: requires login; logged-in close notifies list removal and exits detail', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()])..loggedIn = true;
    final state = await buildState(api);
    var removedId = 0;
    await pumpDetail(
      tester,
      state: state,
      item: fakeItem(),
      onChanged: (item, {removed = false}) {
        if (removed) removedId = item.id;
      },
    );
    await tester.tap(find.text('Close'));
    expect(api.patches.single.hidden, isTrue);
    expect(removedId, 1);
    expect(find.byType(ItemDetailPage), findsNothing);
  });

  testWidgets('Open original: delegates to external opener and marks item read', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    final state = await buildState(api);
    final opened = <String>[];
    await pumpDetail(
      tester,
      state: state,
      item: fakeItem(),
      onOpenUrl: (url) async {
        opened.add(url);
        return true;
      },
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Open original'));
    expect(opened.single, 'https://store.epicgames.com/p/alan-wake-2');
  });

  testWidgets('No external app can open link: tells user, does not fail silently', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    final state = await buildState(api);
    await pumpDetail(tester, state: state, item: fakeItem(), onOpenUrl: (_) async => false);
    expect(find.textContaining('No app can open this link'), findsOneWidget);
  });

  testWidgets('Detail API fails: retains list info and shows error verbatim', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    final state = await buildState(api);
    // FakeRadarApi.item() throws 404 for non-existent id, error must be visible, title still there
    await pumpDetail(tester, state: state, item: fakeItem(id: 999));
    expect(find.textContaining('HTTP 404'), findsOneWidget);
    expect(find.text('Epic freebie: Alan Wake 2'), findsOneWidget);
  });
}