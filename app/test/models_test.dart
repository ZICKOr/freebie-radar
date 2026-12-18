import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:freebie_radar/format.dart';
import 'package:freebie_radar/models.dart';

void main() {
  // This JSON is from a real local backend `GET /api/items?limit=1` response (no fields omitted),
  // so parser mismatches against real field names will fail here first.
  const rawItem = '''
  "id": 785,
  "source_id": "rss-yxssp",
  "external_id": "http://www.yxssp.com/?p=24140",
  "url": "https://www.yxssp.com/24140.html",
  "url_key": "www.yxssp.com/24140.html",
  "title_key": "ookla speedtest",
  "title": "Ookla Speedtest v7.1.6 unlocked pro",
  "summary": "Ookla Speedtest is a network speed test app.",
  "author": "author",
  "category": "software",
  "image_url": null,
  "kind": "info",
  "ai_quality": null,
  "tags": ["windows", "unlocked"],
  "codes": [],
  "price": null,
  "is_free": 0,
  "obtain": "free",
  "score": 71,
  "expires_at": null,
  "published_at": "2026-12-10T08:00:29Z",
  "status": "active",
  "starred": false,
  "liked": false,
  "ai": null,
  "read_at": null,
  "pushed_at": null,
  "first_seen_at": "2026-12-10T08:39:36.747Z",
  "last_seen_at": "2026-12-10T08:39:36.747Z",
  "canonical_id": null,
  "read": false,
  "starred_at": null,
  "liked_at": null,
  "ignored_at": null,
  "matched": [],
  "blockedBy": null,
  "dupCount": 1
''';

  test('Real payload parses: field names, nulls, times, multiple sources', () {
    final item = RadarItem.fromJson(jsonDecode(rawItem) as Map<String, dynamic>);
    expect(item.id, 785);
    expect(item.sourceId, 'rss-yxssp');
    expect(item.category, 'software');
    expect(item.kind, 'info');
    expect(item.imageUrl, isNull);
    expect(item.content, isNull);
    expect(item.tags, ['windows', 'unlocked']);
    expect(item.codes, isEmpty);
    expect(item.isFree, isFalse);
    expect(item.score, 71);
    expect(item.dupCount, 1);
    expect(item.status, 'active');
    expect(item.read, isFalse);
    expect(item.publishedAt?.toUtc(), DateTime.utc(2026, 12, 10, 8, 0, 29));
    // Display time prefers published_at.
    expect(item.displayTime, item.publishedAt);
  });

  test('No published_at falls back to first_seen_at (common for old posts)', () {
    final item = RadarItem.fromJson({
      'id': 1,
      'title': 'x',
      'source_id': 's',
      'published_at': null,
      'first_seen_at': '2026-12-01T00:00:00Z',
    });
    expect(item.displayTime?.toUtc(), DateTime.utc(2026, 12, 1));
  });

  test('is_free / starred / hidden: all three server representations recognized', () {
    final item = RadarItem.fromJson({
      'id': 2,
      'title': 'y',
      'is_free': 1,
      'starred': true,
      'read': true,
      'status': 'ignored',
      'ai': {'reason': 'Matched free claim condition'},
    });
    expect(item.isFree, isTrue);
    expect(item.starred, isTrue);
    expect(item.read, isTrue);
    expect(item.isHidden, isTrue);
    expect(item.aiReason, 'Matched free claim condition');
  });

  test('ItemPage parses total / limit / offset, missing items throws FormatException', () {
    final page = ItemPage.fromJson({
      'total': 614,
      'limit': 20,
      'offset': 40,
      'items': [jsonDecode(rawItem)],
    });
    expect(page.total, 614);
    expect(page.offset, 40);
    expect(page.items.single.title, contains('Ookla'));
    expect(() => ItemPage.fromJson({'total': 1}), throwsA(isA<FormatException>()));
    expect(() => ItemPage.fromJson(const []), throwsA(isA<FormatException>()));
  });

  test('Taxonomy returns CN label, falls back to key; hidden channels excluded from visible list', () {
    final taxonomy = Taxonomy.fromJson({
      'categories': [
        {'key': 'game', 'label': 'game'},
      ],
      'kinds': [
        {'key': 'freebie', 'label': 'freebie'},
      ],
      'obtains': [
        {'key': 'free', 'label': 'free'},
      ],
      'channels': [
        {'key': 'a', 'label': 'A', 'visible': true, 'order': 1, 'categories': <String>[], 'exclude': <String>[]},
        {'key': 'b', 'label': 'B', 'visible': true, 'order': 2, 'categories': <String>[], 'exclude': <String>[]},
        {'key': 'c', 'label': 'C', 'visible': false, 'order': 0, 'categories': <String>[], 'exclude': <String>[]},
      ],
    });
    expect(taxonomy.labelOfCategory('game'), 'game');
    expect(taxonomy.labelOfKind('freebie'), 'freebie');
    expect(taxonomy.labelOfObtain('free'), 'free');
    expect(taxonomy.labelOfCategory('unknown'), 'unknown');
    expect(taxonomy.labelOfCategory(null), '');
    expect(taxonomy.visibleChannels.map((c) => c.key), ['a', 'b']);
    expect(taxonomy.channelByKey('c')?.label, 'C');
    expect(taxonomy.channelByKey('zzz'), isNull);
  });

  test('SiteBootstrap recognizes public site and login state', () {
    final guest = SiteBootstrap.fromJson({
      'siteMode': 'public',
      'loginEnabled': true,
      'loginRequired': true,
      'isAdmin': false,
      'user': null,
      'guestHiddenCategories': ['pan', 'course'],
    });
    expect(guest.isPublicSite, isTrue);
    expect(guest.isLoggedIn, isFalse);
    expect(guest.guestHiddenCategories, ['pan', 'course']);

    final member = SiteBootstrap.fromJson({
      'siteMode': 'public',
      'user': {'id': 7, 'username': 'lan', 'name': 'lan'},
    });
    expect(member.isLoggedIn, isTrue);
    expect(member.user?.displayName, 'lan');
    expect(member.user?.username, 'lan');
  });

  test('format: relative time, date, price', () {
    final now = DateTime(2026, 12, 10, 12);
    expect(formatTime(null), 'Unknown time');
    expect(formatTime(now.subtract(const Duration(seconds: 20)), now: now), 'Just now');
    expect(formatTime(now.subtract(const Duration(minutes: 30)), now: now), '30 minutes ago');
    expect(formatTime(now.subtract(const Duration(hours: 5)), now: now), '5 hours ago');
    expect(formatTime(now.subtract(const Duration(days: 3)), now: now), '3 days ago');
    expect(formatTime(DateTime(2026, 1, 2, 3, 4), now: now), '2026-01-02');
    // Future timestamp (bad source data) falls back to date, no negative.
    expect(formatTime(now.add(const Duration(days: 2)), now: now), '2026-12-12');
    expect(formatDateTime(DateTime(2026, 1, 2, 3, 4)), '2026-01-02 03:04');
    expect(formatPrice(null), 'Free');
    expect(formatPrice(0), 'Free');
    expect(formatPrice(12), '12');
    expect(formatPrice(12.5), '12.50');
  });
}