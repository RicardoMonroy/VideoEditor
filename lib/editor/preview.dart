import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../model/project.dart';
import 'editor_controller.dart';
import 'text_paint.dart';

/// Video frame at the output aspect with overlays drawn on top.
/// Drag a box to move it (records a keyframe when "follow motion" is on), drag its corner to resize,
/// double-tap a text box to edit it.
class Preview extends StatefulWidget {
  const Preview({super.key, required this.c, required this.video, required this.onEditText});
  final EditorController c;
  final VideoController video;
  final void Function(int index) onEditText;

  @override
  State<Preview> createState() => _PreviewState();
}

class _PreviewState extends State<Preview> {
  ui.FragmentProgram? _pixelate;

  @override
  void initState() {
    super.initState();
    if (ui.ImageFilter.isShaderFilterSupported) {
      ui.FragmentProgram.fromAsset('shaders/pixelate.frag').then((p) => setState(() => _pixelate = p), onError: (Object e) {
        debugPrint('Pixelate shader unavailable, using blur: $e');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: AspectRatio(
          aspectRatio: c.project.aspect,
          child: LayoutBuilder(builder: (context, box) {
            final size = box.biggest;
            final clip = c.currentClip;
            final dip = c.project.dipAt(c.position);
            Widget video = Video(controller: widget.video, controls: NoVideoControls);
            if (clip != null && clip.hasColor) video = ColorFiltered(colorFilter: eqMatrix(clip), child: video);
            // Swapped constraints + contain-fit, then turned: same result as export's transpose + letterbox.
            if (clip != null && clip.rotation % 4 != 0) video = RotatedBox(quarterTurns: clip.rotation % 4, child: video);
            return Stack(children: [
              Positioned.fill(child: video),
              // Transition dips sit under overlays, as in export (fades are applied per clip before overlays).
              if (dip.amount > 0)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ColoredBox(color: (dip.kind == Transition.white ? Colors.white : Colors.black).withValues(alpha: dip.amount)),
                  ),
                ),
              for (var i = 0; i < c.project.overlays.length; i++)
                if (c.project.overlays[i].activeAt(c.position) || c.selectedOverlay == i) _box(i, size),
              for (final s in c.project.subtitles)
                if (s.activeAt(c.position)) _subtitle(s, size),
            ]);
          }),
        ),
      ),
    );
  }

  Widget _box(int i, Size frame) {
    final c = widget.c;
    final o = c.project.overlays[i];
    final sel = c.selectedOverlay == i;
    final pos = o.posAt(c.position);
    final w = o.w * frame.width, h = o.h * frame.height;
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      left: pos.x * frame.width,
      top: pos.y * frame.height,
      width: w,
      height: h,
      child: Opacity(
        // Selected but outside its time range: show faintly so it can still be placed.
        opacity: o.activeAt(c.position) ? o.opacityAt(c.position) : 0.35,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => c.selectOverlay(sel ? null : i),
          onDoubleTap: o.kind == OverlayKind.text ? () => widget.onEditText(i) : null,
          onPanStart: (_) {
            if (!sel) c.selectOverlay(i);
            c.beginTrim();
          },
          onPanUpdate: (d) => c.moveOverlay(i, d.delta.dx / frame.width, d.delta.dy / frame.height),
          onPanEnd: (_) => c.endTrim(),
          child: Stack(clipBehavior: ui.Clip.none, children: [
            Positioned.fill(child: _content(o, frame)),
            if (sel) ...[
              Positioned.fill(
                child: IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: scheme.primary, width: 2)))),
              ),
              Positioned(
                right: -12,
                bottom: -12,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (_) => c.beginTrim(),
                  onPanUpdate: (d) => c.resizeOverlay(i, d.delta.dx / frame.width, d.delta.dy / frame.height),
                  onPanEnd: (_) => c.endTrim(),
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
                    child: Icon(Icons.open_in_full, size: 14, color: scheme.onPrimary),
                  ),
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _subtitle(Subtitle s, Size frame) {
    final o = widget.c.project.subtitleBox(s, (o) => fitTextHeight(o, frame.width / frame.height));
    return Positioned(
      left: o.keys.first.x * frame.width,
      top: o.keys.first.y * frame.height,
      width: o.w * frame.width,
      height: o.h * frame.height,
      child: IgnorePointer(child: CustomPaint(painter: _TextBoxPainter(o, frame.height))),
    );
  }

  Widget _content(OverlayItem o, Size frame) {
    switch (o.kind) {
      case OverlayKind.text:
        return CustomPaint(painter: _TextBoxPainter(o, frame.height));
      case OverlayKind.image:
        // BoxFit.fill: export also scales the image to exactly this box.
        return Image.file(File(o.path!), fit: BoxFit.fill, gaplessPlayback: true);
      case OverlayKind.pixelate:
        final program = _pixelate;
        final ui.ImageFilter filter;
        if (program != null) {
          final dpr = MediaQuery.devicePixelRatioOf(context);
          filter = ui.ImageFilter.shader(program.fragmentShader()..setFloat(2, o.block * frame.height * dpr));
        } else {
          filter = ui.ImageFilter.blur(sigmaX: o.block * frame.height / 2, sigmaY: o.block * frame.height / 2);
        }
        return ClipRect(child: BackdropFilter(filter: filter, child: const SizedBox.expand()));
    }
  }
}

class _TextBoxPainter extends CustomPainter {
  _TextBoxPainter(this.o, this.frameH)
      : _key = '${o.text}|${o.fontSize}|${o.color}|${o.background}|${o.w}|${o.h}|$frameH';
  final OverlayItem o;
  final double frameH;
  // Snapshot of what affects drawing: the item is mutated in place.
  final String _key;

  @override
  void paint(Canvas canvas, Size size) => paintTextBox(canvas, size, o, frameH);

  @override
  bool shouldRepaint(_TextBoxPainter old) => old._key != _key;
}

/// FFmpeg `eq` (brightness/contrast on luma, saturation on chroma) as an RGB colour matrix,
/// so the preview matches the export: RGB' = s*RGB + ((c - s)*Y + 0.5*(1 - c) + b), Y = BT.601 luma.
ColorFilter eqMatrix(Clip c) {
  const l = [0.299, 0.587, 0.114];
  final s = c.saturation, k = c.contrast - c.saturation;
  final off = (0.5 * (1 - c.contrast) + c.brightness) * 255;
  return ColorFilter.matrix([
    for (var row = 0; row < 3; row++) ...[
      for (var col = 0; col < 3; col++) (row == col ? s : 0) + k * l[col],
      0,
      off,
    ],
    0, 0, 0, 1, 0,
  ]);
}
