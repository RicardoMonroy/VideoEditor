import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/model/project.dart';
import 'package:video_editor/services/export.dart';
import 'package:video_editor/services/ffmpeg.dart';

Duration s(num sec) => Duration(microseconds: (sec * 1e6).round());

Clip clip(String path, num start, num end, [num source = 10]) =>
    Clip(path: path, start: s(start), end: s(end), sourceDuration: s(source));

void main() {
  test('project round-trips through .vproj JSON', () {
    final p = Project.decode(Project(clips: [clip('/a.mp4', 1, 4), clip('/b.mp4', 0, 1.5)]).encode());
    expect(p.clips.length, 2);
    expect(p.clips.first.path, '/a.mp4');
    expect(p.clips.first.sourceDuration, s(10));
    expect(p.duration, s(4.5));
    expect(() => Project.decode('{"version": 99, "clips": []}'), throwsFormatException);
  });

  test('locate, split, trim, move, remove', () {
    final p = Project(clips: [clip('/a', 1, 4), clip('/b', 0, 2)]);
    expect(p.locate(s(0.5)), (index: 0, source: s(1.5)));
    expect(p.locate(s(3.5)), (index: 1, source: s(0.5)));
    expect(p.locate(s(99)), (index: 1, source: s(2))); // clamps to end

    expect(p.split(s(1)), isTrue); // a: 1-2 | 2-4
    expect(p.clips.map((c) => [c.start, c.end]), [[s(1), s(2)], [s(2), s(4)], [s(0), s(2)]]);
    expect(p.split(s(1.05)), isFalse); // 50 ms from edge
    expect(p.duration, s(5));

    p.setStart(0, s(-3));
    expect(p.clips[0].start, Duration.zero); // clamped to source start
    p.setEnd(2, s(50));
    expect(p.clips[2].end, s(10)); // clamped to source length
    p.setEnd(0, s(0));
    expect(p.clips[0].length, minClipLength);

    expect(p.move(2, -1), 1);
    expect(p.clips[1].path, '/b');
    p.remove(0);
    expect(p.clips.length, 2);
  });

  test('parseProbe swaps size for rotated phone video', () {
    final i = parseProbe('{"streams":[{"codec_type":"video","width":1920,"height":1080,"avg_frame_rate":"30000/1001",'
        '"side_data_list":[{"rotation":-90}]},{"codec_type":"audio"}],"format":{"duration":"12.5"}}');
    expect([i.width, i.height, i.hasAudio, i.duration], [1080, 1920, true, s(12.5)]);
    expect(i.fps, closeTo(29.97, 0.01));
  });

  group('export (system ffmpeg)', () {
    late Directory dir;
    late String a, b;
    setUpAll(() async {
      dir = await Directory.systemTemp.createTemp('vexp');
      a = '${dir.path}/a.mp4';
      b = '${dir.path}/b.mp4';
      // a: 320x240 with audio; b: 160x120 portrait-ish, no audio.
      await runFfmpeg(['-f', 'lavfi', '-i', 'testsrc=d=4:s=320x240:r=25', '-f', 'lavfi', '-i', 'sine=d=4',
        '-c:v', 'libx264', '-g', '25', '-c:a', 'aac', '-shortest', a]);
      await runFfmpeg(['-f', 'lavfi', '-i', 'testsrc=d=3:s=160x120:r=30', '-c:v', 'libx264', b]);
    });
    tearDownAll(() => dir.delete(recursive: true));

    test('precise joins mixed clips with exact duration', () async {
      final p = Project(clips: [clip(a, 0.4, 2.4, 4), clip(b, 1, 2, 3)]);
      final out = '${dir.path}/precise.mp4';
      final progress = <double>[];
      await exportProject(p, out, ExportMode.precise, onProgress: progress.add);
      final info = await probe(out);
      expect(info.duration.inMilliseconds, closeTo(3000, 80));
      expect([info.width, info.height, info.hasAudio], [320, 240, true]);
      expect(progress, isNotEmpty);
    });

    test('fast stream-copies same-format clips', () async {
      final p = Project(clips: [clip(a, 1, 2, 4), clip(a, 3, 4, 4)]);
      final out = '${dir.path}/fast.mp4';
      await exportProject(p, out, ExportMode.fast);
      final info = await probe(out);
      // Stream copy keeps B-frame reorder tail + AAC padding: ~0.1-0.2 s extra per segment.
      expect(info.duration.inMilliseconds, closeTo(2000, 400));
    });
  });

  test('runFfmpeg throws on bad input', () {
    expect(() => runFfmpeg(['-i', '/nonexistent.mp4', '/tmp/x.mp4']), throwsA(isA<FfmpegException>()));
  });
}
