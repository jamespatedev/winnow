import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'db.dart';
import 'models.dart';
import 'state.dart';

// What the desktop app (Mac, Windows, Linux; a separate app) adds to the shared one: photo folders and memory cards,
// RAW previews, XMP sidecars, rotating files, compare, exposure aids and updating itself. It sets [desktopFeatures]
// before starting; the phone app leaves it null, and everything here is then simply absent.

/// A newer release: its version, the download for this computer (and its SHA-256 when the website lists it), and its
/// release page.
typedef Update = ({String version, String url, String? sha256, String page});

/// A memory card (or a camera plugged in as a drive): any mounted volume with a DCIM folder.
typedef MemoryCard = ({String path, String name});

/// What a photo's .xmp sidecar says (Lightroom, Capture One, darktable, or Winnow itself): its description, rating
/// (0 none), keywords and color label ('' none). [first]: Winnow hadn't read this sidecar before (so it only fills in
/// what Winnow doesn't have); otherwise the file changed since, and it wins.
typedef SidecarDetails = ({String text, int rating, List<String> keywords, String label, bool first});

abstract class DesktopFeatures {
  /// The photos and videos in [roots] (and their subfolders), RAW and sidecar files grouped with their photo.
  Future<List<Item>> scanFolders(List<String> roots, Db db, {void Function(String status)? onProgress});

  /// Moves files to the computer's trash; returns the ones moved.
  Future<Set<String>> trashFiles(List<String> paths);

  /// A file's thumbnail at most [size] px on its long side (RAWs by their embedded JPEG).
  ImageProvider fileThumb(String path, int size);
  Future<Uint8List?> fileThumbBytes(String path, int size);

  /// Memory cards plugged in now.
  Future<List<MemoryCard>> findCards();

  /// Writes a photo's description, rating, keywords and label into its .xmp sidecar.
  Future<void> writeSidecar(Item i, {required String text, required int rating, required List<String> keywords, String label = ''});

  /// What the sidecars of [items] say, by photo id: only those new or changed since the last call ([all]: every one,
  /// as if new).
  Future<Map<String, SidecarDetails>> readSidecars(List<Item> items, Db db, {bool all = false});

  /// Whether a file can be turned losslessly, and turning it by quarter turns clockwise.
  bool canRotatePath(String path);
  Future<bool> rotateFile(Item i, int turns);

  /// A newer release than [version], or null; whether it can replace this copy in place, and doing so.
  Future<Update?> checkForUpdate();
  Future<bool> canInstall(Update u);
  Future<void> installUpdate(Update u, void Function(double progress) progress);

  /// Photos side by side with linked zoom.
  void openCompare(BuildContext context, AppState s, List<Item> items);

  /// Exposure aids over a photo shown full size: clipped highlights and shadows, and a histogram; the keys toggle them.
  Widget clippingOverlay(Item item);
  Widget histogramBox(Item item);
  void toggleClipping();

  /// Focus peaking over a photo shown full size: its sharpest edges marked; the key toggles it.
  Widget peakingOverlay(Item item);
  void togglePeaking();
  void toggleHistogram();

  /// The trial is over and there's no license: browsing works, but keeping, deleting, filing and syncing don't.
  bool get locked;

  /// A strip at the top of the app while trialling or locked (days left, Buy, Enter a license), or null.
  Widget? banner(BuildContext context);

  /// Settings > License: trial or license status, buy, enter or remove a key.
  Widget licenseSettings(BuildContext context);

  /// Tells the user the trial is over (with Buy and Enter a license).
  void showLocked(BuildContext context);
}

/// Set by the desktop app; null in the phone app.
DesktopFeatures? desktopFeatures;

/// Whether version [a] (x.y.z) is later than [b].
bool isNewer(String a, String b) {
  List<int> parts(String v) => [for (final p in v.split('-').first.split('.')) int.tryParse(p) ?? 0];
  final x = parts(a), y = parts(b);
  for (var i = 0; i < 3; i++) {
    final m = i < x.length ? x[i] : 0, n = i < y.length ? y[i] : 0;
    if (m != n) return m > n;
  }
  return false;
}
