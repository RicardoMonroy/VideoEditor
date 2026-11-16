import 'dart:math' as math;
import 'dart:typed_data';

/// Follows a box through grey frames by template matching (zero-mean normalized cross-correlation).
///
/// Starts from [start] with the box at ([x], [y]) size [bw] x [bh] (pixels) and tracks both
/// forward and backward. Returns the top-left per frame, or null where the match was lost
/// (and every frame after that, in that direction).
///
/// shortcut: fixed-size template matching; it follows moving objects well but not big changes
/// in scale or rotation. Upgrade to a CSRT/KCF tracker (OpenCV) if that becomes a problem.
List<(int, int)?> trackBox(List<Uint8List> frames, int w, int h, int start, int x, int y, int bw, int bh,
    {double minScore = 0.45}) {
  final out = List<(int, int)?>.filled(frames.length, null);
  out[start] = (x, y);
  for (final dir in const [1, -1]) {
    final t = _Template(frames[start], w, x, y, bw, bh);
    var px = x, py = y;
    for (var i = start + dir; i >= 0 && i < frames.length; i += dir) {
      final m = t.search(frames[i], w, h, px, py);
      if (m.score < minScore) break;
      (px, py) = (m.x, m.y);
      out[i] = (px, py);
      // Adapt slowly to lighting/shape changes, only on confident matches so drift doesn't creep in.
      if (m.score > 0.8) t.blend(frames[i], w, px, py, 0.15);
    }
  }
  return out;
}

class _Template {
  _Template(Uint8List img, int w, int x, int y, this.bw, this.bh) : step = math.max(1, math.max(bw, bh) ~/ 24) {
    for (var dy = 0; dy < bh; dy += step) {
      for (var dx = 0; dx < bw; dx += step) {
        offsets.add(dy * w + dx);
      }
    }
    values = Float64List(offsets.length);
    for (var k = 0; k < offsets.length; k++) {
      values[k] = img[y * w + x + offsets[k]].toDouble();
    }
    _normalize();
  }

  final int bw, bh, step;
  final offsets = <int>[];
  late Float64List values; // zero-mean, unit-norm template samples

  void _normalize() {
    final n = values.length;
    var mean = 0.0;
    for (final v in values) {
      mean += v;
    }
    mean /= n;
    var norm = 0.0;
    for (var k = 0; k < n; k++) {
      values[k] -= mean;
      norm += values[k] * values[k];
    }
    norm = math.sqrt(norm);
    if (norm > 0) {
      for (var k = 0; k < n; k++) {
        values[k] /= norm;
      }
    }
  }

  /// NCC at top-left (x, y); -1 for a flat patch.
  double score(Uint8List img, int w, int x, int y) {
    final base = y * w + x;
    final n = offsets.length;
    var sum = 0.0, sum2 = 0.0, dot = 0.0;
    for (var k = 0; k < n; k++) {
      final v = img[base + offsets[k]].toDouble();
      sum += v;
      sum2 += v * v;
      dot += v * values[k];
    }
    final varI = sum2 - sum * sum / n;
    if (varI <= 1e-6) return -1;
    // Template is zero-mean, so the image mean drops out of the dot product.
    return dot / math.sqrt(varI);
  }

  ({int x, int y, double score}) search(Uint8List img, int w, int h, int px, int py) {
    final r = math.max(6, (0.6 * math.max(bw, bh)).round());
    final maxX = w - bw, maxY = h - bh;
    var best = (x: px, y: py, score: -2.0);
    void tryAt(int x, int y) {
      if (x < 0 || y < 0 || x > maxX || y > maxY) return;
      final s = score(img, w, x, y);
      if (s > best.score) best = (x: x, y: y, score: s);
    }

    // Coarse pass every 2 px, then refine around the winner.
    for (var y = py - r; y <= py + r; y += 2) {
      for (var x = px - r; x <= px + r; x += 2) {
        tryAt(x, y);
      }
    }
    final (cx, cy) = (best.x, best.y);
    for (var y = cy - 1; y <= cy + 1; y++) {
      for (var x = cx - 1; x <= cx + 1; x++) {
        tryAt(x, y);
      }
    }
    return best;
  }

  void blend(Uint8List img, int w, int x, int y, double a) {
    final fresh = _Template(img, w, x, y, bw, bh).values;
    for (var k = 0; k < values.length; k++) {
      values[k] = values[k] * (1 - a) + fresh[k] * a;
    }
    _normalize();
  }
}

/// Drops points that linear interpolation between their neighbours already reproduces within [tol]
/// (Douglas-Peucker over time), so a 15 fps track becomes a handful of keyframes.
List<int> simplifyTrack(List<double> t, List<double> x, List<double> y, double tol) {
  final keep = <int>{0, t.length - 1};
  void rec(int a, int b) {
    var worst = -1, err = tol;
    for (var i = a + 1; i < b; i++) {
      final f = (t[i] - t[a]) / (t[b] - t[a]);
      final e = math.max((x[a] + (x[b] - x[a]) * f - x[i]).abs(), (y[a] + (y[b] - y[a]) * f - y[i]).abs());
      if (e > err) (worst, err) = (i, e);
    }
    if (worst < 0) return;
    keep.add(worst);
    rec(a, worst);
    rec(worst, b);
  }

  if (t.length > 2) rec(0, t.length - 1);
  return keep.toList()..sort();
}
