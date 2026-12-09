import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_litert/flutter_litert.dart';

// Faces for best shot: are the eyes open, is anyone smiling, is the face sharp. Three small MediaPipe models
// (Apache-2.0, in assets/models), run on the device with LiteRT, the same way MediaPipe's Face Landmarker runs them:
// - BlazeFace full range (192×192): where the faces are, with eye keypoints to level each one.
// - Face landmarks (256×256 crop of one face, levelled and 1.5× its box): 478 points.
// - Blendshapes (146 of those points): 52 expression scores, of which eyeBlinkLeft/Right and mouthSmileLeft/Right.
// Pre- and post-processing follow MediaPipe's face_detector_graph, face_landmarks_detector_graph and
// face_blendshapes_graph, and are checked against its expected output for its test portrait (test/faces_test.dart).

/// One face in a photo: [x], [y], [w], [h] its box (0–1 of the photo), [blink] how closed the more closed eye is
/// (0 open, 1 shut), [smile] 0–1, [sharp] edge strength around the eyes (Sobel, as ShotScore.sharp).
class Face {
  const Face(this.x, this.y, this.w, this.h, this.blink, this.smile, this.sharp);
  final double x, y, w, h, blink, smile, sharp;

  /// Over this, an eye counts as closed (open eyes score about 0–0.35, shut ones 0.6 and up).
  static const closedAt = 0.5;
  bool get eyesClosed => blink >= closedAt;

  List<double> toJson() => [for (final v in [x, y, w, h, blink, smile, sharp]) double.parse(v.toStringAsFixed(4))];
  static Face fromJson(List<Object?> j) {
    final v = [for (final e in j) (e as num).toDouble()];
    return Face(v[0], v[1], v[2], v[3], v[4], v[5], v[6]);
  }

  @override
  String toString() => 'Face(${x.toStringAsFixed(2)},${y.toStringAsFixed(2)} ${w.toStringAsFixed(2)}×'
      '${h.toStringAsFixed(2)} blink ${blink.toStringAsFixed(2)} smile ${smile.toStringAsFixed(2)})';
}

/// The three models' interpreters, by native address so another isolate can use them ([findFaces] runs in one).
typedef FaceNets = ({int detector, int mesh, int shapes});

FaceNets? _nets;
Future<FaceNets?>? _loading;

/// Loads the models once (null when LiteRT or the models can't be loaded: best shot then goes without faces).
Future<FaceNets?> faceNets() => _loading ??= () async {
      try {
        Future<Uint8List> read(String name) async {
          // The phone app's own asset, or the desktop app's (it uses this package).
          for (final key in ['assets/models/$name.tflite', 'packages/winnow/assets/models/$name.tflite']) {
            try {
              final d = await rootBundle.load(key);
              return d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes);
            } catch (_) {}
          }
          throw StateError('no $name model');
        }

        Interpreter open(Uint8List b) => Interpreter.fromBuffer(b, options: InterpreterOptions()..threads = 2);
        final det = open(await read('face_detector'));
        final mesh = open(await read('face_landmarks_detector'));
        final shapes = open(await read('face_blendshapes'));
        return _nets = (detector: det.address, mesh: mesh.address, shapes: shapes.address);
      } catch (_) {
        return null;
      }
    }();

/// The loaded models, if [faceNets] has finished loading them.
FaceNets? get loadedFaceNets => _nets;

const _detSize = 192, _meshSize = 256;

/// SSD anchors of BlazeFace full range: one per cell of a 48×48 grid (stride 4), fixed size.
final _anchors = [
  for (var y = 0; y < 48; y++)
    for (var x = 0; x < 48; x++) ((x + 0.5) / 48, (y + 0.5) / 48),
];

/// Landmarks the blendshapes model takes, in its order (face_blendshapes_graph.cc kLandmarksSubsetIdxs).
const _shapePoints = [
  0, 1, 4, 5, 6, 7, 8, 10, 13, 14, 17, 21, 33, 37, 39, 40, 46, 52, 53, 54, 55, 58, 61, 63, 65, 66, 67, 70, 78, 80, //
  81, 82, 84, 87, 88, 91, 93, 95, 103, 105, 107, 109, 127, 132, 133, 136, 144, 145, 146, 148, 149, 150, 152, 153, //
  154, 155, 157, 158, 159, 160, 161, 162, 163, 168, 172, 173, 176, 178, 181, 185, 191, 195, 197, 234, 246, 249, 251,
  263, 267, 269, 270, 276, 282, 283, 284, 285, 288, 291, 293, 295, 296, 297, 300, 308, 310, 311, 312, 314, 317, 318,
  321, 323, 324, 332, 334, 336, 338, 356, 361, 362, 365, 373, 374, 375, 377, 378, 379, 380, 381, 382, 384, 385, 386,
  387, 388, 389, 390, 397, 398, 400, 402, 405, 409, 415, 454, 466, 468, 469, 470, 471, 472, 473, 474, 475, 476, 477,
];

/// Points around both eyes (upper and lower lids, corners), for the face's sharpness.
const _eyePoints = [33, 133, 159, 145, 158, 153, 160, 144, 263, 362, 386, 374, 385, 380, 387, 373];

/// A detection: centre, size (0–1 of the photo), the two eye keypoints, score.
typedef _Det = ({double cx, double cy, double w, double h, double rx, double ry, double lx, double ly, double score});

/// RGB at (x, y) (pixel centres at +0.5), bilinear, 0–255; [outside] past the edges.
double _sample(Uint8List px, int w, int h, double x, double y, int c, double outside) {
  x -= 0.5;
  y -= 0.5;
  if (x < -1 || y < -1 || x > w || y > h) return outside;
  final x0 = x.floor(), y0 = y.floor();
  final fx = x - x0, fy = y - y0;
  double at(int xi, int yi) => px[((yi.clamp(0, h - 1)) * w + xi.clamp(0, w - 1)) * 4 + c].toDouble();
  final top = at(x0, y0) * (1 - fx) + at(x0 + 1, y0) * fx;
  final bottom = at(x0, y0 + 1) * (1 - fx) + at(x0 + 1, y0 + 1) * fx;
  return top * (1 - fy) + bottom * fy;
}

double _sigmoid(double v) => 1 / (1 + exp(-v.clamp(-100.0, 100.0)));

/// Faces in RGBA [px] of [w]×[h], with [lum] its brightness (for sharpness). Runs the models synchronously: call
/// it in a background isolate (and one at a time: the interpreters are shared).
List<Face> findFaces(FaceNets nets, Uint8List px, int w, int h, Uint8List lum) {
  final det = Interpreter.fromAddress(nets.detector);
  final mesh = Interpreter.fromAddress(nets.mesh);
  final shapes = Interpreter.fromAddress(nets.shapes);

  // 1. Detect, on the photo letterboxed into 192×192, scaled to -1…1 (black padding).
  final s = _detSize / max(w, h);
  final cw = w * s, ch = h * s, padX = (_detSize - cw) / 2, padY = (_detSize - ch) / 2;
  final input = det.getInputTensor(0).asFloat32View();
  for (var v = 0, o = 0; v < _detSize; v++) {
    for (var u = 0; u < _detSize; u++) {
      final sx = (u + 0.5 - padX) / s, sy = (v + 0.5 - padY) / s;
      for (var c = 0; c < 3; c++) {
        input[o++] = _sample(px, w, h, sx, sy, c, 0) / 127.5 - 1;
      }
    }
  }
  det.invoke();
  final boxes = Float32List.fromList(det.getOutputTensor(0).asFloat32View());
  final scores = Float32List.fromList(det.getOutputTensor(1).asFloat32View());
  final found = <_Det>[];
  for (var i = 0; i < _anchors.length; i++) {
    final score = _sigmoid(scores[i]);
    if (score < 0.5) continue;
    final (ax, ay) = _anchors[i];
    final r = i * 16;
    // Letterboxed 0–1 → photo 0–1.
    double fx(double v) => (v * _detSize - padX) / cw;
    double fy(double v) => (v * _detSize - padY) / ch;
    found.add((
      cx: fx(boxes[r] / _detSize + ax),
      cy: fy(boxes[r + 1] / _detSize + ay),
      w: boxes[r + 2] / cw,
      h: boxes[r + 3] / ch,
      rx: fx(boxes[r + 4] / _detSize + ax),
      ry: fy(boxes[r + 5] / _detSize + ay),
      lx: fx(boxes[r + 6] / _detSize + ax),
      ly: fy(boxes[r + 7] / _detSize + ay),
      score: score,
    ));
  }
  final faces = <Face>[];
  // The biggest few (a crowd in the background shouldn't decide anything).
  final dets = _suppress(found)..sort((a, b) => (b.w * b.h).compareTo(a.w * a.h));
  for (final d in dets.take(8)) {
    // 2. Landmarks, on a 256×256 crop levelled by the eye line, 1.5× the box (MediaPipe: scale 1.5, square).
    final cx = d.cx * w, cy = d.cy * h;
    final side = 1.5 * max(d.w * w, d.h * h);
    final angle = -atan2(-(d.ly - d.ry) * h, (d.lx - d.rx) * w);
    final cs = cos(angle), sn = sin(angle);
    (double, double) toPhoto(double u, double v) {
      final lx = (u / _meshSize - 0.5) * side, ly = (v / _meshSize - 0.5) * side;
      return (cx + lx * cs - ly * sn, cy + lx * sn + ly * cs);
    }

    final crop = mesh.getInputTensor(0).asFloat32View();
    for (var v = 0, o = 0; v < _meshSize; v++) {
      for (var u = 0; u < _meshSize; u++) {
        final (sx, sy) = toPhoto(u + 0.5, v + 0.5);
        for (var c = 0; c < 3; c++) {
          crop[o++] = _sample(px, w, h, sx, sy, c, 0) / 255;
        }
      }
    }
    mesh.invoke();
    final pts = Float32List.fromList(mesh.getOutputTensor(0).asFloat32View());
    final presence = _sigmoid(mesh.getOutputTensor(1).asFloat32View()[0]);
    if (presence < 0.5) continue;
    final xs = Float64List(478), ys = Float64List(478);
    for (var k = 0; k < 478; k++) {
      final (x, y) = toPhoto(pts[k * 3], pts[k * 3 + 1]);
      xs[k] = x;
      ys[k] = y;
    }

    // 3. Blendshapes, from 146 of the points in photo pixels.
    final sIn = shapes.getInputTensor(0).asFloat32View();
    for (final (n, k) in _shapePoints.indexed) {
      sIn[n * 2] = xs[k];
      sIn[n * 2 + 1] = ys[k];
    }
    shapes.invoke();
    final b = shapes.getOutputTensor(0).asFloat32View();
    final blink = max(b[9], b[10]).toDouble(), smile = ((b[44] + b[45]) / 2).toDouble();

    // 4. Sharpness around the eyes: the box of the lid points, half as tall again.
    var x0 = double.infinity, x1 = -double.infinity, y0 = double.infinity, y1 = -double.infinity;
    for (final k in _eyePoints) {
      x0 = min(x0, xs[k]);
      x1 = max(x1, xs[k]);
      y0 = min(y0, ys[k]);
      y1 = max(y1, ys[k]);
    }
    final pad = (y1 - y0) * 0.5 + 2;
    final sharp = _edges(lum, w, h, (x0 - pad).floor(), (y0 - pad).floor(), (x1 + pad).ceil(), (y1 + pad).ceil());

    faces.add(Face(d.cx - d.w / 2, d.cy - d.h / 2, d.w, d.h, blink, smile, sharp));
  }
  return faces;
}

/// Mean Sobel energy (gx² + gy²) of brightness [lum] ([w]×[h]) within x0…x1, y0…y1.
double _edges(Uint8List lum, int w, int h, int x0, int y0, int x1, int y1) {
  x0 = max(x0, 1);
  y0 = max(y0, 1);
  x1 = min(x1, w - 2);
  y1 = min(y1, h - 2);
  var sum = 0.0, n = 0;
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      final o = y * w + x;
      final gx = lum[o - w + 1] + 2 * lum[o + 1] + lum[o + w + 1] - lum[o - w - 1] - 2 * lum[o - 1] - lum[o + w - 1];
      final gy = lum[o + w - 1] + 2 * lum[o + w] + lum[o + w + 1] - lum[o - w - 1] - 2 * lum[o - w] - lum[o - w + 1];
      sum += (gx * gx + gy * gy).toDouble();
      n++;
    }
  }
  return n == 0 ? 0 : sum / n;
}

/// MediaPipe's weighted non-max suppression (overlap over 0.3: one face, its box the score-weighted mean).
List<_Det> _suppress(List<_Det> dets) {
  final left = [...dets]..sort((a, b) => b.score.compareTo(a.score));
  final out = <_Det>[];
  double iou(_Det a, _Det b) {
    final ix = max(0.0, min(a.cx + a.w / 2, b.cx + b.w / 2) - max(a.cx - a.w / 2, b.cx - b.w / 2));
    final iy = max(0.0, min(a.cy + a.h / 2, b.cy + b.h / 2) - max(a.cy - a.h / 2, b.cy - b.h / 2));
    final i = ix * iy, u = a.w * a.h + b.w * b.h - i;
    return u <= 0 ? 0 : i / u;
  }

  while (left.isNotEmpty) {
    final top = left.first;
    final same = left.where((d) => iou(top, d) > 0.3).toList();
    left.removeWhere(same.contains);
    final t = same.fold(0.0, (a, d) => a + d.score);
    double avg(double Function(_Det) f) => same.fold(0.0, (a, d) => a + f(d) * d.score) / t;
    out.add((
      cx: avg((d) => d.cx), cy: avg((d) => d.cy), w: avg((d) => d.w), h: avg((d) => d.h), //
      rx: avg((d) => d.rx), ry: avg((d) => d.ry), lx: avg((d) => d.lx), ly: avg((d) => d.ly), score: top.score,
    ));
  }
  return out;
}
