import 'package:flutter_test/flutter_test.dart';
import 'package:freebie_radar/feed_query.dart';

void main() {
  final now = DateTime.utc(2026, 12, 10, 12);

  test('Default query only has preset / sort / limit / offset', () {
    final params = const FeedQuery(preset: 'verified').toParams(now: now);
    expect(params, {
      'preset': 'verified',
      'sort': 'newest',
      'limit': '20',
      'offset': '0',
    });
  });

  test('Search term trims whitespace, truncates at 300 chars (matches web)', () {
    expect(const FeedQuery(preset: 'all', search: '  epic freebie ').toParams(now: now)['search'], 'epic freebie');
    final long = 'x' * 400;
    expect(FeedQuery(preset: 'all', search: long).toParams(now: now)['search']!.length, FeedQuery.maxSearchLength);
    // Pure whitespace not a filter: otherwise URL keeps empty search.
    expect(const FeedQuery(preset: 'all', search: '   ').toParams(now: now).containsKey('search'), isFalse);
  });

  test('Time window sends both since and maxAgeDays; unlimited only sends maxAgeDays=all', () {
    final week = const FeedQuery(preset: 'all', range: FeedRange.day7).toParams(now: now);
    expect(week['maxAgeDays'], '7');
    expect(week['since'], now.subtract(const Duration(days: 7)).toIso8601String());

    final all = const FeedQuery(preset: 'all', range: FeedRange.all).toParams(now: now);
    expect(all['maxAgeDays'], 'all');
    expect(all.containsKey('since'), isFalse);

    // auto follows channel default: sends neither, server applies applyChannelQuery.
    expect(auto.containsKey('maxAgeDays'), isFalse);
  });

  test('Categories multi-select, source, sort use server parameter names', () {
    final params = const FeedQuery(
      preset: 'deal',
      source: 'epic-free',
      categories: ['game', 'software'],
      sort: FeedSort.score,
    ).toParams(now: now);
    expect(params['source'], 'epic-free');
    expect(params['category'], 'game,software');
    expect(params['sort'], 'score');
  });

  test('Clearing filters removes corresponding params: server re-applies channel defaults', () {
    const dirty = FeedQuery(
      preset: 'verified',
      search: 'epic',
      categories: ['game'],
      range: FeedRange.day3,
      sort: FeedSort.oldest,
    );
    expect(dirty.hasFilters, isTrue);

    final clean = dirty.copyWith(search: '', clearSource: true, categories: [], range: FeedRange.auto, sort: FeedSort.newest);
    final params = clean.toParams(now: now);
    expect(params.keys, unorderedEquals(['preset', 'sort', 'limit', 'offset']));
    expect(clean.hasFilters, isFalse);
  });

  test('Query string URL-encoded, no empty params', () {
    const query = FeedQuery(preset: 'verified', search: 'freebie limited', categories: ['game']);
    final text = query.toQueryString(now: now);
    expect(text.contains('preset=verified'), isTrue);
    expect(text.contains('search=freebie+limited'), isTrue);
    expect(text.contains('category=game'), isTrue);
    expect(text.contains('limit=20'), isTrue);
  });

  test('Fixed view keys match web', () {
    expect(FixedView.starred.key, 'starred');
    expect(FixedView.hidden.key, 'hidden');
    expect(FixedView.all.key, 'all');
    expect(FixedView.byKey('starred')?.needLogin, isTrue);
    expect(FixedView.byKey('all')?.needLogin, isFalse);
    expect(FixedView.byKey('nope'), isNull);
  });
}