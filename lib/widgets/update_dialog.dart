import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../services/update_service.dart';

/// Hộp thoại báo có bản mới: xem thay đổi, tải và cài đặt.
Future<void> showUpdateDialog(BuildContext context, AppRelease r) {
  final updates = AppScope.of(context).updates;
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => ListenableBuilder(
      listenable: updates,
      builder: (context, _) {
        final downloading = updates.state == UpdateState.downloading;
        return AlertDialog(
          icon: const Icon(Icons.system_update),
          title: const Text('Có bản cập nhật mới'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(r.name, style: Theme.of(context).textTheme.titleSmall),
                Text(
                  'Bản đang dùng: ${updates.currentVersion} (bản ${updates.currentBuild})',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (r.notes.trim().isNotEmpty) ...[const SizedBox(height: 12), Text(r.notes.trim())],
                if (downloading) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: updates.progress > 0 ? updates.progress : null),
                  const SizedBox(height: 4),
                  Text('Đang tải ${(updates.progress * 100).round()}%…'),
                ],
                if (updates.state == UpdateState.error && updates.error != null) ...[
                  const SizedBox(height: 12),
                  Text(updates.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
                const SizedBox(height: 12),
                Text('Sách và ghi chú được giữ nguyên khi cập nhật.', style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: downloading
                  ? null
                  : () {
                      updates.skip(r);
                      Navigator.pop(context);
                    },
              child: const Text('Để sau'),
            ),
            FilledButton(
              onPressed: downloading ? null : () => updates.downloadAndInstall(r),
              child: Text(updates.state == UpdateState.error ? 'Thử lại' : 'Cập nhật'),
            ),
          ],
        );
      },
    ),
  );
}
