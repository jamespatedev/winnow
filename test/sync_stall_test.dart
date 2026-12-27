// How long a sync holds the main thread (which draws the screen), with a big library, against a fake Immich in its
// own isolate. Phones are slower than this machine at single-threaded work; each profile scales the longest stall by
// roughly how much (Geekbench 6 single-core: this machine ~3000).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:winnow/db.dart';
import 'package:winnow/immich.dart';
import 'package:winnow/models.dart';
import 'package:winnow/state.dart';

const profiles = {
  'old budget (Galaxy A05, Helio G85)': 8.0,
  'budget (Galaxy A15, Moto G)': 5.0,
  'mid-range (Pixel 7a, Galaxy A55)': 2.2,
  'flagship (Pixel 9, Galaxy S24)': 1.5,
};

/// The worst a budget phone may freeze for: past ~100 ms a tap or scroll visibly lags.
const budgetMs = 150;

const photos = 20000, albumCount = 300, toUpload = 300;

void _server(SendPort out) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  out.send(s.port);
  var n = 0;
  final albums = [for (var i = 0; i < albumCount; i++) {'id': 'remote-$i', 'albumName': 'Remote album $i'}];
  await for (final r in s) {
    await r.drain<void>();
    final path = r.uri.path;
    Object? body = <Object?>[];
    if (r.method == 'POST' && path == '/api/assets') body = {'id': 'asset-${n++}', 'status': 'created'};
    if (r.method == 'GET' && path == '/api/albums') body = r.uri.queryParameters.isEmpty ? albums : <Object?>[];
    if (r.method == 'POST' && path == '/api/albums') body = {'id': 'new-${n++}'};
    if (r.method == 'PUT' && path == '/api/tags') {
      body = [
        {'id': 'tag-${n++}', 'value': 'x'}
      ];
    }
    r.response.headers.contentType = ContentType.json;
    r.response.write(jsonEncode(body));
    await r.response.close();
  }
}

void main() {
  test('a big sync never holds the screen long, on any phone class', () async {
    final root = await Directory.systemTemp.createTemp('winnow-stall');
    final db = await Db.open(at: p.join(root.path, 'winnow.db'));
    final ready = ReceivePort();
    final server = await Isolate.spawn(_server, ready.sendPort);
    final port = await ready.first as int;

    final now = DateTime.now().millisecondsSinceEpoch;
    final albums = [
      for (var i = 0; i < albumCount; i++)
        Album(id: 'a$i', name: 'Album $i', createdAt: now, lastUsedAt: now, immichAlbumId: i < albumCount - 20 ? 'remote-$i' : null),
    ];
    final dir = Directory(p.join(root.path, 'photos'))..createSync();
    final items = <Item>[];
    final decisions = <String, Object?>{}, uploads = <String, Object?>{};
    for (var i = 0; i < photos; i++) {
      final f = p.join(dir.path, 'IMG_$i.jpg');
      if (i < toUpload) File(f).writeAsBytesSync(List.filled(20000, i % 256));
      items.add(Item.file(f, taken: now - i * 60000, bucket: 'Camera'));
      final a = albums[i % albumCount].id;
      decisions[f] = DecisionRecord(id: f, decision: Decision.keep, decidedAt: now, albumId: a, name: 'IMG_$i.jpg', taken: now - i * 60000).toJson();
      if (i >= toUpload) uploads[f] = UploadRecord(id: f, assetId: 'old-$i', uploadedAt: now, syncedAlbumId: a).toJson();
    }
    await db.putAll('decisions', decisions);
    await db.putAll('uploads', uploads);
    await db.putAll('albums', {for (final a in albums) a.id: a.toJson()});

    final s = AppState()..useDb(db);
    s.items = items;
    s.byId = {for (final i in items) i.id: i};
    s.decided = {for (final e in decisions.entries) e.key: DecisionRecord.fromJson((e.value as Map).cast())};
    s.albums = albums;
    s.immich = ImmichConfig(server: 'http://127.0.0.1:$port', key: 'k', enabled: true);

    // A 1 ms tick: the longest gap between ticks is the longest the screen couldn't be drawn.
    var last = DateTime.now(), worst = Duration.zero;
    final tick = Timer.periodic(const Duration(milliseconds: 1), (_) {
      final t = DateTime.now(), gap = t.difference(last);
      if (gap > worst) worst = gap;
      // ignore: avoid_print
      if (gap.inMilliseconds > 8) print('PROF stall ${gap.inMilliseconds} ms during ${s.sync.label} done=${s.sync.done} pending=${s.sync.pending}');
      last = t;
    });
    final watch = Stopwatch()..start();
    await s.runSync();
    tick.cancel();
    watch.stop();

    expect(s.sync.error, '');
    final ms = worst.inMicroseconds / 1000;
    // ignore: avoid_print
    print('Sync of $photos photos ($toUpload to upload) took ${watch.elapsedMilliseconds} ms; '
        'longest stall ${ms.toStringAsFixed(1)} ms here');
    for (final e in profiles.entries) {
      // ignore: avoid_print
      print('  ${e.key}: ~${(ms * e.value).round()} ms');
    }
    expect(ms * profiles.values.first, lessThan(budgetMs), reason: 'the slowest phone class would freeze');

    server.kill();
    await root.delete(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
