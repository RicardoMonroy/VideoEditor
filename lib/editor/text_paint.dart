import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../model/project.dart';
import 'stickers.dart';

// ---- Inline formatting ----

/// Markup for formatting single words inside a text box (the editor's format bar inserts it):
/// `**negrita**`, `~cursiva~`, `++grande++`, `--pequeño--`, `{#RRGGBB color}`. Tags nest.
final _token = RegExp(r'\*\*(.+?)\*\*|~(.+?)~|\+\+(.+?)\+\+|--(.+?)--|\{#([0-9a-fA-F]{6}) (.+?)\}', dotAll: true);

/// Splits [text] into styled spans following the markup, starting from [style].
List<InlineSpan> richSpans(String text, TextStyle style) {
  final out = <InlineSpan>[];
  var i = 0;
  for (final m in _token.allMatches(text)) {
    if (m.start > i) out.add(TextSpan(text: text.substring(i, m.start), style: style));
    final fs = style.fontSize ?? 14;
    final (inner, s) = m[1] != null
        ? (m[1]!, style.copyWith(fontWeight: FontWeight.w900))
        : m[2] != null
            ? (m[2]!, style.copyWith(fontStyle: FontStyle.italic))
            : m[3] != null
                ? (m[3]!, style.copyWith(fontSize: fs * 1.6))
                : m[4] != null
                    ? (m[4]!, style.copyWith(fontSize: fs * 0.72))
                    // The outline pass paints with `foreground`, which can't be combined with a colour.
                    : (m[6]!, style.foreground != null ? style : style.copyWith(color: Color(int.parse('FF${m[5]}', radix: 16))));
    out.add(TextSpan(children: richSpans(inner, s)));
    i = m.end;
  }
  if (i < text.length) out.add(TextSpan(text: text.substring(i), style: style));
  return out;
}

/// The text without markup (for lists and the timeline label).
String plainText(String text) => text.replaceAllMapped(_token, (m) => plainText(m[1] ?? m[2] ?? m[3] ?? m[4] ?? m[6]!));

// ---- Icon images (PNG etc.) used inside cards ----

final _images = <String, ui.Image>{};
final _loading = <String, Future<void>>{};

/// Bumps when an icon image finishes loading, so painters showing it repaint.
final iconImagesVersion = ValueNotifier(0);

Future<void> loadIconImage(String path) => _loading[path] ??= () async {
      try {
        final codec = await ui.instantiateImageCodec(await File(path).readAsBytes());
        _images[path] = (await codec.getNextFrame()).image;
        iconImagesVersion.value++;
      } catch (_) {} // unreadable: the card just shows no picture
    }();

// ---- Layout ----

/// Single source of truth for drawing a text overlay, used by the live preview
/// and by export (rendered to PNG), so both look the same at any resolution.
/// [frameH] is the height of the video frame the box sits in, in the same units as [size].
void paintTextBox(Canvas canvas, Size size, OverlayItem o, double frameH) {
  final g = _Geometry(o, frameH, size.width);
  final card = Rect.fromLTWH(g.margin, g.margin, size.width - 2 * g.margin, size.height - 2 * g.margin);
  final hasBg = o.background >>> 24 != 0;
  if (hasBg) {
    final rr = RRect.fromRectAndRadius(card, Radius.circular(o.radius * frameH));
    if (o.shadow) {
      canvas.drawRRect(
        rr.shift(Offset(0, frameH * 0.008)),
        Paint()
          ..color = const Color(0x99000000)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, frameH * 0.012),
      );
    }
    canvas.drawRRect(rr, Paint()..color = Color(o.background));
  }
  final tp = _layout(o, frameH, g.textW, shadow: o.shadow && !hasBg);
  final top = o.hasIcon && o.iconPos == IconPos.top;
  // Text block position: beside the icon (left/right) or under it (top); left-aligned or centred in its column.
  final textLeft = card.left + g.pad + (o.hasIcon && o.iconPos == IconPos.left ? g.iconSpace : 0);
  final textTop = top ? card.top + g.pad + g.icon + g.gap : card.center.dy - tp.height / 2;
  final at = Offset(o.alignLeft ? textLeft : textLeft + (g.textW - tp.width) / 2, textTop);
  if (o.hasIcon) {
    final r = switch (o.iconPos) {
      IconPos.left => Rect.fromLTWH(card.left + g.pad, card.center.dy - g.icon / 2, g.icon, g.icon),
      IconPos.right => Rect.fromLTWH(card.right - g.pad - g.icon, card.center.dy - g.icon / 2, g.icon, g.icon),
      IconPos.top => Rect.fromLTWH(o.alignLeft ? card.left + g.pad : card.center.dx - g.icon / 2, card.top + g.pad, g.icon, g.icon),
    };
    if (o.iconSticker != null) {
      final s = OverlayItem(
        kind: OverlayKind.sticker,
        from: o.from,
        to: o.to,
        w: 1,
        h: 1,
        keys: [Keyframe(o.from, 0, 0)],
        sticker: o.iconSticker,
        color: stickerDef(o.iconSticker)?.color ?? o.color,
      );
      canvas.save();
      canvas.translate(r.left, r.top);
      paintSticker(canvas, r.size, s);
      canvas.restore();
    } else {
      final img = _images[o.iconPath];
      if (img == null) {
        loadIconImage(o.iconPath!);
      } else {
        final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
        final fit = applyBoxFit(BoxFit.contain, src.size, r.size);
        canvas.drawImageRect(img, src, Alignment.center.inscribe(fit.destination, r), Paint()..filterQuality = FilterQuality.high);
      }
    }
  }
  if (o.outline) {
    // Stroke pass under the fill: same layout, so the outline hugs the letters exactly.
    final stroke = _layout(o, frameH, g.textW,
        foreground: Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = o.fontSize * frameH * 0.14
          ..strokeJoin = StrokeJoin.round
          ..color = (Color(o.color).computeLuminance() > 0.4 ? const Color(0xFF000000) : const Color(0xFFFFFFFF)));
    stroke.paint(canvas, at);
    stroke.dispose();
  }
  tp.paint(canvas, at);
  tp.dispose();
}

/// Spacing inside a text box, all proportional to the frame so every resolution looks alike.
class _Geometry {
  _Geometry(OverlayItem o, double frameH, double boxW)
      : margin = o.shadow && o.background >>> 24 != 0 ? frameH * 0.03 : 0,
        pad = frameH * (o.background >>> 24 != 0 ? 0.022 : 0.015),
        icon = o.hasIcon ? o.fontSize * frameH * 1.9 * o.iconScale : 0,
        top = o.hasIcon && o.iconPos == IconPos.top {
    gap = pad * 0.6;
    // A side icon takes width from the text; a top icon takes height instead.
    iconSpace = icon > 0 && !top ? icon + pad : 0;
    textW = math.max(1, boxW - 2 * margin - 2 * pad - iconSpace);
  }

  final bool top;
  late final double gap;

  /// Content height for a text block of [textH].
  double contentH(double textH) => top ? icon + gap + textH : math.max(textH, icon);

  /// Room around the card for its shadow.
  final double margin;
  final double pad, icon;
  late final double iconSpace, textW;
}

TextPainter _layout(OverlayItem o, double frameH, double maxW, {Paint? foreground, bool shadow = false}) {
  final base = TextStyle(
    color: foreground == null ? Color(o.color) : null,
    foreground: foreground,
    fontSize: o.fontSize * frameH,
    fontFamily: o.fontFamily,
    fontWeight: o.bold ? FontWeight.w700 : FontWeight.w400,
    fontStyle: o.italic ? FontStyle.italic : FontStyle.normal,
    height: 1.2,
    shadows: shadow && foreground == null
        ? [Shadow(color: const Color(0xAA000000), offset: Offset(0, frameH * 0.004), blurRadius: frameH * 0.01)]
        : null,
  );
  return TextPainter(
    text: TextSpan(children: richSpans(o.text, base), style: base),
    textAlign: o.alignLeft ? TextAlign.left : TextAlign.center,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxW);
}

/// Normalized box height that fits the text (and its icon and shadow) at the box's current width,
/// for a frame of [aspect].
double fitTextHeight(OverlayItem o, double aspect) {
  const frameH = 1000.0;
  final g = _Geometry(o, frameH, o.w * aspect * frameH);
  final tp = _layout(o, frameH, g.textW);
  final h = (g.contentH(tp.height) + g.pad * 2 + g.margin * 2) / frameH;
  tp.dispose();
  return h;
}

/// Renders the text box at output resolution ([frameW] x [frameH] frame) as PNG bytes.
Future<Uint8List> renderTextPng(OverlayItem o, int frameW, int frameH) async {
  if (o.iconPath != null) await loadIconImage(o.iconPath!);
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
