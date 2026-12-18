import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:freebie_radar/api.dart';
import 'package:freebie_radar/push_socket.dart';

/// Long-lived connection client: handshake, ping/pong, backoff on disconnect, "reconnect now".
///
/// All use fake connections ([FakeSocket]), no real network; server-side handshake/broadcast
/// covered by root `tests/push-ws.test.ts` with real HTTP + real WS.

class FakeSocket implements PushSocket {
  final StreamController<String> _frames = StreamController<String>.broadcast();
  final Completer<void> _closed = Completer<void>();
  final List<String> sent = [];
  bool closedByClient = false;

  @override
  Stream<String> get frames => _frames.stream;

  Future<void> get closed => _closed.future;

  void send(String data) => sent.add(data);

  Future<void> close() async {
    closedByClient = true;
    await drop();
  }

  Future<void> emit(String frame) async {
    _frames.add(frame);
    await pump();
  }

  /// Simulate server/network dropping connection (not client-initiated close).
  Future<void> drop() async {
    if (!_closed.isCompleted) _closed.complete();
    if (!_frames.isClosed) await _frames.close();
  }
}

Future<void> pump([int times = 4]) async {
  for (var i = 0; i < times; i += 1) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> waitUntil(bool Function() predicate, {Duration timeout = const Duration(seconds: 2)}) async {
  final started = DateTime.now();
  while (!predicate()) {
    if (DateTime.now().difference(started) > timeout) {
      throw StateError('Wait condition timed out (${timeout.inMilliseconds}ms)');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class Harness {
  Harness({
    PushBackoff? backoff,
    Future<PushSocket> Function(Uri, Map<String, String>)? opener,
  }) {
    client = PushSocketClient(
      baseUrl: 'https://radar.test',
      session: MemorySessionCookieStore('session-abc'),
      onItem: items.add,
      opener: (uri, headers) async {
        uris.add(uri);
        this.headers.add(headers);
        final socket = FakeSocket();
        sockets.add(socket);
        return opener == null ? socket : opener(uri, headers);
      },
      backoff: backoff ?? (_) => const Duration(milliseconds: 5),
    );
    // AppState also attaches notice callback after connection built (factory signature needn't change)
    client.onNotice = notices.add;
  }

  late final PushSocketClient client;
  final List<FakeSocket> sockets = [];
  final List<Uri> uris = [];
  final List<Map<String, String>> headers = [];
  final List<PushItem> items = [];
  final List<String> notices = [];
}

void main() {
  test('Connects to /api/push/ws with radar_session, after hello receives item callback', () async {
    final harness = Harness();
    await harness.client.start();
    await waitUntil(() => harness.sockets.length == 1);
    expect(harness.uris.single.toString(), 'wss://radar.test/api/push/ws');
    expect(harness.headers.single['cookie'], 'radar_session=session-abc');
    await harness.sockets.single.emit('{"type":"hello","userId":7}');
    await harness.sockets.single.emit(
      '{"type":"item","item":{"id":42,"title":"Free claim","category":"software","obtain":"free","score":88}}',
    );
    expect(harness.items, hasLength(1));
    expect(harness.items.single.id, 42);
    expect(harness.items.single.title, 'Free claim');
    expect(harness.items.single.score, 88);
    // Non-JSON / missing id messages must not crash client
    await harness.sockets.single.emit('not-json');
    await harness.sockets.single.emit('{"type":"item","item":{"id":0}}');
    await harness.client.stop();
  });

  test('Receives ping, replies pong', () async {
    final harness = Harness();
    await harness.client.start();
    await waitUntil(() => harness.sockets.length == 1);
    await harness.sockets.single.emit('{"type":"ping"}');
    expect(harness.sockets.single.sent, contains('{"type":"pong"}'));
    await harness.client.stop();
  });

  test('Connection failure triggers backoff reconnect (1s -> 2s -> 4s attempt sequence), recovers on success', () async {
    final attempts = <int>[];
    var calls = 0;
    late Harness harness;
    harness = Harness(
      backoff: (attempt) {
        attempts.add(attempt);
        return const Duration(milliseconds: 5);
      },
      opener: (uri, headers) async {
        calls += 1;
        if (calls <= 2) throw StateError('network down');
        return FakeSocket();
      },
    );
    await harness.client.start();
    await waitUntil(() => calls >= 3);
    expect(attempts.take(2).toList(), [0, 1]);
    await harness.client.stop();
  });

  test('Connected socket dropping triggers backoff reconnect', () async {
    final attempts = <int>[];
    final harness = Harness(backoff: (attempt) {
      attempts.add(attempt);
      return const Duration(milliseconds: 5);
    });
    await harness.client.start();
    await waitUntil(() => harness.sockets.length == 1);
    await harness.sockets.single.drop();
    await waitUntil(() => harness.sockets.length == 2);
    expect(attempts.first, 0);
    await harness.client.stop();
  });

  test('reconnectNow does not tear down healthy connection when connected', () async {
    final harness = Harness();
    await harness.client.start();
    await waitUntil(() => harness.sockets.length == 1);
    final connected = harness.sockets.single;
    expect(harness.client.isConnected, isTrue);
    await harness.client.reconnectNow();
    expect(harness.sockets, hasLength(1), reason: 'Already connected => no new connection');
    expect(identical(harness.sockets.single, connected), isTrue, reason: 'Socket instance must stay same');
    await harness.client.stop();
  });

  test('reconnectNow skips backoff for immediate reconnect (only when disconnected)', () async {
    final harness = Harness(backoff: (_) => const Duration(seconds: 30));
    await harness.client.start();
    await waitUntil(() => harness.sockets.length == 1);
    final first = harness.sockets.single;
    await harness.sockets.single.drop();
    await waitUntil(() => harness.client.retryAttempt == 1);
    expect(harness.sockets, hasLength(1), reason: 'During 30s backoff no reconnect should happen');
    expect(harness.client.isConnected, isFalse);
    await harness.client.reconnectNow();
    await waitUntil(() => harness.sockets.length == 2);
    expect(identical(harness.sockets[1], first), isFalse, reason: 'Reconnect after disconnect must be new connection');
    await harness.client.stop();
  });

  test('After stop, no more reconnects', () async {
    final harness = Harness();
    await harness.client.start();
    await waitUntil(() => harness.sockets.length == 1);
    await harness.client.stop();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(harness.sockets, hasLength(1));
  });

  /* ----------------------- Frame dispatch: item / notice stay separate ----------------------- */

  test('item frame only calls onItem, not onNotice', () async {
    final harness = Harness();
    await harness.client.start();
    await waitUntil(() => harness.sockets.length == 1);
    await harness.sockets.single.emit('{"type":"item","item":{"id":7,"title":"Free claim"}}');
    expect(harness.items, hasLength(1));
    expect(harness.items.single.id, 7);
    expect(harness.notices, isEmpty);
    await harness.client.stop();
  });

  test('notice frame only calls onNotice, does not create item', () async {
    final harness = Harness();
    await harness.client.start();
    await waitUntil(() => harness.sockets.length == 1);
    await harness.sockets.single.emit('{"type":"notice","text":"Radar test message","at":"2026-12-12T00:00:00.000Z"}');
    expect(harness.notices, ['Radar test message']);
    expect(harness.items, isEmpty);
    await harness.client.stop();
  });

  test('Regression: notice frame with valid item inside still only shows notice, not treated as item', () async {
    final harness = Harness();
    await harness.client.start();
    await waitUntil(() => harness.sockets.length == 1);
    // Dart empty case falls through: item/notice sharing body means this frame would trigger onItem once
    await harness.sockets.single.emit(
      '{"type":"notice","text":"Preview item present but do not push","item":{"id":42,"title":"Should not be item"}}',
    );
    expect(harness.notices, ['Preview item present but do not push']);
    expect(harness.items, isEmpty, reason: 'notice branch must never read decoded[item]');
    await harness.client.stop();
  });

  test('Unknown type / non-JSON / non-object: no exception, both callbacks untouched, subsequent frames still work', () async {
    final harness = Harness();
    await harness.client.start();
    await waitUntil(() => harness.sockets.length == 1);
    await harness.sockets.single.emit('not-json-at-all');
    await harness.sockets.single.emit('[1,2,3]');
    await harness.sockets.single.emit('{"type":"something-new","payload":1}');
    await harness.sockets.single.emit('{"type":"item"}'); // missing item field
    expect(harness.items, isEmpty);
    expect(harness.notices, isEmpty);
    expect(harness.client.isConnected, isTrue, reason: 'Bad frame must not kill connection');
    await harness.sockets.single.emit('{"type":"item","item":{"id":8,"title":"Still works"}}');
    expect(harness.items, hasLength(1));
    expect(harness.items.single.id, 8);
    await harness.client.stop();
  });
}