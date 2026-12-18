import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:freebie_radar/feed_controller.dart';
import 'package:freebie_radar/feed_query.dart';
import 'package:freebie_radar/storage.dart';

import 'support/fake_api.dart';

void main() {
  test('Guest read tracked per site: changing base URL does not leak reads across sites', () async {
    final store = MemoryKeyValueStore();
    final prefs = LocalPrefs(store);

    await prefs.writeGuestReadIds('http://a.test', {1, 2, 3});
    await prefs.writeGuestReadIds('http://b.test', {9});

    expect(await prefs.readGuestReadIds('http://a.test'), {1, 2, 3});
    expect(await prefs.readGuestReadIds('http://b.test'), {9});
    expect(await prefs.readGuestReadIds('http://c.test'), isEmpty);
    // Stored as JSON array, not comma-joined: item IDs may grow longer without ambiguity.
    expect(await store.get(LocalPrefs.guestReadKey('http://a.test')), '[1,2,3]');
  });

  test('Corrupt local data treated as empty set, no exception', () async {
    final store = MemoryKeyValueStore({LocalPrefs.guestReadKey('x'): 'not json'});
    expect(await LocalPrefs(store).readGuestReadIds('x'), isEmpty);
    await store.write(LocalPrefs.guestReadKey('x'), '{"a":1}');
    expect(await LocalPrefs(store).readGuestReadIds('x'), isEmpty);
  });

  test('Base URL and last channel persist', () async {
    final prefs = LocalPrefs(MemoryKeyValueStore());
    expect(await prefs.readBaseUrl(), isNull);
    await prefs.writeBaseUrl('http://192.168.1.5:8788');
    expect(await prefs.readBaseUrl(), 'http://192.168.1.5:8788');
    await prefs.writeLastPreset('news');
    expect(await prefs.readLastPreset(), 'news');
  });

  test('Channel switch / search swaps request generation: stale response does not overwrite fresh results', () async {
    final api = FakeRadarApi(items: [fakeItem(id: 1, title: 'First batch')]);
    final controller = FeedController(api: api, initialQuery: const FeedQuery(preset: 'verified'));

    // First request held, second (channel switch) returns first.
    final gate = Completer<void>();
    api.itemGates.add(gate);
    final slow = controller.load();

    api.itemList = [fakeItem(id: 2, title: 'Second batch')];
    final fast = controller.updateQuery(const FeedQuery(preset: 'news'));

    await fast;
    expect(controller.items.map((item) => item.id), [2]);

    // Now release first batch's response: generation already changed, must be discarded.
    gate.complete();
    await slow;
    expect(api.itemQueries.map((query) => query.preset), ['verified', 'news']);
  });

  test('Load failure retains verbatim error and clears list; retry restores', () async {
    final api = FakeRadarApi(items: [fakeItem()]);
    final controller = FeedController(api: api, initialQuery: const FeedQuery(preset: 'verified'));

    api.itemsError = 'HTTP 500 Internal Server Error\n/api/items\n\nboom';
    await controller.load();
    expect(controller.items, isEmpty);
    expect(controller.error, contains('HTTP 500'));

    api.itemsError = null;
    await controller.load();
    expect(controller.error, isNull);
    expect(controller.items, hasLength(1));
  });

  test('Pagination increments offset, duplicate IDs do not appear twice in list', () async {
    // 3rd and 2nd items have same ID: simulates cross-source merge offset drift, server sends same item again.
    final api = FakeRadarApi(items: [
      fakeItem(id: 1),
      fakeItem(id: 2),
      fakeItem(id: 2, title: 'Duplicate second item'),
      fakeItem(id: 3),
    ]);
    final controller = FeedController(api: api, initialQuery: const FeedQuery(preset: 'all', limit: 2));
    expect(controller.hasMore, isTrue);

    await controller.loadMore();
    expect(api.itemQueries.last.offset, 2);
    expect(controller.items.map((item) => item.id), [1, 2, 3]);
  });

  test('Closed item removed from list, total decremented', () async {
    final api = FakeRadarApi(items: [fakeItem(id: 1), fakeItem(id: 2)]);
    final controller = FeedController(api: api, initialQuery: const FeedQuery(preset: 'all'));
    expect(controller.total, 2);
    controller.removeItem(1);
    // Non-existent ID does nothing.
    controller.removeItem(99);
    expect(controller.items.map((item) => item.id), [2]);
    expect(controller.total, 1);
  });
}