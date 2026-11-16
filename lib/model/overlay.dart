import 'dart:math' as math;

enum OverlayKind { text, image, pixelate, sticker }

/// Where a text card's icon sits relative to the text.
enum IconPos { left, right, top }

/// How an overlay enters and leaves (over [OverlayItem.fade]); all include a fade.
enum OverlayAnim { fade, slideUp, slideLeft, zoom }

/// Box position (top-left, normalized 0..1 of the output frame) at sequence time [t].
class Keyframe {
  Keyframe(this.t, this.x, this.y);
  Duration t;
  double x, y;

  Map<String, dynamic> toJson() => {'tUs': t.inMicroseconds, 'x': x, 'y': y};
  factory Keyframe.fromJson(Map<String, dynamic> j) =>
      Keyframe(Duration(microseconds: j['tUs'] as int), (j['x'] as num).toDouble(), (j['y'] as num).toDouble());
}

/// Something drawn over the video between [from] and [to] (sequence time):
/// a text box, an image/sticker, or a pixelated area.
/// Size is fixed; position can follow keyframes (linear in between) to track moving things.
class OverlayItem {
  OverlayItem({
    required this.kind,
    required this.from,
    required this.to,
    required this.w,
    required this.h,
    required List<Keyframe> keys,
    this.animated = false,
    this.text = '',
    this.fontSize = 0.06,
    this.color = 0xFFFFFFFF,
    this.background = 0x99000000,
    this.path,
    this.block = 0.03,
    this.fade = Duration.zero,
    this.fontFamily,
    this.bold = true,
    this.italic = false,
    this.outline = false,
    this.sticker,
    this.angle = 0,
    this.radius = 0.012,
    this.shadow = false,
    this.alignLeft = false,
    this.iconSticker,
    this.iconPath,
    this.iconScale = 1,
    this.iconPos = IconPos.left,
    this.anim = OverlayAnim.fade,
  }) : keys = keys..sort((a, b) => a.t.compareTo(b.t));

  final OverlayKind kind;
  Duration from, to;

  /// Box size, normalized to the output frame.
  double w, h;
  final List<Keyframe> keys;

  /// When true, moving the box records a keyframe at the playhead; otherwise it moves everywhere.
  bool animated;

  // Text
  String text;

  /// Font size as a fraction of the output height, so it scales with resolution.
  double fontSize;
  int color;

  /// Box fill behind text; fully transparent (alpha 0) = none.
  int background;

  // Image
  String? path;

  /// Pixel block size as a fraction of output height.
  double block;

  /// Fade in at [from] and out at [to] (text and images).
  Duration fade;

  /// System font family for text; null = the app's default font.
  String? fontFamily;
  bool bold, italic;

  /// Dark outline around the letters, readable over any footage.
  bool outline;

  /// Sticker key in the built-in catalog (lib/editor/stickers.dart); drawn in [color].
  String? sticker;

  /// Clockwise rotation in degrees around the box centre (text, stickers, images).
  double angle;

  // Text card styling.
  /// Corner radius of the background, as a fraction of the frame height.
  double radius;

  /// Drop shadow under the card (or under the letters when there's no background).
  bool shadow;
  bool alignLeft;

  /// Picture at the card's left: a built-in sticker key, or an image file (PNG with transparency).
  String? iconSticker, iconPath;

  bool get hasIcon => iconSticker != null || iconPath != null;

  /// Icon size relative to the default (about two lines of text).
  double iconScale;
  IconPos iconPos;

  OverlayAnim anim;

  /// Entry/exit progress at [t]: 0 at the very start/end, 1 once fully in. Without [fade] always 1.
  double animProgress(Duration t) => opacityAt(t);

  /// Animation pose at [t]: offset (fractions of the frame) and scale; opacity is [opacityAt].
  /// Eases out quadratically: e = (1 - k)², where k is [animProgress].
  ({double dx, double dy, double scale}) animPose(Duration t) {
    final e = math.pow(1 - animProgress(t), 2).toDouble();
    return switch (anim) {
      OverlayAnim.fade => (dx: 0, dy: 0, scale: 1),
      OverlayAnim.slideUp => (dx: 0, dy: slideUpBy * e, scale: 1),
      OverlayAnim.slideLeft => (dx: -slideLeftBy * e, dy: 0, scale: 1),
      OverlayAnim.zoom => (dx: 0, dy: 0, scale: 1 - zoomBy * e),
    };
  }

  static const slideUpBy = 0.06, slideLeftBy = 0.08, zoomBy = 0.15;

  Duration get length => to - from;

  /// Opacity at [t] from [fade]; 1 when not fading.
  double opacityAt(Duration t) {
    if (fade <= Duration.zero) return 1;
    final f = fade.inMicroseconds.toDouble();
    return [(t - from).inMicroseconds / f, (to - t).inMicroseconds / f, 1.0].reduce((a, b) => a < b ? a : b).clamp(0, 1);
  }

  bool activeAt(Duration t) => t >= from && t < to;

  /// Interpolated top-left at [t]; holds the first/last keyframe outside their range.
  ({double x, double y}) posAt(Duration t) {
    if (t <= keys.first.t) return (x: keys.first.x, y: keys.first.y);
    for (var i = 0; i + 1 < keys.length; i++) {
      final a = keys[i], b = keys[i + 1];
      if (t < b.t) {
        final f = (t - a.t).inMicroseconds / (b.t - a.t).inMicroseconds;
        return (x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f);
      }
    }
    return (x: keys.last.x, y: keys.last.y);
  }

  /// Keyframe within half a frame of [t], if any.
  int keyAt(Duration t) => keys.indexWhere((k) => (k.t - t).abs() < const Duration(milliseconds: 17));

  /// Places the box at [x],[y] (clamped inside the frame). Static overlays move as a whole;
  /// animated ones get a keyframe at [t].
  void setPos(Duration t, double x, double y) {
    x = x.clamp(0, 1 - w).toDouble();
    y = y.clamp(0, 1 - h).toDouble();
    if (!animated) {
      final dx = x - posAt(t).x, dy = y - posAt(t).y;
      for (final k in keys) {
        k.x = (k.x + dx).clamp(0, 1 - w).toDouble();
        k.y = (k.y + dy).clamp(0, 1 - h).toDouble();
      }
      return;
    }
    final i = keyAt(t);
    if (i >= 0) {
      keys[i]
        ..x = x
        ..y = y;
    } else {
      keys
        ..add(Keyframe(t, x, y))
        ..sort((a, b) => a.t.compareTo(b.t));
    }
  }

  /// Resizes, keeping the box inside the frame at every keyframe.
  void setSize(double nw, double nh) {
    final maxW = 1 - keys.map((k) => k.x).reduce((a, b) => a < b ? a : b);
    final maxH = 1 - keys.map((k) => k.y).reduce((a, b) => a < b ? a : b);
    w = nw.clamp(0.02, maxW).toDouble();
    h = nh.clamp(0.02, maxH).toDouble();
    for (final k in keys) {
      k.x = k.x.clamp(0, 1 - w).toDouble();
      k.y = k.y.clamp(0, 1 - h).toDouble();
    }
  }

  /// Moves the whole overlay in time, keyframes included.
  void shift(Duration d) {
    if (from + d < Duration.zero) d = -from;
    from += d;
    to += d;
    for (final k in keys) {
      k.t += d;
    }
  }

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'fromUs': from.inMicroseconds,
        'toUs': to.inMicroseconds,
        'w': w,
        'h': h,
        'keys': keys.map((k) => k.toJson()).toList(),
        'animated': animated,
        'text': text,
        'fontSize': fontSize,
        'color': color,
        'background': background,
        'path': path,
        'block': block,
        'fadeUs': fade.inMicroseconds,
        if (fontFamily != null) 'fontFamily': fontFamily,
        'bold': bold,
        'italic': italic,
        'outline': outline,
        if (sticker != null) 'sticker': sticker,
        if (angle != 0) 'angle': angle,
        'radius': radius,
        'shadow': shadow,
        'alignLeft': alignLeft,
        if (iconSticker != null) 'iconSticker': iconSticker,
        if (iconPath != null) 'iconPath': iconPath,
        if (iconScale != 1) 'iconScale': iconScale,
        if (iconPos != IconPos.left) 'iconPos': iconPos.name,
        if (anim != OverlayAnim.fade) 'anim': anim.name,
      };

  factory OverlayItem.fromJson(Map<String, dynamic> j) => OverlayItem(
        kind: OverlayKind.values.byName(j['kind'] as String),
        from: Duration(microseconds: j['fromUs'] as int),
        to: Duration(microseconds: j['toUs'] as int),
        w: (j['w'] as num).toDouble(),
        h: (j['h'] as num).toDouble(),
        keys: (j['keys'] as List).map((k) => Keyframe.fromJson(k as Map<String, dynamic>)).toList(),
        animated: j['animated'] as bool? ?? false,
        text: j['text'] as String? ?? '',
        fontSize: (j['fontSize'] as num?)?.toDouble() ?? 0.06,
        color: j['color'] as int? ?? 0xFFFFFFFF,
        background: j['background'] as int? ?? 0x99000000,
        path: j['path'] as String?,
        block: (j['block'] as num?)?.toDouble() ?? 0.03,
        fade: Duration(microseconds: j['fadeUs'] as int? ?? 0),
        fontFamily: j['fontFamily'] as String?,
        bold: j['bold'] as bool? ?? true,
        italic: j['italic'] as bool? ?? false,
        outline: j['outline'] as bool? ?? false,
        sticker: j['sticker'] as String?,
        angle: (j['angle'] as num?)?.toDouble() ?? 0,
        radius: (j['radius'] as num?)?.toDouble() ?? 0.012,
        shadow: j['shadow'] as bool? ?? false,
        alignLeft: j['alignLeft'] as bool? ?? false,
        iconSticker: j['iconSticker'] as String?,
        iconPath: j['iconPath'] as String?,
        iconScale: (j['iconScale'] as num?)?.toDouble() ?? 1,
        iconPos: IconPos.values.asNameMap()[j['iconPos']] ?? IconPos.left,
        anim: OverlayAnim.values.asNameMap()[j['anim']] ?? OverlayAnim.fade,
      );
}
