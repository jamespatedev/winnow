import 'package:flutter_test/flutter_test.dart';
import 'package:winnow/filter.dart';
import 'package:winnow/info.dart';
import 'package:winnow/models.dart';

Item photo(String path, {int w = 4000, int h = 3000, DateTime? at, List<String> extras = const []}) =>
    Item.file(path, taken: (at ?? DateTime(2026, 7, 12, 10)).millisecondsSinceEpoch, bucket: 'Camera', width: w, height: h, extras: extras);

void main() {
  final a = photo('/x/IMG_1.JPG', extras: ['/x/IMG_1.CR2']);
  final b = photo('/x/IMG_2.JPG', w: 3000, h: 4000, at: DateTime(2026, 7, 14, 9));
  final v = Item.file('/x/clip.mp4', taken: DateTime(2026, 7, 12).millisecondsSinceEpoch, bucket: 'Camera', duration: 45);
  setUp(() {
    photoNotes = {a.id: 'First walk in the park'};
    photoRatings = {a.id: 4, b.id: 2};
    photoKeywords = {a.id: ['dog', 'Park']};
    photoLabels = {b.id: 'Red'};
  });

  bool m(FilterRule r, Item i) => r.matches(i, album: (i) => i == a ? '2026-07 Hawaii' : '');

  test('text rules', () {
    expect(m(FilterRule('description', 'contains', 'walk'), a), isTrue);
    expect(m(FilterRule('description', 'empty'), b), isTrue);
    expect(m(FilterRule('text', 'contains', 'hawaii'), a), isTrue);
    expect(m(FilterRule('name', 'starts', 'img_2'), b), isTrue);
    expect(m(FilterRule('album', 'not', 'hawaii'), b), isTrue);
  });

  test('keywords, choices, numbers and dates', () {
    expect(m(FilterRule('keyword', 'has', 'park'), a), isTrue);
    expect(m(FilterRule('keyword', 'none'), b), isTrue);
    expect(m(FilterRule('type', 'is', 'video'), v), isTrue);
    expect(m(FilterRule('label', 'is', ''), a), isTrue);
    expect(m(FilterRule('raw', 'is', 'yes'), a), isTrue);
    expect(m(FilterRule('shape', 'is', 'portrait'), b), isTrue);
    expect(m(FilterRule('rating', 'min', '4'), a), isTrue);
    expect(m(FilterRule('rating', 'min', '4'), b), isFalse);
    expect(m(FilterRule('rating', 'eq', '0'), v), isTrue);
    expect(m(FilterRule('mp', 'between', '10', '13'), a), isTrue);
    expect(m(FilterRule('length', 'min', '30'), v), isTrue);
    final day = DateTime(2026, 7, 12).millisecondsSinceEpoch.toString();
    expect(m(FilterRule('date', 'on', day), a), isTrue);
    expect(m(FilterRule('date', 'after', day), b), isTrue);
    expect(m(FilterRule('date', 'before', day), a), isFalse);
  });

  test('all or any, and unfinished rules are left out', () {
    final f = PhotoFilter(rules: [FilterRule('rating', 'min', '4'), FilterRule('label', 'is', 'Red'), FilterRule('description', 'contains')]);
    expect(f.count, 2);
    expect(f.matches(a), isFalse);
    expect(f.matching(any: true).matches(a), isTrue);
    expect(f.matching(any: true).matches(b), isTrue);
    expect(f.matching(any: true).matches(v), isFalse);
    expect(const PhotoFilter().matches(v), isTrue);
  });

  test('camera, lens and exposure', () {
    final r5 = Item.file('/x/IMG_3.JPG',
        taken: 0,
        bucket: 'Camera',
        shot: Shot.fromRow({'make': 'Canon', 'model': 'Canon EOS R5', 'lens': 'RF50mm F1.8 STM', 'iso': 3200, 'fn': 1.8, 'exp': 1 / 250, 'fl': 50.0}));
    expect(r5.shot!.camera, 'Canon EOS R5');
    expect(Shot.fromRow({'make': 'SONY', 'model': 'ILCE-7M3'})!.camera, 'SONY ILCE-7M3');
    expect(Shot.fromRow({'size': 1}), isNull);
    expect(m(FilterRule('camera', 'contains', 'eos r5'), r5), isTrue);
    expect(m(FilterRule('lens', 'starts', 'rf50'), r5), isTrue);
    expect(m(FilterRule('text', 'contains', 'rf50mm'), r5), isTrue);
    expect(m(FilterRule('iso', 'min', '1600'), r5), isTrue);
    expect(m(FilterRule('iso', 'max', '800'), r5), isFalse);
    expect(m(FilterRule('aperture', 'max', '2.8'), r5), isTrue);
    expect(m(FilterRule('aperture', 'eq', '1.8'), r5), isTrue);
    expect(m(FilterRule('shutter', 'eq', '1/250'), r5), isTrue);
    expect(m(FilterRule('shutter', 'max', '1/500'), r5), isFalse);
    expect(m(FilterRule('shutter', 'between', '1/1000', '1/60'), r5), isTrue);
    expect(m(FilterRule('focal', 'eq', '50'), r5), isTrue);
    // Unknown: no match either way.
    expect(m(FilterRule('iso', 'min', '100'), a), isFalse);
    expect(m(FilterRule('camera', 'empty'), a), isTrue);
    expect(parseNumber(' 1/250 '), closeTo(0.004, 1e-9));
    expect(parseNumber('2,8'), 2.8);
    expect(parseNumber('1/0'), isNull);
  });

  test('content search: Shows, and tags in Any text', () {
    photoTags = {b.id: ['beach', 'sunset']};
    showsMatch = (id, q) => id == a.id ? null : q == 'ocean';
    contentOn = false;
    expect(m(FilterRule('text', 'contains', 'beach'), b), isFalse);
    contentOn = true;
    expect(m(FilterRule('text', 'contains', 'beach'), b), isTrue);
    expect(m(FilterRule('shows', 'has', 'ocean'), b), isTrue);
    expect(m(FilterRule('shows', 'lacks', 'ocean'), b), isFalse);
    expect(m(FilterRule('shows', 'lacks', 'dog'), b), isTrue);
    // Not read yet: neither way.
    expect(m(FilterRule('shows', 'has', 'ocean'), a), isFalse);
    expect(m(FilterRule('shows', 'lacks', 'ocean'), a), isFalse);
    expect(FilterRule('shows', 'has', 'ocean').describe(), 'Content shows ocean');
    contentOn = false;
    showsMatch = null;
  });
}
