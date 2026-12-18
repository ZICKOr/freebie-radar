import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';
import 'app_config.dart';

/// 第三方登录（LINUX DO / GitHub）的 deep link 契约。
///
/// 服务端 `src/server/auth.ts` 的 `appAuthDeepLink()` 造出这个地址：
///   - 成功 `radar://auth/callback?code=<一次性交接码>&provider=linuxdo|github`
///   - 失败 `radar://auth/callback?error=<login-trust|login-failed|...>`
///
/// 三处必须逐字一致：这里、`android/app/src/main/AndroidManifest.xml` 的 intent-filter、
/// 服务端那个函数。改 scheme 等于让已发布的 App 收不到回调。
const String authCallbackScheme = 'radar';
const String authCallbackHost = 'auth';
const String authCallbackPath = '/callback';

/// 在系统浏览器里打开的授权入口。
///
/// 两个参数都不能省：
///   - `app=1` 让服务端把「这次是 App 发起的」写进签名 state Cookie，
///     回调页据此跳回 deep link 而不是网页锚点；
///   - `challenge` 是 PKCE 的 S256 挑战。`radar://` 这个 scheme 在 Android 上谁都能声明，
///     只有把交接码和「发起登录的那台 App」绑起来，码被别人抢走也换不出会话。
String buildThirdPartyLoginUrl(String baseUrl, String provider, String challenge) {
  final base = AppConfig.normalize(baseUrl);
  return '$base/api/auth/$provider/login?app=1&challenge=$challenge';
}

/// 一对 PKCE 凭据：verifier 留在本地，challenge 发给服务端。
class PkcePair {
  const PkcePair({required this.verifier, required this.challenge});

  final String verifier;
  final String challenge;
}

/// 生成 PKCE 凭据（RFC 7636 的 S256）。
///
/// verifier = 32 字节随机数的 base64url（43 字符，落在 43~128 的要求内），
/// challenge = base64url(sha256(verifier))。服务端按同一算法校验，边长对不上就 401。
PkcePair createPkcePair([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
  final verifier = _base64Url(bytes);
  return PkcePair(verifier: verifier, challenge: _s256(verifier));
}

String _s256(String verifier) => _base64Url(sha256.convert(utf8.encode(verifier)).bytes);

/// base64url 且不带 `=` 填充：服务端按 43 字符定长校验 challenge。
String _base64Url(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

/// PKCE verifier 的存放位置。
///
/// 必须落盘而不是只放内存：系统可能在浏览器授权期间把 App 杀掉，
/// 冷启动靠 deep link 拉起来时还得把 verifier 交回去换会话。
abstract class PkceVerifierStore {
  Future<void> write(String verifier);

  /// 取走并清掉（同一条 verifier 不会用第二次）。
  Future<String?> take();
}

/// 测试与降级用。
class MemoryPkceVerifierStore implements PkceVerifierStore {
  String? _value;

  @override
  Future<void> write(String verifier) async => _value = verifier;

  @override
  Future<String?> take() async {
    final value = _value;
    _value = null;
    return value;
  }
}

/// 走 `flutter_secure_storage`，和会话 cookie 同一层保护（Android Keystore 包钥 + AES-GCM）。
class SecurePkceVerifierStore implements PkceVerifierStore {
  SecurePkceVerifierStore({KeyValueStoreLike? store, this.key = 'pkce_verifier'})
      : _store = store ?? const _SecureStore();

  final KeyValueStoreLike _store;
  final String key;

  @override
  Future<void> write(String verifier) => _store.write(key, verifier);

  @override
  Future<String?> take() async {
    final value = await _store.get(key);
    if (value != null) await _store.write(key, null);
    return value;
  }
}

/// 只用到 get/write 两个动作，不把整个 storage.dart 拖进来。
abstract class KeyValueStoreLike {
  Future<String?> get(String key);

  Future<void> write(String key, String? value);
}

class _SecureStore implements KeyValueStoreLike {
  const _SecureStore();

  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> get(String key) async {
    try {
      return await _storage.read(key: key);
    } on Object {
      return null;
    }
  }

  @override
  Future<void> write(String key, String? value) async {
    try {
      if (value == null) {
        await _storage.delete(key: key);
      } else {
        await _storage.write(key: key, value: value);
      }
    } on Object {
      // 存不进去不该让登录崩掉：这次还能用，重启后重新登录即可
    }
  }
}

/// 回调地址的解析结果：要么带 code（成功），要么带 error（失败）。
class AuthCallback {
  const AuthCallback({this.code, this.error, this.provider});

  final String? code;
  final String? error;
  final String? provider;

  bool get hasCode => code != null && code!.isNotEmpty;
}

/// 不是本站的登录回调就返回 null。
///
/// App 注册了 `radar://` 这个 scheme，别的链接也可能打进来，不能见链接就当登录结果。
AuthCallback? parseAuthCallback(Uri uri) {
  if (uri.scheme != authCallbackScheme) return null;
  if (uri.host != authCallbackHost) return null;
  if (uri.path != authCallbackPath) return null;
  final code = uri.queryParameters['code'];
  final error = uri.queryParameters['error'];
  return AuthCallback(
    code: code == null || code.isEmpty ? null : code,
    error: error == null || error.isEmpty ? null : error,
    provider: uri.queryParameters['provider'],
  );
}

/// 服务端回调页给的错误锚点 → 用户能看懂的话。
///
/// 这些锚点是 `src/server/auth.ts` 里 `frontendRedirect` / `loginFailure` 传的那几个字符串；
/// 客户端只做翻译，不猜原因（信任等级、名额、封禁都只有服务端知道）。
String describeAuthError(String error, {int minTrustLevel = 0}) {
  switch (error) {
    case 'login-trust':
      return minTrustLevel > 0
          ? 'LINUX DO trust level too low: this site requires level $minTrustLevel or higher.'
          : 'LINUX DO trust level too low; this site rejected this login.';
    case 'login-inactive':
      return 'LINUX DO account is not activated; cannot log in.';
    case 'login-silenced':
      return 'LINUX DO account is muted; cannot log in.';
    case 'login-banned':
      return 'This account has been disabled by the site; contact the site admin.';
    case 'login-disabled':
      return 'The site has login disabled right now.';
    case 'login-unconfigured':
      return 'The site has not configured this login method; use username/password instead.';
    case 'login-app-challenge':
      return 'Client/server login protocol mismatch (missing PKCE challenge); upgrade the app and retry.';
    case 'login-state-mismatch':
      return 'Authorization state check failed (two auth windows may have opened); log in again.';
    case 'register-closed':
      return 'The site has stopped new user registration; log in with an existing account.';
    case 'quota-full':
      return 'The site registration quota is full; wait for the admin to add slots, or use an existing account.';
    case 'invite-required':
      return 'This site requires invite-code registration: finish registering on the website first, then log in here.';
    case 'invite-invalid':
      return 'Invite code is invalid or already used: finish registering on the website first, then log in here.';
    case 'login-failed':
      return 'Authorization was not completed (you may have cancelled in the browser, or the callback URL did not match).';
    default:
      return 'Login was not completed: $error';
  }
}

/// deep link 的来源。抽成接口是为了 widget 测试能喂假链接、不碰平台通道。
abstract class AuthLinkSource {
  /// 取走并清空待处理的回调地址（同一条链接不会被处理两次）。
  Future<Uri?> takePending();
}

/// Android 侧由 `MainActivity` 记下 `radar://auth/...`，Dart 这边取一次清一次。
///
/// 刻意不引 `app_links` / `uni_links` 插件：只需要「取一次回调」这一个动作，
/// 而本机的 Gradle/AGP 工具链对插件升级很敏感（见 app/README.md 的构建环境注意）。
class PlatformAuthLinkSource implements AuthLinkSource {
  const PlatformAuthLinkSource();

  static const MethodChannel _channel = MethodChannel('top.zichuanlan.radar/auth_links');

  @override
  Future<Uri?> takePending() async {
    try {
      final raw = await _channel.invokeMethod<String>('takePendingLink');
      if (raw == null || raw.isEmpty) return null;
      return Uri.tryParse(raw);
    } on MissingPluginException {
      // 非 Android 平台或测试环境没有这个通道：当作没有回调
      return null;
    } on PlatformException catch (error) {
      throw ApiFailure('Failed to read login callback: ${error.message ?? error.code}');
    }
  }
}
