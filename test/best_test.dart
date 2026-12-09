import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:winnow/best.dart';
import 'package:winnow/faces.dart';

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

  group('faces', () {
    Face face({double blink = 0.1, double smile = 0.2, double sharp = 500}) => Face(0.4, 0.2, 0.2, 0.2, blink, smile, sharp);

    test('a blink loses to open eyes, even a little sharper', () {
      final p = bestOfScores([
        ShotScore(1100, 0, [face(blink: 0.8)]),
        ShotScore(1000, 0, [face()]),
      ]);
      expect(p, (index: 1, reason: 'Eyes open'));
    });

    test('everyone open: the sharpest face wins', () {
      final p = bestOfScores([
        ShotScore(1000, 0, [face(sharp: 300), face()]),
        ShotScore(1000, 0, [face(sharp: 700), face(sharp: 700)]),
      ]);
      expect(p, (index: 1, reason: 'Sharpest face'));
    });

    test('a face missing (turned away) counts against', () {
      final p = bestOfScores([
        ShotScore(1000, 0, [face(), face()]),
        ShotScore(1000, 0, [face(sharp: 700)]),
      ]);
      expect(p, (index: 0, reason: 'All faces showing'));
    });

    test('a smile tips it when the rest is close', () {
      final p = bestOfScores([
        ShotScore(1000, 0, [face(smile: 0.1)]),
        ShotScore(1000, 0, [face(smile: 0.9)]),
      ]);
      expect(p, (index: 1, reason: 'Smiling'));
    });

    test('scores with faces round-trip', () {
      final s = ShotScore(10, 0.1, [face(blink: 0.66)]);
      final back = ShotScore.fromJson(s.toJson('x'))!;
      expect(back.faces!.single.blink, 0.66);
      expect(ShotScore.fromJson(const ShotScore(10, 0.1).toJson('x'))!.faces, isNull);
    });

    test('cull to N skips a blink', () {
      final shots = [(0, ShotScore(1000, 0, [face(blink: 0.9)])), (1000, ShotScore(950, 0, [face()]))];
      expect(cullTo(shots, 1), [1]);
    });
  });

  test('standouts: each photo says what it does best', () {
    Face face({double blink = 0.1, double smile = 0.2, double sharp = 500}) => Face(0.4, 0.2, 0.2, 0.2, blink, smile, sharp);
    // 0: sharpest face but blinking; 1: eyes open; 2: best exposed and smiling.
    final s = standouts([
      ShotScore(1000, 0.10, [face(blink: 0.8, sharp: 900)]),
      ShotScore(1000, 0.10, [face(sharp: 500)]),
      ShotScore(1000, 0.02, [face(blink: 0.6, smile: 0.9, sharp: 500)]),
      null,
    ]);
    expect(s[0], ['Sharpest']);
    expect(s[1], ['Eyes open']);
    expect(s[2], ['Smiling', 'Best exposed']);
    expect(s.containsKey(3), isFalse);
    // Alike: nothing stands out.
    expect(standouts([const ShotScore(1000, 0.1), const ShotScore(1020, 0.1)]), isEmpty);
  });

  test('flaws: what is wrong, against the burst', () {
    Face face({double blink = 0.1, double sharp = 500}) => Face(0.4, 0.2, 0.2, 0.2, blink, 0.2, sharp);
    final f = flaws([
      ShotScore(1000, 0.01, [face()], 0.0),
      ShotScore(1000, 0.01, [face(blink: 0.8)], 0.0),
      ShotScore(1000, 0.01, [face(sharp: 200)], 0.0),
      ShotScore(1000, 0.01, const [], 0.0),
      ShotScore(1000, 0.12, [face()], 0.11),
      ShotScore(1000, 0.10, [face()], 0.0),
    ]);
    expect(f.containsKey(0), isFalse);
    expect(f[1], ['Eyes closed']);
    expect(f[2], ['Blurry']);
    expect(f[3], ['Face hidden']);
    expect(f[4], ['Blown out']);
    expect(f[5], ['Too dark']);
    // A burst that's all dark: none is "Too dark".
    expect(flaws([const ShotScore(1000, 0.3), const ShotScore(1000, 0.31)]), isEmpty);
  });

  test('symmetry: a mirror image scores 1, a one-sided one low; Symmetrical stands out', () {
    const w = 16, h = 8;
    final mirror = Float64List(w * h), side = Float64List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        mirror[y * w + x] = ((x - 7.5).abs() * 3 + y * x * (w - 1 - x)) % 11;
        side[y * w + x] = x < w / 2 ? (x * 7 + y * 3) % 13 : 0;
      }
    }
    expect(symmetry(mirror, w, h), closeTo(1, 1e-9));
    expect(symmetry(side, w, h), lessThan(symmetricAt));
    final s = standouts([const ShotScore(1000, 0.1, null, 0, 0.6), const ShotScore(1000, 0.1, null, 0, 0.3)]);
    expect(s[0], ['Symmetrical']);
    final j = const ShotScore(1000, 0.1, null, 0.02, 0.6).toJson('x');
    final back = ShotScore.fromJson(j)!;
    expect((back.blown, back.sym), (0.02, 0.6));
    expect(back.dark, closeTo(0.08, 1e-9));
  });
}
