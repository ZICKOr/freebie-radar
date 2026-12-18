import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freebie_radar/auth_links.dart';

void main() {
  test('授权入口带 app=1 与 PKCE challenge：缺一个服务端都不会发码', () {
    const challenge = 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM';
    expect(
      buildThirdPartyLoginUrl('http://radar.test', 'linuxdo', challenge),
      'http://radar.test/api/auth/linuxdo/login?app=1&challenge=$challenge',
    );
    // 尾斜杠要被 normalize 掉，别拼出 //api/auth
    expect(
      buildThirdPartyLoginUrl('http://radar.test/', 'github', challenge),
      'http://radar.test/api/auth/github/login?app=1&challenge=$challenge',
    );
  });

  group('PKCE', () {
    test('verifier 是 43 字符 base64url，challenge 是它的 sha256', () {
      final pair = createPkcePair();
      expect(pair.verifier, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
      expect(pair.challenge, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
      // 服务端用同一算法校验：base64url(sha256(utf8(verifier)))，不带填充
      final expected = base64Url.encode(sha256.convert(utf8.encode(pair.verifier)).bytes).replaceAll('=', '');
      expect(pair.challenge, expected);
    });

    test('每次生成都不一样（不会把同一对凭据重复用）', () {
      final a = createPkcePair();
      final b = createPkcePair();
      expect(a.verifier, isNot(b.verifier));
      expect(a.challenge, isNot(b.challenge));
    });

    test('RFC 7636 附录 B 的已知向量算得对（实现不能自己编）', () {
      // verifier: dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk
      // challenge: E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM
      final challenge =
          base64Url.encode(sha256.convert(utf8.encode('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk')).bytes).replaceAll('=', '');
      expect(challenge, 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM');
    });
  });

  group('verifier 存储', () {
    test('取一次就没了：同一条 verifier 不会被用两次', () async {
      final store = MemoryPkceVerifierStore();
      await store.write('verifier-1');
      expect(await store.take(), 'verifier-1');
      expect(await store.take(), isNull);
    });

    test('新的登录会覆盖旧的（用户中途重试不算错）', () async {
      final store = MemoryPkceVerifierStore();
      await store.write('first');
      await store.write('second');
      expect(await store.take(), 'second');
    });
  });

  test('回调解出 code / provider', () {
    final callback = parseAuthCallback(
      Uri.parse('radar://auth/callback?code=one-time&provider=linuxdo'),
    );
    expect(callback, isNotNull);
    expect(callback!.hasCode, isTrue);
    expect(callback.code, 'one-time');
    expect(callback.provider, 'linuxdo');
    expect(callback.error, isNull);
  });

  test('回调解出 error：成功与失败是互斥的两条路', () {
    final callback = parseAuthCallback(Uri.parse('radar://auth/callback?error=login-trust'));
    expect(callback!.hasCode, isFalse);
    expect(callback.error, 'login-trust');
  });

  test('不是本站的登录回调就不当登录结果', () {
    for (final raw in <String>[
      'https://radar.test/api/auth/linuxdo/callback?code=x',
      'radar://other/callback?code=x',
      'radar://auth/something-else?code=x',
      'radar://auth/callback',
    ]) {
      final callback = parseAuthCallback(Uri.parse(raw));
      // 前三个不是我们的链接，直接 null；最后一个是我们的链接但没有 code/error
      if (raw == 'radar://auth/callback') {
        expect(callback, isNotNull);
        expect(callback!.hasCode, isFalse);
        expect(callback.error, isNull);
      } else {
        expect(callback, isNull, reason: '$raw 不该被当成登录回调');
      }
    }
  });

  test('服务端错误锚点翻译成能看懂的话，未知锚点原文带出来', () {
    expect(describeAuthError('login-trust'), contains('信任等级不够'));
    expect(describeAuthError('login-trust', minTrustLevel: 2), contains('2 级'));
    expect(describeAuthError('login-banned'), contains('停用'));
    expect(describeAuthError('invite-required'), contains('邀请码'));
    expect(describeAuthError('login-app-challenge'), contains('PKCE'));
    expect(describeAuthError('login-failed'), contains('授权没有完成'));
    // 没见过的锚点也要说清是哪个，方便对着服务端代码查
    expect(describeAuthError('login-weird'), contains('login-weird'));
  });
}
