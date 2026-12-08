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

  group('cull to N', () {
    const sec = 1000;
    ShotScore sh(double sharp, [double clip = 0]) => ShotScore(sharp, clip);

    test("each scene's best before any scene's second", () {
      // Scene A: three shots a second apart; scene B: two, a minute later; C: one.
      final shots = [
        (0, sh(10)), (sec, sh(30)), (2 * sec, sh(20)),
        (60 * sec, sh(25)), (61 * sec, sh(12)),
        (120 * sec, sh(18)),
      ];
      expect(cullTo(shots, 3), [1, 3, 5]);
      // A fourth: the sharpest second best (A's 20 beats B's 12).
      expect(cullTo(shots, 4), [1, 2, 3, 5]);
    });

    test('blurred photos last, videos never', () {
      final shots = [(0, sh(40)), (60 * sec, sh(2)), (120 * sec, null), (180 * sec, sh(30)), (181 * sec, sh(29))];
      // The blurred single scene (2, under a quarter of the median) loses to scene D's second shot.
      expect(cullTo(shots, 3), [0, 3, 4]);
      expect(cullTo(shots, 10), [0, 1, 3, 4]);
    });

    test('clipping counts within a scene', () {
      final shots = [(0, sh(30, 0.3)), (sec, sh(28))];
      expect(cullTo(shots, 1), [1]);
    });
  });
}
