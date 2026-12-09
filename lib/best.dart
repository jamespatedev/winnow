import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'faces.dart';
import 'media.dart' as media;
import 'models.dart';

// Best shot: which photo of a burst to keep. Each photo is measured once, on a ~1024 px copy: how sharp its sharpest
// part is (the subject, usually; a blurred background doesn't count against it) and how much of it is blown out or
// crushed. The pick is relative to the rest of the burst, not a fixed bar, and is only offered when one photo is
// clearly ahead: a suggestion with its reason, never a deletion.

/// What one photo measured: [sharp], the mean edge strength of its sharpest tenth (Sobel on brightness, in 8×8
/// tiles), [clip], the share of pixels blown out (≥250) or crushed (≤5), and its [faces] (faces.dart; null when the
/// face models couldn't run).
class ShotScore {
  const ShotScore(this.sharp, this.clip, [this.faces, this.blown = 0, this.sym = 0]);
  final double sharp, clip;
  final List<Face>? faces;

  /// The share of [clip] that's blown out (the rest is crushed), and how mirror-symmetric it is ([symmetry]).
  final double blown, sym;

  /// The share crushed to black.
  double get dark => max(0, clip - blown);

  ShotScore withFaces(List<Face>? f) => ShotScore(sharp, clip, f, blown, sym);

  /// Bumped when the measure changes, so cached scores are worked out again (2: faces, 3: blown, symmetry).
  static const version = 3;

  Map<String, Object?> toJson(String id) => {
        'id': id,
        'v': version,
        'sharp': sharp,
        'clip': clip,
        'blown': blown,
        'sym': double.parse(sym.toStringAsFixed(3)),
        if (faces != null) 'faces': [for (final f in faces!) f.toJson()],
      };

  static ShotScore? fromJson(Map<String, Object?> j) => j['v'] == version
      ? ShotScore((j['sharp'] as num).toDouble(), (j['clip'] as num).toDouble(),
          (j['faces'] as List?)?.map((f) => Face.fromJson(f as List)).toList(), (j['blown'] as num).toDouble(),
          (j['sym'] as num).toDouble())
      : null;
}

const _size = 1024;

/// One photo at a time through the face models (their interpreters are shared).
Future<void> _faceQueue = Future.value();

/// Measures [item] (null for videos, or when it can't be read).
Future<ShotScore?> scoreOf(Item item) async {
  if (item.isVideo) return null;
  try {
    final bytes = await media.thumbBytes(item, _size, _size);
    if (bytes == null) return null;
    final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
    final desc = await ui.ImageDescriptor.encoded(buf);
    // At most 1024 px on the long side, so photos of any size are measured alike.
    final big = desc.width >= desc.height ? desc.width : desc.height;
    final scale = big > _size ? _size / big : 1.0;
    final codec = await desc.instantiateCodec(
        targetWidth: (desc.width * scale).round(), targetHeight: (desc.height * scale).round());
    final img = (await codec.getNextFrame()).image;
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final w = img.width, h = img.height;
    img.dispose();
    codec.dispose();
    desc.dispose();
    buf.dispose();
    if (data == null) return null;
    final nets = await faceNets();
    final run = _faceQueue.then((_) => compute(_measureAll, (data.buffer.asUint8List(), w, h, nets)));
    _faceQueue = run.then((_) {}, onError: (_) {});
    return await run;
  } catch (_) {
    return null;
  }
}

ShotScore _measureAll((Uint8List, int, int, FaceNets?) a) {
  final (px, w, h, nets) = a;
  final s = measureShot((px, w, h));
  if (nets == null) return s;
  try {
    return s.withFaces(findFaces(nets, px, w, h, _lum(px)));
  } catch (_) {
    return s;
  }
}

Uint8List _lum(Uint8List px) {
  final lum = Uint8List(px.length ~/ 4);
  for (var i = 0, j = 0; j < lum.length; i += 4, j++) {
    lum[j] = (px[i] * 54 + px[i + 1] * 183 + px[i + 2] * 19) >> 8;
  }
  return lum;
}

/// [ShotScore] of RGBA pixels [px] of size [w]×[h].
ShotScore measureShot((Uint8List, int, int) a) {
  final (px, w, h) = a;
  final lum = Uint8List(w * h);
  var clipped = 0, blown = 0;
  for (var i = 0, j = 0; j < lum.length; i += 4, j++) {
    final l = (px[i] * 54 + px[i + 1] * 183 + px[i + 2] * 19) >> 8;
    lum[j] = l;
    if (l >= 250) blown++;
    if (l >= 250 || l <= 5) clipped++;
  }
  // Edge strength on a coarse grid (64 across) too, for symmetry.
  final gw = min(_symW, w), gh = max(1, (h * gw / w).round());
  final grid = Float64List(gw * gh), gridN = Int32List(gw * gh);
  // Edge strength per tile: mean of gx² + gy² (Sobel), in an 8×8 grid.
  const n = 8;
  final sum = List.filled(n * n, 0.0), count = List.filled(n * n, 0);
  for (var y = 1; y < h - 1; y++) {
    final ty = y * n ~/ h;
    for (var x = 1; x < w - 1; x++) {
      final o = y * w + x;
      final gx = lum[o - w + 1] + 2 * lum[o + 1] + lum[o + w + 1] - lum[o - w - 1] - 2 * lum[o - 1] - lum[o + w - 1];
      final gy = lum[o + w - 1] + 2 * lum[o + w] + lum[o + w + 1] - lum[o - w - 1] - 2 * lum[o - w] - lum[o - w + 1];
      final t = ty * n + x * n ~/ w;
      sum[t] += (gx * gx + gy * gy).toDouble();
      count[t]++;
      final g = (y * gh ~/ h) * gw + x * gw ~/ w;
      grid[g] += sqrt((gx * gx + gy * gy).toDouble());
      gridN[g]++;
    }
  }
  for (var g = 0; g < grid.length; g++) {
    if (gridN[g] > 0) grid[g] /= gridN[g];
  }
  final tiles = [for (var t = 0; t < n * n; t++) if (count[t] > 0) sum[t] / count[t]]..sort();
  final top = tiles.sublist(tiles.length - (tiles.length / 10).ceil());
  final sharp = top.isEmpty ? 0.0 : top.reduce((a, b) => a + b) / top.length;
  final share = lum.isEmpty ? 0.0 : 1 / lum.length;
  return ShotScore(sharp, clipped * share, null, blown * share, symmetry(grid, gw, gh));
}

const _symW = 64;

/// How mirror-symmetric (left to right) an edge-strength grid of [w]×[h] is: the correlation of each row with itself
/// flipped about an upright line, at the best line within the middle fifth (so a slightly off-centre axis counts),
/// over the columns both sides cover (at least half the width). Each row's mean is taken out first, so bands across
/// the photo (sky, grass, a horizon) don't count. Symmetric scenes (a facade, a bridge, the Taj Mahal) score about
/// 0.4–0.7, others under 0.4.
double symmetry(Float64List g, int w, int h) {
  var best = 0.0;
  // Axis at c/2 in columns: x mirrors to c - 1 - x.
  for (var c = (w * 0.8).round(); c <= (w * 1.2).round(); c++) {
    final x0 = max(0, c - w), x1 = min(w, c), n = x1 - x0;
    if (n < w / 2) continue;
    var saa = 0.0, sbb = 0.0, sab = 0.0;
    for (var y = 0; y < h; y++) {
      final r = y * w;
      var ma = 0.0, mb = 0.0;
      for (var x = x0; x < x1; x++) {
        ma += g[r + x];
        mb += g[r + c - 1 - x];
      }
      ma /= n;
      mb /= n;
      for (var x = x0; x < x1; x++) {
        final a = g[r + x] - ma, b = g[r + c - 1 - x] - mb;
        saa += a * a;
        sbb += b * b;
        sab += a * b;
      }
    }
    if (saa > 0 && sbb > 0) best = max(best, sab / sqrt(saa * sbb));
  }
  return best;
}

/// How shut a face's eyes are, for scoring: 0 up to a blink score of 0.3, 1 from 0.7 (open eyes score about 0–0.4
/// depending on the face and angle, shut ones 0.6 and up, so it's a slope rather than a cut-off: the same person
/// blinking in one shot of a burst still scores clearly worse than in the others).
double _shut(Face f) => ((f.blink - 0.3) / 0.4).clamp(0.0, 1.0);

/// Per photo of a set of [scores] (a burst, a scene): its value against the others (higher is better), and the face
/// numbers behind it. Without faces: sharpness relative to the sharpest, less a penalty for blown or crushed areas
/// beyond the set's least. With faces: the face's sharpness weighs more than the photo's, eyes shut cost most (a face
/// missing from a photo, turned away or hidden, counts as shut), and a smile helps a little.
List<({double value, double shut, double eyes, double faceSharp, double smile})> _values(List<ShotScore> scores) {
  final topSharp = scores.map((s) => s.sharp).fold(0.0, max);
  final leastClip = scores.map((s) => s.clip).fold(1.0, min);
  final most = scores.map((s) => s.faces?.length ?? 0).fold(0, max);
  double mean(List<Face> f, double Function(Face) v) => f.isEmpty ? 0 : f.map(v).reduce((a, b) => a + b) / f.length;
  final faceSharp = [for (final s in scores) mean(s.faces ?? const [], (f) => f.sharp)];
  final topFace = faceSharp.fold(0.0, max);
  return [
    for (final (i, s) in scores.indexed)
      () {
        final fs = s.faces ?? const <Face>[];
        final sharp = topSharp > 0 ? s.sharp / topSharp : 0.0;
        final exposure = 2 * (s.clip - leastClip);
        if (most == 0) return (value: sharp - exposure, shut: 0.0, eyes: 0.0, faceSharp: 0.0, smile: 0.0);
        final eyes = fs.fold(0.0, (a, f) => a + _shut(f)) / most;
        final shut = eyes + (most - fs.length) / most;
        final smile = mean(fs, (f) => f.smile);
        final face = topFace > 0 ? faceSharp[i] / topFace : 0.0;
        return (
          value: 0.4 * sharp + 0.6 * face - exposure - 0.8 * shut + 0.15 * smile,
          shut: shut,
          eyes: eyes,
          faceSharp: faceSharp[i],
          smile: smile,
        );
      }(),
  ];
}

/// The best of a burst's [scores] (in its order; null for videos or unread ones) and why, or null when fewer than two
/// were measured or none is clearly ahead.
({int index, String reason})? bestOfScores(List<ShotScore?> scores) {
  final measured = [for (final (i, s) in scores.indexed) if (s != null) (i, s)];
  if (measured.length < 2) return null;
  if (measured.every((m) => m.$2.sharp <= 0)) return null;
  final vals = _values([for (final m in measured) m.$2]);
  final order = [for (var k = 0; k < measured.length; k++) k]..sort((a, b) => vals[b].value.compareTo(vals[a].value));
  final best = order[0], next = order[1];
  final v = vals[best], n = vals[next];
  // About the same: no pick (a guess would only teach people to ignore it).
  if (v.value - n.value < 0.1) return null;
  final s = measured[best].$2, o = measured[next].$2;
  final faces = measured.any((m) => m.$2.faces?.isNotEmpty ?? false);
  final why = <String>[
    if (faces && n.eyes - v.eyes >= 0.25) 'eyes open',
    if (faces && (o.faces?.length ?? 0) < (s.faces?.length ?? 0)) 'all faces showing',
    if (faces && v.faceSharp >= 1.15 * n.faceSharp && v.faceSharp > 0) 'sharpest face',
    if (!(faces && v.faceSharp >= 1.15 * n.faceSharp) && (o.sharp > 0 ? s.sharp / o.sharp : 2.0) >= 1.1) 'sharpest',
    if (faces && v.smile - n.smile >= 0.25) 'smiling',
    if (s.clip < o.clip - 0.02) 'best exposed',
  ];
  if (why.isEmpty) why.add(faces ? 'best overall' : 'best exposed');
  final text = why.length == 1 ? why.first : '${why.sublist(0, why.length - 1).join(', ')} and ${why.last}';
  return (index: measured[best].$1, reason: text[0].toUpperCase() + text.substring(1));
}

/// What each photo of a burst does best, when it clearly leads the rest on it: "Sharpest" (the faces' sharpness when
/// there are faces), "Eyes open", "Smiling", "Best exposed". By index in [scores] (null for videos or unread ones);
/// only photos that lead on something are listed. Alongside the overall pick ([bestOfScores]), so a photo that loses
/// overall but is the sharpest still says so. The same margins as the pick's reasons.
Map<int, List<String>> standouts(List<ShotScore?> scores) {
  final measured = [for (final (i, s) in scores.indexed) if (s != null && s.sharp > 0) (i, s)];
  final out = <int, List<String>>{};
  if (measured.length < 2) return out;
  final vals = _values([for (final m in measured) m.$2]);
  final faces = measured.any((m) => m.$2.faces?.isNotEmpty ?? false);
  // The leader on [key] (higher is better) if it beats the runner-up by [clearly].
  void lead(String label, double Function(int k) key, bool Function(double top, double next) clearly) {
    final order = [for (var k = 0; k < measured.length; k++) k]..sort((a, b) => key(b).compareTo(key(a)));
    if (clearly(key(order[0]), key(order[1]))) (out[measured[order[0]].$1] ??= []).add(label);
  }

  if (faces && vals.any((v) => v.faceSharp > 0)) {
    lead('Sharpest', (k) => vals[k].faceSharp, (a, b) => a > 0 && a >= 1.15 * b);
  } else {
    lead('Sharpest', (k) => measured[k].$2.sharp, (a, b) => a > 0 && a >= 1.1 * b);
  }
  if (faces) {
    lead('Eyes open', (k) => -vals[k].shut, (a, b) => a - b >= 0.25);
    lead('Smiling', (k) => vals[k].smile, (a, b) => a - b >= 0.25);
  }
  lead('Best exposed', (k) => -measured[k].$2.clip, (a, b) => a - b >= 0.02);
  lead('Symmetrical', (k) => measured[k].$2.sym, (a, b) => a >= symmetricAt && a - b >= 0.05);
  return out;
}

/// From here a photo counts as symmetrical ([symmetry]).
const symmetricAt = 0.4;

/// What's wrong with each photo of a burst, against the rest of it: "Eyes closed", "Face hidden" (someone the
/// others show is missing or turned away), "Blurry" (under half the sharpest; the faces' sharpness when there are
/// faces), "Blown out", "Too dark" (8% more of it clipped than the burst's least). By index in [scores]; only photos
/// with something wrong are listed. Relative, so a dark concert burst isn't all "Too dark".
Map<int, List<String>> flaws(List<ShotScore?> scores) {
  final measured = [for (final (i, s) in scores.indexed) if (s != null && s.sharp > 0) (i, s)];
  final out = <int, List<String>>{};
  if (measured.length < 2) return out;
  final vals = _values([for (final m in measured) m.$2]);
  final most = measured.map((m) => m.$2.faces?.length ?? 0).fold(0, max);
  final topSharp = measured.map((m) => m.$2.sharp).fold(0.0, max);
  final topFace = vals.map((v) => v.faceSharp).fold(0.0, max);
  final leastBlown = measured.map((m) => m.$2.blown).fold(1.0, min);
  final leastDark = measured.map((m) => m.$2.dark).fold(1.0, min);
  for (final (k, (i, s)) in measured.indexed) {
    final fs = s.faces ?? const <Face>[];
    final v = vals[k];
    final why = [
      if (fs.any((f) => f.eyesClosed)) 'Eyes closed',
      if (most > 0 && fs.length < most) 'Face hidden',
      if (fs.isNotEmpty && topFace > 0 ? v.faceSharp < topFace / 2 : s.sharp < topSharp / 2) 'Blurry',
      if (s.blown - leastBlown >= 0.08) 'Blown out',
      if (s.dark - leastDark >= 0.08) 'Too dark',
    ];
    if (why.isNotEmpty) out[i] = why;
  }
  return out;
}

/// Cull to N: which [n] of [shots] to keep, as indexes in their order. [shots] are (when taken, in ms; its score, null
/// for a video or one not measured, never picked), sorted by time. Photos within [gapMs] of the previous one are one
/// scene: each scene's best comes first, then each scene's second best, and so on, so the pick covers the whole
/// shoot before keeping a second of anything. Within a round, the sharper (against the set's median) and less
/// clipped come first; clearly blurred ones (under a quarter of the median) go after every other photo.
List<int> cullTo(List<(int, ShotScore?)> shots, int n, {int gapMs = 5000}) {
  final measured = [for (final s in shots) if (s.$2 != null && s.$2!.sharp > 0) s.$2!.sharp]..sort();
  final median = measured.isEmpty ? 1.0 : measured[measured.length ~/ 2];
  double quality(ShotScore s) => (s.sharp / median).clamp(0, 2) - 2 * s.clip;
  bool blurred(ShotScore s) => s.sharp < median / 4;
  // (round within its scene, blurred, quality, index)
  final keys = <(int, bool, double, int)>[];
  var start = 0;
  for (var i = 1; i <= shots.length; i++) {
    if (i < shots.length && shots[i].$1 - shots[i - 1].$1 <= gapMs) continue;
    final scene = [for (var j = start; j < i; j++) if (shots[j].$2 != null) j];
    if (scene.isNotEmpty) {
      // The same order as a burst's best (bestOfScores).
      final vals = _values([for (final j in scene) shots[j].$2!]);
      final order = [for (var k = 0; k < scene.length; k++) k]..sort((a, b) => vals[b].value.compareTo(vals[a].value));
      for (final (round, k) in order.indexed) {
        final s = shots[scene[k]].$2!;
        final fs = s.faces ?? const <Face>[];
        // Across scenes, shut eyes count against a photo too.
        final shut = fs.isEmpty ? 0.0 : fs.fold(0.0, (a, f) => a + _shut(f)) / fs.length;
        keys.add((round, blurred(s), quality(s) - shut, scene[k]));
      }
    }
    start = i;
  }
  keys.sort((a, b) {
    if (a.$2 != b.$2) return a.$2 ? 1 : -1;
    if (a.$1 != b.$1) return a.$1.compareTo(b.$1);
    return b.$3.compareTo(a.$3);
  });
  return [for (final k in keys.take(n)) k.$4]..sort();
}
