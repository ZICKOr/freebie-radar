/// Query-parameter assembly for `/api/items`.
///
/// Semantics match the web's `src/web/src/lib/feedQuery.ts` `buildFeedQuery`:
/// channel defaults (unexpired / aiOnly / kind / category / excludeCategory …) are **not**
/// filled in here; the server's `applyChannelQuery` expands them per runtime channel config —
/// copying them client-side would drift from the backend config.
///
/// Only what the user explicitly picks is assembled here: preset, search term, category,
/// source, time window, sort, paging.
library;

/// Sort. The key must match the `SORTS` table in `src/server/routes.ts`.
enum FeedSort {
  newest('newest', 'Newest'),
  score('score', 'By score'),
  oldest('oldest', 'Oldest'),
  expiring('expiring', 'Expiring soon');

  const FeedSort(this.wire, this.label);

  final String wire;
  final String label;
}

/// Time window. `auto` follows the channel defaults (the channel has `unexpired` / `maxAgeDays`).
enum FeedRange {
  auto('auto', 'Channel default'),
  day1('1d', 'Today'),
  day3('3d', 'Last 3 days'),
  day7('7d', 'Last 7 days'),
  day30('30d', 'Last 30 days'),
  all('all', 'Any time');

  const FeedRange(this.wire, this.label);

  final String wire;
  final String label;

  /// Number of days; `auto` and `all` have none.
  int? get days => switch (this) {
        FeedRange.day1 => 1,
        FeedRange.day3 => 3,
        FeedRange.day7 => 7,
        FeedRange.day30 => 30,
        _ => null,
      };
}

/// Fixed views (not channels): the query shape is decided server-side by `FIXED_VIEW_DEFAULTS`.
/// Starred and hidden both require login; guests who open them are guided to log in.
class FixedView {
  const FixedView(this.key, this.label, {this.needLogin = true});

  final String key;
  final String label;
  final bool needLogin;

  static const starred = FixedView('starred', 'My stars');
  static const hidden = FixedView('hidden', 'Hidden');
  static const all = FixedView('all', 'All', needLogin: false);

  static const values = [starred, hidden, all];

  static FixedView? byKey(String key) {
    for (final view in values) {
      if (view.key == key) return view;
    }
    return null;
  }
}

/// 一页列表请求的完整状态。不可变，改一个字段用 [copyWith]。
class FeedQuery {
  const FeedQuery({
    required this.preset,
    this.search = '',
    this.source,
    this.categories = const [],
    this.sort = FeedSort.newest,
    this.range = FeedRange.auto,
    this.limit = 20,
    this.offset = 0,
  });

  /// 频道 key，或固定视图 key（starred / hidden / all）。
  final String preset;
  final String search;
  final String? source;
  final List<String> categories;
  final FeedSort sort;
  final FeedRange range;
  final int limit;
  final int offset;

  /// 搜索词上限与服务端/网页一致（地址栏传 300 字就截断）。
  static const maxSearchLength = 300;

  FeedQuery copyWith({
    String? preset,
    String? search,
    String? source,
    bool clearSource = false,
    List<String>? categories,
    FeedSort? sort,
    FeedRange? range,
    int? limit,
    int? offset,
  }) {
    return FeedQuery(
      preset: preset ?? this.preset,
      search: search ?? this.search,
      source: clearSource ? null : (source ?? this.source),
      categories: categories ?? this.categories,
      sort: sort ?? this.sort,
      range: range ?? this.range,
      limit: limit ?? this.limit,
      offset: offset ?? this.offset,
    );
  }

  /// 是否带上了「非默认」筛选：用于在筛选按钮上打点。
  bool get hasFilters =>
      search.trim().isNotEmpty ||
      source != null ||
      categories.isNotEmpty ||
      range != FeedRange.auto ||
      sort != FeedSort.newest;

  /// 拼成 GET 参数。键名就是服务端 `c.req.query()` 读的那些。
  ///
  /// [now] 只给测试注入固定时间用：`since` 必须是一个确定的 ISO 串，
  /// 否则每次 build 出来的地址都不同，分页与去重都会失效。
  Map<String, String> toParams({DateTime? now}) {
    final stamp = (now ?? DateTime.now()).toUtc();
    final params = <String, String>{
      'preset': preset,
      'sort': sort.wire,
      'limit': '$limit',
      'offset': '$offset',
    };

    final keyword = search.trim();
    if (keyword.isNotEmpty) {
      params['search'] = keyword.length > maxSearchLength ? keyword.substring(0, maxSearchLength) : keyword;
    }
    if (source != null && source!.isNotEmpty) params['source'] = source!;
    if (categories.isNotEmpty) params['category'] = categories.join(',');

    // 与网页端一致：选了天数的同时给 `since` 与 `maxAgeDays`，
    // 前者直接过滤列表，后者让服务端的「未过期」判定按同一窗口算。
    final days = range.days;
    if (days != null) {
      params['maxAgeDays'] = '$days';
      params['since'] = stamp.subtract(Duration(days: days)).toIso8601String();
    } else if (range == FeedRange.all) {
      // 不限时间：仍然要告诉服务端别用频道的保鲜期，否则「不限」被频道默认值顶掉。
      params['maxAgeDays'] = 'all';
    }

    return params;
  }

  /// 查询串（不含 `?`），空参数不带。
  String toQueryString({DateTime? now}) {
    final encoded = <String, String>{};
    toParams(now: now).forEach((key, value) {
      if (value.isNotEmpty) encoded[key] = value;
    });
    return Uri(queryParameters: encoded).query;
  }
}
