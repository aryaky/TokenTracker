import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Backend layout shared with dashboard/CLI (see dashboard/src/lib/function-url.ts
/// and insforge-deployment-config.mjs): since v1.5.29 the official account /
/// leaderboard reads are served by the Cloudflare mirror, which also relays
/// `/api/auth/*` — one origin for everything. The legacy InsForge instance +
/// functions origin are kept only as a fallback for old deployments.
/// Custom/self-hosted deployments serve functions under `<base>/functions/<slug>`.
const String kOfficialApiBase = 'https://api.tokentracker.cc';
const String kOfficialFunctionsBase = 'https://api.tokentracker.cc';
const String kLegacyInsforgeBase = 'https://srctyff5.us-east.insforge.app';
const String kLegacyInsforgeFunctionsBase = 'https://srctyff5.function2.insforge.app';

/// Public anon key shipped in the web bundle (insforge-config.ts) — safe to
/// ship in clients; it is a role=anon JWT.
const String kOfficialAnonKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3OC0xMjM0LTU2NzgtOTBhYi1jZGVmMTIzNDU2NzgiLCJlbWFpbCI6ImFub25AaW5zZm9yZ2UuY29tIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODExNDU5NDd9.T0auta_IrVIh0uXW1bob5QSnzvsnJmN28r5XkSGEuQY';

/// usage-* → cross-device account-* mirror slugs (api.ts USAGE_TO_ACCOUNT_SLUG).
const Map<String, String> kUsageToAccountSlug = {
  'tokentracker-usage-summary': 'tokentracker-account-summary',
  'tokentracker-usage-daily': 'tokentracker-account-daily',
  'tokentracker-usage-monthly': 'tokentracker-account-monthly',
  'tokentracker-usage-heatmap': 'tokentracker-account-heatmap',
  'tokentracker-usage-model-breakdown': 'tokentracker-account-model-breakdown',
};

/// HTTP timeouts shared by every request the client makes.
const Duration kHttpTimeout = Duration(seconds: 20);

/// Retries for transient read failures (timeouts / transport errors / 5xx):
/// two extra attempts with short exponential backoff. Auth flows are NOT
/// retried here — refreshing a rotated refresh token twice can burn it.
int get kReadRetryMax => 2;

Duration readRetryDelay(int attempt) =>
    Duration(milliseconds: 500 * (1 << (attempt - 1)));

class ApiException implements Exception {
  ApiException(this.message, {this.statusCode, this.authExpired = false});
  final String message;
  final int? statusCode;

  /// Set when the request 401'd even after a refresh attempt: the session is
  /// dead and the UI must route the user back to sign-in.
  final bool authExpired;
  bool get isUnauthorized => statusCode == 401;
  @override
  String toString() => message;
}

class AuthTokens {
  const AuthTokens({required this.accessToken, this.refreshToken, this.userId});
  final String accessToken;
  final String? refreshToken;
  final String? userId;
}

String? _jwtClaim(String token, String claim) {
  try {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    var payload = parts[1].replaceAll('-', '+').replaceAll('_', '/');
    final pad = (4 - payload.length % 4) % 4;
    if (pad > 0) payload = payload + '=' * pad;
    final map = jsonDecode(utf8.decode(base64Decode(payload))) as Map<String, dynamic>;
    final v = map[claim];
    return v == null ? null : '$v';
  } catch (_) {
    return null;
  }
}

int? _jwtExpMs(String token) {
  final exp = _jwtClaim(token, 'exp');
  final secs = exp == null ? null : int.tryParse(exp);
  return secs == null ? null : secs * 1000;
}

bool isLikelyExpiredAccessToken(String token, {int skewMs = 30000}) {
  final expMs = _jwtExpMs(token);
  if (expMs == null) return false;
  return expMs <= DateTime.now().millisecondsSinceEpoch + skewMs;
}

bool isValidJwtShape(String token) {
  final parts = token.split('.');
  if (parts.length != 3) return false;
  final seg = RegExp(r'^[A-Za-z0-9_-]+$');
  if (!parts.take(2).every(seg.hasMatch)) return false;
  return _jwtClaim(token, 'sub') != null || _jwtClaim(token, 'email') != null;
}

/// PKCE pair for the InsForge OAuth flow (same shape as the SDK's
/// generateCodeVerifier/generateCodeChallenge in @insforge/sdk: 32 random
/// bytes → unpadded base64url verifier; SHA-256(verifier) → base64url).
class PkcePair {
  PkcePair(this.verifier) : challenge = base64UrlEncode(sha256.convert(utf8.encode(verifier)).bytes).replaceAll('=', '');
  final String verifier;
  final String challenge;
}

/// Pulls the insforge auth code out of the tokentracker://auth/callback
/// deep link (NativeAuthCallbackPage.jsx relay uses `insforge_code`).
String? extractOAuthCode(String callbackUrl) {
  try {
    final q = Uri.parse(callbackUrl).queryParameters;
    final code = q['insforge_code'] ?? q['code'];
    return (code == null || code.isEmpty) ? null : code;
  } catch (_) {
    return null;
  }
}

String generatePkceVerifier([Random? rng]) {
  final r = rng ?? Random.secure();
  final bytes = List<int>.generate(32, (_) => r.nextInt(256));
  return base64UrlEncode(bytes).replaceAll('=', '');
}

class ApiConfig {
  ApiConfig({this.base = kOfficialApiBase, this.anonKey = kOfficialAnonKey});
  final String base;
  final String anonKey;
  bool get isOfficial =>
      base.replaceAll(RegExp(r'/+$'), '') == kOfficialApiBase;

  String functionsUrl(String slug) {
    final root = base.replaceAll(RegExp(r'/+$'), '');
    return isOfficial ? '$kOfficialFunctionsBase/$slug' : '$root/functions/$slug';
  }

  String authUrl(String path) =>
      '${base.replaceAll(RegExp(r'/+$'), '')}$path';
}

class TokenTrackerApi {
  TokenTrackerApi({required this.config, http.Client? client})
      : _client = client ?? http.Client();

  final ApiConfig config;
  final http.Client _client;

  AuthTokens? _session;
  AuthTokens? get session => _session;

  static const _kAccess = 'tt.access';
  static const _kRefresh = 'tt.refresh';
  static const _kAccounts = 'tt.accounts';

  /// All accounts remembered on this device (includes the current one).
  List<Map<String, dynamic>> get rawSavedAccounts => _savedAccounts;

  List<Map<String, dynamic>> _savedAccounts = const [];

  Future<void> _loadSavedAccounts(SharedPreferences prefs) async {
    final raw = prefs.getString(_kAccounts);
    if (raw == null || raw.isEmpty) return;
    try {
      final list = jsonDecode(raw) as List;
      _savedAccounts = [
        for (final e in list)
          if (e is Map<String, dynamic> && e['userId'] is String) e,
      ];
    } catch (_) {}
  }

  Future<void> _persistSavedAccounts(SharedPreferences prefs) async {
    await prefs.setString(_kAccounts, jsonEncode(_savedAccounts));
  }

  /// Upserts the current session into the saved-accounts list, replacing the
  /// stale entry for the same user (tokens rotate, emails may not).
  Future<void> _rememberAccount() async {
    final s = _session;
    if (s == null || s.userId == null) return;
    final prefs = await SharedPreferences.getInstance();
    await _loadSavedAccounts(prefs);
    _savedAccounts = [
      for (final a in _savedAccounts)
        if (a['userId'] != s.userId) a,
      {
        'userId': s.userId,
        'email': _jwtClaim(s.accessToken, 'email'),
        'accessToken': s.accessToken,
        'refreshToken': s.refreshToken,
      },
    ];
    await _persistSavedAccounts(prefs);
  }

  /// Switch to another saved account without re-authenticating. Returns false
  /// when the stored session is gone or unusable even after a refresh attempt.
  Future<bool> switchAccount(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    await _loadSavedAccounts(prefs);
    final entry = _savedAccounts.cast<Map<String, dynamic>?>()
        .firstWhere((a) => a?['userId'] == userId, orElse: () => null);
    if (entry == null) return false;
    final access = entry['accessToken'];
    if (access is! String || !isValidJwtShape(access)) return false;
    _session = AuthTokens(
      accessToken: access,
      refreshToken: entry['refreshToken'] is String ? entry['refreshToken'] as String : null,
      userId: userId,
    );
    await _persist();
    await clearSummaryCache(); // old account's snapshot must not leak across
    try {
      await getAccessToken(); // refresh if expired; throws authExpired if dead
    } on ApiException {
      return false;
    }
    await _rememberAccount();
    return true;
  }

  Future<void> forgetAccount(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    await _loadSavedAccounts(prefs);
    _savedAccounts = [
      for (final a in _savedAccounts)
        if (a['userId'] != userId) a,
    ];
    await _persistSavedAccounts(prefs);
  }

  Future<void> restoreSession() async {
    final prefs = await SharedPreferences.getInstance();
    await _loadSavedAccounts(prefs);
    final access = prefs.getString(_kAccess);
    if (access == null || access.isEmpty) return;
    final refresh = prefs.getString(_kRefresh);
    // An expired-but-well-formed token is still restorable: getAccessToken()
    // refreshes it on demand.
    if (!isValidJwtShape(access)) return;
    _session = AuthTokens(
      accessToken: access,
      refreshToken: refresh,
      userId: _jwtClaim(access, 'sub'),
    );
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    final s = _session;
    if (s == null) {
      await prefs.remove(_kAccess);
      await prefs.remove(_kRefresh);
      return;
    }
    await prefs.setString(_kAccess, s.accessToken);
    if (s.refreshToken != null) {
      await prefs.setString(_kRefresh, s.refreshToken!);
    }
    // Keep the saved-accounts list in sync with every session write
    // (sign-in, refresh rotation, account switch).
    await _rememberAccount();
  }

  Future<void> signIn(String email, String password) async {
    final res = await _client.post(
      Uri.parse(config.authUrl('/api/auth/sessions?client_type=mobile')),
      headers: _baseHeaders(includeContentType: true),
      body: jsonEncode({'email': email.trim(), 'password': password}),
    ).timeout(kHttpTimeout);
    if (res.statusCode == 401) {
      throw ApiException('邮箱或密码不正确', statusCode: 401);
    }
    if (res.statusCode < 200 || res.statusCode > 299) {
      throw ApiException('登录失败（HTTP ${res.statusCode}）',
          statusCode: res.statusCode);
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final access = _pickStr(data, 'accessToken') ??
        _pickStr(data, 'access_token') ??
        _pickNested(data, 'accessToken') ??
        _pickNested(data, 'access_token');
    if (access == null || !isValidJwtShape(access)) {
      throw ApiException('登录响应中没有有效的访问令牌');
    }
    final refresh = _pickStr(data, 'refreshToken') ??
        _pickStr(data, 'refresh_token') ??
        _pickNested(data, 'refreshToken') ??
        _pickNested(data, 'refresh_token');
    _session = AuthTokens(
      accessToken: access,
      refreshToken: refresh,
      userId: _jwtClaim(access, 'sub'),
    );
    await _persist();
  }

  Future<void> signOut() async {
    _session = null;
    await _persist();
    await clearSummaryCache();
  }

  // --- GitHub OAuth (same server flow as dashboard/桌面: GET
  // /api/auth/oauth/github → GitHub authUrl; the browser/app relays back to
  // tokentracker://auth/callback?insforge_code=…; POST /api/auth/oauth/
  // exchange with the PKCE verifier mints the session — mirrors
  // @insforge/sdk signInWithOAuth/exchangeOAuthCode and
  // InsforgeAuthContext.signInWithOAuth redirectTo "tokentracker://auth/callback").

  /// Returns the GitHub authorization URL for [pkce] (verifier kept client-side).
  Future<String> beginOAuth(PkcePair pkce) async {
    final uri = Uri.parse(config.authUrl('/api/auth/oauth/github')).replace(
      queryParameters: {
        'redirect_uri': 'tokentracker://auth/callback',
        'code_challenge': pkce.challenge,
      },
    );
    final res = await _client.get(uri, headers: _baseHeaders()).timeout(kHttpTimeout);
    if (res.statusCode < 200 || res.statusCode > 299) {
      throw ApiException('发起 GitHub 登录失败（HTTP ${res.statusCode}）',
          statusCode: res.statusCode);
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final url = data['authUrl'];
    if (url is! String || url.isEmpty) {
      throw ApiException('发起 GitHub 登录失败：响应缺少 authUrl');
    }
    return url;
  }

  /// Exchanges the insforge_code from the deep-link callback for a session.
  Future<void> completeOAuth(String code, PkcePair pkce) async {
    final res = await _client.post(
      Uri.parse(config.authUrl('/api/auth/oauth/exchange?client_type=mobile')),
      headers: _baseHeaders(includeContentType: true),
      body: jsonEncode({'code': code, 'code_verifier': pkce.verifier}),
    ).timeout(kHttpTimeout);
    if (res.statusCode < 200 || res.statusCode > 299) {
      throw ApiException('GitHub 登录确认失败（HTTP ${res.statusCode}），请重试',
          statusCode: res.statusCode);
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final access = _pickStr(data, 'accessToken') ??
        _pickStr(data, 'access_token') ??
        _pickNested(data, 'accessToken') ??
        _pickNested(data, 'access_token');
    if (access == null || !isValidJwtShape(access)) {
      throw ApiException('GitHub 登录响应中没有有效的访问令牌');
    }
    final refresh = _pickStr(data, 'refreshToken') ??
        _pickStr(data, 'refresh_token') ??
        _pickNested(data, 'refreshToken') ??
        _pickNested(data, 'refresh_token');
    _session = AuthTokens(
      accessToken: access,
      refreshToken: refresh,
      userId: _jwtClaim(access, 'sub'),
    );
    await _persist();
  }

  /// Test hook: install a session directly (same shape as signIn's output).
  Future<void> signInWithTokensForTest(String accessToken, String? refreshToken) async {
    _session = AuthTokens(
      accessToken: accessToken,
      refreshToken: refreshToken,
      userId: _jwtClaim(accessToken, 'sub'),
    );
    await _persist();
  }

  /// Mirrors the dashboard's auth-token lifecycle: returns a usable access
  /// token, refreshing it via /api/auth/refresh when expired or about to
  /// expire. A rejected refresh clears the session (the UI then shows the
  /// sign-in guidance) and throws with `authExpired` set.
  Future<String?> getAccessToken({bool forceRefresh = false}) async {
    final s = _session;
    if (s == null) return null;
    if (!forceRefresh && !isLikelyExpiredAccessToken(s.accessToken)) {
      return s.accessToken;
    }
    return _refresh();
  }

  // Single-flight refresh (mirrors cloud-account.js mintInflight): a tab fires
  // several account reads at once; without this they all POST /api/auth/refresh
  // with the SAME refresh token, the backend rotates it, and the losers 401 →
  // signOut() falsely logs the user out even though one refresh succeeded.
  // Found on a real RedMagic phone: data loaded but the UI showed "登录已过期".
  Completer<String?>? _refreshFlight;

  Future<String?> _refresh() {
    final flight = _refreshFlight;
    if (flight != null) return flight.future;
    final c = Completer<String?>();
    _refreshFlight = c;
    _doRefresh().then((v) {
      _refreshFlight = null;
      c.complete(v);
    }, onError: (Object e, StackTrace st) {
      _refreshFlight = null;
      c.completeError(e, st);
    });
    return c.future;
  }

  Future<String?> _doRefresh() async {
    final s = _session;
    var refresh = s?.refreshToken;
    if (refresh == null || refresh.isEmpty) {
      await signOut();
      throw ApiException('登录已过期，请重新登录', statusCode: 401, authExpired: true);
    }
    Future<http.Response> send(String rt) => _client.post(
          Uri.parse(config.authUrl('/api/auth/refresh?client_type=mobile')),
          headers: _baseHeaders(includeContentType: true),
          body: jsonEncode({'refresh_token': rt}),
        ).timeout(kHttpTimeout);
    http.Response res;
    try {
      res = await send(refresh);
    } catch (_) {
      // Transient network failure: keep the session, do not sign the user out.
      throw ApiException('网络不可用，登录续期失败');
    }
    if (res.statusCode < 200 || res.statusCode > 299) {
      // Rotation race: the background RefreshWorker may have rotated the
      // refresh token and commit()ed the new value to prefs before our
      // request landed — the server then rejects our stale in-memory copy.
      // Re-read the persisted token once and retry before declaring death.
      // (Access tokens live 15m on the official backend, so a foreground
      // refresh and a 15–30min worker frequently race.)
      if (res.statusCode == 401) {
        try {
          final prefs = await SharedPreferences.getInstance();
          // The plugin never learns about writes made outside it: RefreshWorker
          // commits straight to the SharedPreferences XML, and the Dart-side
          // cache still holds our own old copy — getString without reload()
          // reads THAT (found on a real RedMagic phone: the 401 retry saw the
          // stale value and signed the session out anyway).
          await prefs.reload();
          final persisted = prefs.getString(_kRefresh);
          if (persisted != null && persisted.isNotEmpty && persisted != refresh) {
            if (kDebugMode) {
              debugPrint('[auth] refresh 401 with stale token, retrying with the worker-rotated one');
            }
            refresh = persisted;
            try {
              res = await send(refresh);
            } catch (_) {
              throw ApiException('网络不可用，登录续期失败');
            }
          }
        } on ApiException {
          rethrow;
        }
      }
      if (res.statusCode < 200 || res.statusCode > 299) {
        await signOut();
        throw ApiException('登录已过期，请重新登录',
            statusCode: res.statusCode, authExpired: true);
      }
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final access = _pickStr(data, 'accessToken') ??
        _pickStr(data, 'access_token') ??
        _pickNested(data, 'accessToken') ??
        _pickNested(data, 'access_token');
    if (access == null || !isValidJwtShape(access)) {
      await signOut();
      throw ApiException('登录已过期，请重新登录', statusCode: 401, authExpired: true);
    }
    // Rotated refresh token replaces the old one when present (cloud-account.js
    // semantics); otherwise keep the existing pair.
    final rotated = _pickStr(data, 'refreshToken') ??
        _pickStr(data, 'refresh_token') ??
        _pickNested(data, 'refreshToken') ??
        _pickNested(data, 'refresh_token');
    _session = AuthTokens(
      accessToken: access,
      refreshToken: rotated?.isNotEmpty == true ? rotated : refresh,
      userId: _jwtClaim(access, 'sub'),
    );
    await _persist();
    return access;
  }

  String? _pickStr(Map<String, dynamic> d, String k) {
    final v = d[k];
    return v is String && v.isNotEmpty ? v : null;
  }

  String? _pickNested(Map<String, dynamic> d, String k) {
    final s = d['session'];
    if (s is Map<String, dynamic>) {
      final v = s[k];
      return v is String && v.isNotEmpty ? v : null;
    }
    return null;
  }

  Map<String, String> _baseHeaders({
    bool includeContentType = false,
    String? accessToken,
  }) =>
      {
        'Accept': 'application/json',
        if (includeContentType) 'Content-Type': 'application/json',
        if (config.anonKey.isNotEmpty) 'apikey': config.anonKey,
        if (accessToken != null && isValidJwtShape(accessToken))
          'Authorization': 'Bearer $accessToken',
      };

  Future<Map<String, dynamic>> _functionGet(
    String slug,
    Map<String, String> params, {
    bool requireAuth = true,
  }) async {
    if (requireAuth && _session == null) {
      throw ApiException('未登录', statusCode: 401, authExpired: true);
    }
    var access = requireAuth ? await getAccessToken() : _session?.accessToken;

    Future<http.Response> send(String? token) {
      final uri = Uri.parse(config.functionsUrl(slug))
          .replace(queryParameters: params);
      return _getWithRetry(uri, _baseHeaders(accessToken: token));
    }

    var res = await send(access);
    if (res.statusCode == 404 && config.isOfficial) {
      // Cloudflare mirror missing this edge → fall back to the legacy InsForge
      // functions origin, then the instance path (function-url.ts semantics).
      final legacy = Uri.parse('$kLegacyInsforgeFunctionsBase/$slug')
          .replace(queryParameters: params);
      res = await _getWithRetry(legacy, _baseHeaders(accessToken: access));
    }
    if (res.statusCode == 404 && config.isOfficial) {
      final legacy = Uri.parse('$kLegacyInsforgeBase/functions/$slug')
          .replace(queryParameters: params);
      res = await _getWithRetry(legacy, _baseHeaders(accessToken: access));
    }
    if (res.statusCode == 401 && requireAuth) {
      // Edge JWT verification can reject a not-yet-expired token (rotated
      // secret etc). Refresh once and retry, then surface authExpired.
      try {
        access = await getAccessToken(forceRefresh: true);
      } on ApiException {
        rethrow;
      }
      if (access != null) {
        res = await send(access);
      }
      if (res.statusCode == 401) {
        await signOut();
        throw ApiException('登录已过期，请重新登录',
            statusCode: 401, authExpired: true);
      }
    }
    return _decodeOk(res);
  }

  /// GET with a hard timeout plus retry-with-backoff for transient failures
  /// (timeout, transport error, 5xx). 4xx answers are returned as-is so the
  /// caller can act on 401/404.
  Future<http.Response> _getWithRetry(
      Uri uri, Map<String, String> headers) async {
    Object? lastError;
    for (var attempt = 0;; attempt++) {
      try {
        final res =
            await _client.get(uri, headers: headers).timeout(kHttpTimeout);
        if (res.statusCode >= 500 && attempt < kReadRetryMax) {
          lastError = ApiException('服务暂时不可用（HTTP ${res.statusCode}）',
              statusCode: res.statusCode);
          await Future<void>.delayed(readRetryDelay(attempt + 1));
          continue;
        }
        return res;
      } on TimeoutException {
        lastError = ApiException('请求超时，请检查网络后重试');
      } catch (_) {
        lastError = ApiException('网络不可用，请稍后重试');
      }
      if (attempt >= kReadRetryMax) break;
      await Future<void>.delayed(readRetryDelay(attempt + 1));
    }
    throw lastError as ApiException;
  }

  Map<String, dynamic> _decodeOk(http.Response res) {
    if (res.statusCode < 200 || res.statusCode > 299) {
      throw ApiException('请求失败（HTTP ${res.statusCode}）',
          statusCode: res.statusCode);
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  String? _ianaTz;

  /// The account-* edges resolve `tz` as an IANA name via Intl.DateTimeFormat
  /// (tokentracker-account-daily.ts) and the Mac app sends the IANA name
  /// (DateHelpers.currentTimeZoneIdentifier). flutter_timezone returns the
  /// device's IANA zone on both platforms; fall back to offset-only (the
  /// edges accept tz_offset_minutes alone) if the lookup fails.
  Future<Map<String, String>> _tzParams() async {
    final offset = DateTime.now().timeZoneOffset.inMinutes;
    final params = <String, String>{'tz_offset_minutes': '$offset'};
    if (_ianaTz == null) {
      try {
        final info = await FlutterTimezone.getLocalTimezone();
        final name = info.identifier;
        if (name.isNotEmpty) _ianaTz = name;
      } catch (_) {
        // Keep offset-only.
      }
    }
    if (_ianaTz != null) params['tz'] = _ianaTz!;
    return params;
  }

  String today() {
    final d = DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  String daysAgo(int n) {
    final d = DateTime.now().subtract(Duration(days: n));
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  Future<UsageSummary> fetchSummary({required String from, required String to}) async {
    final j = await _functionGet(
      kUsageToAccountSlug['tokentracker-usage-summary']!,
      {'from': from, 'to': to, ...(await _tzParams())},
    );
    final summary = UsageSummary.fromJson(j);
    // Best-effort snapshot for cold starts: shown instantly next launch while
    // the network refresh is in flight (stale is better than an empty screen).
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'cache.summary.${summary.to}',
        jsonEncode({'at': DateTime.now().millisecondsSinceEpoch, 'json': j}),
      );
      // Keep only the freshest few day-keys.
      for (final key in prefs.getKeys().where((k) => k.startsWith('cache.summary.')).toList()) {
        if (key != 'cache.summary.${summary.to}') await prefs.remove(key);
      }
    } catch (_) {}
    return summary;
  }

  /// Last cached summary (any day). Returns (summary, cachedAtMs) or null.
  Future<(UsageSummary, int)?> loadCachedSummary() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs.getKeys().where((k) => k.startsWith('cache.summary.')).toList()
        ..sort();
      if (keys.isEmpty) return null;
      final raw = prefs.getString(keys.last);
      if (raw == null) return null;
      final wrapper = jsonDecode(raw) as Map<String, dynamic>;
      final summary = UsageSummary.fromJson(wrapper['json'] as Map<String, dynamic>);
      return (summary, (wrapper['at'] as num).toInt());
    } catch (_) {
      return null;
    }
  }

  /// Drops the snapshot after a sign-out so the next user never sees the
  /// previous account's numbers.
  Future<void> clearSummaryCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys().where((k) => k.startsWith('cache.summary.'))) {
        await prefs.remove(key);
      }
    } catch (_) {}
  }

  Future<List<DailyEntry>> fetchDaily({required String from, required String to}) async {
    final j = await _functionGet(
      kUsageToAccountSlug['tokentracker-usage-daily']!,
      {'from': from, 'to': to, ...(await _tzParams())},
    );
    return [
      for (final e in (j['data'] as List? ?? const []))
        DailyEntry.fromJson(e as Map<String, dynamic>),
    ];
  }

  Future<List<MonthlyEntry>> fetchMonthly({required String from, required String to}) async {
    final j = await _functionGet(
      kUsageToAccountSlug['tokentracker-usage-monthly']!,
      {'from': from, 'to': to, ...(await _tzParams())},
    );
    return [
      for (final e in (j['data'] as List? ?? const []))
        MonthlyEntry.fromJson(e as Map<String, dynamic>),
    ];
  }

  Future<HeatmapData> fetchHeatmap({int weeks = 52}) async {
    final j = await _functionGet(
      kUsageToAccountSlug['tokentracker-usage-heatmap']!,
      {'weeks': '$weeks', 'format': 'compact', ...(await _tzParams())},
    );
    return HeatmapData.fromJson(expandHeatmapCompact(j));
  }

  Future<ModelBreakdown> fetchModelBreakdown(
      {required String from, required String to}) async {
    final j = await _functionGet(
      kUsageToAccountSlug['tokentracker-usage-model-breakdown']!,
      {'from': from, 'to': to, ...(await _tzParams())},
    );
    return ModelBreakdown.fromJson(j);
  }

  /// Public read — deliberately without Authorization (leaderboard edge returns
  /// opaque 500 on any JWT issue); user_id param drives is_me highlighting.
  Future<LeaderboardData> fetchLeaderboard(
      {String period = 'month', int limit = 25, int offset = 0}) async {
    final params = <String, String>{
      'period': period,
      'limit': '$limit',
      'offset': '$offset',
    };
    final uid = _session?.userId;
    if (uid != null) params['user_id'] = uid;
    final url = Uri.parse(config.functionsUrl('tokentracker-leaderboard'))
        .replace(queryParameters: params);
    final res = await _getWithRetry(url, _baseHeaders());
    return LeaderboardData.fromJson(_decodeOk(res));
  }
}

/// Port of dashboard/src/lib/heatmap-compact.js expandHeatmapCompact: the
/// account heatmap ships sparse (`format=compact`); expand to the dense
/// weeks grid the widget draws.
Map<String, dynamic> expandHeatmapCompact(Map<String, dynamic> payload) {
  if (payload['format'] != 'compact') return payload;
  final days = payload['days'];
  final names = payload['model_names'];
  if (days is! List || names is! List) return payload;

  final dayRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');
  final from = '${payload['from'] ?? ''}';
  final to = '${payload['to'] ?? ''}';
  if (!dayRe.hasMatch(from) || !dayRe.hasMatch(to)) return payload;

  int toNum(Object? v) => switch (v) {
        int n => n,
        double d => d.round(),
        String s => int.tryParse(s) ?? 0,
        _ => 0,
      };

  final byDay = <String, int>{};
  for (final row in days) {
    if (row is! List || row.isEmpty) continue;
    final day = '${row[0]}';
    if (!dayRe.hasMatch(day)) continue;
    byDay[day] = toNum(row.length > 1 ? row[1] : 0);
  }

  final maxValue = toNum(payload['max_value']);
  int levelOf(int v) {
    if (v <= 0) return 0;
    if (maxValue == 0) return 1;
    final r = v / maxValue;
    if (r <= 0.25) return 1;
    if (r <= 0.5) return 2;
    if (r <= 0.75) return 3;
    return 4;
  }

  final cells = <Map<String, dynamic>>[];
  final maxGridDays = 104 * 7 + 7;
  var cursor = DateTime.parse(from);
  final end = DateTime.parse(to);
  while (!cursor.isAfter(end) && cells.length < maxGridDays) {
    final key =
        '${cursor.year.toString().padLeft(4, '0')}-${cursor.month.toString().padLeft(2, '0')}-${cursor.day.toString().padLeft(2, '0')}';
    final total = byDay[key] ?? 0;
    cells.add({
      'day': key,
      'total_tokens': total,
      'billable_total_tokens': total,
      'level': levelOf(total),
    });
    cursor = cursor.add(const Duration(days: 1));
  }

  final weeks = <List<Map<String, dynamic>>>[];
  for (var i = 0; i < cells.length; i += 7) {
    weeks.add(cells.sublist(i, i + 7 > cells.length ? cells.length : i + 7));
  }

  return {
    'from': from,
    'to': to,
    'week_starts_on': payload['week_starts_on'] ?? 'sun',
    'active_days': payload['active_days'] ?? 0,
    'streak_days': payload['streak_days'] ?? 0,
    'weeks': [for (final w in weeks) [for (final c in w) c]],
  };
}
