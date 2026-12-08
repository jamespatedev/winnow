import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:winnow/best.dart';

/// [w]×[h] RGBA from a brightness function.
Uint8List image(int w, int h, int Function(int x, int y) v) {
  final px = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final o = (y * w + x) * 4;
      px[o] = px[o + 1] = px[o + 2] = v(x, y).clamp(0, 255);
      px[o + 3] = 255;
    }
  }
  return px;
}

void main() {
  const w = 64, h = 48;
  // A checkerboard: hard edges everywhere; the same as soft ramps; the same pushed into clipping.
  final sharp = image(w, h, (x, y) => ((x ~/ 8 + y ~/ 8).isEven) ? 60 : 190);
  final soft = image(w, h, (x, y) {
    final fx = (x % 16) / 16, fy = (y % 16) / 16;
    return (60 + 130 * (fx < 0.5 ? fx * 2 : 2 - fx * 2) * (fy < 0.5 ? 1 : 0.6)).round();
  });
  final blown = image(w, h, (x, y) => ((x ~/ 8 + y ~/ 8).isEven) ? 150 : 255);

  test('a sharp photo measures sharper than a soft one; clipping counted', () {
    final a = measureShot((sharp, w, h)), b = measureShot((soft, w, h)), c = measureShot((blown, w, h));
    expect(a.sharp, greaterThan(b.sharp * 2));
    expect(a.clip, 0);
    expect(c.clip, closeTo(0.5, 0.05));
  });

  test('the pick: clearly sharpest wins, ties give none, blown highlights count against', () {
    const s = ShotScore(1000, 0), t = ShotScore(500, 0);
    expect(bestOfScores([t, s, t]), (index: 1, reason: 'Sharpest'));
    expect(bestOfScores([s, const ShotScore(980, 0)]), isNull);
    expect(bestOfScores([s]), isNull);
    expect(bestOfScores([null, s, null]), isNull);
    // As sharp, but half blown out: the other one, for its exposure.
    expect(bestOfScores([const ShotScore(1000, 0.3), const ShotScore(980, 0)]), (index: 1, reason: 'Best exposed'));
    expect(bestOfScores([const ShotScore(1000, 0.0), const ShotScore(600, 0.2)]), (index: 0, reason: 'Sharpest and best exposed'));
  });

  test('scores round-trip, and an old version is dropped', () {
    const s = ShotScore(12.5, 0.01);
    final j = s.toJson('x');
    expect(ShotScore.fromJson(j)!.sharp, 12.5);
    expect(ShotScore.fromJson({...j, 'v': 0}), isNull);
  });
}
