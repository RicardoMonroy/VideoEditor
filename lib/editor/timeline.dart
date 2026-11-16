import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/material.dart' as ui show Clip;

import '../model/project.dart';
import '../services/thumbs.dart';
import '../services/waveform.dart';
import 'editor_controller.dart';

/// Scrolling filmstrip with a fixed center playhead: drag the strip to scrub.
/// Tap a clip to select it; drag its edge handles to trim.
/// Extra sounds sit in lanes below; a selected sound can also be dragged to move it.
class Timeline extends StatefulWidget {
  const Timeline({super.key, required this.c});
  final EditorController c;

  @override
  State<Timeline> createState() => TimelineState();
}

class TimelineState extends State<Timeline> {
  static const height = 72.0;
  static const laneH = 40.0;
  static const gap = 6.0;

  /// Total height for a project with [lanes] sound lanes.
  static double heightFor(int lanes) => height + 16 + lanes * (laneH + gap);
  static const handleW = 18.0;
  static const thumbW = 56.0;
  // shortcut: thumbnails per clip are capped, so very long clips get stretched frames; upgrade to lazy tiles if it bothers.
  static const maxThumbs = 40;

  final _scroll = ScrollController();
  double pps = 40; // pixels per second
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

  void zoom(double factor) => setState(() {
        pps = (pps * factor).clamp(2, 2000);
        WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
      });

  // Keep the playhead (viewport center) on the controller's position.
  void _follow() {
    if (_userScrolling || !_scroll.hasClients) return;
    final x = widget.c.position.inMicroseconds / 1e6 * pps;
    if ((x - _scroll.offset).abs() > 0.5) _scroll.jumpTo(x.clamp(0, _scroll.position.maxScrollExtent));
  }

  bool _onScroll(ScrollNotification n) {
    if (n is ScrollStartNotification && n.dragDetails != null) _userScrolling = true;
    if (n is ScrollUpdateNotification && _userScrolling) {
      widget.c.seek(Duration(microseconds: (_scroll.offset / pps * 1e6).round()));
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
        builder: (context, box) {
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
          return SizedBox(
            height: heightFor(laneCount + oLaneCount + sLaneCount),
            child: Stack(
              alignment: Alignment.center,
              children: [
                NotificationListener<ScrollNotification>(
                  onNotification: _onScroll,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: contentW,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (oLaneCount > 0)
                            SizedBox(
                              width: contentW,
                              height: oLaneCount * (laneH + gap),
                              child: Stack(children: [
                                for (var i = 0; i < c.project.overlays.length; i++)
                                  Positioned(
                                    left: x(c.project.overlays[i].from),
                                    top: (oLaneCount - 1 - oLanes[i]) * (laneH + gap), // lane 0 nearest the video
                                    width: wd(c.project.overlays[i].length),
                                    height: laneH,
                                    child: _overlay(i, scheme),
                                  ),
                              ]),
                            ),
                          if (sLaneCount > 0)
                            SizedBox(
                              width: contentW,
                              height: sLaneCount * (laneH + gap),
                              child: Stack(children: [
                                for (var i = 0; i < c.project.subtitles.length; i++)
                                  Positioned(
                                    left: x(c.project.subtitles[i].from),
                                    top: sLanes[i] * (laneH + gap),
                                    width: wd(c.project.subtitles[i].length),
                                    height: laneH,
                                    child: _subtitle(i, scheme),
                                  ),
                              ]),
                            ),
                          Row(children: [
                            SizedBox(width: half),
                            for (var i = 0; i < c.project.clips.length; i++) _clip(i, scheme),
                          ]),
                          if (laneCount > 0)
                            SizedBox(
                              width: contentW,
                              height: laneCount * (laneH + gap),
                              child: Stack(children: [
                                for (var i = 0; i < c.project.audio.length; i++)
                                  Positioned(
                                    left: x(c.project.audio[i].at),
                                    top: gap + lanes[i] * (laneH + gap),
                                    width: wd(c.project.audio[i].length),
                                    height: laneH,
                                    child: _sound(i, scheme),
                                  ),
                              ]),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                IgnorePointer(child: Container(width: 2, color: scheme.error)),
              ],
            ),
          );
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
  }) =>
      GestureDetector(
        onTap: onTap,
        // Only a selected item grabs horizontal drags; otherwise the drag scrolls the timeline.
        onHorizontalDragStart: sel ? (_) => _beginDrag() : null,
        onHorizontalDragUpdate: sel ? (d) => onMove(_toDur(d.delta.dx)) : null,
        onHorizontalDragEnd: sel ? (_) => _endDrag() : null,
        child: Container(
          decoration: BoxDecoration(
            color: color,
            border: Border.all(color: sel ? scheme.primary : scheme.outlineVariant, width: sel ? 3 : 1),
            borderRadius: BorderRadius.circular(6),
          ),
          clipBehavior: ui.Clip.antiAlias,
          child: Stack(fit: StackFit.expand, children: [
            child,
            if (sel) ...[
              Positioned(left: 0, top: 0, bottom: 0, child: _edge(start: true, scheme: scheme, onDrag: (dx) => onStart(_toDur(dx)))),
              Positioned(right: 0, top: 0, bottom: 0, child: _edge(start: false, scheme: scheme, onDrag: (dx) => onEnd(_toDur(dx)))),
            ],
          ]),
        ),
      );

  Widget _sound(int i, ColorScheme scheme) {
    final c = widget.c;
    final a = c.project.audio[i];
    final sel = c.selectedAudio == i;
    return _bar(
      sel: sel,
      scheme: scheme,
      color: scheme.tertiaryContainer,
      onTap: () => c.selectAudio(sel ? null : i),
      onMove: (d) => c.dragAudioMove(i, d),
      onStart: (d) => c.dragAudioStart(i, d),
      onEnd: (d) => c.dragAudioEnd(i, d),
      child: FutureBuilder<Float32List>(
        future: Waveform.of(a.path),
        builder: (context, s) => CustomPaint(painter: _WavePainter(s.data, a, scheme.onTertiaryContainer)),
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
      color: scheme.surfaceContainerHighest,
      onTap: () => c.selectSubtitle(sel ? null : i),
      onMove: (d) => c.dragSubtitleMove(i, d),
      onStart: (d) => c.dragSubtitleFrom(i, d),
      onEnd: (d) => c.dragSubtitleTo(i, d),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: handleW + 2),
        child: Row(children: [
          Icon(Icons.subtitles, size: 16, color: scheme.onSurface),
          const SizedBox(width: 4),
          Expanded(
            child: Text(s.text.replaceAll('\n', ' '), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
          ),
        ]),
      ),
    );
  }

  Widget _overlay(int i, ColorScheme scheme) {
    final c = widget.c;
    final o = c.project.overlays[i];
    final sel = c.selectedOverlay == i;
    final (icon, label) = switch (o.kind) {
      OverlayKind.text => (Icons.title, o.text.replaceAll('\n', ' ')),
      OverlayKind.image => (Icons.image, 'Imagen'),
      OverlayKind.pixelate => (Icons.blur_on, 'Pixelado'),
    };
    return _bar(
      sel: sel,
      scheme: scheme,
      color: scheme.secondaryContainer,
      onTap: () => c.selectOverlay(sel ? null : i),
      onMove: (d) => c.dragOverlayMove(i, d),
      onStart: (d) => c.dragOverlayFrom(i, d),
      onEnd: (d) => c.dragOverlayTo(i, d),
      child: Stack(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: handleW + 2),
          child: Row(children: [
            Icon(icon, size: 16, color: scheme.onSecondaryContainer),
            const SizedBox(width: 4),
            Expanded(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: scheme.onSecondaryContainer)),
            ),
          ]),
        ),
        // Keyframe markers.
        if (o.keys.length > 1)
          for (final k in o.keys)
            Positioned(
              left: (k.t - o.from).inMicroseconds / 1e6 * pps - 5,
              bottom: 1,
              child: Transform.rotate(angle: 0.785, child: Container(width: 8, height: 8, color: scheme.primary)),
            ),
      ]),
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

  Widget _edge({required bool start, required ColorScheme scheme, required void Function(double dx) onDrag}) =>
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) => _beginDrag(),
        onHorizontalDragUpdate: (d) => onDrag(d.delta.dx),
        onHorizontalDragEnd: (_) => _endDrag(),
        child: Container(
          width: handleW,
          color: scheme.primary,
          child: Icon(start ? Icons.chevron_left : Icons.chevron_right, size: 18, color: scheme.onPrimary),
        ),
      );

  Widget _clip(int i, ColorScheme scheme) {
    final c = widget.c;
    final clip = c.project.clips[i];
    final width = clip.length.inMicroseconds / 1e6 * pps;
    final sel = c.selected == i;
    return GestureDetector(
      onTap: () => c.select(sel ? null : i),
      child: Container(
        width: width,
        height: height,
        margin: const EdgeInsets.symmetric(horizontal: 0.5),
        decoration: BoxDecoration(
          border: Border.all(color: sel ? scheme.primary : scheme.outlineVariant, width: sel ? 3 : 1),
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
              child: Row(children: [
                if (clip.muted) _badge(Icons.volume_off) else if (clip.hasAudioEdits) _badge(Icons.tune),
                if (clip.speed != 1)
                  Text('${clip.speed}x', style: const TextStyle(fontSize: 11, color: Colors.white, shadows: [Shadow(blurRadius: 3)])),
                if (clip.rotation != 0) _badge(Icons.rotate_right),
                if (clip.hasColor) _badge(Icons.palette),
              ]),
            ),
            if (clip.transition != Transition.none)
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                width: 6,
                child: ColoredBox(color: clip.transition == Transition.black ? Colors.black : Colors.white),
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
  _WavePainter(this.peaks, AudioClip a, this.color)
      : start = a.start,
        length = a.length,
        volume = a.volume;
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
