import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../model/project.dart';
import 'editor_controller.dart';
import 'stickers.dart';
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
      ui.FragmentProgram.fromAsset('shaders/pixelate.frag').then(
        (p) => setState(() => _pixelate = p),
        onError: (Object e) {
          debugPrint('Pixelate shader unavailable, using blur: $e');
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final ci = c.cropping;
    final cropClip = ci != null && ci < c.project.clips.length ? c.project.clips[ci] : null;
    if (cropClip != null && identical(cropClip, c.currentClip) && cropClip.width > 0 && cropClip.height > 0) {
      return _cropEditor(ci!, cropClip);
    }
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: AspectRatio(
          aspectRatio: c.project.aspect,
          child: LayoutBuilder(
            builder: (context, box) {
              final size = box.biggest;
              final clip = c.currentClip;
              final dip = c.project.dipAt(c.position);
              Widget video = clip != null && clip.still
                // Image clips aren't in the player: draw them here, letterboxed like export.
                ? ColoredBox(color: Colors.black, child: Image.file(File(clip.path), fit: BoxFit.contain, gaplessPlayback: true))
                : Video(controller: widget.video, controls: NoVideoControls);
              if (clip != null && clip.hasColor) video = ColorFiltered(colorFilter: eqMatrix(clip), child: video);
              // Swapped constraints + contain-fit, then turned: same result as export's transpose + letterbox.
              if (clip != null && clip.rotation % 4 != 0) video = RotatedBox(quarterTurns: clip.rotation % 4, child: video);
              if (clip != null && clip.hasCrop && clip.width > 0 && clip.height > 0) video = _cropped(clip, size, video);
              return Stack(
                children: [
                  Positioned.fill(child: video),
                  // Transition dips sit under overlays, as in export (fades are applied per clip before overlays).
                  if (dip.amount > 0)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ColoredBox(
                          color: (dip.kind == Transition.white ? Colors.white : Colors.black).withValues(alpha: dip.amount),
                        ),
                      ),
                    ),
                  for (var i = 0; i < c.project.overlays.length; i++)
                    if (c.project.overlays[i].activeAt(c.position) || c.selectedOverlay == i) _box(i, size),
                  for (final s in c.project.subtitles)
                    if (s.activeAt(c.position)) _subtitle(s, size),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// Only the crop of [clip], contain-fitted in [frame] like export (crop, then scale and letterbox).
  Widget _cropped(Clip clip, Size frame, Widget video) {
    final k = clip.crop;
    final fit = applyBoxFit(BoxFit.contain, Size(clip.outWidth.toDouble(), clip.outHeight.toDouble()), frame).destination;
    final fw = fit.width / k.w, fh = fit.height / k.h; // the whole (uncropped) frame at that scale
    return Center(
      child: SizedBox.fromSize(
        size: fit,
        // Stack clips its overflow, so only the kept part shows.
        child: Stack(children: [Positioned(left: -k.x * fw, top: -k.y * fh, width: fw, height: fh, child: video)]),
      ),
    );
  }

  /// Clip [index] uncropped, with the kept area framed: drag inside to move it, drag an edge or corner to resize.
  Widget _cropEditor(int index, Clip clip) {
    final c = widget.c;
    final scheme = Theme.of(context).colorScheme;
    Widget video = clip.still
        ? Image.file(File(clip.path), fit: BoxFit.contain, gaplessPlayback: true)
        : Video(controller: widget.video, controls: NoVideoControls);
    if (clip.hasColor) video = ColorFiltered(colorFilter: eqMatrix(clip), child: video);
    if (clip.rotation % 4 != 0) video = RotatedBox(quarterTurns: clip.rotation % 4, child: video);
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.all(16), // room for the handles at the frame's edge
              child: Center(
                child: AspectRatio(
                  aspectRatio: clip.turnedWidth / clip.turnedHeight,
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final s = box.biggest;
                      final k = clip.crop;
                      final r = Rect.fromLTWH(k.x * s.width, k.y * s.height, k.w * s.width, k.h * s.height);
                      Widget drag({bool l = false, bool t = false, bool r = false, bool b = false, required Widget child}) =>
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onPanStart: (_) => c.beginTrim(),
                            onPanUpdate: (d) => c.dragCrop(index, d.delta.dx / s.width, d.delta.dy / s.height, l: l, t: t, r: r, b: b),
                            onPanEnd: (_) => c.endTrim(),
                            child: child,
                          );
                      const hs = 28.0; // handle touch size
                      Widget handle(double x, double y, {bool l = false, bool t = false, bool r = false, bool b = false}) => Positioned(
                        left: x - hs / 2,
                        top: y - hs / 2,
                        width: hs,
                        height: hs,
                        child: drag(
                          l: l,
                          t: t,
                          r: r,
                          b: b,
                          child: Center(
                            child: Container(
                              width: 16,
                              height: 16,
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.white, width: 2),
                              ),
                            ),
                          ),
                        ),
                      );
                      return Stack(
                        clipBehavior: ui.Clip.none,
                        children: [
                          Positioned.fill(child: video),
                          // Dim what will be thrown away.
                          Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _CropShade(r)))),
                          Positioned.fromRect(
                            rect: r,
                            child: drag(
                              child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: scheme.primary, width: 2))),
                            ),
                          ),
                          handle(r.left, r.top, l: true, t: true),
                          handle(r.right, r.top, r: true, t: true),
                          handle(r.left, r.bottom, l: true, b: true),
                          handle(r.right, r.bottom, r: true, b: true),
                          handle(r.center.dx, r.top, t: true),
                          handle(r.center.dx, r.bottom, b: true),
                          handle(r.left, r.center.dy, l: true),
                          handle(r.right, r.center.dy, r: true),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: FilledButton.icon(onPressed: c.endCrop, icon: const Icon(Icons.check_rounded), label: const Text('Listo')),
          ),
        ],
      ),
    );
  }

  /// Room around a box for its handles: Flutter only hit-tests inside a widget's bounds.
  static const _m = 40.0;

  Widget _box(int i, Size frame) {
    final c = widget.c;
    final o = c.project.overlays[i];
    final sel = c.selectedOverlay == i;
    final pos = o.posAt(c.position);
    final w = o.w * frame.width, h = o.h * frame.height;
    final scheme = Theme.of(context).colorScheme;
    final rotatable = o.kind != OverlayKind.pixelate;
    Widget handle(IconData icon, {required GestureDragUpdateCallback onUpdate}) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => c.beginTrim(),
      onPanUpdate: onUpdate,
      onPanEnd: (_) => c.endTrim(),
      child: Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
        child: Icon(icon, size: 15, color: scheme.onPrimary),
      ),
    );
    return Positioned(
      left: pos.x * frame.width - _m,
      top: pos.y * frame.height - _m,
      width: w + 2 * _m,
      height: h + 2 * _m,
      child: Opacity(
        // Selected but outside its time range: show faintly so it can still be placed.
        opacity: o.activeAt(c.position) ? o.opacityAt(c.position) : 0.35,
        child: Builder(
          builder: (boxContext) {
            return Stack(
              children: [
                Positioned(
                  left: _m,
                  top: _m,
                  width: w,
                  height: h,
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
                    // Only the picture turns; the drag area stays upright so moves follow the finger.
                    child: _animated(
                      o,
                      frame,
                      Transform.rotate(
                        angle: rotatable ? o.angle * math.pi / 180 : 0,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            _content(o, frame),
                            if (sel)
                              IgnorePointer(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(border: Border.all(color: scheme.primary, width: 2)),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (sel) ...[
                  Positioned(
                    left: _m + w - 13,
                    top: _m + h - 13,
                    child: handle(
                      Icons.open_in_full_rounded,
                      onUpdate: (d) => c.resizeOverlay(i, d.delta.dx / frame.width, d.delta.dy / frame.height),
                    ),
                  ),
                  if (rotatable)
                    Positioned(
                      left: _m + w / 2 - 13,
                      top: 4,
                      child: handle(
                        Icons.rotate_right_rounded,
                        onUpdate: (d) {
                          final box = boxContext.findRenderObject()! as RenderBox;
                          final v = d.globalPosition - box.localToGlobal(box.size.center(Offset.zero));
                          // Handle sits above the box, so pointing straight up is 0°.
                          c.rotateOverlay(i, math.atan2(v.dy, v.dx) * 180 / math.pi + 90);
                        },
                      ),
                    ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  /// Entry/exit motion (slide, zoom) for the current playhead; the fade itself is the box opacity.
  Widget _animated(OverlayItem o, Size frame, Widget child) {
    if (o.kind == OverlayKind.pixelate || !o.activeAt(widget.c.position)) return child;
    final p = o.animPose(widget.c.position);
    return Transform.translate(
      offset: Offset(p.dx * frame.width, p.dy * frame.height),
      child: Transform.scale(scale: p.scale, child: child),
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
      case OverlayKind.sticker:
        return CustomPaint(painter: _StickerPainter(o));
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
        return ClipRect(
          child: BackdropFilter(filter: filter, child: const SizedBox.expand()),
        );
    }
  }
}

/// Darkens everything outside [keep].
class _CropShade extends CustomPainter {
  _CropShade(this.keep);
  final Rect keep;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(keep);
    canvas.drawPath(path, Paint()..color = const Color(0xAA000000));
  }

  @override
  bool shouldRepaint(_CropShade old) => old.keep != keep;
}

class _StickerPainter extends CustomPainter {
  _StickerPainter(this.o) : _key = '${o.sticker}|${o.color}|${o.outline}|${o.w}|${o.h}';
  final OverlayItem o;
  final String _key; // the item is mutated in place

  @override
  void paint(Canvas canvas, Size size) => paintSticker(canvas, size, o);

  @override
  bool shouldRepaint(_StickerPainter old) => old._key != _key;
}

class _TextBoxPainter extends CustomPainter {
  // Repaints when a card's icon image finishes loading. The key snapshots every style field
  // (the item is mutated in place), so any change in the inspector shows up.
  _TextBoxPainter(this.o, this.frameH) : _key = '${o.toJson()}|$frameH', super(repaint: iconImagesVersion);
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
    for (var row = 0; row < 3; row++) ...[for (var col = 0; col < 3; col++) (row == col ? s : 0) + k * l[col], 0, off],
    0,
    0,
    0,
    1,
    0,
  ]);
}
