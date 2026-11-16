import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import '../model/project.dart';
import '../services/ffmpeg.dart';

/// Owns the project, the preview player and undo history.
/// The preview plays one source file at a time and hops between clips itself,
/// so trims and splits take effect without rebuilding a playlist.
class EditorController extends ChangeNotifier {
  EditorController() {
    final native = player.platform;
    // Exact (non-keyframe) seeks, so the preview shows the frame we cut at.
    if (native is NativePlayer) unawaited(native.setProperty('hr-seek', 'yes'));
    _subs = [
      player.stream.position.listen(_onPlayerPosition),
      player.stream.playing.listen((p) {
        playing = p;
        notifyListeners();
      }),
    ];
  }

  final player = Player();
  late final List<StreamSubscription<Object>> _subs;

  Project project = Project();
  Duration position = Duration.zero;
  bool playing = false;
  int? selected;

  int? _loadedIndex;
  String? _loadedPath;
  bool _seeking = false;
  Duration? _pendingSeek;
  final _undo = <String>[];

  bool get canUndo => _undo.isNotEmpty;

  // ---- Playback ----

  /// Moves the playhead to sequence time [t]. Rapid calls (scrubbing) are coalesced.
  Future<void> seek(Duration t) async {
    if (_seeking) {
      _pendingSeek = t;
      return;
    }
    final pos = project.locate(t);
    if (pos == null) return;
    position = project.offsetOf(pos.index) + (pos.source - project.clips[pos.index].start);
    notifyListeners();
    await _show(pos.index, pos.source);
    final next = _pendingSeek;
    _pendingSeek = null;
    if (next != null) await seek(next);
  }

  Future<void> _show(int index, Duration source) async {
    _seeking = true;
    try {
      final path = project.clips[index].path;
      _loadedIndex = index;
      if (path != _loadedPath) {
        _loadedPath = path;
        await player.open(Media(path), play: false);
        if (player.state.duration <= Duration.zero) {
          await player.stream.duration.firstWhere((d) => d > Duration.zero).timeout(const Duration(seconds: 5), onTimeout: () => Duration.zero);
        }
      }
      await player.seek(source);
    } finally {
      _seeking = false;
    }
  }

  void _onPlayerPosition(Duration pos) {
    final i = _loadedIndex;
    if (_seeking || i == null || i >= project.clips.length) return;
    final c = project.clips[i];
    if (pos >= c.end && playing) {
      if (i + 1 < project.clips.length) {
        unawaited(_show(i + 1, project.clips[i + 1].start).then((_) => player.play()));
      } else {
        unawaited(player.pause());
        position = project.duration;
        notifyListeners();
      }
      return;
    }
    final clamped = pos < c.start ? c.start : (pos > c.end ? c.end : pos);
    position = project.offsetOf(i) + (clamped - c.start);
    notifyListeners();
  }

  Future<void> togglePlay() async {
    if (playing) return player.pause();
    if (project.clips.isEmpty) return;
    // Restart from the beginning when parked at the end.
    if (position >= project.duration - const Duration(milliseconds: 50)) await seek(Duration.zero);
    await player.play();
  }

  /// Steps exactly one frame forward or back (mpv frame-step), crossing clip edges.
  Future<void> stepFrame(int dir) async {
    final i = _loadedIndex;
    if (i == null) return;
    await player.pause();
    final c = project.clips[i];
    final src = project.locate(position)?.source ?? c.start;
    // At an edge, frame-step would leave the clip; jump to the neighbour instead.
    if (dir > 0 && i + 1 < project.clips.length && c.end - src < const Duration(milliseconds: 45)) {
      return seek(project.offsetOf(i + 1));
    }
    if (dir < 0 && i > 0 && src - c.start < const Duration(milliseconds: 5)) {
      return seek(project.offsetOf(i) - const Duration(milliseconds: 40));
    }
    final native = player.platform;
    if (native is NativePlayer) await native.command([dir > 0 ? 'frame-step' : 'frame-back-step']);
  }

  Future<void> jump(Duration delta) => seek(position + delta);

  // ---- Editing ----

  void _edit(void Function() change) {
    _undo.add(project.encode());
    if (_undo.length > 100) _undo.removeAt(0);
    change();
    _afterEdit();
  }

  void _afterEdit() {
    if (selected != null && selected! >= project.clips.length) selected = null;
    if (position > project.duration) position = project.duration;
    notifyListeners();
    unawaited(_autosave());
    unawaited(seek(position));
  }

  void undo() {
    if (_undo.isEmpty) return;
    project = Project.decode(_undo.removeLast());
    _loadedIndex = null;
    _afterEdit();
  }

  /// Probes and appends [paths] to the end of the track. Returns files that could not be read.
  Future<List<String>> importVideos(List<String> paths) async {
    final failed = <String>[];
    final clips = <Clip>[];
    for (final p in paths) {
      try {
        final info = await probe(p);
        clips.add(Clip(path: p, start: Duration.zero, end: info.duration, sourceDuration: info.duration));
      } catch (_) {
        failed.add(p);
      }
    }
    if (clips.isNotEmpty) _edit(() => project.clips.addAll(clips));
    return failed;
  }

  void select(int? index) {
    selected = index;
    notifyListeners();
  }

  void splitAtPlayhead() {
    final p = project.locate(position);
    if (p == null) return;
    _undo.add(project.encode());
    if (!project.split(position)) {
      _undo.removeLast(); // too close to a clip edge
      return;
    }
    selected = p.index + 1;
    _afterEdit();
  }

  /// Trims the clip under the playhead so it starts at the current frame.
  void startHere() {
    final p = project.locate(position);
    if (p == null) return;
    _edit(() {
      project.setStart(p.index, p.source);
      selected = p.index;
      position = project.offsetOf(p.index);
    });
  }

  /// Trims the clip under the playhead so it ends at the current frame.
  void endHere() {
    final p = project.locate(position);
    if (p == null) return;
    _edit(() {
      project.setEnd(p.index, p.source);
      selected = p.index;
    });
  }

  void deleteSelected() {
    final i = selected;
    if (i == null) return;
    _edit(() {
      project.remove(i);
      selected = null;
      position = project.offsetOf(i.clamp(0, project.clips.length));
    });
  }

  void moveSelected(int delta) {
    final i = selected;
    if (i == null) return;
    _edit(() {
      selected = project.move(i, delta);
      position = project.offsetOf(selected!);
    });
  }

  // Handle drags: one undo entry per drag, preview follows the edge being moved.
  void beginTrim() {
    unawaited(player.pause());
    _undo.add(project.encode());
  }

  void dragStart(int index, Duration delta) {
    final c = project.clips[index];
    project.setStart(index, c.start + delta);
    position = project.offsetOf(index);
    notifyListeners();
    unawaited(_showCoalesced(index, c.start));
  }

  void dragEnd(int index, Duration delta) {
    final c = project.clips[index];
    project.setEnd(index, c.end + delta);
    position = project.offsetOf(index) + c.length;
    notifyListeners();
    // Show the last frame kept, not the first one dropped.
    unawaited(_showCoalesced(index, c.end - const Duration(milliseconds: 1)));
  }

  void endTrim() {
    if (_undo.isNotEmpty && _undo.last == project.encode()) _undo.removeLast();
    _afterEdit();
  }

  Future<void> _showCoalesced(int index, Duration source) async {
    if (_seeking) return; // next drag update will catch up
    await _show(index, source);
  }

  void newProject() => _edit(() {
        project = Project();
        selected = null;
        position = Duration.zero;
        _loadedIndex = null;
      });

  void loadProject(Project p) => _edit(() {
        project = p;
        selected = null;
        position = Duration.zero;
        _loadedIndex = null;
      });

  // ---- Autosave ----

  static Future<File> _autosaveFile() async => File('${(await getApplicationSupportDirectory()).path}/autosave.vproj');

  Future<void> _autosave() async {
    final f = await _autosaveFile();
    // Write then rename so a crash mid-write never corrupts the last good save.
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(project.encode());
    await tmp.rename(f.path);
  }

  /// Restores the last session, dropping clips whose source file is gone.
  Future<void> restore() async {
    try {
      final f = await _autosaveFile();
      if (!await f.exists()) return;
      final p = Project.decode(await f.readAsString());
      p.clips.removeWhere((c) => !File(c.path).existsSync());
      project = p;
      if (p.clips.isNotEmpty) await seek(Duration.zero);
      notifyListeners();
    } catch (e) {
      debugPrint('Autosave restore failed: $e');
    }
  }

  @override
  void dispose() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(player.dispose());
    super.dispose();
  }
}
