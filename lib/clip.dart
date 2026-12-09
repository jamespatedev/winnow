import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_litert/flutter_litert.dart';

// Content search: find photos by what they show ("beach", "dog on the grass"), and tag them with it, on the device.
// TinyCLIP ViT-8M/16 (Microsoft, MIT; assets/models/TinyCLIP-LICENSE.txt) puts a photo and a piece of text in one
// space: the closer a photo's vector is to the text's, the more the photo shows it. Its image and text encoders run
// with LiteRT (8-bit weights), each giving a unit vector of 512.
//
// Raw closeness isn't comparable from photo to photo, so each is measured against how close the photo is to a fixed
// list of everyday subjects (assets/models/clip_tags.txt): a search matches when the text stands out from that list
// by [Content.matchAt] standard deviations; a photo's tags are the subjects on the list that stand out most.

const _size = 224, _dim = 512, _ctx = 77;
const _start = 49406, _end = 49407;

/// The two encoders' interpreters, by native address so another isolate can use them.
typedef ClipNets = ({int image, int text});

ClipTokenizer? _tok;
List<String> _tagNames = const [];
Future<ClipNets?>? _loading;

Future<Uint8List> _asset(String name) async {
  // The phone app's own asset, or the desktop app's (it uses this package).
  for (final key in ['assets/models/$name', 'packages/winnow/assets/models/$name']) {
    try {
      final d = await rootBundle.load(key);
      return d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes);
    } catch (_) {}
  }
  throw StateError('no $name');
}

/// Loads the encoders, the tokenizer and the tag list once (null when they can't be loaded: no content search).
Future<ClipNets?> clipNets() => _loading ??= () async {
      try {
        Interpreter open(Uint8List b) => Interpreter.fromBuffer(b, options: InterpreterOptions()..threads = 2);
        final image = open(await _asset('clip_image.tflite'));
        final text = open(await _asset('clip_text.tflite'));
        _tok = ClipTokenizer(utf8.decode(await _asset('clip_merges.txt')));
        _tagNames = [
          for (final l in const LineSplitter().convert(utf8.decode(await _asset('clip_tags.txt'))))
            if (l.trim().isNotEmpty) l.trim(),
        ];
        return (image: image.address, text: text.address);
      } catch (_) {
        return null;
      }
    }();

/// The tag list (after [clipNets]).
List<String> get tagNames => _tagNames;

// ---------------------------------------------------------------- tokenizer

/// CLIP's byte-level BPE tokenizer (as OpenAI's simple_tokenizer and Hugging Face's CLIPTokenizer): lowercased,
/// split into words, numbers digit by digit and punctuation runs, each word's UTF-8 bytes merged by rank.
class ClipTokenizer {
  ClipTokenizer(String merges) {
    // GPT-2's bytes_to_unicode: each byte as a printable character, the printable bytes first (that's id order).
    final order = [for (var b = 33; b <= 126; b++) b, for (var b = 161; b <= 172; b++) b, for (var b = 174; b <= 255; b++) b];
    final printable = order.length;
    for (var b = 0; b < 256; b++) {
      if (!order.contains(b)) order.add(b);
    }
    for (final (i, b) in order.indexed) {
      _byteOf[b] = String.fromCharCode(i < printable ? b : 256 + i - printable);
    }
    // Ids: the 256 byte characters, the same with </w>, then one per merge, then start and end.
    final chars = [for (final b in order) _byteOf[b]];
    final vocab = <String>[...chars, for (final c in chars) '$c</w>'];
    var rank = 0;
    for (final line in const LineSplitter().convert(merges)) {
      final sp = line.indexOf(' ');
      if (sp < 0) continue;
      _ranks[line] = rank++;
      vocab.add(line.substring(0, sp) + line.substring(sp + 1));
    }
    for (final (i, v) in vocab.indexed) {
      _ids[v] = i;
    }
  }

  final _byteOf = List.filled(256, '');
  final _ranks = <String, int>{};
  final _ids = <String, int>{};
  final _cache = <String, List<int>>{};

  static final _pat = RegExp(r"'s|'t|'re|'ve|'m|'ll|'d|[\p{L}]+|[\p{N}]|[^\s\p{L}\p{N}]+", unicode: true);

  List<int> _bpe(String word) => _cache[word] ??= () {
        final chars = [for (final b in utf8.encode(word)) _byteOf[b]];
        var parts = [...chars.sublist(0, chars.length - 1), '${chars.last}</w>'];
        while (parts.length > 1) {
          var best = -1, bestRank = 1 << 30;
          for (var i = 0; i < parts.length - 1; i++) {
            final r = _ranks['${parts[i]} ${parts[i + 1]}'];
            if (r != null && r < bestRank) {
              bestRank = r;
              best = i;
            }
          }
          if (best < 0) break;
          final a = parts[best], b = parts[best + 1];
          final next = <String>[];
          for (var i = 0; i < parts.length; i++) {
            if (i < parts.length - 1 && parts[i] == a && parts[i + 1] == b) {
              next.add(a + b);
              i++;
            } else {
              next.add(parts[i]);
            }
          }
          parts = next;
        }
        return [for (final p in parts) _ids[p]!];
      }();

  /// Token ids with the start and end tokens, at most 77.
  List<int> encode(String text) {
    final t = text.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
    final out = [_start];
    for (final m in _pat.allMatches(t)) {
      out.addAll(_bpe(m.group(0)!));
    }
    if (out.length > _ctx - 1) out.length = _ctx - 1;
    return out..add(_end);
  }
}

// ---------------------------------------------------------------- what a photo shows

/// A photo's vector (8-bit, [e] × [scale]), how close it is to the tag list on average ([mu], [sd]) and its [tags].
class Content {
  const Content(this.e, this.scale, this.mu, this.sd, this.tags);
  final Int8List e;
  final double scale, mu, sd;
  final List<String> tags;

  /// A search matches a photo this many standard deviations above its tag average.
  static const matchAt = 2.3;

  /// A tag shows from this far up (a little stricter than a search, so searching a tag finds the photo), at most
  /// [maxTags] of them.
  static const tagAt = 2.6, maxTags = 4;

  /// Bumped when the model, the tag list or the rule changes, so photos are read again.
  static const version = 1;

  /// How far [q] (a text vector) stands out for this photo, in standard deviations.
  double score(Float32List q) {
    var d = 0.0;
    for (var i = 0; i < _dim; i++) {
      d += e[i] * q[i];
    }
    return (d * scale - mu) / sd;
  }

  bool matches(Float32List q) => score(q) >= matchAt;

  Map<String, Object?> toJson(String id) =>
      {'id': id, 'v': version, 'e': base64Encode(e.buffer.asUint8List()), 'k': scale, 'm': mu, 'd': sd, 't': tags};

  static Content? fromJson(Map<String, Object?> j) {
    if (j['v'] != version) return null;
    final e = base64Decode(j['e'] as String);
    if (e.length != _dim) return null;
    return Content(Int8List.view(e.buffer, e.offsetInBytes, _dim), (j['k'] as num).toDouble(), (j['m'] as num).toDouble(),
        (j['d'] as num).toDouble(), [for (final t in j['t'] as List) '$t']);
  }

  /// From a unit vector [v], with the tag vectors [tagVecs] (one after another) and their names.
  static Content of(Float32List v, Float32List tagVecs, List<String> names) {
    final n = names.length;
    final s = Float64List(n);
    var mu = 0.0;
    for (var t = 0; t < n; t++) {
      var d = 0.0;
      for (var i = 0, o = t * _dim; i < _dim; i++, o++) {
        d += v[i] * tagVecs[o];
      }
      s[t] = d;
      mu += d;
    }
    mu /= max(1, n);
    var vr = 0.0;
    for (final d in s) {
      vr += (d - mu) * (d - mu);
    }
    final sd = max(1e-6, sqrt(vr / max(1, n)));
    final order = List.generate(n, (i) => i)..sort((a, b) => s[b].compareTo(s[a]));
    final tags = [for (final t in order.take(maxTags)) if ((s[t] - mu) / sd >= tagAt) names[t]];
    var big = 0.0;
    for (final x in v) {
      big = max(big, x.abs());
    }
    final scale = big == 0 ? 1.0 : big / 127;
    final e = Int8List(_dim);
    for (var i = 0; i < _dim; i++) {
      e[i] = (v[i] / scale).round().clamp(-127, 127);
    }
    return Content(e, scale, mu, sd, tags);
  }
}

// ---------------------------------------------------------------- running the encoders

/// "a photo of …", the way the model was taught.
String _prompt(String s) => 'a photo of ${s.trim()}';

/// One text at a time through the text encoder (its interpreter is shared).
Future<void> _textQueue = Future.value();

Future<List<Float32List>> _texts(ClipNets nets, List<String> texts) {
  final ids = [for (final t in texts) Int32List.fromList(_tok!.encode(_prompt(t)))];
  final run = _textQueue.then((_) => compute(_encodeTexts, (nets.text, ids)));
  _textQueue = run.then((_) {}, onError: (_) {});
  return run;
}

List<Float32List> _encodeTexts((int, List<Int32List>) a) {
  final (addr, all) = a;
  final net = Interpreter.fromAddress(addr);
  return [
    for (final ids in all)
      () {
        final x = Int32List(_ctx)..fillRange(0, _ctx, _end);
        x.setRange(0, ids.length, ids);
        net.getInputTensor(0).data = x.buffer.asUint8List();
        net.invoke();
        return Float32List.fromList(net.getOutputTensor(0).asFloat32View());
      }(),
  ];
}

final _queries = <String, Future<Float32List?>>{};

/// The vector of a search (cached; null when content search can't run).
Future<Float32List?> queryVector(String q) {
  final key = q.trim().toLowerCase();
  if (_queries.length > 200) _queries.clear();
  return _queries[key] ??= () async {
    final nets = await clipNets();
    if (nets == null || key.isEmpty) return null;
    try {
      return (await _texts(nets, [key])).first;
    } catch (_) {
      return null;
    }
  }();
}

Future<Float32List?>? _tagVecs;

/// The tag list's vectors, one after another (worked out once per run, in the background).
Future<Float32List?> tagVectors() => _tagVecs ??= () async {
      final nets = await clipNets();
      if (nets == null || _tagNames.isEmpty) return null;
      try {
        final vs = await _texts(nets, _tagNames);
        final all = Float32List(vs.length * _dim);
        for (final (i, v) in vs.indexed) {
          all.setRange(i * _dim, (i + 1) * _dim, v);
        }
        return all;
      } catch (_) {
        return null;
      }
    }();

/// One photo at a time through the image encoder.
Future<void> _imageQueue = Future.value();

/// What each photo shows, from RGBA pixels (each about 224 px on its short side; null where one couldn't be read).
Future<List<Content?>> contentOf(List<(Uint8List, int, int)?> photos) async {
  final nets = await clipNets();
  final tags = await tagVectors();
  if (nets == null || tags == null) return List.filled(photos.length, null);
  final run = _imageQueue.then((_) => compute(_encodeImages, (nets.image, photos, tags, _tagNames)));
  _imageQueue = run.then((_) {}, onError: (_) {});
  return run;
}

List<Content?> _encodeImages((int, List<(Uint8List, int, int)?>, Float32List, List<String>) a) {
  final (addr, photos, tags, names) = a;
  final net = Interpreter.fromAddress(addr);
  return [
    for (final p in photos)
      () {
        if (p == null) return null;
        try {
          return Content.of(embedPixels(net, p.$1, p.$2, p.$3), tags, names);
        } catch (_) {
          return null;
        }
      }(),
  ];
}

/// The image vector of RGBA [px] ([w]×[h]): its middle square, scaled to 224×224 (bilinear), RGB 0–1.
Float32List embedPixels(Interpreter net, Uint8List px, int w, int h) {
  final side = min(w, h).toDouble(), x0 = (w - side) / 2, y0 = (h - side) / 2, step = side / _size;
  final input = net.getInputTensor(0).asFloat32View();
  var o = 0;
  for (var v = 0; v < _size; v++) {
    final sy = (y0 + (v + 0.5) * step - 0.5).clamp(0.0, h - 1.0);
    final yA = sy.floor(), yB = min(yA + 1, h - 1), fy = sy - yA;
    for (var u = 0; u < _size; u++) {
      final sx = (x0 + (u + 0.5) * step - 0.5).clamp(0.0, w - 1.0);
      final xA = sx.floor(), xB = min(xA + 1, w - 1), fx = sx - xA;
      final a = (yA * w + xA) * 4, b = (yA * w + xB) * 4, c = (yB * w + xA) * 4, d = (yB * w + xB) * 4;
      for (var k = 0; k < 3; k++) {
        final top = px[a + k] + (px[b + k] - px[a + k]) * fx, bot = px[c + k] + (px[d + k] - px[c + k]) * fx;
        input[o++] = (top + (bot - top) * fy) / 255;
      }
    }
  }
  net.invoke();
  return Float32List.fromList(net.getOutputTensor(0).asFloat32View());
}

/// Loads [clipNets] in tests from files (no asset bundle there).
@visibleForTesting
ClipNets openClipFiles(Uint8List image, Uint8List text, String merges, List<String> tags) {
  Interpreter open(Uint8List b) => Interpreter.fromBuffer(b, options: InterpreterOptions()..threads = 2);
  _tok = ClipTokenizer(merges);
  _tagNames = tags;
  final n = (image: open(image).address, text: open(text).address);
  _loading = Future.value(n);
  return n;
}
