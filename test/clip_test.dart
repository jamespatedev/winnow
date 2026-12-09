// Content search (clip.dart). The tokenizer against Hugging Face's CLIPTokenizer (test/data/clip_tokens.json); the
// models on photos in a folder: flutter test test/clip_test.dart --dart-define CLIP=<dir> with dog_portrait.jpg,
// cat_sleeping.jpg, birthday_cake_candles.jpg, snow_street_winter.jpg, sunset_ocean.jpg (Wikimedia Commons; any
// photos of those will do). Skipped without it.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:winnow/clip.dart';

const dir = String.fromEnvironment('CLIP');

/// RGBA with the short side 224, as the app reads a thumbnail.
Future<(Uint8List, int, int)> decode(String path) async {
  final bytes = File(path).readAsBytesSync();
  final d = await ui.ImageDescriptor.encoded(await ui.ImmutableBuffer.fromUint8List(bytes));
  final s = 224 / (d.width < d.height ? d.width : d.height);
  final codec = await d.instantiateCodec(targetWidth: (d.width * s).round(), targetHeight: (d.height * s).round());
  final img = (await codec.getNextFrame()).image;
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (data!.buffer.asUint8List(), img.width, img.height);
}

void main() {
  test('tokenizer gives the ids Hugging Face does', () {
    final tok = ClipTokenizer(File('assets/models/clip_merges.txt').readAsStringSync());
    final cases = (jsonDecode(File('test/data/clip_tokens.json').readAsStringSync()) as Map).cast<String, List>();
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(tok.encode(key), value.cast<int>(), reason: key);
    }
  });

  test('a stored photo reads back the same', () {
    final v = Float32List(512);
    for (var i = 0; i < 512; i++) {
      v[i] = (i % 7 - 3) / 40;
    }
    final c = Content.of(v, Float32List.fromList([...v, ...List.filled(512, 0.0)]), ['a', 'b']);
    final back = Content.fromJson(jsonDecode(jsonEncode(c.toJson('x'))) as Map<String, Object?>)!;
    expect(back.e, c.e);
    expect(back.score(v), closeTo(c.score(v), 1e-9));
  });

  testWidgets('photos match what they show, and get it as a tag', (t) async {
    await t.runAsync(() async {
      openClipFiles(
        File('assets/models/clip_image.tflite').readAsBytesSync(),
        File('assets/models/clip_text.tflite').readAsBytesSync(),
        File('assets/models/clip_merges.txt').readAsStringSync(),
        [for (final l in File('assets/models/clip_tags.txt').readAsLinesSync()) if (l.trim().isNotEmpty) l.trim()],
      );
      const photos = {
        'dog_portrait.jpg': 'dog',
        'cat_sleeping.jpg': 'cat',
        'birthday_cake_candles.jpg': 'birthday cake',
        'snow_street_winter.jpg': 'snow',
        'sunset_ocean.jpg': 'sunset',
      };
      final watch = Stopwatch()..start();
      final cs = await contentOf([for (final f in photos.keys) await decode('$dir/$f')]);
      // ignore: avoid_print
      print('${photos.length} photos in ${watch.elapsedMilliseconds} ms');
      for (final (i, MapEntry(key: file, value: what)) in photos.entries.indexed) {
        final c = cs[i]!;
        final q = (await queryVector(what))!;
        // ignore: avoid_print
        print('$file: ${c.tags} · "$what" ${c.score(q).toStringAsFixed(1)}');
        // Tagged with it (or near enough: the dog is a puppy), found by it, and not by the others' subjects.
        expect(c.tags.any((t) => t == what || (what == 'dog' && t == 'puppy')), isTrue, reason: '$file ${c.tags}');
        expect(c.matches(q), isTrue, reason: file);
        for (final other in photos.values.where((o) => o != what)) {
          expect(c.matches((await queryVector(other))!), isFalse, reason: '$file vs $other');
        }
      }
    });
  }, skip: dir.isEmpty);
}
