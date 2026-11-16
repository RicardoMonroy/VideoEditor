import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../model/project.dart';
import 'atomic_write.dart';

/// A saved project as listed on the home screen.
class ProjectEntry {
  ProjectEntry(this.file, this.project, this.modified);
  final File file;
  final Project project;
  final DateTime modified;
}

/// Projects live as `.vproj` files in the app's support folder, one per project.
class Library {
  Library(this.dir);
  final Directory dir;

  static Future<Library> open() async {
    final base = (await getApplicationSupportDirectory()).path;
    final lib = Library(await Directory('$base/projects').create(recursive: true));
    // Before the library, the app kept a single autosave; keep it as the first project unless it's empty.
    final legacy = File('$base/autosave.vproj');
    if (await legacy.exists()) {
      bool empty;
      try {
        empty = Project.decode(await legacy.readAsString()).clips.isEmpty;
      } catch (_) {
        empty = false; // unreadable: keep the file rather than lose it
      }
      empty ? await legacy.delete() : await legacy.rename(lib.newFile().path);
    }
    return lib;
  }

  /// A fresh, unused file for a new project.
  File newFile() => File('${dir.path}/p${DateTime.now().microsecondsSinceEpoch}.vproj');

  /// Every readable project with clips or media, most recently edited first. Unreadable files are skipped, not deleted.
  /// shortcut: projects emptied before this rule existed are hidden rather than cleaned up.
  Future<List<ProjectEntry>> list() async {
    final out = <ProjectEntry>[];
    await for (final f in dir.list()) {
      if (f is! File || !f.path.endsWith('.vproj')) continue;
      try {
        final p = Project.decode(await f.readAsString());
        if (p.clips.isNotEmpty || p.media.isNotEmpty) out.add(ProjectEntry(f, p, await f.lastModified()));
      } catch (_) {}
    }
    return out..sort((a, b) => b.modified.compareTo(a.modified));
  }

  Future<void> save(File f, Project p) => writeAtomic(f, p.encode());
}
