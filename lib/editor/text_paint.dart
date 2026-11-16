import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../model/project.dart';

/// Single source of truth for drawing a text overlay, used by the live preview
/// and by export (rendered to PNG), so both look the same at any resolution.
/// [frameH] is the height of the video frame the box sits in, in the same units as [size].
void paintTextBox(Canvas canvas, Size size, OverlayItem o, double frameH) {
  if (o.background >>> 24 != 0) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(frameH * 0.012)),
      Paint()..color = Color(o.background),
    );
  }
  final tp = _layout(o, frameH, size.width);
  tp.paint(canvas, Offset((size.width - tp.width) / 2, (size.height - tp.height) / 2));
  tp.dispose();
}

TextPainter _layout(OverlayItem o, double frameH, double boxW) => TextPainter(
      text: TextSpan(
        text: o.text,
        style: TextStyle(color: Color(o.color), fontSize: o.fontSize * frameH, fontWeight: FontWeight.w600, height: 1.2),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: (boxW - _pad(frameH) * 2).clamp(1, double.infinity));

double _pad(double frameH) => frameH * 0.015;

/// Normalized box height that fits the text at the box's current width, for a frame of [aspect].
double fitTextHeight(OverlayItem o, double aspect) {
  const frameH = 1000.0;
  final tp = _layout(o, frameH, o.w * aspect * frameH);
  final h = (tp.height + _pad(frameH) * 2) / frameH;
  tp.dispose();
  return h;
}

/// Renders the text box at output resolution ([frameW] x [frameH] frame) as PNG bytes.
Future<Uint8List> renderTextPng(OverlayItem o, int frameW, int frameH) async {
  final w = (o.w * frameW / 2).round() * 2, h = (o.h * frameH / 2).round() * 2;
  final rec = ui.PictureRecorder();
  paintTextBox(Canvas(rec), Size(w.toDouble(), h.toDouble()), o, frameH.toDouble());
  final img = await rec.endRecording().toImage(w, h);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return png!.buffer.asUint8List();
}

/// Renders subtitle [s] in the project's subtitle style onto a transparent full frame ([frameW] x [frameH]),
/// so all subtitles can be played back as one image sequence on top of the video.
Future<Uint8List> renderSubtitlePng(Project p, Subtitle s, int frameW, int frameH) async {
  final o = p.subtitleBox(s, (o) => fitTextHeight(o, frameW / frameH));
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec)..translate(o.keys.first.x * frameW, o.keys.first.y * frameH);
  paintTextBox(canvas, Size(o.w * frameW, o.h * frameH), o, frameH.toDouble());
  final img = await rec.endRecording().toImage(frameW, frameH);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return png!.buffer.asUint8List();
}
