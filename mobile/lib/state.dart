import 'package:flutter/foundation.dart';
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

  Future<void> signOut() async {
    await _api.signOut();
    notifyListeners();
  }
}
