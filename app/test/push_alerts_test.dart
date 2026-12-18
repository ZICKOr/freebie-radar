import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:freebie_radar/api.dart';
import 'package:freebie_radar/app_state.dart';
import 'package:freebie_radar/push_notifications.dart';
import 'package:freebie_radar/push_socket.dart';
import 'package:freebie_radar/storage.dart';
import 'support/fake_api.dart';

/// "New item alert" app-side loop: login + toggle -> background service and long conn start/stop;
/// receive item frame -> notification with correct id; tap notification -> item id; persistent
/// notification "disable alerts" -> toggle turns off.
///
/// Fake connection only implements [PushSocket] send/receive; server side covered by `tests/push-ws.test.ts`.
class FakeSocket implements PushSocket {
  final StreamController<String> _frames = StreamController<String>.broadcast();
  final Completer<void> _closed = Completer<void>();

  @override
  Stream<String> get frames => _frames.stream;
  Future<void> get closed => _closed.future;

  void send(String data) {}

  Future<void> close() async {
    if (!_closed.isCompleted) _closed.complete();
    if (!_frames.isClosed) await _frames.close();
  }

  Future<void> emit(String frame) async {
    _frames.add(frame);
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> waitUntil(bool Function() predicate, {Duration timeout = const Duration(seconds: 2)}) async {
  final started = DateTime.now();
  while (!predicate()) {
    if (DateTime.now().difference(started) > timeout) {
      throw StateError('Wait condition timeout (${timeout.inMilliseconds}ms)');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  test('Login then enable alerts: starts service + connects; item frame -> notification with id; tap notification returns id', () async {
    final api = FakeRadarApi();
    final host = NoopPushNotificationHost();
    final sockets = <FakeSocket>[];
    final state = AppState(
      prefs: LocalPrefs(MemoryKeyValueStore()),
      baseUrl: 'http://radar.test',
      apiFactory: (_, _) => api,
      sessionFactory: (_) => MemorySessionCookieStore('session-1'),
      pushHost: host,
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
          sockets.add(socket);
          return socket;
        },
        backoff: (_) => const Duration(milliseconds: 5),
      ),
    );
    final openedItems = <int>[];
    state.pushOpenItems.listen(openedItems.add);
    await state.start();
    await state.login('lan', 'secret');
    await state.setPushAlertsEnabled(true);
    await waitUntil(() => sockets.isNotEmpty);
    expect(host.running, isTrue, reason: 'Toggle on + logged in must start foreground service');
    expect(state.pushAlertsEnabled, isTrue);
    await sockets.single.emit('{"type":"hello","userId":1}');
    await sockets.single.emit(
      '{"type":"item","item":{"id":42,"title":"Free claim","category":"software","obtain":"free","score":88}}',
    );
    await waitUntil(() => host.notifications.isNotEmpty);
    expect(host.notifications, hasLength(1));
    expect(host.notifications.single.itemId, 42);
    expect(host.notifications.single.title, 'Free claim');
    expect(host.notifications.single.body, contains('software'));
    host.openItem(42);
    await waitUntil(() => openedItems.isNotEmpty);
    expect(openedItems, [42]);
    // Persistent notification "disable alerts" -> toggle off, connection and service stop together
    host.disableByUser();
    await waitUntil(() => !state.pushAlertsEnabled);
    await waitUntil(() => !host.running);
  });

  test('Logout stops service and long conn; not logged in enabling toggle does not connect', () async {
    final api = FakeRadarApi();
    final host = NoopPushNotificationHost();
    final sockets = <FakeSocket>[];
    final state = AppState(
      prefs: LocalPrefs(MemoryKeyValueStore()),
      baseUrl: 'http://radar.test',
      apiFactory: (_, _) => api,
      sessionFactory: (_) => MemorySessionCookieStore('session-1'),
      pushHost: host,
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
          sockets.add(socket);
          return socket;
        },
        backoff: (_) => const Duration(milliseconds: 5),
      ),
    );
    await state.start();
    // Not logged in: toggle can persist but must not create connection
    await state.setPushAlertsEnabled(true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sockets, isEmpty);
    expect(host.running, isFalse);
    await state.login('lan', 'secret');
    await waitUntil(() => sockets.isNotEmpty);
    expect(host.running, isTrue);
    await state.logout();
    await waitUntil(() => !host.running);
    expect(state.isLoggedIn, isFalse);
  });

  test('Network down logout: logout throws but still stops service and long conn, state back to guest', () async {
    final api = FakeRadarApi();
    final host = NoopPushNotificationHost();
    final sockets = <FakeSocket>[];
    final state = AppState(
      prefs: LocalPrefs(MemoryKeyValueStore()),
      baseUrl: 'http://radar.test',
      apiFactory: (_, _) => api,
      sessionFactory: (_) => MemorySessionCookieStore('session-1'),
      pushHost: host,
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
          sockets.add(socket);
          return socket;
        },
        backoff: (_) => const Duration(milliseconds: 5),
      ),
    );
    await state.start();
    await state.login('lan', 'secret');
    await state.setPushAlertsEnabled(true);
    await waitUntil(() => sockets.isNotEmpty && host.running);
    // HttpRadarApi.logout throws network error after finally clears local Cookie
    api.logoutError = 'Network unavailable';
    await expectLater(state.logout(), throwsA(isA<ApiFailure>()));
    await waitUntil(() => !host.running);
    await sockets.single.closed.timeout(const Duration(seconds: 2));
    expect(state.isLoggedIn, isFalse, reason: 'Local session cleared, UI must be guest');
  });

  test('Notification permission denied: toggle stays off, no long conn', () async {
    final api = FakeRadarApi();
    final host = NoopPushNotificationHost()..startResult = false;
    final sockets = <FakeSocket>[];
    final state = AppState(
      prefs: LocalPrefs(MemoryKeyValueStore()),
      baseUrl: 'http://radar.test',
      apiFactory: (_, _) => api,
      sessionFactory: (_) => MemorySessionCookieStore('session-1'),
      pushHost: host,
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
          sockets.add(socket);
          return socket;
        },
        backoff: (_) => const Duration(milliseconds: 5),
      ),
    );
    await state.start();
    await state.login('lan', 'secret');
    await state.setPushAlertsEnabled(true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(state.pushAlertsEnabled, isFalse, reason: 'Permission denied must not show as enabled');
    expect(host.running, isFalse);
    expect(sockets, isEmpty);
    expect(await state.prefs.readPushAlertsEnabled(), isFalse);
  });

  test('Logout then refresh identity throws non-ApiFailure: push still stopped, state still refreshes', () async {
    final api = FakeRadarApi();
    final host = NoopPushNotificationHost();
    final sockets = <FakeSocket>[];
    final state = AppState(
      prefs: LocalPrefs(MemoryKeyValueStore()),
      baseUrl: 'http://radar.test',
      apiFactory: (_, _) => api,
      sessionFactory: (_) => MemorySessionCookieStore('session-1'),
      pushHost: host,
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
          sockets.add(socket);
          return socket;
        },
        backoff: (_) => const Duration(milliseconds: 5),
      ),
    );
    await state.start();
    await state.login('lan', 'secret');
    await state.setPushAlertsEnabled(true);
    await waitUntil(() => sockets.isNotEmpty && host.running);
    // Simulate _json throwing HttpException / SocketException (not ApiFailure):
    // Old impl in finally first await _loadBootstrap() skipped push cleanup after.
    api.bootstrapThrow = Exception('SocketException: connection closed');
    var notified = 0;
    state.addListener(() => notified += 1);
    await state.logout();
    expect(host.running, isFalse, reason: 'Push service must stop');
    await sockets.single.closed.timeout(const Duration(seconds: 2));
    expect(state.isLoggedIn, isFalse, reason: 'Refresh failure must still treat as guest');
    expect(notified, greaterThan(0), reason: 'Refresh failure must still notify UI');
  });

  test('Cold start tapping two notifications: after launch opens in order, second not lost', () async {
    final api = FakeRadarApi();
    final host = NoopPushNotificationHost()..pendingItemIds.addAll([11, 12]);
    final sockets = <FakeSocket>[];
    final state = AppState(
      prefs: LocalPrefs(MemoryKeyValueStore()),
      baseUrl: 'http://radar.test',
      apiFactory: (_, _) => api,
      sessionFactory: (_) => MemorySessionCookieStore('session-1'),
      pushHost: host,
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
          sockets.add(socket);
          return socket;
        },
        backoff: (_) => const Duration(milliseconds: 5),
      ),
    );
    final opened = <int>[];
    state.pushOpenItems.listen(opened.add);
    await waitUntil(() => opened.length == 2);
    expect(opened, [11, 12], reason: 'Opens in tap order');
    expect(await host.takePendingItemId(), isNull, reason: 'Queue empty stays null');
  });
}