import 'dart:io';

import 'package:exif/exif.dart';
import 'package:path/path.dart' as p;

import 'keys.dart' show keyName;
import 'models.dart';

/// What the caption under a photo shows (Settings > Single > Photo info).
const infoChoices = [
  ('date', 'Date'),
  ('time', 'Time'),
  ('camera', 'Camera'),
  ('lens', 'Lens'),
  ('exposure', 'Exposure'),
  ('file', 'File name'),
  ('resolution', 'Resolution'),
  ('size', 'File size'),
  ('folder', 'Folder'),
];

/// The fields on (kept in step with the setting by AppState).
var infoFields = <String>{'date', 'time'};

/// Photo descriptions by photo id (kept in step by AppState), shown with the photo info whatever fields are on.
var photoNotes = <String, String>{};

/// Saves a description (set by AppState, so the full-screen views can edit without it).
Future<void> Function(String id, String text)? saveNote;

/// Star ratings (1–5) and keywords by photo id, and whether each is turned on (Settings > General); kept in step by
/// AppState like [photoNotes].
var photoRatings = <String, int>{};
var photoKeywords = <String, List<String>>{};
var ratingsOn = false, keywordsOn = false;

/// Saves a rating (0 clears it) or a photo's keywords (set by AppState).
Future<void> Function(String id, int stars)? saveRating;

/// Turns photos by quarter turns clockwise; returns a message for the user, or null (AppState.rotate).
Future<String?> Function(List<Item> items, int turns)? rotatePhotos;
Future<void> Function(String id, List<String> keywords)? saveKeywords;

/// The keys bound to an action (Settings > Keyboard; set by AppState), for screens without it.
List<int> Function(String action)? actionKeys;

/// " (E)": the first key bound to [action], for a tooltip; '' off a computer or when it has none.
String keyHint(String action) {
  if (!(Platform.isMacOS || Platform.isWindows || Platform.isLinux)) return '';
  final ks = actionKeys?.call(action) ?? const [];
  return ks.isEmpty ? '' : ' (${keyName(ks.first)})';
}

/// Every keyword in use, most used first, for suggestions.
List<String> knownKeywords() {
  final n = <String, int>{};
  for (final ks in photoKeywords.values) {
    for (final k in ks) {
      n[k] = (n[k] ?? 0) + 1;
    }
  }
  return n.keys.toList()..sort((a, b) => n[b]!.compareTo(n[a]!));
}

/// Content search (clip.dart): each photo's automatic tags by id, and whether it's on (kept in step by AppState).
var photoTags = <String, List<String>>{};
var contentOn = false;

/// Videos playing now (their players): content search's background reading waits while any is.
final videosPlaying = <Object>{};

/// Whether photo [id] shows [query]: null while either isn't read yet (set by AppState).
bool? Function(String id, String query)? showsMatch;

/// Every automatic tag in use, most used first, for suggestions.
List<String> knownTags() {
  final n = <String, int>{};
  for (final ts in photoTags.values) {
    for (final t in ts) {
      n[t] = (n[t] ?? 0) + 1;
    }
  }
  return n.keys.toList()..sort((a, b) => n[b]!.compareTo(n[a]!));
}

/// Whether camera, lens and exposure can be filtered on (on a computer, where scanning reads them; set by AppState).
var shotFieldsOn = false;

/// The cameras or lenses ([field] 'camera' or 'lens') among the photos, most used first (set by AppState).
List<String> Function(String field)? knownShotValues;

/// Whether a photo has a description, or a rating or keywords that are showing.
bool hasDetails(String id) =>
    photoNotes.containsKey(id) ||
    (ratingsOn && photoRatings.containsKey(id)) ||
    (keywordsOn && photoKeywords.containsKey(id)) ||
    (labelsOn && photoLabels.containsKey(id));

/// Color labels, as Lightroom names them (so its default label set shows them as colors), with their colors.
const colorLabels = [
  ('Red', 0xFFF87171),
  ('Yellow', 0xFFFBBF24),
  ('Green', 0xFF4ADE80),
  ('Blue', 0xFF60A5FA),
  ('Purple', 0xFFC084FC),
];

/// Color labels by photo id, whether they're on, and how one is saved (set by AppState; '' clears).
var photoLabels = <String, String>{};
var labelsOn = false;
Future<void> Function(String id, String label)? saveLabel;

int? labelColor(String label) => colorLabels.where((l) => l.$1 == label).firstOrNull?.$2;

/// "★★★" for a rating; '' when unrated.
String stars(int n) => n <= 0 ? '' : '★' * n;

/// What a photo's file says about it: its camera, lens and exposure (from EXIF) and its file size.
class PhotoInfo {
  const PhotoInfo({this.camera, this.lens, this.exposure, this.bytes, this.width, this.height});
  final String? camera;
  /// From EXIF, for files the library didn't give dimensions for.
  final int? width;
  final int? height;
  final String? lens;
  final String? exposure;
  final int? bytes;
}

final _cache = <String, Future<PhotoInfo>>{};

bool get infoNeedsFile => infoFields.any((f) => f == 'camera' || f == 'lens' || f == 'exposure' || f == 'size' || f == 'resolution');

/// Reads a photo's info once (only the start of the file, where EXIF lives).
Future<PhotoInfo> infoFor(Item i) => _cache[i.id] ??= _read(i);

Future<PhotoInfo> _read(Item i) async {
  try {
    final File? f = i.path != null ? File(i.path!) : await i.entity?.originFile;
    if (f == null) return const PhotoInfo();
    final bytes = await f.length();
    if (i.isVideo) return PhotoInfo(bytes: bytes);
    final t = await readExifFromFile(f, details: false);
    String? s(String k) {
      final v = t[k]?.printable.trim();
      return v == null || v.isEmpty || v == '0' ? null : v;
    }

    double? n(String k) {
      final v = s(k);
      if (v == null) return null;
      final p = v.split('/');
      return p.length == 2 ? (double.tryParse(p[0]) ?? 0) / (double.tryParse(p[1]) ?? 1) : double.tryParse(v);
    }

    final camera = cameraName(s('Image Make'), s('Image Model'));
    final f2 = n('EXIF FNumber'), t2 = n('EXIF ExposureTime'), iso = s('EXIF ISOSpeedRatings'), mm = n('EXIF FocalLength');
    final shutter = t2 == null || t2 <= 0 ? null : (t2 >= 1 ? '${t2.toStringAsFixed(t2 < 10 ? 1 : 0)}s' : '1/${(1 / t2).round()}s');
    final exposure = [
      if (f2 != null && f2 > 0) 'ƒ/${f2.toStringAsFixed(f2 < 10 ? 1 : 0).replaceFirst(RegExp(r'\.0$'), '')}',
      ?shutter,
      if (iso != null) 'ISO $iso',
      if (mm != null && mm > 0) '${mm.round()}mm',
    ].join(' · ');
    final w = n('EXIF ExifImageWidth') ?? n('Image ImageWidth'), h = n('EXIF ExifImageLength') ?? n('Image ImageLength');
    return PhotoInfo(
        camera: camera,
        lens: s('EXIF LensModel'),
        exposure: exposure.isEmpty ? null : exposure,
        bytes: bytes,
        width: w?.round(),
        height: h?.round());
  } catch (_) {
    return const PhotoInfo();
  }
}

/// "4032×3024 · 12 MP" (megapixels for photos only).
String _resolution(Item i, PhotoInfo? info) {
  final w = i.width > 0 ? i.width : (info?.width ?? 0), h = i.width > 0 ? i.height : (info?.height ?? 0);
  if (w <= 0 || h <= 0) return '';
  final mp = w * h / 1e6;
  return i.isVideo ? '$w×$h' : '$w×$h · ${mp >= 10 ? mp.round() : mp.toStringAsFixed(1)} MP';
}

String _size(int b) => b >= 1 << 20 ? '${(b / (1 << 20)).toStringAsFixed(1)} MB' : '${(b / 1024).round()} KB';

/// The caption's two lines: when (date · time), then what (camera, lens, exposure, file, resolution, size, folder).
(String, String) captionLines(Item i, PhotoInfo? info, {required String day, required String time}) {
  final when = [if (infoFields.contains('date')) day, if (infoFields.contains('time')) time].join(' · ');
  final what = [
    if (infoFields.contains('camera') && info?.camera != null) info!.camera!,
    if (infoFields.contains('lens') && info?.lens != null) info!.lens!,
    if (infoFields.contains('exposure') && info?.exposure != null) info!.exposure!,
    // With the files that came with it: "IMG_1234.JPG + CR2, XMP".
    if (infoFields.contains('file'))
      i.extras.isEmpty ? i.name : '${i.name} + ${i.extras.map((f) => p.extension(f).substring(1).toUpperCase()).join(', ')}',
    if (infoFields.contains('resolution')) _resolution(i, info),
    if (infoFields.contains('size') && info?.bytes != null) _size(info!.bytes!),
    if (infoFields.contains('folder') && i.bucket.isNotEmpty) i.bucket,
  ].where((x) => x.isNotEmpty).join(' · ');
  return (when, what);
}
