import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart' as ui show Clip;

import '../model/project.dart';
import '../services/thumbs.dart';
import '../services/waveform.dart';
import 'editor_controller.dart';
import 'stickers.dart';
import 'text_paint.dart';

/// Scrolling filmstrip with a fixed center playhead: drag the strip to scrub.
/// Tap a clip to select it; drag its edge handles to trim.
/// Extra sounds sit in lanes below; a selected sound can also be dragged to move it.
class Timeline extends StatefulWidget {
  const Timeline({super.key, required this.c, this.compact = false, this.maxHeight});
  final EditorController c;

  /// Slimmer tracks for short screens.
  final bool compact;

  /// Above this height the tracks scroll vertically instead of pushing the video off screen.
  final double? maxHeight;

  @override
  State<Timeline> createState() => TimelineState();
}

class TimelineState extends State<Timeline> {
  // Track sizes; slimmer in [Timeline.compact] so short screens (phone held sideways) keep room for the video.
  bool get _compact => widget.compact;
  double get height => _compact ? 46 : 72;
  double get laneH => _compact ? 28 : 40;
  double get gap => _compact ? 3 : 6;

  static const handleW = 18.0;
  static const thumbW = 56.0;
  // shortcut: thumbnails per clip are capped, so very long clips get stretched frames; upgrade to lazy tiles if it bothers.
  static const maxThumbs = 40;

  // Track colours, one per kind of item, so the timeline reads at a glance (as in pro editors).
  static const _audioColor = Color(0xFF1C6B4C), _subtitleColor = Color(0xFF2A5470);
  static Color _overlayColor(OverlayKind k) => switch (k) {
    OverlayKind.text => const Color(0xFF5A3EA6),
    OverlayKind.sticker => const Color(0xFF9A5A12),
    OverlayKind.image => const Color(0xFF8C2E62),
    OverlayKind.pixelate => const Color(0xFF3C4B5B),
  };
  static const playheadColor = Color(0xFFFF4D6D);
  double get rulerH => _compact ? 20 : 24;
  double get headerW => _compact ? 32 : 40;

  final _scroll = ScrollController();
  double pps = 40; // pixels per second
  double _viewport = 400;
  double _reorderDx = 0;

  /// Zoom so the whole project fits the visible width.
  void fit() {
    final secs = widget.c.project.extent.inMicroseconds / 1e6;
    if (secs > 0) _setPps(_viewport * 0.9 / secs);
  }

  /// Scroll offset. While the layout changes (window resized across a breakpoint) the keyed timeline is
  /// briefly attached to two scroll views, where [ScrollController.offset] throws; the newest one wins.
  double get _offset => _scroll.hasClients ? _scroll.positions.last.pixels : 0;

  void _seekAtRuler(double dx) {
    final t = (_offset + dx - _viewport / 2) / pps;
    widget.c.seek(Duration(microseconds: (t.clamp(0, double.infinity) * 1e6).round()));
  }

  bool _userScrolling = false;

  @override
  void initState() {
    super.initState();
    widget.c.addListener(_follow);
  }

  @override
  void dispose() {
    widget.c.removeListener(_follow);
    _scroll.dispose();
    super.dispose();
  }

  void zoom(double factor) => _setPps(pps * factor);

  void _setPps(double v) => setState(() {
    pps = v.clamp(2, 2000);
    WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
  });

  // Two-finger pinch zooms around the playhead; scrolling is frozen while pinching.
  final _pointers = <int, Offset>{};
  double? _pinchDist, _pinchPps;

  double _spread() {
    final p = _pointers.values.toList();
    return (p[0] - p[1]).distance;
  }

  void _pointerUpdate(PointerEvent e) {
    if (e is PointerDownEvent) _pointers[e.pointer] = e.position;
    if (e is PointerMoveEvent && _pointers.containsKey(e.pointer)) _pointers[e.pointer] = e.position;
    if (e is PointerUpEvent || e is PointerCancelEvent) _pointers.remove(e.pointer);
    if (_pointers.length == 2) {
      if (_pinchDist == null) {
        setState(() {
          _pinchDist = _spread();
          _pinchPps = pps;
          _userScrolling = false;
        });
      } else if (_pinchDist! > 0) {
        _setPps(_pinchPps! * _spread() / _pinchDist!);
      }
    } else if (_pinchDist != null) {
      setState(() => _pinchDist = null);
    }
  }

  // Desktop wheel: Ctrl + wheel zooms; the plain wheel (or a trackpad swipe) scrubs the playhead.
  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      if (HardwareKeyboard.instance.isControlPressed) return zoom(e.scrollDelta.dy < 0 ? 1.15 : 1 / 1.15);
      final px = e.scrollDelta.dx != 0 ? e.scrollDelta.dx : e.scrollDelta.dy;
      widget.c.seek(widget.c.position + Duration(microseconds: (px / pps * 1e6).round()));
    });
  }

  // Keep the playhead (viewport center) on the controller's position.
  void _follow() {
    if (_userScrolling || _scroll.positions.length != 1) return;
    final x = widget.c.position.inMicroseconds / 1e6 * pps;
    if ((x - _scroll.offset).abs() > 0.5) _scroll.jumpTo(x.clamp(0, _scroll.position.maxScrollExtent));
  }

  bool _onScroll(ScrollNotification n) {
    if (n is ScrollStartNotification && n.dragDetails != null) _userScrolling = true;
    if (n is ScrollUpdateNotification && _userScrolling) {
      widget.c.seek(Duration(microseconds: (_offset / pps * 1e6).round()));
    }
    if (n is ScrollEndNotification) _userScrolling = false;
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => LayoutBuilder(
        builder: (context, outer) {
          final box = BoxConstraints.tight(Size(outer.maxWidth - headerW, 0));
          _viewport = box.maxWidth;
          final half = box.maxWidth / 2;
          final lanes = c.project.audioLanes();
          final laneCount = lanes.isEmpty ? 0 : lanes.reduce((a, b) => a > b ? a : b) + 1;
          final oLanes = c.project.overlayLanes();
          final oLaneCount = oLanes.isEmpty ? 0 : oLanes.reduce((a, b) => a > b ? a : b) + 1;
          final sLanes = Project.lanes([for (final s in c.project.subtitles) (s.from, s.to)]);
          final sLaneCount = sLanes.isEmpty ? 0 : sLanes.reduce((a, b) => a > b ? a : b) + 1;
          final contentW = c.project.extent.inMicroseconds / 1e6 * pps + 2 * half;
          double x(Duration t) => half + t.inMicroseconds / 1e6 * pps;
          double wd(Duration d) => d.inMicroseconds / 1e6 * pps;
          final videoH = height + 2 * gap;
          final blocks = <(IconData, String, double)>[
            if (oLaneCount > 0) (Icons.layers_rounded, 'Textos, stickers e imágenes', oLaneCount * (laneH + gap)),
            if (sLaneCount > 0) (Icons.subtitles_rounded, 'Subtítulos', sLaneCount * (laneH + gap)),
            (Icons.movie_rounded, 'Video', videoH),
            if (laneCount > 0) (Icons.graphic_eq_rounded, 'Audio', laneCount * (laneH + gap) + gap),
          ];
          final totalH = rulerH + blocks.fold(0.0, (sum, b) => sum + b.$3) + 4;
          final content = SizedBox(
            height: totalH,
            child: Row(
              children: [
                // Track headers: what each band of the timeline holds.
                Container(
                  width: headerW,
                  color: Colors.black26,
                  child: Column(
                    children: [
                      SizedBox(height: rulerH),
                      for (final (icon, label, h) in blocks)
                        SizedBox(
                          height: h,
                          child: Tooltip(
                            message: label,
                            child: Icon(icon, size: 16, color: scheme.onSurfaceVariant),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: Stack(
                    alignment: Alignment.topCenter,
                    children: [
                      Padding(
                        padding: EdgeInsets.only(top: rulerH),
                        child: Listener(
                          onPointerDown: _pointerUpdate,
                          onPointerMove: _pointerUpdate,
                          onPointerUp: _pointerUpdate,
                          onPointerCancel: _pointerUpdate,
                          child: NotificationListener<ScrollNotification>(
                            onNotification: _onScroll,
                            // Flutter only drag-scrolls with touch by default; let the mouse grab the strip too.
                            child: ScrollConfiguration(
                              behavior: ScrollConfiguration.of(context).copyWith(dragDevices: PointerDeviceKind.values.toSet()),
                              child: SingleChildScrollView(
                                controller: _scroll,
                                scrollDirection: Axis.horizontal,
                                physics: _pinchDist != null ? const NeverScrollableScrollPhysics() : null,
                                // Inside the scroll view so the wheel reaches us before the Scrollable claims it.
                                child: Listener(
                                  onPointerSignal: _wheel,
                                  child: SizedBox(
                                    width: contentW,
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        if (oLaneCount > 0)
                                          SizedBox(
                                            width: contentW,
                                            height: oLaneCount * (laneH + gap),
                                            child: Stack(
                                              children: [
                                                for (var i = 0; i < c.project.overlays.length; i++)
                                                  Positioned(
                                                    left: x(c.project.overlays[i].from),
                                                    top: (oLaneCount - 1 - oLanes[i]) * (laneH + gap), // lane 0 nearest the video
                                                    width: wd(c.project.overlays[i].length),
                                                    height: laneH,
                                                    child: _overlay(i, scheme),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        if (sLaneCount > 0)
                                          SizedBox(
                                            width: contentW,
                                            height: sLaneCount * (laneH + gap),
                                            child: Stack(
                                              children: [
                                                for (var i = 0; i < c.project.subtitles.length; i++)
                                                  Positioned(
                                                    left: x(c.project.subtitles[i].from),
                                                    top: sLanes[i] * (laneH + gap),
                                                    width: wd(c.project.subtitles[i].length),
                                                    height: laneH,
                                                    child: _subtitle(i, scheme),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        SizedBox(
                                          height: videoH,
                                          child: Row(
                                            children: [
                                              SizedBox(width: half),
                                              for (var i = 0; i < c.project.clips.length; i++) _clip(i, scheme),
                                            ],
                                          ),
                                        ),
                                        if (laneCount > 0)
                                          SizedBox(
                                            width: contentW,
                                            height: laneCount * (laneH + gap),
                                            child: Stack(
                                              children: [
                                                for (var i = 0; i < c.project.audio.length; i++)
                                                  Positioned(
                                                    left: x(c.project.audio[i].at),
                                                    top: gap + lanes[i] * (laneH + gap),
                                                    width: wd(c.project.audio[i].length),
                                                    height: laneH,
                                                    child: _sound(i, scheme),
                                                  ),
                                              ],
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Ruler: tap or drag on it to jump the playhead there.
                      SizedBox(
                        height: rulerH,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapDown: (d) => _seekAtRuler(d.localPosition.dx),
                          onHorizontalDragUpdate: (d) => _seekAtRuler(d.localPosition.dx),
                          child: AnimatedBuilder(
                            animation: _scroll,
                            builder: (context, _) => CustomPaint(
                              size: Size(box.maxWidth, rulerH),
                              painter: _RulerPainter(
                                offset: _offset,
                                half: half,
                                pps: pps,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ),
                      IgnorePointer(
                        child: CustomPaint(size: Size(14, totalH), painter: _PlayheadPainter(playheadColor)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
          final max = widget.maxHeight;
          if (max == null || totalH <= max) return content;
          return SizedBox(height: max, child: SingleChildScrollView(child: content));
        },
      ),
    );
  }

  Duration _toDur(double dx) => Duration(microseconds: (dx / pps * 1e6).round());

  /// A freely placed timeline item: tap selects; when selected, drag moves it and edge handles trim it.
  Widget _bar({
    required bool sel,
    required VoidCallback onTap,
    required void Function(Duration) onMove,
    required void Function(Duration) onStart,
    required void Function(Duration) onEnd,
    required Color color,
    required Widget child,
    required ColorScheme scheme,
  }) => GestureDetector(
    onTap: onTap,
    // Only a selected item grabs horizontal drags; otherwise the drag scrolls the timeline.
    onHorizontalDragStart: sel ? (_) => _beginDrag() : null,
    onHorizontalDragUpdate: sel ? (d) => onMove(_toDur(d.delta.dx)) : null,
    onHorizontalDragEnd: sel ? (_) => _endDrag() : null,
    child: Container(
      decoration: BoxDecoration(
        color: color,
        border: Border.all(color: sel ? Colors.white : Colors.white12, width: sel ? 2.5 : 1),
        borderRadius: BorderRadius.circular(6),
      ),
      clipBehavior: ui.Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          child,
          if (sel) ...[
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: _edge(start: true, scheme: scheme, onDrag: (dx) => onStart(_toDur(dx))),
            ),
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              child: _edge(start: false, scheme: scheme, onDrag: (dx) => onEnd(_toDur(dx))),
            ),
          ],
        ],
      ),
    ),
  );

  Widget _sound(int i, ColorScheme scheme) {
    final c = widget.c;
    final a = c.project.audio[i];
    final sel = c.selectedAudio == i;
    return _bar(
      sel: sel,
      scheme: scheme,
      color: _audioColor,
      onTap: () => c.selectAudio(sel ? null : i),
      onMove: (d) => c.dragAudioMove(i, d),
      onStart: (d) => c.dragAudioStart(i, d),
      onEnd: (d) => c.dragAudioEnd(i, d),
      child: FutureBuilder<Float32List>(
        future: Waveform.of(a.path),
        builder: (context, s) => CustomPaint(painter: _WavePainter(s.data, a, const Color(0xFF8BF5C2))),
      ),
    );
  }

  Widget _subtitle(int i, ColorScheme scheme) {
    final c = widget.c;
    final s = c.project.subtitles[i];
    final sel = c.selectedSubtitle == i;
    return _bar(
      sel: sel,
      scheme: scheme,
      color: _subtitleColor,
      onTap: () => c.selectSubtitle(sel ? null : i),
      onMove: (d) => c.dragSubtitleMove(i, d),
      onStart: (d) => c.dragSubtitleFrom(i, d),
      onEnd: (d) => c.dragSubtitleTo(i, d),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: handleW + 2),
        child: Row(
          children: [
            const Icon(Icons.subtitles_rounded, size: 16, color: Colors.white70),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                s.text.replaceAll('\n', ' '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _overlay(int i, ColorScheme scheme) {
    final c = widget.c;
    final o = c.project.overlays[i];
    final sel = c.selectedOverlay == i;
    final (icon, label) = switch (o.kind) {
      OverlayKind.text => (Icons.title_rounded, plainText(o.text).replaceAll('\n', ' ')),
      OverlayKind.image => (Icons.image_rounded, 'Imagen'),
      OverlayKind.pixelate => (Icons.blur_on_rounded, 'Pixelado'),
      OverlayKind.sticker => (stickerIcon(o.sticker) ?? Icons.emoji_emotions_rounded, 'Sticker'),
    };
    return _bar(
      sel: sel,
      scheme: scheme,
      color: _overlayColor(o.kind),
      onTap: () => c.selectOverlay(sel ? null : i),
      onMove: (d) => c.dragOverlayMove(i, d),
      onStart: (d) => c.dragOverlayFrom(i, d),
      onEnd: (d) => c.dragOverlayTo(i, d),
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: handleW + 2),
            child: Row(
              children: [
                Icon(icon, size: 16, color: Colors.white70),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
          // Keyframe markers.
          if (o.keys.length > 1)
            for (final k in o.keys)
              Positioned(
                left: (k.t - o.from).inMicroseconds / 1e6 * pps - 5,
                bottom: 1,
                child: Transform.rotate(angle: 0.785, child: Container(width: 8, height: 8, color: scheme.primary)),
              ),
        ],
      ),
    );
  }

  void _beginDrag() {
    _userScrolling = true; // freeze auto-follow while the strip reshapes under the finger
    widget.c.beginTrim();
  }

  void _endDrag() {
    _userScrolling = false;
    widget.c.endTrim();
  }

  Widget _edge({required bool start, required ColorScheme scheme, required void Function(double dx) onDrag}) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onHorizontalDragStart: (_) => _beginDrag(),
    onHorizontalDragUpdate: (d) => onDrag(d.delta.dx),
    onHorizontalDragEnd: (_) => _endDrag(),
    child: Container(
      width: handleW,
      color: scheme.primary,
      child: Icon(start ? Icons.chevron_left_rounded : Icons.chevron_right_rounded, size: 18, color: scheme.onPrimary),
    ),
  );

  Widget _clip(int i, ColorScheme scheme) {
    final c = widget.c;
    final clip = c.project.clips[i];
    final width = clip.length.inMicroseconds / 1e6 * pps;
    final sel = c.selected == i;
    double w(int k) => c.project.clips[k].length.inMicroseconds / 1e6 * pps;
    return GestureDetector(
      onTap: () => c.select(sel ? null : i),
      // A selected clip can be dragged along the track: it swaps with a neighbour once dragged past
      // half of it (one undo step for the whole drag). Unselected clips leave the drag to scrolling.
      onHorizontalDragStart: sel
          ? (_) {
              _reorderDx = 0;
              _beginDrag();
            }
          : null,
      onHorizontalDragUpdate: sel
          ? (d) {
              final cur = c.selected;
              if (cur == null) return;
              _reorderDx += d.delta.dx;
              if (_reorderDx > 0 && cur + 1 < c.project.clips.length && _reorderDx > w(cur + 1) / 2) {
                _reorderDx -= w(cur + 1);
                c.dragReorder(1);
              } else if (_reorderDx < 0 && cur > 0 && -_reorderDx > w(cur - 1) / 2) {
                _reorderDx += w(cur - 1);
                c.dragReorder(-1);
              }
            }
          : null,
      onHorizontalDragEnd: sel ? (_) => _endDrag() : null,
      child: Container(
        width: width,
        height: height,
        margin: const EdgeInsets.symmetric(horizontal: 0.5),
        decoration: BoxDecoration(
          border: Border.all(color: sel ? Colors.white : const Color(0xFF3A5A8C), width: sel ? 2.5 : 1),
          borderRadius: BorderRadius.circular(6),
        ),
        clipBehavior: ui.Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _Strip(clip: clip, width: width, pps: pps),
            Positioned(
              left: 4,
              bottom: 4,
              child: Row(
                children: [
                  if (clip.muted) _badge(Icons.volume_off_rounded) else if (clip.hasAudioEdits) _badge(Icons.tune_rounded),
                  if (clip.speed != 1)
                    Text(
                      '${clip.speed}x',
                      style: const TextStyle(fontSize: 11, color: Colors.white, shadows: [Shadow(blurRadius: 3)]),
                    ),
                  if (clip.rotation != 0) _badge(Icons.rotate_right_rounded),
                  if (clip.hasCrop) _badge(Icons.crop_rounded),
                  if (clip.hasColor) _badge(Icons.palette_rounded),
                ],
              ),
            ),
            if (clip.transition != Transition.none)
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                width: 6,
                child: ColoredBox(
                  color: switch (clip.transition) {
                    Transition.black => Colors.black,
                    Transition.white => Colors.white,
                    _ => scheme.primary, // blends
                  },
                ),
              ),
            if (sel) ...[
              Positioned(left: 0, top: 0, bottom: 0, child: _handle(i, start: true, scheme: scheme)),
              Positioned(right: 0, top: 0, bottom: 0, child: _handle(i, start: false, scheme: scheme)),
            ],
          ],
        ),
      ),
    );
  }

  static Widget _badge(IconData icon) => Icon(icon, size: 15, color: Colors.white, shadows: const [Shadow(blurRadius: 3)]);

  Widget _handle(int i, {required bool start, required ColorScheme scheme}) => _edge(
    start: start,
    scheme: scheme,
    onDrag: (dx) {
      final delta = Duration(microseconds: (dx / pps * 1e6).round());
      start ? widget.c.dragStart(i, delta) : widget.c.dragEnd(i, delta);
    },
  );
}

class _Strip extends StatelessWidget {
  const _Strip({required this.clip, required this.width, required this.pps});
  final Clip clip;
  final double width;
  final double pps;

  @override
  Widget build(BuildContext context) {
    if (width < 1) return const SizedBox();
    final count = (width / TimelineState.thumbW).ceil().clamp(1, TimelineState.maxThumbs);
    if (clip.still) {
      // Image clip: the picture repeated along its length.
      return Row(children: [
        for (var k = 0; k < count; k++)
          Expanded(child: Image.file(File(clip.path), fit: BoxFit.cover, cacheWidth: 160, gaplessPlayback: true)),
      ]);
    }
    final tileDur = clip.sourceLength * (1 / count); // tiles sample source time
    return Row(
      children: [
        for (var k = 0; k < count; k++)
          // Expanded, not fixed widths: the clip border eats a few pixels.
          Expanded(
            child: FutureBuilder<File?>(
              // Quantize to 100 ms so small trims reuse cached frames.
              future: Thumbs.instance.get(
                clip.path,
                Duration(milliseconds: ((clip.start + tileDur * k).inMilliseconds ~/ 100) * 100),
              ),
              builder: (context, s) => s.data == null
                  ? const ColoredBox(color: Colors.black26)
                  : Image.file(s.data!, fit: BoxFit.cover, gaplessPlayback: true),
            ),
          ),
      ],
    );
  }
}

class _WavePainter extends CustomPainter {
  // Copies the clip's values: the clip is mutated in place, so comparing it in shouldRepaint would never differ.
  _WavePainter(this.peaks, AudioClip a, this.color) : start = a.start, length = a.length, volume = a.volume;
  final Float32List? peaks;
  final Duration start, length;
  final double volume;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = peaks;
    if (p == null || p.isEmpty) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    final mid = size.height / 2;
    final from = start.inMicroseconds / 1e6 * peaksPerSecond;
    final per = length.inMicroseconds / 1e6 * peaksPerSecond / size.width;
    for (var x = 0.0; x < size.width; x++) {
      // Max over the peaks this pixel covers, so zoomed-out waves keep their loud parts.
      final i0 = (from + x * per).floor(), i1 = (from + (x + 1) * per).ceil().clamp(i0 + 1, p.length);
      var v = 0.0;
      for (var i = i0; i < i1 && i < p.length; i++) {
        if (p[i] > v) v = p[i];
      }
      final h = (v * volume).clamp(0, 1) * mid;
      canvas.drawLine(Offset(x, mid - h), Offset(x, mid + h), paint);
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.peaks != peaks || old.start != start || old.length != length || old.volume != volume;
}

/// Time ruler for the visible window: labelled major ticks at a "nice" step for the zoom, minor ticks between.
class _RulerPainter extends CustomPainter {
  _RulerPainter({required this.offset, required this.half, required this.pps, required this.color});
  final double offset, half, pps;
  final Color color;

  static const _steps = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800];

  @override
  void paint(Canvas canvas, Size size) {
    final major = _steps.firstWhere((s) => s * pps >= 72, orElse: () => 3600).toDouble();
    final minor = major / 5;
    final t0 = ((offset - half) / pps).clamp(0, double.infinity);
    final t1 = (offset + size.width - half) / pps;
    final tick = Paint()
      ..color = color.withValues(alpha: 0.5)
      ..strokeWidth = 1;
    for (var k = (t0 / minor).floor(); k * minor <= t1; k++) {
      final t = k * minor;
      final x = half + t * pps - offset;
      final isMajor = k % 5 == 0;
      canvas.drawLine(Offset(x, size.height), Offset(x, size.height - (isMajor ? 9 : 4)), tick);
      if (!isMajor) continue;
      final tp = TextPainter(
        text: TextSpan(
          text: _label(t, major),
          style: TextStyle(fontSize: 10, color: color, fontFeatures: const [FontFeature.tabularFigures()]),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(x + 3, 2));
      tp.dispose();
    }
  }

  static String _label(double t, double step) {
    final m = t ~/ 60, sec = t - m * 60;
    final s = step < 1 ? sec.toStringAsFixed(1).padLeft(4, '0') : sec.round().toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  bool shouldRepaint(_RulerPainter old) => old.offset != offset || old.pps != pps || old.half != half;
}

/// Playhead: a line through every track with a marker on the ruler.
class _PlayheadPainter extends CustomPainter {
  _PlayheadPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = color;
    final cx = size.width / 2;
    canvas.drawRect(Rect.fromLTWH(cx - 1, 6, 2, size.height - 6), p);
    canvas.drawPath(
      Path()
        ..moveTo(cx - 7, 2)
        ..lineTo(cx + 7, 2)
        ..lineTo(cx + 7, 10)
        ..lineTo(cx, 17)
        ..lineTo(cx - 7, 10)
        ..close(),
      p,
    );
  }

  @override
  bool shouldRepaint(_PlayheadPainter old) => old.color != color;
}
