import 'package:flutter/material.dart';

import '../model/project.dart';
import 'editor_controller.dart';

/// Settings of the selected clip, sound or overlay. Empty when nothing is selected.
class Properties extends StatefulWidget {
  const Properties(
      {super.key, required this.c, required this.onEditText, required this.onEditSubtitle, required this.onAutoTrack});
  final EditorController c;
  final void Function(int index) onEditText;
  final void Function(int index) onEditSubtitle;
  final void Function(int index) onAutoTrack;

  @override
  State<Properties> createState() => _PropertiesState();
}

enum _ClipTab { audio, speed, color, transition }

class _PropertiesState extends State<Properties> {
  EditorController get c => widget.c;
  void onEditText(int i) => widget.onEditText(i);
  _ClipTab _tab = _ClipTab.audio;

  static const _textColors = [0xFFFFFFFF, 0xFF000000, 0xFFFFEB3B, 0xFFF44336, 0xFF00E5FF, 0xFF76FF03];
  static const _backgrounds = [0x00000000, 0x99000000, 0xCCFFFFFF, 0xFFFFEB3B];

  static const _fine = Duration(milliseconds: 10);
  static const _coarse = Duration(milliseconds: 100);
  static const _fadeStep = Duration(milliseconds: 500);

  @override
  Widget build(BuildContext context) {
    final vi = c.selected, ai = c.selectedAudio, oi = c.selectedOverlay;
    if (oi != null) return _overlay(oi);
    final si = c.selectedSubtitle;
    if (si != null) return _subtitle(si);
    if (vi != null) {
      final clip = c.project.clips[vi];
      return Column(mainAxisSize: MainAxisSize.min, children: [
        SegmentedButton<_ClipTab>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: _ClipTab.audio, icon: Icon(Icons.volume_up), label: Text('Audio')),
            ButtonSegment(value: _ClipTab.speed, icon: Icon(Icons.speed), label: Text('Velocidad')),
            ButtonSegment(value: _ClipTab.color, icon: Icon(Icons.palette), label: Text('Color')),
            ButtonSegment(value: _ClipTab.transition, icon: Icon(Icons.gradient), label: Text('Transición')),
          ],
          selected: {_tab},
          onSelectionChanged: (v) => setState(() => _tab = v.single),
        ),
        switch (_tab) {
          _ClipTab.audio => _panel([
              IconButton(
                tooltip: clip.muted ? 'Activar sonido' : 'Silenciar audio original',
                icon: Icon(clip.muted ? Icons.volume_off : Icons.volume_up),
                onPressed: () => c.change((p) => p.clips[vi].muted = !p.clips[vi].muted),
              ),
              _volume(clip.volume, (v) => c.project.clips[vi].volume = v, enabled: !clip.muted),
              _nudge('Desfase audio', clip.audioOffset, (d) => c.change((p) => p.clips[vi].audioOffset += d), signed: true),
            ]),
          _ClipTab.speed => _panel([
              _choices<double>(speeds, clip.speed, (v) => '${v}x', (v) => c.change((p) => p.clips[vi].speed = v)),
              FilledButton.tonalIcon(
                onPressed: () => c.change((p) => p.clips[vi].rotation = (p.clips[vi].rotation + 1) % 4),
                icon: const Icon(Icons.rotate_right),
                label: Text('Rotar (${clip.rotation * 90}°)'),
              ),
            ]),
          _ClipTab.color => _panel([
              _slider('Brillo', clip.brightness, -0.5, 0.5, (v) => clip.brightness = v),
              _slider('Contraste', clip.contrast, 0.5, 2, (v) => clip.contrast = v),
              _slider('Saturación', clip.saturation, 0, 2, (v) => clip.saturation = v),
              TextButton(onPressed: () => c.change((p) => p.clips[vi].saturation = 0), child: const Text('Blanco y negro')),
              TextButton(
                onPressed: () => c.change((p) => p.clips[vi]
                  ..brightness = 0
                  ..contrast = 1
                  ..saturation = 1),
                child: const Text('Restablecer'),
              ),
            ]),
          _ClipTab.transition => _panel([
              Text(vi == c.project.clips.length - 1 ? 'Al final del video:' : 'Hacia el siguiente clip:'),
              _choices<Transition>(Transition.values, clip.transition,
                  (v) => switch (v) { Transition.none => 'Corte', Transition.black => 'Fundido negro', Transition.white => 'Fundido blanco' },
                  (v) => c.change((p) => p.clips[vi].transition = v)),
              if (clip.transition != Transition.none)
                _choices<Duration>(const [Duration(milliseconds: 500), Duration(seconds: 1), Duration(seconds: 2)], clip.transitionLength,
                    (v) => '${v.inMilliseconds / 1000} s', (v) => c.change((p) => p.clips[vi].transitionLength = v)),
            ]),
        },
      ]);
    }
    if (ai != null) {
      final a = c.project.audio[ai];
      final maxFade = a.length * 0.5;
      Duration fade(Duration v) => v < Duration.zero ? Duration.zero : (v > maxFade ? maxFade : v);
      return _panel([
        const Icon(Icons.music_note),
        _volume(a.volume, (v) => c.project.audio[ai].volume = v),
        _nudge('Posición', a.at, (d) => c.change((p) => p.moveAudio(ai, p.audio[ai].at + d))),
        _stepper('Fade in', a.fadeIn, (d) => c.change((p) => p.audio[ai].fadeIn = fade(p.audio[ai].fadeIn + d))),
        _stepper('Fade out', a.fadeOut, (d) => c.change((p) => p.audio[ai].fadeOut = fade(p.audio[ai].fadeOut + d))),
      ]);
    }
    return const SizedBox.shrink();
  }

  Widget _subtitle(int i) {
    final p = c.project;
    return _panel([
      FilledButton.tonalIcon(onPressed: () => widget.onEditSubtitle(i), icon: const Icon(Icons.edit), label: const Text('Editar')),
      TextButton.icon(
        onPressed: () => c.subtitleEdgeHere(i, start: true),
        icon: const Icon(Icons.first_page),
        label: const Text('Inicio aquí'),
      ),
      TextButton.icon(onPressed: () => c.subtitleEdgeHere(i, start: false), icon: const Icon(Icons.last_page), label: const Text('Fin aquí')),
      // Style is shared by every subtitle.
      _slider('Tamaño (todos)', p.subFontSize, 0.03, 0.1, (v) => p.subFontSize = v),
      _slider('Altura (todos)', p.subBottom, 0.2, 1, (v) => p.subBottom = v),
      _swatches(_textColors, p.subColor, (v) => c.change((p) => p.subColor = v)),
      _swatches(_backgrounds, p.subBackground, (v) => c.change((p) => p.subBackground = v), label: 'Fondo'),
    ]);
  }

  Widget _overlay(int i) {
    final o = c.project.overlays[i];
    final k = o.keyAt(c.position);
    return _panel([
      if (o.kind == OverlayKind.text) ...[
        FilledButton.tonalIcon(onPressed: () => onEditText(i), icon: const Icon(Icons.edit), label: const Text('Editar texto')),
        _slider('Tamaño', o.fontSize, 0.02, 0.2, (v) {
          o.fontSize = v;
          c.refitText(i);
        }),
        _swatches(_textColors, o.color, (v) => c.change((p) => p.overlays[i].color = v)),
        _swatches(_backgrounds, o.background, (v) => c.change((p) => p.overlays[i].background = v), label: 'Fondo'),
      ],
      if (o.kind == OverlayKind.pixelate) _slider('Bloque', o.block, 0.01, 0.1, (v) => o.block = v),
      if (o.kind != OverlayKind.pixelate)
        Row(mainAxisSize: MainAxisSize.min, children: [
          const Text('Aparecer/desvanecer '),
          _choices<Duration>(const [Duration.zero, Duration(milliseconds: 300), Duration(milliseconds: 700)], o.fade,
              (v) => v == Duration.zero ? 'No' : '${v.inMilliseconds / 1000} s', (v) => c.change((p) => p.overlays[i].fade = v)),
        ]),
      Tooltip(
        message: 'Coloca el cuadro sobre el objeto y sigue su movimiento solo',
        child: FilledButton.tonalIcon(
          onPressed: () => widget.onAutoTrack(i),
          icon: const Icon(Icons.track_changes),
          label: const Text('Seguir automáticamente'),
        ),
      ),
      Row(mainAxisSize: MainAxisSize.min, children: [
        Switch(value: o.animated, onChanged: (v) => c.change((p) => p.overlays[i].animated = v)),
        const Text('Seguir movimiento'),
      ]),
      if (o.animated)
        Text(k >= 0 ? 'Keyframe aquí (${o.keys.length} en total)' : 'Mueve el cuadro para añadir keyframe (${o.keys.length})'),
      if (o.animated && k >= 0 && o.keys.length > 1)
        TextButton.icon(onPressed: () => c.removeKeyframeHere(i), icon: const Icon(Icons.close), label: const Text('Quitar keyframe')),
    ]);
  }

  Widget _choices<T>(List<T> values, T current, String Function(T) label, void Function(T) pick) => Wrap(
        spacing: 4,
        children: [
          for (final v in values) ChoiceChip(label: Text(label(v)), selected: v == current, onSelected: (_) => pick(v)),
        ],
      );

  Widget _slider(String label, double value, double min, double max, void Function(double) set) => SizedBox(
        width: 260,
        child: Row(children: [
          Text('$label '),
          Expanded(
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              onChangeStart: (_) => c.beginTrim(),
              onChanged: (v) => c.live((_) => set(v)),
              onChangeEnd: (_) => c.endTrim(),
            ),
          ),
        ]),
      );

  Widget _swatches(List<int> colors, int current, void Function(int) pick, {String? label}) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (label != null) Text('$label '),
          for (final col in colors)
            GestureDetector(
              onTap: () => pick(col),
              child: Container(
                width: 24,
                height: 24,
                margin: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: Color(col),
                  shape: BoxShape.circle,
                  border: Border.all(color: col == current ? Colors.blueAccent : Colors.grey, width: col == current ? 3 : 1),
                ),
                // Transparent swatch = "none".
                child: col >>> 24 == 0 ? const Icon(Icons.block, size: 16, color: Colors.grey) : null,
              ),
            ),
        ],
      );

  Widget _panel(List<Widget> children) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          children: children,
        ),
      );

  Widget _volume(double value, void Function(double) set, {bool enabled = true}) => SizedBox(
        width: 230,
        child: Row(children: [
          Expanded(
            child: Slider(
              value: value,
              max: maxVolume,
              divisions: (maxVolume * 20).round(), // 5 % steps
              label: '${(value * 100).round()} %',
              onChangeStart: enabled ? (_) => c.beginTrim() : null,
              onChanged: enabled ? (v) => c.live((_) => set(v)) : null,
              onChangeEnd: enabled ? (_) => c.endTrim() : null,
            ),
          ),
          SizedBox(width: 44, child: Text('${(value * 100).round()} %')),
        ]),
      );

  Widget _nudge(String label, Duration value, void Function(Duration) by, {bool signed = false}) {
    final ms = value.inMilliseconds;
    final text = '${signed && ms > 0 ? '+' : ''}${(ms / 1000).toStringAsFixed(3)} s';
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Text('$label '),
      IconButton(tooltip: '-100 ms', icon: const Icon(Icons.keyboard_double_arrow_left), onPressed: () => by(-_coarse)),
      IconButton(tooltip: '-10 ms', icon: const Icon(Icons.chevron_left), onPressed: () => by(-_fine)),
      Text(text, style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
      IconButton(tooltip: '+10 ms', icon: const Icon(Icons.chevron_right), onPressed: () => by(_fine)),
      IconButton(tooltip: '+100 ms', icon: const Icon(Icons.keyboard_double_arrow_right), onPressed: () => by(_coarse)),
    ]);
  }

  Widget _stepper(String label, Duration value, void Function(Duration) by) => Row(mainAxisSize: MainAxisSize.min, children: [
        Text('$label '),
        IconButton(icon: const Icon(Icons.remove), onPressed: () => by(-_fadeStep)),
        Text('${(value.inMilliseconds / 1000).toStringAsFixed(1)} s'),
        IconButton(icon: const Icon(Icons.add), onPressed: () => by(_fadeStep)),
      ]);
}
