import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:winnow/cardimport.dart';
import 'package:winnow/models.dart';

void main() {
  final taken = DateTime(2026, 7, 4, 9, 5, 7);
  String x(String pattern, {String name = 'IMG_1234', String album = '2026-07 Hawaii', String? camera = 'Canon EOS R5', int seq = 7}) =>
      expandName(pattern, taken: taken, name: name, album: album, camera: camera, seq: seq);

  group('expandName', () {
    test('tokens', () {
      expect(x('{date}_{time}'), '2026-07-04_090507');
      expect(x('{year}/{month}/{day}'), '20260704'); // slashes are stripped: names only, folders come from the album
      expect(x('{year}-{month}-{day}'), '2026-07-04');
      expect(x('{album} {name}'), '2026-07 Hawaii IMG_1234');
      expect(x('{camera}_{seq}'), 'Canon EOS R5_007');
      expect(x('{seq:4}'), '0007');
      expect(x('{seq:1}'), '7');
      expect(x('{date}_{seq}', seq: 1234), '2026-07-04_1234');
      expect(x('{DATE}_{Name}'), '2026-07-04_IMG_1234');
    });

    test('unknown tokens stay as typed', () {
      expect(x('{nope}_{name}'), '{nope}_IMG_1234');
    });

    test('an empty token leaves no stray separators', () {
      expect(x('{date}_{camera}_{seq}', camera: null), '2026-07-04_007');
      expect(x('{camera}-{name}', camera: ''), 'IMG_1234');
      expect(x('{name}_{camera}', camera: null), 'IMG_1234');
    });

    test('characters no file system takes are stripped', () {
      expect(x('{album}_{name}', album: 'a/b\\c:d*e?f"g<h>i|j'), 'abcdefghij_IMG_1234');
      expect(x('{name}\u0001x'), 'IMG_1234x');
      expect(x('..{name}. '), 'IMG_1234');
      expect(x('{camera}', camera: 'CON'), 'CON_');
    });

    test('nothing left: the original name', () {
      expect(x(''), 'IMG_1234');
      expect(x('///'), 'IMG_1234');
      expect(x('{camera}', camera: null), 'IMG_1234');
    });
  });

  group('names of a shot\'s files', () {
    test('suffixes keep a sidecar\'s double extension, as cased on the card', () {
      expect(nameSuffix('/c/IMG_1234.JPG', 'IMG_1234'), '.JPG');
      expect(nameSuffix('/c/IMG_1234.CR2', 'IMG_1234'), '.CR2');
      expect(nameSuffix('/c/IMG_1234.CR2.xmp', 'IMG_1234'), '.CR2.xmp');
      expect(nameSuffix('/c/img_1234.xmp', 'IMG_1234'), '.xmp');
    });

    test('every file gets the new base name, and they still group as one photo', () {
      final s = ShotCopy('/c/IMG_1234.JPG', ['/c/IMG_1234.CR2', '/c/IMG_1234.CR2.xmp']);
      final names = [for (final f in s.files) s.nameFor(f, '2026-07-04_007')];
      expect(names, ['2026-07-04_007.JPG', '2026-07-04_007.CR2', '2026-07-04_007.CR2.xmp']);
      expect([for (final f in s.files) s.nameFor(f, null)], ['IMG_1234.JPG', 'IMG_1234.CR2', 'IMG_1234.CR2.xmp']);
      final g = groupSiblings(['/d/${names[0]}', '/d/${names[1]}'], ['/d/${names[2]}']);
      expect(g, {'/d/${names[0]}': ['/d/${names[1]}', '/d/${names[2]}']});
    });
  });

  group('copying', () {
    late Directory root;
    late String card, dest, backup;

    Future<String> put(String dir, String name, String body) async {
      final f = File(p.join(dir, name));
      await f.parent.create(recursive: true);
      await f.writeAsString(body);
      return f.path;
    }

    Future<List<String>> ls(String dir) async => !await Directory(dir).exists()
        ? []
        : [for (final e in Directory(dir).listSync()) p.basename(e.path)]..sort();

    setUp(() async {
      root = await Directory.systemTemp.createTemp('winnow_import');
      card = p.join(root.path, 'card', 'DCIM', '100CANON');
      dest = p.join(root.path, 'Winnow', '2026', '2026-07 Hawaii');
      backup = p.join(root.path, 'Backup', '2026', '2026-07 Hawaii');
    });

    tearDown(() => root.delete(recursive: true));

    test('renamed into the import folder and the second folder, checked, with the same names', () async {
      final shot = ShotCopy(await put(card, 'IMG_1234.JPG', 'jpeg'), [await put(card, 'IMG_1234.CR2', 'raw'), await put(card, 'IMG_1234.CR2.xmp', 'xmp')]);
      final base = await shot.freeBase(dest, '2026-07-04_001');
      expect(base, '2026-07-04_001');
      final to = await shot.copyTo(dest, base, verify: true);
      expect(to, p.join(dest, '2026-07-04_001.JPG'));
      await shot.copyTo(backup, p.basenameWithoutExtension(to), verify: true, overwrite: false);
      for (final d in [dest, backup]) {
        expect(await ls(d), ['2026-07-04_001.CR2', '2026-07-04_001.CR2.xmp', '2026-07-04_001.JPG']);
        expect(await File(p.join(d, '2026-07-04_001.CR2')).readAsString(), 'raw');
      }
      // The card's dates are kept.
      expect(await File(to).lastModified(), await File(shot.main).lastModified());

      // Imported again (say its record was lost): the same files are found, nothing new is made.
      expect(await shot.freeBase(dest, '2026-07-04_001'), '2026-07-04_001');
      await shot.copyTo(dest, '2026-07-04_001', verify: true);
      expect((await ls(dest)).length, 3);
    });

    test('a name taken by another photo gets -2, -3 for every file of the shot', () async {
      await put(dest, 'trip.JPG', 'other jpeg');
      final a = ShotCopy(await put(card, 'IMG_1.JPG', 'one'), [await put(card, 'IMG_1.CR2', 'raw1')]);
      final b = ShotCopy(await put(card, 'IMG_2.JPG', 'two'), [await put(card, 'IMG_2.CR2', 'raw2')]);
      await a.copyTo(dest, await a.freeBase(dest, 'trip'), verify: true);
      // Only the RAW's name is taken: the whole shot moves on, so JPEG and RAW still match.
      await put(dest, 'trip-3.CR2', 'other raw');
      await b.copyTo(dest, await b.freeBase(dest, 'trip'), verify: true);
      expect(await ls(dest), ['trip-2.CR2', 'trip-2.JPG', 'trip-4.CR2', 'trip-4.JPG', 'trip-3.CR2', 'trip.JPG']..sort());
      expect(await File(p.join(dest, 'trip-4.JPG')).readAsString(), 'two');
    });

    test('same size, different contents: not taken for the same photo when renaming', () async {
      await put(dest, 'x.JPG', 'abcd');
      final a = ShotCopy(await put(card, 'IMG_1.JPG', 'wxyz'), []);
      expect(await a.freeBase(dest, 'x'), 'x-2');
    });

    test('renaming off: original names, as before', () async {
      final shot = ShotCopy(await put(card, 'IMG_9.JPG', 'jpeg'), [await put(card, 'IMG_9.xmp', 'xmp')]);
      final to = await shot.copyTo(dest, null, verify: false);
      expect(to, p.join(dest, 'IMG_9.JPG'));
      expect(await ls(dest), ['IMG_9.JPG', 'IMG_9.xmp']);
    });

    test('a different file in the second folder is an error, and is left alone', () async {
      final shot = ShotCopy(await put(card, 'IMG_5.JPG', 'mine'), []);
      await put(backup, 'IMG_5.JPG', 'theirs');
      await expectLater(shot.copyTo(backup, null, verify: true, overwrite: false), throwsA(isA<FileSystemException>()));
      expect(await File(p.join(backup, 'IMG_5.JPG')).readAsString(), 'theirs');
      expect(await ls(backup), ['IMG_5.JPG']); // no .part left behind
    });

    test('a file that can\'t be read fails the shot with a reason', () async {
      final shot = ShotCopy(await put(card, 'IMG_6.JPG', 'jpeg'), [p.join(card, 'IMG_6.CR2')]);
      Object? err;
      try {
        await shot.copyTo(dest, null, verify: true);
      } catch (e) {
        err = e;
      }
      expect(err, isA<FileSystemException>());
      expect(importError(err!), isNotEmpty);
    });
  });
}
