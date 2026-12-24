import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:photo_manager/photo_manager.dart';

/// A photo or video: on the phone (a photo_manager [entity]) or, on a computer, a file at [path].
class Item {
  Item(AssetEntity this.entity, this.taken, this.bucket)
      : path = null,
        shot = null,
        extras = const [],
        width = entity.orientatedWidth,
        height = entity.orientatedHeight,
        duration = entity.duration;

  Item.file(String this.path,
      {required this.taken,
      required this.bucket,
      this.width = 0,
      this.height = 0,
      this.duration = 0,
      this.extras = const [],
      this.shot})
      : entity = null;

  /// A file the same photo came with, as its own item (sync uploads it beside this one).
  Item.extra(Item of, String this.path)
      : entity = null,
        taken = of.taken,
        bucket = of.bucket,
        width = 0,
        height = 0,
        duration = 0,
        shot = null,
        extras = const [];

  final AssetEntity? entity;

  /// What the camera recorded (on a computer, read while scanning); null when unknown.
  final Shot? shot;
  final String? path;

  /// When it was taken, epoch ms (see media.dart and folders.dart for the fallbacks).
  final int taken;

  /// Folder it lives in ("Camera", "WhatsApp Images", ...); '' when unknown.
  final String bucket;

  /// Size as displayed (0 when unknown); a video's length in seconds.
  final int width, height, duration;

  /// On a computer: the photo's other files, kept, deleted and moved with it (its RAW beside the JPEG, .xmp
  /// sidecars). Shown as one photo.
  final List<String> extras;

  String get id => entity?.id ?? path!;
  bool get isVideo => entity != null ? entity!.type == AssetType.video : isVideoPath(path!);
  String get name => entity != null ? entity!.title ?? '$id${isVideo ? '.mp4' : '.jpg'}' : p.basename(path!);

  String? get mimeType => entity != null ? entity!.mimeType : mimeFor(path!);

  /// The original file, for upload. On the phone a cached copy ([clearFileCache] drops them).
  Future<File?> file() async => entity != null ? entity!.originFile : File(path!);

  /// The file to play a video from.
  Future<File?> playable() async => entity != null ? entity!.file : File(path!);

  /// Shapes learnt from decoded thumbnails, by id: Android sometimes reports a video's size unrotated (or not at all).
  static final seenAspect = <String, double>{};

  /// Quarter turns this item was rotated by since it was read (its size was read before that).
  int _turns = 0;

  /// Records a rotation, so its shape is swapped until the photo is read again.
  void turn(int turns) {
    _turns += turns;
    seenAspect.remove(id);
  }

  /// Width and height as shown now (after any rotation).
  int get shownWidth => _turns.isOdd ? height : width;
  int get shownHeight => _turns.isOdd ? width : height;

  /// Display aspect (width / height), clamped so panoramas and odd sizes stay usable in a grid.
  double get aspect {
    final seen = seenAspect[id];
    if (seen != null) return seen;
    if (width <= 0 || height <= 0) return 3 / 4;
    return (shownWidth / shownHeight).clamp(0.4, 2.5);
  }
}

/// Drops the copies [Item.file] made on the phone.
void clearFileCache() {
  if (Platform.isAndroid || Platform.isIOS) PhotoManager.clearFileCache();
}

/// A photo's camera, lens and exposure, from its EXIF.
class Shot {
  const Shot({this.camera, this.lens, this.iso, this.aperture, this.exposure, this.focal});

  final String? camera, lens;
  final int? iso;

  /// f-number (2.8), exposure time in seconds (0.004), focal length in mm.
  final double? aperture, exposure, focal;

  bool get isEmpty => camera == null && lens == null && iso == null && aperture == null && exposure == null && focal == null;

  /// From the keys folders.dart caches: make, model, lens, iso, fn, exp, fl.
  static Shot? fromRow(Map<String, Object?> r) {
    String? s(String k) {
      final v = (r[k] as String?)?.trim();
      return v == null || v.isEmpty ? null : v;
    }

    double? d(String k) {
      final v = (r[k] as num?)?.toDouble();
      return v == null || v <= 0 ? null : v;
    }

    final shot = Shot(
      camera: cameraName(s('make'), s('model')),
      lens: s('lens'),
      iso: d('iso')?.round(),
      aperture: d('fn'),
      exposure: d('exp'),
      focal: d('fl'),
    );
    return shot.isEmpty ? null : shot;
  }
}

/// "Canon" + "Canon EOS R6" reads better as "Canon EOS R6"; "SONY" + "ILCE-7M3" stays both.
String? cameraName(String? make, String? model) {
  if (model == null || model.isEmpty) return make == null || make.isEmpty ? null : make;
  if (make == null || make.isEmpty || model.toLowerCase().startsWith(make.split(' ').first.toLowerCase())) return model;
  return '$make $model';
}

const imageTypes = {'jpg', 'jpeg', 'png', 'heic', 'heif', 'webp', 'gif', 'tif', 'tiff', 'avif', ...rawTypes};
const rawTypes = {'dng', 'cr2', 'cr3', 'nef', 'arw', 'raf', 'orf', 'rw2'};
const videoTypes = {'mp4', 'mov', 'm4v', '3gp', 'avi', 'mkv', 'mts', 'm2ts', 'webm'};

String _ext(String path) => p.extension(path).replaceFirst('.', '').toLowerCase();

bool isVideoPath(String path) => videoTypes.contains(_ext(path));

bool isRawPath(String path) => rawTypes.contains(_ext(path));

bool isSidecarPath(String path) => _ext(path) == 'xmp';

/// Photos that are one shot in several files, by name in the same folder: IMG_1234.JPG with IMG_1234.CR2 and
/// IMG_1234.xmp (or IMG_1234.CR2.xmp). Each photo maps to its other files; the one shown is the JPEG (or HEIC...),
/// else the RAW. Videos stay on their own (a Live Photo's video is worth seeing).
Map<String, List<String>> groupSiblings(Iterable<String> media, Iterable<String> sidecars) {
  String key(String f) {
    var stem = p.basenameWithoutExtension(f);
    if (isSidecarPath(f) && rawTypes.contains(_ext(stem))) stem = p.basenameWithoutExtension(stem);
    return p.join(p.dirname(f), stem.toLowerCase());
  }

  final byKey = <String, List<String>>{};
  final out = <String, List<String>>{};
  for (final f in media) {
    if (isVideoPath(f)) {
      out[f] = [];
    } else {
      byKey.putIfAbsent(key(f), () => []).add(f);
    }
  }
  final side = <String, List<String>>{};
  for (final f in sidecars) {
    side.putIfAbsent(key(f), () => []).add(f);
  }
  for (final e in byKey.entries) {
    final files = e.value..sort();
    final shown = files.where((f) => !isRawPath(f)).toList();
    if (shown.length > 1) {
      // Two different non-RAW photos with one name (a.jpg, a.png): not one shot, so each stays a photo.
      for (final f in files) {
        out[f] = [];
      }
      continue;
    }
    final main = shown.firstOrNull ?? files.first;
    out[main] = [...files.where((f) => f != main), ...?side[e.key]];
  }
  return out;
}

bool isMediaPath(String path) => imageTypes.contains(_ext(path)) || videoTypes.contains(_ext(path));

String? mimeFor(String path) => switch (_ext(path)) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'heic' => 'image/heic',
      'heif' => 'image/heif',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      'tif' || 'tiff' => 'image/tiff',
      'avif' => 'image/avif',
      'dng' => 'image/x-adobe-dng',
      'cr2' => 'image/x-canon-cr2',
      'cr3' => 'image/x-canon-cr3',
      'nef' => 'image/x-nikon-nef',
      'arw' => 'image/x-sony-arw',
      'raf' => 'image/x-fuji-raf',
      'orf' => 'image/x-olympus-orf',
      'rw2' => 'image/x-panasonic-rw2',
      'xmp' => 'application/rdf+xml',
      'mp4' || 'm4v' => 'video/mp4',
      'mov' => 'video/quicktime',
      '3gp' => 'video/3gpp',
      'avi' => 'video/x-msvideo',
      'mkv' => 'video/x-matroska',
      'webm' => 'video/webm',
      'mts' || 'm2ts' => 'video/mp2t',
      _ => null,
    };

enum Decision { keep, pendingTrash, trash }

class DecisionRecord {
  DecisionRecord({required this.id, required this.decision, required this.decidedAt, this.albumId, this.name, this.taken});

  final String id;
  final Decision decision;
  final int decidedAt;

  /// Album a kept photo was filed into.
  final String? albumId;

  /// The photo's file name and when it was taken: a new phone (or a restored backup) gives every photo a new [id],
  /// and these find it again.
  final String? name;
  final int? taken;

  DecisionRecord withId(String id) =>
      DecisionRecord(id: id, decision: decision, decidedAt: decidedAt, albumId: albumId, name: name, taken: taken);

  DecisionRecord withPrint(String name, int taken) =>
      DecisionRecord(id: id, decision: decision, decidedAt: decidedAt, albumId: albumId, name: name, taken: taken);

  Map<String, Object?> toJson() => {
        'id': id,
        'decision': switch (decision) {
          Decision.keep => 'keep',
          Decision.pendingTrash => 'pending_trash',
          Decision.trash => 'trash',
        },
        'decidedAt': decidedAt,
        if (albumId != null) 'albumId': albumId,
        if (name != null) 'name': name,
        if (taken != null) 'taken': taken,
      };

  static DecisionRecord fromJson(Map<String, Object?> j) => DecisionRecord(
        id: '${j['id']}',
        decision: switch (j['decision']) {
          'keep' => Decision.keep,
          'trash' => Decision.trash,
          _ => Decision.pendingTrash,
        },
        decidedAt: (j['decidedAt'] as num?)?.toInt() ?? 0,
        albumId: j['albumId'] as String?,
        name: j['name'] as String?,
        taken: (j['taken'] as num?)?.toInt(),
      );
}

/// One concept: an album, optionally with dates. Dated albums are named "YYYY-MM name"; month albums just "YYYY-MM".
class Album {
  Album({
    required this.id,
    required this.name,
    this.start,
    this.end,
    required this.createdAt,
    required this.lastUsedAt,
    this.monthly = false,
    this.yearly = false,
    this.retired = false,
    this.immichAlbumId,
    this.googleAlbumId,
    this.remoteIds = const {},
    this.syncedTitles = const {},
    this.autoDate = false,
    this.staleTags = const [],
    this.pulled = false,
  });

  final String id;
  final String name;

  /// Start of the first day (local) for dated albums.
  int? start;

  /// End of the last day (local); open-ended while null.
  int? end;

  /// Dated, but made before any photo was chosen: [start] is set from the first photo filed into it.
  bool autoDate;

  /// Found in an integration (made there, or by hand) rather than made in Winnow. Until a photo goes in, it's offered
  /// only when its dates match the photo's, or in search, so a big library doesn't crowd the album bar.
  final bool pulled;

  /// Immich tags from before a rename that still need removing from its photos (done on the next sync).
  List<String> staleTags;
  final int createdAt;

  /// When a photo last went in (0 = never used; creating an album doesn't count).
  int lastUsedAt;

  /// A catch-all album (empty name, dates = its month, or its year when [yearly]), created on first use. Photos
  /// that aren't part of anything in particular go here.
  final bool monthly;

  /// Year rather than month: a catch-all for the whole year ("2026"), or a dated album named by its year
  /// ("2026 Kids school") instead of its month ("2026-07 Hawaii").
  final bool yearly;

  /// A month catch-all merged into its year's: hidden, kept only so the targets can move its photos out.
  bool retired;

  /// The matching Immich album, once created or found.
  String? immichAlbumId;

  /// The Google Photos album Winnow made for it.
  String? googleAlbumId;

  /// Its album in each album service (PhotoPrism, Synology Photos), by service key.
  Map<String, String> remoteIds;

  /// The title each album service (and Google, as 'google') last got for it: a different title now means a rename.
  Map<String, String> syncedTitles;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        if (start != null) 'start': start,
        if (end != null) 'end': end,
        'createdAt': createdAt,
        'lastUsedAt': lastUsedAt,
        if (monthly) 'monthly': true,
        if (yearly) 'yearly': true,
        if (retired) 'retired': true,
        if (immichAlbumId != null) 'immichAlbumId': immichAlbumId,
        if (googleAlbumId != null) 'googleAlbumId': googleAlbumId,
        if (remoteIds.isNotEmpty) 'remoteIds': remoteIds,
        if (syncedTitles.isNotEmpty) 'syncedTitles': syncedTitles,
        if (autoDate) 'autoDate': true,
        if (pulled) 'pulled': true,
        if (staleTags.isNotEmpty) 'staleTags': staleTags,
      };

  static Album fromJson(Map<String, Object?> j) => Album(
        id: j['id'] as String,
        name: (j['name'] as String?) ?? '',
        start: (j['start'] as num?)?.toInt(),
        end: (j['end'] as num?)?.toInt(),
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        lastUsedAt: (j['lastUsedAt'] as num?)?.toInt() ?? 0,
        monthly: j['monthly'] == true || j['everyday'] == true,
        yearly: j['yearly'] == true,
        retired: j['retired'] == true,
        immichAlbumId: j['immichAlbumId'] as String?,
        googleAlbumId: j['googleAlbumId'] as String?,
        remoteIds: ((j['remoteIds'] as Map?) ?? {}).cast<String, String>(),
        syncedTitles: ((j['syncedTitles'] as Map?) ?? {}).cast<String, String>(),
        autoDate: j['autoDate'] == true,
        pulled: j['pulled'] == true,
        staleTags: ((j['staleTags'] as List?) ?? []).cast<String>(),
      );
}

/// A photo uploaded to Immich, and which Winnow album it was last filed into there.
class UploadRecord {
  UploadRecord({required this.id, required this.assetId, required this.uploadedAt, this.syncedAlbumId});

  final String id;
  final String assetId;
  final int uploadedAt;
  String? syncedAlbumId;

  Map<String, Object?> toJson() => {
        'id': id,
        'assetId': assetId,
        'uploadedAt': uploadedAt,
        if (syncedAlbumId != null) 'syncedAlbumId': syncedAlbumId,
      };

  static UploadRecord fromJson(Map<String, Object?> j) => UploadRecord(
        id: '${j['id']}',
        assetId: j['assetId'] as String,
        uploadedAt: (j['uploadedAt'] as num?)?.toInt() ?? 0,
        syncedAlbumId: j['syncedAlbumId'] as String?,
      );
}

String two(int n) => n.toString().padLeft(2, '0');

String monthPrefix(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.year}-${two(d.month)}';
}

String albumTitle(Album a) {
  if (a.start == null) return a.name;
  if (a.yearly) {
    final y = '${DateTime.fromMillisecondsSinceEpoch(a.start!).year}';
    return a.name.isEmpty ? y : '$y ${a.name}';
  }
  return a.name.isEmpty ? monthPrefix(a.start!) : '${monthPrefix(a.start!)} ${a.name}';
}

/// Immich tag: Albums/2026/11/Thanksgiving; undated Albums/Kids school; month albums Albums/2026/11; year albums
/// Albums/2026 (each photo also gets its month's tag, see [photoTag]).
String albumTag(Album a) {
  if (a.start == null) return 'Albums/${a.name}';
  final d = DateTime.fromMillisecondsSinceEpoch(a.start!);
  if (a.yearly) return ['Albums', '${d.year}', if (a.name.isNotEmpty) a.name].join('/');
  return ['Albums', '${d.year}', two(d.month), if (a.name.isNotEmpty) a.name].join('/');
}

/// The Immich tag for a photo taken at [taken] in album [a]: a year album still tags by month, so the months can be
/// browsed under Albums/2026.
String photoTag(Album a, int? taken) {
  if (!(a.monthly && a.yearly) || taken == null) return albumTag(a);
  final d = DateTime.fromMillisecondsSinceEpoch(taken);
  return 'Albums/${d.year}/${two(d.month)}';
}

int startOfMonth(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return DateTime(d.year, d.month).millisecondsSinceEpoch;
}

int startOfYear(int ms) => DateTime(DateTime.fromMillisecondsSinceEpoch(ms).year).millisecondsSinceEpoch;

int endOfYear(int ms) => DateTime(DateTime.fromMillisecondsSinceEpoch(ms).year + 1).millisecondsSinceEpoch - 1;

int endOfMonth(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return DateTime(d.year, d.month + 1).millisecondsSinceEpoch - 1;
}

const day = 24 * 60 * 60 * 1000;
