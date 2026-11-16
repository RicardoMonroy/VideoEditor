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
import 'editor/preview.dart';
import 'editor/properties.dart';
import 'editor/text_paint.dart';
import 'editor/timeline.dart';
import 'model/project.dart';
import 'services/export.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'VideoEditor',
        theme: ThemeData(colorSchemeSeed: Colors.indigo, brightness: Brightness.dark),
        home: const EditorPage(),
      );
}

class EditorPage extends StatefulWidget {
  const EditorPage({super.key});

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  final c = EditorController();
  late final video = VideoController(c.player);
  final _timeline = GlobalKey<TimelineState>();

  @override
  void initState() {
    super.initState();
    c.restore();
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  void _toast(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _import() async {
    final files = await FilePicker.pickFiles(type: FileType.video);
    final paths = files.map((f) => f.path).whereType<String>().toList();
    if (paths.isEmpty) return;
    final failed = await c.importVideos(paths);
    if (failed.isNotEmpty) _toast('No se pudo leer: ${failed.map(p.basename).join(', ')}');
  }

  Future<void> _importAudio() async {
    final files = await FilePicker.pickFiles(type: FileType.audio);
    final paths = files.map((f) => f.path).whereType<String>().toList();
    if (paths.isEmpty) return;
    final failed = await c.importAudio(paths);
    if (failed.isNotEmpty) _toast('No se pudo leer: ${failed.map(p.basename).join(', ')}');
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
    if (await c.addImage(path) == null) _toast('No se pudo abrir la imagen');
  }

  Future<void> _addText() async {
    final text = await _askText('Texto');
    if (text != null && text.trim().isNotEmpty) c.addText(text);
  }

  Future<void> _addTitle() async {
    final text = await _askText('Título');
    if (text != null && text.trim().isNotEmpty) c.addTitle(text);
  }

  Future<void> _editText(int i) async {
    final text = await _askText(c.project.overlays[i].text);
    if (text != null && text.trim().isNotEmpty) c.editText(i, text);
  }

  Future<String?> _askText(String initial) {
    final ctl = TextEditingController(text: initial)..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Texto'),
        content: TextField(controller: ctl, autofocus: true, maxLines: null, decoration: const InputDecoration(hintText: 'Escribe aquí (emojis también)')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(context, ctl.text), child: const Text('Aceptar')),
        ],
      ),
    );
  }

  Future<void> _openProject() async {
    final path = (await FilePicker.pickFile())?.path;
    if (path == null) return;
    try {
      await c.loadProject(Project.decode(await File(path).readAsString()));
    } catch (e) {
      _toast('No se pudo abrir el proyecto: $e');
    }
  }

  Future<void> _saveProject() async {
    // saveFile writes the bytes itself; on Android it returns a content:// URI, not a path.
    final uri = await FilePicker.saveFile(
      fileName: 'proyecto.vproj',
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
      if (pr.overlays[i].kind != OverlayKind.text) continue;
      final f = File('${dir.path}/t$i.png');
      await f.writeAsBytes(await renderTextPng(pr.overlays[i], fw, fh));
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
  Future<void> _runWithProgress(String title, Future<void> Function(ValueNotifier<double>) job, String ok, String fail) async {
    final progress = ValueNotifier<double>(0);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(title),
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
                leading: Icon(pr.audioOnly ? Icons.audiotrack : Icons.movie),
                title: Text(pr.label),
                subtitle: Text(pr.detail),
              ),
            ),
          const Divider(),
          SimpleDialogOption(
            onPressed: c.project.needsReencode ? null : () => Navigator.pop(context, (ExportMode.fast, Preset.original)),
            child: ListTile(
              enabled: !c.project.needsReencode,
              leading: const Icon(Icons.bolt),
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
    await _runWithProgress(
      'Exportando…',
      (progress) async {
        final dir = await Directory.systemTemp.createTemp('vassets');
        try {
          final a = await _renderAssets(dir);
          await exportProject(c.project, out, mode,
              onProgress: (v) => progress.value = v, textPngs: a.texts, subtitles: a.subs, preset: preset);
        } finally {
          await dir.delete(recursive: true);
        }
      },
      preset.audioOnly ? 'Audio exportado' : 'Video exportado',
      mode == ExportMode.fast
          ? 'Falló la exportación rápida. Si los clips tienen formatos distintos usa otra opción.'
          : 'Falló la exportación. Revisa el registro.',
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

  Future<void> _addSubtitle() async {
    final text = await _askText('');
    if (text != null && text.trim().isNotEmpty) c.addSubtitle(text.trim());
  }

  Future<void> _editSubtitle(int i) async {
    final text = await _askText(c.project.subtitles[i].text);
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
          const SingleActivator(LogicalKeyboardKey.keyR): _toggleRecording,
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            appBar: AppBar(
              title: const Text('VideoEditor'),
              actions: [
                ListenableBuilder(
                  listenable: c,
                  builder: (context, _) => IconButton(
                    tooltip: 'Exportar',
                    icon: const Icon(Icons.ios_share),
                    onPressed: c.project.clips.isEmpty ? null : _export,
                  ),
                ),
                PopupMenuButton<void Function()>(
                  onSelected: (f) => f(),
                  itemBuilder: (context) => [
                    PopupMenuItem(value: c.newProject, child: const Text('Nuevo proyecto')),
                    PopupMenuItem(value: _openProject, child: const Text('Abrir proyecto')),
                    PopupMenuItem(value: _saveProject, child: const Text('Guardar proyecto')),
                    const PopupMenuDivider(),
                    PopupMenuItem(value: _importSrt, child: const Text('Importar subtítulos (.srt)')),
                    PopupMenuItem(value: _exportSrt, child: const Text('Exportar subtítulos (.srt)')),
                  ],
                ),
              ],
            ),
            body: ListenableBuilder(
              listenable: c,
              builder: (context, _) => c.project.clips.isEmpty ? _empty() : _editor(),
            ),
          ),
        ),
      );

  Widget _empty() => Center(
        child: FilledButton.icon(onPressed: _import, icon: const Icon(Icons.video_file), label: const Text('Importar video')),
      );

  Widget _editor() {
    final sel = c.selected != null || c.selectedAudio != null || c.selectedOverlay != null || c.selectedSubtitle != null;
    final selVideo = c.selected != null;
    return Column(
      children: [
        Expanded(child: Preview(c: c, video: video, onEditText: _editText)),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text('${_fmt(c.position)} / ${_fmt(c.project.duration)}',
              style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(tooltip: '-1 s', icon: const Icon(Icons.fast_rewind), onPressed: () => c.jump(const Duration(seconds: -1))),
            IconButton(tooltip: 'Frame anterior', icon: const Icon(Icons.skip_previous), onPressed: () => c.stepFrame(-1)),
            IconButton.filled(
              iconSize: 32,
              icon: Icon(c.playing ? Icons.pause : Icons.play_arrow),
              onPressed: c.togglePlay,
            ),
            IconButton(tooltip: 'Frame siguiente', icon: const Icon(Icons.skip_next), onPressed: () => c.stepFrame(1)),
            IconButton(tooltip: '+1 s', icon: const Icon(Icons.fast_forward), onPressed: () => c.jump(const Duration(seconds: 1))),
          ],
        ),
        Row(
          children: [
            IconButton(tooltip: 'Alejar', icon: const Icon(Icons.zoom_out), onPressed: () => _timeline.currentState?.zoom(1 / 1.5)),
            Expanded(child: Timeline(key: _timeline, c: c)),
            IconButton(tooltip: 'Acercar', icon: const Icon(Icons.zoom_in), onPressed: () => _timeline.currentState?.zoom(1.5)),
          ],
        ),
        Properties(c: c, onEditText: _editText, onEditSubtitle: _editSubtitle, onAutoTrack: _autoTrack),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: [
              _action(Icons.add, 'Añadir', _import),
              _action(Icons.first_page, 'Inicio aquí', c.startHere),
              _action(Icons.last_page, 'Fin aquí', c.endHere),
              _action(Icons.content_cut, 'Dividir', c.splitAtPlayhead),
              _action(Icons.delete, 'Borrar', sel ? c.deleteSelected : null),
              _action(Icons.arrow_back, 'Mover', selVideo ? () => c.moveSelected(-1) : null),
              _action(Icons.arrow_forward, 'Mover', selVideo ? () => c.moveSelected(1) : null),
              _action(Icons.title, 'Texto', _addText),
              _action(Icons.format_size, 'Título', _addTitle),
              _action(Icons.subtitles, 'Subtítulo', _addSubtitle),
              _action(Icons.add_photo_alternate, 'Imagen', _addImage),
              _action(Icons.blur_on, 'Pixelar', c.addPixelate),
              _action(Icons.library_music, 'Audio', _importAudio),
              _action(c.recording ? Icons.stop_circle : Icons.mic, c.recording ? 'Detener' : 'Grabar voz', _toggleRecording,
                  color: c.recording ? Colors.redAccent : null),
              _action(Icons.photo_camera, 'Foto', _exportFrame),
              _action(Icons.undo, 'Deshacer', c.canUndo ? c.undo : null),
            ],
          ),
        ),
      ],
    );
  }

  Widget _action(IconData icon, String label, VoidCallback? onTap, {Color? color}) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Opacity(
          opacity: onTap == null ? 0.38 : 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Column(children: [Icon(icon, color: color), const SizedBox(height: 2), Text(label, style: const TextStyle(fontSize: 12))]),
          ),
        ),
      );

  static String _fmt(Duration d) {
    final ms = d.inMilliseconds;
    final m = ms ~/ 60000, s = (ms ~/ 1000) % 60, r = ms % 1000;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}.${r.toString().padLeft(3, '0')}';
  }
}
