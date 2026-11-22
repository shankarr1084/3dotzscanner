import 'dart:io';

import 'package:flutter/services.dart';

/// Lets the user choose one file with the system picker (iOS document
/// picker, Android Storage Access Framework). No storage permission: the app
/// receives a private copy of that one file. The caller deletes the copy.
class FilePicker {
  const FilePicker();

  static const _channel = MethodChannel('com.threedotz.scanner/files');

  /// The picked file's private copy, or null if the user cancelled.
  Future<File?> pickFile() async {
    final path = await _channel.invokeMethod<String>('pickFile');
    return path == null ? null : File(path);
  }
}
