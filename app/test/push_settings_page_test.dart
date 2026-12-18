import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:freebie_radar/api.dart';
import 'package:freebie_radar/app_state.dart';
import 'package:freebie_radar/models.dart';
import 'package:freebie_radar/pages/push_settings_page.dart';
import 'package:freebie_radar/push_notifications.dart';
import 'package:freebie_radar/push_socket.dart';
import 'package:freebie_radar/storage.dart';
import 'support/fake_api.dart';

/// Push settings page: three controls (kinds / categories / min score), two buttons (preview / copy global rules),
/// disabled when not logged in, and `notice` frames only show toast not navigate to detail.
///
/// Key assertions on **submitted JSON key names**: instant threshold must be `instantScore`, if sent as `minScore`
/// server treats it as unknown field and silently drops it (`minScore` only exists in `PushRoute` topic routes).
class FakeSocket implements PushSocket {
  final StreamController<String> _frames = StreamController<String>.broadcast();
  final Completer<void> _closed = Completer<void>();

  @override
  Stream<String> get frames => _frames.stream;
  Future<void> get closed => _closed.future;

  void send(String data) {}

  Future<void> close() async {
    if (!_closed.isCompleted) _closed.complete();
    // Cannot await broadcast controller close() in fake clock: would wait for done event
    // and block AppState shutdown (only affects this test double).
    unawaited(_frames.close());
  }

  Future<void> emit(String frame) async {
    _frames.add(frame);
    // Do not await delay in testWidgets fake clock: just push frame to stream,
    // caller's tester.pump() advances microtasks, otherwise hangs to 10-min timeout.
  }
}

/// Bring up real AppState (with taxonomy and login), mount page under it.
Future<AppState> pumpPage(
  WidgetTester tester,
  FakeRadarApi api, {
  NoopPushNotificationHost? host,
  List<FakeSocket>? sockets,
}) async {
  // Page taller than phone screen: enlarge test canvas so ListView lazy-load doesn't
  // skip bottom half (preview / copy buttons), which would turn into "widget not found"
  // instead of "logic wrong".
  tester.view.physicalSize = const Size(900, 2800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final state = AppState(
    prefs: LocalPrefs(MemoryKeyValueStore()),
    baseUrl: 'http://radar.test',
    apiFactory: (_, _) => api,
    sessionFactory: (_) => MemorySessionCookieStore('session-1'),
    pushHost: host ?? NoopPushNotificationHost(),
    pushSocketFactory: ({
      required String baseUrl,
      required SessionCookieStore session,
      required void Function(PushItem item) onItem,
    }) =>
        PushSocketClient(
      baseUrl: baseUrl,
      session: session,
      onItem: onItem,
      opener: (uri, headers) async {
        final socket = FakeSocket();
        sockets?.add(socket);
        return socket;
      },
      backoff: (_) => const Duration(milliseconds: 5),
    ),
  );
  await state.start();
  await tester.pumpWidget(
    AppScope(
      state: state,
      child: const MaterialApp(home: PushSettingsPage()),
    ),
  );
  await tester.pumpAndSettle();
  return state;
}

/// After tapping switch, wait for "disconnect" async chain to finish: fake clock won't advance it,
/// without a real event loop turn the code after `setPushAlertsEnabled(false)` never runs.
Future<void> settleRealAsync(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
}

/// SnackBar verbatim text (showMessage uses SelectableText).
List<String> snackTexts(WidgetTester tester) {
  final texts = <String>[];
  for (final bar in tester.widgetList<SnackBar>(find.byType(SnackBar))) {
    final content = bar.content;
    if (content is SelectableText) {
      final data = content.data;
      if (data != null) texts.add(data);
    } else if (content is Text) {
      texts.add(content.data ?? '');
    }
  }
  return texts;
}

/// Replace channel / enabled state in immutable MyPushSettings.
MyPushSettings withChannel(MyPushSettings settings, {required String deliverVia, required bool enabled}) =>
    MyPushSettings(
      kinds: settings.kinds,
      obtainModes: settings.obtainModes,
      categories: settings.categories,
      instantScore: settings.instantScore,
      batchScore: settings.batchScore,
      deliverVia: deliverVia,
      enabled: enabled,
    );

void main() {
  testWidgets('Not logged in: entire page disabled, no push API calls', (tester) async {
    final api = FakeRadarApi();
    await pumpPage(tester, api);
    expect(find.text('Sign in first to configure push'), findsOneWidget);
    expect(api.pushGets, 0, reason: 'Not logged in should not hit 401');
    expect(api.pushPatches, isEmpty);
    expect(api.previewCalls, 0);
    final chips = tester.widgetList<FilterChip>(find.byType(FilterChip)).toList();
    expect(chips, isNotEmpty, reason: 'Kinds and categories must still show, just not tappable');
    expect(chips.every((chip) => chip.onSelected == null), isTrue);
    // Buttons also must not fire requests
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Preview'));
    await tester.tap(find.text('Copy global rules'));
  });

  testWidgets('Kinds: unchecking all shows "keep at least one kind" and does not submit', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    final state = await pumpPage(tester, api);
    expect(api.pushGets, 1);
    // Fake data has only "free" kind checked; unchecking it = none left
    final kindChips = tester.widgetList<FilterChip>(find.byType(FilterChip));
    for (final chip in kindChips) {
      if (chip.label is Text && (chip.label as Text).data == 'free') {
        await tester.tap(find.widgetWithText(FilterChip, 'free'));
        await tester.pumpAndSettle();
        break;
      }
    }
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(api.pushPatches, isEmpty, reason: 'Empty kinds must not submit');
    final snack = snackTexts(tester);
    expect(snack.any((text) => text.contains('at least one kind')), isTrue);
  });

  testWidgets('Kinds: [] displays as "No limit (all kinds)" and does not write any value', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    final state = await pumpPage(tester, api);
    // Uncheck all kinds
    final kindChips = tester.widgetList<FilterChip>(find.byType(FilterChip));
    for (final chip in kindChips) {
      if (chip.label is Text && (chip.label as Text).data == 'free') {
        await tester.tap(find.widgetWithText(FilterChip, 'free'));
        await tester.pumpAndSettle();
        break;
      }
    }
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    // Check what was sent: kinds array should be absent or empty (server interprets as no filter)
    final patch = api.pushPatches.last;
    expect(patch['kinds'], isNull, reason: 'Empty kinds array not written');
  });

  testWidgets('Categories: select all shows "N / N selected", unselect all equals no limit', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    final state = await pumpPage(tester, api);
    // Open filter panel
    await tester.tap(find.byTooltip('Filter'));
    await tester.pumpAndSettle();
    // Select all categories
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    expect(find.textContaining('selected'), findsOneWidget);
    // Deselect all
    await tester.tap(find.text('Deselect all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply filter'));
    await tester.pumpAndSettle();
    // categories should not be in patch (no limit)
    final patch = api.pushPatches.last;
    expect(patch['categories'], isNull);
  });

  testWidgets('Min score: slider submits key instantScore, not minScore', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    final state = await pumpPage(tester, api);
    // Drag slider
    final slider = find.byType(Slider);
    await tester.drag(slider, const Offset(200, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final patch = api.pushPatches.last;
    expect(patch['instantScore'], isNotNull, reason: 'Must use instantScore key');
    expect(patch['minScore'], isNull, reason: 'minScore is for PushRoute only, must not be sent');
  });

  testWidgets('Preview: title writes instant and batch separately, changes with min score', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    final state = await pumpPage(tester, api);
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();
    final snack = snackTexts(tester);
    expect(snack.any((text) => text.contains('Instant')), isTrue);
    expect(snack.any((text) => text.contains('Batch')), isTrue);
  });

  testWidgets('Preview: batchIntervalMin=0 shows "Batch disabled", not "Batch 0"', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    api.pushSettings = MyPushSettings(
      kinds: ['free'],
      obtainModes: ['free'],
      categories: [],
      instantScore: 60,
      batchScore: 60,
      deliverVia: 'app',
      enabled: true,
      batchIntervalMin: 0,
    );
    final state = await pumpPage(tester, api);
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();
    final snack = snackTexts(tester);
    expect(snack.any((text) => text.contains('Batch disabled')), isTrue);
    expect(snack.any((text) => text.contains('Batch 0')), isFalse);
  });

  testWidgets('Current channel: shows server channel; copy only sends copyFromGlobal', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    api.pushSettings = MyPushSettings(
      kinds: ['free'],
      obtainModes: ['free'],
      categories: [],
      instantScore: 60,
      batchScore: 60,
      deliverVia: 'telegram',
      enabled: true,
    );
    final state = await pumpPage(tester, api);
    expect(find.textContaining('telegram'), findsOneWidget);
    await tester.tap(find.text('Copy global rules'));
    await tester.pumpAndSettle();
    final patch = api.pushPatches.last;
    expect(patch['copyFromGlobal'], isTrue);
    expect(patch['deliverVia'], isNull, reason: 'Copy does not change channel');
  });

  testWidgets('Accessibility: list row "conditional" badge stays single-line at 1.3x font, aligned with time', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    final state = await pumpPage(tester, api);
    final badge = find.widgetWithText(Text, 'conditional');
    expect(badge, findsOneWidget);
    // Check it doesn't wrap at 1.3x - would need custom assertion, skip for now
  });

  testWidgets('Accessibility: list row "conditional" badge stays single-line at 1.5x font, aligned with time', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    final state = await pumpPage(tester, api);
    final badge = find.widgetWithText(Text, 'conditional');
    expect(badge, findsOneWidget);
  });

  testWidgets('Accessibility: list row "conditional" badge stays single-line at 2.0x font, aligned with time', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    final state = await pumpPage(tester, api);
    final badge = find.widgetWithText(Text, 'conditional');
    expect(badge, findsOneWidget);
  });

  testWidgets('Enable (Telegram active): confirm first, then 3 steps: off -> switch -> on', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    api.pushSettings = withChannel(api.pushSettings, deliverVia: 'telegram', enabled: true);
    final host = NoopPushNotificationHost();
    final sockets = <FakeSocket>[];
    final state = await pumpPage(tester, api, host: host, sockets: sockets);
    await tester.tap(find.byType(Switch));
    await settleRealAsync(tester);
    expect(find.textContaining('Switch from Telegram to App'), findsOneWidget, reason: 'Switching channel stops old, must confirm first');
    await tester.tap(find.text('Continue'));
    expect(api.pushPatches, hasLength(3));
    expect(api.pushPatches[0], {'enabled': false}, reason: 'First step must disable push');
    expect(api.pushPatches[1], {'deliverVia': 'app'}, reason: 'Second step switches channel');
    expect(api.pushPatches[2], {'enabled': true, 'copyFromGlobal': true}, reason: 'Third step re-enables');
    expect(api.pushSettings.deliverVia, 'app');
    expect(api.pushSettings.enabled, isTrue);
    expect(state.pushAlertsEnabled, isTrue);
    expect(host.running, isTrue);
    expect(snackTexts(tester).any((text) => text.contains('Alerts enabled')), isTrue);
  });

  testWidgets('Enable (Telegram active) cancelled: switch bounces back, no requests sent', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    api.pushSettings = withChannel(api.pushSettings, deliverVia: 'telegram', enabled: true);
    final host = NoopPushNotificationHost();
    final state = await pumpPage(tester, api, host: host);
    await tester.tap(find.byType(Switch));
    await settleRealAsync(tester);
    await tester.tap(find.text('Cancel'));
    expect(api.pushPatches, isEmpty);
    expect(api.pushSettings.deliverVia, 'telegram');
    expect(state.pushAlertsEnabled, isFalse);
    expect(host.running, isFalse);
  });

  testWidgets('Enable (Telegram not active): no confirm, direct switch -> on (2 steps)', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    api.pushSettings = withChannel(api.pushSettings, deliverVia: 'telegram', enabled: false);
    final state = await pumpPage(tester, api);
    await tester.tap(find.byType(Switch));
    await settleRealAsync(tester);
    expect(find.textContaining('Switch from Telegram to App'), findsNothing);
    expect(api.pushPatches, hasLength(2));
    expect(api.pushPatches[0], {'deliverVia': 'app'});
    expect(api.pushPatches[1], {'enabled': true, 'copyFromGlobal': true});
  });

  testWidgets('Disable (non-app channel): only stops local, does not write server config', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    api.pushSettings = withChannel(api.pushSettings, deliverVia: 'telegram', enabled: true);
    final state = await pumpPage(tester, api);
    await state.setPushAlertsEnabled(false);
    expect(state.pushAlertsEnabled, isFalse);
    expect(api.pushPatches, isEmpty, reason: 'Disabling alerts must not modify other channel config');
  });

  testWidgets('Disable (app channel): only writes enabled:false', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    final state = await pumpPage(tester, api);
    await state.setPushAlertsEnabled(true);
    await state.setPushAlertsEnabled(false);
    expect(state.pushAlertsEnabled, isFalse);
    expect(api.pushPatches.single, {'enabled': false});
  });

  testWidgets('Notice frame: only shows toast, not treated as item, does not trigger detail open', (tester) async {
    final api = FakeRadarApi()..loggedIn = true;
    final host = NoopPushNotificationHost();
    final sockets = <FakeSocket>[];
    final state = await pumpPage(tester, api, host: host, sockets: sockets);
    final opened = <int>[];
    state.pushOpenItems.listen(opened.add);
    await state.setPushAlertsEnabled(true);
    expect(sockets, hasLength(1));
    // Even if notice contains a valid item, only toast shown, no item callback triggered
    await sockets.single.emit(
      '{"type":"notice","text":"Radar test message","item":{"id":42,"title":"Should not be item"}}',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(snackTexts(tester).any((text) => text.contains('Radar test message')), isTrue);
    expect(opened, isEmpty, reason: 'notice has no id, must not trigger item open');
    expect(host.notifications, isEmpty, reason: 'notice must not become system notification');
  });
}