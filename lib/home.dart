import 'dart:io';

import 'package:flutter/material.dart';

import 'services/library.dart';
import 'services/thumbs.dart';

/// Start screen: the brand, a "new project" button and saved projects, newest first.
class Home extends StatelessWidget {
  const Home({
    super.key,
    required this.projects,
    required this.onNew,
    required this.onImport,
    required this.onOpen,
    required this.onRename,
    required this.onDelete,
  });

  /// Null while loading.
  final List<ProjectEntry>? projects;
  final VoidCallback onNew, onImport;
  final void Function(ProjectEntry) onOpen, onRename, onDelete;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final list = projects;
    return SafeArea(
      child: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 40, 24, 16),
            child: Column(children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: Image.asset('assets/icon/colibri.png', width: 104, height: 104),
              ),
              const SizedBox(height: 16),
              Text('Colibrí', style: t.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text('Corta y une tus videos al frame exacto', style: t.textTheme.titleMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 28),
              Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
                FilledButton.icon(
                  onPressed: onNew,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Nuevo proyecto'),
                  style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 18)),
                ),
                OutlinedButton.icon(
                  onPressed: onImport,
                  icon: const Icon(Icons.file_open_rounded),
                  label: const Text('Abrir archivo .vproj'),
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18)),
                ),
              ]),
            ]),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
          sliver: SliverToBoxAdapter(child: Text('Proyectos', style: t.textTheme.titleLarge)),
        ),
        if (list == null)
          const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())))
        else if (list.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text('Tus proyectos aparecerán aquí.',
                  textAlign: TextAlign.center, style: TextStyle(color: t.colorScheme.onSurfaceVariant)),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
            sliver: SliverGrid.extent(
              maxCrossAxisExtent: 300,
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
              childAspectRatio: 1.15,
              children: [for (final e in list) _card(context, e)],
            ),
          ),
      ]),
    );
  }

  Widget _card(BuildContext context, ProjectEntry e) {
    final p = e.project;
    final first = p.clips.isEmpty ? null : p.clips.first;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => onOpen(e),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: first == null || !File(first.path).existsSync()
                ? const ColoredBox(color: Colors.black26, child: Icon(Icons.movie_rounded, size: 40))
                : FutureBuilder<File?>(
                    future: Thumbs.instance.get(first.path, first.start),
                    builder: (context, s) => s.data == null
                        ? const ColoredBox(color: Colors.black26)
                        : Image.file(s.data!, fit: BoxFit.cover),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(p.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('${_dur(p.duration)} · ${p.clips.length} clip${p.clips.length == 1 ? '' : 's'} · ${_date(e.modified)}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
              PopupMenuButton<void Function(ProjectEntry)>(
                onSelected: (f) => f(e),
                itemBuilder: (context) => [
                  PopupMenuItem(value: onRename, child: const Text('Renombrar')),
                  PopupMenuItem(value: onDelete, child: const Text('Eliminar')),
                ],
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  static String _dur(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  static const _months = ['ene', 'feb', 'mar', 'abr', 'may', 'jun', 'jul', 'ago', 'sep', 'oct', 'nov', 'dic'];
  static String _date(DateTime d) => '${d.day} ${_months[d.month - 1]}, ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
}
