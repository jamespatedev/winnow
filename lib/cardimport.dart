import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

// Memory card import (desktop): naming the copies from a pattern, and copying a shot's files (photo, RAW, sidecars)
// with a check of each copy. AppState.importCard decides what goes where.

/// The tokens a rename pattern can use, with what each stands for (Settings shows them).
const importTokens = [
  ('{date}', 'date taken, 2026-07-14'),
  ('{time}', 'time taken, 093005'),
  ('{year}', '2026'),
  ('{month}', '07'),
  ('{day}', '14'),
  ('{album}', 'album name'),
  ('{camera}', 'camera model'),
  ('{name}', 'original name'),
  ('{seq}', 'running number, 001 (or {seq:4})'),
];

const defaultImportPattern = '{date}_{name}';

final _token = RegExp(r'\{(\w+)(?::(\d))?\}');
final _illegal = RegExp(r'[<>:"/\\|?*\x00-\x1f]');
final _reserved = RegExp(r'^(con|prn|aux|nul|com\d|lpt\d)$', caseSensitive: false);

/// The new base name (no extension) for a shot from [pattern]: tokens filled in, characters no file system takes
/// stripped, separators left by an empty token tidied. An empty result falls back to [name], the original base name.
/// Unknown tokens stay as typed, so a typo shows in the example.
String expandName(String pattern,
    {required DateTime taken, required String name, String album = '', String? camera, int seq = 1}) {
  String two(int n) => '$n'.padLeft(2, '0');
  var empty = false;
  var out = pattern.replaceAllMapped(_token, (m) {
    final v = switch (m[1]!.toLowerCase()) {
      'date' => '${taken.year}-${two(taken.month)}-${two(taken.day)}',
      'time' => '${two(taken.hour)}${two(taken.minute)}${two(taken.second)}',
      'year' => '${taken.year}',
      'month' => two(taken.month),
      'day' => two(taken.day),
      'album' => album,
      'camera' => camera ?? '',
      'name' => name,
      'seq' => '$seq'.padLeft(int.parse(m[2] ?? '3').clamp(1, 9), '0'),
      _ => null,
    };
    if (v == null) return m[0]!;
    if (v.trim().isEmpty) empty = true;
    return v;
  });
  out = out.replaceAll(_illegal, '');
  if (empty) out = out.replaceAllMapped(RegExp(r'([ _.-])[ _.-]+'), (m) => m[1]!).replaceAll(RegExp(r'^[ _-]+|[ _-]+$'), '');
  // No leading dot (hidden), no trailing dot or space (Windows drops them).
  out = out.trim().replaceAll(RegExp(r'^\.+|[. ]+$'), '').trim();
  if (out.isEmpty) return name;
  if (_reserved.hasMatch(out)) out = '${out}_';
  return out;
}

/// What follows the shot's base name in [file]: `.CR2`, `.xmp`, or `.CR2.xmp` for a sidecar named after its RAW.
/// The case is kept as on the card, so a sidecar still matches its RAW (and the copies look like the originals).
String nameSuffix(String file, String stem) {
  final b = p.basename(file);
  return b.toLowerCase().startsWith(stem.toLowerCase()) && b.length > stem.length ? b.substring(stem.length) : p.extension(b);
}

/// A copy's name: `base-2` for [n] 2 and up.
String numbered(String base, int n) => n < 2 ? base : '$base-$n';

/// A file's MD5, read in chunks.
Future<String> fileHash(String path) async => '${await md5.bind(File(path).openRead()).first}';

/// One shot's files and where they go. [hashes] caches each source's hash across destinations.
class ShotCopy {
  ShotCopy(this.main, this.extras);

  final String main;
  final List<String> extras;
  final _hashes = <String, String>{};

  List<String> get files => [main, ...extras];
  String get stem => p.basenameWithoutExtension(main);

  Future<String> hashOf(String f) async => _hashes[f] ??= await fileHash(f);

  /// [f]'s name with the base name [base] (null: as it is).
  String nameFor(String f, String? base) => base == null ? p.basename(f) : '$base${nameSuffix(f, stem)}';

  /// Already at [to]: same size, and with [verify] the same contents.
  Future<bool> same(String from, File to, bool verify) async {
    if (!await to.exists() || await to.length() != await File(from).length()) return false;
    return !verify || await fileHash(to.path) == await hashOf(from);
  }

  /// The first of [base], base-2, base-3… under which no file of this shot in [dir] would land on a different file
  /// (ones already there with the same contents are this shot, imported before).
  Future<String> freeBase(String dir, String base) async {
    for (var n = 1;; n++) {
      final b = numbered(base, n);
      var ok = true;
      for (final f in files) {
        final to = File(p.join(dir, nameFor(f, b)));
        if (await to.exists() && !await same(f, to, true)) {
          ok = false;
          break;
        }
      }
      if (ok) return b;
    }
  }

  /// Copies the files into [dir] under [base] (null: their own names), each through a .part file that's checked
  /// (size; with [verify] its MD5 against the source's too) before it takes the name. One already there and the same
  /// is skipped. [overwrite] false: a different file already there is an error, not replaced. Returns the main file's
  /// path there; throws on the first failure.
  Future<String> copyTo(String dir, String? base, {required bool verify, bool overwrite = true}) async {
    for (final f in files) {
      final from = File(f);
      final to = File(p.join(dir, nameFor(f, base)));
      final size = await from.length();
      if (await to.exists()) {
        if (await same(f, to, verify)) continue;
        if (!overwrite) throw FileSystemException('a different file is already there', to.path);
      }
      await to.parent.create(recursive: true);
      final part = File('${to.path}.part');
      try {
        await from.copy(part.path);
        if (await part.length() != size) throw FileSystemException('copy incomplete', to.path);
        if (verify && await fileHash(part.path) != await hashOf(f)) throw FileSystemException('copy differs from the card', to.path);
        // Keep the original's time: files without a date inside are dated by it.
        await part.setLastModified(await from.lastModified());
        await part.rename(to.path);
      } catch (_) {
        if (await part.exists()) await part.delete().catchError((_) => part);
        rethrow;
      }
    }
    return p.join(dir, nameFor(main, base));
  }
}

/// A short reason for an import failure.
String importError(Object e) => switch (e) {
      FileSystemException(:final message, :final osError) => osError?.message.isNotEmpty == true ? '$message (${osError!.message})' : message,
      _ => '$e',
    };
