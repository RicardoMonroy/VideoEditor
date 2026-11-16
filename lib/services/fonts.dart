import 'dart:io';

/// Font families installed on this device, sorted, for the text font picker.
/// Flutter can draw any of them by family name (fontconfig / DirectWrite / CoreText / Android fonts.xml).
Future<List<String>> systemFonts() async => _cache ??= _load();
Future<List<String>>? _cache;

Future<List<String>> _load() async {
  try {
    if (Platform.isLinux) return parseFcList((await Process.run('fc-list', [':', 'family'])).stdout as String);
    if (Platform.isAndroid) return parseAndroidFontsXml(await File('/system/etc/fonts.xml').readAsString());
    if (Platform.isWindows) {
      final r = await Process.run('reg', ['query', r'HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts']);
      return parseWindowsFontRegistry(r.stdout as String);
    }
  } catch (_) {}
  // shortcut: macOS (and any failure) gets a fixed list of fonts every Mac ships; read CoreText if more are wanted.
  return _macDefaults;
}

const _macDefaults = [
  'Arial', 'Avenir', 'Avenir Next', 'Baskerville', 'Chalkboard SE', 'Courier New', 'Didot', 'Futura', 'Georgia',
  'Gill Sans', 'Helvetica Neue', 'Marker Felt', 'Menlo', 'Noteworthy', 'Optima', 'Palatino', 'Rockwell', 'Times New Roman',
  'Trebuchet MS', 'Verdana',
];

/// `fc-list : family` prints one face per line, "Family,Localized family"; keep the first name.
List<String> parseFcList(String out) => _tidy(out.split('\n').map((l) => l.split(',').first.trim()));

/// Android lists families (and weight aliases like "sans-serif-light") in /system/etc/fonts.xml.
List<String> parseAndroidFontsXml(String xml) => _tidy([
      for (final m in RegExp(r'<family name="([^"]+)"').allMatches(xml)) m[1]!,
      // Aliases with a dash are weights/widths of a family; the others (arial, times…) just repeat one.
      for (final m in RegExp(r'<alias name="([^"]+)"').allMatches(xml))
        if (m[1]!.contains('-')) m[1]!,
    ]);

/// Registry values look like "    Arial Bold Italic (TrueType)    REG_SZ    arialbi.ttf".
List<String> parseWindowsFontRegistry(String out) {
  const styles = {'Bold', 'Italic', 'Light', 'Black', 'Semibold', 'SemiBold', 'Semilight', 'SemiLight', 'Regular', 'Medium', 'Thin', 'Oblique', 'ExtraBold', 'ExtraLight'};
  final names = <String>[];
  for (final line in out.split('\n')) {
    final m = RegExp(r'^\s+(.+?)\s+\((TrueType|OpenType)\)\s+REG_SZ').firstMatch(line);
    if (m == null) continue;
    for (final part in m[1]!.split(' & ')) {
      final words = part.split(' ');
      while (words.length > 1 && styles.contains(words.last)) {
        words.removeLast();
      }
      names.add(words.join(' '));
    }
  }
  return _tidy(names);
}

List<String> _tidy(Iterable<String> names) {
  final set = <String>{for (final n in names) if (n.isNotEmpty && !n.startsWith('.')) n};
  return set.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}
