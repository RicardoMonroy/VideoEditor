import 'dart:io';

import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:colibri/editor/stickers.dart';
import 'package:colibri/editor/text_paint.dart';
import 'package:colibri/services/fonts.dart';
import 'package:colibri/model/project.dart';
import 'package:colibri/services/atomic_write.dart';
import 'package:colibri/services/export.dart';
import 'package:colibri/services/library.dart';
import 'package:colibri/services/ffmpeg.dart';
import 'package:colibri/services/tracker.dart';
import 'package:colibri/services/waveform.dart';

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

  test('audio clips: trim keeps sync, lanes avoid overlap, fades, old projects load', () {
    final p = Project(audio: [
      AudioClip(path: '/m', start: s(0), end: s(4), sourceDuration: s(10), at: s(2)),
      AudioClip(path: '/v', start: s(0), end: s(1), sourceDuration: s(1), at: s(3)),
      AudioClip(path: '/f', start: s(0), end: s(1), sourceDuration: s(1), at: s(6)),
    ]);
    expect(p.audioLanes(), [0, 1, 0]);
    expect(p.extent, s(7));

    p.setAudioStart(0, s(1)); // trim 1 s off the front: content stays put
    expect([p.audio[0].at, p.audio[0].start], [s(3), s(1)]);
    p.setAudioStart(0, s(-5)); // clamps to source start
    expect([p.audio[0].at, p.audio[0].start], [s(2), s(0)]);
    p.audio[0]
      ..at = s(0.5)
      ..start = s(1);
    p.setAudioStart(0, s(0)); // would need sequence time -0.5: stops at 0
    expect([p.audio[0].at, p.audio[0].start], [s(0), s(0.5)]);

    final a = p.audio[2]
      ..fadeIn = s(0.5)
      ..fadeOut = s(0.5)
      ..volume = 0.8;
    expect(a.gainAt(s(6)), 0);
    expect(a.gainAt(s(6.25)), closeTo(0.4, 1e-9));
    expect(a.gainAt(s(6.5)), closeTo(0.8, 1e-9));
    expect(a.gainAt(s(7)), 0);

    final v1 = Project.decode('{"version":1,"clips":[{"path":"/a","startUs":0,"endUs":1000000,"sourceUs":1000000}]}');
    expect([v1.clips.single.volume, v1.audio.length, v1.needsReencode], [1.0, 0, false]);
    expect(Project.decode(p.encode()).audio[2].fadeOut, s(0.5));
  });

  test('overlay keyframes: interpolate, static move, animated upsert, clamp, shift', () {
    final o = OverlayItem(kind: OverlayKind.pixelate, from: s(1), to: s(5), w: 0.2, h: 0.2, keys: [Keyframe(s(1), 0.1, 0.1)]);
    o.setPos(s(3), 0.3, 0.2); // static: whole thing moves
    expect([o.keys.length, o.posAt(s(0)).x], [1, closeTo(0.3, 1e-9)]);
    o.animated = true;
    o.setPos(s(3), 0.7, 0.5);
    expect(o.keys.length, 2);
    expect(o.posAt(s(2)).x, closeTo(0.5, 1e-9)); // halfway 0.3 -> 0.7
    expect(o.posAt(s(9)).y, closeTo(0.5, 1e-9));
    o.setPos(s(3), 0.95, 0.5); // same time: updates, and clamps to 1 - w
    expect([o.keys.length, o.keys[1].x], [2, closeTo(0.8, 1e-9)]);
    o.setSize(0.5, 0.9);
    expect(o.w, closeTo(0.5, 1e-9)); // keyframes at x 0.3 and 0.8: widest that fits from 0.3
    expect(o.h, closeTo(0.8, 1e-9));
    expect(o.keys[1].x, closeTo(0.5, 1e-9)); // pushed back inside the frame
    o.shift(s(-5));
    expect([o.from, o.keys.first.t], [Duration.zero, Duration.zero]);
    expect(Project.decode(Project(overlays: [o]).encode()).overlays.single.keys.length, 2);
  });

  test('posExpr builds piecewise-linear expression', () {
    final o = OverlayItem(kind: OverlayKind.pixelate, from: s(0), to: s(4), w: 0.1, h: 0.1,
        keys: [Keyframe(s(1), 0.0, 0), Keyframe(s(3), 0.5, 0)]);
    expect(posExpr(o, (k) => k.x * 100),
        'if(lt(t,1.000000),0.00,if(lt(t,3.000000),0.00+(50.00-0.00)*(t-1.000000)/2.000000,50.00))');
    o.keys.removeLast();
    expect(posExpr(o, (k) => k.x * 100), '0.00');
  });

  testWidgets('text box renders to a PNG of the box size and refits taller for more lines', (tester) async {
    final o = OverlayItem(kind: OverlayKind.text, from: s(0), to: s(1), w: 0.5, h: 0.2, keys: [Keyframe(s(0), 0, 0)], text: 'Hola');
    final png = (await tester.runAsync(() => renderTextPng(o, 640, 360)))!;
    final img = (await tester.runAsync(() async => (await (await ui.instantiateImageCodec(png)).getNextFrame()).image))!;
    expect([img.width, img.height], [320, 72]);
    final one = fitTextHeight(o, 16 / 9);
    o.text = 'Hola\nmundo';
    expect(fitTextHeight(o, 16 / 9), greaterThan(one * 1.5));
  });

  test('speed changes timeline length and source mapping; dips and fades', () {
    final p = Project(clips: [clip('/a', 2, 6)..speed = 2, clip('/b', 0, 1)..transition = Transition.white]);
    expect(p.duration, s(3)); // 4 s at 2x = 2 s, plus 1 s
    expect(p.locate(s(1)), (index: 0, source: s(4)));
    expect(p.clips[0].toLocal(s(5)), s(1.5));
    p.clips[0]
      ..transition = Transition.black
      ..transitionLength = s(1);
    expect(p.dipAt(s(2)).amount, closeTo(1, 1e-9)); // at the cut: fully black
    expect(p.dipAt(s(2.25)).amount, closeTo(0.5, 1e-9));
    expect(p.dipAt(s(1)).amount, 0);
    expect(p.dipAt(s(3)).kind, Transition.white); // last clip fades out to white
    expect(p.needsReencode, isTrue);

    final o = OverlayItem(kind: OverlayKind.text, from: s(1), to: s(3), w: 0.1, h: 0.1, keys: [Keyframe(s(1), 0, 0)], fade: s(0.5));
    expect([o.opacityAt(s(1.25)), o.opacityAt(s(2)), o.opacityAt(s(2.9))], [closeTo(0.5, 1e-9), 1, closeTo(0.2, 1e-9)]);
    expect(atempo(4), 'atempo=2,atempo=2.0');
    expect(atempo(0.25), 'atempo=0.5,atempo=0.5');
    final r = Project.decode(p.encode()).clips;
    expect([r[0].speed, r[0].transition, r[1].transition], [2.0, Transition.black, Transition.white]);
  });

  test('SRT parse tolerates BOM/CRLF/tags and round-trips', () {
    const srt = '\uFEFF1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>Hola</i>\r\nmundo\r\n\r\n'
        '2\r\n00:00:00.250 --> 00:00:01.000\r\nPrimero\r\n\r\nbasura sin tiempo\r\n';
    final subs = parseSrt(srt);
    expect(subs.map((x) => x.text), ['Primero', 'Hola\nmundo']); // sorted, tags stripped
    expect([subs[1].from, subs[1].to], [s(1.5), s(3)]);
    final again = parseSrt(writeSrt(subs));
    expect(again.map((x) => [x.from, x.to, x.text]), subs.map((x) => [x.from, x.to, x.text]));
    expect(writeSrt(subs), startsWith('1\n00:00:00,250 --> 00:00:01,000\nPrimero\n'));
  });

  test('subtitle concat list fills gaps with blank and repeats the last entry', () {
    final l = writeSubtitleList([(png: 'a.png', from: s(1), to: s(2))], 'blank.png', s(3));
    expect(l.split('\n').where((x) => x.isNotEmpty).toList(), [
      'ffconcat version 1.0',
      "file 'blank.png'", 'duration 1.000000',
      "file 'a.png'", 'duration 1.000000',
      "file 'blank.png'", 'duration 2.000000',
      "file 'blank.png'",
    ]);
  });

  test('insert at playhead: at a cut, or splitting the take under it', () {
    final p = Project(clips: [clip('/a', 0, 4), clip('/b', 0, 2)]);
    expect(p.insertAt(Clip.still('/x.png'), s(4)), 1); // exactly at the cut
    expect(p.clips.map((c) => c.path), ['/a', '/x.png', '/b']);
    expect(p.insertAt(Clip.still('/y.png'), s(1.5)), 1); // mid-take: /a splits at 1.5 s
    expect(p.clips.map((c) => '${c.path}:${c.length.inMilliseconds}'),
        ['/a:1500', '/y.png:3000', '/a:2500', '/x.png:3000', '/b:2000']);
    expect(p.insertAt(Clip.still('/z.png'), s(99)), 5); // past the end: appended
    final back = Project.decode(p.encode()).clips[1];
    expect([back.still, back.sourceDuration], [true, Clip.stillSource]);
    expect(p.needsReencode, isTrue);
  });

  test('overlay entry animations ease out over the fade', () {
    final o = OverlayItem(kind: OverlayKind.text, from: s(1), to: s(3), w: 0.2, h: 0.1, keys: [Keyframe(s(1), 0, 0)],
        fade: s(0.5), anim: OverlayAnim.slideUp);
    expect(o.animPose(s(1)).dy, closeTo(OverlayItem.slideUpBy, 1e-9)); // starts below
    expect(o.animPose(s(1.25)).dy, closeTo(OverlayItem.slideUpBy * 0.25, 1e-9)); // (1 - 0.5)²
    expect(o.animPose(s(2)).dy, 0);
    o.anim = OverlayAnim.zoom;
    expect(o.animPose(s(2.9)).scale, closeTo(1 - OverlayItem.zoomBy * 0.64, 1e-9)); // leaving: k = 0.2
    expect(OverlayItem.fromJson(o.toJson()).anim, OverlayAnim.zoom);
  });

  test('inline formatting markup becomes styled spans', () {
    const base = TextStyle(fontSize: 10, color: Color(0xFFFFFFFF));
    final spans = richSpans('Hola **mundo ++grande++** y {#FF0000 rojo} ~fin~', base);
    TextSpan at(int i) => spans[i] as TextSpan;
    final bold = at(1).children!;
    expect((bold[0] as TextSpan).style!.fontWeight, FontWeight.w900);
    final big = (bold[1] as TextSpan).children!.single as TextSpan;
    expect([big.text, big.style!.fontSize, big.style!.fontWeight], ['grande', 16.0, FontWeight.w900]); // nested: bold + big
    final red = at(3).children!.single as TextSpan;
    expect([red.text, red.style!.color], ['rojo', const Color(0xFFFF0000)]);
    expect((at(5).children!.single as TextSpan).style!.fontStyle, FontStyle.italic);
    expect(plainText('Hola **mundo ++grande++** y {#FF0000 rojo} ~fin~'), 'Hola mundo grande y rojo fin');
    expect(plainText('sin formato'), 'sin formato');
  });

  testWidgets('cards: icon and shadow make room, PNG icon loads before export', (tester) async {
    final card = OverlayItem(kind: OverlayKind.text, from: s(0), to: s(1), w: 0.5, h: 0.1, keys: [Keyframe(s(0), 0, 0)],
        text: 'Hola', background: 0xF2161A22, alignLeft: true);
    final plain = fitTextHeight(card, 16 / 9);
    card.shadow = true;
    final shadowed = fitTextHeight(card, 16 / 9);
    card.iconSticker = 'star';
    final withIcon = fitTextHeight(card, 16 / 9);
    expect(shadowed, greaterThan(plain)); // room for the shadow around the card
    expect(withIcon, greaterThan(shadowed)); // the icon is taller than one line
    card.iconPos = IconPos.top;
    expect(fitTextHeight(card, 16 / 9), greaterThan(withIcon)); // icon above the text adds its height
    card
      ..iconPos = IconPos.left
      ..iconScale = 2;
    expect(fitTextHeight(card, 16 / 9), greaterThan(withIcon));
    card.iconScale = 1;
    // Real file IO must run outside the widget test's fake async zone.
    final png = File('${(await tester.runAsync(() => Directory.systemTemp.createTemp('ic')))!.path}/i.png');
    await tester.runAsync(() => runFfmpeg(['-f', 'lavfi', '-i', 'color=c=red:s=8x8', '-frames:v', '1', png.path]));
    card
      ..iconSticker = null
      ..iconPath = png.path
      ..h = withIcon;
    final out = (await tester.runAsync(() => renderTextPng(card, 640, 360)))!;
    final img = (await tester.runAsync(() async => (await (await ui.instantiateImageCodec(out)).getNextFrame()).image))!;
    final px = (await tester.runAsync(() => img.toByteData()))!;
    // Icon sits at the card's left, vertically centred: margin 10.8 + pad 7.9 + half of 31 px.
    final x = 34, y = img.height ~/ 2;
    final o = (y * img.width + x) * 4;
    expect(px.getUint8(o) > 240 && px.getUint8(o + 1) < 15, isTrue, reason: 'red icon pixel'); // scaled: not exactly 255
  });

  test('system font lists parse on Linux, Android and Windows', () {
    expect(parseFcList('Noto Sans\nInconsolata,Inconsolata Condensed\nnoto Serif\n.Hidden\nInconsolata\n'),
        ['Inconsolata', 'Noto Sans', 'noto Serif']);
    expect(
        parseAndroidFontsXml('<family name="sans-serif"><font/></family><family name="serif"/>'
            '<alias name="arial" to="sans-serif"/><alias name="sans-serif-light" to="sans-serif" weight="300"/>'),
        ['sans-serif', 'sans-serif-light', 'serif']);
    expect(
        parseWindowsFontRegistry('HKEY_LOCAL_MACHINE\\SOFTWARE\n'
            '    Arial (TrueType)    REG_SZ    arial.ttf\n'
            '    Arial Bold Italic (TrueType)    REG_SZ    arialbi.ttf\n'
            '    Cambria & Cambria Math (TrueType)    REG_SZ    cambria.ttc\n'
            '    Segoe UI Semibold (TrueType)    REG_SZ    seguisb.ttf\n'),
        ['Arial', 'Cambria', 'Cambria Math', 'Segoe UI']);
  });

  testWidgets('stickers and outlined text render at output size', (tester) async {
    Future<ui.Image> decode(List<int> png) async =>
        (await (await ui.instantiateImageCodec(Uint8List.fromList(png))).getNextFrame()).image;
    // flutter_test only loads a test font; stickers need the real Material icon font from the SDK.
    await tester.runAsync(() async {
      final otf = File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
      await (FontLoader('MaterialIcons')..addFont(otf.readAsBytes().then((b) => ByteData.sublistView(b)))).load();
    });
    final st = OverlayItem(kind: OverlayKind.sticker, from: s(0), to: s(1), w: 0.2, h: 0.3, keys: [Keyframe(s(0), 0, 0)],
        sticker: 'heart', color: 0xFFFF0000);
    final img = (await tester.runAsync(() async => decode(await renderStickerPng(st, 640, 360))))!;
    expect([img.width, img.height], [128, 108]);
    final px = (await tester.runAsync(() => img.toByteData()))!; // RGBA
    final mid = ((54 * 128) + 64) * 4;
    expect([px.getUint8(mid), px.getUint8(mid + 1), px.getUint8(mid + 3)], [255, 0, 255]); // heart centre: opaque red
    expect(stickerIcon('nope'), isNull);

    // Drawn badges: explicit label is a solid black box; the meme glasses are opaque pixels.
    Future<ByteData> badge(String key, double w, double h) async {
      final o = OverlayItem(kind: OverlayKind.sticker, from: s(0), to: s(1), w: w, h: h, keys: [Keyframe(s(0), 0, 0)],
          sticker: key, color: stickerDef(key)!.color);
      return (await tester.runAsync(() async => (await decode(await renderStickerPng(o, 640, 360))).toByteData()))!;
    }
    final ex = await badge('explicit', 0.25, 0.28); // 160x100 px, aspect 1.6
    expect([ex.getUint8(4 * (50 * 160 + 3)), ex.getUint8(4 * (50 * 160 + 3) + 3)], [0x11, 255]); // left edge: black, opaque
    final glasses = await badge('sunglasses', 0.5, 0.2); // 320x72
    expect(glasses.getUint8(4 * (36 * 320 + 40) + 3), 255); // left lens, middle row: solid
    for (final (_, g) in stickerGroups) {
      for (final MapEntry(key: k, value: d) in g.entries) {
        expect(d.icon != null || d.shape != null, isTrue, reason: k);
      }
    }

    int dark(ByteData b) {
      var n = 0;
      for (var i = 0; i < b.lengthInBytes; i += 4) {
        if (b.getUint8(i + 3) > 200 && b.getUint8(i) < 60) n++;
      }
      return n;
    }
    final t = OverlayItem(kind: OverlayKind.text, from: s(0), to: s(1), w: 0.5, h: 0.2, keys: [Keyframe(s(0), 0, 0)],
        text: 'Hola', background: 0, color: 0xFFFFFFFF);
    final plain = (await tester.runAsync(() async => (await decode(await renderTextPng(t, 640, 360))).toByteData()))!;
    t.outline = true;
    final outlined = (await tester.runAsync(() async => (await decode(await renderTextPng(t, 640, 360))).toByteData()))!;
    expect(dark(plain), 0);
    expect(dark(outlined), greaterThan(50)); // white letters get a black edge
    final back = OverlayItem.fromJson(t.toJson());
    expect([back.outline, back.bold, back.italic, back.fontFamily], [true, true, false, null]);
  });

  test('parseProbe swaps size for rotated phone video', () {
    final i = parseProbe('{"streams":[{"codec_type":"video","width":1920,"height":1080,"avg_frame_rate":"30000/1001",'
        '"side_data_list":[{"rotation":-90}]},{"codec_type":"audio"}],"format":{"duration":"12.5"}}');
    expect([i.width, i.height, i.hasAudio, i.duration], [1080, 1920, true, s(12.5)]);
    expect(i.fps, closeTo(29.97, 0.01));
    final mp3 = parseProbe('{"streams":[{"codec_type":"audio"},{"codec_type":"video","width":500,"height":500,'
        '"avg_frame_rate":"0/0","disposition":{"attached_pic":1}}],"format":{"duration":"3"}}');
    expect([mp3.hasVideo, mp3.hasAudio], [false, true]);
  });

  test('crop: edges move within the frame, survives JSON, sets output aspect', () {
    const full = Clip.fullFrame;
    expect(movedCrop(full, 0.2, 0.3, l: true, b: true), (x: 0.2, y: 0.0, w: 0.8, h: 1.0)); // bottom is at the edge
    expect(movedCrop((x: 0.0, y: 0.0, w: 1.0, h: 0.5), 0, 0.9), (x: 0.0, y: 0.5, w: 1.0, h: 0.5)); // move clamps
    expect(movedCrop((x: 0.0, y: 0.0, w: 0.5, h: 0.5), -0.6, 0, r: true).w, closeTo(0.1, 1e-9)); // min size
    final c = clip('/a', 0, 4)
      ..width = 1080
      ..height = 1920
      ..crop = (x: 0, y: 0, w: 1, h: 0.5);
    final p = Project(clips: [c]);
    expect(p.aspect, closeTo(1080 / 960, 1e-9));
    expect(p.needsReencode, isTrue);
    expect(Project.decode(p.encode()).clips.first.crop, c.crop);
    expect(Project.decode(Project(clips: [clip('/a', 0, 4)]).encode()).clips.first.hasCrop, isFalse);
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

    test('precise mixes muted, offset and extra audio', () async {
      final p = Project(
        clips: [clip(a, 0, 2, 4)..muted = true, clip(a, 2, 4, 4)..audioOffset = s(-0.3)..volume = 1.5, clip(b, 0, 1, 3)],
        audio: [AudioClip(path: a, start: s(0), end: s(3), sourceDuration: s(4), at: s(1), fadeIn: s(0.2), fadeOut: s(0.5))],
      );
      final out = '${dir.path}/mix.mp4';
      await exportProject(p, out, ExportMode.precise);
      final info = await probe(out);
      expect(info.duration.inMilliseconds, closeTo(5000, 80));
      // First second is muted and has no extra audio yet: must be silent.
      final r = await Process.run('ffmpeg', ['-v', 'info', '-t', '0.9', '-i', out, '-af', 'volumedetect', '-f', 'null', '-']);
      expect(RegExp(r'max_volume: -(9[0-9]|inf)').hasMatch(r.stderr as String), isTrue, reason: r.stderr as String);
      expect(() => exportProject(p, out, ExportMode.fast), throwsArgumentError);
    });

    test('waveform has 100 peaks/s and sees the tone', () async {
      final w = await Waveform.of(a); // 4 s sine
      expect(w.length, closeTo(400, 5));
      expect(w[200], greaterThan(0.05));
    });

    test('precise draws image and moving pixelate only inside their time range', () async {
      final png = '${dir.path}/box.png';
      await runFfmpeg(['-f', 'lavfi', '-i', 'color=c=red@1:s=64x32,format=rgba', '-frames:v', '1', png]);
      // Noise source: full of fine detail, so pixelation is easy to measure.
      final noisy = '${dir.path}/noise.mp4';
      await runFfmpeg(['-f', 'lavfi', '-i', 'color=gray:s=320x240:d=3,noise=alls=100:allf=t', '-f', 'lavfi', '-i', 'anullsrc',
        '-t', '3', '-c:v', 'libx264', '-crf', '10', '-c:a', 'aac', noisy]);
      final p = Project(clips: [clip(noisy, 0, 3, 3)], overlays: [
        OverlayItem(kind: OverlayKind.text, from: s(1), to: s(2), w: 0.25, h: 0.25, keys: [Keyframe(s(0), 0, 0)]),
        OverlayItem(kind: OverlayKind.pixelate, from: s(0), to: s(3), w: 0.5, h: 0.5, block: 0.1, animated: true,
            keys: [Keyframe(s(0), 0, 0), Keyframe(s(3), 0.5, 0.5)]),
      ]);
      final out = '${dir.path}/ov.mp4';
      await exportProject(p, out, ExportMode.precise, textPngs: {0: png});

      Future<List<int>> px(double t, int x, int y) async {
        final r = await Process.run('ffmpeg', ['-v', 'error', '-ss', '$t', '-i', out, '-frames:v', '1',
          '-vf', 'format=rgb24,crop=1:1:$x:$y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-'], stdoutEncoding: null);
        expect(r.exitCode, 0, reason: r.stderr as String);
        return (r.stdout as List<int>).toList();
      }
      // Text box (red) visible at 1.5 s in the top-left 80x60 area, not at 0.5 s.
      final off = await px(2.5, 20, 20);
      final red = await px(1.5, 20, 20);
      expect(red[0] > 180 && red[1] < 80 && red[2] < 80, isTrue, reason: '$red');
      expect(off, isNot(red));
      // Pixelate: the covered area loses its fine detail compared with the source frame.
      Future<int> detail(String file) async {
        final r = await Process.run('ffmpeg', ['-v', 'error', '-ss', '0.2', '-i', file, '-frames:v', '1',
          '-vf', 'format=gray,crop=96:96:0:0', '-f', 'rawvideo', '-'], stdoutEncoding: null);
        final g = r.stdout as List<int>;
        var sum = 0;
        for (var i = 1; i < g.length; i++) {
          if (i % 96 != 0) sum += (g[i] - g[i - 1]).abs();
        }
        return sum;
      }
      final orig = await detail(noisy), pix = await detail(out);
      expect(pix, lessThan(orig * 0.5), reason: 'source $orig vs pixelated $pix');
    });

    test('precise applies speed, rotation, colour and dip to black', () async {
      final p = Project(clips: [
        clip(a, 0, 4, 4)
          ..speed = 2
          ..rotation = 1
          ..saturation = 0
          ..transition = Transition.black
          ..transitionLength = s(1),
        clip(a, 0, 1, 4),
      ]);
      final out = '${dir.path}/fx.mp4';
      await exportProject(p, out, ExportMode.precise);
      final info = await probe(out);
      expect(info.duration.inMilliseconds, closeTo(3000, 80)); // 4 s at 2x + 1 s
      expect([info.width, info.height], [240, 320]); // first clip turned 90 degrees
      Future<List<int>> frame(double t) async => ((await Process.run('ffmpeg', ['-v', 'error', '-ss', '$t', '-i', out,
              '-frames:v', '1', '-vf', 'format=rgb24,scale=8:8', '-f', 'rawvideo', '-'], stdoutEncoding: null))
          .stdout as List<int>);
      int maxOf(List<int> v) => v.reduce((x, y) => x > y ? x : y);
      final grey = await frame(0.5); // saturation 0: R, G, B nearly equal everywhere
      for (var i = 0; i < grey.length; i += 3) {
        expect((grey[i] - grey[i + 1]).abs() + (grey[i] - grey[i + 2]).abs(), lessThan(24), reason: 'pixel ${i ~/ 3}');
      }
      expect(maxOf(await frame(2.0)), lessThan(40)); // at the cut: black
      expect(maxOf(await frame(2.8)), greaterThan(150)); // second clip back in colour
    });

    test('crop keeps only the chosen area', () async {
      final p = Project(clips: [clip(a, 0, 1, 4)..crop = (x: 0, y: 0.5, w: 0.5, h: 0.5)]);
      final out = '${dir.path}/crop.mp4';
      await exportProject(p, out, ExportMode.precise);
      final info = await probe(out);
      expect([info.width, info.height], [160, 120]);
    });

    test('presets: 480p downscales shorter side, mp3 is audio only, budget sets bitrate', () async {
      final p = Project(clips: [clip(a, 0, 2, 4)]);
      final small = '${dir.path}/small.mp4', mp3 = '${dir.path}/a.mp3';
      final big = Project(clips: [clip(a, 0, 2, 4)]);
      await exportProject(big, small, ExportMode.precise, preset: Preset.p480); // 320x240 is already below: untouched
      expect([(await probe(small)).width, (await probe(small)).height], [320, 240]);
      final info = await probe(a);
      final args = preciseArgs(p, [info], 'x.mp4', preset: Preset.whatsapp).join(' ');
      expect(args, contains('-b:v 8000k')); // 2 s easily fits 15 MB: capped at max rate
      final scaled = preciseArgs(p, [MediaInfo(duration: s(4), width: 1920, height: 1080, fps: 30, hasAudio: true)], 'x.mp4',
          preset: Preset.p720);
      expect(scaled.join(' '), contains('scale=-2:720'));
      await exportProject(p, mp3, ExportMode.precise, preset: Preset.mp3);
      final m = await probe(mp3);
      expect([m.hasVideo, m.hasAudio], [false, true]);
      expect(m.duration.inMilliseconds, closeTo(2000, 100));
    });

    test('frame export and burned-in subtitles', () async {
      // Full-frame subtitle image: transparent with a red bar at the bottom.
      final sub = '${dir.path}/sub.png';
      // (drawbox would leave alpha at 0, so overlay an opaque bar instead)
      await runFfmpeg(['-f', 'lavfi', '-i', 'color=c=black@0:s=320x240,format=rgba', '-f', 'lavfi', '-i', 'color=red:s=320x40,format=rgba',
        '-filter_complex', '[0][1]overlay=0:200', '-frames:v', '1', sub]);
      final p = Project(clips: [clip(a, 0, 3, 4)]);
      final out = '${dir.path}/subs.mp4';
      await exportProject(p, out, ExportMode.precise, subtitles: [(png: sub, from: s(1), to: s(2))]);
      Future<List<int>> px(String f, double t) async => (await Process.run('ffmpeg', ['-v', 'error', '-ss', '$t', '-i', f,
              '-frames:v', '1', '-vf', 'format=rgb24,crop=2:2:160:220', '-f', 'rawvideo', '-'], stdoutEncoding: null))
          .stdout as List<int>;
      bool red(List<int> v) => v[0] > 180 && v[1] < 80 && v[2] < 80;
      expect(red(await px(out, 1.5)), isTrue);
      expect(red(await px(out, 0.5)), isFalse);
      expect(red(await px(out, 2.5)), isFalse);

      final png = '${dir.path}/frame.png';
      await exportFrame(p, s(1.5), png, subtitles: [(png: sub, from: s(1), to: s(2))]);
      final f = await probe(png);
      expect([f.width, f.height], [320, 240]);
      expect(red(await px(png, 0)), isTrue);
    });

    test('auto-tracking follows a moving object forward and backward', () async {
      // 320x240, grid background; a 40x40 white box with a black core moves (20,40) -> (200,100) over 3 s.
      final mv = '${dir.path}/moving.mp4';
      // (drawbox can't use t in its position, so the box is overlaid)
      await runFfmpeg(['-f', 'lavfi', '-i', 'color=gray:s=320x240:r=30:d=3,drawgrid=w=16:h=16:t=1:c=black@0.6',
        '-f', 'lavfi', '-i', 'color=white:s=40x40:r=30:d=3,drawbox=x=10:y=10:w=20:h=20:c=black:t=fill',
        '-filter_complex', "[0][1]overlay=x='20+t*60':y='40+t*20'", '-c:v', 'libx264', '-crf', '12', mv]);
      final p = Project(clips: [clip(mv, 0, 3, 3)]);
      const range = AnalysisRange(Duration.zero, Duration(seconds: 3));
      final a = await renderAnalysis(p, range);
      expect([a.w, a.h, a.frames.length], [320, 240, 45]);

      (double, double) truth(int k) => (20 + 60 * k / 15, 40 + 20 * k / 15);
      final fwd = trackBox(a.frames, a.w, a.h, 0, 20, 40, 40, 40);
      final last = fwd.last!;
      expect(last.$1, closeTo(truth(44).$1, 3));
      expect(last.$2, closeTo(truth(44).$2, 3));

      final (mx, my) = truth(22);
      final both = trackBox(a.frames, a.w, a.h, 22, mx.round(), my.round(), 40, 40);
      expect(both.first!.$1, closeTo(20, 3)); // tracked backward to the start
      expect(both.every((p) => p != null), isTrue);

      // Straight-line motion collapses to just its two ends.
      final ts = [for (var k = 0; k < 45; k++) k / 15.0];
      final kept = simplifyTrack(ts, [for (final p in fwd) p!.$1 / 320], [for (final p in fwd) p!.$2 / 240], 0.008);
      expect(kept.length, lessThan(6));
    });

    test('rotated overlay turns around its own centre', () async {
      final png = '${dir.path}/wide.png';
      await runFfmpeg(['-f', 'lavfi', '-i', 'color=c=red:s=64x32,format=rgba', '-frames:v', '1', png]);
      final p = Project(clips: [clip(a, 0, 1, 4)], overlays: [
        OverlayItem(kind: OverlayKind.image, from: s(0), to: s(1), w: 0.25, h: 0.25, keys: [Keyframe(s(0), 0.375, 0.375)],
            path: png, angle: 90),
      ]);
      final out = '${dir.path}/rot.mp4';
      await exportProject(p, out, ExportMode.precise);
      Future<bool> red(int x, int y) async {
        final v = (await Process.run('ffmpeg', ['-v', 'error', '-ss', '0.5', '-i', out, '-frames:v', '1',
                '-vf', 'format=rgb24,crop=1:1:$x:$y', '-f', 'rawvideo', '-'], stdoutEncoding: null))
            .stdout as List<int>;
        return v[0] > 180 && v[1] < 90 && v[2] < 90;
      }
      // Box 80x60 at (120,90); turned 90° it is 60x80 around the same centre (160,120).
      expect(await red(160, 120), isTrue);
      expect(await red(160, 85), isTrue, reason: 'taller after turning');
      expect(await red(124, 120), isFalse, reason: 'narrower after turning');
    });

    test('image clips export full screen between takes', () async {
      final green = '${dir.path}/green.png';
      await runFfmpeg(['-f', 'lavfi', '-i', 'color=c=green:s=200x100', '-frames:v', '1', green]);
      final p = Project(clips: [
        clip(a, 0, 1, 4),
        Clip.still(green, width: 200, height: 100, length: s(2))
          ..transition = Transition.dissolve
          ..transitionLength = s(0.5),
        clip(a, 1, 2, 4),
      ]);
      final out = '${dir.path}/still.mp4';
      await exportProject(p, out, ExportMode.precise);
      final info = await probe(out);
      expect(info.duration.inMilliseconds, closeTo(4000, 100));
      expect([info.width, info.height, info.hasAudio], [320, 240, true]);
      final v = (await Process.run('ffmpeg', ['-v', 'error', '-ss', '2', '-i', out, '-frames:v', '1',
              '-vf', 'format=rgb24,crop=1:1:160:120', '-f', 'rawvideo', '-'], stdoutEncoding: null))
          .stdout as List<int>;
      expect(v[1] > 100 && v[0] < 60 && v[2] < 60, isTrue, reason: 'green picture in the middle: $v');
    });

    test('cross transitions blend at the cut and keep the total length', () async {
      final red = '${dir.path}/red.mp4', blue = '${dir.path}/blue.mp4';
      for (final (f, col) in [(red, 'red'), (blue, 'blue')]) {
        await runFfmpeg(['-f', 'lavfi', '-i', 'color=c=$col:s=320x240:r=25:d=4', '-f', 'lavfi', '-i', 'sine=d=4',
          '-c:v', 'libx264', '-c:a', 'aac', '-shortest', f]);
      }
      Future<List<int>> px(String f, double t) async => (await Process.run('ffmpeg', ['-v', 'error', '-ss', '$t', '-i', f,
              '-frames:v', '1', '-vf', 'format=rgb24,crop=1:1:160:120', '-f', 'rawvideo', '-'], stdoutEncoding: null))
          .stdout as List<int>;
      // Handles available on both sides of the cut.
      final p = Project(clips: [
        clip(red, 1, 3, 4)
          ..transition = Transition.dissolve
          ..transitionLength = s(1),
        clip(blue, 1, 3, 4),
      ]);
      final out = '${dir.path}/xf.mp4';
      await exportProject(p, out, ExportMode.precise);
      final info = await probe(out);
      expect(info.duration.inMilliseconds, closeTo(4000, 100)); // unchanged
      final mid = await px(out, 2.0);
      expect(mid[0] > 70 && mid[2] > 70, isTrue, reason: 'half red, half blue at the cut: $mid');
      expect((await px(out, 1.0))[0], greaterThan(200)); // still red
      expect((await px(out, 3.0))[2], greaterThan(200)); // already blue
      // No handles (clips use whole files): edge frames are held, length still unchanged; slide works too.
      final q = Project(clips: [
        clip(red, 0, 4, 4)
          ..transition = Transition.slide
          ..transitionLength = s(1),
        clip(blue, 0, 4, 4),
      ]);
      await exportProject(q, out, ExportMode.precise);
      expect((await probe(out)).duration.inMilliseconds, closeTo(8000, 100));
    });

    test('animated overlays export (slide and zoom)', () async {
      final png = '${dir.path}/anim.png';
      await runFfmpeg(['-f', 'lavfi', '-i', 'color=c=red:s=64x32,format=rgba', '-frames:v', '1', png]);
      for (final anim in [OverlayAnim.slideUp, OverlayAnim.slideLeft, OverlayAnim.zoom]) {
        final p = Project(clips: [clip(a, 0, 2, 4)], overlays: [
          OverlayItem(kind: OverlayKind.image, from: s(0.2), to: s(1.8), w: 0.25, h: 0.25, keys: [Keyframe(s(0), 0.375, 0.375)],
              path: png, fade: s(0.5), anim: anim, angle: anim == OverlayAnim.zoom ? 15 : 0),
        ]);
        final out = '${dir.path}/anim.mp4';
        await exportProject(p, out, ExportMode.precise);
        // Fully in at 1 s: the box centre is red.
        final v = (await Process.run('ffmpeg', ['-v', 'error', '-ss', '1', '-i', out, '-frames:v', '1',
                '-vf', 'format=rgb24,crop=1:1:160:120', '-f', 'rawvideo', '-'], stdoutEncoding: null))
            .stdout as List<int>;
        expect(v[0] > 180 && v[1] < 90, isTrue, reason: '$anim: $v');
      }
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

  test('overlapping atomic writes all succeed and leave no temp files', () async {
    final dir = await Directory.systemTemp.createTemp('aw');
    final f = File('${dir.path}/autosave.vproj');
    await Future.wait([for (var i = 0; i < 20; i++) writeAtomic(f, 'v$i')]);
    expect(f.readAsStringSync(), startsWith('v'));
    expect(dir.listSync().length, 1);
    await dir.delete(recursive: true);
  });

  test('media panel survives JSON and is rebuilt for older projects', () {
    final p = Project(media: [MediaItem(path: '/v/a.mp4', kind: MediaKind.video, duration: s(3), created: DateTime.utc(2026, 1, 1))]);
    final back = Project.decode(p.encode()).media.single;
    expect([back.path, back.kind, back.duration, back.created], ['/v/a.mp4', MediaKind.video, s(3), DateTime.utc(2026, 1, 1)]);
    final old = Project.decode('{"version":5,"clips":[{"path":"/v/a.mp4","startUs":0,"endUs":1000000,"sourceUs":2000000},'
        '{"path":"/v/a.mp4","startUs":1000000,"endUs":2000000,"sourceUs":2000000}],'
        '"audio":[{"path":"/m.mp3","startUs":0,"endUs":1,"sourceUs":1,"atUs":0}],'
        '"overlays":[{"kind":"image","fromUs":0,"toUs":1,"w":0.1,"h":0.1,"keys":[{"tUs":0,"x":0,"y":0}],"path":"/s.png"}]}');
    expect(old.media.map((m) => '${m.kind.name}:${m.path}'), ['video:/v/a.mp4', 'audio:/m.mp3', 'image:/s.png']);
  });

  test('import order: recording time, then file name', () {
    final t1 = DateTime.utc(2026, 11, 1, 10), t2 = DateTime.utc(2026, 11, 1, 10, 2);
    final files = [('/c/GX020007.MP4', t2), ('/c/GX010007.MP4', t1), ('/c/b.mp4', null), ('/c/A.mp4', null)];
    final byTime = [...files.take(2)]..sort((a, b) => compareImports(a.$1, a.$2, b.$1, b.$2));
    expect(byTime.map((f) => f.$1), ['/c/GX010007.MP4', '/c/GX020007.MP4']);
    final byName = [...files.skip(2)]..sort((a, b) => compareImports(a.$1, a.$2, b.$1, b.$2));
    expect(byName.map((f) => f.$1), ['/c/A.mp4', '/c/b.mp4']);
  });

  test('library lists projects newest first, keeps names, skips broken files', () async {
    final dir = await Directory.systemTemp.createTemp('lib');
    final lib = Library(dir);
    final a = lib.newFile();
    await lib.save(a, Project(clips: [clip('/v/ruta_1.mp4', 0, 1)]));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final b = lib.newFile();
    await lib.save(b, Project(clips: [clip('/v/x.mp4', 0, 1)])..name = 'Ruta a la sierra');
    File('${dir.path}/roto.vproj').writeAsStringSync('{no es json');
    await b.setLastModified(DateTime.now().add(const Duration(seconds: 5)));
    final list = await lib.list();
    expect(list.map((e) => e.project.displayName), ['Ruta a la sierra', 'ruta_1']);
    expect(Project().displayName, 'Proyecto sin título');
    await dir.delete(recursive: true);
  });

  test('cancelling stops a running FFmpeg', () async {
    final dir = await Directory.systemTemp.createTemp('cancel');
    final cancel = CancelToken();
    final run = runFfmpeg(['-f', 'lavfi', '-i', 'testsrc=d=600', '-c:v', 'libx264', '${dir.path}/long.mp4'], cancel: cancel);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final sw = Stopwatch()..start();
    cancel.cancel();
    await expectLater(run, throwsA(isA<CancelledException>()));
    expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
    expect(() => runFfmpeg(['-version'], cancel: cancel), throwsA(isA<CancelledException>()));
    await dir.delete(recursive: true);
  });

  test('runFfmpeg throws on bad input', () {
    expect(() => runFfmpeg(['-i', '/nonexistent.mp4', '/tmp/x.mp4']), throwsA(isA<FfmpegException>()));
  });
}
