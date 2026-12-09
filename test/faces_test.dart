// Faces (best shot phase 2) against MediaPipe's own expected output for its test portrait, and on any photos in a
// folder. Needs the photos: flutter test test/faces_test.dart --dart-define FACES=<dir with portrait.jpg>
// (https://storage.googleapis.com/mediapipe-assets/portrait.jpg). Skipped without it.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_litert/flutter_litert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:winnow/faces.dart';

const dir = String.fromEnvironment('FACES');

Future<(Uint8List, int, int)> decode(String path, {int size = 1024}) async {
  final codec = await ui.instantiateImageCodec(File(path).readAsBytesSync());
  final frame = await codec.getNextFrame();
  var img = frame.image;
  final big = img.width > img.height ? img.width : img.height;
  if (big > size) {
    final c2 = await ui.instantiateImageCodec(File(path).readAsBytesSync(),
        targetWidth: (img.width * size / big).round(), targetHeight: (img.height * size / big).round());
    img = (await c2.getNextFrame()).image;
  }
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (data!.buffer.asUint8List(), img.width, img.height);
}

Uint8List lumOf(Uint8List px) {
  final lum = Uint8List(px.length ~/ 4);
  for (var i = 0, j = 0; j < lum.length; i += 4, j++) {
    lum[j] = (px[i] * 54 + px[i + 1] * 183 + px[i + 2] * 19) >> 8;
  }
  return lum;
}

FaceNets nets() {
  Interpreter open(String n) => Interpreter.fromFile(File('assets/models/$n.tflite'));
  return (detector: open('face_detector').address, mesh: open('face_landmarks_detector').address, shapes: open('face_blendshapes').address);
}

void main() {
  testWidgets('MediaPipe portrait: box, blink and smile as MediaPipe has them', (t) async {
    await t.runAsync(() async {
      final (px, w, h) = await decode('$dir/portrait.jpg');
      final faces = findFaces(nets(), px, w, h, lumOf(px));
      // ignore: avoid_print
      print('$w×$h $faces');
      expect(faces.length, 1);
      final f = faces.single;
      // Expected (portrait_expected_full_range_detection.pbtxt): xmin 293, ymin 112, 229×229 px of 820×1024.
      expect(f.x * w, closeTo(293, 8));
      expect(f.y * h, closeTo(112, 8));
      expect(f.w * w, closeTo(229, 10));
      // Expected blendshapes: eyeBlink 0.26 / 0.30, mouthSmile 0.93 / 0.91.
      expect(f.blink, closeTo(0.30, 0.08));
      expect(f.smile, closeTo(0.92, 0.06));
      expect(f.eyesClosed, isFalse);
    });
  }, skip: dir.isEmpty);

  testWidgets('every photo in the folder', (t) async {
    await t.runAsync(() async {
      final n = nets();
      for (final f in Directory(dir).listSync().whereType<File>().where((f) => RegExp(r'\.(jpe?g|png)$', caseSensitive: false).hasMatch(f.path))) {
        final (px, w, h) = await decode(f.path);
        final sw = Stopwatch()..start();
        final faces = findFaces(n, px, w, h, lumOf(px));
        // ignore: avoid_print
        print('${f.uri.pathSegments.last} $w×$h ${sw.elapsedMilliseconds} ms $faces');
      }
    });
  }, skip: dir.isEmpty);
}
