import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';

/// Tài khoản Google đang dùng (được nhớ lại giữa các lần mở ứng dụng).
class AuthUser {
  const AuthUser({required this.email, this.id, this.displayName, this.photoUrl});
  final String email;
  final String? id;
  final String? displayName;
  final String? photoUrl;

  factory AuthUser.of(GoogleSignInAccount a) =>
      AuthUser(email: a.email, id: a.id, displayName: a.displayName, photoUrl: a.photoUrl);

  Map<String, dynamic> toJson() => {'email': email, 'id': id, 'displayName': displayName, 'photoUrl': photoUrl};
  factory AuthUser.fromJson(Map<String, dynamic> j) => AuthUser(
    email: j['email'] as String,
    id: j['id'] as String?,
    displayName: j['displayName'] as String?,
    photoUrl: j['photoUrl'] as String?,
  );
}

/// Đăng nhập tài khoản Google của người dùng và lấy mã truy cập Drive.
///
/// Tài khoản đã đăng nhập được lưu lại trên máy. Khi mở app KHÔNG đăng nhập lại (đăng nhập
/// "ngầm" của Android có thể hiện bảng chọn tài khoản); mã truy cập Drive được lấy thẳng qua
/// AuthorizationClient của Android, kèm email của tài khoản đã lưu, nên không phải hỏi lại.
class GoogleAuth extends ChangeNotifier {
  static const _prefsKey = 'googleUser';

  AuthUser? account;
  String? lastError;
  String? _token;

  bool get isSupported =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);
  bool get isSignedIn => account != null;

  Future<void>? _init;

  /// Nạp tài khoản đã lưu và khởi tạo Google Sign-In (chỉ một lần; gọi lại thì chờ lần đầu).
  Future<void> init() => _init ??= _doInit();

  Future<void> _doInit() async {
    if (!isSupported) return;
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
      GoogleSignIn.instance.authenticationEvents.listen((e) {
        if (e is GoogleSignInAuthenticationEventSignIn) {
          _remember(AuthUser.of(e.user));
          notifyListeners();
        }
      }, onError: (Object e) {});
    } catch (e) {
      lastError = _describe(e);
      notifyListeners();
    }
  }

  Future<void> _remember(AuthUser u) async {
    account = u;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(u.toJson()));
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
      final auth = await acc.authorizationClient.authorizeScopes(AppConfig.driveScopes);
      _token = auth.accessToken;
      await _remember(AuthUser.of(acc));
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
    _token = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
    notifyListeners();
  }

  /// Mã truy cập Drive. [interactive] = được phép hiện hộp thoại xin quyền.
  Future<String?> accessToken({bool interactive = false, bool refresh = false}) async {
    if (account == null) return null;
    await init();
    final user = account!;
    if (refresh && _token != null) {
      await GoogleSignInPlatform.instance.clearAuthorizationToken(ClearAuthorizationTokenParams(accessToken: _token!));
      _token = null;
    }
    if (_token != null) return _token;
    Future<String?> ask(bool prompt) async => (await GoogleSignInPlatform.instance.clientAuthorizationTokensForScopes(
      ClientAuthorizationTokensForScopesParameters(
        request: AuthorizationRequestDetails(
          scopes: AppConfig.driveScopes,
          userId: user.id,
          email: user.email,
          promptIfUnauthorized: prompt,
        ),
      ),
    ))?.accessToken;
    _token = await ask(false);
    if (_token == null && interactive) _token = await ask(true);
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
