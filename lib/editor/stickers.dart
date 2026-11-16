import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../model/project.dart';

/// How a drawn (non-icon) sticker looks.
enum BadgeShape {
  /// Filled label with an inner frame (e.g. "CONTENIDO EXPLÍCITO").
  box,

  /// Rubber stamp: thick frame and letters, see-through inside ("CENSURADO").
  stamp,

  /// Speech bubble with a tail.
  bubble,

  /// Comic-book explosion ("¡BOOM!").
  burst,

  /// Plain censor bar.
  bar,

  /// Pixel-art meme sunglasses.
  sunglasses,
}

/// One sticker: either a Material Symbols glyph ([icon]) or a drawn badge ([shape] + [text]).
/// [aspect] is width / height on screen; [color] the starting colour (the user can change it).
class StickerDef {
  const StickerDef(this.label, {this.icon, this.shape, this.text = '', this.aspect = 1, this.color = 0xFFFFD54F});
  final String label;
  final IconData? icon;
  final BadgeShape? shape;
  final String text;
  final double aspect;
  final int color;
}

const _black = 0xFF111111, _white = 0xFFFFFFFF, _red = 0xFFE53935, _yellow = 0xFFFFD54F;

/// Built-in vector stickers. Icons are Material Symbols glyphs (Google publishes the same shapes as SVG);
/// badges are drawn here. Both scale to any size, take any colour and draw identically in preview and export.
/// Keys are stored in projects: never rename one.
const stickerGroups = <(String, Map<String, StickerDef>)>[
  (
    'Avisos',
    {
      'explicit': StickerDef('Explícito', shape: BadgeShape.box, text: 'CONTENIDO\nEXPLÍCITO', aspect: 1.6, color: _black),
      'censored': StickerDef('Censurado', shape: BadgeShape.stamp, text: 'CENSURADO', aspect: 3.2, color: _red),
      'censor_bar': StickerDef('Barra', shape: BadgeShape.bar, aspect: 4, color: _black),
      'spoiler': StickerDef('Spoiler', shape: BadgeShape.box, text: 'SPOILER', aspect: 2.8, color: _red),
      'live': StickerDef('En vivo', shape: BadgeShape.box, text: '● EN VIVO', aspect: 2.8, color: _red),
      'not_a_joke': StickerDef('No es broma', shape: BadgeShape.stamp, text: 'NO ES\nBROMA', aspect: 1.8, color: 0xFFFF9800),
    },
  ),
  (
    'Memes',
    {
      'sunglasses': StickerDef('Lentes', shape: BadgeShape.sunglasses, aspect: 4.4, color: _black),
      'lol': StickerDef('LOL', shape: BadgeShape.bubble, text: 'LOL', aspect: 1.5, color: _white),
      'jajaja': StickerDef('Jajaja', shape: BadgeShape.bubble, text: 'JAJAJA', aspect: 1.9, color: _white),
      'neta': StickerDef('¿Neta?', shape: BadgeShape.bubble, text: '¿NETA?', aspect: 1.8, color: _white),
      'ups': StickerDef('Ups', shape: BadgeShape.bubble, text: 'UPS…', aspect: 1.5, color: _white),
      'xd': StickerDef('XD', shape: BadgeShape.box, text: 'XD', aspect: 1.4, color: _yellow),
      'omg': StickerDef('OMG', shape: BadgeShape.box, text: 'OMG', aspect: 1.8, color: 0xFFFF4FA3),
      'wtf': StickerDef('WTF', shape: BadgeShape.box, text: 'WTF?!', aspect: 2.1, color: 0xFF9D8CFF),
      'bruh': StickerDef('Bruh', shape: BadgeShape.box, text: 'BRUH', aspect: 2, color: 0xFF607D8B),
      'plot_twist': StickerDef('Plot twist', shape: BadgeShape.box, text: 'PLOT\nTWIST', aspect: 1.6, color: _black),
      'fail': StickerDef('Fail', shape: BadgeShape.stamp, text: 'FAIL', aspect: 2.4, color: _red),
      'epic': StickerDef('Épico', shape: BadgeShape.stamp, text: 'ÉPICO', aspect: 2.6, color: 0xFFFFC107),
      'beast_mode': StickerDef('Modo bestia', shape: BadgeShape.stamp, text: 'MODO\nBESTIA', aspect: 1.8, color: 0xFF5BF0A0),
    },
  ),
  (
    'Cómic',
    {
      'boom': StickerDef('¡Boom!', shape: BadgeShape.burst, text: '¡BOOM!', aspect: 1.5, color: _yellow),
      'pow': StickerDef('¡Pow!', shape: BadgeShape.burst, text: '¡POW!', aspect: 1.4, color: 0xFFFF9800),
      'zas': StickerDef('¡Zas!', shape: BadgeShape.burst, text: '¡ZAS!', aspect: 1.4, color: 0xFF00E5FF),
      'wow': StickerDef('¡Wow!', shape: BadgeShape.burst, text: '¡WOW!', aspect: 1.4, color: 0xFFFF4FA3),
      'crash': StickerDef('¡Crash!', shape: BadgeShape.burst, text: '¡CRASH!', aspect: 1.6, color: _white),
    },
  ),
  (
    'Flechas',
    {
      'arrow_right': StickerDef('Derecha', icon: Icons.arrow_forward_rounded),
      'arrow_left': StickerDef('Izquierda', icon: Icons.arrow_back_rounded),
      'arrow_up': StickerDef('Arriba', icon: Icons.arrow_upward_rounded),
      'arrow_down': StickerDef('Abajo', icon: Icons.arrow_downward_rounded),
      'arrow_ne': StickerDef('Diagonal', icon: Icons.north_east_rounded),
      'arrow_se': StickerDef('Diagonal', icon: Icons.south_east_rounded),
      'turn_right': StickerDef('Gira', icon: Icons.turn_right_rounded),
      'turn_left': StickerDef('Gira', icon: Icons.turn_left_rounded),
      'double_arrow': StickerDef('Doble', icon: Icons.double_arrow_rounded),
      'chevrons_down': StickerDef('Mira abajo', icon: Icons.keyboard_double_arrow_down_rounded),
    },
  ),
  (
    'Señales',
    {
      'ring': StickerDef('Círculo', icon: Icons.radio_button_unchecked_rounded),
      'frame': StickerDef('Recuadro', icon: Icons.crop_square_rounded),
      'check': StickerDef('Bien', icon: Icons.check_circle_rounded),
      'cross': StickerDef('Mal', icon: Icons.cancel_rounded),
      'warning': StickerDef('Cuidado', icon: Icons.warning_rounded),
      'info': StickerDef('Info', icon: Icons.info_rounded),
      'question': StickerDef('Pregunta', icon: Icons.help_rounded),
      'exclamation': StickerDef('¡!', icon: Icons.priority_high_rounded),
      'block': StickerDef('Prohibido', icon: Icons.block_rounded),
      'eye': StickerDef('Mira', icon: Icons.visibility_rounded),
    },
  ),
  (
    'Reacciones',
    {
      'heart': StickerDef('Corazón', icon: Icons.favorite_rounded),
      'thumb_up': StickerDef('Me gusta', icon: Icons.thumb_up_rounded),
      'thumb_down': StickerDef('No me gusta', icon: Icons.thumb_down_rounded),
      'star': StickerDef('Estrella', icon: Icons.star_rounded),
      'fire': StickerDef('Fuego', icon: Icons.local_fire_department_rounded),
      'happy': StickerDef('Feliz', icon: Icons.sentiment_very_satisfied_rounded),
      'sad': StickerDef('Triste', icon: Icons.sentiment_dissatisfied_rounded),
      'party': StickerDef('Fiesta', icon: Icons.celebration_rounded),
      'sparkles': StickerDef('Brillo', icon: Icons.auto_awesome_rounded),
      'bolt': StickerDef('Rayo', icon: Icons.bolt_rounded),
      'trophy': StickerDef('Trofeo', icon: Icons.emoji_events_rounded),
      'music': StickerDef('Música', icon: Icons.music_note_rounded),
      'chat': StickerDef('Globo', icon: Icons.chat_bubble_rounded),
    },
  ),
  (
    'Ruta y viaje',
    {
      'pin': StickerDef('Ubicación', icon: Icons.place_rounded),
      'flag': StickerDef('Meta', icon: Icons.flag_rounded),
      'route': StickerDef('Ruta', icon: Icons.route_rounded),
      'compass': StickerDef('Brújula', icon: Icons.explore_rounded),
      'mountain': StickerDef('Montaña', icon: Icons.terrain_rounded),
      'landscape': StickerDef('Paisaje', icon: Icons.landscape_rounded),
      'bike': StickerDef('Bici', icon: Icons.directions_bike_rounded),
      'moto': StickerDef('Moto', icon: Icons.two_wheeler_rounded),
      'car': StickerDef('Auto', icon: Icons.directions_car_rounded),
      'hiking': StickerDef('Senderismo', icon: Icons.hiking_rounded),
      'speed': StickerDef('Velocidad', icon: Icons.speed_rounded),
      'camera': StickerDef('Cámara', icon: Icons.photo_camera_rounded),
      'sun': StickerDef('Sol', icon: Icons.wb_sunny_rounded),
      'night': StickerDef('Noche', icon: Icons.nights_stay_rounded),
      'fuel': StickerDef('Gasolina', icon: Icons.local_gas_station_rounded),
      'food': StickerDef('Comida', icon: Icons.restaurant_rounded),
      'water': StickerDef('Agua', icon: Icons.water_drop_rounded),
      'paw': StickerDef('Mascota', icon: Icons.pets_rounded),
      'clock': StickerDef('Hora', icon: Icons.schedule_rounded),
    },
  ),
];

StickerDef? stickerDef(String? key) {
  for (final (_, g) in stickerGroups) {
    final d = g[key];
    if (d != null) return d;
  }
  return null;
}

/// Glyph for lists (timeline bar, buttons); drawn badges show a generic label icon.
IconData? stickerIcon(String? key) {
  final d = stickerDef(key);
  return d == null ? null : (d.icon ?? Icons.sell_rounded);
}

/// Draws sticker [o] centered in [size], as big as fits, in its colour (with optional outline).
void paintSticker(Canvas canvas, Size size, OverlayItem o) {
  final def = stickerDef(o.sticker);
  if (def == null) return;
  final color = Color(o.color);
  if (def.shape != null) {
    // Badge: largest rect of its aspect that fits the box.
    final bw = size.width / size.height > def.aspect ? size.height * def.aspect : size.width;
    final r = Rect.fromCenter(center: size.center(Offset.zero), width: bw, height: bw / def.aspect);
    return _paintBadge(canvas, r, def, color);
  }
  final icon = def.icon!;
  final side = size.shortestSide;
  TextPainter glyph({Paint? foreground}) => TextPainter(
        text: TextSpan(
          text: String.fromCharCode(icon.codePoint),
          style: TextStyle(
            fontFamily: icon.fontFamily,
            package: icon.fontPackage,
            fontSize: side,
            height: 1,
            color: foreground == null ? color : null,
            foreground: foreground,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
  final fill = glyph();
  final at = Offset((size.width - fill.width) / 2, (size.height - fill.height) / 2);
  if (o.outline) {
    final stroke = glyph(
        foreground: Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = side * 0.06
          ..strokeJoin = StrokeJoin.round
          ..color = _contrast(color));
    stroke.paint(canvas, at);
    stroke.dispose();
  }
  fill.paint(canvas, at);
  fill.dispose();
}

Color _contrast(Color c) => c.computeLuminance() > 0.4 ? const Color(0xFF111111) : Colors.white;

/// Big bold letters fitted inside [r] (scaled down from a reference size until they fit).
void _fitText(Canvas canvas, Rect r, String text, Color color, {Color? stroke, double weightScale = 1}) {
  TextPainter lay(double fs, {Paint? fg}) => TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontSize: fs,
            fontWeight: FontWeight.w900,
            height: 1.05,
            letterSpacing: fs * 0.04,
            color: fg == null ? color : null,
            foreground: fg,
          ),
        ),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout();
  final probe = lay(100);
  final fs = 100 * [r.width / probe.width, r.height / probe.height].reduce((a, b) => a < b ? a : b);
  probe.dispose();
  Offset at(Size s) => Offset(r.center.dx - s.width / 2, r.center.dy - s.height / 2);
  if (stroke != null) {
    final st = lay(fs,
        fg: Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = fs * 0.14 * weightScale
          ..strokeJoin = StrokeJoin.round
          ..color = stroke);
    st.paint(canvas, at(st.size));
    st.dispose();
  }
  final tp = lay(fs);
  tp.paint(canvas, at(tp.size));
  tp.dispose();
}

void _paintBadge(Canvas canvas, Rect r, StickerDef d, Color color) {
  final unit = r.shortestSide;
  final ink = _contrast(color);
  switch (d.shape!) {
    case BadgeShape.box:
      canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(unit * 0.08)), Paint()..color = color);
      canvas.drawRRect(
        RRect.fromRectAndRadius(r.deflate(unit * 0.07), Radius.circular(unit * 0.05)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = unit * 0.035
          ..color = ink,
      );
      _fitText(canvas, r.deflate(unit * 0.17), d.text, ink);
    case BadgeShape.stamp:
      final frame = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = unit * 0.09
        ..color = color;
      canvas.drawRRect(RRect.fromRectAndRadius(r.deflate(unit * 0.05), Radius.circular(unit * 0.1)), frame);
      _fitText(canvas, r.deflate(unit * 0.2), d.text, color);
    case BadgeShape.bubble:
      final body = Rect.fromLTRB(r.left, r.top, r.right, r.bottom - unit * 0.22);
      final path = Path()
        ..addRRect(RRect.fromRectAndRadius(body, Radius.circular(unit * 0.3)))
        ..moveTo(body.left + body.width * 0.18, body.bottom - 1)
        ..lineTo(body.left + body.width * 0.12, r.bottom)
        ..lineTo(body.left + body.width * 0.36, body.bottom - 1)
        ..close();
      canvas.drawPath(path, Paint()..color = color);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = unit * 0.035
          ..color = ink,
      );
      _fitText(canvas, body.deflate(unit * 0.16), d.text, ink);
    case BadgeShape.burst:
      const points = 14;
      final path = Path();
      for (var k = 0; k < points * 2; k++) {
        final a = k * math.pi / points - math.pi / 2;
        final rad = k.isEven ? 1.0 : 0.72;
        final p = Offset(r.center.dx + math.cos(a) * r.width / 2 * rad, r.center.dy + math.sin(a) * r.height / 2 * rad);
        k == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      path.close();
      canvas.drawPath(path, Paint()..color = color);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = unit * 0.04
          ..strokeJoin = StrokeJoin.round
          ..color = const Color(0xFF111111),
      );
      final letters = color.computeLuminance() > 0.5 ? const Color(0xFFD32F2F) : Colors.white;
      _fitText(canvas, Rect.fromCenter(center: r.center, width: r.width * 0.56, height: r.height * 0.42), d.text, letters,
          stroke: const Color(0xFF111111));
    case BadgeShape.bar:
      canvas.drawRect(r, Paint()..color = color);
    case BadgeShape.sunglasses:
      const rows = [
        'XXXXXXXXXXXXXXXXXXXXXX',
        '.XWWXXXXX....XWWXXXXX.',
        '.XXWWXXXX....XXWWXXXX.',
        '..XXXXXX......XXXXXX..',
        '...XXXX........XXXX...',
      ];
      final cell = math.min(r.width / rows.first.length, r.height / rows.length);
      final origin = r.center - Offset(cell * rows.first.length / 2, cell * rows.length / 2);
      final dark = Paint()..color = color, shine = Paint()..color = Colors.white;
      for (var y = 0; y < rows.length; y++) {
        for (var x = 0; x < rows[y].length; x++) {
          final ch = rows[y][x];
          if (ch == '.') continue;
          // +0.5 px overlap so neighbouring cells never show hairline seams.
          canvas.drawRect(Rect.fromLTWH(origin.dx + x * cell, origin.dy + y * cell, cell + 0.5, cell + 0.5), ch == 'W' ? shine : dark);
        }
      }
  }
}

/// Renders sticker [o] at output resolution as PNG bytes (export).
Future<Uint8List> renderStickerPng(OverlayItem o, int frameW, int frameH) async {
  final w = (o.w * frameW / 2).round() * 2, h = (o.h * frameH / 2).round() * 2;
  final rec = ui.PictureRecorder();
  paintSticker(Canvas(rec), Size(w.toDouble(), h.toDouble()), o);
  final img = await rec.endRecording().toImage(w, h);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return png!.buffer.asUint8List();
}
