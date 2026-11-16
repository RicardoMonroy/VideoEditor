import 'dart:io';
import 'dart:typed_data';

import '../model/project.dart';
import 'ffmpeg.dart';

/// Output targets for a re-encoded export.
enum Preset {
  original('Original', 'Misma resolución que el primer clip'),
  p1080('1080p', 'Full HD', maxSide: 1080),
  p720('720p', 'HD, archivo más ligero', maxSide: 720),
  p480('480p', 'Muy ligero', maxSide: 480),
  whatsapp('WhatsApp', '720p, máximo 16 MB', maxSide: 720, maxBytes: 15000000),
  mp3('Solo audio', 'MP3 con la mezcla de sonido');

  const Preset(this.label, this.detail, {this.maxSide, this.maxBytes});
  final String label, detail;

  /// Limit for the shorter side of the frame (720 = "720p" for landscape and portrait alike).
  final int? maxSide;

  /// Size budget; video bitrate is derived from the duration.
  final int? maxBytes;

  bool get audioOnly => this == mp3;
  String get extension => audioOnly ? 'mp3' : 'mp4';
}

enum ExportMode {
  /// Re-encodes: frame-exact cuts, joins clips of any size/format.
  precise,

  /// Stream copy: instant, no quality loss, but cuts snap to the previous keyframe
  /// and all clips must share codec and resolution.
  fast,
}

/// Builds FFmpeg args that render [p] to [out] with re-encoding.
/// Output size and frame rate follow the first clip; others are letterboxed to fit.
/// Extra sounds are mixed over the clips' own audio; anything past the video end is cut.
/// [textPngs] maps overlay index to a pre-rendered PNG of that text box at output size.
/// [subtitleList] is an ffconcat file of full-frame subtitle PNGs (see [writeSubtitleList]).
/// [frameAt] renders just that frame as an image instead of a video.
List<String> preciseArgs(
  Project p,
  List<MediaInfo> info,
  String out, {
  Map<int, String> textPngs = const {},
  String? subtitleList,
  Preset preset = Preset.original,
  Duration? frameAt,
  AnalysisRange? analysis,
}) {
  final video = !preset.audioOnly, audio = frameAt == null && analysis == null;
  final (:w, :h) = outputSize(p, info.first);
  final fps = info.first.fps.toStringAsFixed(3);
  final args = <String>[];
  final filters = <String>[];
  var input = 0;
  int addInput(List<String> a) {
    args.addAll(a);
    return input++;
  }

  for (var i = 0; i < p.clips.length; i++) {
    final c = p.clips[i];
    final len = _sec(c.length); // on the timeline, after speed
    final srcLen = _sec(c.sourceLength);
    // Transition halves: out of this clip, and into it from the previous one.
    final prev = i > 0 ? p.clips[i - 1] : null;
    final outHalf = c.transition == Transition.none ? null : c.transitionLength * 0.5;
    final inHalf = prev == null || prev.transition == Transition.none ? null : prev.transitionLength * 0.5;
    // Input seeking with re-encode is frame-accurate and avoids decoding the skipped part.
    final v = addInput(['-ss', _sec(c.start), '-t', srcLen, '-i', c.path]);
    if (video) {
      final vf = StringBuffer('[$v:v]');
      vf.write(switch (c.rotation % 4) {
        1 => 'transpose=1,',
        2 => 'hflip,vflip,',
        3 => 'transpose=2,',
        _ => '',
      });
      if (c.speed != 1) vf.write('setpts=(PTS-STARTPTS)/${c.speed},');
      vf.write('scale=$w:$h:force_original_aspect_ratio=decrease,pad=$w:$h:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=$fps');
      if (c.hasColor) {
        vf.write(
          ',eq=brightness=${c.brightness.toStringAsFixed(3)}:contrast=${c.contrast.toStringAsFixed(3)}:saturation=${c.saturation.toStringAsFixed(3)}',
        );
      }
      if (inHalf != null) vf.write(',fade=t=in:st=0:d=${_sec(inHalf)}:color=${prev!.transition.name}');
      if (outHalf != null) vf.write(',fade=t=out:st=${_sec(c.length - outHalf)}:d=${_sec(outHalf)}:color=${c.transition.name}');
      vf.write(',format=yuv420p[v$i]');
      filters.add(vf.toString());
    }
    if (!audio) continue;

    final silent = !info[i].hasAudio || c.muted || c.volume == 0;
    String aIn;
    if (silent) {
      // concat needs an audio stream per segment; give silent clips a silent track.
      aIn = '[${addInput(['-f', 'lavfi', '-t', srcLen, '-i', 'anullsrc=r=48000:cl=stereo'])}:a]';
    } else if (c.audioOffset == Duration.zero) {
      aIn = '[$v:a]';
    } else {
      // Audio at clip time t comes from source t - offset; pad with silence if that is before 0.
      final from = c.start - c.audioOffset;
      final a = addInput(['-ss', _sec(from < Duration.zero ? Duration.zero : from), '-t', srcLen, '-i', c.path]);
      aIn = from < Duration.zero ? '[$a:a]adelay=${-from.inMilliseconds}:all=1,' : '[$a:a]';
    }
    final af = StringBuffer('${aIn}aresample=48000,aformat=channel_layouts=stereo,');
    if (c.speed != 1) af.write('${atempo(c.speed)},');
    af.write('volume=${c.volume.toStringAsFixed(3)},apad,atrim=0:$len,asetpts=PTS-STARTPTS');
    if (inHalf != null) af.write(',afade=t=in:st=0:d=${_sec(inHalf)}');
    if (outHalf != null) af.write(',afade=t=out:st=${_sec(c.length - outHalf)}:d=${_sec(outHalf)}');
    filters.add('$af[a$i]');
  }
  // concat wants [v0][a0][v1][a1]...; rebuild in that order from what was produced.
  final order = StringBuffer();
  for (var i = 0; i < p.clips.length; i++) {
    if (video) order.write('[v$i]');
    if (audio) order.write('[a$i]');
  }
  final mix = audio && p.audio.isNotEmpty;
  var cur = 'c'; // running video label
  var aLabel = mix ? 'base' : 'a';
  filters.add(
    '${order}concat=n=${p.clips.length}:v=${video ? 1 : 0}:a=${audio ? 1 : 0}'
    '${video ? '[c]' : ''}${audio ? '[$aLabel]' : ''}',
  );

  for (var k = 0; k < (video ? p.overlays.length : 0); k++) {
    final o = p.overlays[k];
    final next = 'o$k';
    // Even pixel sizes keep chroma-subsampled crops/scales exact.
    final ow = (o.w * w / 2).round() * 2, oh = (o.h * h / 2).round() * 2;
    final x = posExpr(o, (kf) => kf.x * w), y = posExpr(o, (kf) => kf.y * h);
    final enable = "enable='between(t,${_sec(o.from)},${_sec(o.to)})'";
    switch (o.kind) {
      case OverlayKind.pixelate:
        final px = (o.block * h).round().clamp(2, 1 << 20);
        filters.add(
          '[$cur]split[m$k][c$k];'
          "[c$k]crop=w=$ow:h=$oh:x='$x':y='$y',"
          'scale=w=${(ow / px).ceil()}:h=${(oh / px).ceil()},scale=w=$ow:h=$oh:flags=neighbor[p$k];'
          "[m$k][p$k]overlay=x='$x':y='$y':$enable[$next]",
        );
        cur = next;
      case OverlayKind.text:
      case OverlayKind.image:
        final src = o.kind == OverlayKind.text ? textPngs[k] : o.path;
        if (src == null) throw ArgumentError('Overlay $k has no image to draw');
        final String fade;
        final int n;
        if (o.fade > Duration.zero) {
          // Fading needs frames over time: loop the still up to the overlay's end, then fade its alpha.
          n = addInput(['-loop', '1', '-framerate', fps, '-t', _sec(o.to), '-i', src]);
          fade =
              ',fade=t=in:st=${_sec(o.from)}:d=${_sec(o.fade)}:alpha=1'
              ',fade=t=out:st=${_sec(o.to - o.fade)}:d=${_sec(o.fade)}:alpha=1';
        } else {
          // A single still input: overlay repeats its last frame (eof_action=repeat) for the whole range.
          n = addInput(['-i', src]);
          fade = '';
        }
        filters.add(
          '[$n:v]format=rgba,scale=w=$ow:h=$oh$fade[i$k];'
          "[$cur][i$k]overlay=x='$x':y='$y':$enable[$next]",
        );
        cur = next;
    }
  }

  if (video && subtitleList != null) {
    final n = addInput(['-f', 'concat', '-safe', '0', '-i', subtitleList]);
    filters.add('[$n:v]format=rgba[subs];[$cur][subs]overlay=0:0:eof_action=pass[st]');
    cur = 'st';
  }

  final side = preset.maxSide;
  if (video && side != null && (w < h ? w : h) > side) {
    filters.add(w < h ? '[$cur]scale=$side:-2[z]' : '[$cur]scale=-2:$side[z]');
    cur = 'z';
  }

  if (mix) {
    final mixIn = StringBuffer('[base]');
    for (var k = 0; k < p.audio.length; k++) {
      final a = p.audio[k];
      final n = addInput(['-ss', _sec(a.start), '-t', _sec(a.length), '-i', a.path]);
      final len = a.length.inMicroseconds / 1e6;
      final f = StringBuffer('[$n:a]aresample=48000,aformat=channel_layouts=stereo,volume=${a.volume.toStringAsFixed(3)}');
      if (a.fadeIn > Duration.zero) f.write(',afade=t=in:d=${_sec(a.fadeIn)}');
      if (a.fadeOut > Duration.zero) {
        f.write(',afade=t=out:st=${(len - a.fadeOut.inMicroseconds / 1e6).toStringAsFixed(6)}:d=${_sec(a.fadeOut)}');
      }
      f.write(',adelay=${a.at.inMilliseconds}:all=1[x$k]');
      filters.add(f.toString());
      mixIn.write('[x$k]');
    }
    // normalize=0 keeps each track at the volume the user set instead of dividing by input count.
    filters.add('${mixIn}amix=inputs=${p.audio.length + 1}:duration=first:normalize=0[a]');
    aLabel = 'a';
  }

  if (analysis != null) {
    final (:w, :h) = analysis.size(outputSize(p, info.first));
    // trim + fps inside the graph, so frame k is exactly the picture at from + k/fps
    // (output -ss/-r picked frames ~0.1 s late, which would make tracked boxes lag).
    filters.add('[$cur]trim=start=${_sec(analysis.from)}:end=${_sec(analysis.to)},setpts=PTS-STARTPTS,'
        'fps=${analysis.fps},scale=$w:$h,format=gray[g]');
  }
  final head = [...args, '-filter_complex', filters.join(';')];
  if (analysis != null) {
    return [...head, '-map', '[g]', '-f', 'rawvideo', out];
  }
  if (frameAt != null) {
    // Output seek: everything before [frameAt] is filtered but not encoded.
    // image2pipe writes into the already-open output; image2 re-opens the file per frame,
    // which crashes ffmpeg-kit's SAF protocol on Android (segfault in saf_open).
    return [...head, '-map', '[$cur]', '-ss', _sec(frameAt), '-frames:v', '1', '-c:v', 'png', '-f', 'image2pipe', out];
  }
  if (!video) return [...head, '-map', '[$aLabel]', '-c:a', 'libmp3lame', '-b:a', '192k', out];
  final budget = preset.maxBytes;
  final List<String> vCodec;
  if (budget != null) {
    // Bitrate that fits the size budget (8% margin for container + rate-control overshoot).
    final secs = p.duration.inMicroseconds / 1e6;
    final kbps = ((budget * 8 * 0.92 / secs - 128000) / 1000).floor().clamp(200, 8000);
    vCodec = ['-b:v', '${kbps}k', '-maxrate', '${kbps}k', '-bufsize', '${kbps * 2}k'];
  } else {
    vCodec = ['-crf', '20'];
  }
  return [
    ...head,
    '-map',
    '[$cur]',
    '-map',
    '[$aLabel]',
    '-c:v',
    'libx264',
    '-preset',
    'veryfast',
    ...vCodec,
    '-c:a',
    'aac',
    '-b:a',
    budget != null ? '128k' : '192k',
    ..._faststart(out),
    out,
  ];
}

/// A span of the sequence rendered small and grey, for motion analysis (tracking).
class AnalysisRange {
  const AnalysisRange(this.from, this.to, {this.width = 320, this.fps = 15});
  final Duration from, to;
  final int width, fps;

  /// Frame size for an output frame of [out], keeping its aspect (even height).
  ({int w, int h}) size(({int w, int h}) out) => (w: width, h: ((width * out.h / out.w) / 2).round() * 2);
}

/// Output frame size: the first clip after its user rotation, rounded up to even.
({int w, int h}) outputSize(Project p, MediaInfo first) {
  final turned = p.clips.first.rotation.isOdd;
  final w0 = turned ? first.height : first.width, h0 = turned ? first.width : first.height;
  return (w: w0.isEven ? w0 : w0 + 1, h: h0.isEven ? h0 : h0 + 1);
}

/// Writes an ffconcat list showing each subtitle image for its time range and [blank] in between.
/// [frames] must be sorted and non-overlapping.
String writeSubtitleList(List<({String png, Duration from, Duration to})> frames, String blank, Duration total) {
  String q(String f) => "file '${f.replaceAll("'", r"'\''")}'";
  final b = StringBuffer('ffconcat version 1.0\n');
  var t = Duration.zero;
  void show(String f, Duration d) {
    if (d <= Duration.zero) return;
    b
      ..writeln(q(f))
      ..writeln('duration ${_sec(d)}');
  }

  for (final f in frames) {
    final from = f.from < t ? t : f.from;
    show(blank, from - t);
    show(f.png, f.to - from);
    t = f.to > t ? f.to : t;
  }
  show(blank, (total > t ? total : t) - t + const Duration(seconds: 1));
  // The concat demuxer ignores the last entry's duration; repeat it so the timing above holds.
  b.writeln(q(blank));
  return b.toString();
}

/// FFmpeg expression for an overlay coordinate over time `t`: piecewise-linear between keyframes,
/// holding the first/last value outside them. Commas are fine because callers single-quote it.
String posExpr(OverlayItem o, double Function(Keyframe) px) {
  final k = o.keys;
  String v(Keyframe f) => px(f).toStringAsFixed(2);
  var e = v(k.last);
  for (var i = k.length - 2; i >= 0; i--) {
    final a = k[i], b = k[i + 1];
    final t0 = _sec(a.t), dt = ((b.t - a.t).inMicroseconds / 1e6).toStringAsFixed(6);
    e = 'if(lt(t,${_sec(b.t)}),${v(a)}+(${v(b)}-${v(a)})*(t-$t0)/$dt,$e)';
  }
  return k.length == 1 ? e : 'if(lt(t,${_sec(k.first.t)}),${v(k.first)},$e)';
}

/// atempo only takes 0.5..2 per instance on older FFmpeg builds; chain it for 0.25x / 4x.
String atempo(double speed) {
  final parts = <String>[];
  var s = speed;
  while (s > 2) {
    parts.add('atempo=2');
    s /= 2;
  }
  while (s < 0.5) {
    parts.add('atempo=0.5');
    s /= 0.5;
  }
  parts.add('atempo=$s');
  return parts.join(',');
}

/// Moves the MP4 index to the front for quick start, except on Android SAF outputs (`saf:`):
/// faststart re-opens the output for a second pass, which a SAF descriptor can't do,
/// leaving a file with no index at all.
List<String> _faststart(String out) => out.startsWith('saf:') ? const [] : const ['-movflags', '+faststart'];

String _sec(Duration d) => (d.inMicroseconds / 1e6).toStringAsFixed(6);

/// Renders [range] of [p] as 8-bit grey frames for analysis, without overlays or subtitles
/// (they would cover what is being tracked). Returns the frames and their size.
Future<({List<Uint8List> frames, int w, int h})> renderAnalysis(Project p, AnalysisRange range) async {
  final bare = Project.decode(p.encode())
    ..overlays.clear()
    ..subtitles.clear();
  final info = [for (final c in bare.clips) await probe(c.path)];
  final (:w, :h) = range.size(outputSize(bare, info.first));
  final tmp = await Directory.systemTemp.createTemp('vtrack');
  try {
    final raw = '${tmp.path}/frames.gray';
    await runFfmpeg(preciseArgs(bare, info, raw, analysis: range));
    final bytes = await File(raw).readAsBytes();
    final n = bytes.length ~/ (w * h);
    return (frames: [for (var i = 0; i < n; i++) Uint8List.sublistView(bytes, i * w * h, (i + 1) * w * h)], w: w, h: h);
  } finally {
    await tmp.delete(recursive: true);
  }
}

/// Renders the frame at sequence time [t] (with every effect) to an image file [out].
Future<void> exportFrame(
  Project p,
  Duration t,
  String out, {
  Map<int, String> textPngs = const {},
  List<({String png, Duration from, Duration to})> subtitles = const [],
}) async {
  final info = [for (final c in p.clips) await probe(c.path)];
  await _withSubtitles(
    p,
    info,
    subtitles,
    (list) => runFfmpeg(preciseArgs(p, info, out, textPngs: textPngs, subtitleList: list, frameAt: t)),
  );
}

Future<void> _withSubtitles(
  Project p,
  List<MediaInfo> info,
  List<({String png, Duration from, Duration to})> subtitles,
  Future<void> Function(String? list) run,
) async {
  if (subtitles.isEmpty) return run(null);
  final tmp = await Directory.systemTemp.createTemp('vsubs');
  try {
    final (:w, :h) = outputSize(p, info.first);
    final blank = '${tmp.path}/blank.png';
    await runFfmpeg(['-f', 'lavfi', '-i', 'color=c=black@0:s=${w}x$h,format=rgba', '-frames:v', '1', blank]);
    final list = File('${tmp.path}/subs.ffconcat')..writeAsStringSync(writeSubtitleList(subtitles, blank, p.duration));
    await run(list.path);
  } finally {
    await tmp.delete(recursive: true);
  }
}

/// Exports [p] to [out]. [onProgress] gets 0..1.
/// [subtitles] are full-frame PNGs (output size) with their time ranges, sorted.
Future<void> exportProject(
  Project p,
  String out,
  ExportMode mode, {
  void Function(double)? onProgress,
  Map<int, String> textPngs = const {},
  List<({String png, Duration from, Duration to})> subtitles = const [],
  Preset preset = Preset.original,
}) async {
  final total = p.duration.inMicroseconds;
  void report(Duration t) => onProgress?.call((t.inMicroseconds / total).clamp(0, 1).toDouble());

  if (mode == ExportMode.fast && p.needsReencode) {
    throw ArgumentError('Fast export copies streams and cannot apply audio edits');
  }
  if (mode == ExportMode.precise) {
    final info = [for (final c in p.clips) await probe(c.path)];
    await _withSubtitles(
      p,
      info,
      subtitles,
      (list) => runFfmpeg(
        preciseArgs(p, info, out, textPngs: textPngs, subtitleList: list, preset: preset),
        onTime: report,
      ),
    );
    return;
  }

  final tmp = await Directory.systemTemp.createTemp('vexport');
  try {
    final list = StringBuffer();
    var done = Duration.zero;
    for (var i = 0; i < p.clips.length; i++) {
      final c = p.clips[i];
      final seg = '${tmp.path}/seg$i.mp4'; // mp4 segments drift least on concat (measured vs mkv/ts)
      await runFfmpeg([
        '-ss',
        _sec(c.start),
        '-i',
        c.path,
        '-t',
        _sec(c.length),
        '-map',
        '0:v:0',
        '-map',
        '0:a:0?',
        '-c',
        'copy',
        '-avoid_negative_ts',
        'make_zero',
        seg,
      ], onTime: (t) => report(done + t));
      done += c.length;
      list.writeln("file '${seg.replaceAll("'", r"'\''")}'");
    }
    final listFile = File('${tmp.path}/list.txt')..writeAsStringSync(list.toString());
    await runFfmpeg(['-f', 'concat', '-safe', '0', '-i', listFile.path, '-c', 'copy', ..._faststart(out), out]);
  } finally {
    await tmp.delete(recursive: true);
  }
}
