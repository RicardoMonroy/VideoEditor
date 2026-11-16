import 'dart:io';

import '../model/project.dart';
import 'ffmpeg.dart';

enum ExportMode {
  /// Re-encodes: frame-exact cuts, joins clips of any size/format.
  precise,

  /// Stream copy: instant, no quality loss, but cuts snap to the previous keyframe
  /// and all clips must share codec and resolution.
  fast,
}

/// Builds FFmpeg args that render [p] to [out] with re-encoding.
/// Output size and frame rate follow the first clip; others are letterboxed to fit.
List<String> preciseArgs(Project p, List<MediaInfo> info, String out) {
  final w = info.first.width.isEven ? info.first.width : info.first.width + 1;
  final h = info.first.height.isEven ? info.first.height : info.first.height + 1;
  final fps = info.first.fps.toStringAsFixed(3);
  final args = <String>[];
  final filters = <String>[];
  final concatIn = StringBuffer();
  var input = 0;
  for (var i = 0; i < p.clips.length; i++) {
    final c = p.clips[i];
    final len = _sec(c.length);
    // Input seeking with re-encode is frame-accurate and avoids decoding the skipped part.
    args.addAll(['-ss', _sec(c.start), '-t', len, '-i', c.path]);
    final v = input++;
    filters.add('[$v:v]scale=$w:$h:force_original_aspect_ratio=decrease,'
        'pad=$w:$h:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=$fps,format=yuv420p[v$i]');
    var a = v;
    if (!info[i].hasAudio) {
      // concat needs an audio stream per segment; give silent clips a silent track.
      args.addAll(['-f', 'lavfi', '-t', len, '-i', 'anullsrc=r=48000:cl=stereo']);
      a = input++;
    }
    filters.add('[$a:a]aresample=48000,aformat=channel_layouts=stereo,apad,atrim=0:$len[a$i]');
    concatIn.write('[v$i][a$i]');
  }
  filters.add('${concatIn}concat=n=${p.clips.length}:v=1:a=1[v][a]');
  return [
    ...args,
    '-filter_complex', filters.join(';'),
    '-map', '[v]', '-map', '[a]',
    '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20',
    '-c:a', 'aac', '-b:a', '192k',
    '-movflags', '+faststart',
    out,
  ];
}

String _sec(Duration d) => (d.inMicroseconds / 1e6).toStringAsFixed(6);

/// Exports [p] to [out]. [onProgress] gets 0..1.
Future<void> exportProject(Project p, String out, ExportMode mode, {void Function(double)? onProgress}) async {
  final total = p.duration.inMicroseconds;
  void report(Duration t) => onProgress?.call((t.inMicroseconds / total).clamp(0, 1).toDouble());

  if (mode == ExportMode.precise) {
    final info = [for (final c in p.clips) await probe(c.path)];
    await runFfmpeg(preciseArgs(p, info, out), onTime: report);
    return;
  }

  final tmp = await Directory.systemTemp.createTemp('vexport');
  try {
    final list = StringBuffer();
    var done = Duration.zero;
    for (var i = 0; i < p.clips.length; i++) {
      final c = p.clips[i];
      final seg = '${tmp.path}/seg$i.mp4'; // mp4 segments drift least on concat (measured vs mkv/ts)
      await runFfmpeg(
        ['-ss', _sec(c.start), '-i', c.path, '-t', _sec(c.length), '-map', '0:v:0', '-map', '0:a:0?', '-c', 'copy', '-avoid_negative_ts', 'make_zero', seg],
        onTime: (t) => report(done + t),
      );
      done += c.length;
      list.writeln("file '${seg.replaceAll("'", r"'\''")}'");
    }
    final listFile = File('${tmp.path}/list.txt')..writeAsStringSync(list.toString());
    await runFfmpeg(['-f', 'concat', '-safe', '0', '-i', listFile.path, '-c', 'copy', '-movflags', '+faststart', out]);
  } finally {
    await tmp.delete(recursive: true);
  }
}
