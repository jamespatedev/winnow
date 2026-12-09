import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photo_manager_image_provider/photo_manager_image_provider.dart';
import 'package:winnow_native/winnow_native.dart';

import 'db.dart';
import 'desktop.dart';
import 'models.dart';

/// On a computer Winnow reviews folders the user picks instead of a phone's photo library.
final desktop = Platform.isMacOS || Platform.isLinux || Platform.isWindows;

/// Whether Winnow reviews folders the user picks rather than the photo library: always on Windows and Linux, on a Mac
/// unless it's set to the Photos library (AppState sets this from the settings).
bool useFolders = desktop;

/// Reviewing an Apple Photos library (iPhone, or a Mac set to it): Apple albums can be kept in step.
bool get appleLibrary => (Platform.isIOS || Platform.isMacOS) && !useFolders;

/// Uploads can carry on with the app closed (Android's WorkManager).
final backgroundUploads = Platform.isAndroid;

/// What to call the device in the UI.
final device = desktop ? 'computer' : 'phone';

enum Access { granted, limited, prompt, denied }

// Photos and videos, plus media location so uploads keep GPS (Android redacts it otherwise).
const _option = PermissionRequestOption(
  androidPermission: AndroidPermission(type: RequestType.common, mediaLocation: true),
);

Access _map(PermissionState s) => switch (s) {
      PermissionState.authorized => Access.granted,
      PermissionState.limited => Access.limited,
      PermissionState.notDetermined => Access.prompt,
      _ => Access.denied,
    };

Future<Access> getAccess() async => _map(await PhotoManager.getPermissionState(requestOption: _option));

Future<Access> requestAccess() async => _map(await PhotoManager.requestPermissionExtend(requestOption: _option));

Future<void> openSettings() => PhotoManager.openSetting();

/// Android's "media management" special access: trash without a confirm dialog each time.
Future<bool> canManageMedia() => WinnowNative.canManageMedia();

Future<void> openManageMedia() => WinnowNative.openManageMedia();

/// For the background task (no activity): don't ask Android for the permission state before each call.
Future<void> skipPermissionCheck() => PhotoManager.setIgnorePermissionCheck(true);

// YYYYMMDD, optionally _HHMMSS / -HHMMSS (PXL_20241005_123456789, IMG-20240827-WA0000, 20240827_123456).
final _nameDate = RegExp(r'(20\d{2})(\d{2})(\d{2})(?:[_-](\d{2})(\d{2})(\d{2}))?');

int? dateFromName(String? name) {
  final m = name == null ? null : _nameDate.firstMatch(name);
  if (m == null) return null;
  final mo = int.parse(m[2]!), d = int.parse(m[3]!);
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  final t = DateTime(int.parse(m[1]!), mo, d, int.parse(m[4] ?? '12'), int.parse(m[5] ?? '0'), int.parse(m[6] ?? '0'))
      .millisecondsSinceEpoch;
  return t <= DateTime.now().millisecondsSinceEpoch + day ? t : null;
}

/// When the photo was taken. Android reports DATE_TAKEN, or the date the file reached the phone when that's missing
/// (WhatsApp and copied files). A date in the file name that disagrees by more than a day and a half wins.
int _taken(AssetEntity e) {
  final t = e.createDateTime.millisecondsSinceEpoch;
  final fromName = dateFromName(e.title);
  if (fromName != null && (fromName - t).abs() > 36 * 60 * 60 * 1000) return fromName;
  return t;
}

String _bucket(AssetEntity e) {
  final rel = e.relativePath ?? '';
  final parts = rel.split('/').where((s) => s.isNotEmpty).toList();
  return parts.isEmpty ? '' : parts.last;
}

/// Every image and video on the device (or in [folders], on a computer), oldest first.
Future<List<Item>> loadItems(Db db, List<String> folders, {void Function(String status)? onProgress}) async {
  if (useFolders) return desktopFeatures?.scanFolders(folders, db, onProgress: onProgress) ?? Future.value(<Item>[]);
  final paths = await PhotoManager.getAssetPathList(
    onlyAll: true,
    type: RequestType.common,
    filterOption: FilterOptionGroup(
      imageOption: const FilterOption(needTitle: true),
      videoOption: const FilterOption(needTitle: true),
      orders: [const OrderOption(type: OrderOptionType.createDate, asc: true)],
    ),
  );
  if (paths.isEmpty) return [];
  final all = paths.first;
  final count = await all.assetCountAsync;
  final out = <Item>[];
  for (var i = 0; i < count; i += 1000) {
    final page = await all.getAssetListRange(start: i, end: i + 1000 > count ? count : i + 1000);
    for (final e in page) {
      out.add(Item(e, _taken(e), _bucket(e)));
    }
    onProgress?.call('Loading photos… ${out.length} of $count');
  }
  out.sort((a, b) => a.taken.compareTo(b.taken));
  return out;
}

/// Moves items to the system trash (Android 11+: one system confirm; Apple: Recently Deleted, after Photos' own
/// confirm; recoverable for 30 days). Returns the ids moved.
Future<Set<String>> trash(List<Item> items) async {
  if (items.isEmpty) return {};
  if (useFolders) {
    // A photo's RAW and sidecar go with it.
    final moved = await desktopFeatures!.trashFiles([for (final i in items) ...[i.path!, ...i.extras]]);
    return {for (final i in items) if (moved.contains(i.path)) i.path!};
  }
  final entities = [for (final i in items) i.entity!];
  if (!Platform.isAndroid) return (await PhotoManager.editor.deleteWithIds([for (final e in entities) e.id])).toSet();
  // Android hands the whole list to the system in one message, which fails outright past a few thousand photos: send
  // them in batches. With media management allowed there's no prompt; otherwise one per batch. A batch that fails
  // (or is declined) leaves its photos where they are; the rest still go.
  final moved = <String>{};
  Object? error;
  for (var i = 0; i < entities.length; i += trashBatch) {
    try {
      moved.addAll(await PhotoManager.editor.android.moveToTrash(entities.sublist(i, min(i + trashBatch, entities.length))));
    } catch (e) {
      error ??= e;
    }
  }
  if (moved.isEmpty && error != null) throw error;
  return moved;
}

/// Photos per system trash request on Android.
const trashBatch = 500;

/// A thumbnail at most [size] px on its long side (square crop on the phone, the photo's own shape on a computer).
ImageProvider thumbImage(Item item, int size) {
  final ImageProvider p = item.entity != null
      ? AssetEntityImageProvider(_entity(item), isOriginal: false, thumbnailSize: ThumbnailSize.square(size))
      : desktopFeatures!.fileThumb(item.path!, size);
  final rev = _rotated[item.id];
  return rev == null ? p : _Revised(p, rev);
}

/// Encoded thumbnail bytes about [w] x [h] (for the keep / delete trace).
Future<Uint8List?> thumbBytes(Item item, int w, int h) => item.entity != null
    ? _entity(item).thumbnailDataWithSize(ThumbnailSize(w, h))
    : desktopFeatures!.fileThumbBytes(item.path!, w > h ? w : h);

// ---------------------------------------------------------------- rotation

/// Photos rotated this session: how many times (part of their image key, so every view loads the turned photo), and
/// on the phone the library's re-read entry (photo_manager caches thumbnails by its modified time).
final _rotated = <String, int>{};
final _fresh = <String, AssetEntity>{};

AssetEntity _entity(Item item) => _fresh[item.id] ?? item.entity!;

/// Whether [item] can be turned here: photos on Android (JPEG, PNG, WebP; the phone says about others), JPEGs,
/// HEICs, RAWs and MP4/MOV videos on a computer. Not videos on the phone, nor the Apple Photos library yet.
bool canRotate(Item item) {
  if (item.entity != null) return !item.isVideo && Platform.isAndroid;
  return desktopFeatures?.canRotatePath(item.path!) ?? false;
}

/// Turns [item] by [turns] quarter turns clockwise (negative: anticlockwise), losslessly. "ok", or why not:
/// "unsupported", "denied", "missing".
Future<String> rotate(Item item, int turns) async {
  if (!canRotate(item)) return 'unsupported';
  final String r;
  if (item.entity != null) {
    r = await WinnowNative.rotate(item.id, turns);
    if (r == 'ok') {
      final e = await _entity(item).obtainForNewProperties();
      if (e != null) _fresh[item.id] = e;
    }
  } else {
    r = await desktopFeatures!.rotateFile(item, turns) ? 'ok' : 'unsupported';
  }
  if (r == 'ok') {
    _rotated[item.id] = (_rotated[item.id] ?? 0) + 1;
    item.turn(turns);
  }
  return r;
}

/// [inner] under a key that changes with each rotation, so the cached unrotated image isn't reused.
class _Revised extends ImageProvider<Object> {
  _Revised(this.inner, this.rev);

  final ImageProvider<Object> inner;
  final int rev;

  @override
  Future<Object> obtainKey(ImageConfiguration configuration) async => (await inner.obtainKey(configuration), rev);

  @override
  ImageStreamCompleter loadImage(Object key, ImageDecoderCallback decode) =>
      // ignore: invalid_use_of_protected_member
      inner.loadImage((key as (Object, int)).$1, decode);

  @override
  bool operator ==(Object other) => other is _Revised && other.inner == inner && other.rev == rev;

  @override
  int get hashCode => Object.hash(inner, rev);
}
