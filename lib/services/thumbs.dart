import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'ffmpeg.dart';

/// Timeline thumbnails, extracted one at a time with FFmpeg and cached on disk.
class Thumbs {
  Thumbs._();
  static final instance = Thumbs._();

  final _cache = <String, Future<File?>>{};
  Future<void> _queue = Future.value();
  Directory? _dir;

  /// Frame of [path] at [t] (ms precision), 64 px tall. Null if extraction fails.
  Future<File?> get(String path, Duration t) {
    final key = '$path@${t.inMilliseconds}';
    return _cache[key] ??= _enqueue(() async {
      _dir ??= await Directory('${(await getTemporaryDirectory()).path}/thumbs').create(recursive: true);
      final out = File('${_dir!.path}/${key.hashCode.toUnsigned(32)}_${t.inMilliseconds}.jpg');
      if (await out.exists()) return out;
      try {
        await runFfmpeg(['-ss', '${t.inMilliseconds / 1000}', '-i', path, '-frames:v', '1', '-vf', 'scale=-2:64', '-q:v', '6', out.path]);
        return out;
      } on FfmpegException {
        return null;
      }
    });
  }

  // One FFmpeg at a time so a long timeline never spawns dozens of processes.
  Future<T> _enqueue<T>(Future<T> Function() job) {
    final result = _queue.then((_) => job());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }
}
