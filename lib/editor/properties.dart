import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../model/project.dart';
import 'editor_controller.dart';
import 'font_picker.dart';
import 'stickers.dart';

/// Icon and name of what's selected, for the inspector header. Null when nothing is.
(IconData, String)? selectionTitle(EditorController c) {
  final oi = c.selectedOverlay;
  if (oi != null) {
    final o = c.project.overlays[oi];
    return switch (o.kind) {
      OverlayKind.text => (Icons.title_rounded, 'Texto'),
      OverlayKind.sticker => (stickerIcon(o.sticker) ?? Icons.emoji_emotions_rounded, 'Sticker'),
      OverlayKind.image => (Icons.image_rounded, 'Imagen'),
      OverlayKind.pixelate => (Icons.blur_on_rounded, 'Pixelado'),
    };
  }
  if (c.selectedSubtitle != null) return (Icons.subtitles_rounded, 'Subtítulo');
  if (c.selectedAudio != null) return (Icons.graphic_eq_rounded, 'Audio');
  final vi = c.selected;
  if (vi != null) {
    return c.project.clips[vi].still ? (Icons.crop_original_rounded, 'Clip de imagen') : (Icons.movie_rounded, 'Clip de video');
  }
  return null;
}

/// Inspector: settings of the selected clip, sound, overlay or subtitle, in labelled sections
/// (label on the left, control on the right). Empty when nothing is selected.
class Properties extends StatefulWidget {
  const Properties({
    super.key,
    required this.c,
    required this.onEditText,
    required this.onEditSubtitle,
    required this.onAutoTrack,
    required this.onPreviewTransition,
  });
  final EditorController c;
  final void Function(int index) onEditText;
  final void Function(int index) onEditSubtitle;
  final void Function(int index) onAutoTrack;

  /// Renders and plays a short clip around the cut after clip [index] (blends can't play live).
  final void Function(int index) onPreviewTransition;

  @override
  State<Properties> createState() => _PropertiesState();
}

class _PropertiesState extends State<Properties> {
  EditorController get c => widget.c;

  /// Largest centred square of [clip]'s turned frame.
  static CropRect _square(Clip clip) {
    final w = clip.turnedWidth.toDouble(), h = clip.turnedHeight.toDouble();
    if (w <= 0 || h <= 0) return Clip.fullFrame;
    return w > h ? (x: (1 - h / w) / 2, y: 0, w: h / w, h: 1) : (x: 0, y: (1 - w / h) / 2, w: 1, h: w / h);
  }

  static const _textColors = [
    0xFFFFFFFF,
    0xFF000000,
    0xFFFFD54F,
    0xFFFF9800,
    0xFFF44336,
    0xFFFF4FA3,
    0xFF9D8CFF,
    0xFF2196F3,
    0xFF00E5FF,
    0xFF5BF0A0,
  ];
  static const _backgrounds = [0x00000000, 0x99000000, 0xF2161A22, 0xF2FFFFFF, 0xFFFFEB3B, 0xFF5A3EA6];

  static const _fine = Duration(milliseconds: 10);
  static const _coarse = Duration(milliseconds: 100);
  static const _fadeStep = Duration(milliseconds: 500);

  @override
  Widget build(BuildContext context) {
    final oi = c.selectedOverlay, si = c.selectedSubtitle, ai = c.selectedAudio, vi = c.selected;
    final sections = oi != null
        ? _overlay(oi)
        : si != null
        ? _subtitle(si)
        : ai != null
        ? _audio(ai)
        : vi != null
        ? _clip(vi)
        : const <Widget>[];
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: sections),
    );
  }

  // ---- What each selection shows ----

  List<Widget> _clip(int vi) {
    final clip = c.project.clips[vi];
    return [
      // An image clip has no sound or speed; its length is set with the timeline handles.
      if (!clip.still)
        _section('Audio', [
          _row(
            'Sonido',
            Align(
              alignment: Alignment.centerLeft,
              child: Switch(value: !clip.muted, onChanged: (v) => c.change((p) => p.clips[vi].muted = !v)),
            ),
          ),
          _row('Volumen', _percent(clip.volume, maxVolume, (v) => c.project.clips[vi].volume = v, enabled: !clip.muted)),
          _row('Desfase', _nudge(clip.audioOffset, (d) => c.change((p) => p.clips[vi].audioOffset += d), signed: true)),
        ]),
      _section('Velocidad y orientación', [
        if (!clip.still)
          _row('Velocidad', _choices<double>(speeds, clip.speed, (v) => '${v}x', (v) => c.change((p) => p.clips[vi].speed = v))),
        _row(
          'Rotación',
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              // The crop is in the turned frame, so it no longer fits after a turn.
              onPressed: () => c.change(
                (p) => p.clips[vi]
                  ..rotation = (p.clips[vi].rotation + 1) % 4
                  ..crop = Clip.fullFrame,
              ),
              icon: const Icon(Icons.rotate_right_rounded),
              label: Text('${clip.rotation * 90}°'),
            ),
          ),
        ),
      ]),
      _section('Recorte', [
        _row(
          'Área',
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              if (c.cropping == vi)
                FilledButton.icon(onPressed: c.endCrop, icon: const Icon(Icons.check_rounded), label: const Text('Listo'))
              else
                OutlinedButton.icon(
                  onPressed: clip.width > 0 ? () => c.startCrop(vi) : null,
                  icon: const Icon(Icons.crop_rounded),
                  label: Text(clip.hasCrop ? 'Ajustar' : 'Recortar'),
                ),
              if (clip.hasCrop)
                TextButton(onPressed: () => c.change((p) => p.clips[vi].crop = Clip.fullFrame), child: const Text('Quitar')),
            ],
          ),
        ),
        _row(
          'Rápido',
          Wrap(
            spacing: 4,
            children: [
              for (final (label, k) in <(String, CropRect)>[
                ('Mitad de arriba', (x: 0, y: 0, w: 1, h: 0.5)),
                ('Mitad de abajo', (x: 0, y: 0.5, w: 1, h: 0.5)),
                ('Cuadrado', _square(clip)),
              ])
                ActionChip(label: Text(label), onPressed: clip.width > 0 ? () => c.change((p) => p.clips[vi].crop = k) : null),
            ],
          ),
        ),
        if (clip.hasCrop && vi != 0)
          Text(
            'El formato del video lo marca el primer clip; este se ajusta con barras si su forma es distinta.',
            style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
      ]),
      _section('Color', [
        _row('Brillo', _slider(clip.brightness, -0.5, 0.5, (v) => clip.brightness = v, (v) => v.toStringAsFixed(2))),
        _row('Contraste', _slider(clip.contrast, 0.5, 2, (v) => clip.contrast = v, (v) => v.toStringAsFixed(2))),
        _row('Saturación', _slider(clip.saturation, 0, 2, (v) => clip.saturation = v, (v) => v.toStringAsFixed(2))),
        _row(
          '',
          Wrap(
            spacing: 8,
            children: [
              TextButton(onPressed: () => c.change((p) => p.clips[vi].saturation = 0), child: const Text('Blanco y negro')),
              TextButton(
                onPressed: clip.hasColor
                    ? () => c.change(
                        (p) => p.clips[vi]
                          ..brightness = 0
                          ..contrast = 1
                          ..saturation = 1,
                      )
                    : null,
                child: const Text('Restablecer'),
              ),
            ],
          ),
        ),
      ]),
      _section(vi == c.project.clips.length - 1 ? 'Transición al final' : 'Transición al siguiente clip', [
        _row(
          'Tipo',
          _choices<Transition>(
            // Blends need a next clip; the last clip can only dip out.
            vi == c.project.clips.length - 1 ? Transition.values.where((t) => !t.isCross).toList() : Transition.values,
            clip.transition,
            (v) => switch (v) {
              Transition.none => 'Corte',
              Transition.dissolve => 'Disolver',
              Transition.slide => 'Deslizar',
              Transition.wipe => 'Barrido',
              Transition.black => 'A negro',
              Transition.white => 'A blanco',
            },
            (v) => c.change((p) => p.clips[vi].transition = v),
          ),
        ),
        if (clip.transition.isCross)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => widget.onPreviewTransition(vi),
              icon: const Icon(Icons.play_circle_outline_rounded),
              label: const Text('Ver transición'),
            ),
          ),
        if (clip.transition != Transition.none)
          _row(
            'Duración',
            _choices<Duration>(
              const [Duration(milliseconds: 500), Duration(seconds: 1), Duration(seconds: 2)],
              clip.transitionLength,
              (v) => '${v.inMilliseconds / 1000} s',
              (v) => c.change((p) => p.clips[vi].transitionLength = v),
            ),
          ),
      ]),
    ];
  }

  List<Widget> _audio(int ai) {
    final a = c.project.audio[ai];
    final maxFade = a.length * 0.5;
    Duration fade(Duration v) => v < Duration.zero ? Duration.zero : (v > maxFade ? maxFade : v);
    return [
      _section('Sonido', [
        _row('Volumen', _percent(a.volume, maxVolume, (v) => c.project.audio[ai].volume = v)),
        _row('Posición', _nudge(a.at, (d) => c.change((p) => p.moveAudio(ai, p.audio[ai].at + d)))),
      ]),
      _section('Fundidos', [
        _row('Entrada', _stepper(a.fadeIn, (d) => c.change((p) => p.audio[ai].fadeIn = fade(p.audio[ai].fadeIn + d)))),
        _row('Salida', _stepper(a.fadeOut, (d) => c.change((p) => p.audio[ai].fadeOut = fade(p.audio[ai].fadeOut + d)))),
      ]),
    ];
  }

  List<Widget> _subtitle(int i) {
    final p = c.project;
    return [
      _section('Subtítulo', [
        FilledButton.tonalIcon(
          onPressed: () => widget.onEditSubtitle(i),
          icon: const Icon(Icons.edit_rounded),
          label: const Text('Editar texto'),
        ),
        _row(
          'Tiempo',
          Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                onPressed: () => c.subtitleEdgeHere(i, start: true),
                icon: const Icon(Icons.first_page_rounded),
                label: const Text('Inicio aquí'),
              ),
              TextButton.icon(
                onPressed: () => c.subtitleEdgeHere(i, start: false),
                icon: const Icon(Icons.last_page_rounded),
                label: const Text('Fin aquí'),
              ),
            ],
          ),
        ),
      ]),
      _section('Estilo de todos los subtítulos', [
        _row('Fuente', _fontButton(p.subFontFamily, (f) => c.change((p) => p.subFontFamily = f))),
        _row('Tamaño', _slider(p.subFontSize, 0.03, 0.1, (v) => p.subFontSize = v, (v) => '${(v * 1000).round()}')),
        _row('Altura', _slider(p.subBottom, 0.2, 1, (v) => p.subBottom = v, (v) => '${(v * 100).round()} %')),
        _row('Color', _swatches(_textColors, p.subColor, (v) => c.change((p) => p.subColor = v))),
        _row('Fondo', _swatches(_backgrounds, p.subBackground, (v) => c.change((p) => p.subBackground = v))),
      ]),
    ];
  }

  List<Widget> _overlay(int i) {
    final o = c.project.overlays[i];
    final k = o.keyAt(c.position);
    void restyle(void Function() f) => c.change((_) {
      f();
      c.refitText(i);
    });
    return [
      if (o.kind == OverlayKind.text) ...[
        _section('Texto', [
          FilledButton.tonalIcon(
            onPressed: () => widget.onEditText(i),
            icon: const Icon(Icons.edit_rounded),
            label: const Text('Editar texto'),
          ),
          _row('Fuente', _fontButton(o.fontFamily, (f) => restyle(() => o.fontFamily = f))),
          _row(
            'Tamaño',
            _slider(o.fontSize, 0.02, 0.2, (v) {
              o.fontSize = v;
              c.refitText(i);
            }, (v) => '${(v * 1000).round()}'),
          ),
          _row(
            'Estilo',
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                _toggle(
                  'B',
                  o.bold,
                  (v) => restyle(() => o.bold = v),
                  style: const TextStyle(fontWeight: FontWeight.w900),
                  tip: 'Negrita',
                ),
                _toggle(
                  'I',
                  o.italic,
                  (v) => restyle(() => o.italic = v),
                  style: const TextStyle(fontStyle: FontStyle.italic),
                  tip: 'Cursiva',
                ),
                _toggle('Contorno', o.outline, (v) => c.change((_) => o.outline = v)),
              ],
            ),
          ),
        ]),
        _section('Color', [
          _row('Letras', _swatches(_textColors, o.color, (v) => c.change((p) => p.overlays[i].color = v))),
          _row('Fondo', _swatches(_backgrounds, o.background, (v) => restyle(() => o.background = v))),
        ]),
        _section('Tarjeta', [
          _row(
            'Alinear',
            Wrap(
              spacing: 4,
              children: [
                _toggle('Izquierda', o.alignLeft, (_) => restyle(() => o.alignLeft = true)),
                _toggle('Centro', !o.alignLeft, (_) => restyle(() => o.alignLeft = false)),
              ],
            ),
          ),
          _row('Esquinas', _slider(o.radius, 0, 0.06, (v) => o.radius = v, (v) => '${(v * 1000).round()}')),
          _row(
            'Sombra',
            Align(
              alignment: Alignment.centerLeft,
              child: Switch(value: o.shadow, onChanged: (v) => restyle(() => o.shadow = v)),
            ),
          ),
          _row(
            'Ícono',
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    final key = await _pickSticker();
                    if (key == null) return;
                    restyle(
                      () => o
                        ..iconSticker = key
                        ..iconPath = null,
                    );
                  },
                  icon: Icon(stickerIcon(o.iconSticker) ?? Icons.emoji_emotions_rounded, size: 18),
                  label: const Text('Sticker'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    final path = (await FilePicker.pickFile(type: FileType.image))?.path;
                    if (path == null) return;
                    restyle(
                      () => o
                        ..iconPath = path
                        ..iconSticker = null,
                    );
                  },
                  icon: const Icon(Icons.image_rounded, size: 18),
                  label: const Text('Imagen'),
                ),
                if (o.hasIcon)
                  IconButton(
                    tooltip: 'Quitar ícono',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => restyle(
                      () => o
                        ..iconSticker = null
                        ..iconPath = null,
                    ),
                  ),
              ],
            ),
          ),
          if (o.hasIcon) ...[
            _row(
              'Tamaño',
              _slider(o.iconScale, 0.5, 3, (v) {
                o.iconScale = v;
                c.refitText(i);
              }, (v) => '${(v * 100).round()} %'),
            ),
            _row(
              'Posición',
              _choices<IconPos>(
                IconPos.values,
                o.iconPos,
                (v) => switch (v) {
                  IconPos.left => 'Izquierda',
                  IconPos.right => 'Derecha',
                  IconPos.top => 'Arriba',
                },
                (v) => restyle(() => o.iconPos = v),
              ),
            ),
          ],
        ]),
      ],
      if (o.kind == OverlayKind.sticker)
        _section('Sticker', [
          _row(
            'Forma',
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => _changeSticker(i),
                icon: Icon(stickerIcon(o.sticker) ?? Icons.emoji_emotions_rounded),
                label: Text(stickerDef(o.sticker)?.label ?? 'Cambiar'),
              ),
            ),
          ),
          _row('Color', _swatches(_textColors, o.color, (v) => c.change((p) => p.overlays[i].color = v))),
          _row(
            'Borde',
            Align(
              alignment: Alignment.centerLeft,
              child: Switch(value: o.outline, onChanged: (v) => c.change((_) => o.outline = v)),
            ),
          ),
        ]),
      if (o.kind == OverlayKind.pixelate)
        _section('Pixelado', [_row('Bloque', _slider(o.block, 0.01, 0.1, (v) => o.block = v, (v) => '${(v * 100).round()}'))]),
      if (o.kind != OverlayKind.pixelate) ...[
        _section('Transformar', [
          _row(
            'Giro',
            Row(
              children: [
                Expanded(child: _slider(o.angle, -180, 180, (v) => c.rotateOverlay(i, v), (v) => '${v.round()}°')),
                IconButton(
                  tooltip: 'Sin giro',
                  icon: const Icon(Icons.restart_alt_rounded),
                  onPressed: o.angle == 0 ? null : () => c.change((p) => p.overlays[i].angle = 0),
                ),
              ],
            ),
          ),
        ]),
        _section('Animación', [
          // Entrance and exit share one style; "Ninguna" means no fade at all.
          _row(
            'Entrada',
            _choices<OverlayAnim?>(
              const [null, ...OverlayAnim.values],
              o.fade == Duration.zero ? null : o.anim,
              (v) => switch (v) {
                null => 'Ninguna',
                OverlayAnim.fade => 'Aparecer',
                OverlayAnim.slideUp => 'Subir',
                OverlayAnim.slideLeft => 'Desde la izquierda',
                OverlayAnim.zoom => 'Zoom suave',
              },
              (v) => c.change((p) {
                final x = p.overlays[i];
                if (v == null) {
                  x.fade = Duration.zero;
                  return;
                }
                x.anim = v;
                if (x.fade == Duration.zero) x.fade = const Duration(milliseconds: 500);
              }),
            ),
          ),
          if (o.fade > Duration.zero)
            _row(
              'Duración',
              _choices<Duration>(
                const [Duration(milliseconds: 300), Duration(milliseconds: 500), Duration(milliseconds: 800)],
                o.fade,
                (v) => '${v.inMilliseconds / 1000} s',
                (v) => c.change((p) => p.overlays[i].fade = v),
              ),
            ),
        ]),
      ],
      _section('Movimiento', [
        Tooltip(
          message: 'Coloca el cuadro sobre el objeto y sigue su movimiento solo',
          child: FilledButton.tonalIcon(
            onPressed: () => widget.onAutoTrack(i),
            icon: const Icon(Icons.track_changes_rounded),
            label: const Text('Seguir automáticamente'),
          ),
        ),
        _row(
          'Keyframes',
          Row(
            children: [
              Switch(value: o.animated, onChanged: (v) => c.change((p) => p.overlays[i].animated = v)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  !o.animated ? 'Apagado' : (k >= 0 ? 'Keyframe aquí · ${o.keys.length}' : 'Mueve el cuadro · ${o.keys.length}'),
                  style: _muted,
                ),
              ),
              if (o.animated && k >= 0 && o.keys.length > 1)
                IconButton(
                  tooltip: 'Quitar keyframe',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => c.removeKeyframeHere(i),
                ),
            ],
          ),
        ),
      ]),
    ];
  }

  // ---- Layout pieces ----

  TextStyle get _muted => TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant);

  Widget _section(String title, List<Widget> rows) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title.toUpperCase(),
          style: TextStyle(
            fontSize: 11,
            letterSpacing: 1.1,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
        const SizedBox(height: 6),
        for (final r in rows) Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: r),
      ],
    ),
  );

  Widget _row(String label, Widget control) => Row(
    children: [
      SizedBox(width: 84, child: Text(label, style: _muted)),
      Expanded(child: control),
    ],
  );

  Widget _toggle(String label, bool on, ValueChanged<bool> set, {TextStyle? style, String? tip}) => Tooltip(
    message: tip ?? label,
    child: FilterChip(
      label: Text(label, style: style),
      selected: on,
      showCheckmark: false,
      onSelected: set,
      visualDensity: VisualDensity.compact,
    ),
  );

  Widget _fontButton(String? family, void Function(String? family) set) => Align(
    alignment: Alignment.centerLeft,
    child: OutlinedButton.icon(
      onPressed: () async {
        final f = await pickFont(context, family);
        if (f != null) set(f.isEmpty ? null : f);
      },
      icon: const Icon(Icons.font_download_rounded),
      label: Text(
        family ?? 'Predeterminada',
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontFamily: family),
      ),
    ),
  );

  Future<void> _changeSticker(int i) async {
    final key = await _pickSticker();
    if (key != null) c.change((p) => p.overlays[i].sticker = key);
  }

  Future<String?> _pickSticker() => showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: StickerGallery(onPick: (k) => Navigator.pop(context, k)),
      ),
    ),
  );

  Widget _choices<T>(List<T> values, T current, String Function(T) label, void Function(T) pick) => Wrap(
    spacing: 4,
    runSpacing: 4,
    children: [
      for (final v in values)
        ChoiceChip(
          label: Text(label(v)),
          selected: v == current,
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
          onSelected: (_) => pick(v),
        ),
    ],
  );

  /// Live slider: one undo step per drag. [show] formats the value shown on the right.
  Widget _slider(
    double value,
    double min,
    double max,
    void Function(double) set,
    String Function(double) show, {
    bool enabled = true,
  }) => Row(
    children: [
      Expanded(
        child: SliderTheme(
          data: SliderTheme.of(context).copyWith(trackHeight: 3, overlayShape: SliderComponentShape.noOverlay),
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChangeStart: enabled ? (_) => c.beginTrim() : null,
            onChanged: enabled ? (v) => c.live((_) => set(v)) : null,
            onChangeEnd: enabled ? (_) => c.endTrim() : null,
          ),
        ),
      ),
      SizedBox(
        width: 44,
        child: Text(
          show(value),
          textAlign: TextAlign.right,
          style: const TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]),
        ),
      ),
    ],
  );

  Widget _percent(double value, double max, void Function(double) set, {bool enabled = true}) =>
      _slider(value, 0, max, set, (v) => '${(v * 100).round()} %', enabled: enabled);

  Widget _swatches(List<int> colors, int current, void Function(int) pick) {
    final sel = Theme.of(context).colorScheme.primary;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final col in colors)
          GestureDetector(
            onTap: () => pick(col),
            child: Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: Color(col),
                shape: BoxShape.circle,
                border: Border.all(color: col == current ? sel : Colors.white24, width: col == current ? 3 : 1),
              ),
              // Transparent swatch = "none".
              child: col >>> 24 == 0 ? const Icon(Icons.block_rounded, size: 14, color: Colors.grey) : null,
            ),
          ),
      ],
    );
  }

  Widget _nudge(Duration value, void Function(Duration) by, {bool signed = false}) {
    final ms = value.inMilliseconds;
    final text = '${signed && ms > 0 ? '+' : ''}${(ms / 1000).toStringAsFixed(3)} s';
    Widget b(IconData icon, String tip, Duration d) =>
        IconButton(tooltip: tip, icon: Icon(icon, size: 18), visualDensity: VisualDensity.compact, onPressed: () => by(d));
    return Row(
      children: [
        b(Icons.keyboard_double_arrow_left_rounded, '-100 ms', -_coarse),
        b(Icons.chevron_left_rounded, '-10 ms', -_fine),
        Expanded(
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
          ),
        ),
        b(Icons.chevron_right_rounded, '+10 ms', _fine),
        b(Icons.keyboard_double_arrow_right_rounded, '+100 ms', _coarse),
      ],
    );
  }

  Widget _stepper(Duration value, void Function(Duration) by) => Row(
    children: [
      IconButton(
        icon: const Icon(Icons.remove_rounded, size: 18),
        visualDensity: VisualDensity.compact,
        onPressed: () => by(-_fadeStep),
      ),
      Expanded(child: Text('${(value.inMilliseconds / 1000).toStringAsFixed(1)} s', textAlign: TextAlign.center)),
      IconButton(
        icon: const Icon(Icons.add_rounded, size: 18),
        visualDensity: VisualDensity.compact,
        onPressed: () => by(_fadeStep),
      ),
    ],
  );
}
