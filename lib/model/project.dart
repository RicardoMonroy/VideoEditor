import 'dart:convert';

/// Shortest clip a trim or split may leave behind.
const minClipLength = Duration(milliseconds: 100);

/// A segment [start, end) of a source file placed on the main video track.
class Clip {
  Clip({required this.path, required this.start, required this.end, required this.sourceDuration});

  final String path;
  Duration start;
  Duration end;
  final Duration sourceDuration;

  Duration get length => end - start;

  Clip copy() => Clip(path: path, start: start, end: end, sourceDuration: sourceDuration);

  Map<String, dynamic> toJson() => {
        'path': path,
        'startUs': start.inMicroseconds,
        'endUs': end.inMicroseconds,
        'sourceUs': sourceDuration.inMicroseconds,
      };

  factory Clip.fromJson(Map<String, dynamic> j) => Clip(
        path: j['path'] as String,
        start: Duration(microseconds: j['startUs'] as int),
        end: Duration(microseconds: j['endUs'] as int),
        sourceDuration: Duration(microseconds: j['sourceUs'] as int),
      );
}

/// Where a sequence time falls: clip [index] at source time [source].
typedef ClipPos = ({int index, Duration source});

/// Editable project, saved as `.vproj` JSON. Media is referenced by path, never copied.
/// The main track is magnetic: clips play back to back with no gaps.
class Project {
  Project({List<Clip>? clips}) : clips = clips ?? [];

  static const version = 1;
  final List<Clip> clips;

  Duration get duration => clips.fold(Duration.zero, (sum, c) => sum + c.length);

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
        return (index: i, source: c.start + clamped);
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
  int move(int index, int delta) {
    final to = (index + delta).clamp(0, clips.length - 1);
    clips.insert(to, clips.removeAt(index));
    return to;
  }

  static Duration _clamp(Duration v, Duration lo, Duration hi) => v < lo ? lo : (v > hi ? hi : v);

  Map<String, dynamic> toJson() => {
        'version': version,
        'clips': clips.map((c) => c.toJson()).toList(),
      };

  factory Project.fromJson(Map<String, dynamic> j) {
    if (j['version'] != version) {
      throw FormatException('Unsupported project version: ${j['version']}');
    }
    return Project(
      clips: (j['clips'] as List).map((c) => Clip.fromJson(c as Map<String, dynamic>)).toList(),
    );
  }

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());

  static Project decode(String text) => Project.fromJson(jsonDecode(text) as Map<String, dynamic>);
}
