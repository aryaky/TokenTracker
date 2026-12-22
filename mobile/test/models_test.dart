import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:tokentracker_mobile/api.dart';
import 'package:tokentracker_mobile/format.dart';
import 'package:tokentracker_mobile/models.dart';
import 'package:tokentracker_mobile/state.dart';

String makeJwt(Map<String, dynamic> payload) {
  String seg(String s) =>
      base64Url.encode(utf8.encode(s)).replaceAll('=', '');
  return '${seg('{"alg":"HS256","typ":"JWT"}')}.${seg(jsonEncode(payload))}.sig';
}

void main() {
  group('TokenTotals / summary parsing (snake_case, tolerant defaults)', () {
    test('parses full summary payload', () {
      final s = UsageSummary.fromJson(jsonDecode('''
      {
        "from": "2026-11-30", "to": "2026-11-30", "days": 1,
        "totals": {"total_tokens": 123456, "conversation_count": 7,
                    "total_cost_usd": "3.14"},
        "rolling": {
          "last_7d": {"active_days": 5, "totals": {"total_tokens": 999}},
          "last_30d": {"active_days": 20, "totals": {"total_tokens": 4242}}
        }
      }''') as Map<String, dynamic>);
      expect(s.totals.totalTokens, 123456);
      expect(s.totals.totalCostUsd, 3.14);
      expect(s.last7d.activeDays, 5);
      expect(s.last30d.totals.totalTokens, 4242);
    });

    test('missing fields decode to defaults instead of throwing', () {
      final s = UsageSummary.fromJson({'totals': {'total_tokens': '42'}});
      expect(s.totals.totalTokens, 42); // string numbers tolerated
      expect(s.days, 0);
      expect(s.last7d.totals.totalTokens, 0);
    });
  });

  group('heatmap compact expansion (mirrors dashboard heatmap-compact.js)', () {
    test('expands sparse days into dense week grid with level buckets', () {
      final payload = {
        'format': 'compact',
        'from': '2026-11-23',
        'to': '2026-11-30',
        'max_value': 100,
        'active_days': 3,
        'streak_days': 2,
        'model_names': ['gpt', 'claude'],
        'days': [
          ['2026-11-23', 10, [0, 10]],
          ['2026-11-24', 50, [0, 20, 1, 30]],
          ['2026-11-30', 100, [1, 100]],
        ],
      };
      final dense = expandHeatmapCompact(payload);
      final hm = HeatmapData.fromJson(dense);
      expect(hm.weeks.length, 2); // 8 days → two partial weeks
      final flat = [for (final w in hm.weeks) ...w];
      expect(flat.length, 8);
      expect(flat[0]!.totalTokens, 10);
      expect(flat[0]!.level, 1); // 10/100 <= 0.25
      expect(flat[1]!.level, 2); // 50/100 <= 0.5
      expect(flat[7]!.level, 4); // 100/100
      expect(flat[3]!.totalTokens, 0); // gap days render as empty cells
      expect(flat[3]!.level, 0);
      expect(hm.streakDays, 2);
    });

    test('non-compact payload passes through untouched', () {
      final dense = {
        'from': '2026-01-01',
        'weeks': [
          [
            {'day': '2026-01-01', 'total_tokens': 5, 'level': 1},
          ],
        ],
      };
      expect(expandHeatmapCompact(dense), same(dense));
    });
  });

  group('leaderboard parsing', () {
    test('entries + me highlighting', () {
      final d = LeaderboardData.fromJson({
        'entries': [
          {'rank': 1, 'display_name': 'a', 'total_tokens': 10},
          {'rank': 2, 'display_name': 'b', 'total_tokens': 9, 'is_me': true},
        ],
        'me': {'rank': 2, 'display_name': 'b', 'total_tokens': 9},
        'total_entries': 2,
      });
      expect(d.entries.first.isMe, false);
      expect(d.entries.last.isMe, true);
      expect(d.me!.rank, 2);
    });
  });

  group('JWT helpers', () {
    test('isValidJwtShape + userId claim', () {
      final jwt = makeJwt({'sub': 'user-123', 'exp': 9999999999});
      expect(isValidJwtShape(jwt), isTrue);
      expect(isValidJwtShape('garbage'), isFalse);
      expect(isValidJwtShape('a.b'), isFalse);
    });
  });

  group('formatters', () {
    test('formatTokens groups', () {
      expect(formatTokens(999), '999');
      expect(formatTokens(12345), '12.3K');
      expect(formatTokens(2500000), '2.5M');
      expect(formatTokens(3500000000), '3.5B');
    });
    test('big metric font clamps within 22..40 for 360px', () {
      expect(bigMetricFontSize(360, 4), 40);
      expect(bigMetricFontSize(360, 60), 22);
    });
  });

  group('backend URL routing', () {
    test('official backend routes functions to the Cloudflare mirror', () {
      final c = ApiConfig();
      expect(c.functionsUrl('tokentracker-account-summary'),
          'https://api.tokentracker.cc/tokentracker-account-summary');
      expect(c.authUrl('/api/auth/refresh'),
          'https://api.tokentracker.cc/api/auth/refresh');
    });
    test('custom backend keeps /functions/ prefix', () {
      final c = ApiConfig(base: 'https://my.vps:7680/', anonKey: 'k');
      expect(c.functionsUrl('tokentracker-usage-summary'),
          'https://my.vps:7680/functions/tokentracker-usage-summary');
      expect(c.isOfficial, isFalse);
    });
  });

  group('session expiry / refresh chain', () {
    final futureExp =
        (DateTime.now().millisecondsSinceEpoch ~/ 1000) + 3600;
    final expiredExp =
        (DateTime.now().millisecondsSinceEpoch ~/ 1000) - 60;
    final freshJwt = makeJwt({'sub': 'u1', 'exp': futureExp, 'tid': 'fresh'});

    test('expired token triggers refresh; rotated pair persists', () async {
      SharedPreferences.setMockInitialValues({});
      final calls = <String>[];
      final client = MockClient((req) async {
        calls.add('${req.method} ${req.url.path}');
        if (req.url.path == '/tokentracker-account-summary') {
          expect(req.headers['Authorization'], contains(freshJwt));
          // tz contract: offset always sent; IANA tz when the platform plugin
          // is available (absent on the test host → offset-only fallback).
          expect(req.url.queryParameters['tz_offset_minutes'], isNotNull);
          return http.Response('{"totals":{"total_tokens":1}}', 200);
        }
        if (req.url.path == '/api/auth/refresh') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['refresh_token'], 'r0');
          return http.Response(
              jsonEncode({
                'accessToken': freshJwt,
                'refreshToken': 'r1',
              }),
              200);
        }
        return http.Response('not found', 404);
      });
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      // Seed an expired session the same way restoreSession would.
      await api.signInWithTokensForTest(
        makeJwt({'sub': 'u1', 'exp': expiredExp}),
        'r0',
      );
      final summary = await api.fetchSummary(from: '2026-11-30', to: '2026-11-30');
      expect(summary.totals.totalTokens, 1);
      expect(calls, contains('POST /api/auth/refresh'));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('tt.refresh'), 'r1'); // rotated token persisted
    });

    test('rejected refresh clears session and flags authExpired', () async {
      SharedPreferences.setMockInitialValues({});
      final client = MockClient((req) async {
        if (req.url.path == '/api/auth/refresh') {
          return http.Response('{"error":"AUTH_UNAUTHORIZED"}', 401);
        }
        return http.Response('{"totals":{}}', 200);
      });
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      await api.signInWithTokensForTest(
        makeJwt({'sub': 'u1', 'exp': expiredExp}),
        'r0',
      );
      ApiException? thrown;
      try {
        await api.fetchSummary(from: '2026-11-30', to: '2026-11-30');
      } on ApiException catch (e) {
        thrown = e;
      }
      expect(thrown, isNotNull);
      expect(thrown!.authExpired, isTrue);
      expect(api.session, isNull); // signed out → empty-state guidance next
    });

    test('concurrent reads trigger exactly ONE refresh (single-flight)',
        () async {
      SharedPreferences.setMockInitialValues({});
      var refreshCalls = 0;
      final client = MockClient((req) async {
        if (req.url.path == '/api/auth/refresh') {
          refreshCalls++;
          await Future<void>.delayed(const Duration(milliseconds: 50));
          return http.Response(
              jsonEncode({'accessToken': freshJwt, 'refreshToken': 'r1'}), 200);
        }
        return http.Response('{"totals":{"total_tokens":3}}', 200);
      });
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      await api.signInWithTokensForTest(
          makeJwt({'sub': 'u1', 'exp': expiredExp}), 'r0');
      // A tab fires summary + breakdown together on an expired token.
      final results = await Future.wait([
        api.fetchSummary(from: '2026-12-21', to: '2026-12-21'),
        api.fetchModelBreakdown(from: '2026-12-21', to: '2026-12-21'),
      ]);
      expect(results, hasLength(2));
      expect(refreshCalls, 1); // rotation burned once; no false sign-out
      expect(api.session, isNotNull);
    });

    test('stale in-memory refresh (worker rotated it in prefs) retries once',
        () async {
      SharedPreferences.setMockInitialValues({});
      final used = <String>[];
      final client = MockClient((req) async {
        if (req.url.path == '/api/auth/refresh') {
          final rt = (jsonDecode(req.body) as Map)['refresh_token'];
          used.add('$rt');
          // The background worker rotated r0→r1 in prefs; server rejects r0.
          if (rt == 'r0') return http.Response('{"error":"Invalid session"}', 401);
          return http.Response(
              jsonEncode({'accessToken': freshJwt, 'refreshToken': 'r2'}), 200);
        }
        return http.Response('{"totals":{"total_tokens":5}}', 200);
      });
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      await api.signInWithTokensForTest(
          makeJwt({'sub': 'u1', 'exp': expiredExp}), 'r0');
      // Simulate RefreshWorker committing the rotated token to prefs.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('tt.refresh', 'r1');
      final s = await api.fetchSummary(from: '2026-12-22', to: '2026-12-22');
      expect(s.totals.totalTokens, 5);
      expect(used, ['r0', 'r1']); // one retry with the persisted value
      expect(api.session, isNotNull); // no false sign-out
      final after = await SharedPreferences.getInstance();
      expect(after.getString('tt.refresh'), 'r2'); // chain kept alive
    });

    test('worker writes prefs natively: 401 retry must reload past the cache',
        () async {
      // Real-device root cause (RedMagic): RefreshWorker commits the rotated
      // token straight to the SharedPreferences XML, bypassing the plugin —
      // getString() on the cached instance returns the app's OWN stale value,
      // the retry short-circuits and the session is signed out anyway.
      SharedPreferences.setMockInitialValues({});
      final used = <String>[];
      final client = MockClient((req) async {
        if (req.url.path == '/api/auth/refresh') {
          final rt = (jsonDecode(req.body) as Map)['refresh_token'];
          used.add('$rt');
          if (rt == 'r0') return http.Response('{"error":"Invalid session"}', 401);
          return http.Response(
              jsonEncode({'accessToken': freshJwt, 'refreshToken': 'r2'}), 200);
        }
        return http.Response('{"totals":{"total_tokens":5}}', 200);
      });
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      await api.signInWithTokensForTest(
          makeJwt({'sub': 'u1', 'exp': expiredExp}), 'r0');
      // RefreshWorker's native commit(): the store changes, the plugin cache
      // (what the app reads without reload) does NOT.
      await SharedPreferencesStorePlatform.instance
          .setValue('String', 'flutter.tt.refresh', 'r1');
      final s = await api.fetchSummary(from: '2026-12-22', to: '2026-12-22');
      expect(s.totals.totalTokens, 5);
      expect(used, ['r0', 'r1']); // reload() surfaced the worker's rotation
      expect(api.session, isNotNull); // no false sign-out
      final after = await SharedPreferences.getInstance();
      expect(after.getString('tt.refresh'), 'r2'); // chain kept alive
    });

    test('401 from edge with a valid-looking token refreshes once and retries',
        () async {
      SharedPreferences.setMockInitialValues({});
      var summaryCalls = 0;
      final client = MockClient((req) async {
        if (req.url.path == '/tokentracker-account-summary') {
          summaryCalls++;
          if (summaryCalls == 1) return http.Response('denied', 401);
          expect(req.headers['Authorization'], contains(freshJwt));
          return http.Response('{"totals":{"total_tokens":7}}', 200);
        }
        if (req.url.path == '/api/auth/refresh') {
          return http.Response(
              jsonEncode({
                'accessToken': freshJwt,
              }),
              200);
        }
        return http.Response('nf', 404);
      });
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      await api.signInWithTokensForTest(
        makeJwt({'sub': 'u1', 'exp': futureExp}),
        'r0',
      );
      final s = await api.fetchSummary(from: '2026-11-30', to: '2026-11-30');
      expect(s.totals.totalTokens, 7);
      expect(summaryCalls, 2);
    });
  });

  group('offline summary cache + account switching', () {
    final futureExp =
        (DateTime.now().millisecondsSinceEpoch ~/ 1000) + 3600;

    test('fetchSummary caches; loadCachedSummary restores cold start',
        () async {
      SharedPreferences.setMockInitialValues({});
      final client = MockClient((req) async {
        if (req.url.path == '/tokentracker-account-summary') {
          return http.Response('{"totals":{"total_tokens":42},"to":"2026-12-20"}', 200);
        }
        return http.Response('nf', 404);
      });
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      await api.signInWithTokensForTest(
          makeJwt({'sub': 'u1', 'exp': futureExp}), 'r0');
      await api.fetchSummary(from: '2026-12-20', to: '2026-12-20');

      // Fresh client (simulated relaunch): cache restores the snapshot.
      final api2 = TokenTrackerApi(config: ApiConfig(), client: MockClient((_) async => http.Response('nf', 404)));
      final cached = await api2.loadCachedSummary();
      expect(cached, isNotNull);
      expect(cached!.$1.totals.totalTokens, 42);
      expect(cached.$2, greaterThan(0));

      await api2.clearSummaryCache();
      expect(await api2.loadCachedSummary(), isNull);
    });

    test('signOut clears the summary cache', () async {
      SharedPreferences.setMockInitialValues({});
      final client = MockClient((req) async {
        if (req.url.path == '/tokentracker-account-summary') {
          return http.Response('{"totals":{"total_tokens":7}}', 200);
        }
        return http.Response('nf', 404);
      });
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      await api.signInWithTokensForTest(
          makeJwt({'sub': 'u1', 'exp': futureExp}), 'r0');
      await api.fetchSummary(from: '2026-12-20', to: '2026-12-20');
      expect(await api.loadCachedSummary(), isNotNull);
      await api.signOut();
      expect(await api.loadCachedSummary(), isNull);
    });

    test('second account is remembered; switching restores its session',
        () async {
      SharedPreferences.setMockInitialValues({});
      final jwtA = makeJwt({'sub': 'u1', 'email': 'a@x.com', 'exp': futureExp});
      final jwtB = makeJwt({'sub': 'u2', 'email': 'b@x.com', 'exp': futureExp});
      final client = MockClient((_) async => http.Response('nf', 404));
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      await api.signInWithTokensForTest(jwtA, 'r1');
      await api.signInWithTokensForTest(jwtB, 'r2');
      expect(api.rawSavedAccounts.map((a) => a['userId']), containsAll(['u1', 'u2']));

      // u1's entry keeps its token; switching back restores it.
      final api2 = TokenTrackerApi(config: ApiConfig(), client: client);
      expect(await api2.switchAccount('u1'), isTrue);
      expect(api2.session?.userId, 'u1');

      // Unknown account fails cleanly.
      expect(await api2.switchAccount('u9'), isFalse);

      await api2.forgetAccount('u2');
      expect(api2.rawSavedAccounts.map((a) => a['userId']), isNot(contains('u2')));
    });
  });

  oauthTests(makeJwt);
  refreshIntervalTests();
}

// GitHub OAuth PKCE flow tests (server contract mirrors @insforge/sdk).
void oauthTests(String Function(Map<String, dynamic>) makeJwt) {
  group('GitHub OAuth PKCE', () {
    test('verifier is 43-char unpadded base64url; challenge is SHA-256 base64url', () {
      final v = generatePkceVerifier();
      expect(v.length, 43); // 32 bytes → base64 unpadded
      expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(v), isTrue);
      // Fixed vector (cross-checked against node crypto):
      final pkce = PkcePair('x' * 64);
      expect(pkce.challenge, 'fOEAlx9k5wAej-WlGXPs3-HO1Cvv5-6NX9YhlQa1OTw');
    });

    test('beginOAuth requests github authorize URL with redirect + challenge', () async {
      late http.Request seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
            jsonEncode({'authUrl': 'https://github.com/login/oauth/authorize?x=1'}), 200);
      });
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      final url = await api.beginOAuth(PkcePair('x' * 64));
      expect(url, 'https://github.com/login/oauth/authorize?x=1');
      expect(seen.url.path, '/api/auth/oauth/github');
      expect(seen.url.queryParameters['redirect_uri'], 'tokentracker://auth/callback');
      expect(seen.url.queryParameters['code_challenge'],
          'fOEAlx9k5wAej-WlGXPs3-HO1Cvv5-6NX9YhlQa1OTw');
    });

    test('completeOAuth mints a session from the exchange response', () async {
      SharedPreferences.setMockInitialValues({});
      late http.Request seen;
      final accessJwt = makeJwt({'sub': 'gh-user', 'exp': 9999999999});
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
            jsonEncode({'accessToken': accessJwt, 'refreshToken': 'r1'}), 200);
      });
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      await api.completeOAuth('the-code', PkcePair('x' * 64));
      expect(seen.url.path, '/api/auth/oauth/exchange');
      expect(seen.url.queryParameters['client_type'], 'mobile');
      final body = jsonDecode(seen.body) as Map<String, dynamic>;
      expect(body['code'], 'the-code');
      expect(body['code_verifier'], 'x' * 64);
      expect(api.session?.userId, 'gh-user');
      expect(api.session?.refreshToken, 'r1');
    });

    test('completeOAuth rejects invalid code without a session', () async {
      SharedPreferences.setMockInitialValues({});
      final client = MockClient((_) async => http.Response('{"error":"INVALID_INPUT","message":"Invalid or expired code"}', 400));
      final api = TokenTrackerApi(config: ApiConfig(), client: client);
      expect(() => api.completeOAuth('bad', PkcePair('x' * 64)),
          throwsA(isA<ApiException>()));
      expect(api.session, isNull);
    });

    test('deep-link callback code extraction', () {
      expect(extractOAuthCode('tokentracker://auth/callback?insforge_code=abc123'), 'abc123');
      expect(extractOAuthCode('tokentracker://auth/callback?code=fallback'), 'fallback');
      expect(extractOAuthCode('tokentracker://auth/callback?state=x'), isNull);
      expect(extractOAuthCode('not a url'), isNull);
    });
  });
}

// Auto-refresh cadence settings tests.
void refreshIntervalTests() {
  group('auto-refresh interval setting', () {
    test('labels', () {
      expect(refreshIntervalLabel(0), '关闭');
      expect(refreshIntervalLabel(15), '15 分钟');
      expect(refreshIntervalLabel(30), '30 分钟');
      expect(refreshIntervalLabel(60), '1 小时');
      expect(refreshIntervalLabel(240), '4 小时');
    });

    test('default is 30 minutes and 30 is in the choices', () {
      expect(kDefaultRefreshIntervalMinutes, 30);
      expect(kRefreshIntervalsMinutes, contains(30));
    });

    test('setRefreshInterval persists and rejects unknown values', () async {
      SharedPreferences.setMockInitialValues({});
      final c = AppController();
      expect(c.refreshIntervalMinutes, kDefaultRefreshIntervalMinutes);
      await c.setRefreshInterval(60);
      expect(c.refreshIntervalMinutes, 60);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('tt.refresh_interval'), 60);
      await c.setRefreshInterval(7); // not an offered choice
      expect(c.refreshIntervalMinutes, 60);
      c.dispose();
    });
  });
}
