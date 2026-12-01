import 'package:flutter/foundation.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

class AppController extends ChangeNotifier {
  AppController() {
    _api = TokenTrackerApi(config: ApiConfig());
  }

  late TokenTrackerApi _api;
  TokenTrackerApi get api => _api;

  static const _kBase = 'tt.base';
  static const _kAnon = 'tt.anon';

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
    _ready = true;
    notifyListeners();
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
    notifyListeners();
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
      final callback = await FlutterWebAuth2.authenticate(
        url: authUrl,
        callbackUrlScheme: 'tokentracker',
      );
      final code = extractOAuthCode(callback);
      if (code == null) {
        throw ApiException('登录回调中没有授权码，请重试');
      }
      await _api.completeOAuth(code, pkce);
      notifyListeners();
    } finally {
      _githubFlowActive = false;
    }
  }

  Future<void> signOut() async {
    await _api.signOut();
    notifyListeners();
  }
}
