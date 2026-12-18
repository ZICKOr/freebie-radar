import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freebie_radar/auth_links.dart';

void main() {
  test('Auth entry includes app=1 and PKCE challenge: missing either, server will not issue code', () {
    const challenge = 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM';
    expect(
      buildThirdPartyLoginUrl('http://radar.test', 'linuxdo', challenge),
      'http://radar.test/api/auth/linuxdo/login?app=1&challenge=$challenge',
    );
    // Trailing slash must be normalized, no double //api/auth
    expect(
      buildThirdPartyLoginUrl('http://radar.test/', 'github', challenge),
      'http://radar.test/api/auth/github/login?app=1&challenge=$challenge',
    );
  });

  group('PKCE', () {
    test('verifier is 43-char base64url, challenge is its sha256', () {
      final pair = createPkcePair();
      expect(pair.verifier, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
      expect(pair.challenge, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
      // Server validates with same algorithm: base64url(sha256(utf8(verifier))), no padding
      final expected = base64Url.encode(sha256.convert(utf8.encode(pair.verifier)).bytes).replaceAll('=', '');
      expect(pair.challenge, expected);
    });

    test('Each generation is unique (no reuse of same credential pair)', () {
      final a = createPkcePair();
      final b = createPkcePair();
      expect(a.verifier, isNot(b.verifier));
      expect(a.challenge, isNot(b.challenge));
    });

    test('RFC 7636 Appendix B known vector computes correctly (implementation must not invent)', () {
      // verifier: dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk
      // challenge: E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM
      final challenge =
          base64Url.encode(sha256.convert(utf8.encode('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk')).bytes).replaceAll('=', '');
      expect(challenge, 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM');
    });
  });

  group('verifier storage', () {
    test('Take once and it is gone: same verifier cannot be used twice', () async {
      final store = MemoryPkceVerifierStore();
      await store.write('verifier-1');
      expect(await store.take(), 'verifier-1');
      expect(await store.take(), isNull);
    });

    test('New login overwrites old (mid-retry is not an error)', () async {
      final store = MemoryPkceVerifierStore();
      await store.write('first');
      await store.write('second');
      expect(await store.take(), 'second');
    });
  });

  test('Callback parses code / provider', () {
    final callback = parseAuthCallback(
      Uri.parse('radar://auth/callback?code=one-time&provider=linuxdo'),
    );
    expect(callback, isNotNull);
    expect(callback!.hasCode, isTrue);
    expect(callback.code, 'one-time');
    expect(callback.provider, 'linuxdo');
    expect(callback.error, isNull);
  });

  test('Callback parses error: success and failure are mutually exclusive paths', () {
    final callback = parseAuthCallback(Uri.parse('radar://auth/callback?error=login-trust'));
    expect(callback!.hasCode, isFalse);
    expect(callback.error, 'login-trust');
  });

  test('Non-site login callbacks are not treated as login results', () {
    for (final raw in <String>[
      'https://radar.test/api/auth/linuxdo/callback?code=x',
      'radar://other/callback?code=x',
      'radar://auth/something-else?code=x',
      'radar://auth/callback',
    ]) {
      final callback = parseAuthCallback(Uri.parse(raw));
      // First three are not our links, return null; last is our link but no code/error
      if (raw == 'radar://auth/callback') {
        expect(callback.error, isNull);
      } else {
        expect(callback, isNull, reason: '$raw should not be treated as login callback');
      }
    }
  });

  test('Server error anchors translate to readable text, unknown anchors pass through', () {
    expect(describeAuthError('login-trust'), contains('trust level too low'));
    expect(describeAuthError('login-trust', minTrustLevel: 2), contains('level 2'));
    expect(describeAuthError('login-banned'), contains('disabled by the site'));
    expect(describeAuthError('invite-required'), contains('invite-code'));
    expect(describeAuthError('login-app-challenge'), contains('PKCE'));
    expect(describeAuthError('login-failed'), contains('Authorization was not completed'));
    // Unknown anchors must also say which one, for debugging against server code
    expect(describeAuthError('login-weird'), contains('login-weird'));
  });
}