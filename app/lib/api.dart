import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'app_config.dart';
import 'feed_query.dart';
import 'models.dart';

/// API failure.
///
/// [message] is the raw error shown to the user; no "please retry" fallback
/// wording, so diagnostics can tell apart connect failure, 401, and non-JSON response.
class ApiFailure implements Exception {
  const ApiFailure(this.message, {this.status, this.needLogin = false, this.uri, this.code});

  final String message;
  final int? status;

  /// Server explicitly says "login required" (`{error, needLogin:true}` or 401).
  final bool needLogin;

  /// Machine-readable code from the server error body (e.g. `channel_locked`); if present, use it instead of guessing.
  final String? code;
  final Uri? uri;

  @override
  String toString() => message;
}

/// Persistence location for the session cookie.
///
/// Only stores the opaque `radar_session` session ID, **never passwords**;
/// the implementation lives in secure storage (see [SecureKeyValueStore] in storage.dart).
abstract class SessionCookieStore {
  Future<String?> read();

  Future<void> write(String? sessionId);
}

/// For tests and fallback: memory only, gone when the process exits.
class MemorySessionCookieStore implements SessionCookieStore {
  MemorySessionCookieStore([this._value]);

  String? _value;

  @override
  Future<String?> read() async => _value;

  @override
  Future<void> write(String? sessionId) async => _value = sessionId;
}

/// The few endpoints the app needs. Abstracted so widget tests can inject fake data without touching the network.
abstract class RadarApi {
  String get baseUrl;

  /// Site shape, login toggle, current identity.
  Future<SiteBootstrap> bootstrap();

  /// Display names for categories / shapes / obtain methods plus runtime channel config.
  Future<Taxonomy> taxonomy();

  Future<ItemPage> items(FeedQuery query);

  Future<RadarItem> item(int id);

  /// Dropdown options for source filtering (public endpoint).
  Future<List<SourceOption>> sources();

  /// Username/password login. [password] appears only in this one request, never persisted.
  Future<AppUser> login(String username, String password);

  /// Final step of third-party login (LINUX DO / GitHub): exchange the one-time handoff code from the deep link for a session.
  ///
  /// [verifier] is the PKCE verifier generated when login started: the server only honors callers
  /// that "can present the verifier and its hash matches the challenge", so even if a `radar://` link is grabbed by another app, no session can be minted.
  Future<AppUser> completeThirdPartyLogin(String code, String verifier);

  Future<void> logout();

  /// Write personal state: star / read / hidden.
  Future<ItemState> patchState(int id, {bool? starred, bool? read, bool? hidden});

  /// Personal push config (App channel). Server returns 401 (`needLogin`) when logged out.
  Future<MyPushConfig> getMyPush();

  /// Patch personal push config.
  ///
  /// `settings` in the response is the **actual stored value** (clamped thresholds and the five overrides are authoritative);
  /// `adopted` says whether this request actually copied rules from the site-wide set — UI must refill from the response, not from the submitted draft.
  Future<MyPushConfig> patchMyPush(Map<String, dynamic> patch);

  /// Dry-run how many items match under the current settings; [limit] is clamped server-side to 1..12.
  Future<PushPreview> previewMyPush({int limit = 12});
}


/// The real HTTP implementation.
///
/// The session is the `radar_session` cookie (server `auth.ts` `createSession`);
/// cookie headers are sent here manually: dart:io's `Cookie` filters by the `Secure`
/// attribute, and local debugging is plain http, so it is not relied upon.
class HttpRadarApi implements RadarApi {
  HttpRadarApi({
    required String baseUrl,
    required this.session,
    this.timeout = const Duration(seconds: 15),
  }) : _baseUrl = AppConfig.normalize(baseUrl);

  static const sessionCookieName = 'radar_session';

  final SessionCookieStore session;
  final Duration timeout;
  final String _baseUrl;
  String? _sessionId;
  bool _sessionLoaded = false;

  @override
  String get baseUrl => _baseUrl;

  @override
  Future<SiteBootstrap> bootstrap() async {
    return SiteBootstrap.fromJson(await _json('GET', '/api/site/bootstrap'));
  }

  @override
  Future<Taxonomy> taxonomy() async {
    return Taxonomy.fromJson(await _json('GET', '/api/taxonomy'));
  }

  @override
  Future<ItemPage> items(FeedQuery query) async {
    final decoded = await _json('GET', '/api/items', query: query.toParams());
    try {
      return ItemPage.fromJson(decoded);
    } on FormatException catch (error) {
      throw ApiFailure('Bad response format: ${error.message}\n$_lastUri');
    }
  }

  @override
  Future<RadarItem> item(int id) async {
    return RadarItem.fromJson(await _json('GET', '/api/items/$id'));
  }

  @override
  Future<List<SourceOption>> sources() async {
    final decoded = await _json('GET', '/api/sources');
    final list = decoded['sources'];
    if (list is! List) throw ApiFailure('Response has no sources array\n$_lastUri');
    return list
        .whereType<Map<String, dynamic>>()
        .map(SourceOption.fromJson)
        .where((source) => source.id.isNotEmpty)
        .toList(growable: false);
  }

  @override
  Future<AppUser> login(String username, String password) async {
    final decoded = await _json(
      'POST',
      '/api/auth/password/login',
      body: {'username': username, 'password': password},
    );
    final user = decoded['user'];
    if (user is! Map<String, dynamic>) {
      throw ApiFailure('Login response has no user\n$_lastUri');
    }
    return AppUser.fromJson(user);
  }

  @override
  Future<AppUser> completeThirdPartyLogin(String code, String verifier) async {
    final decoded = await _json(
      'POST',
      '/api/auth/app/exchange',
      body: {'code': code, 'verifier': verifier},
    );
    final user = decoded['user'];
    if (user is! Map<String, dynamic>) {
      throw ApiFailure('Login response has no user\n$_lastUri');
    }
    return AppUser.fromJson(user);
  }

  @override
  Future<void> logout() async {
    try {
      await _json('POST', '/api/auth/logout');
    } finally {
      // The server clears the cookie on the way; drop the local session even on network errors, otherwise requests keep using the stale ID.
      await _applySession(null);
    }
  }

  @override
  Future<ItemState> patchState(int id, {bool? starred, bool? read, bool? hidden}) async {
    final body = <String, Object?>{};
    if (starred != null) body['starred'] = starred;
    if (read != null) body['read'] = read;
    if (hidden != null) body['status'] = hidden ? 'ignored' : 'active';
    if (body.isEmpty) throw const ApiFailure('No state to update');
    final decoded = await _json('PATCH', '/api/me/items/$id', body: body);
    return ItemState.fromJson(decoded);
  }


  @override
  Future<MyPushConfig> getMyPush() async {
    return MyPushConfig.fromJson(await _json('GET', '/api/me/push'));
  }

  @override
  Future<MyPushConfig> patchMyPush(Map<String, dynamic> patch) async {
    if (patch.isEmpty) throw const ApiFailure('No push settings to update');
    return MyPushConfig.fromJson(await _json('PATCH', '/api/me/push', body: patch));
  }

  @override
  Future<PushPreview> previewMyPush({int limit = 12}) async {
    return PushPreview.fromJson(
      await _json('GET', '/api/me/push/preview', query: {'limit': '$limit'}),
    );
  }
  Uri? _lastUri;

  Future<Map<String, dynamic>> _json(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
  }) async {
    final base = AppConfig.normalize(_baseUrl);
    final uri = Uri.parse('$base$path').replace(
      queryParameters: query == null || query.isEmpty ? null : query,
    );
    _lastUri = uri;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);

    try {
      final sessionId = await _loadSessionId();
      final request = await client.openUrl(method, uri);
      // Do not follow redirects: a 302 from the API usually means a reverse proxy or login wall rewrote it to another page;
      // following would parse HTML as JSON and lose all error info. Report the 3xx as-is.
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (sessionId != null) {
        request.headers.set(HttpHeaders.cookieHeader, '$sessionCookieName=$sessionId');
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.add(utf8.encode(jsonEncode(body)));
      }

      final response = await request.close().timeout(timeout);
      await _captureSession(response);

      final text = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ApiFailure(
          _describeFailure(response.statusCode, response.reasonPhrase, uri, text),
          status: response.statusCode,
          needLogin: response.statusCode == 401 || _bodySaysNeedLogin(text),
          code: _errorCode(text),
          uri: uri,
        );
      }
      if (text.trim().isEmpty) return const <String, dynamic>{};

      final Object? decoded;
      try {
        decoded = jsonDecode(text);
      } on FormatException catch (error) {
        throw ApiFailure('Response is not valid JSON\n$uri\n\n${error.message}\n\n${snippet(text)}', uri: uri);
      }
      if (decoded is! Map<String, dynamic>) {
        throw ApiFailure('Response is not a JSON object\n$uri\n\n${snippet(text)}', uri: uri);
      }
      return decoded;
    } on ApiFailure {
      rethrow;
    } on SocketException catch (error) {
      final reason = error.osError == null ? error.message : '${error.message} (${error.osError!.message})';
      throw ApiFailure('Cannot connect to $uri\n$reason', uri: uri);
    } on TimeoutException {
      throw ApiFailure('Request timed out: $uri', uri: uri);
    } on HandshakeException catch (error) {
      throw ApiFailure('TLS handshake failed: $uri\n$error', uri: uri);
    } finally {
      client.close(force: true);
    }
  }

  /// The server error body is `{error: "...", needLogin?: true}`; surface the raw `error` text.
  String _describeFailure(int status, String? reason, Uri uri, String body) {
    final message = _errorMessage(body);
    final head = 'HTTP $status ${reason ?? ''}'.trimRight();
    return message == null ? '$head\n$uri\n\n${snippet(body)}' : '$head\n$uri\n\n$message';
  }

  String? _errorMessage(String body) {
    final text = body.trim();
    if (!text.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map && decoded['error'] is String) {
        final error = (decoded['error'] as String).trim();
        return error.isEmpty ? null : error;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  /// Machine-readable `code` in the server error body (e.g. `channel_locked`); if present, use it instead of guessing.
  String? _errorCode(String body) {
    final text = body.trim();
    if (!text.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map && decoded['code'] is String) {
        final code = (decoded['code'] as String).trim();
        return code.isEmpty ? null : code;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  bool _bodySaysNeedLogin(String body) {
    if (!body.contains('needLogin')) return false;
    return true;
  }

  Future<String?> _loadSessionId() async {
    if (!_sessionLoaded) {
      _sessionId = await session.read();
      _sessionLoaded = true;
    }
    return _sessionId;
  }

  /// Extract the session ID from `set-cookie`: remember it on successful login, clear it on logout (Max-Age=0).
  Future<void> _captureSession(HttpClientResponse response) async {
    final raw = response.headers[HttpHeaders.setCookieHeader];
    if (raw == null) return;
    for (final header in raw) {
      final first = header.split(';').first.trim();
      final eq = first.indexOf('=');
      if (eq <= 0) continue;
      if (first.substring(0, eq).trim() != sessionCookieName) continue;
      final value = first.substring(eq + 1).trim();
      final expired = header.toLowerCase().contains('max-age=0');
      if (value.isEmpty || expired) {
        if (_sessionId != null) await _applySession(null);
        return;
      }
      if (value == _sessionId) return;
      await _applySession(value);
      return;
    }
  }

  Future<void> _applySession(String? sessionId) async {
    _sessionId = sessionId;
    _sessionLoaded = true;
    await session.write(sessionId);
  }
}

/// Paste a small slice of the raw response body into error states — enough to locate the issue without flooding the screen.
String snippet(String body) {
  final text = body.trim();
  if (text.isEmpty) return '(empty response body)';
  return text.length <= 300 ? text : '${text.substring(0, 300)}…';
}
