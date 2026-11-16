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

  Future<void> _openProject() async {
    final path = (await FilePicker.pickFile())?.path;
    if (path == null) return;
    try {
      c.loadProject(Project.decode(await File(path).readAsString()));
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

  Future<void> _export() async {
    final mode = await showDialog<ExportMode>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Exportar MP4'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, ExportMode.precise),
            child: const ListTile(
              title: Text('Preciso'),
              subtitle: Text('Corte exacto al frame. Une videos de cualquier formato. Tarda más.'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, ExportMode.fast),
            child: const ListTile(
              title: Text('Rápido, sin pérdida'),
              subtitle: Text('Instantáneo, calidad original. El inicio se ajusta al keyframe anterior. '
                  'Todos los clips deben tener el mismo formato.'),
            ),
          ),
        ],
      ),
    );
    if (mode == null || !mounted) return;
    final base = p.basenameWithoutExtension(c.project.clips.first.path);
    // Empty bytes: we only want the user to choose a destination; FFmpeg writes the file.
    final uri = await FilePicker.saveFile(fileName: '${base}_editado.mp4', bytes: Uint8List(0), mimeType: 'video/mp4');
    if (uri == null) return;
    final out = uri.scheme == 'content' ? await FFmpegKitConfig.getSafParameterForWrite(uri.toString()) : uri.toFilePath();
    if (out == null || !mounted) return;

    final progress = ValueNotifier<double>(0);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Exportando…'),
        content: ValueListenableBuilder(
          valueListenable: progress,
          builder: (context, v, _) => Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: v),
            const SizedBox(height: 8),
            Text('${(v * 100).round()} %'),
          ]),
        ),
      ),
    );
    try {
      await exportProject(c.project, out, mode, onProgress: (v) => progress.value = v);
      if (mounted) Navigator.pop(context);
      _toast('Video exportado');
    } catch (e) {
      if (mounted) Navigator.pop(context);
      debugPrint('$e');
      _toast(mode == ExportMode.fast
          ? 'Falló la exportación rápida. Si los clips tienen formatos distintos usa "Preciso".'
          : 'Falló la exportación. Revisa el registro.');
    }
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
    final sel = c.selected != null;
    return Column(
      children: [
        Expanded(child: Video(controller: video, controls: NoVideoControls)),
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
            Expanded(child: SizedBox(height: TimelineState.height + 16, child: Timeline(key: _timeline, c: c))),
            IconButton(tooltip: 'Acercar', icon: const Icon(Icons.zoom_in), onPressed: () => _timeline.currentState?.zoom(1.5)),
          ],
        ),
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
              _action(Icons.arrow_back, 'Mover', sel ? () => c.moveSelected(-1) : null),
              _action(Icons.arrow_forward, 'Mover', sel ? () => c.moveSelected(1) : null),
              _action(Icons.undo, 'Deshacer', c.canUndo ? c.undo : null),
            ],
          ),
        ),
      ],
    );
  }

  Widget _action(IconData icon, String label, VoidCallback? onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Opacity(
          opacity: onTap == null ? 0.38 : 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Column(children: [Icon(icon), const SizedBox(height: 2), Text(label, style: const TextStyle(fontSize: 12))]),
          ),
        ),
      );

  static String _fmt(Duration d) {
    final ms = d.inMilliseconds;
    final m = ms ~/ 60000, s = (ms ~/ 1000) % 60, r = ms % 1000;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}.${r.toString().padLeft(3, '0')}';
  }
}
