import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:freebie_radar/api.dart';
import 'package:freebie_radar/app_state.dart';
import 'package:freebie_radar/design/tokens.dart';
import 'package:freebie_radar/format.dart';
import 'package:freebie_radar/main.dart';
import 'package:freebie_radar/models.dart';
import 'package:freebie_radar/pages/login_page.dart';
import 'package:freebie_radar/storage.dart';
import 'package:freebie_radar/theme.dart'
import 'package:freebie_radar/widgets/item_tile.dart';
import 'support/fake_api.dart';

/// The "unstarred" icon on the tile is the only action button in the list row,
/// must meet WCAG non-text control 3:1 minimum; badge must stay single-line at large fonts.
/// Both are caused by "hardcoded design dimensions", so we test against real rendered sizes
/// and real colors, not hardcoded expected values.

void main() {
  group('List row accessibility', () {
    for (final brightness in Brightness.values) {
      testWidgets('Unstarred icon vs row background contrast ≥ 3:1 (${brightness.name})', (tester) async {
        final colors = brightness == Brightness.dark ? AppColors.dark : AppColors.light;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(brightness),
            home: Scaffold(
              backgroundColor: colors.surface,
              body: ItemTile(
                item: _item(),
                read: false,
                categoryLabel: 'game',
                onTap: () {},
                now: _now,
              ),
            ),
          ),
        );
        final icon = tester.widget<Icon>(find.byIcon(Icons.star_border));
        final color = icon.color!;
        expect(
          _contrast(color, colors.surface),
          greaterThanOrEqualTo(3.0),
          reason: 'Unstarred icon $color vs row bg ${colors.surface} contrast below 3:1',
        );
        // Lock in tier: fallback to ink300 would fail immediately (1.47:1 / 2.32:1).
        expect(color, colors.ink400);
      });
    }

    // 1.3 is Android "max", 1.5/2.0 are extreme fallbacks: badge must stay single-line at all.
    for (final scale in const [1.3, 1.5, 2.0]) {
      testWidgets('"Conditional" badge at ${scale}x font stays single-line and aligned with time', (tester) async {
        final now = _now;
        final item = _item(obtain: 'conditional');
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: MediaQuery(
              data: MediaQueryData(size: const Size(390, 844), textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                backgroundColor: AppColors.light.surface,
                body: ListView(
                  children: [
                    ItemTile(
                      item: item,
                      now: now,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        final badgeFinder = find.text('conditional');
        expect(badgeFinder, findsOneWidget);
        final badge = tester.widget<Text>(badgeFinder);
        expect(badge.maxLines, 1);
        expect(badge.softWrap, isFalse);
        // Single line height = 11px * line height 1.3 * scale; wrapping doubles it.
        final singleLine = 11.0 * 1.3 * scale;
        expect(
          tester.getSize(badgeFinder).height,
          lessThan(singleLine * 1.6),
          reason: 'Badge wrapped: height ${tester.getSize(badgeFinder).height}',
        );
        // Time and badge on same row (same line vertical center), row not pushed taller by badge.
        final timeFinder = find.text(formatTime(item.displayTime, now: now));
        expect(timeFinder, findsOneWidget);
        expect(
          tester.getCenter(badgeFinder).dy,
          closeTo(tester.getCenter(timeFinder).dy, 6),
        );
      });
    }

    // Channel pill hardcoded 32 high truncates at 1.6x, test four scales for no truncation/no wrap.
    for (final scale in const [1.0, 1.3, 1.5, 2.0]) {
      testWidgets('Channel pill at ${scale}x font height = 32×scale, no truncation, hit area ≥44', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _pumpApp(tester, FakeRadarApi(items: [fakeItem()]));
        final pill = find.text('Real freebie');
        expect(pill, findsOneWidget);
        final text = tester.widget<Text>(pill);
        expect(text.maxLines, 1);
        expect(text.softWrap, isFalse);
        // Body is 14 / line height 1.6; truncation or wrap both double height (or throw overflow).
        final singleLine = 14.0 * 1.6 * scale;
        expect(
          tester.getSize(pill).height,
          lessThan(singleLine * 1.5),
          reason: 'Channel pill truncated or wrapped: height ${tester.getSize(pill).height}',
        );
        // Pill visual height must be exactly 32×scale (hardcoded 32 or alignment filling hit area both wrong).
        final pillBox = find.byKey(const ValueKey('channel-pill'));
        expect(pillBox, findsWidgets);
        expect(
          tester.getSize(pillBox.first).height,
          closeTo(32 * scale, 0.5),
          reason: 'Pill visual height should be 32×$scale',
        );
        // Outer hit area (channel bar) cannot be < 44: pill smaller, finger must still reach.
        expect(
          tester.getSize(find.byType(ListView).first).height,
          greaterThanOrEqualTo(44),
          reason: 'Channel bar (hit area) height below 44',
        );
      });
    }
  });

  group('List empty and error states', () {
    testWidgets('Empty state shows icon, explanation, and actionable button (guest + all channel categories hidden)', (tester) async {
      final api = FakeRadarApi(
        items: const [],
        siteMode: 'public',
        taxonomy: _hiddenOnlyTaxonomy(),
      );
      await _pumpApp(tester, api);
      expect(find.byIcon(Icons.inbox_outlined), findsOneWidget);
      expect(find.textContaining('Not public for guest visitors'), findsOneWidget);
      final login = find.widgetWithText(FilledButton, 'Sign in');
      expect(login, findsOneWidget);
      await tester.tap(login);
      await tester.pumpAndSettle();
      expect(find.byType(LoginPage), findsOneWidget);
    });

    testWidgets('Error state shows retry button, tapping refetches list', (tester) async {
      final api = FakeRadarApi()..itemsError = 'HTTP 500 Internal Server Error\nhttp://radar.test/api/items\n\nboom';
      await _pumpApp(tester, api);
      expect(find.text('Load failed'), findsOneWidget);
      final retry = find.widgetWithText(FilledButton, 'Retry');
      expect(retry, findsOneWidget);
      final before = api.itemQueries.length;
      await tester.tap(retry);
      expect(api.itemQueries.length, greaterThan(before));
    });
  });
}

final _now = DateTime(2026, 12, 10, 10);

RadarItem _item({String? obtain}) {
  return RadarItem(
    id: 7,
    title: 'ABC Bank "Winter Gift Grab"',
    sourceId: 'linuxdo-welfare',
    category: 'game',
    kind: 'freebie',
    obtain: obtain,
    url: 'https://example.com/offer',
    summary: 'Limited claim.',
    publishedAt: DateTime(2026, 12, 10, 9, 30),
  );
}

/// WCAG relative luminance contrast ratio.
double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  final hi = a > b ? a : b;
  final lo = a > b ? b : a;
  return (hi + 0.05) / (lo + 0.05);
}

/// All channel categories in guest hidden list: empty state shows "Sign in" as only actionable exit.
Taxonomy _hiddenOnlyTaxonomy() {
  return Taxonomy.fromJson({
    'categories': [
      {'key': 'pan', 'label': 'Cloud storage'},
    ],
    'kinds': [
      {'key': 'freebie', 'label': 'Real freebie'},
    ],
    'obtains': [
      {'key': 'free', 'label': 'Direct claim'},
    ],
    'channels': [
      {
        'key': 'pan-only',
        'label': 'Cloud channel',
        'categories': ['pan'],
        'exclude': <String>[],
        'visible': true,
        'order': 0,
      },
    ],
  });
}

Future<AppState> _pumpApp(WidgetTester tester, FakeRadarApi api) async {
  final state = AppState(
    prefs: LocalPrefs(MemoryKeyValueStore()),
    baseUrl: 'http://radar.test',
    apiFactory: (_, _) => api,
    sessionFactory: (_) => MemorySessionCookieStore(),
  );
  await tester.pumpWidget(RadarApp(state: state));
  await tester.pumpAndSettle();
  return state;
}