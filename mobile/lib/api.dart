import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Backend layout shared with dashboard/CLI (see dashboard/src/lib/function-url.ts
/// and insforge-deployment-config.mjs): the official InsForge instance serves
/// edge functions on a dedicated functions origin; custom/self-hosted
/// deployments serve them under `<base>/functions/<slug>`.
const String kOfficialApiBase = 'https://srctyff5.us-east.insforge.app';
const String kOfficialFunctionsBase = 'https://srctyff5.function2.insforge.app';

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

class ApiException implements Exception {
  ApiException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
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

bool isValidJwtShape(String token) {
  final parts = token.split('.');
  if (parts.length != 3) return false;
  final seg = RegExp(r'^[A-Za-z0-9_-]+$');
  if (!parts.take(2).every(seg.hasMatch)) return false;
  return _jwtClaim(token, 'sub') != null || _jwtClaim(token, 'email') != null;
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

  Future<void> restoreSession() async {
    final prefs = await SharedPreferences.getInstance();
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
  }

  Future<void> signIn(String email, String password) async {
    final res = await _client.post(
      Uri.parse(config.authUrl('/api/auth/sessions?client_type=mobile')),
      headers: _baseHeaders(includeContentType: true),
      body: jsonEncode({'email': email.trim(), 'password': password}),
    );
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
    final access = _session?.accessToken;
    if (requireAuth && access == null) {
      throw ApiException('未登录', statusCode: 401);
    }
    final uri = Uri.parse(config.functionsUrl(slug))
        .replace(queryParameters: params);
    final res = await _client.get(
      uri,
      headers: _baseHeaders(accessToken: access),
    );
    if (res.statusCode == 404 && config.isOfficial) {
      // Legacy fallback from function-url.ts: functions origin 404 → instance.
      final legacy = Uri.parse('$kOfficialApiBase/functions/$slug')
          .replace(queryParameters: params);
      final retry = await _client.get(legacy, headers: _baseHeaders(accessToken: access));
      return _decodeOk(retry);
    }
    return _decodeOk(res);
  }

  Map<String, dynamic> _decodeOk(http.Response res) {
    if (res.statusCode < 200 || res.statusCode > 299) {
      throw ApiException('请求失败（HTTP ${res.statusCode}）',
          statusCode: res.statusCode);
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Map<String, String> _tzParams() {
    final now = DateTime.now();
    final offset = now.timeZoneOffset.inMinutes;
    return {
      'tz': now.timeZoneName,
      'tz_offset_minutes': '$offset',
    };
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
      {'from': from, 'to': to, ..._tzParams()},
    );
    return UsageSummary.fromJson(j);
  }

  Future<List<DailyEntry>> fetchDaily({required String from, required String to}) async {
    final j = await _functionGet(
      kUsageToAccountSlug['tokentracker-usage-daily']!,
      {'from': from, 'to': to, ..._tzParams()},
    );
    return [
      for (final e in (j['data'] as List? ?? const []))
        DailyEntry.fromJson(e as Map<String, dynamic>),
    ];
  }

  Future<List<MonthlyEntry>> fetchMonthly({required String from, required String to}) async {
    final j = await _functionGet(
      kUsageToAccountSlug['tokentracker-usage-monthly']!,
      {'from': from, 'to': to, ..._tzParams()},
    );
    return [
      for (final e in (j['data'] as List? ?? const []))
        MonthlyEntry.fromJson(e as Map<String, dynamic>),
    ];
  }

  Future<HeatmapData> fetchHeatmap({int weeks = 52}) async {
    final j = await _functionGet(
      kUsageToAccountSlug['tokentracker-usage-heatmap']!,
      {'weeks': '$weeks', 'format': 'compact', ..._tzParams()},
    );
    return HeatmapData.fromJson(expandHeatmapCompact(j));
  }

  Future<ModelBreakdown> fetchModelBreakdown(
      {required String from, required String to}) async {
    final j = await _functionGet(
      kUsageToAccountSlug['tokentracker-usage-model-breakdown']!,
      {'from': from, 'to': to, ..._tzParams()},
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
    final root = config.base.replaceAll(RegExp(r'/+$'), '');
    final url = config.isOfficial
        ? Uri.parse('$root/tokentracker-leaderboard')
            .replace(queryParameters: params)
        : Uri.parse(config.functionsUrl('tokentracker-leaderboard'))
            .replace(queryParameters: params);
    final res = await _client.get(url, headers: _baseHeaders());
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
