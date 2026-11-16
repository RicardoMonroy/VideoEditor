/// One subtitle line shown between [from] and [to] (sequence time).
class Subtitle {
  Subtitle(this.from, this.to, this.text);
  Duration from, to;
  String text;

  Duration get length => to - from;
  bool activeAt(Duration t) => t >= from && t < to;

  Map<String, dynamic> toJson() => {'fromUs': from.inMicroseconds, 'toUs': to.inMicroseconds, 'text': text};
  factory Subtitle.fromJson(Map<String, dynamic> j) =>
      Subtitle(Duration(microseconds: j['fromUs'] as int), Duration(microseconds: j['toUs'] as int), j['text'] as String);
}

final _time = RegExp(r'(\d+):(\d{1,2}):(\d{1,2})[,.](\d{1,3})');

Duration _parseTime(Match m) => Duration(
      hours: int.parse(m[1]!),
      minutes: int.parse(m[2]!),
      seconds: int.parse(m[3]!),
      milliseconds: int.parse(m[4]!.padRight(3, '0')),
    );

/// Parses SubRip (.srt). Tolerates a BOM, CRLF, missing index lines and '.' as ms separator.
/// Blocks without a valid time line are skipped. Basic <i>/<b> tags are stripped.
List<Subtitle> parseSrt(String text) {
  final out = <Subtitle>[];
  final blocks = text.replaceAll('﻿', '').replaceAll('\r\n', '\n').replaceAll('\r', '\n').split(RegExp(r'\n\s*\n'));
  for (final b in blocks) {
    final lines = b.split('\n').where((l) => l.trim().isNotEmpty).toList();
    final ti = lines.indexWhere((l) => l.contains('-->'));
    if (ti < 0) continue;
    final times = _time.allMatches(lines[ti]).toList();
    if (times.length < 2) continue;
    final body = lines.sublist(ti + 1).join('\n').replaceAll(RegExp(r'</?[ibu]>|\{\\[^}]*\}'), '').trim();
    if (body.isEmpty) continue;
    final from = _parseTime(times[0]), to = _parseTime(times[1]);
    if (to > from) out.add(Subtitle(from, to, body));
  }
  return out..sort((a, b) => a.from.compareTo(b.from));
}

String _fmt(Duration d) {
  String two(int v) => v.toString().padLeft(2, '0');
  final ms = d.inMilliseconds;
  return '${two(ms ~/ 3600000)}:${two(ms ~/ 60000 % 60)}:${two(ms ~/ 1000 % 60)},${(ms % 1000).toString().padLeft(3, '0')}';
}

/// Writes SubRip text, numbered in time order.
String writeSrt(List<Subtitle> subs) {
  final sorted = [...subs]..sort((a, b) => a.from.compareTo(b.from));
  final b = StringBuffer();
  for (var i = 0; i < sorted.length; i++) {
    final s = sorted[i];
    b
      ..writeln(i + 1)
      ..writeln('${_fmt(s.from)} --> ${_fmt(s.to)}')
      ..writeln(s.text)
      ..writeln();
  }
  return b.toString();
}
