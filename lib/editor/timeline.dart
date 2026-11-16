import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/material.dart' as ui show Clip;

import '../model/project.dart';
import '../services/thumbs.dart';
import 'editor_controller.dart';

/// Scrolling filmstrip with a fixed center playhead: drag the strip to scrub.
/// Tap a clip to select it; drag its edge handles to trim.
class Timeline extends StatefulWidget {
  const Timeline({super.key, required this.c});
  final EditorController c;

  @override
  State<Timeline> createState() => TimelineState();
}

class TimelineState extends State<Timeline> {
  static const height = 72.0;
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
          return Stack(
            alignment: Alignment.center,
            children: [
              NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: SingleChildScrollView(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      SizedBox(width: half),
                      for (var i = 0; i < c.project.clips.length; i++) _clip(i, scheme),
                      SizedBox(width: half),
                    ],
                  ),
                ),
              ),
              IgnorePointer(child: Container(width: 2, height: height + 16, color: scheme.error)),
            ],
          );
        },
      ),
    );
  }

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
            if (sel) ...[
              Positioned(left: 0, top: 0, bottom: 0, child: _handle(i, start: true, scheme: scheme)),
              Positioned(right: 0, top: 0, bottom: 0, child: _handle(i, start: false, scheme: scheme)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _handle(int i, {required bool start, required ColorScheme scheme}) {
    final c = widget.c;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: (_) {
        _userScrolling = true; // freeze auto-follow while the strip reshapes under the finger
        c.beginTrim();
      },
      onHorizontalDragUpdate: (d) {
        final delta = Duration(microseconds: (d.delta.dx / pps * 1e6).round());
        start ? c.dragStart(i, delta) : c.dragEnd(i, delta);
      },
      onHorizontalDragEnd: (_) {
        _userScrolling = false;
        c.endTrim();
      },
      child: Container(
        width: handleW,
        color: scheme.primary,
        child: Icon(start ? Icons.chevron_left : Icons.chevron_right, size: 18, color: scheme.onPrimary),
      ),
    );
  }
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
    final tileDur = clip.length * (1 / count);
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
