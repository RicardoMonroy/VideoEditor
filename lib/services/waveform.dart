import 'dart:io';
import 'dart:typed_data';

import 'ffmpeg.dart';

/// Peaks per second of audio in a [Waveform].
const peaksPerSecond = 100;
const _rate = 8000;

/// Decodes [path] to 8 kHz mono and keeps the peak of every 10 ms, normalized 0..1.
/// Cached per file for the session.
class Waveform {
  Waveform._();
  static final _cache = <String, Future<Float32List>>{};

  static Future<Float32List> of(String path) => _cache[path] ??= _build(path);

  static Future<Float32List> _build(String path) async {
    final tmp = await Directory.systemTemp.createTemp('wave');
    try {
      final raw = '${tmp.path}/a.raw';
      await runFfmpeg(['-i', path, '-vn', '-ac', '1', '-ar', '$_rate', '-f', 's16le', raw]);
      return peaks(await File(raw).readAsBytes());
    } on FfmpegException {
      return Float32List(0);
    } finally {
      await tmp.delete(recursive: true);
    }
  }

  /// Peak per bucket of signed 16-bit little-endian mono samples.
  static Float32List peaks(Uint8List bytes) {
    final samples = bytes.buffer.asInt16List(bytes.offsetInBytes, bytes.lengthInBytes ~/ 2);
    const bucket = _rate ~/ peaksPerSecond;
    final out = Float32List((samples.length / bucket).ceil());
    for (var i = 0; i < samples.length; i++) {
      final v = samples[i].abs() / 32768;
      if (v > out[i ~/ bucket]) out[i ~/ bucket] = v;
    }
    return out;
  }
}
