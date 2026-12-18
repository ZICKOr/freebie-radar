import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:freebie_radar/api.dart';
import 'package:freebie_radar/app_state.dart';
import 'package:freebie_radar/auth_links.dart';
import 'package:freebie_radar/main.dart';
import 'package:freebie_radar/storage.dart';

import 'support/fake_api.dart';
import 'support/fake_links.dart';

/// 登录墙（LOGIN_REQUIRED=1）下首屏的顺序问题：
/// 匿名访客的 `/api/taxonomy` 是 401，如果先并行拉词表，首屏会先落到「初始化失败」，
/// 用户根本看不到登录入口。这里把顺序钉住。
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

  testWidgets('登录墙 + 未登录：显示登录页而不是「初始化失败」，且不白跑 taxonomy', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()])..loginWall = true;
    final state = await pump(tester, api);

    expect(find.text('这个站点需要登录'), findsOneWidget);
    expect(find.text('初始化失败'), findsNothing);
    expect(find.textContaining('HTTP 401'), findsNothing);
    expect(state.loginRequired, isTrue);
    expect(api.taxonomyCalls, 0, reason: '游客拿不到词表，就不该先去撞 401');
  });

  testWidgets('登录墙 + 登录成功：先补词表，再进列表', (tester) async {
    final api = FakeRadarApi(items: [fakeItem(id: 1, title: 'Epic 喜加一：Alan Wake 2')])..loginWall = true;
    final state = await pump(tester, api);

    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'lan');
    await tester.enterText(find.byType(TextField).at(1), 'secret');
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();

    expect(state.isLoggedIn, isTrue);
    expect(api.taxonomyCalls, 1, reason: '登录后必须带上会话补拉词表');
    expect(find.text('Epic 喜加一：Alan Wake 2'), findsOneWidget);
    expect(find.text('这个站点需要登录'), findsNothing);
  });

  testWidgets('登录墙 + 冷启动兑换成功：deep link 换完会话也要能进列表', (tester) async {
    final api = FakeRadarApi(items: [fakeItem(id: 2, title: 'Google Play 限免')])..loginWall = true;
    // 模拟「系统把 App 杀了之后，浏览器回调把 App 拉起来」：启动时已经有一个待处理的回调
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
    expect(find.text('Google Play 限免'), findsOneWidget);
    expect(find.text('这个站点需要登录'), findsNothing);
  });

  testWidgets('没有登录墙时不受影响：一次就把词表拉下来', (tester) async {
    final api = FakeRadarApi(items: [fakeItem()]);
    final state = await pump(tester, api);

    expect(state.loginRequired, isFalse);
    expect(api.taxonomyCalls, 1);
    expect(find.text('这个站点需要登录'), findsNothing);
  });
}
