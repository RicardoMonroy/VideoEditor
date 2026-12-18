import 'dart:convert';

import 'overlay.dart';
import 'subtitles.dart';

export 'overlay.dart';
export 'subtitles.dart';

/// Shortest clip a trim or split may leave behind.
const minClipLength = Duration(milliseconds: 100);

/// Highest volume a clip may be boosted to (2 = 200 %).
const maxVolume = 2.0;

Duration _us(Object? v) => Duration(microseconds: (v as int?) ?? 0);

double _d(Object? v, double def) => (v as num?)?.toDouble() ?? def;

/// Speeds a clip can play at.
const speeds = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 4.0];

/// Transition into the next clip (or out of the video, for the last clip).
/// Dips ([black], [white]) fade through a colour; cross transitions ([dissolve], [slide], [wipe]) blend the two clips.
/// Both are centred on the cut and borrow a few extra source frames ("handles") from each side,
/// so the timeline keeps its length and nothing after the cut moves.
enum Transition {
  none,
  black,
  white,
  dissolve,
  slide,
  wipe;

  bool get isDip => this == black || this == white;
  bool get isCross => this == dissolve || this == slide || this == wipe;

  /// FFmpeg xfade name for cross transitions.
  String get xfade => switch (this) { dissolve => 'fade', slide => 'slideleft', wipe => 'smoothleft', _ => '' };
}

/// A segment [start, end) of a source file placed on the main video track.
class Clip {
  Clip({
    required this.path,
    required this.start,
    required this.end,
    required this.sourceDuration,
    this.volume = 1,
    this.muted = false,
    this.audioOffset = Duration.zero,
    this.width = 0,
    this.height = 0,
    this.speed = 1,
    this.rotation = 0,
    this.brightness = 0,
    this.contrast = 1,
    this.saturation = 1,
    this.transition = Transition.none,
    this.transitionLength = const Duration(seconds: 1),
    this.still = false,
    this.crop = fullFrame,
  });

  /// A still image shown full screen for [length] (e.g. an info card between takes).
  /// Its "source" is endless ([stillSource]) so the edge handles can stretch it.
  factory Clip.still(String path, {int width = 0, int height = 0, Duration length = const Duration(seconds: 3)}) =>
      Clip(path: path, start: Duration.zero, end: length, sourceDuration: stillSource, width: width, height: height, still: true);

  static const stillSource = Duration(hours: 1);

  final String path;
  Duration start;
  Duration end;
  final Duration sourceDuration;

  /// Display size of the source (after rotation). 0 when unknown (projects saved before v3).
  int width, height;

  /// Playback speed (one of [speeds]); audio keeps its pitch.
  double speed;

  /// Clockwise quarter turns, 0..3.
  int rotation;

  /// Colour adjustments with FFmpeg `eq` semantics: brightness -1..1 (0 = none),
  /// contrast and saturation multipliers (1 = none).
  double brightness, contrast, saturation;

  /// Dip after this clip; [transitionLength] is split half out of this clip, half into the next.
  Transition transition;
  Duration transitionLength;

  /// Image clip rather than video: no sound, played by the preview itself.
  final bool still;

  /// Part of the (rotated) frame kept, normalized 0..1; the rest is thrown away.
  /// Expressed after rotation, so turning the clip resets it.
  CropRect crop;
  static const CropRect fullFrame = (x: 0.0, y: 0.0, w: 1.0, h: 1.0);
  bool get hasCrop => crop != fullFrame;

  /// Frame size after rotation, before cropping.
  int get turnedWidth => rotation.isOdd ? height : width;
  int get turnedHeight => rotation.isOdd ? width : height;

  /// Frame size after rotation and crop.
  int get outWidth => (turnedWidth * crop.w).round();
  int get outHeight => (turnedHeight * crop.h).round();

  bool get hasColor => brightness != 0 || contrast != 1 || saturation != 1;

  /// Anything a stream copy can't reproduce.
  bool get needsReencode =>
      still ||
      hasAudioEdits || speed != 1 || rotation != 0 || hasCrop || hasColor || transition != Transition.none;

  /// Source span used, before speed.
  Duration get sourceLength => end - start;

  /// Source time [source] as time inside this clip on the timeline.
  Duration toLocal(Duration source) => Duration(microseconds: ((source - start).inMicroseconds / speed).round());

  /// Timeline time [local] inside this clip as source time.
  Duration toSource(Duration local) => start + Duration(microseconds: (local.inMicroseconds * speed).round());

  /// Original audio gain, 0..[maxVolume].
  double volume;
  bool muted;

  /// Shifts the original audio against the picture; positive = audio later.
  Duration audioOffset;

  /// Length on the timeline (after speed).
  Duration get length => Duration(microseconds: ((end - start).inMicroseconds / speed).round());

  bool get hasAudioEdits => volume != 1 || muted || audioOffset != Duration.zero;

  Clip copy() => Clip(
        path: path,
        start: start,
        end: end,
        sourceDuration: sourceDuration,
        volume: volume,
        muted: muted,
        audioOffset: audioOffset,
        width: width,
        height: height,
        speed: speed,
        rotation: rotation,
        brightness: brightness,
        contrast: contrast,
        saturation: saturation,
        transition: transition,
        transitionLength: transitionLength,
        still: still,
        crop: crop,
      );

  Map<String, dynamic> toJson() => {
        'path': path,
        'width': width,
        'height': height,
        'speed': speed,
        'rotation': rotation,
        'brightness': brightness,
        'contrast': contrast,
        'saturation': saturation,
        'transition': transition.name,
        'transitionUs': transitionLength.inMicroseconds,
        if (still) 'still': true,
        if (hasCrop) 'crop': [crop.x, crop.y, crop.w, crop.h],
        'startUs': start.inMicroseconds,
        'endUs': end.inMicroseconds,
        'sourceUs': sourceDuration.inMicroseconds,
        'volume': volume,
        'muted': muted,
        'audioOffsetUs': audioOffset.inMicroseconds,
      };

  factory Clip.fromJson(Map<String, dynamic> j) => Clip(
        path: j['path'] as String,
        start: _us(j['startUs']),
        end: _us(j['endUs']),
        sourceDuration: _us(j['sourceUs']),
        volume: (j['volume'] as num?)?.toDouble() ?? 1,
        muted: j['muted'] as bool? ?? false,
        audioOffset: _us(j['audioOffsetUs']),
        width: j['width'] as int? ?? 0,
        height: j['height'] as int? ?? 0,
        speed: _d(j['speed'], 1),
        rotation: j['rotation'] as int? ?? 0,
        brightness: _d(j['brightness'], 0),
        contrast: _d(j['contrast'], 1),
        saturation: _d(j['saturation'], 1),
        transition: Transition.values.asNameMap()[j['transition']] ?? Transition.none,
        transitionLength: j['transitionUs'] == null ? const Duration(seconds: 1) : _us(j['transitionUs']),
        still: j['still'] as bool? ?? false,
        crop: switch (j['crop']) {
          [num x, num y, num w, num h] => (x: x.toDouble(), y: y.toDouble(), w: w.toDouble(), h: h.toDouble()),
          _ => fullFrame,
        },
      );
}

typedef CropRect = ({double x, double y, double w, double h});

/// [k] with its left/top/right/bottom edges moved by [dx]/[dy] (normalized), or the whole rect when no edge is
/// given; kept inside the frame and at least [minSize] on each side.
CropRect movedCrop(CropRect k, double dx, double dy, {bool l = false, bool t = false, bool r = false, bool b = false, double minSize = 0.1}) {
  if (!(l || t || r || b)) {
    final x = (k.x + dx).clamp(0.0, 1 - k.w), y = (k.y + dy).clamp(0.0, 1 - k.h);
    return (x: x, y: y, w: k.w, h: k.h);
  }
  var left = k.x, top = k.y, right = k.x + k.w, bottom = k.y + k.h;
  if (l) left = (left + dx).clamp(0.0, right - minSize);
  if (r) right = (right + dx).clamp(left + minSize, 1.0);
  if (t) top = (top + dy).clamp(0.0, bottom - minSize);
  if (b) bottom = (bottom + dy).clamp(top + minSize, 1.0);
  return (x: left, y: top, w: right - left, h: bottom - top);
}

/// An extra sound (music, effect, voice) placed freely on the timeline at [at].
class AudioClip {
  AudioClip({
    required this.path,
    required this.start,
    required this.end,
    required this.sourceDuration,
    required this.at,
    this.volume = 1,
    this.fadeIn = Duration.zero,
    this.fadeOut = Duration.zero,
  });

  final String path;
  Duration start;
  Duration end;
  final Duration sourceDuration;

  /// Sequence time where this sound begins.
  Duration at;
  double volume;
  Duration fadeIn;
  Duration fadeOut;

  Duration get length => end - start;
  Duration get until => at + length;

  /// Gain at sequence time [t], including fades; 0 outside the clip.
  double gainAt(Duration t) {
    if (t < at || t >= until) return 0;
    var g = volume;
    final inT = t - at, outT = until - t;
    if (fadeIn > Duration.zero && inT < fadeIn) g *= inT.inMicroseconds / fadeIn.inMicroseconds;
    if (fadeOut > Duration.zero && outT < fadeOut) g *= outT.inMicroseconds / fadeOut.inMicroseconds;
    return g;
  }

  Map<String, dynamic> toJson() => {
        'path': path,
        'startUs': start.inMicroseconds,
        'endUs': end.inMicroseconds,
        'sourceUs': sourceDuration.inMicroseconds,
        'atUs': at.inMicroseconds,
        'volume': volume,
        'fadeInUs': fadeIn.inMicroseconds,
        'fadeOutUs': fadeOut.inMicroseconds,
      };

  factory AudioClip.fromJson(Map<String, dynamic> j) => AudioClip(
        path: j['path'] as String,
        start: _us(j['startUs']),
        end: _us(j['endUs']),
        sourceDuration: _us(j['sourceUs']),
        at: _us(j['atUs']),
        volume: (j['volume'] as num?)?.toDouble() ?? 1,
        fadeIn: _us(j['fadeInUs']),
        fadeOut: _us(j['fadeOutUs']),
      );
}

enum MediaKind { video, audio, image }

/// A file imported into the project's media panel; it reaches the timeline only when the user adds it.
class MediaItem {
  MediaItem({required this.path, required this.kind, this.duration = Duration.zero, this.width = 0, this.height = 0, this.created});

  final String path;
  final MediaKind kind;
  final Duration duration;
  final int width, height;

  /// Recording time from the file's metadata, used to order action-cam chunks.
  final DateTime? created;

  String get name => path.split(RegExp(r'[/\\]')).last;

  Map<String, dynamic> toJson() => {
        'path': path,
        'kind': kind.name,
        'durationUs': duration.inMicroseconds,
        'width': width,
        'height': height,
        if (created != null) 'created': created!.toIso8601String(),
      };

  factory MediaItem.fromJson(Map<String, dynamic> j) => MediaItem(
        path: j['path'] as String,
        kind: MediaKind.values.asNameMap()[j['kind']] ?? MediaKind.video,
        duration: _us(j['durationUs']),
        width: j['width'] as int? ?? 0,
        height: j['height'] as int? ?? 0,
        created: DateTime.tryParse(j['created'] as String? ?? ''),
      );
}

/// Where a sequence time falls: clip [index] at source time [source].
typedef ClipPos = ({int index, Duration source});

/// Editable project, saved as `.vproj` JSON. Media is referenced by path, never copied.
/// The main track is magnetic: clips play back to back with no gaps.
class Project {
  Project({List<Clip>? clips, List<AudioClip>? audio, List<OverlayItem>? overlays, List<Subtitle>? subtitles, List<MediaItem>? media})
      : media = media ?? [],
        clips = clips ?? [],
        audio = audio ?? [],
        overlays = overlays ?? [],
        subtitles = subtitles ?? [];

  static const version = 6;

  /// The media panel: everything imported, whether or not it is on the timeline.
  final List<MediaItem> media;

  final List<Subtitle> subtitles;

  /// User-given name; null shows [displayName]'s fallback.
  String? name;

  /// Name for lists: the given one, else the first clip's file name.
  String get displayName =>
      name ?? (clips.isEmpty ? 'Proyecto sin título' : clips.first.path.split(RegExp(r'[/\\]')).last.replaceFirst(RegExp(r'\.[^.]*$'), ''));

  /// Subtitle style shared by all lines: font size (fraction of output height),
  /// colours, and the bottom edge of the box (fraction of height from the top).
  double subFontSize = 0.05;
  int subColor = 0xFFFFFFFF;
  int subBackground = 0x99000000;
  double subBottom = 0.94;
  String? subFontFamily;

  /// A drawable text box for [s] with the subtitle style, full width, sitting on [subBottom].
  /// [fit] measures the wrapped text height (normalized) for a box of the given width.
  OverlayItem subtitleBox(Subtitle s, double Function(OverlayItem) fit) {
    final o = OverlayItem(
      kind: OverlayKind.text,
      from: s.from,
      to: s.to,
      w: 0.9,
      h: 0.1,
      keys: [Keyframe(s.from, 0.05, 0)],
      text: s.text,
      fontSize: subFontSize,
      color: subColor,
      fontFamily: subFontFamily,
      background: subBackground,
    );
    o.h = fit(o).clamp(0.02, subBottom);
    o.keys.first.y = subBottom - o.h;
    return o;
  }
  final List<Clip> clips;
  final List<AudioClip> audio;

  /// Drawn in list order: later ones on top.
  final List<OverlayItem> overlays;

  /// Output frame aspect (width / height): the first clip's; 16:9 until known.
  double get aspect {
    final c = clips.firstOrNull;
    return c == null || c.width == 0 || c.height == 0 ? 16 / 9 : c.outWidth / c.outHeight;
  }

  /// Length of the video track; also the exported length (extra audio past it is cut).
  Duration get duration => clips.fold(Duration.zero, (sum, c) => sum + c.length);

  /// Rightmost point of any track, for sizing the timeline.
  Duration get extent => [
        duration,
        for (final a in audio) a.until,
        for (final o in overlays) o.to,
        for (final s in subtitles) s.to,
      ].reduce((a, b) => a > b ? a : b);

  /// True when output differs from the sources beyond cuts, so a stream copy cannot export it.
  bool get needsReencode => overlays.isNotEmpty || subtitles.isNotEmpty || audio.isNotEmpty || clips.any((c) => c.needsReencode);

  /// Sequence time where clip [index] begins.
  Duration offsetOf(int index) => clips.take(index).fold(Duration.zero, (sum, c) => sum + c.length);

  /// Maps sequence time [t] to a clip and source time. Clamps to the sequence bounds.
  ClipPos? locate(Duration t) {
    if (clips.isEmpty) return null;
    var offset = Duration.zero;
    for (var i = 0; i < clips.length; i++) {
      final c = clips[i];
      if (t < offset + c.length || i == clips.length - 1) {
        final local = t - offset;
        final clamped = local < Duration.zero ? Duration.zero : (local > c.length ? c.length : local);
        final src = c.toSource(clamped);
        return (index: i, source: src > c.end ? c.end : src);
      }
      offset += c.length;
    }
    return null;
  }

  /// Splits the clip under sequence time [t]. Returns false if too close to an edge.
  bool split(Duration t) {
    final pos = locate(t);
    if (pos == null) return false;
    final c = clips[pos.index];
    if (pos.source - c.start < minClipLength || c.end - pos.source < minClipLength) return false;
    final right = c.copy()..start = pos.source;
    c.end = pos.source;
    clips.insert(pos.index + 1, right);
    return true;
  }

  /// Sets clip [index] start (source time), clamped to the source and minimum length.
  void setStart(int index, Duration source) {
    final c = clips[index];
    c.start = _clamp(source, Duration.zero, c.end - minClipLength);
  }

  /// Sets clip [index] end (source time), clamped to the source and minimum length.
  void setEnd(int index, Duration source) {
    final c = clips[index];
    c.end = _clamp(source, c.start + minClipLength, c.sourceDuration);
  }

  void remove(int index) => clips.removeAt(index);

  /// Moves clip [index] by [delta] positions (-1 left, +1 right). Returns its new index.
  /// Inserts [clip] at sequence time [t]: at the nearest cut if [t] is within [minClipLength] of one,
  /// otherwise splitting the clip under [t] and putting [clip] in between. Returns its index.
  int insertAt(Clip clip, Duration t) {
    var index = clips.length;
    final pos = locate(t);
    if (pos != null && t < duration) {
      final c = clips[pos.index];
      final offset = offsetOf(pos.index);
      if (t - offset < minClipLength) {
        index = pos.index;
      } else if (offset + c.length - t < minClipLength) {
        index = pos.index + 1;
      } else {
        split(t);
        index = pos.index + 1;
      }
    }
    clips.insert(index, clip);
    return index;
  }

  int move(int index, int delta) {
    final to = (index + delta).clamp(0, clips.length - 1);
    clips.insert(to, clips.removeAt(index));
    return to;
  }

  /// Trims sound [i] to start at [source], keeping the remaining audio where it was on the timeline.
  void setAudioStart(int i, Duration source) {
    final a = audio[i];
    // Can't reveal audio before sequence time 0.
    final lo = a.start - a.at < Duration.zero ? Duration.zero : a.start - a.at;
    final s = _clamp(source, lo, a.end - minClipLength);
    a.at += s - a.start;
    a.start = s;
  }

  void setAudioEnd(int i, Duration source) {
    final a = audio[i];
    a.end = _clamp(source, a.start + minClipLength, a.sourceDuration);
  }

  void moveAudio(int i, Duration at) => audio[i].at = at < Duration.zero ? Duration.zero : at;

  List<int> audioLanes() => lanes([for (final a in audio) (a.at, a.until)]);

  List<int> overlayLanes() => lanes([for (final o in overlays) (o.from, o.to)]);

  /// Colour dip strength 0..1 at sequence time [t], and its colour, from clip transitions.
  ({double amount, Transition kind}) dipAt(Duration t) {
    var end = Duration.zero;
    for (final c in clips) {
      end += c.length;
      if (!c.transition.isDip) continue;
      final half = c.transitionLength.inMicroseconds / 2;
      final d = (t - end).inMicroseconds.abs();
      if (d < half) return (amount: 1 - d / half, kind: c.transition);
    }
    return (amount: 0, kind: Transition.none);
  }

  /// Assigns each [start, end) span a lane so overlapping spans never share one. Returns lane per index.
  static List<int> lanes(List<(Duration, Duration)> spans) {
    final order = List.generate(spans.length, (i) => i)..sort((x, y) => spans[x].$1.compareTo(spans[y].$1));
    final laneEnds = <Duration>[];
    final lanes = List.filled(spans.length, 0);
    for (final i in order) {
      var lane = laneEnds.indexWhere((end) => end <= spans[i].$1);
      if (lane < 0) {
        lane = laneEnds.length;
        laneEnds.add(Duration.zero);
      }
      laneEnds[lane] = spans[i].$2;
      lanes[i] = lane;
    }
    return lanes;
  }

  /// Sets overlay [i]'s time range edges, keeping at least [minClipLength].
  void setOverlayFrom(int i, Duration t) {
    final o = overlays[i];
    o.from = _clamp(t, Duration.zero, o.to - minClipLength);
  }

  void setOverlayTo(int i, Duration t) {
    final o = overlays[i];
    o.to = t < o.from + minClipLength ? o.from + minClipLength : t;
  }

  static Duration _clamp(Duration v, Duration lo, Duration hi) => v < lo ? lo : (v > hi ? hi : v);

  Map<String, dynamic> toJson() => {
        'version': version,
        if (name != null) 'name': name,
        'clips': clips.map((c) => c.toJson()).toList(),
        'audio': audio.map((a) => a.toJson()).toList(),
        'overlays': overlays.map((o) => o.toJson()).toList(),
        'subtitles': subtitles.map((s) => s.toJson()).toList(),
        'media': media.map((m) => m.toJson()).toList(),
        'subStyle': {'fontSize': subFontSize, 'color': subColor, 'background': subBackground, 'bottom': subBottom, if (subFontFamily != null) 'fontFamily': subFontFamily},
      };

  factory Project.fromJson(Map<String, dynamic> j) {
    final v = j['version'];
    if (v is! int || v < 1 || v > version) {
      throw FormatException('Unsupported project version: ${j['version']}');
    }
    final p = Project(
      clips: (j['clips'] as List).map((c) => Clip.fromJson(c as Map<String, dynamic>)).toList(),
      audio: ((j['audio'] as List?) ?? []).map((a) => AudioClip.fromJson(a as Map<String, dynamic>)).toList(),
      overlays: ((j['overlays'] as List?) ?? []).map((o) => OverlayItem.fromJson(o as Map<String, dynamic>)).toList(),
      subtitles: ((j['subtitles'] as List?) ?? []).map((s) => Subtitle.fromJson(s as Map<String, dynamic>)).toList(),
      media: ((j['media'] as List?) ?? []).map((m) => MediaItem.fromJson(m as Map<String, dynamic>)).toList(),
    );
    // Projects from before the media panel: list what the timeline already uses.
    if (j['media'] == null) {
      final seen = <String>{};
      for (final c in p.clips) {
        if (seen.add(c.path)) p.media.add(MediaItem(path: c.path, kind: MediaKind.video, duration: c.sourceDuration, width: c.width, height: c.height));
      }
      for (final a in p.audio) {
        if (seen.add(a.path)) p.media.add(MediaItem(path: a.path, kind: MediaKind.audio, duration: a.sourceDuration));
      }
      for (final o in p.overlays) {
        if (o.path != null && seen.add(o.path!)) p.media.add(MediaItem(path: o.path!, kind: MediaKind.image));
      }
    }
    p.name = j['name'] as String?;
    final st = j['subStyle'] as Map<String, dynamic>?;
    if (st != null) {
      p
        ..subFontSize = _d(st['fontSize'], 0.05)
        ..subColor = st['color'] as int? ?? 0xFFFFFFFF
        ..subBackground = st['background'] as int? ?? 0x99000000
        ..subBottom = _d(st['bottom'], 0.94)
        ..subFontFamily = st['fontFamily'] as String?;
    }
    return p;
  }

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());

  static Project decode(String text) => Project.fromJson(jsonDecode(text) as Map<String, dynamic>);
}

/// Import order: by recording time when both files have one, else by file name
/// (action cams number their chunks, e.g. GX010123, GX020123).
int compareImports(String pathA, DateTime? a, String pathB, DateTime? b) {
  if (a != null && b != null && a != b) return a.compareTo(b);
  return pathA.split(RegExp(r'[/\\]')).last.toLowerCase().compareTo(pathB.split(RegExp(r'[/\\]')).last.toLowerCase());
}
