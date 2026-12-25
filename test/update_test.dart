import 'package:doc_sach/services/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('build number comes from the release tag', () {
    expect(AppRelease.buildFromTag('v1.0.0-b42'), 42);
    expect(AppRelease.buildFromTag('v1.2.3-b7 '), 7);
    expect(AppRelease.buildFromTag('reader-v1.0.0'), isNull);
  });

  test('GitHub release JSON -> APK download', () {
    final r = AppRelease.fromGitHub({
      'tag_name': 'v1.0.0-b12',
      'name': 'Đọc Sách 1.0.0 (bản 12)',
      'body': 'Thêm tự cập nhật',
      'assets': [
        {'name': 'notes.txt', 'browser_download_url': 'https://x/notes.txt'},
        {'name': 'DocSach.apk', 'browser_download_url': 'https://x/DocSach.apk', 'size': 1234},
      ],
    })!;
    expect(r.build, 12);
    expect(r.apkUrl, 'https://x/DocSach.apk');
    expect(r.size, 1234);
    expect(r.notes, 'Thêm tự cập nhật');
    expect(AppRelease.fromGitHub({'tag_name': 'v1.0.0-b13', 'assets': []}), isNull);
  });
}
