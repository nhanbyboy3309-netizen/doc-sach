import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';

/// Tài khoản Google đang dùng (được nhớ lại giữa các lần mở ứng dụng).
class AuthUser {
  const AuthUser({required this.email, this.displayName, this.photoUrl});
  final String email;
  final String? displayName;
  final String? photoUrl;

  factory AuthUser.of(GoogleSignInAccount a) =>
      AuthUser(email: a.email, displayName: a.displayName, photoUrl: a.photoUrl);

  Map<String, dynamic> toJson() => {'email': email, 'displayName': displayName, 'photoUrl': photoUrl};
  factory AuthUser.fromJson(Map<String, dynamic> j) => AuthUser(
    email: j['email'] as String,
    displayName: j['displayName'] as String?,
    photoUrl: j['photoUrl'] as String?,
  );
}

/// Đăng nhập tài khoản Google của người dùng và lấy mã truy cập Drive.
///
/// Trên Android, đăng nhập "ngầm" khi mở app (Credential Manager) hay thất bại, nên tài khoản
/// đã đăng nhập được lưu lại; quyền Drive đã cấp được lấy lại trực tiếp qua AuthorizationClient
/// mà không cần đăng nhập lại.
class GoogleAuth extends ChangeNotifier {
  static const _prefsKey = 'googleUser';

  AuthUser? account;
  GoogleSignInAccount? _live;
  String? lastError;
  bool _initialized = false;
  String? _token;

  bool get isSupported =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);
  bool get isSignedIn => account != null;

  GoogleSignInAuthorizationClient get _authz => _live?.authorizationClient ?? GoogleSignIn.instance.authorizationClient;

  Future<void> init() async {
    if (_initialized || !isSupported) return;
    _initialized = true;
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_prefsKey);
    if (saved != null) {
      try {
        account = AuthUser.fromJson(jsonDecode(saved) as Map<String, dynamic>);
        notifyListeners();
      } catch (_) {}
    }
    try {
      await GoogleSignIn.instance.initialize(serverClientId: AppConfig.googleServerClientId);
      GoogleSignIn.instance.authenticationEvents.listen(
        (e) {
          if (e is GoogleSignInAuthenticationEventSignIn) {
            _live = e.user;
            _remember(AuthUser.of(e.user));
            notifyListeners();
          }
        },
        // Lỗi đăng nhập ngầm không cần báo: tài khoản đã nhớ vẫn dùng được.
        onError: (Object e) {},
      );
      unawaited(GoogleSignIn.instance.attemptLightweightAuthentication()?.catchError((_) => null));
    } catch (e) {
      lastError = _describe(e);
      notifyListeners();
    }
  }

  void _remember(AuthUser u) {
    account = u;
    SharedPreferences.getInstance().then((p) => p.setString(_prefsKey, jsonEncode(u.toJson())));
  }

  /// Mở hộp thoại chọn tài khoản Google và xin quyền Drive.
  Future<bool> signIn() async {
    if (!isSupported) {
      lastError = 'Đăng nhập Google chỉ có trên điện thoại.';
      notifyListeners();
      return false;
    }
    await init();
    try {
      lastError = null;
      final acc = await GoogleSignIn.instance.authenticate(scopeHint: AppConfig.driveScopes);
      _live = acc;
      final auth = await acc.authorizationClient.authorizeScopes(AppConfig.driveScopes);
      _token = auth.accessToken;
      _remember(AuthUser.of(acc));
      notifyListeners();
      return true;
    } catch (e) {
      lastError = _describe(e);
      notifyListeners();
      return false;
    }
  }

  Future<void> signOut() async {
    try {
      await GoogleSignIn.instance.disconnect();
    } catch (_) {
      try {
        await GoogleSignIn.instance.signOut();
      } catch (_) {}
    }
    account = null;
    _live = null;
    _token = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
    notifyListeners();
  }

  /// Mã truy cập Drive. [interactive] = được phép hiện hộp thoại xin quyền.
  Future<String?> accessToken({bool interactive = false, bool refresh = false}) async {
    if (account == null) return null;
    await init();
    if (refresh && _token != null) {
      await _authz.clearAuthorizationToken(accessToken: _token!);
      _token = null;
    }
    if (_token != null) return _token;
    var auth = await _authz.authorizationForScopes(AppConfig.driveScopes);
    if (auth == null && interactive) {
      auth = await _authz.authorizeScopes(AppConfig.driveScopes);
    }
    _token = auth?.accessToken;
    return _token;
  }

  String _describe(Object e) {
    if (e is GoogleSignInException) {
      final detail = [e.code.name, if ((e.description ?? '').isNotEmpty) e.description].join(': ');
      final hint = switch (e.code) {
        GoogleSignInExceptionCode.canceled =>
          'Đăng nhập bị huỷ. Nếu bạn không tự bấm huỷ thì thường là do OAuth client Android '
              '(package name / SHA-1) chưa khai báo đúng trong Google Cloud.',
        GoogleSignInExceptionCode.clientConfigurationError =>
          'Cấu hình Google chưa đúng: kiểm tra OAuth client Android (package name / SHA-1) '
              'và Web client ID cùng một dự án Google Cloud.',
        GoogleSignInExceptionCode.providerConfigurationError =>
          'Điện thoại thiếu hoặc chưa cập nhật Google Play Services.',
        _ => 'Lỗi đăng nhập Google.',
      };
      return '$hint\n(Mã lỗi: $detail)';
    }
    return 'Lỗi đăng nhập Google: $e';
  }
}
