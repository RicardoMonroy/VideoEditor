import 'dart:convert';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit_config.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

import 'editor/editor_controller.dart';
import 'editor/font_picker.dart';
import 'editor/panels.dart';
import 'editor/preview.dart';
import 'editor/properties.dart';
import 'editor/stickers.dart';
import 'editor/text_paint.dart';
import 'editor/timeline.dart';
import 'home.dart';
import 'model/project.dart';
import 'services/export.dart';
import 'services/ffmpeg.dart';
import 'services/library.dart';

/// Desktop: `colibri proyecto.vproj` opens that project directly (edits are saved back to it).
void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(App(openPath: args.where((a) => a.endsWith('.vproj')).firstOrNull));
}

class App extends StatelessWidget {
  const App({super.key, this.openPath});
  final String? openPath;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Colibrí',
        theme: _theme(),
        home: EditorPage(openPath: openPath),
      );
}

/// Dark theme in the icon's colours: teal-to-purple background, hummingbird green accents.
ThemeData _theme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF0F8A8F),
    brightness: Brightness.dark,
    dynamicSchemeVariant: DynamicSchemeVariant.vibrant,
  ).copyWith(tertiary: const Color(0xFF5BF0A0), secondary: const Color(0xFF9D8CFF));
  final round = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: const Color(0xFF0E1117),
    appBarTheme: const AppBarTheme(backgroundColor: Color(0xFF0E1117), centerTitle: false, scrolledUnderElevation: 0),
    cardTheme: CardThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)), color: const Color(0xFF181C25)),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(shape: round)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(shape: round)),
    chipTheme: ChipThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    dialogTheme: DialogThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20))),
    tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 400)),
    dividerTheme: const DividerThemeData(color: Color(0xFF262B36)),
  );
}

class EditorPage extends StatefulWidget {
  const EditorPage({super.key, this.openPath});
  final String? openPath;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  final c = EditorController();
  late final video = VideoController(c.player);
  final _timeline = GlobalKey<TimelineState>();
  Library? _lib;

  /// Selected tool tab (Medios, Texto, Audio, Efectos, Ajustes).
  int _tab = 0;
  String _lastSelection = '';
  List<ProjectEntry>? _projects;

  @override
  void initState() {
    super.initState();
    Library.open().then((l) async {
      _lib = l;
      await _refresh();
      final path = widget.openPath;
      if (path == null) return;
      try {
        final f = File(path);
        await _openEntry(ProjectEntry(f, Project.decode(await f.readAsString()), await f.lastModified()));
      } catch (e) {
        _toast('No se pudo abrir $path: $e');
      }
    });
  }

  Future<void> _refresh() async {
    final list = await _lib?.list();
    if (mounted) setState(() => _projects = list);
  }

  Future<void> _newProject() async {
    final lib = _lib;
    if (lib == null) return;
    final files = await FilePicker.pickFiles(type: FileType.media);
    final paths = files.map((f) => f.path).whereType<String>().toList();
    if (paths.isEmpty) return;
    await c.open(lib.newFile(), Project());
    _tab = 0; // Medios: the imported files wait there to be added
    await _importPaths(paths);
    if (c.project.media.isEmpty) await c.close();
  }

  Future<void> _importPaths(List<String> paths) async {
    final failed = await c.importMedia(paths);
    if (failed.isNotEmpty) _toast('No se pudo leer: ${failed.map(p.basename).join(', ')}');
  }

  Future<void> _openEntry(ProjectEntry e) async {
    final missing = EditorController.missingMedia(e.project);
    if (missing.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Faltan archivos'),
          content: Text('${missing.length} archivo(s) del proyecto ya no existen:\n'
              '${missing.map(p.basename).take(5).join('\n')}${missing.length > 5 ? '\n…' : ''}\n\n'
              'Si continúas se quitarán del proyecto.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Quitar y abrir')),
          ],
        ),
      );
      if (ok != true) return;
    }
    await c.open(e.file, e.project, dropMissing: missing.isNotEmpty);
  }

  Future<void> _closeProject() async {
    await c.close();
    await _refresh();
  }

  Future<void> _renameEntry(ProjectEntry e) async {
    final name = await _askText(e.project.displayName, title: 'Nombre del proyecto');
    if (name == null) return;
    e.project.name = name.trim().isEmpty ? null : name.trim();
    await _lib!.save(e.file, e.project);
    await _refresh();
  }

  Future<void> _deleteEntry(ProjectEntry e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('¿Eliminar «${e.project.displayName}»?'),
        content: const Text('Se borra el proyecto (cortes, textos, audio…). Tus videos originales no se tocan.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Eliminar')),
        ],
      ),
    );
    if (ok != true) return;
    await e.file.delete();
    await _refresh();
  }

  Future<void> _renameProject() async {
    final name = await _askText(c.project.displayName, title: 'Nombre del proyecto');
    if (name != null) c.rename(name);
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  void _toast(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  /// Videos and images into the media panel.
  Future<void> _import() async {
    final files = await FilePicker.pickFiles(type: FileType.media);
    await _importPaths(files.map((f) => f.path).whereType<String>().toList());
  }

  Future<void> _importAudio() async {
    final files = await FilePicker.pickFiles(type: FileType.audio);
    await _importPaths(files.map((f) => f.path).whereType<String>().toList());
    if (files.isNotEmpty) _toast('Audio en Medios: tócalo para añadirlo en el cursor');
  }

  Future<void> _toggleRecording() async {
    if (c.recording) return c.stopRecording();
    try {
      if (!await c.startRecording()) _toast('Sin permiso para usar el micrófono');
    } catch (e) {
      debugPrint('$e');
      _toast('No se pudo iniciar la grabación');
    }
  }

  Future<void> _addImage() async {
    final path = (await FilePicker.pickFile(type: FileType.image))?.path;
    if (path == null) return;
    // A sticker is placed right away (explicit action), and kept in Medios for reuse.
    await c.importMedia([path]);
    if (await c.addImage(path) == null) _toast('No se pudo abrir la imagen');
  }

  Future<void> _addText() async {
    final text = await _askText('Texto', rich: true);
    if (text != null && text.trim().isNotEmpty) c.addText(text);
  }

  Future<void> _addTitle() async {
    final text = await _askText('Título', rich: true);
    if (text != null && text.trim().isNotEmpty) c.addTitle(text);
  }

  Future<void> _editText(int i) async {
    final text = await _askText(c.project.overlays[i].text, rich: true);
    if (text != null && text.trim().isNotEmpty) c.editText(i, text);
  }

  /// Text prompt. With [rich], adds a format bar (bold, italic, size, colour per word) and a live preview;
  /// formatting is stored as light markup in the text (see richSpans).
  Future<String?> _askText(String initial, {String title = 'Texto', bool rich = false}) {
    final ctl = TextEditingController(text: initial)..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
    void wrap(String a, String b) {
      final sel = ctl.selection, t = ctl.text;
      if (!sel.isValid || sel.isCollapsed) {
        final at = sel.isValid ? sel.start : t.length;
        ctl.value = TextEditingValue(text: t.substring(0, at) + a + b + t.substring(at), selection: TextSelection.collapsed(offset: at + a.length));
        return;
      }
      final inner = sel.textInside(t);
      ctl.value = TextEditingValue(
        text: sel.textBefore(t) + a + inner + b + sel.textAfter(t),
        selection: TextSelection(baseOffset: sel.start + a.length, extentOffset: sel.start + a.length + inner.length),
      );
    }

    Widget fmt(String label, String tip, String a, String b, {TextStyle? style}) => Tooltip(
          message: tip,
          child: OutlinedButton(
            onPressed: () => wrap(a, b),
            style: OutlinedButton.styleFrom(minimumSize: const Size(40, 36), padding: const EdgeInsets.symmetric(horizontal: 10)),
            child: Text(label, style: style),
          ),
        );
    const colors = [0xFFFFD54F, 0xFFFF9800, 0xFFF44336, 0xFFFF4FA3, 0xFF9D8CFF, 0xFF00E5FF, 0xFF5BF0A0];
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (rich) ...[
              Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                fmt('B', 'Negrita', '**', '**', style: const TextStyle(fontWeight: FontWeight.w900)),
                fmt('I', 'Cursiva', '~', '~', style: const TextStyle(fontStyle: FontStyle.italic)),
                fmt('A+', 'Más grande', '++', '++'),
                fmt('a−', 'Más pequeño', '--', '--'),
                for (final col in colors)
                  Tooltip(
                    message: 'Color',
                    child: InkWell(
                      onTap: () => wrap('{#${col.toRadixString(16).substring(2).toUpperCase()} ', '}'),
                      child: Container(width: 26, height: 26, decoration: BoxDecoration(color: Color(col), shape: BoxShape.circle)),
                    ),
                  ),
              ]),
              const SizedBox(height: 4),
              Text('Selecciona palabras y elige un formato.', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
              const SizedBox(height: 8),
            ],
            TextField(controller: ctl, autofocus: true, maxLines: null, decoration: const InputDecoration(hintText: 'Escribe aquí (emojis también)')),
            if (rich) ...[
              const SizedBox(height: 12),
              // Live preview of the formatting, drawn with the same span builder as the video.
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: const Color(0xFF161A22), borderRadius: BorderRadius.circular(10)),
                child: ValueListenableBuilder(
                  valueListenable: ctl,
                  builder: (context, v, _) {
                    const base = TextStyle(fontSize: 18, color: Colors.white, height: 1.2);
                    return Text.rich(TextSpan(children: richSpans(v.text, base), style: base));
                  },
                ),
              ),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(context, ctl.text), child: const Text('Aceptar')),
        ],
      ),
    );
  }

  Future<void> _addCard() async {
    final text = await _askText('++**33.404**++ estrellas en GitHub', title: 'Tarjeta', rich: true);
    if (text != null && text.trim().isNotEmpty) c.addCard(text);
  }

  /// Copies an external .vproj into the library and opens it.
  Future<void> _importProject() async {
    final lib = _lib;
    final path = (await FilePicker.pickFile())?.path;
    if (lib == null || path == null) return;
    try {
      final pr = Project.decode(await File(path).readAsString());
      final f = lib.newFile();
      await lib.save(f, pr);
      await _refresh();
      await _openEntry(ProjectEntry(f, pr, DateTime.now()));
    } catch (e) {
      _toast('No se pudo abrir el proyecto: $e');
    }
  }

  Future<void> _saveProject() async {
    // saveFile writes the bytes itself; on Android it returns a content:// URI, not a path.
    final uri = await FilePicker.saveFile(
      fileName: '${c.project.displayName}.vproj',
      bytes: utf8.encode(c.project.encode()),
      mimeType: 'application/json',
    );
    if (uri != null) _toast('Proyecto guardado');
  }

  /// Asks where to save a file FFmpeg will write. Returns an FFmpeg output path, or null if cancelled.
  Future<String?> _pickDestination(String name, String mime) async {
    if (Platform.isAndroid) {
      // file_picker hands back only the URI path ("/document/114") on Android, which FFmpeg can't open;
      // ffmpeg-kit's own picker returns the full content:// URI it can write through SAF.
      final uri = await FFmpegKitConfig.selectDocumentForWrite(name, mime);
      return uri == null ? null : FFmpegKitConfig.getSafParameterForWrite(uri);
    }
    // Empty bytes: we only want the user to choose a destination; FFmpeg writes the file.
    return (await FilePicker.saveFile(fileName: name, bytes: Uint8List(0), mimeType: mime))?.toFilePath();
  }

  String get _baseName => p.basenameWithoutExtension(c.project.clips.first.path);

  /// Text boxes and subtitles are drawn by Flutter (same code as the preview) as PNGs in [dir],
  /// then composited by FFmpeg at output size.
  Future<({Map<int, String> texts, List<({String png, Duration from, Duration to})> subs})> _renderAssets(Directory dir) async {
    final pr = c.project, first = pr.clips.first;
    final fw = (first.outWidth / 2).ceil() * 2, fh = (first.outHeight / 2).ceil() * 2;
    final texts = <int, String>{};
    for (var i = 0; i < pr.overlays.length; i++) {
      final o = pr.overlays[i];
      if (o.kind != OverlayKind.text && o.kind != OverlayKind.sticker) continue;
      final f = File('${dir.path}/t$i.png');
      await f.writeAsBytes(await (o.kind == OverlayKind.text ? renderTextPng(o, fw, fh) : renderStickerPng(o, fw, fh)));
      texts[i] = f.path;
    }
    final subs = <({String png, Duration from, Duration to})>[];
    final sorted = [...pr.subtitles]..sort((a, b) => a.from.compareTo(b.from));
    for (var i = 0; i < sorted.length; i++) {
      final f = File('${dir.path}/s$i.png');
      await f.writeAsBytes(await renderSubtitlePng(pr, sorted[i], fw, fh));
      subs.add((png: f.path, from: sorted[i].from, to: sorted[i].to));
    }
    return (texts: texts, subs: subs);
  }

  /// Shows a blocking progress dialog while [job] runs; closes it and toasts the outcome.
  /// With [cancel], the dialog offers a Cancelar button that stops FFmpeg.
  Future<void> _runWithProgress(String title, Future<void> Function(ValueNotifier<double>) job, String ok, String fail,
      {CancelToken? cancel}) async {
    final progress = ValueNotifier<double>(0);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(title),
        actions: [
          if (cancel != null) TextButton(onPressed: cancel.cancel, child: const Text('Cancelar')),
        ],
        content: ValueListenableBuilder(
          valueListenable: progress,
          builder: (context, v, _) => Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: v > 0 ? v : null),
            const SizedBox(height: 8),
            Text(v > 0 ? '${(v * 100).round()} %' : 'Preparando…'),
          ]),
        ),
      ),
    );
    try {
      await job(progress);
      if (mounted) Navigator.pop(context);
      if (ok.isNotEmpty) _toast(ok);
    } on CancelledException {
      if (mounted) Navigator.pop(context);
      _toast('Cancelado');
    } catch (e) {
      if (mounted) Navigator.pop(context);
      debugPrint('$e');
      _toast(fail);
    }
  }

  Future<void> _export() async {
    final choice = await showDialog<(ExportMode, Preset)>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Exportar'),
        children: [
          for (final pr in Preset.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, (ExportMode.precise, pr)),
              child: ListTile(
                leading: Icon(pr.audioOnly ? Icons.audiotrack_rounded : Icons.movie_rounded),
                title: Text(pr.label),
                subtitle: Text(pr.detail),
              ),
            ),
          const Divider(),
          SimpleDialogOption(
            onPressed: c.project.needsReencode ? null : () => Navigator.pop(context, (ExportMode.fast, Preset.original)),
            child: ListTile(
              enabled: !c.project.needsReencode,
              leading: const Icon(Icons.bolt_rounded),
              title: const Text('Rápido, sin pérdida'),
              subtitle: Text(c.project.needsReencode
                  ? 'No disponible: el proyecto tiene textos, efectos o cambios de audio.'
                  : 'Instantáneo, calidad original. El inicio se ajusta al keyframe anterior. '
                      'Todos los clips deben tener el mismo formato.'),
            ),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    final (mode, preset) = choice;
    final out = await _pickDestination('${_baseName}_editado.${preset.extension}', preset.audioOnly ? 'audio/mpeg' : 'video/mp4');
    if (out == null || !mounted) return;
    final cancel = CancelToken();
    await _runWithProgress(
      'Exportando…',
      (progress) async {
        final dir = await Directory.systemTemp.createTemp('vassets');
        try {
          final a = await _renderAssets(dir);
          await exportProject(c.project, out, mode,
              onProgress: (v) => progress.value = v, textPngs: a.texts, subtitles: a.subs, preset: preset, cancel: cancel);
        } finally {
          await dir.delete(recursive: true);
          // Don't leave a half-written video behind. (A SAF target on Android can't be deleted from here.)
          if (cancel.cancelled && !out.startsWith('saf:')) await File(out).delete().catchError((_) => File(out));
        }
      },
      preset.audioOnly ? 'Audio exportado' : 'Video exportado',
      mode == ExportMode.fast
          ? 'Falló la exportación rápida. Si los clips tienen formatos distintos usa otra opción.'
          : 'Falló la exportación. Revisa el registro.',
      cancel: cancel,
    );
  }

  /// Saves the frame under the playhead, with every effect applied, as a PNG.
  Future<void> _exportFrame() async {
    final t = c.position;
    final ms = t.inMilliseconds;
    final stamp = '${ms ~/ 60000}m${(ms ~/ 1000 % 60).toString().padLeft(2, '0')}s${(ms % 1000).toString().padLeft(3, '0')}';
    final out = await _pickDestination('${_baseName}_$stamp.png', 'image/png');
    if (out == null || !mounted) return;
    await _runWithProgress('Guardando imagen…', (_) async {
      final dir = await Directory.systemTemp.createTemp('vassets');
      try {
        final a = await _renderAssets(dir);
        await exportFrame(c.project, t, out, textPngs: a.texts, subtitles: a.subs);
      } finally {
        await dir.delete(recursive: true);
      }
    }, 'Imagen guardada', 'No se pudo guardar la imagen.');
  }

  Future<void> _autoTrack(int i) async {
    final o = c.project.overlays[i];
    ({int keys, Duration from, Duration to})? r;
    await _runWithProgress('Siguiendo el objeto…', (_) async => r = await c.autoTrack(i), '', 'No se pudo seguir el objeto.');
    final res = r;
    if (res == null) return;
    String s(Duration d) => '${(d.inMilliseconds / 1000).toStringAsFixed(1)} s';
    final lost = [
      if (res.from > o.from + const Duration(milliseconds: 100)) 'antes de ${s(res.from)}',
      if (res.to < o.to - const Duration(milliseconds: 150)) 'después de ${s(res.to)}',
    ];
    _toast(lost.isEmpty
        ? 'Seguimiento listo (${res.keys} keyframes)'
        : 'Se perdió el objeto ${lost.join(' y ')}; ajusta ahí el cuadro a mano.');
  }

  /// Renders ~3 s around the cut after clip [i] with its blend (small, fast) and plays it in a loop.
  Future<void> _previewTransition(int i) async {
    final pr = c.project;
    if (i + 1 >= pr.clips.length) return;
    const side = Duration(milliseconds: 1500);
    final a = pr.clips[i].copy(), b = pr.clips[i + 1].copy();
    if (a.length > side) a.start = a.end - side * a.speed;
    if (b.length > side) b.end = b.start + side * b.speed;
    final out = '${(await Directory.systemTemp.createTemp('vtrans')).path}/t.mp4';
    var ok = false;
    await _runWithProgress('Preparando la transición…', (progress) async {
      await exportProject(Project(clips: [a, b]), out, ExportMode.precise, preset: Preset.p480, onProgress: (v) => progress.value = v);
      ok = true;
    }, '', 'No se pudo preparar la vista previa.');
    if (!ok || !mounted) return;
    final player = Player();
    final controller = VideoController(player);
    await player.setPlaylistMode(PlaylistMode.single);
    await player.open(Media(out));
    if (!mounted) return player.dispose();
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Vista previa de la transición'),
        content: SizedBox(width: 480, child: AspectRatio(aspectRatio: pr.aspect, child: Video(controller: controller, controls: NoVideoControls))),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar'))],
      ),
    );
    await player.dispose();
    await File(out).parent.delete(recursive: true);
  }

  Future<void> _addSubtitle() async {
    final text = await _askText('', title: 'Subtítulo', rich: true);
    if (text != null && text.trim().isNotEmpty) c.addSubtitle(text.trim());
  }

  Future<void> _editSubtitle(int i) async {
    final text = await _askText(c.project.subtitles[i].text, title: 'Subtítulo', rich: true);
    if (text != null && text.trim().isNotEmpty) c.editSubtitle(i, text.trim());
  }

  Future<void> _importSrt() async {
    final path = (await FilePicker.pickFile())?.path;
    if (path == null || !mounted) return;
    var replace = false;
    if (c.project.subtitles.isNotEmpty) {
      final r = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Ya hay subtítulos'),
          content: const Text('¿Reemplazarlos o añadir los del archivo?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Añadir')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Reemplazar')),
          ],
        ),
      );
      if (r == null) return;
      replace = r;
    }
    try {
      // SRT files in the wild are often Latin-1; fall back when UTF-8 fails.
      final bytes = await File(path).readAsBytes();
      String text;
      try {
        text = utf8.decode(bytes);
      } on FormatException {
        text = latin1.decode(bytes);
      }
      final n = c.importSrt(text, replace: replace);
      _toast(n == 0 ? 'No se encontraron subtítulos en el archivo' : '$n subtítulos importados');
    } catch (e) {
      _toast('No se pudo leer el archivo: $e');
    }
  }

  Future<void> _exportSrt() async {
    if (c.project.subtitles.isEmpty) return _toast('No hay subtítulos');
    final uri = await FilePicker.saveFile(
      fileName: '$_baseName.srt',
      bytes: utf8.encode(writeSrt(c.project.subtitles)),
      mimeType: 'application/x-subrip',
    );
    if (uri != null) _toast('Subtítulos guardados');
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.space): c.togglePlay,
          const SingleActivator(LogicalKeyboardKey.arrowRight): () => c.stepFrame(1),
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () => c.stepFrame(-1),
          const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): () => c.jump(const Duration(seconds: 1)),
          const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): () => c.jump(const Duration(seconds: -1)),
          const SingleActivator(LogicalKeyboardKey.keyS): c.splitAtPlayhead,
          const SingleActivator(LogicalKeyboardKey.keyI): c.startHere,
          const SingleActivator(LogicalKeyboardKey.keyO): c.endHere,
          const SingleActivator(LogicalKeyboardKey.delete): c.deleteSelected,
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true): c.undo,
          const SingleActivator(LogicalKeyboardKey.keyY, control: true): c.redo,
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true): c.redo,
          const SingleActivator(LogicalKeyboardKey.keyR): _toggleRecording,
        },
        child: Focus(
          autofocus: true,
          child: ListenableBuilder(
            listenable: c,
            // Android back inside a project closes it instead of leaving the app.
            builder: (context, _) => PopScope(
              canPop: c.file == null,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) _closeProject();
              },
              child: c.file == null
                ? Scaffold(
                    body: Home(
                      projects: _projects,
                      onNew: _newProject,
                      onImport: _importProject,
                      onOpen: _openEntry,
                      onRename: _renameEntry,
                      onDelete: _deleteEntry,
                    ),
                  )
                : Scaffold(
                    appBar: AppBar(
                      toolbarHeight: MediaQuery.sizeOf(context).height < 560 ? 44 : null,
                      leading: IconButton(tooltip: 'Cerrar proyecto', icon: const Icon(Icons.close_rounded), onPressed: _closeProject),
                      title: GestureDetector(
                        onTap: _renameProject,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Flexible(child: Text(c.project.displayName, overflow: TextOverflow.ellipsis)),
                          const SizedBox(width: 8),
                          Text(c.saving ? 'guardando…' : 'guardado',
                              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                        ]),
                      ),
                      actions: [
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: FilledButton.icon(
                            onPressed: c.project.clips.isEmpty ? null : _export,
                            icon: const Icon(Icons.ios_share_rounded, size: 18),
                            label: const Text('Exportar'),
                          ),
                        ),
                        PopupMenuButton<void Function()>(
                          onSelected: (f) => f(),
                          itemBuilder: (context) => [
                            PopupMenuItem(value: _renameProject, child: const Text('Renombrar proyecto')),
                            PopupMenuItem(value: _saveProject, child: const Text('Guardar copia (.vproj)')),
                            const PopupMenuDivider(),
                            PopupMenuItem(value: _importSrt, child: const Text('Importar subtítulos (.srt)')),
                            PopupMenuItem(value: _exportSrt, child: const Text('Exportar subtítulos (.srt)')),
                            const PopupMenuDivider(),
                            PopupMenuItem(value: _closeProject, child: const Text('Cerrar proyecto')),
                          ],
                        ),
                      ],
                    ),
                    body: _editor(),
                  ),
            ),
          ),
        ),
      );

  /// Tool tabs; "Ajustes" (the selection's settings) is only a tab where there's no inspector column.
  List<PanelTab> _tabs({required bool withSettings}) => [
        (icon: Icons.video_library_rounded, label: 'Medios', build: (_) => MediaPanel(c: c, onImport: _import)),
        (
          icon: Icons.title_rounded,
          label: 'Texto',
          build: (_) => ToolGrid(tools: [
                (icon: Icons.title_rounded, label: 'Texto', onTap: _addText, color: null),
                (icon: Icons.format_size_rounded, label: 'Título', onTap: _addTitle, color: null),
                (icon: Icons.featured_play_list_rounded, label: 'Tarjeta', onTap: _addCard, color: null),
                (icon: Icons.subtitles_rounded, label: 'Subtítulo', onTap: _addSubtitle, color: null),
                (icon: Icons.file_download_rounded, label: 'Importar .srt', onTap: _importSrt, color: null),
                (icon: Icons.file_upload_rounded, label: 'Exportar .srt', onTap: _exportSrt, color: null),
              ]),
        ),
        (
          icon: Icons.graphic_eq_rounded,
          label: 'Audio',
          build: (_) => ToolGrid(
                tools: [
                  (icon: Icons.library_music_rounded, label: 'Importar audio', onTap: _importAudio, color: null),
                  (
                    icon: c.recording ? Icons.stop_circle_rounded : Icons.mic_rounded,
                    label: c.recording ? 'Detener' : 'Grabar voz',
                    onTap: _toggleRecording,
                    color: c.recording ? Colors.redAccent : null,
                  ),
                ],
                footer: const Text('El audio importado queda en Medios → Audio. Para silenciar o ajustar el sonido de un clip, '
                    'selecciónalo en la línea de tiempo.'),
              ),
        ),
        (
          icon: Icons.auto_awesome_rounded,
          label: 'Efectos',
          build: (_) => ToolGrid(
                tools: [
                  (icon: Icons.blur_on_rounded, label: 'Pixelar', onTap: c.addPixelate, color: null),
                  (icon: Icons.add_photo_alternate_rounded, label: 'Imagen / sticker', onTap: _addImage, color: null),
                  (icon: Icons.photo_camera_rounded, label: 'Foto del frame', onTap: _exportFrame, color: null),
                ],
                footer: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Stickers: toca uno para ponerlo en el cursor. Luego cambia su color y tamaño.'),
                  StickerGallery(onPick: c.addSticker),
                  const SizedBox(height: 12),
                  const Text('Velocidad, rotación, color y transiciones: selecciona un clip y abre Ajustes.'),
                ]),
              ),
        ),
        if (withSettings) (icon: Icons.tune_rounded, label: 'Ajustes', build: (_) => SingleChildScrollView(child: _inspector())),
      ];

  bool get _hasSelection => c.selected != null || c.selectedAudio != null || c.selectedOverlay != null || c.selectedSubtitle != null;

  Widget _inspector() => _hasSelection
      ? Properties(
          c: c,
          onEditText: _editText,
          onEditSubtitle: _editSubtitle,
          onAutoTrack: _autoTrack,
          onPreviewTransition: _previewTransition,
        )
      : Padding(
          padding: const EdgeInsets.all(28),
          child: Column(children: [
            Icon(Icons.touch_app_rounded, size: 36, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 8),
            Text('Selecciona algo en la línea de tiempo para ver sus ajustes.',
                textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ]),
        );

  /// Inspector column (wide layout): header names the selection, with a delete shortcut.
  Widget _inspectorPanel() {
    final t = selectionTitle(c);
    return EditorPanel(
      title: t?.$2 ?? 'Ajustes',
      icon: t?.$1 ?? Icons.tune_rounded,
      actions: [
        const Spacer(),
        if (_hasSelection) _tool(Icons.delete_outline_rounded, 'Borrar (Supr)', c.deleteSelected),
      ],
      child: SingleChildScrollView(child: _inspector()),
    );
  }

  Widget _editor() {
    final selVideo = c.selected != null;
    final scheme = Theme.of(context).colorScheme;
    // Selecting something opens its settings tab on layouts without an inspector column.
    final selection = '${c.selected}|${c.selectedAudio}|${c.selectedOverlay}|${c.selectedSubtitle}';
    final newlySelected = selection != _lastSelection && _hasSelection;
    _lastSelection = selection;

    final preview = Stack(children: [
      Positioned.fill(child: Preview(c: c, video: video, onEditText: _editText)),
      if (c.project.clips.isEmpty)
        Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.video_library_rounded, size: 40, color: Colors.white38),
            const SizedBox(height: 8),
            const Text('Añade videos desde Medios', style: TextStyle(color: Colors.white60)),
          ]),
        ),
    ]);
    const mono = TextStyle(fontFeatures: [FontFeature.tabularFigures()], fontWeight: FontWeight.w600);
    final shortScreen = MediaQuery.sizeOf(context).height < 560;
    final transport = Padding(
      padding: EdgeInsets.symmetric(horizontal: 8, vertical: shortScreen ? 0 : 4),
      child: Row(children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(color: Colors.black38, borderRadius: BorderRadius.circular(8)),
              // Scales down instead of wrapping onto two lines in narrow (phone) layouts.
              child: FittedBox(fit: BoxFit.scaleDown, child: Text(_fmt(c.position), style: mono, maxLines: 1, softWrap: false)),
            ),
          ),
        ),
        _tool(Icons.fast_rewind_rounded, '-1 s', () => c.jump(const Duration(seconds: -1))),
        _tool(Icons.skip_previous_rounded, 'Frame anterior (←)', () => c.stepFrame(-1)),
        const SizedBox(width: 4),
        IconButton.filled(
          iconSize: shortScreen ? 22 : 28,
          visualDensity: shortScreen ? VisualDensity.compact : null,
          icon: Icon(c.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
          onPressed: c.togglePlay,
        ),
        const SizedBox(width: 4),
        _tool(Icons.skip_next_rounded, 'Frame siguiente (→)', () => c.stepFrame(1)),
        _tool(Icons.fast_forward_rounded, '+1 s', () => c.jump(const Duration(seconds: 1))),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(_fmt(c.project.duration),
                  maxLines: 1, softWrap: false, style: mono.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w400)),
            ),
          ),
        ),
      ]),
    );
    final hasClips = c.project.clips.isNotEmpty;
    Widget timeline({bool compact = false, double? maxHeight}) => EditorPanel(
      expand: false,
      headerHeight: compact ? 36 : 42,
      actions: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              _tool(Icons.undo_rounded, 'Deshacer (Ctrl+Z)', c.canUndo ? c.undo : null),
              _tool(Icons.redo_rounded, 'Rehacer (Ctrl+Y)', c.canRedo ? c.redo : null),
              _sep(),
              _tool(Icons.content_cut_rounded, 'Dividir en el cursor (S)', hasClips ? c.splitAtPlayhead : null),
              _tool(Icons.first_page_rounded, 'Recortar inicio aquí (I)', hasClips ? c.startHere : null),
              _tool(Icons.last_page_rounded, 'Recortar fin aquí (O)', hasClips ? c.endHere : null),
              _tool(Icons.delete_outline_rounded, 'Borrar selección (Supr)', _hasSelection ? c.deleteSelected : null),
              _sep(),
              _tool(Icons.arrow_back_rounded, 'Mover clip a la izquierda', selVideo ? () => c.moveSelected(-1) : null),
              _tool(Icons.arrow_forward_rounded, 'Mover clip a la derecha', selVideo ? () => c.moveSelected(1) : null),
            ]),
          ),
        ),
        _sep(),
        _tool(Icons.zoom_out_rounded, 'Alejar (Ctrl+rueda)', () => _timeline.currentState?.zoom(1 / 1.5)),
        _tool(Icons.fit_screen_rounded, 'Ajustar todo a la vista', () => _timeline.currentState?.fit()),
        _tool(Icons.zoom_in_rounded, 'Acercar (Ctrl+rueda)', () => _timeline.currentState?.zoom(1.5)),
      ],
      child: Timeline(key: _timeline, c: c, compact: compact, maxHeight: maxHeight),
    );
    final first = c.project.clips.firstOrNull;
    Widget viewer({required bool header}) => EditorPanel(
          title: header ? 'Vista previa' : null,
          icon: header ? Icons.smart_display_rounded : null,
          actions: [
            if (header && first != null) ...[
              const Spacer(),
              Text('${first.outWidth} × ${first.outHeight}', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              const SizedBox(width: 8),
            ],
          ],
          child: Column(children: [Expanded(child: preview), transport]),
        );
    const gap = SizedBox(width: 6, height: 6);

    return LayoutBuilder(builder: (context, box) {
      final landscape = box.maxWidth > box.maxHeight;
      // Desktop / big tablet: media | viewer | inspector, timeline across the bottom (like pro editors).
      if (landscape && box.maxWidth >= 1100) {
        final tabs = _tabs(withSettings: false);
        return Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
          child: Column(children: [
            Expanded(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                SizedBox(width: 340, child: EditorPanel(child: TabbedPanel(tabs: tabs, index: _tab, onTab: (i) => setState(() => _tab = i)))),
                gap,
                Expanded(child: viewer(header: true)),
                gap,
                SizedBox(width: 340, child: _inspectorPanel()),
              ]),
            ),
            gap,
            timeline(maxHeight: box.maxHeight * 0.4),
          ]),
        );
      }
      final tabs = _tabs(withSettings: true);
      // Short screens (a phone held sideways): slim tracks, icon-only tabs, timeline capped so the video stays big.
      final short = box.maxHeight < 520;
      if (newlySelected) _tab = tabs.length - 1;
      final panel = EditorPanel(
        child: TabbedPanel(tabs: tabs, index: _tab, onTab: (i) => setState(() => _tab = i), tabsBelow: !landscape, dense: short),
      );
      // Phone or tablet held sideways: viewer | tools, timeline below.
      if (landscape) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
          child: Column(children: [
            Expanded(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(child: viewer(header: false)),
                gap,
                SizedBox(width: 340, child: panel),
              ]),
            ),
            gap,
            timeline(compact: short, maxHeight: box.maxHeight * (short ? 0.45 : 0.4)),
          ]),
        );
      }
      // Phone upright: viewer on top, tools under the thumb.
      return Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
        child: Column(children: [
          Expanded(child: viewer(header: false)),
          gap,
          timeline(compact: short, maxHeight: box.maxHeight * 0.3),
          gap,
          SizedBox(height: (box.maxHeight * 0.32).clamp(200, 320), child: panel),
        ]),
      );
    });
  }

  Widget _sep() => const SizedBox(height: 20, child: VerticalDivider(width: 14));

  Widget _tool(IconData icon, String tip, VoidCallback? onTap) =>
      IconButton(tooltip: tip, icon: Icon(icon), onPressed: onTap, visualDensity: VisualDensity.compact);

  static String _fmt(Duration d) {
    final ms = d.inMilliseconds;
    final m = ms ~/ 60000, s = (ms ~/ 1000) % 60, r = ms % 1000;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}.${r.toString().padLeft(3, '0')}';
  }
}
