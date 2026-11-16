import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';

class FfmpegException implements Exception {
  FfmpegException(this.log);
  final String log;
  @override
  String toString() => 'FFmpeg failed:\n$log';
}

/// Lets the UI stop a running export: [cancel] kills the FFmpeg process in flight
/// and makes the next [runFfmpeg] call fail fast.
class CancelToken {
  bool cancelled = false;
  void Function()? _stop;

  void cancel() {
    cancelled = true;
    _stop?.call();
  }
}

class CancelledException implements Exception {}

/// Android/macOS use the bundled ffmpeg_kit build; Linux/Windows use the system binaries.
bool get _useKit => Platform.isAndroid || Platform.isMacOS;

/// Path to a bundled FFmpeg tool: on Windows the release ships ffmpeg.exe/ffprobe.exe next to the app;
/// elsewhere (and in development) the one on PATH is used.
String _tool(String name) {
  if (Platform.isWindows) {
    final local = File('${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}$name.exe');
    if (local.existsSync()) return local.path;
  }
  return name;
}

final _timeRe = RegExp(r'time=(\d+):(\d+):(\d+\.\d+)');

/// Runs FFmpeg with [args] (no leading `ffmpeg`). Overwrites outputs.
/// [onTime] receives the output time already encoded, for progress bars.
Future<void> runFfmpeg(List<String> args, {void Function(Duration)? onTime, CancelToken? cancel}) async {
  if (cancel?.cancelled ?? false) throw CancelledException();
  final full = ['-hide_banner', '-y', ...args];
  if (_useKit) {
    final done = Completer<void>();
    final session = await FFmpegKit.executeWithArgumentsAsync(
      full,
      (session) async {
        if (cancel?.cancelled ?? false) {
          done.completeError(CancelledException());
        } else if (ReturnCode.isSuccess(await session.getReturnCode())) {
          done.complete();
        } else {
          done.completeError(FfmpegException(await session.getLogsAsString()));
        }
      },
      null,
      onTime == null ? null : (s) => onTime(Duration(milliseconds: s.getTime().toInt())),
    );
    cancel?._stop = () => FFmpegKit.cancel(session.getSessionId());
    try {
      return await done.future;
    } finally {
      cancel?._stop = null;
    }
  }
  final p = await Process.start(_tool('ffmpeg'), full);
  cancel?._stop = p.kill;
  final log = StringBuffer();
  final stderrDone = p.stderr
      .transform(utf8.decoder)
      // FFmpeg separates progress updates with \r, not \n.
      .transform(const LineSplitter())
      .expand((l) => l.split('\r'))
      .forEach((line) {
    log.writeln(line);
    final m = _timeRe.firstMatch(line);
    if (m != null && onTime != null) {
      final us = ((int.parse(m[1]!) * 60 + int.parse(m[2]!)) * 60 + double.parse(m[3]!)) * 1e6;
      onTime(Duration(microseconds: us.round()));
    }
  });
  final drainOut = p.stdout.drain<void>();
  final code = await p.exitCode;
  cancel?._stop = null;
  await Future.wait([stderrDone, drainOut]);
  if (cancel?.cancelled ?? false) throw CancelledException();
  if (code != 0) throw FfmpegException(log.toString());
}

/// Runs FFprobe and returns its stdout.
Future<String> runFfprobe(List<String> args) async {
  if (_useKit) {
    final s = await FFprobeKit.executeWithArguments(args);
    if (!ReturnCode.isSuccess(await s.getReturnCode())) throw FfmpegException(await s.getAllLogsAsString() ?? '');
    return await s.getOutput() ?? '';
  }
  final r = await Process.run(_tool('ffprobe'), args);
  if (r.exitCode != 0) throw FfmpegException(r.stderr as String);
  return r.stdout as String;
}

class MediaInfo {
  MediaInfo({required this.duration, required this.width, required this.height, required this.fps, required this.hasAudio, this.created});
  final Duration duration;

  /// Recording time from the container metadata, when the camera wrote one.
  final DateTime? created;

  /// Width is 0 for audio-only files.
  bool get hasVideo => width > 0;
  final int width;
  final int height;
  final double fps;
  final bool hasAudio;
}

/// Reads duration, size, frame rate and audio presence of a media file.
Future<MediaInfo> probe(String path) async {
  final out = await runFfprobe([
    '-v', 'error',
    '-show_entries', 'format=duration:format_tags=creation_time:stream=codec_type,width,height,avg_frame_rate:stream_disposition=attached_pic:stream_side_data=rotation',
    '-of', 'json',
    path,
  ]);
  return parseProbe(out);
}

MediaInfo parseProbe(String json) {
  final j = jsonDecode(json) as Map<String, dynamic>;
  final streams = (j['streams'] as List).cast<Map<String, dynamic>>();
  // Cover art in music files is a video stream flagged attached_pic; it is not a video track.
  final v = streams
          .where((s) => s['codec_type'] == 'video' && (s['disposition']?['attached_pic'] ?? 0) == 0)
          .firstOrNull ??
      const <String, dynamic>{};
  final fr = (v['avg_frame_rate'] as String? ?? '30/1').split('/');
  final fps = fr.length == 2 && double.parse(fr[1]) != 0 ? double.parse(fr[0]) / double.parse(fr[1]) : 30.0;
  var w = v['width'] as int? ?? 0, h = v['height'] as int? ?? 0;
  // Phone videos store portrait as landscape + rotation metadata; FFmpeg autorotates, so swap.
  final rot = ((v['side_data_list'] as List?)?.cast<Map<String, dynamic>>() ?? [])
      .map((d) => d['rotation'])
      .whereType<num>()
      .firstOrNull;
  if (rot != null && rot.abs() % 180 == 90) (w, h) = (h, w);
  return MediaInfo(
    duration: Duration(microseconds: (double.parse(j['format']['duration'] as String? ?? '0') * 1e6).round()),
    width: w,
    height: h,
    fps: fps > 0 && fps <= 240 ? fps : 30,
    hasAudio: streams.any((s) => s['codec_type'] == 'audio'),
    created: DateTime.tryParse(j['format']['tags']?['creation_time'] as String? ?? ''),
  );
}
