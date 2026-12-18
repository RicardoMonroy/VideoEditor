import 'dart:async';
import 'dart:math' as math;
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../model/project.dart';
import '../services/atomic_write.dart';
import '../services/export.dart';
import '../services/ffmpeg.dart';
import '../services/tracker.dart';
import 'stickers.dart';
import 'text_paint.dart';

/// Owns the project, the preview player and undo history.
/// The preview plays one source file at a time and hops between clips itself,
/// so trims and splits take effect without rebuilding a playlist.
class EditorController extends ChangeNotifier {
  EditorController() {
    final native = player.platform;
    // Exact (non-keyframe) seeks, so the preview shows the frame we cut at.
    if (native is NativePlayer) {
      unawaited(native.setProperty('hr-seek', 'yes'));
      unawaited(native.setProperty('volume-max', '${(maxVolume * 100).round()}'));
    }
    _subs = [
      player.stream.position.listen(_onPlayerPosition),
      player.stream.playing.listen((p) {
        playing = p || _stillTimer != null; // a still clip "plays" with the player paused
        if (!p) _syncAudio();
        notifyListeners();
      }),
    ];
  }

  final player = Player();
  late final List<StreamSubscription<Object>> _subs;

  Project project = Project();
  Duration position = Duration.zero;
  bool playing = false;
  /// Selected video clip; at most one of [selected] / [selectedAudio] / [selectedOverlay] is set.
  int? selected;
  int? selectedAudio;
  int? selectedOverlay;
  int? selectedSubtitle;

  /// Clip whose crop is being edited: the preview shows it uncropped with a frame to drag.
  int? cropping;
  bool recording = false;

  int? _loadedIndex;
  String? _loadedPath;
  bool _seeking = false;
  Duration? _pendingSeek;
  final _undo = <String>[], _redo = <String>[];
  // One preview player per extra sound; keyed by identity, pruned when sounds disappear.
  final _audioPlayers = <AudioClip, Player>{};
  final _recorder = AudioRecorder();

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  /// Records the current state as an undo step; any redo history is now stale.
  void _snapshot() {
    _undo.add(project.encode());
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
  }

  // ---- Playback ----

  /// Moves the playhead to sequence time [t]. Rapid calls (scrubbing) are coalesced.
  Future<void> seek(Duration t) async {
    _stopStill();
    if (_seeking) {
      _pendingSeek = t;
      return;
    }
    final pos = project.locate(t);
    if (pos == null) return;
    position = project.offsetOf(pos.index) + project.clips[pos.index].toLocal(pos.source);
    notifyListeners();
    await _show(pos.index, pos.source);
    final next = _pendingSeek;
    _pendingSeek = null;
    if (next != null) await seek(next);
  }

  Future<void> _show(int index, Duration source) async {
    // Image clips are drawn by the preview; the player just waits paused on the last video.
    if (project.clips[index].still) {
      _loadedIndex = index;
      if (player.state.playing) await player.pause();
      return;
    }
    _seeking = true;
    try {
      final path = project.clips[index].path;
      _loadedIndex = index;
      _applyClipAudio();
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

  /// Clip shown in the preview (colour adjustments are drawn by the preview widget).
  Clip? get currentClip {
    final i = _loadedIndex;
    return i == null || i >= project.clips.length ? null : project.clips[i];
  }

  /// Pushes the loaded clip's volume, sync and speed to the player.
  /// Rotation is drawn by the preview widget: mpv's video-rotate aborts media_kit's software renderer.
  void _applyClipAudio() {
    final c = currentClip;
    if (c == null) return;
    unawaited(player.setVolume(recording || c.muted ? 0 : c.volume * 100));
    unawaited(player.setRate(c.speed));
    final native = player.platform;
    if (native is NativePlayer) {
      unawaited(native.setProperty('audio-delay', (c.audioOffset.inMicroseconds / 1e6).toString()));
    }
  }

  /// Keeps each extra sound's player in step with the playhead.
  void _syncAudio() {
    final live = project.audio.toSet();
    for (final gone in _audioPlayers.keys.where((a) => !live.contains(a)).toList()) {
      unawaited(_audioPlayers.remove(gone)!.dispose());
    }
    for (final a in project.audio) {
      final want = playing && !recording && position >= a.at && position < a.until;
      final pl = _audioPlayers[a];
      if (!want) {
        if (pl != null && pl.state.playing) unawaited(pl.pause());
        continue;
      }
      final src = a.start + (position - a.at);
      if (pl == null) {
        final np = _audioPlayers[a] = Player();
        unawaited(np.open(Media(a.path), play: false).then((_) async {
          await np.seek(a.start + (position - a.at));
          if (playing) await np.play();
        }));
        continue;
      }
      unawaited(pl.setVolume(a.gainAt(position) * 100));
      // Re-seek only on real drift; constant small seeks would stutter.
      if ((pl.state.position - src).abs() > const Duration(milliseconds: 150)) unawaited(pl.seek(src));
      if (!pl.state.playing) unawaited(pl.play());
    }
  }

  // ---- Still (image) clips ----

  Timer? _stillTimer;
  late DateTime _stillT0;
  late Duration _stillPos0;

  /// Plays image clips by advancing the playhead with a clock; hands back to the player at the next video.
  void _startStill() {
    _stillT0 = DateTime.now();
    _stillPos0 = position;
    playing = true;
    _stillTimer ??= Timer.periodic(const Duration(milliseconds: 33), (_) {
      final i = _loadedIndex;
      if (i == null || i >= project.clips.length) return _stopStill();
      position = _stillPos0 + DateTime.now().difference(_stillT0);
      final end = project.offsetOf(i) + project.clips[i].length;
      if (position >= end) {
        if (i + 1 >= project.clips.length) {
          position = project.duration;
          _stopStill();
        } else if (project.clips[i + 1].still) {
          _loadedIndex = i + 1;
        } else {
          _stopStill();
          position = end;
          unawaited(_show(i + 1, project.clips[i + 1].start).then((_) => player.play()));
        }
      }
      _syncAudio();
      notifyListeners();
    });
  }

  void _stopStill() {
    if (_stillTimer == null) return;
    _stillTimer!.cancel();
    _stillTimer = null;
    playing = player.state.playing;
    _syncAudio();
    notifyListeners();
  }

  void _onPlayerPosition(Duration pos) {
    final i = _loadedIndex;
    if (_seeking || i == null || i >= project.clips.length) return;
    final c = project.clips[i];
    if (c.still) return; // stale player events while an image clip is showing
    if (pos >= c.end && playing) {
      if (i + 1 < project.clips.length) {
        final next = project.clips[i + 1];
        if (next.still) {
          position = project.offsetOf(i + 1);
          _loadedIndex = i + 1;
          _startStill(); // before pausing, so `playing` stays true
          unawaited(player.pause());
          return;
        }
        unawaited(_show(i + 1, next.start).then((_) => player.play()));
      } else {
        unawaited(player.pause());
        position = project.duration;
        notifyListeners();
      }
      return;
    }
    final clamped = pos < c.start ? c.start : (pos > c.end ? c.end : pos);
    position = project.offsetOf(i) + c.toLocal(clamped);
    if (recording && position >= project.duration - const Duration(milliseconds: 60)) unawaited(stopRecording());
    _syncAudio();
    notifyListeners();
  }

  Future<void> togglePlay() async {
    if (playing) {
      if (_stillTimer != null) return _stopStill();
      return player.pause();
    }
    if (project.clips.isEmpty) return;
    // Restart from the beginning when parked at the end.
    if (position >= project.duration - const Duration(milliseconds: 50)) await seek(Duration.zero);
    if (currentClip?.still ?? false) return _startStill();
    await player.play();
  }

  /// Steps exactly one frame forward or back (mpv frame-step), crossing clip edges.
  Future<void> stepFrame(int dir) async {
    final i = _loadedIndex;
    if (i == null) return;
    if (project.clips[i].still) return seek(position + Duration(milliseconds: dir * 33)); // one 30 fps frame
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
    _snapshot();
    change();
    _afterEdit();
  }

  void _afterEdit() {
    if (selected != null && selected! >= project.clips.length) selected = null;
    if (selectedAudio != null && selectedAudio! >= project.audio.length) selectedAudio = null;
    if (selectedOverlay != null && selectedOverlay! >= project.overlays.length) selectedOverlay = null;
    if (selectedSubtitle != null && selectedSubtitle! >= project.subtitles.length) selectedSubtitle = null;
    _applyClipAudio();
    if (position > project.duration) position = project.duration;
    notifyListeners();
    unawaited(_autosave());
    unawaited(seek(position));
  }

  void undo() {
    if (_undo.isEmpty) return;
    _redo.add(project.encode());
    project = Project.decode(_undo.removeLast());
    _loadedIndex = null;
    _afterEdit();
  }

  void redo() {
    if (_redo.isEmpty) return;
    _undo.add(project.encode());
    project = Project.decode(_redo.removeLast());
    _loadedIndex = null;
    _afterEdit();
  }

  static const _imageExt = {'png', 'jpg', 'jpeg', 'webp', 'gif', 'bmp', 'heic', 'heif'};

  /// Adds files to the media panel (not the timeline), in recording order so action-cam chunks line up,
  /// skipping ones already there. Returns files that could not be read.
  Future<List<String>> importMedia(List<String> paths) async {
    final failed = <String>[];
    final items = <MediaItem>[];
    for (final p in paths) {
      if (project.media.any((m) => m.path == p)) continue;
      try {
        if (_imageExt.contains(p.split('.').last.toLowerCase())) {
          items.add(MediaItem(path: p, kind: MediaKind.image));
          continue;
        }
        final info = await probe(p);
        final kind = info.hasVideo ? MediaKind.video : (info.hasAudio ? MediaKind.audio : throw const FormatException('no media'));
        items.add(MediaItem(
            path: p, kind: kind, duration: info.duration, width: info.width, height: info.height, created: info.created));
      } catch (_) {
        failed.add(p);
      }
    }
    items.sort((a, b) => compareImports(a.path, a.created, b.path, b.created));
    if (items.isNotEmpty) _edit(() => project.media.addAll(items));
    return failed;
  }

  void removeMedia(MediaItem m) => _edit(() => project.media.remove(m));

  /// Whether [m] is used anywhere on the timeline.
  bool onTimeline(MediaItem m) =>
      project.clips.any((c) => c.path == m.path) ||
      project.audio.any((a) => a.path == m.path) ||
      project.overlays.any((o) => o.path == m.path);

  Clip _clipOf(MediaItem m) =>
      Clip(path: m.path, start: Duration.zero, end: m.duration, sourceDuration: m.duration, width: m.width, height: m.height);

  /// Puts [m] on the timeline at the playhead: videos into the track (splitting a take if the playhead is
  /// mid-clip), sounds on an audio lane, images over the picture.
  Future<void> addMedia(MediaItem m) async {
    switch (m.kind) {
      case MediaKind.video:
        _edit(() {
          selected = project.insertAt(_clipOf(m), position);
          selectedAudio = selectedOverlay = selectedSubtitle = null;
          position = project.offsetOf(selected!);
        });
      case MediaKind.audio:
        _edit(() {
          project.audio.add(AudioClip(path: m.path, start: Duration.zero, end: m.duration, sourceDuration: m.duration, at: position));
          selectedAudio = project.audio.length - 1;
          selected = selectedOverlay = selectedSubtitle = null;
        });
      case MediaKind.image:
        await addImage(m.path);
    }
  }

  /// Appends [m] (a video) after the last clip.
  void appendVideo(MediaItem m) => _edit(() {
        project.clips.add(_clipOf(m));
        selected = project.clips.length - 1;
        selectedAudio = selectedOverlay = selectedSubtitle = null;
      });

  /// Inserts image [path] into the video track at the playhead, full screen for 3 s (stretch it with its handles).
  Future<void> insertStill(String path) async {
    var w = 0, h = 0;
    try {
      final info = await probe(path);
      (w, h) = (info.width, info.height);
    } catch (_) {}
    _edit(() {
      selected = project.insertAt(Clip.still(path, width: w, height: h), position);
      selectedAudio = selectedOverlay = selectedSubtitle = null;
      position = project.offsetOf(selected!);
    });
  }

  /// Appends every video in the panel that isn't on the timeline yet, in panel order (e.g. a whole ride).
  void addAllVideos() {
    final todo = project.media.where((m) => m.kind == MediaKind.video && !onTimeline(m)).toList();
    if (todo.isNotEmpty) _edit(() => project.clips.addAll(todo.map(_clipOf)));
  }

  /// Starts editing clip [index]'s crop, moving the playhead onto it so it is what the preview shows.
  void startCrop(int index) {
    cropping = index;
    final from = project.offsetOf(index);
    if (position < from || position >= from + project.clips[index].length) unawaited(seek(from));
    notifyListeners();
  }

  void endCrop() {
    cropping = null;
    notifyListeners();
  }

  /// Live crop drag (wrap in [beginTrim]/[endTrim]); see [movedCrop].
  void dragCrop(int index, double dx, double dy, {bool l = false, bool t = false, bool r = false, bool b = false}) {
    final c = project.clips[index];
    c.crop = movedCrop(c.crop, dx, dy, l: l, t: t, r: r, b: b);
    notifyListeners();
  }

  void select(int? index) {
    if (index != cropping) cropping = null;
    selected = index;
    selectedAudio = selectedOverlay = selectedSubtitle = null;
    notifyListeners();
  }

  void selectAudio(int? index) {
    cropping = null;
    selectedAudio = index;
    selected = selectedOverlay = selectedSubtitle = null;
    notifyListeners();
  }

  void selectOverlay(int? index) {
    cropping = null;
    selectedOverlay = index;
    selected = selectedAudio = selectedSubtitle = null;
    notifyListeners();
  }

  void selectSubtitle(int? index) {
    cropping = null;
    selectedSubtitle = index;
    selected = selectedAudio = selectedOverlay = null;
    notifyListeners();
  }

  // ---- Subtitles ----

  void _sortSubtitles() {
    final sel = selectedSubtitle == null ? null : project.subtitles[selectedSubtitle!];
    project.subtitles.sort((a, b) => a.from.compareTo(b.from));
    if (sel != null) selectedSubtitle = project.subtitles.indexOf(sel);
  }

  /// Adds a 2 s subtitle at the playhead.
  void addSubtitle(String text) => _edit(() {
        final s = Subtitle(position, position + const Duration(seconds: 2), text);
        project.subtitles.add(s);
        selected = selectedAudio = selectedOverlay = null;
        selectedSubtitle = project.subtitles.indexOf(s);
        _sortSubtitles();
      });

  void editSubtitle(int i, String text) => _edit(() => project.subtitles[i].text = text);

  /// Sets subtitle [i]'s start or end to the playhead.
  void subtitleEdgeHere(int i, {required bool start}) => _edit(() {
        final s = project.subtitles[i];
        if (start && position < s.to - minClipLength) s.from = position;
        if (!start && position > s.from + minClipLength) s.to = position;
        _sortSubtitles();
      });

  /// Loads SRT lines; [replace] drops the current ones first. Returns how many were read.
  int importSrt(String text, {bool replace = false}) {
    final subs = parseSrt(text);
    if (subs.isEmpty) return 0;
    _edit(() {
      if (replace) project.subtitles.clear();
      project.subtitles.addAll(subs);
      selectedSubtitle = null;
      _sortSubtitles();
    });
    return subs.length;
  }

  void dragSubtitleMove(int i, Duration d) {
    final s = project.subtitles[i];
    if (s.from + d < Duration.zero) d = -s.from;
    s
      ..from += d
      ..to += d;
    notifyListeners();
  }

  void dragSubtitleFrom(int i, Duration d) {
    final s = project.subtitles[i];
    final f = s.from + d;
    s.from = f < Duration.zero ? Duration.zero : (f > s.to - minClipLength ? s.to - minClipLength : f);
    notifyListeners();
  }

  void dragSubtitleTo(int i, Duration d) {
    final s = project.subtitles[i];
    final t = s.to + d;
    s.to = t < s.from + minClipLength ? s.from + minClipLength : t;
    notifyListeners();
  }

  // ---- Overlays ----

  static const _defaultOverlayLength = Duration(seconds: 3);

  int _addOverlay(OverlayItem o) {
    _edit(() {
      project.overlays.add(o);
      selected = selectedAudio = selectedSubtitle = null;
      selectedOverlay = project.overlays.length - 1;
    });
    return project.overlays.length - 1;
  }

  ({Duration from, Duration to}) _newRange() {
    var to = position + _defaultOverlayLength;
    if (to > project.duration && project.duration - position >= minClipLength) to = project.duration;
    return (from: position, to: to);
  }

  /// Adds a text box at the playhead. Returns its index.
  int addText(String text) {
    final r = _newRange();
    final o = OverlayItem(
        kind: OverlayKind.text, from: r.from, to: r.to, w: 0.6, h: 0.1, keys: [Keyframe(r.from, 0.2, 0.75)], text: text);
    o.setSize(o.w, fitTextHeight(o, project.aspect));
    return _addOverlay(o);
  }

  /// Adds an image/sticker at the playhead, keeping its aspect ratio. Null if the file isn't an image.
  Future<int?> addImage(String path) async {
    final double ratio; // image height / width
    try {
      final codec = await ui.instantiateImageCodec(await File(path).readAsBytes());
      final img = (await codec.getNextFrame()).image;
      ratio = img.height / img.width;
      img.dispose();
    } catch (_) {
      return null;
    }
    final r = _newRange();
    const w = 0.3;
    final h = (w * project.aspect * ratio).clamp(0.02, 1.0);
    return _addOverlay(OverlayItem(
        kind: OverlayKind.image, from: r.from, to: r.to, w: w, h: h, keys: [Keyframe(r.from, (1 - w) / 2, (1 - h) / 2)], path: path));
  }

  /// Floating info card (rounded, shadowed, icon on the left, mixed formatting), like YouTube explainer callouts.
  int addCard(String text) {
    final r = _newRange();
    final o = OverlayItem(
      kind: OverlayKind.text,
      from: r.from,
      to: r.to,
      w: 0.46,
      h: 0.12,
      keys: [Keyframe(r.from, 0.04, 0.06)],
      text: text,
      fontSize: 0.045,
      bold: false,
      background: 0xF2161A22,
      radius: 0.03,
      shadow: true,
      alignLeft: true,
      iconSticker: 'star',
      fade: const Duration(milliseconds: 300),
    );
    o.setSize(o.w, fitTextHeight(o, project.aspect));
    return _addOverlay(o);
  }

  /// Big centered title that fades in and out.
  int addTitle(String text) {
    final r = _newRange();
    final o = OverlayItem(
      kind: OverlayKind.text,
      from: r.from,
      to: r.to,
      w: 0.8,
      h: 0.2,
      keys: [Keyframe(r.from, 0.1, 0.4)],
      text: text,
      fontSize: 0.11,
      background: 0x00000000,
      fade: const Duration(milliseconds: 700),
    );
    o.setSize(o.w, fitTextHeight(o, project.aspect));
    o.setPos(r.from, 0.1, (1 - o.h) / 2);
    return _addOverlay(o);
  }

  /// Adds built-in sticker [key] at the playhead, centered, with its own proportions and colour.
  int addSticker(String key) {
    final def = stickerDef(key)!;
    final r = _newRange();
    final w = (0.16 * math.sqrt(def.aspect)).clamp(0.08, 0.6);
    final h = (w * project.aspect / def.aspect).clamp(0.02, 1.0);
    return _addOverlay(OverlayItem(
      kind: OverlayKind.sticker,
      from: r.from,
      to: r.to,
      w: w,
      h: h,
      keys: [Keyframe(r.from, (1 - w) / 2, (1 - h) / 2)],
      sticker: key,
      color: def.color,
      outline: def.icon != null, // glyphs need an edge to read over footage; badges have their own
    ));
  }

  int addPixelate() {
    final r = _newRange();
    return _addOverlay(
        OverlayItem(kind: OverlayKind.pixelate, from: r.from, to: r.to, w: 0.25, h: 0.25, keys: [Keyframe(r.from, 0.375, 0.375)]));
  }

  /// Live drag of a box in the preview (wrap in [beginTrim]/[endTrim]). Deltas are normalized.
  void moveOverlay(int i, double dx, double dy) {
    final o = project.overlays[i];
    final p = o.posAt(position);
    o.setPos(position, p.x + dx, p.y + dy);
    notifyListeners();
  }

  void resizeOverlay(int i, double dw, double dh) {
    final o = project.overlays[i];
    // Stickers keep their proportions on screen; text height follows its wrapped content, not the drag.
    final ratio = stickerDef(o.sticker)?.aspect ?? 1;
    final nw = o.w + (o.kind == OverlayKind.sticker ? (dw + dh / project.aspect * ratio) / 2 : dw);
    o.setSize(nw, o.kind == OverlayKind.sticker ? nw * project.aspect / ratio : o.h + dh);
    if (o.kind == OverlayKind.text) o.setSize(o.w, fitTextHeight(o, project.aspect));
    notifyListeners();
  }

  /// Live rotation (wrap in [beginTrim]/[endTrim]); snaps to right angles within 4°, range -180..180.
  void rotateOverlay(int i, double degrees) {
    var a = (degrees + 180) % 360 - 180;
    final right = (a / 90).round() * 90.0;
    if ((a - right).abs() < 4) a = right == 180 ? -180 : right;
    project.overlays[i].angle = a;
    notifyListeners();
  }

  void editText(int i, String text) => _edit(() {
        final o = project.overlays[i]..text = text;
        o.setSize(o.w, fitTextHeight(o, project.aspect));
      });

  /// Refits a text box after a style change made through [live] or [change].
  void refitText(int i) {
    final o = project.overlays[i];
    if (o.kind == OverlayKind.text) o.setSize(o.w, fitTextHeight(o, project.aspect));
  }

  /// Follows what is under overlay [i]'s box at the playhead through the overlay's whole time range,
  /// replacing its keyframes. Returns how many keyframes were made and the span tracked;
  /// outside that span the object was lost and the box holds its last known place.
  Future<({int keys, Duration from, Duration to})> autoTrack(int i) async {
    final o = project.overlays[i];
    final at = position < o.from ? o.from : (position >= o.to ? o.to - const Duration(milliseconds: 1) : position);
    final range = AnalysisRange(o.from, o.to);
    final a = await renderAnalysis(project, range);
    if (a.frames.isEmpty) throw StateError('No frames rendered');
    final start = ((at - o.from).inMicroseconds * range.fps / 1e6).round().clamp(0, a.frames.length - 1);
    final p = o.posAt(at);
    final bw = (o.w * a.w).round(), bh = (o.h * a.h).round();
    final frames = a.frames, w = a.w, h = a.h;
    final x0 = (p.x * w).round().clamp(0, w - bw), y0 = (p.y * h).round().clamp(0, h - bh);
    // Off the UI thread: a few seconds of matching on a phone would freeze the app.
    final path = await Isolate.run(() => trackBox(frames, w, h, start, x0, y0, bw, bh));

    final idx = [for (var k = 0; k < path.length; k++) if (path[k] != null) k];
    Duration tAt(int k) => o.from + Duration(microseconds: (k * 1e6 / range.fps).round());
    final ts = [for (final k in idx) tAt(k).inMicroseconds / 1e6];
    final xs = [for (final k in idx) path[k]!.$1 / w];
    final ys = [for (final k in idx) path[k]!.$2 / h];
    final kept = simplifyTrack(ts, xs, ys, 0.008); // ~2.5 px at analysis size: above match jitter
    _edit(() {
      o.keys
        ..clear()
        ..addAll([for (final j in kept) Keyframe(tAt(idx[j]), xs[j], ys[j])]);
      o.animated = true;
    });
    return (keys: kept.length, from: tAt(idx.first), to: tAt(idx.last));
  }

  void removeKeyframeHere(int i) {
    final o = project.overlays[i];
    final k = o.keyAt(position);
    if (k < 0 || o.keys.length < 2) return;
    _edit(() => o.keys.removeAt(k));
  }

  // Timeline bar drags.
  void dragOverlayMove(int i, Duration delta) {
    project.overlays[i].shift(delta);
    notifyListeners();
  }

  void dragOverlayFrom(int i, Duration delta) {
    project.setOverlayFrom(i, project.overlays[i].from + delta);
    notifyListeners();
  }

  void dragOverlayTo(int i, Duration delta) {
    project.setOverlayTo(i, project.overlays[i].to + delta);
    notifyListeners();
  }

  void splitAtPlayhead() {
    final p = project.locate(position);
    if (p == null) return;
    _snapshot();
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
    final si = selectedSubtitle;
    if (si != null) {
      _edit(() {
        project.subtitles.removeAt(si);
        selectedSubtitle = null;
      });
      return;
    }
    final oi = selectedOverlay;
    if (oi != null) {
      _edit(() {
        project.overlays.removeAt(oi);
        selectedOverlay = null;
      });
      return;
    }
    final ai = selectedAudio;
    if (ai != null) {
      _edit(() {
        project.audio.removeAt(ai);
        selectedAudio = null;
      });
      return;
    }
    final i = selected;
    if (i == null) return;
    _edit(() {
      project.remove(i);
      selected = null;
      position = project.offsetOf(i.clamp(0, project.clips.length));
    });
  }

  /// Live reorder while dragging the selected clip (wrap in [beginTrim]/[endTrim] for one undo step).
  void dragReorder(int delta) {
    final i = selected;
    if (i == null) return;
    selected = project.move(i, delta);
    _loadedIndex = null;
    position = project.offsetOf(selected!);
    notifyListeners();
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
    _snapshot();
  }

  void dragStart(int index, Duration delta) {
    final c = project.clips[index];
    project.setStart(index, c.start + delta * c.speed); // drag is in timeline time
    position = project.offsetOf(index);
    notifyListeners();
    unawaited(_showCoalesced(index, c.start));
  }

  void dragEnd(int index, Duration delta) {
    final c = project.clips[index];
    project.setEnd(index, c.end + delta * c.speed);
    position = project.offsetOf(index) + c.length;
    notifyListeners();
    // Show the last frame kept, not the first one dropped.
    unawaited(_showCoalesced(index, c.end - const Duration(milliseconds: 1)));
  }

  // Extra sound drags: body moves it, edges trim it.
  void dragAudioMove(int i, Duration delta) {
    project.moveAudio(i, project.audio[i].at + delta);
    notifyListeners();
  }

  void dragAudioStart(int i, Duration delta) {
    project.setAudioStart(i, project.audio[i].start + delta);
    notifyListeners();
  }

  void dragAudioEnd(int i, Duration delta) {
    project.setAudioEnd(i, project.audio[i].end + delta);
    notifyListeners();
  }

  /// Applies a property change as one undo step (buttons, toggles).
  void change(void Function(Project p) f) => _edit(() => f(project));

  /// Live property change (slider drag): wrap a series in [beginTrim]/[endTrim].
  void live(void Function(Project p) f) {
    f(project);
    _applyClipAudio();
    notifyListeners();
  }

  void endTrim() {
    if (selectedSubtitle != null) _sortSubtitles();
    if (_undo.isNotEmpty && _undo.last == project.encode()) _undo.removeLast();
    _afterEdit();
  }

  Future<void> _showCoalesced(int index, Duration source) async {
    if (_seeking) return; // next drag update will catch up
    await _show(index, source);
  }

  // ---- Voice recording ----

  /// Records the mic from the playhead while the video plays silently (avoids echo without headphones).
  /// Returns false if mic permission is denied.
  Future<bool> startRecording() async {
    if (recording || project.clips.isEmpty) return true;
    if (!await _recorder.hasPermission()) return false;
    final dir = await Directory('${(await getApplicationSupportDirectory()).path}/recordings').create(recursive: true);
    final path = '${dir.path}/voz_${DateTime.now().millisecondsSinceEpoch}.m4a';
    if (position >= project.duration - const Duration(milliseconds: 100)) await seek(Duration.zero);
    recording = true;
    _applyClipAudio();
    // Start the picture first so the voice is captured over moving video.
    await player.play();
    if (!player.state.playing) {
      await player.stream.playing.firstWhere((p) => p).timeout(const Duration(seconds: 2), onTimeout: () => true);
    }
    try {
      await _recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc), path: path);
    } catch (_) {
      recording = false;
      await player.pause();
      _applyClipAudio();
      rethrow;
    }
    notifyListeners();
    return true;
  }

  Future<void> stopRecording() async {
    if (!recording) return;
    recording = false;
    // Anchor the take by its end: capture stops when stop() is called, but its start lags start()
    // by a variable amount (measured ~0.2 s with parecord), so the start is not a reliable anchor.
    final stopAt = position;
    final path = await _recorder.stop();
    await player.pause();
    _applyClipAudio();
    notifyListeners();
    if (path == null) return;
    final info = await probe(path);
    final at = stopAt - info.duration;
    _edit(() {
      project.audio.add(AudioClip(
          path: path, start: Duration.zero, end: info.duration, sourceDuration: info.duration, at: at < Duration.zero ? Duration.zero : at));
      selected = selectedOverlay = selectedSubtitle = null;
      selectedAudio = project.audio.length - 1;
    });
  }

  /// Fills in frame sizes for clips saved before sizes were stored (project v1/v2).
  Future<void> _fillSizes(Project p) async {
    for (final c in p.clips.where((c) => c.width == 0)) {
      try {
        final info = await probe(c.path);
        c
          ..width = info.width
          ..height = info.height;
      } catch (_) {}
    }
  }

  // ---- Project file ----

  /// File the open project autosaves to; null on the home screen.
  File? file;

  /// Media files [p] uses that no longer exist (e.g. Android cleared the picker's cache).
  static List<String> missingMedia(Project p) => {
        for (final c in p.clips) c.path,
        for (final a in p.audio) a.path,
        for (final o in p.overlays)
          if (o.path != null) o.path!,
      }.where((path) => !File(path).existsSync()).toList();

  /// Opens [p] (stored in [f]) for editing. With [dropMissing], media that no longer exists is removed;
  /// the caller asks the user first, since the next autosave makes that permanent.
  Future<void> open(File f, Project p, {bool dropMissing = false}) async {
    if (dropMissing) {
      final gone = missingMedia(p).toSet();
      p.clips.removeWhere((c) => gone.contains(c.path));
      p.audio.removeWhere((a) => gone.contains(a.path));
      p.overlays.removeWhere((o) => gone.contains(o.path));
    }
    await _fillSizes(p);
    file = f;
    project = p;
    _undo.clear();
    _redo.clear();
    selected = selectedAudio = selectedOverlay = selectedSubtitle = null;
    position = Duration.zero;
    _loadedIndex = null;
    _loadedPath = null;
    if (p.clips.isNotEmpty) await seek(Duration.zero);
    notifyListeners();
  }

  /// Saves and leaves the project, back to the home screen.
  Future<void> close() async {
    if (recording) await stopRecording();
    await player.stop();
    await _autosave();
    // A project left with no clips has nothing worth keeping; don't litter the home screen with it.
    if (project.clips.isEmpty && project.media.isEmpty && file != null && await file!.exists()) await file!.delete();
    for (final pl in _audioPlayers.values) {
      unawaited(pl.dispose());
    }
    _audioPlayers.clear();
    file = null;
    project = Project();
    _undo.clear();
    _redo.clear();
    selected = selectedAudio = selectedOverlay = selectedSubtitle = null;
    position = Duration.zero;
    _loadedIndex = null;
    _loadedPath = null;
    notifyListeners();
  }

  void rename(String name) => _edit(() => project.name = name.trim().isEmpty ? null : name.trim());

  // ---- Autosave ----

  Future<void> _saving = Future.value();

  /// True while a save is pending, for the "Guardando…" / "Guardado" hint.
  bool saving = false;

  /// Queues a save of the current project to [file]. Saves run one at a time so an older
  /// snapshot can never land after a newer one; a failed save is logged, not fatal.
  Future<void> _autosave() {
    final f = file;
    if (f == null) return _saving;
    final text = project.encode();
    saving = true;
    return _saving = _saving.then((_) async {
      try {
        await writeAtomic(f, text);
      } catch (e) {
        debugPrint('Autosave failed: $e');
      }
      saving = false;
      if (!_disposed) notifyListeners();
    });
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _stillTimer?.cancel();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(player.dispose());
    for (final pl in _audioPlayers.values) {
      unawaited(pl.dispose());
    }
    unawaited(_recorder.dispose());
    super.dispose();
  }
}
