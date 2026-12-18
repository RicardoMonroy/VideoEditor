import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/material.dart' as ui show Clip;

import '../model/project.dart';
import '../services/thumbs.dart';
import 'editor_controller.dart';

typedef PanelTab = ({IconData icon, String label, WidgetBuilder build});

/// Tool area with a row of tabs; the selected index is owned by the caller so it can switch tabs
/// (e.g. jump to "Ajustes" when something gets selected).
class TabbedPanel extends StatelessWidget {
  const TabbedPanel(
      {super.key, required this.tabs, required this.index, required this.onTab, this.tabsBelow = false, this.dense = false});
  final List<PanelTab> tabs;

  /// Icons only (labels in tooltips), for short screens.
  final bool dense;
  final int index;
  final ValueChanged<int> onTab;

  /// Phone layout: tabs at the bottom edge, under the thumb.
  final bool tabsBelow;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final i = index.clamp(0, tabs.length - 1);
    // Segmented tab strip: the active tool gets a filled pill, the rest stay quiet.
    final bar = Padding(
      padding: EdgeInsets.all(dense ? 4 : 6),
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          for (var k = 0; k < tabs.length; k++)
            Expanded(
              child: Tooltip(
                message: tabs[k].label,
                child: Material(
                  color: k == i ? scheme.primaryContainer : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(9),
                    onTap: () => onTab(k),
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: dense ? 5 : 6),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(tabs[k].icon, size: 19, color: k == i ? scheme.onPrimaryContainer : scheme.onSurfaceVariant),
                        if (!dense) const SizedBox(height: 2),
                        if (!dense) Text(tabs[k].label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: k == i ? FontWeight.w600 : FontWeight.w400,
                                color: k == i ? scheme.onPrimaryContainer : scheme.onSurfaceVariant)),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
    final body = Expanded(child: Builder(builder: tabs[i].build));
    return Column(children: tabsBelow ? [body, bar] : [bar, body]);
  }
}

/// A rounded editor region (media, viewer, inspector, timeline) with an optional header row,
/// so the screen reads as distinct areas instead of one flat surface.
class EditorPanel extends StatelessWidget {
  const EditorPanel(
      {super.key, required this.child, this.title, this.icon, this.actions = const [], this.expand = true, this.headerHeight = 42});
  final double headerHeight;
  final Widget child;
  final String? title;
  final IconData? icon;
  final List<Widget> actions;

  /// Child fills the remaining height; false for content that sizes itself (the timeline).
  final bool expand;

  static const surface = Color(0xFF151821), border = Color(0xFF242936);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final header = title == null && actions.isEmpty
        ? null
        : SizedBox(
            height: headerHeight,
            child: Row(children: [
              const SizedBox(width: 12),
              if (icon != null) ...[Icon(icon, size: 17, color: scheme.primary), const SizedBox(width: 8)],
              if (title != null)
                Flexible(
                  child: Text(title!, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                ),
              const SizedBox(width: 8),
              ...actions,
              const SizedBox(width: 4),
            ]),
          );
    return Container(
      decoration: BoxDecoration(color: surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: border)),
      clipBehavior: ui.Clip.antiAlias,
      child: Column(mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min, children: [
        if (header != null) ...[header, const Divider(height: 1, color: border)],
        expand ? Expanded(child: child) : child,
      ]),
    );
  }
}

/// Everything imported into the project, as a grid. Tap a file to put it on the timeline.
class MediaPanel extends StatefulWidget {
  const MediaPanel({super.key, required this.c, required this.onImport});
  final EditorController c;
  final VoidCallback onImport;

  @override
  State<MediaPanel> createState() => _MediaPanelState();
}

class _MediaPanelState extends State<MediaPanel> {
  MediaKind? _filter;
  static const _filters = [(null, 'Todo'), (MediaKind.video, 'Video'), (MediaKind.audio, 'Audio'), (MediaKind.image, 'Imágenes')];

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final items = c.project.media.where((m) => _filter == null || m.kind == _filter).toList();
    final pendingVideos = c.project.media.where((m) => m.kind == MediaKind.video && !c.onTimeline(m)).length;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: FilledButton.tonalIcon(onPressed: widget.onImport, icon: const Icon(Icons.download_rounded), label: const Text('Importar')),
            ),
            const SizedBox(width: 6),
            // Filter by type: a compact menu instead of a row of chips that wraps on narrow panels.
            PopupMenuButton<MediaKind?>(
              tooltip: 'Filtrar',
              initialValue: _filter,
              onSelected: (k) => setState(() => _filter = k),
              itemBuilder: (context) => [
                for (final (k, label) in _filters) PopupMenuItem(value: k, child: Text(label)),
              ],
              child: Chip(
                avatar: const Icon(Icons.filter_list_rounded, size: 18),
                label: Text(_filters.firstWhere((f) => f.$1 == _filter).$2),
                visualDensity: VisualDensity.compact,
              ),
            ),
          ]),
          if (pendingVideos > 1) ...[
            const SizedBox(height: 6),
            OutlinedButton.icon(
              onPressed: c.addAllVideos,
              icon: const Icon(Icons.playlist_add_rounded),
              label: Text('Añadir los $pendingVideos videos a la línea de tiempo'),
            ),
          ],
        ]),
      ),
      Expanded(
        child: items.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    c.project.media.isEmpty ? 'Importa videos, audio o imágenes.\nToca uno para añadirlo a la línea de tiempo.' : 'Nada de este tipo.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              )
            : GridView.extent(
                padding: const EdgeInsets.all(8),
                maxCrossAxisExtent: 130,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 0.95,
                children: [for (final m in items) _tile(m)],
              ),
      ),
    ]);
  }

  Widget _tile(MediaItem m) {
    final c = widget.c;
    final scheme = Theme.of(context).colorScheme;
    final exists = File(m.path).existsSync();
    final used = c.onTimeline(m);
    Widget thumb;
    if (!exists) {
      thumb = const Icon(Icons.broken_image_rounded);
    } else if (m.kind == MediaKind.image) {
      thumb = Image.file(File(m.path), fit: BoxFit.cover, cacheWidth: 260);
    } else if (m.kind == MediaKind.audio) {
      thumb = Icon(Icons.graphic_eq_rounded, size: 36, color: scheme.tertiary);
    } else {
      thumb = FutureBuilder<File?>(
        future: Thumbs.instance.get(m.path, Duration.zero),
        builder: (context, s) => s.data == null ? const SizedBox() : Image.file(s.data!, fit: BoxFit.cover),
      );
    }
    return Tooltip(
      message: '${m.name}\nToca para añadir · mantén presionado para más',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: exists ? () => c.addMedia(m) : null,
        onLongPress: () => _menu(m),
        onSecondaryTap: () => _menu(m),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Stack(fit: StackFit.expand, children: [
                ColoredBox(color: scheme.surfaceContainerHighest, child: Center(child: thumb)),
                if (m.duration > Duration.zero)
                  Positioned(right: 4, bottom: 4, child: _badge(_dur(m.duration))),
                if (used) Positioned(left: 4, top: 4, child: Icon(Icons.check_circle_rounded, size: 18, color: scheme.primary)),
              ]),
            ),
          ),
          const SizedBox(height: 2),
          Text(m.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
        ]),
      ),
    );
  }

  Future<void> _menu(MediaItem m) async {
    final c = widget.c;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(m.name), subtitle: Text(c.onTimeline(m) ? 'En la línea de tiempo' : 'Solo en el panel')),
          if (m.kind == MediaKind.video) ...[
            ListTile(
              leading: const Icon(Icons.vertical_align_center_rounded),
              title: const Text('Insertar en el cursor'),
              subtitle: const Text('Si el cursor está a mitad de una toma, la divide'),
              onTap: () => Navigator.pop(context, 'add'),
            ),
            ListTile(leading: const Icon(Icons.last_page_rounded), title: const Text('Añadir al final'), onTap: () => Navigator.pop(context, 'end')),
          ] else if (m.kind == MediaKind.image) ...[
            ListTile(
              leading: const Icon(Icons.picture_in_picture_rounded),
              title: const Text('Encima del video'),
              subtitle: const Text('Como sticker: muévela y redimensiónala sobre la toma'),
              onTap: () => Navigator.pop(context, 'add'),
            ),
            ListTile(
              leading: const Icon(Icons.crop_original_rounded),
              title: const Text('Insertar como clip'),
              subtitle: const Text('A pantalla completa entre tomas, en el cursor'),
              onTap: () => Navigator.pop(context, 'still'),
            ),
          ] else
            ListTile(leading: const Icon(Icons.add_rounded), title: const Text('Añadir en el cursor'), onTap: () => Navigator.pop(context, 'add')),
          ListTile(
            leading: const Icon(Icons.remove_circle_outline_rounded),
            title: const Text('Quitar del panel'),
            subtitle: const Text('No borra el archivo ni lo quita de la línea de tiempo'),
            onTap: () => Navigator.pop(context, 'remove'),
          ),
        ]),
      ),
    );
    if (action == 'add') await c.addMedia(m);
    if (action == 'end') c.appendVideo(m);
    if (action == 'still') await c.insertStill(m.path);
    if (action == 'remove') c.removeMedia(m);
  }

  static Widget _badge(String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(4)),
        child: Text(text, style: const TextStyle(fontSize: 10, color: Colors.white)),
      );

  static String _dur(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}

/// A grid of big labelled tool buttons, used by the Texto / Audio / Efectos tabs.
class ToolGrid extends StatelessWidget {
  const ToolGrid({super.key, required this.tools, this.footer});
  final List<({IconData icon, String label, VoidCallback? onTap, Color? color})> tools;
  final Widget? footer;

  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(8), children: [
        // Equal columns across the full width, one fixed short height: tidy and compact on phones.
        LayoutBuilder(builder: (context, box) {
          const gap = 8.0;
          final cols = (box.maxWidth / 130).floor().clamp(1, tools.length);
          final w = (box.maxWidth - gap * (cols - 1)) / cols;
          return Wrap(spacing: gap, runSpacing: gap, children: [
            for (final t in tools)
              SizedBox(
                width: w,
                height: 44,
                child: OutlinedButton(
                  onPressed: t.onTap,
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(t.icon, size: 20, color: t.color),
                    const SizedBox(width: 6),
                    Flexible(child: Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))),
                  ]),
                ),
              ),
          ]);
        }),
        if (footer != null) ...[const SizedBox(height: 8), footer!],
      ]);
}
