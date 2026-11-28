import 'dart:io';

import 'package:flutter/services.dart';

/// A private copy of a file the user picked, with its original name (for
/// titles) when the platform tells us.
class PickedFile {
  const PickedFile(this.file, this.name);
  final File file;
  final String? name;
}

/// Lets the user choose files with the system picker (iOS document picker,
/// Android Storage Access Framework). No storage permission: the app
/// receives private copies of the chosen files only. The caller deletes the
/// copies ([deleteQuietly]).
class FilePicker {
  const FilePicker();

  static const _channel = MethodChannel('com.threedotz.scanner/files');

  /// The picked file's private copy, or null if the user cancelled.
  Future<File?> pickFile() async {
    final path = await _channel.invokeMethod<String>('pickFile');
    return path == null ? null : File(path);
  }

  /// One or more files of the given MIME types (`image/*` allowed); null if
  /// the user cancelled.
  Future<List<PickedFile>?> pickFiles({
    List<String> mimeTypes = const ['*/*'],
  }) async {
    final picked = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'pickFiles',
      {'mimeTypes': mimeTypes},
    );
    if (picked == null || picked.isEmpty) return null;
    return [
      for (final p in picked)
        PickedFile(File(p['path']! as String), p['name'] as String?),
    ];
  }

  /// Deletes picked copies, ignoring files that are already gone.
  static Future<void> deleteQuietly(Iterable<File> files) async {
    for (final f in files) {
      try {
        if (await f.exists()) await f.delete();
      } on FileSystemException {
        // Startup cleanup (bootstrap) catches anything left behind.
      }
    }
  }
}
