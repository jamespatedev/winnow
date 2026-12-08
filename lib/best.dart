import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'media.dart' as media;
import 'models.dart';

// Best shot: which photo of a burst to keep. Each photo is measured once, on a ~1024 px copy: how sharp its sharpest
// part is (the subject, usually; a blurred background doesn't count against it) and how much of it is blown out or
// crushed. The pick is relative to the rest of the burst, not a fixed bar, and is only offered when one photo is
// clearly ahead: a suggestion with its reason, never a deletion.

/// What one photo measured: [sharp], the mean edge strength of its sharpest tenth (Sobel on brightness, in 8×8
/// tiles), and [clip], the share of pixels blown out (≥250) or crushed (≤5).
class ShotScore {
  const ShotScore(this.sharp, this.clip);
  final double sharp, clip;

  /// Bumped when the measure changes, so cached scores are worked out again.
  static const version = 1;

  Map<String, Object?> toJson(String id) => {'id': id, 'v': version, 'sharp': sharp, 'clip': clip};

  static ShotScore? fromJson(Map<String, Object?> j) => j['v'] == version
      ? ShotScore((j['sharp'] as num).toDouble(), (j['clip'] as num).toDouble())
      : null;
}

const _size = 1024;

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
    return await compute(measureShot, (data.buffer.asUint8List(), w, h));
  } catch (_) {
    return null;
  }
}

/// [ShotScore] of RGBA pixels [px] of size [w]×[h].
ShotScore measureShot((Uint8List, int, int) a) {
  final (px, w, h) = a;
  final lum = Uint8List(w * h);
  var clipped = 0;
  for (var i = 0, j = 0; j < lum.length; i += 4, j++) {
    final l = (px[i] * 54 + px[i + 1] * 183 + px[i + 2] * 19) >> 8;
    lum[j] = l;
    if (l >= 250 || l <= 5) clipped++;
  }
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
    }
  }
  final tiles = [for (var t = 0; t < n * n; t++) if (count[t] > 0) sum[t] / count[t]]..sort();
  final top = tiles.sublist(tiles.length - (tiles.length / 10).ceil());
  final sharp = top.isEmpty ? 0.0 : top.reduce((a, b) => a + b) / top.length;
  return ShotScore(sharp, lum.isEmpty ? 0 : clipped / lum.length);
}

/// The best of a burst's [scores] (in its order; null for videos or unread ones) and why, or null when fewer than two
/// were measured or none is clearly ahead.
({int index, String reason})? bestOfScores(List<ShotScore?> scores) {
  final measured = [for (final (i, s) in scores.indexed) if (s != null) (i, s)];
  if (measured.length < 2) return null;
  final topSharp = measured.map((m) => m.$2.sharp).reduce((a, b) => a > b ? a : b);
  if (topSharp <= 0) return null;
  final leastClip = measured.map((m) => m.$2.clip).reduce((a, b) => a < b ? a : b);
  // Sharpness relative to the sharpest, less a penalty for blown or crushed areas beyond the burst's least.
  double value(ShotScore s) => s.sharp / topSharp - 2 * (s.clip - leastClip);
  measured.sort((a, b) => value(b.$2).compareTo(value(a.$2)));
  final (best, s) = measured[0];
  final (_, next) = measured[1];
  final lead = value(s) - value(next);
  // About the same: no pick (a guess would only teach people to ignore it).
  if (lead < 0.1) return null;
  final sharper = next.sharp > 0 ? s.sharp / next.sharp : 2.0;
  final reason = sharper >= 1.1
      ? (s.clip < next.clip - 0.02 ? 'Sharpest and best exposed' : 'Sharpest')
      : 'Best exposed';
  return (index: best, reason: reason);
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
      final top = scene.map((j) => shots[j].$2!.sharp).reduce((a, b) => a > b ? a : b);
      final least = scene.map((j) => shots[j].$2!.clip).reduce((a, b) => a < b ? a : b);
      // The same order as a burst's best (bestOfScores).
      double value(ShotScore s) => (top > 0 ? s.sharp / top : 0) - 2 * (s.clip - least);
      scene.sort((a, b) => value(shots[b].$2!).compareTo(value(shots[a].$2!)));
      for (final (round, j) in scene.indexed) {
        final s = shots[j].$2!;
        keys.add((round, blurred(s), quality(s), j));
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
