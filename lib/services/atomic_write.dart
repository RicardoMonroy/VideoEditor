import 'dart:io';

var _seq = 0;

/// Writes [text] to [f] via a temp file + rename, so a crash mid-write never corrupts the old file.
/// The temp name is unique per process and call, so overlapping writers never steal each other's temp.
Future<void> writeAtomic(File f, String text) async {
  final tmp = File('${f.path}.$pid.${_seq++}.tmp');
  await tmp.writeAsString(text, flush: true);
  await tmp.rename(f.path);
}
