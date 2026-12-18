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
import 'package:freebie_radar/theme.dart';
import 'package:freebie_radar/widgets/item_tile.dart';

import 'support/fake_api.dart';

/// 磁贴上的「未收藏星标」是列表行里唯一的操作按钮，必须过 WCAG 非文字控件的
/// 3:1 下限；徽标要在大字号下保持单行。这两条都是「按设计稿尺寸写死」造成的，
/// 所以这里按真实渲染尺寸与真实颜色算，不写死期望值。
void main() {
  group('列表行可访问性', () {
    for (final brightness in Brightness.values) {
      testWidgets('未收藏星标对行底色的对比度 ≥ 3:1（${brightness.name}）', (tester) async {
        final colors = brightness == Brightness.dark ? AppColors.dark : AppColors.light;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(brightness),
            home: Scaffold(
              backgroundColor: colors.surface,
              body: ItemTile(
                item: _item(),
                read: false,
                categoryLabel: '游戏',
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
          reason: '未收藏星标 $color 与行底 ${colors.surface} 的对比度不足 3:1',
        );
        // 顺带锁住档位：回退到 ink300 会立刻挂（1.47:1 / 2.32:1）。
        expect(color, colors.ink400);
      });
    }

    // 1.3 是 Android「最大」、1.5/2.0 是放大到极端的回退档：徽标都必须保持单行。
    for (final scale in const [1.3, 1.5, 2.0]) {
      testWidgets('「有条件」徽标在 $scale× 字号下仍是一行，且与时间同排', (tester) async {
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
                      read: false,
                      categoryLabel: '游戏',
                      onTap: () {},
                      now: now,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        final badgeFinder = find.text('有条件');
        expect(badgeFinder, findsOneWidget);
        final badge = tester.widget<Text>(badgeFinder);
        expect(badge.maxLines, 1);
        expect(badge.softWrap, isFalse);

        // 单行高度 = 11px * 行高 1.3 * 缩放；折成两行就会翻倍。
        final singleLine = 11.0 * 1.3 * scale;
        expect(
          tester.getSize(badgeFinder).height,
          lessThan(singleLine * 1.6),
          reason: '徽标折行了：高度 ${tester.getSize(badgeFinder).height}',
        );

        // 时间和徽标在同一排（同一行的垂直中心），行没有被徽标顶高。
        final timeFinder = find.text(formatTime(item.displayTime, now: now));
        expect(timeFinder, findsOneWidget);
        expect(
          tester.getCenter(badgeFinder).dy,
          closeTo(tester.getCenter(timeFinder).dy, 6),
        );
      });
    }

    // 频道药丸写死 32 高时 1.6× 起裁字，这里按四档缩放各验一次不裁字、不断行。
    for (final scale in const [1.0, 1.3, 1.5, 2.0]) {
      testWidgets('频道药丸在 $scale× 字号下高度为 32×scale、不裁字、热区 ≥44', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _pumpApp(tester, FakeRadarApi(items: [fakeItem()]));

        final pill = find.text('真福利');
        expect(pill, findsOneWidget);
        final text = tester.widget<Text>(pill);
        expect(text.maxLines, 1);
        expect(text.softWrap, isFalse);
        // body 是 14 / 行高 1.6；裁字或折行都会让高度翻倍（或直接抛 overflow）。
        final singleLine = 14.0 * 1.6 * scale;
        expect(
          tester.getSize(pill).height,
          lessThan(singleLine * 1.5),
          reason: '频道药丸裁字或断行了：高度 ${tester.getSize(pill).height}',
        );

        // 药丸视觉高度必须正好是 32×scale（写死 32 或让 alignment 撑满热区都不对）。
        final pillBox = find.byKey(const ValueKey('channel-pill'));
        expect(pillBox, findsWidgets);
        expect(
          tester.getSize(pillBox.first).height,
          closeTo(32 * scale, 0.5),
          reason: '药丸视觉高度应为 32×$scale',
        );
        // 外层热区（频道条）不能低于 44：药丸再小，手指也得点得着。
        expect(
          tester.getSize(find.byType(ListView).first).height,
          greaterThanOrEqualTo(44),
          reason: '频道条（热区）高度低于 44',
        );
      });
    }
  });

  group('列表空态与错误态', () {
    testWidgets('空态给图标、说明与可操作按钮（游客 + 频道分类全隐藏）', (tester) async {
      final api = FakeRadarApi(
        items: const [],
        siteMode: 'public',
        taxonomy: _hiddenOnlyTaxonomy(),
      );
      await _pumpApp(tester, api);

      expect(find.byIcon(Icons.inbox_outlined), findsOneWidget);
      expect(find.textContaining('对未登录访客不公开'), findsOneWidget);
      final login = find.widgetWithText(FilledButton, '登录');
      expect(login, findsOneWidget);

      await tester.tap(login);
      await tester.pumpAndSettle();
      expect(find.byType(LoginPage), findsOneWidget);
    });

    testWidgets('错误态给重试按钮，点它会重新取列表', (tester) async {
      final api = FakeRadarApi()..itemsError = 'HTTP 500 Internal Server Error\nhttp://radar.test/api/items\n\nboom';
      await _pumpApp(tester, api);

      expect(find.text('加载失败'), findsOneWidget);
      final retry = find.widgetWithText(FilledButton, '重试');
      expect(retry, findsOneWidget);

      final before = api.itemQueries.length;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(api.itemQueries.length, greaterThan(before));
    });
  });
}

final _now = DateTime(2026, 12, 10, 10);

RadarItem _item({String? obtain}) {
  return RadarItem(
    id: 7,
    title: '农行「齐鼓农冬抢好礼」',
    sourceId: 'linuxdo-welfare',
    category: 'game',
    kind: 'freebie',
    obtain: obtain,
    url: 'https://example.com/offer',
    summary: '限时领取。',
    publishedAt: DateTime(2026, 12, 10, 9, 30),
  );
}

/// WCAG 相对亮度对比度。
double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  final hi = a > b ? a : b;
  final lo = a > b ? b : a;
  return (hi + 0.05) / (lo + 0.05);
}

/// 频道分类全部落在游客隐藏名单里：空态才会给「登录」这个可操作出口。
Taxonomy _hiddenOnlyTaxonomy() {
  return Taxonomy.fromJson({
    'categories': [
      {'key': 'pan', 'label': '网盘'},
    ],
    'kinds': [
      {'key': 'freebie', 'label': '白嫖福利'},
    ],
    'obtains': [
      {'key': 'free', 'label': '直接白嫖'},
    ],
    'channels': [
      {
        'key': 'pan-only',
        'label': '网盘频道',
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
