import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';

/// Thông tin một bản phát hành trên GitHub Releases.
class AppRelease {
  AppRelease({required this.build, required this.name, required this.notes, required this.apkUrl, this.size = 0});
  final int build;
  final String name;
  final String notes;
  final String apkUrl;
  final int size;

  /// Số bản build lấy từ tag (vd. "v1.0.0-b42" -> 42).
  static int? buildFromTag(String tag) {
    final m = RegExp(r'-b(\d+)$').firstMatch(tag.trim());
    return m == null ? null : int.parse(m.group(1)!);
  }

  static AppRelease? fromGitHub(Map<String, dynamic> j) {
    final build = buildFromTag((j['tag_name'] as String?) ?? '');
    if (build == null) return null;
    final assets = (j['assets'] as List? ?? const []).cast<Map<String, dynamic>>();
    final apk = assets.where((a) => ((a['name'] as String?) ?? '').toLowerCase().endsWith('.apk')).firstOrNull;
    if (apk == null) return null;
    return AppRelease(
      build: build,
      name: (j['name'] as String?)?.trim().isNotEmpty == true ? j['name'] as String : j['tag_name'] as String,
      notes: (j['body'] as String?) ?? '',
      apkUrl: apk['browser_download_url'] as String,
      size: (apk['size'] as num?)?.toInt() ?? 0,
    );
  }
}

enum UpdateState { idle, checking, available, upToDate, downloading, error }

/// Tự cập nhật ứng dụng từ GitHub Releases: kiểm tra bản mới, tải APK, mở trình cài đặt.
class UpdateService extends ChangeNotifier {
  UpdateService({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;

  UpdateState state = UpdateState.idle;
  AppRelease? latest;
  String? error;
  double progress = 0;
  String currentVersion = '';
  int currentBuild = 0;

  bool get supported => !kIsWeb && Platform.isAndroid;

  Future<void> _loadVersion() async {
    if (currentVersion.isNotEmpty) return;
    final info = await PackageInfo.fromPlatform();
    currentVersion = info.version;
    currentBuild = int.tryParse(info.buildNumber) ?? 0;
  }

  /// Kiểm tra bản mới. [auto] = kiểm tra ngầm khi mở app (tối đa 1 lần / 6 giờ).
  Future<AppRelease?> check({bool auto = false}) async {
    if (!supported || state == UpdateState.checking || state == UpdateState.downloading) return null;
    final prefs = await SharedPreferences.getInstance();
    if (auto) {
      final last = prefs.getInt('updateCheckedAt') ?? 0;
      if (DateTime.now().millisecondsSinceEpoch - last < const Duration(hours: 6).inMilliseconds) return null;
    }
    state = UpdateState.checking;
    error = null;
    notifyListeners();
    try {
      await _loadVersion();
      // Hỏi mọi repo phát hành, lấy bản có số bản lớn nhất.
      AppRelease? best;
      var otherError = 0;
      for (final repo in AppConfig.updateRepos.toSet()) {
        final res = await _http.get(
          Uri.parse('https://api.github.com/repos/$repo/releases/latest'),
          headers: {'Accept': 'application/vnd.github+json'},
        );
        if (res.statusCode == 404) continue; // repo riêng tư hoặc chưa có bản nào
        if (res.statusCode != 200) {
          otherError = res.statusCode;
          continue;
        }
        final r = AppRelease.fromGitHub(jsonDecode(res.body) as Map<String, dynamic>);
        if (r != null && (best == null || r.build > best.build)) best = r;
      }
      if (best == null) {
        throw HttpException(
          otherError != 0
              ? 'GitHub trả về lỗi $otherError.'
              : 'Không đọc được bản phát hành nào trên GitHub: repo phát hành đang để riêng tư hoặc chưa có bản nào.',
        );
      }
      latest = best;
      await prefs.setInt('updateCheckedAt', DateTime.now().millisecondsSinceEpoch);
      final l = latest;
      final newer = l != null && l.build > currentBuild;
      final skipped = auto && l != null && prefs.getInt('updateSkipped') == l.build;
      state = newer && !skipped ? UpdateState.available : UpdateState.upToDate;
      notifyListeners();
      return state == UpdateState.available ? l : null;
    } catch (e) {
      state = UpdateState.error;
      error = e is SocketException ? 'Không có mạng.' : (e is HttpException ? e.message : '$e');
      notifyListeners();
      return null;
    }
  }

  /// Bỏ qua bản này khi tự kiểm tra (vẫn thấy khi bấm "Kiểm tra cập nhật").
  Future<void> skip(AppRelease r) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('updateSkipped', r.build);
    state = UpdateState.upToDate;
    notifyListeners();
  }

  /// Tải APK rồi mở trình cài đặt của Android.
  Future<void> downloadAndInstall(AppRelease r) async {
    state = UpdateState.downloading;
    progress = 0;
    error = null;
    notifyListeners();
    try {
      final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'updates'));
      if (await dir.exists()) await dir.delete(recursive: true);
      await dir.create(recursive: true);
      final file = File(p.join(dir.path, 'DocSach-${r.build}.apk'));
      final res = await _http.send(http.Request('GET', Uri.parse(r.apkUrl)));
      if (res.statusCode != 200) throw HttpException('Tải bản cập nhật lỗi ${res.statusCode}.');
      final total = res.contentLength ?? r.size;
      final sink = file.openWrite();
      var got = 0;
      await for (final chunk in res.stream) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) {
          progress = got / total;
          notifyListeners();
        }
      }
      await sink.close();
      final result = await OpenFilex.open(file.path, type: 'application/vnd.android.package-archive');
      if (result.type != ResultType.done) throw HttpException('Không mở được trình cài đặt: ${result.message}');
      state = UpdateState.available;
    } catch (e) {
      state = UpdateState.error;
      error = e is SocketException ? 'Không có mạng.' : (e is HttpException ? e.message : '$e');
    }
    notifyListeners();
  }
}
