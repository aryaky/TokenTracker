import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

/// Foreground auto-refresh cadence. WorkManager on Android additionally
/// refreshes the data + widget snapshot in the background; iOS relies on the
/// in-app cadence (plus pull-to-refresh).
const List<int> kRefreshIntervalsMinutes = [0, 15, 30, 60, 240];
const int kDefaultRefreshIntervalMinutes = 30;

String refreshIntervalLabel(int minutes) => switch (minutes) {
      0 => '关闭',
      15 => '15 分钟',
      30 => '30 分钟',
      60 => '1 小时',
      240 => '4 小时',
      _ => '$minutes 分钟',
    };

const MethodChannel _refreshChannel = MethodChannel('tokentracker/refresh');

/// Max time to wait for the tokentracker://auth/callback deep link after the
/// browser/GitHub app is opened.
const Duration kOAuthCallbackTimeout = Duration(minutes: 5);

class AppController extends ChangeNotifier {
  AppController() {
    _api = TokenTrackerApi(config: ApiConfig());
  }

  late TokenTrackerApi _api;
  TokenTrackerApi get api => _api;

  static const _kBase = 'tt.base';
  static const _kAnon = 'tt.anon';
  static const _kInterval = 'tt.refresh_interval';

  Timer? _autoTimer;

  int get refreshIntervalMinutes => _refreshIntervalMinutes;
  int _refreshIntervalMinutes = kDefaultRefreshIntervalMinutes;

  void _notify() => notifyListeners();

  Future<void> setRefreshInterval(int minutes) async {
    if (!kRefreshIntervalsMinutes.contains(minutes)) return;
    _refreshIntervalMinutes = minutes;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kInterval, minutes);
    await _applyBackgroundSchedule();
    _restartForegroundTimer();
    _notify();
  }

  Future<void> _applyBackgroundSchedule() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      if (_refreshIntervalMinutes == 0 || !signedIn) {
        await _refreshChannel.invokeMethod('cancel');
      } else {
        await _refreshChannel.invokeMethod(
          'schedule',
          {'intervalMinutes': _refreshIntervalMinutes},
        );
      }
    } catch (_) {
      // Channel missing in tests/older builds; foreground cadence still works.
    }
  }

  /// Fire the background worker immediately (e.g. right after a sign-in) so
  /// the widget updates without waiting for the next period.
  Future<void> runBackgroundRefreshNow() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _refreshChannel.invokeMethod('runNow');
    } catch (_) {}
  }

  /// Diagnostic: whether the native refresh channel answers at all.
  Future<bool> refreshChannelAlive() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return await _refreshChannel.invokeMethod<String>('ping') == 'pong';
    } catch (_) {
      return false;
    }
  }

  /// Status of the last background refresh run (Android only).
  Future<String?> lastBackgroundRunLabel() async {
    if (defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final raw = await _refreshChannel.invokeMethod<String>('lastRun');
      if (raw == null || raw.isEmpty) return null;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final at = DateTime.fromMillisecondsSinceEpoch(
        (j['at'] as num).toInt(),
      );
      final hhmm = '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
      return switch (j['status']) {
        'ok' => '上次后台刷新：$hhmm 成功',
        'started' => '上次后台刷新：$hhmm 正在运行，稍后再看',
        'no_session' => '上次后台刷新：$hhmm（未登录，跳过）',
        'refresh_failed' || 'session_dead' => '上次后台刷新：$hhmm（登录已过期）',
        'bad_payload' => '上次后台刷新：$hhmm（数据异常，稍后重试）',
        _ => '上次后台刷新：$hhmm（${j['status']}，稍后重试）',
      };
    } catch (_) {
      return null;
    }
  }

  void _restartForegroundTimer() {
    _autoTimer?.cancel();
    _autoTimer = null;
    if (_refreshIntervalMinutes <= 0) return;
    _autoTimer = Timer.periodic(Duration(minutes: _refreshIntervalMinutes), (_) {
      if (signedIn) _notify();
    });
  }

  String get customBase => _api.config.isOfficial ? '' : _api.config.base;

  bool _ready = false;
  bool get ready => _ready;

  bool get signedIn => _api.session != null;

  /// Boot: restore custom backend + persisted session.
  Future<void> boot() async {
    _ready = false;
    final prefs = await SharedPreferences.getInstance();
    final base = prefs.getString(_kBase);
    if (base != null && base.isNotEmpty) {
      _api = TokenTrackerApi(
        config: ApiConfig(base: base, anonKey: prefs.getString(_kAnon) ?? ''),
      );
    }
    await _api.restoreSession();
    final savedInterval = prefs.getInt(_kInterval);
    if (savedInterval != null && kRefreshIntervalsMinutes.contains(savedInterval)) {
      _refreshIntervalMinutes = savedInterval;
    }
    await _applyBackgroundSchedule();
    _restartForegroundTimer();
    _ready = true;
    _notify();
  }

  /// Self-hosted escape hatch: point the client at a user-run InsForge
  /// instance (serves /functions/* + /api/auth/* on the same origin).
  Future<void> setCustomBackend(String base, String anonKey) async {
    final prefs = await SharedPreferences.getInstance();
    if (base.trim().isEmpty) {
      await prefs.remove(_kBase);
      await prefs.remove(_kAnon);
      _api = TokenTrackerApi(config: ApiConfig());
    } else {
      await prefs.setString(_kBase, base.trim());
      await prefs.setString(_kAnon, anonKey.trim());
      _api = TokenTrackerApi(
        config: ApiConfig(base: base.trim(), anonKey: anonKey.trim()),
      );
    }
    await _api.restoreSession();
    notifyListeners();
  }

  Future<void> signIn(String email, String password) async {
    await _api.signIn(email, password);
    await _afterSignIn();
  }

  Future<void> _afterSignIn() async {
    await _applyBackgroundSchedule();
    await runBackgroundRefreshNow();
    _notify();
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    super.dispose();
  }

  bool _githubFlowActive = false;

  /// GitHub OAuth via external browser (Android Custom Tabs / iOS
  /// ASWebAuthenticationSession), same server flow as the desktop app:
  /// the instance hands back a GitHub authorize URL, and the app captures
  /// the tokentracker://auth/callback?insforge_code=… deep-link return.
  /// When the GitHub app is installed, the browser tab hands the authorize
  /// page to it for one-tap approval; web sign-in is the fallback.
  Future<void> signInWithGitHub() async {
    if (_githubFlowActive) return;
    _githubFlowActive = true;
    try {
      final pkce = PkcePair(generatePkceVerifier());
      final authUrl = await _api.beginOAuth(pkce);
      String callback;
      try {
        // The plugin's future otherwise hangs until the deep link arrives:
        // if the user abandons the browser tab the UI would stay busy forever.
        callback = await FlutterWebAuth2.authenticate(
          url: authUrl,
          callbackUrlScheme: 'tokentracker',
        ).timeout(kOAuthCallbackTimeout);
      } on TimeoutException {
        throw ApiException('登录超时：浏览器未在规定时间内完成，请重试');
      } catch (e) {
        if ('$e'.toLowerCase().contains('cancel')) {
          throw ApiException('登录已取消，可随时重试');
        }
        rethrow;
      }
      final code = extractOAuthCode(callback);
      if (code == null) {
        throw ApiException('登录回调中没有授权码，请重试');
      }
      await _api.completeOAuth(code, pkce);
      await _afterSignIn();
    } finally {
      _githubFlowActive = false;
    }
  }

  Future<void> signOut() async {
    await _api.signOut();
    await _applyBackgroundSchedule(); // signed out → cancel background refresh
    _notify();
  }

  /// Saved accounts (with tokens) remembered on this device.
  List<Map<String, dynamic>> get savedAccounts => _api.rawSavedAccounts;

  Future<bool> switchAccount(String userId) async {
    final ok = await _api.switchAccount(userId);
    if (ok) await _afterSignIn();
    _notify();
    return ok;
  }

  Future<void> forgetAccount(String userId) async {
    await _api.forgetAccount(userId);
    _notify();
  }
}
