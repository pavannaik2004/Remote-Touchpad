import 'package:file_picker/file_picker.dart';

import 'file_sender.dart';

/// Opens the system picker (multi-select) and returns the picked files, or
/// null when the user backs out. On Android the plugin copies each file into
/// the app cache; [clearPickedFiles] removes those copies.
///
/// Each file is read as a stream when its turn comes, so a large file is
/// never held in memory. A file whose size the provider does not report is
/// skipped: the PC needs the size up front.
Future<List<OutgoingFile>?> pickFilesToSend() async {
  final files = await FilePicker.pickFiles();
  if (files.isEmpty) return null;
  final out = <OutgoingFile>[];
  for (final f in files) {
    final size = await f.length();
    if (size == null) continue;
    out.add(OutgoingFile(name: f.name, size: size, open: f.readAsByteStream));
  }
  return out;
}

/// Deletes the picker's cached copies. Never throws.
Future<void> clearPickedFiles() async {
  try {
    await FilePicker.clearTemporaryFiles();
  } catch (_) {}
}
