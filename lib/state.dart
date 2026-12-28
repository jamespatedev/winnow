import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:battery_plus/battery_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:winnow_native/winnow_native.dart';

import 'gphotos.dart';
import 'db.dart';
import 'fx.dart';
import 'immich.dart';
import 'keys.dart';
import 'media.dart' as media;
import 'media.dart' show Access;
import 'background.dart';
import 'models.dart';
import 'store.dart';
import 'stores.dart';
import 'support.dart';
import 'version.dart';
import 'info.dart';
import 'desktop.dart';
import 'dupes.dart';
import 'best.dart';
import 'faces.dart';
import 'clip.dart';
import 'cardimport.dart';
import 'filter.dart';

enum Screen { loading, access, start, cull, grid, explore, trash, settings, immich, store, google, error }

enum Dir { left, right }

typedef UndoEntry = ({Item item, DecisionRecord? prev});

class SyncStatus {
  const SyncStatus(
      {this.running = false, this.label = '', this.pending = 0, this.done = 0, this.error = '', this.waitingWifi = false});

  /// While running: the integration being synced ("Immich", "Free up space").
  final String label;

  /// Wi-Fi only is on and the phone isn't on Wi-Fi: uploads start when it is.
  final bool waitingWifi;

  final bool running;

  /// Kept photos not yet in Immich (or not yet in their album there).
  final int pending;
  final int done;
  final String error;
}

/// Id of the month-album chip before that month's album exists.
const monthAlbumId = 'month';
const gapChoices = [2, 5, 10, 30, 60];
const groupMax = 40;

/// A photo's labels within its burst: why it's the best, what it does best otherwise, what's wrong with it.
typedef ShotLabels = ({String? best, List<String>? strong, List<String>? bad});
const thumbMin = 72.0;
const thumbMax = 360.0;
const near = 5 * day;

/// All app state and logic. Widgets listen and call methods; every change ends in notifyListeners().
class AppState extends ChangeNotifier {
  Db? _db;
  Db get db => _db!;

  /// Tests: use [d] without the rest of [init].
  @visibleForTesting
  void useDb(Db d) => _db = d;

  Screen screen = Screen.loading;

  /// The view the mode switch is on; settings and trash return to it.
  Screen mode = Screen.cull;
  Access access = Access.prompt;
  bool askedAccess = false;
  String error = '';

  List<Item> items = [];
  Map<String, Item> byId = {};
  Map<String, DecisionRecord> decided = {};
  List<Album> albums = [];
  int? cutoff;
  List<Item> queue = [];
  final List<List<UndoEntry>> undoStack = [];
  Set<String> restore = {};
  bool busy = false;

  // Settings (meta table).
  int groupGap = 5;
  bool bursts = true;

  /// Suggest the best photo of each burst (best.dart).
  bool bestShot = true;

  /// Content search: read what each photo shows on this device, to search and tag by it (clip.dart).
  bool contentSearch = true;

  /// Close-ups of the faces in a burst's photo (F).
  bool faceCloseUps = true;
  bool checkDefault = true;
  bool autoTrash = true;
  bool gridAutoTrash = false;
  bool newestFirst = false;

  /// Bought the Supporter thank-you (Play); [support] talks to the store.
  bool supporter = false;
  final support = Support();

  /// Catch-all albums cover a year ("2026"), else a month ("2026-10").
  bool byYear = true;

  /// Keep / delete animation (trace) before a decision is saved (setting).
  bool animations = true;

  /// Photos playing the trace right now: id -> true (keep) / false (delete). Widgets showing one of them animate.
  Map<String, bool> fx = {};
  bool get animating => fx.isNotEmpty;
  double gridFrac = 0.4;
  double thumbH = 150;
  Set<String> hidden = {};

  // Swipe screen.
  /// Burst photos flipped from the default (all checked, or none, per setting).
  Set<String> flipped = {};
  int focus = 0;

  /// Album picked from the bar for the card on screen; otherwise the last album picked, else the suggestion.
  String? chosenId;

  /// The album last picked from the bar and filed into: later photos go there too until another is picked. A catch-all
  /// is kept as [monthAlbumId], so it follows each photo's year (or month).
  String? stickyId;

  /// A burst being worked through stays together (removing a photo can break the time gap between the others).
  Set<String>? pinned;

  // Grid.
  /// What the grid shows: 'unreviewed' (grid mode), or in explorer 'all' (everything on the phone that isn't
  /// deleted), 'reviewed' (filed into an album) or an album id.
  String gridView = 'unreviewed';
  String exploreView = 'all';

  /// File stores' settings (B2, WebDAV, S3, SFTP), by [StoreDef.key].
  Map<String, StoreConfig> stores = {};

  /// The file store whose page is open ([Screen.store]).
  String storeKey = storeDefs.first.key;

  StoreConfig store(String key) => stores[key] ?? const StoreConfig();
  bool storeOn(String key) => store(key).enabled && storeDef(key).ready(store(key));
  GPhotosConfig google = const GPhotosConfig();

  /// Free up space after backup: 'off', 'now' (as soon as every integration has a photo) or '30d' (keep the last 30
  /// days on the phone).
  String freeUp = 'off';

  /// Photos removed from the phone this session (for the status line).
  int freedCount = 0;

  /// Names of Immich albums picked in Explorer (id -> name), for the source chip.
  Map<String, String> immichAlbumNames = {};
  Set<String> gridSel = {};
  String? gridChosenId;

  // Immich.
  ImmichConfig immich = const ImmichConfig();
  SyncStatus sync = const SyncStatus();
  Timer? _syncTimer;
  bool _syncing = false;

  /// This copy of the app, for the sync lease: the background upload is another copy, with its own [_syncing].
  final _syncOwner = '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 32)}';
  static const _leaseTtl = Duration(minutes: 3);
  Timer? _syncRetry;

  /// Before each upload: still this copy's turn? A copy the phone froze in the background (its lease lapsed and the
  /// background upload took over) would otherwise go on with its old list and upload photos a second time.
  Future<void> _holdLease() async {
    if (_cancelSync) throw const _LeaseLost(cancelled: true);
    if (_background && await _appOnScreen()) throw const _LeaseLost(cancelled: true); // the app takes over
    if (!await db.lease('syncLease', _syncOwner, _leaseTtl)) throw const _LeaseLost();
  }

  /// A dropped connection: the phone stops an app's network soon after it leaves the screen.
  String _dropped() {
    if (!_background) {
      _syncRetry?.cancel();
      _syncRetry = Timer(const Duration(seconds: 30), runSync);
    }
    return "The connection dropped (Winnow left the screen, or the network changed). It carries on by itself.";
  }

  /// The background upload is syncing: this copy waits for it (Upload now is off meanwhile).
  bool syncElsewhere = false;
  bool _syncAgain = false;

  int _rev = 0;

  /// Loading finished: the loading screen plays its outro (the wordmark traces and fades) before the app shows.
  bool loadDone = false;
  final _memo = <String, (int, Object?)>{};

  /// Derived values are recomputed at most once per change (the UI reads them many times per frame).
  T _cached<T>(String key, T Function() compute) {
    final hit = _memo[key];
    if (hit != null && hit.$1 == _rev) return hit.$2 as T;
    final v = compute();
    _memo[key] = (_rev, v);
    return v;
  }

  /// Shown while the photo library loads (a big library takes a few seconds the first time).
  String loading = '';

  void changed() {
    _rev++;
    notifyListeners();
  }

  // ---------------------------------------------------------------- loading

  Future<void> init() async {
    try {
      _db ??= await Db.open();
      final m = await db.allMeta();
      _loadSettings(m);
      // A folder has no "new since" point: review all of it.
      if (media.useFolders && cutoff == null) {
        cutoff = 0;
        await db.setMeta('cutoff', 0);
      }
      // On a computer "access" is having picked a folder.
      access = media.useFolders ? (folders.isEmpty ? Access.prompt : Access.granted) : await media.getAccess();
      if (access != Access.granted) {
        screen = Screen.access;
        return changed();
      }
      albums = [for (final j in await db.all('albums')) Album.fromJson(j)];
      _catchAll(m);
      await reload();
      await _datedUse();
      mode = switch (m['mode']) { 'grid' => Screen.grid, 'explore' => Screen.explore, _ => Screen.cull };
      exploreView = (m['exploreView'] as String?) ?? 'all';
      immichAlbumNames = ((m['immichAlbumNames'] as Map?) ?? {}).cast<String, String>();
      gridView = mode == Screen.explore ? exploreView : 'unreviewed';
      if (screen == Screen.loading && animations) {
        loadDone = true;
        changed();
        await Future<void>.delayed(Motion.total + const Duration(milliseconds: 80));
      }
      screen = cutoff == null ? Screen.start : mode;
      changed();
      onScreen(true);
      _checkUpdate();
      _watchCards();
      support.start(() {
        if (!supporter) {
          supporter = true;
          _set('supporter', true);
        }
      }).then((_) => changed());
      _reschedule();
      runSync();
    } catch (e) {
      error = '$e';
      screen = Screen.error;
      changed();
    }
  }

  void _loadSettings(Map<String, Object?> m) {
    cutoff = (m['cutoff'] as num?)?.toInt();
    groupGap = (m['groupGap'] as num?)?.toInt() ?? 5;
    bursts = (m['bursts'] as bool?) ?? groupGap != 0;
    if (groupGap == 0) groupGap = 5;
    checkDefault = (m['burstChecked'] as bool?) ?? true;
    bestShot = (m['bestShot'] as bool?) ?? true;
    faceCloseUps = (m['faceCloseUps'] as bool?) ?? true;
    contentSearch = contentOn = (m['contentSearch'] as bool?) ?? true;
    autoTrash = (m['autoTrash'] as bool?) ?? true;
    gridAutoTrash = (m['gridAutoTrash'] as bool?) ?? false;
    newestFirst = (m['newestFirst'] as bool?) ?? false;
    supporter = (m['supporter'] as bool?) ?? false;
    customKeys = {
      for (final e in ((m['keys'] as Map?) ?? const {}).entries)
        '${e.key}': [for (final k in (e.value as List)) (k as num).toInt()],
    };
    importDir = (m['importDir'] as String?) ?? '';
    imported = ((m['imported'] as List?) ?? []).cast<String>().toSet();
    backedUp = ((m['backedUp'] as List?) ?? []).cast<String>().toSet();
    importedAs = ((m['importedAs'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', '$v'));
    importRename = (m['importRename'] as bool?) ?? false;
    importPattern = (m['importPattern'] as String?) ?? defaultImportPattern;
    importBackup = (m['importBackup'] as String?) ?? '';
    infoFields = ((m['photoInfo'] as List?)?.cast<String>() ?? ['date', 'time']).toSet();
    saveNote = setNote;
    knownShotValues = (field) {
      final n = <String, int>{};
      for (final i in items) {
        final v = field == 'camera' ? i.shot?.camera : i.shot?.lens;
        if (v != null) n[v] = (n[v] ?? 0) + 1;
      }
      return n.keys.toList()..sort((a, b) => n[b]!.compareTo(n[a]!));
    };
    saveRating = setRating;
    rotatePhotos = rotate;
    saveKeywords = setKeywords;
    saveLabel = setLabel;
    actionKeys = keysFor;
    ratingsOn = (m['ratings'] as bool?) ?? false;
    keywordsOn = (m['keywords'] as bool?) ?? false;
    xmpOn = (m['xmp'] as bool?) ?? true;
    labelsOn = (m['labels'] as bool?) ?? false;
    animations = (m['animations'] as bool?) ?? true;
    gridFrac = (m['gridFrac'] as num?)?.toDouble() ?? 0.4;
    thumbH = (m['thumbH'] as num?)?.toDouble() ?? 150;
    hidden = ((m['hiddenBuckets'] as List?) ?? []).cast<String>().toSet();
    immich = ImmichConfig.fromJson((m['immich'] as Map?)?.cast<String, Object?>());
    stores = {for (final d in storeDefs) d.key: StoreConfig.fromJson((m[d.key] as Map?)?.cast<String, Object?>())};
    google = GPhotosConfig.fromJson((m['google'] as Map?)?.cast<String, Object?>());
    googleRepairNote = (m['gphotosRepairNote'] as String?) ?? '';
    syncSkip = {
      for (final e in ((m['syncSkip'] as Map?) ?? {}).entries) '${e.key}': (e.value as List).cast<String>().toSet(),
    };
    freeUp = (m['freeUp'] as String?) ?? 'off';
    folders = ((m['folders'] as List?) ?? []).cast<String>();
    if (Platform.isMacOS) media.useFolders = m['source'] != 'library';
    // Apple albums are on unless turned off: filing into albums in Photos is the point on an Apple library.
    if (m['apple'] == null) stores = {...stores, 'apple': stores['apple']!.copyWith(enabled: true)};
  }

  /// The background upload task (no screen): load what's needed and sync once.
  Future<void> backgroundSync() async {
    _db ??= await Db.open();
    // No screen here: photo_manager's permission check needs one (it crashes), so skip it. Without access the photo
    // list comes back empty and nothing uploads.
    await media.skipPermissionCheck();
    final m = await db.allMeta();
    _loadSettings(m);
    if (!anyIntegration) return;
    // Winnow is open: it syncs by itself, and this would run on the same main thread as its screen (freezing it while
    // it loads the library).
    final seen = (m['onScreen'] as num?)?.toInt() ?? 0;
    if (DateTime.now().millisecondsSinceEpoch - seen < _onScreenFresh.inMilliseconds) return;
    _background = true;
    albums = [for (final j in await db.all('albums')) Album.fromJson(j)];
    _catchAll(m);
    await reload();
    if (await _appOnScreen()) return; // opened meanwhile
    await runSync();
  }

  static const _onScreenFresh = Duration(seconds: 90);
  Timer? _onScreenBeat;

  /// Winnow is on screen (or not): recorded every 30 s while it is, so the background upload stands down.
  Future<void> onScreen(bool on) async {
    if (!Platform.isAndroid || _db == null) return;
    _onScreenBeat?.cancel();
    _onScreenBeat = null;
    if (on) _onScreenBeat = Timer.periodic(const Duration(seconds: 30), (_) => _beat());
    await (on ? _beat() : db.setMeta('onScreen', 0));
  }

  Future<bool> _appOnScreen() async =>
      DateTime.now().millisecondsSinceEpoch - ((await db.getMeta<num>('onScreen'))?.toInt() ?? 0) < _onScreenFresh.inMilliseconds;

  Future<void> _beat() => db.setMeta('onScreen', DateTime.now().millisecondsSinceEpoch);

  /// On a computer: the folders being reviewed (searched with their subfolders).
  List<String> folders = [];

  Future<void> addFolder(String path) async {
    if (folders.contains(path)) return;
    folders = [...folders, path];
    await db.setMeta('folders', folders);
    if (screen == Screen.access) return init();
    await reload();
  }

  Future<void> removeFolder(String path) async {
    folders = folders.where((f) => f != path).toList();
    await db.setMeta('folders', folders);
    if (folders.isEmpty) return init();
    await reload();
  }

  /// Mac: review folders, or the Photos library. Each has its own start point (a library is asked for one).
  Future<void> setSource({required bool folders}) async {
    if (media.useFolders == folders) return;
    media.useFolders = folders;
    await db.setMeta('source', folders ? 'folders' : 'library');
    cutoff = null;
    await db.setMeta('cutoff', null);
    items = [];
    screen = Screen.loading;
    changed();
    await init();
  }

  Future<void> requestAccess() async {
    askedAccess = true;
    access = await media.requestAccess();
    if (access == Access.granted) {
      // Reading the library can take a while on a big phone: show the loading screen (with its progress) meanwhile.
      screen = Screen.loading;
      loadDone = false;
      changed();
      return init();
    }
    changed();
  }

  int _byOrder(Item a, Item b) => newestFirst ? b.taken.compareTo(a.taken) : a.taken.compareTo(b.taken);

  bool shown(Item i) => !hidden.contains(i.bucket);

  /// Belongs in the swipe queue: not decided, not before the start point, not in a hidden folder.
  bool inCull(Item i) => !decided.containsKey(i.id) && i.taken >= (cutoff ?? 0) && shown(i);

  Future<void> reload() async {
    final all = await media.loadItems(db, _sources, onProgress: (status) {
      if (screen != Screen.loading) return;
      loading = status;
      notifyListeners();
    });
    var records = {for (final j in await db.all('decisions')) DecisionRecord.fromJson(j)};
    if (await _refind(all, records)) records = {for (final j in await db.all('decisions')) DecisionRecord.fromJson(j)};
    _notes = {for (final j in await db.all('notes')) '${j['id']}': j};
    if (_scores.isEmpty) {
      for (final j in await db.all('bestshot')) {
        final s = ShotScore.fromJson(j);
        if (s != null) _scores['${j['id']}'] = s;
      }
    }
    _notesChanged();
    final map = {for (final r in records) r.id: r};
    final listed = {for (final i in all) i.id};
    // An item marked trashed that is still listed was restored from the system trash: review it again.
    for (final r in records) {
      if (r.decision == Decision.trash && listed.contains(r.id)) {
        map.remove(r.id);
        await db.remove('decisions', r.id);
      }
    }
    all.sort(_byOrder);
    items = all;
    byId = {for (final i in all) i.id: i};
    shotFieldsOn = media.useFolders;
    decided = map;
    final queued = {for (final i in queue) i.id};
    // Keep the current order (including "Later" moves). New photos join at the end oldest-first, at the front newest-first.
    final kept = queue.where((i) => listed.contains(i.id) && inCull(i)).toList();
    final fresh = all.where((i) => !queued.contains(i.id) && inCull(i)).toList();
    queue = newestFirst && kept.isNotEmpty ? [...fresh, ...kept] : [...kept, ...fresh];
    await _importSidecars();
    changed();
    // Not in the background upload: it shares the main thread with the app, and reading content is the app's job.
    if (!_background) _readContent();
  }

  /// Tables keyed by photo id (decisions first): moved together when a photo's id changes.
  List<String> get _photoTables =>
      ['decisions', 'uploads', 'gphotos', for (final d in storeDefs) d.key, 'notes', 'bestshot', 'content', 'prints'];

  /// Meta lists and maps keyed by photo id.
  static const _photoMetaLists = ['imported', 'backedUp', 'freed'];

  /// Ids are the phone's own: a new phone, or a backup restored onto one, gives every photo a new id. Decisions whose
  /// photo isn't here are matched by file name and time taken (to the second; by name alone when only one photo has
  /// it), and everything kept by id moves to the new one. Decisions without a name get this phone's name and time,
  /// so a later backup can be matched. Returns whether anything moved.
  Future<bool> _refind(List<Item> all, Set<DecisionRecord> records) async {
    if (media.useFolders) return false;
    final here = {for (final i in all) i.id: i};
    final fill = <String, Object?>{};
    for (final r in records) {
      final i = here[r.id];
      if (i != null && i.entity != null && (r.name != i.name || r.taken != i.taken)) {
        fill[r.id] = r.withPrint(i.name, i.taken).toJson();
      }
    }
    if (fill.isNotEmpty) await db.putAll('decisions', fill);
    final lost = [for (final r in records) if (!here.containsKey(r.id) && r.name != null && r.decision != Decision.trash) r];
    if (lost.isEmpty) return fill.isNotEmpty;
    final decided = {for (final r in records) r.id};
    final byPrint = <String, List<Item>>{};
    final byName = <String, List<Item>>{};
    for (final i in all) {
      if (i.entity == null || decided.contains(i.id)) continue;
      final n = i.name.toLowerCase();
      (byPrint['$n|${i.taken ~/ 1000}'] ??= []).add(i);
      (byName[n] ??= []).add(i);
    }
    final moves = <String, String>{};
    final taken = <String>{};
    for (final r in lost) {
      final n = r.name!.toLowerCase();
      final exact = r.taken == null ? null : byPrint['$n|${r.taken! ~/ 1000}'];
      final pick = exact != null && exact.length == 1
          ? exact.first
          : (byName[n]?.length == 1 && lost.where((o) => o.name!.toLowerCase() == n).length == 1 ? byName[n]!.first : null);
      if (pick == null || !taken.add(pick.id)) continue;
      moves[r.id] = pick.id;
    }
    if (moves.isEmpty) return fill.isNotEmpty;
    for (final t in _photoTables) {
      await db.rekey(t, moves);
    }
    for (final k in _photoMetaLists) {
      final l = await db.getMeta<List>(k);
      if (l != null) await db.setMeta(k, [for (final id in l) moves['$id'] ?? '$id']);
    }
    imported = {for (final id in imported) moves[id] ?? id};
    backedUp = {for (final id in backedUp) moves[id] ?? id};
    final as = await db.getMeta<Map>('importedAs');
    if (as != null) {
      importedAs = as.map((k, v) => MapEntry(moves['$k'] ?? '$k', '$v'));
      await db.setMeta('importedAs', importedAs);
    }
    refound = moves.length;
    return true;
  }

  /// Rebuilds kept photos from Immich (for a new phone whose backup had no file names, or none): each photo in an
  /// album Winnow knows there is matched to this phone's by file name (and time taken when several
  /// share it), and marked kept in that album, recorded as already uploaded. Photos already decided here are left.
  /// Trashed ones aren't anywhere to recover from.
  Future<({int kept, int seen})> recoverFromImmich({void Function(String)? onStatus}) async {
    if (sync.running) throw Exception('Wait for the upload to finish first');
    if (!_immichOn) throw Exception('Set up Immich first');
    final mine = [for (final i in items) if (i.entity != null && !decided.containsKey(i.id)) i];
    final byName = <String, List<Item>>{};
    for (final i in mine) {
      (byName[i.name.toLowerCase()] ??= []).add(i);
    }
    final used = <String>{};
    Item? match(String name, int taken) {
      final c = [for (final i in byName[name.toLowerCase()] ?? const <Item>[]) if (!used.contains(i.id)) i];
      if (c.length <= 1) return c.firstOrNull;
      for (final within in [2000, 36 * 3600 * 1000]) {
        final near = [for (final i in c) if ((i.taken - taken).abs() <= within) i];
        if (near.length == 1) return near.first;
      }
      return null;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final decisions = <String, Object?>{}, uploads = <String, Object?>{};
    var seen = 0;
    void take(Item i, Album a) {
      used.add(i.id);
      decisions[i.id] =
          DecisionRecord(id: i.id, decision: Decision.keep, decidedAt: now, albumId: a.id, name: i.name, taken: i.taken).toJson();
    }

    final api = ImmichApi(immich);
    for (final a in albums.where((a) => a.immichAlbumId != null)) {
      onStatus?.call('Immich: ${albumTitle(a)}…');
      int? next = 1;
      while (next != null) {
        final res = await api.call('POST', '/search/metadata', {'page': next, 'size': 1000, 'albumIds': [a.immichAlbumId]}) as Map;
        final page = res['assets'] as Map;
        for (final j in (page['items'] as List).cast<Map>()) {
          seen++;
          final when = DateTime.tryParse('${j['fileCreatedAt']}')?.millisecondsSinceEpoch ?? 0;
          final i = match('${j['originalFileName']}', when);
          if (i == null) continue;
          take(i, a);
          uploads[i.id] = UploadRecord(id: i.id, assetId: j['id'] as String, uploadedAt: now, syncedAlbumId: a.id).toJson();
        }
        next = int.tryParse('${page['nextPage']}');
      }
    }
    await db.putAll('decisions', decisions);
    await db.putAll('uploads', uploads);
    queue = [];
    await reload();
    await _datedUse();
    return (kept: decisions.length, seen: seen);
  }

  /// Albums with photos but no recorded use (filed by Recover from Immich, or another phone's decisions): last used
  /// as of their newest photo, so they sort among the rest instead of last.
  Future<void> _datedUse() async {
    final newest = <String, int>{};
    for (final r in decided.values) {
      final i = byId[r.id];
      if (r.decision != Decision.keep || r.albumId == null || i == null) continue;
      if (i.taken > (newest[r.albumId!] ?? 0)) newest[r.albumId!] = i.taken;
    }
    final fixed = <String, Object?>{};
    for (final a in albums) {
      final t = newest[a.id];
      if (a.lastUsedAt != 0 || a.monthly || t == null) continue;
      a.lastUsedAt = t;
      fixed[a.id] = a.toJson();
    }
    if (fixed.isEmpty) return;
    await db.putAll('albums', fixed);
    changed();
  }

  /// How many decisions [_refind] last matched to this phone's photos (shown once).
  int refound = 0;

  Future<void> chooseStart(int from) async {
    cutoff = from;
    await db.setMeta('cutoff', from);
    queue = [];
    await reload();
    screen = mode = Screen.cull;
    changed();
  }

  // ---------------------------------------------------------------- descriptions

  /// Descriptions ("First walk, Prospect Park") by photo id: {id, text, synced: {service: the text it last got}}.
  Map<String, Map<String, Object?>> _notes = {};

  String noteFor(String id) => (_notes[id]?['text'] as String?) ?? '';

  // A photo's details, in the `notes` table by photo id: its description ('text'), star rating ('rating', 1–5) and
  // keywords ('keywords'), and what each service last got ('synced': service -> description, 'service.rating' ->
  // rating, 'service.keywords' -> keywords joined by newlines).

  void _notesChanged() {
    photoNotes = {
      for (final e in _notes.entries)
        if ((e.value['text'] as String? ?? '').isNotEmpty) e.key: e.value['text'] as String,
    };
    photoRatings = {
      for (final e in _notes.entries)
        if (_rating(e.value) > 0) e.key: _rating(e.value),
    };
    photoKeywords = {
      for (final e in _notes.entries)
        if (_keywords(e.value).isNotEmpty) e.key: _keywords(e.value),
    };
    photoLabels = {
      for (final e in _notes.entries)
        if (_label(e.value).isNotEmpty) e.key: _label(e.value),
    };
  }

  static String _label(Map<String, Object?> n) => n['label'] as String? ?? '';

  static int _rating(Map<String, Object?> n) => (n['rating'] as num?)?.toInt() ?? 0;
  static List<String> _keywords(Map<String, Object?> n) => ((n['keywords'] as List?) ?? const []).cast<String>();

  Future<void> _saveDetails(String id, Map<String, Object?> change) async {
    var was = _notes[id] ?? {'id': id, 'text': ''};
    final item = media.useFolders && xmpOn ? byId[id] : null;
    // A sidecar edited elsewhere since the last scan: take that in first, so writing this change keeps it.
    if (item != null && desktopFeatures != null) {
      try {
        final x = (await desktopFeatures!.readSidecars([item], db))[id];
        if (x != null) was = {...was, ..._sidecarChange(was, x)};
      } catch (_) {}
    }
    final n = <String, Object?>{...was, ...change, 'synced': {...?(was['synced'] as Map?)}};
    _notes = {..._notes, id: n};
    _notesChanged();
    await db.put('notes', id, n);
    changed();
    scheduleSync();
    // On a computer, into the photo's .xmp sidecar too, for Lightroom, darktable and the rest.
    if (item != null) {
      try {
        await desktopFeatures?.writeSidecar(item, text: n['text'] as String? ?? '', rating: _rating(n), keywords: _keywords(n), label: _label(n));
      } catch (e) {
        sync = SyncStatus(done: sync.done, waitingWifi: sync.waitingWifi, pending: sync.pending, error: 'XMP sidecar: $e');
        changed();
      }
    }
  }

  Future<void> setNote(String id, String text) async {
    text = text.trim();
    if ((_notes[id]?['text'] as String? ?? '') == text) return;
    await _saveDetails(id, {'text': text});
  }

  /// [stars] 1–5, or 0 to clear; the same rating again clears it (so a key or a tap toggles).
  Future<void> setRating(String id, int stars) async {
    final was = _notes[id] == null ? 0 : _rating(_notes[id]!);
    await _saveDetails(id, {'rating': stars == was ? 0 : stars.clamp(0, 5)});
  }

  /// A color label ('' clears); the same one again clears it.
  Future<void> setLabel(String id, String label) async {
    final was = _notes[id] == null ? '' : _label(_notes[id]!);
    await _saveDetails(id, {'label': label == was ? '' : label});
  }

  /// Labels [items]; if they all have [label], clears it.
  Future<void> label(List<Item> items, String label) async {
    if (items.isEmpty) return;
    final all = items.every((i) => photoLabels[i.id] == label);
    for (final i in items) {
      if ((photoLabels[i.id] == label) == all) await setLabel(i.id, label);
    }
  }

  Future<void> setLabelsOn(bool on) async {
    labelsOn = on;
    await _set('labels', on);
    if (on) await _importSidecars(all: true);
    changed();
  }

  /// Trimmed, without empties or repeats (ignoring case).
  static List<String> _cleanKeywords(Iterable<String> keywords) {
    final clean = <String>[];
    for (final k in keywords.map((k) => k.trim()).where((k) => k.isNotEmpty)) {
      if (!clean.any((c) => c.toLowerCase() == k.toLowerCase())) clean.add(k);
    }
    return clean;
  }

  Future<void> setKeywords(String id, List<String> keywords) async {
    final clean = _cleanKeywords(keywords);
    if ((_notes[id] == null ? const <String>[] : _keywords(_notes[id]!)).join('\n') == clean.join('\n')) return;
    await _saveDetails(id, {'keywords': clean});
  }

  Future<void> setRatingsOn(bool on) async {
    ratingsOn = on;
    await _set('ratings', on);
    if (on) await _importSidecars(all: true);
    changed();
  }

  /// On a computer: read ratings, labels, keywords and descriptions from each photo's .xmp sidecar, and write them
  /// into it.
  bool xmpOn = true;

  Future<void> setXmpOn(bool on) async {
    xmpOn = on;
    await _set('xmp', on);
    if (on) await _importSidecars(all: true);
    changed();
  }

  /// Takes in what photos' .xmp sidecars say (set in Lightroom, Capture One, darktable…): a sidecar Winnow reads for
  /// the first time ([all]: every one) only fills in what the photo has nothing for here; one changed since it was
  /// last read replaces it. Only the details that are on (description always). Not written back to the sidecar; the
  /// integrations get it at the next sync.
  Future<void> _importSidecars({bool all = false}) async {
    final d = desktopFeatures;
    if (d == null || !media.useFolders || !xmpOn) return;
    final Map<String, SidecarDetails> found;
    try {
      found = await d.readSidecars(items, db, all: all);
    } catch (_) {
      return;
    }
    final rows = <String, Map<String, Object?>>{};
    for (final MapEntry(key: id, value: x) in found.entries) {
      final was = _notes[id] ?? {'id': id, 'text': ''};
      final change = _sidecarChange(was, x);
      if (change.isNotEmpty) rows[id] = {...was, ...change, 'synced': {...?(was['synced'] as Map?)}};
    }
    if (rows.isEmpty) return;
    _notes = {..._notes, ...rows};
    _notesChanged();
    await db.putAll('notes', rows);
    changed();
    scheduleSync();
  }

  /// What sidecar details [x] change in note [was]. First read: only what's in the sidecar and missing here. Changed
  /// since: the sidecar's, cleared ones too. Only the details that are on (description always).
  Map<String, Object?> _sidecarChange(Map<String, Object?> was, SidecarDetails x) {
    final keywords = _cleanKeywords(x.keywords);
    bool take(bool fromEmpty, bool hereEmpty) => !x.first || (!fromEmpty && hereEmpty);
    return {
      if (take(x.text.isEmpty, (was['text'] as String? ?? '').isEmpty) && x.text != (was['text'] ?? '')) 'text': x.text,
      if (ratingsOn && take(x.rating == 0, _rating(was) == 0) && x.rating != _rating(was)) 'rating': x.rating,
      if (labelsOn && take(x.label.isEmpty, _label(was).isEmpty) && x.label != _label(was)) 'label': x.label,
      if (keywordsOn && take(keywords.isEmpty, _keywords(was).isEmpty) && keywords.join('\n') != _keywords(was).join('\n'))
        'keywords': keywords,
    };
  }

  /// Rates [items] (the photo on screen, or what's selected in the grid); if they all have [stars], clears it.
  Future<void> rate(List<Item> items, int stars) async {
    if (items.isEmpty) return;
    final all = items.every((i) => photoRatings[i.id] == stars);
    for (final i in items) {
      if ((photoRatings[i.id] == stars) == all) await setRating(i.id, stars);
    }
  }

  /// Turns [items] by [turns] quarter turns clockwise (negative: anticlockwise), losslessly, in the files
  /// themselves. Returns what the user should know, or null: ones that couldn't be turned, and the services already
  /// holding a copy (those keep the old orientation; uploading again would make a duplicate).
  Future<String?> rotate(List<Item> items, int turns) async {
    // Videos only on a computer (their header's rotation); on the phone, photos.
    final photos = items.where((i) => !i.isVideo || media.canRotate(i)).toList();
    if (photos.isEmpty) return items.isEmpty ? null : "Videos can't be rotated here";
    var not = 0, denied = false;
    final done = <Item>[];
    for (final i in photos) {
      try {
        final r = await media.rotate(i, turns);
        if (r == 'ok') {
          done.add(i);
        } else {
          not++;
          denied |= r == 'denied';
        }
      } catch (_) {
        not++;
      }
    }
    if (done.isNotEmpty) changed();
    final msgs = <String>[];
    if (not > 0) {
      msgs.add(denied
          ? "Winnow wasn't allowed to change ${not == 1 ? 'that photo' : '$not photos'}"
          : media.appleLibrary
              ? "Rotating photos in the Photos library isn't supported yet: rotate ${not == 1 ? 'it' : 'them'} in Photos"
              : "${not == 1 ? "That photo" : "$not photos"} can't be rotated without re-encoding (HEIC and some other formats)");
    }
    final held = await _holders(done);
    if (held.isNotEmpty) msgs.add('Copies already in ${held.join(', ')} keep the old orientation');
    return msgs.isEmpty ? null : msgs.join('. ');
  }

  /// The services that already hold a copy of any of [items].
  Future<List<String>> _holders(List<Item> items) async {
    if (items.isEmpty) return const [];
    final ids = {for (final i in items) i.id};
    final out = <String>[];
    if (_immichOn && (await db.all('uploads')).any((j) => ids.contains(UploadRecord.fromJson(j).id))) out.add('Immich');
    if (_googleOn && (await _gRecords()).keys.any(ids.contains)) out.add('Google Photos');
    for (final d in _storesOn) {
      final has = d.isAlbums ? (await _albumRecords(d.key)).keys.any(ids.contains) : (await _files(d.key)).keys.any(ids.contains);
      if (has) out.add(d.label);
    }
    return out;
  }

  Future<void> setKeywordsOn(bool on) async {
    keywordsOn = on;
    await _set('keywords', on);
    if (on) await _importSidecars(all: true);
    changed();
  }

  /// What a service shows as a photo's description: Google Photos has no keywords, so they go on the end.
  String _textFor(String service, Map<String, Object?> n) {
    final text = n['text'] as String? ?? '';
    final ks = _keywords(n);
    if (service != 'google' || ks.isEmpty) return text;
    return [if (text.isNotEmpty) text, 'Keywords: ${ks.join(', ')}'].join('\n\n');
  }

  /// Descriptions [service] doesn't have yet (new, changed or cleared): photo id -> text.
  Map<String, String> _notesFor(String service) => {
        for (final e in _notes.entries)
          if (((e.value['synced'] as Map?)?[service] ?? '') != _textFor(service, e.value)) e.key: _textFor(service, e.value),
      };

  /// Ratings [service] doesn't have yet: photo id -> stars (0 = cleared).
  Map<String, int> _ratingsFor(String service) => {
        for (final e in _notes.entries)
          if (((e.value['synced'] as Map?)?['$service.rating'] ?? 0) != _rating(e.value)) e.key: _rating(e.value),
      };

  /// Labels [service] doesn't have yet: photo id -> (now, what it had); '' is none.
  Map<String, (String, String)> _labelsFor(String service) => {
        for (final e in _notes.entries)
          if (((e.value['synced'] as Map?)?['$service.label'] ?? '') != _label(e.value))
            e.key: (_label(e.value), '${(e.value['synced'] as Map?)?['$service.label'] ?? ''}'),
      };

  /// Keywords [service] doesn't have yet: photo id -> (now, what it had).
  Map<String, (List<String>, List<String>)> _keywordsFor(String service) => {
        for (final e in _notes.entries)
          if (((e.value['synced'] as Map?)?['$service.keywords'] ?? '') != _keywords(e.value).join('\n'))
            e.key: (
              _keywords(e.value),
              '${(e.value['synced'] as Map?)?['$service.keywords'] ?? ''}'.split('\n').where((k) => k.isNotEmpty).toList(),
            ),
      };

  Future<void> _noteSynced(String service, String id, Object value, {String field = ''}) async {
    final n = _notes[id];
    if (n == null) return;
    n['synced'] = {...?(n['synced'] as Map?), field.isEmpty ? service : '$service.$field': value};
    await db.put('notes', id, n);
  }

  int countSince(int from) => items.where((i) => i.taken >= from).length;

  // ---------------------------------------------------------------- swipe screen

  List<Item> get group => _cached('group', _group);

  List<Item> _group() {
    final p = pinned;
    if (p != null) {
      final rest = queue.where((i) => p.contains(i.id)).toList();
      if (rest.isNotEmpty) return rest;
    }
    final g = <Item>[];
    for (final item in queue) {
      final last = g.lastOrNull;
      if (last != null &&
          (!bursts || (item.taken - last.taken).abs() > groupGap * 1000 || g.length >= groupMax)) {
        break;
      }
      g.add(item);
    }
    return g;
  }

  Item? get current {
    final g = group;
    if (g.isEmpty) return null;
    return g[focus.clamp(0, g.length - 1)];
  }

  bool get isGroup => group.length > 1;

  /// Checked photos of the burst on screen; empty for a single photo.
  Set<String> get selected => _cached('selected', _selected);

  Set<String> _selected() {
    final g = group;
    if (g.length < 2) return {};
    return {for (final i in g) if (checkDefault != flipped.contains(i.id)) i.id};
  }

  /// Burst buttons: all (or none) checked = the whole burst; else the checked ones, and (setting) the rest the other way.
  bool get burstAll {
    final n = selected.length;
    return isGroup && (n == 0 || n == group.length);
  }

  int get burstRest => isGroup && !burstAll && autoTrash ? group.length - selected.length : 0;

  void toggleCheck(String id) {
    flipped = {...flipped};
    if (!flipped.remove(id)) flipped.add(id);
    changed();
  }

  /// Checks (or unchecks) every photo of the burst on screen.
  void setAllChecked(bool on) {
    final ids = {for (final i in group) i.id};
    flipped = on == checkDefault ? {} : ids;
    changed();
  }

  void setFocus(int i) {
    focus = i;
    changed();
  }

  /// Measured photos (best.dart), by id; kept in the `bestshot` table.
  final _scores = <String, ShotScore>{};
  final _scoring = <String>{};

  /// The best photo of burst [g] and why, once its photos are measured (null until then, when best shot is off, or
  /// when none is clearly ahead). Measuring starts on the first call.
  ({String id, String reason})? bestOf(List<Item> g) {
    if (!bestShot || g.length < 2) return null;
    final todo = g.where((i) => !i.isVideo && !_scores.containsKey(i.id)).toList();
    if (todo.isNotEmpty) {
      _measure(todo);
      return null;
    }
    final p = bestOfScores([for (final i in g) _scores[i.id]]);
    return p == null ? null : (id: g[p.index].id, reason: p.reason);
  }

  /// What each photo of burst [g] does best, by id ([standouts]), leaving out the overall best (its badge says why);
  /// empty until measured or when best shot is off.
  Map<String, List<String>> standoutsOf(List<Item> g) {
    if (!bestShot || g.length < 2 || g.any((i) => !i.isVideo && !_scores.containsKey(i.id))) return const {};
    final best = bestOf(g)?.id;
    return {
      for (final MapEntry(:key, :value) in standouts([for (final i in g) _scores[i.id]]).entries)
        if (g[key].id != best) g[key].id: value,
    };
  }

  /// What's wrong with each photo of burst [g], by id ([flaws]); empty until measured or when best shot is off.
  Map<String, List<String>> flawsOf(List<Item> g) {
    if (!bestShot || g.length < 2 || g.any((i) => !i.isVideo && !_scores.containsKey(i.id))) return const {};
    return {for (final MapEntry(:key, :value) in flaws([for (final i in g) _scores[i.id]]).entries) g[key].id: value};
  }

  /// The grid's bursts by photo id: photos next to each other within the burst gap (up to [groupMax]), as review
  /// groups them; only bursts of two or more, and none when best shot or bursts are off.
  Map<String, List<Item>> get _gridBursts => _cached('gridBursts', () {
        final out = <String, List<Item>>{};
        if (!bestShot || !bursts) return out;
        var g = <Item>[];
        void close() {
          if (g.length >= 2) {
            for (final i in g) {
              out[i.id] = g;
            }
          }
        }

        for (final i in backlog) {
          final last = g.lastOrNull;
          if (last != null && ((i.taken - last.taken).abs() > groupGap * 1000 || g.length >= groupMax)) {
            close();
            g = [];
          }
          g.add(i);
        }
        close();
        return out;
      });

  /// Burst labels of grid photos, worked out once per change.
  final _gridLabels = <String, ShotLabels>{};
  int _gridLabelsRev = -1;

  /// The grid (or its full-screen view) photo's labels within its burst, as review shows them; null outside a burst,
  /// with best shot off, or until its burst is measured (which this starts, in the background).
  ShotLabels? gridLabels(Item item) {
    final g = _gridBursts[item.id];
    if (g == null) return null;
    if (_gridLabelsRev != _rev) {
      _gridLabels.clear();
      _gridLabelsRev = _rev;
    }
    final hit = _gridLabels[item.id];
    if (hit != null) return hit;
    if (g.any((i) => !i.isVideo && !_scores.containsKey(i.id))) {
      _wantMeasured(g);
      return null;
    }
    final best = bestOf(g), strong = standoutsOf(g), bad = flawsOf(g);
    for (final i in g) {
      _gridLabels[i.id] = (best: best?.id == i.id ? best!.reason : null, strong: strong[i.id], bad: bad[i.id]);
    }
    return _gridLabels[item.id];
  }

  /// Grid bursts waiting to be measured, the latest asked for last (measured first: it's the one on screen).
  final _wanted = <List<Item>>[];
  bool _measuringWanted = false;

  void _wantMeasured(List<Item> g) {
    if (_wanted.contains(g)) return;
    _wanted.add(g);
    // Long scrolled past: dropped (they're asked for again if they come back on screen).
    if (_wanted.length > 30) _wanted.removeAt(0);
    if (!_measuringWanted) _measureWanted();
  }

  Future<void> _measureWanted() async {
    _measuringWanted = true;
    try {
      while (_wanted.isNotEmpty) {
        await _measure([for (final i in _wanted.removeLast()) if (!i.isVideo && !_scores.containsKey(i.id)) i]);
      }
    } finally {
      _measuringWanted = false;
    }
  }

  Future<void> _measure(List<Item> items) async {
    final todo = items.where((i) => _scoring.add(i.id)).toList();
    if (todo.isEmpty) return;
    final rows = <String, Object?>{};
    for (final i in todo) {
      final s = await scoreOf(i);
      // Unreadable: a zero score, so the burst still gets a pick from the rest (and it isn't tried again).
      _scores[i.id] = s ?? const ShotScore(0, 0);
      if (s != null) rows[i.id] = s.toJson(i.id);
    }
    _scoring.removeAll(todo);
    if (rows.isNotEmpty && _db != null) await db.putAll('bestshot', rows);
    changed();
  }

  /// The queue position up to which [measureAhead] has looked, so it only works when the queue moves on.
  String? _aheadFrom;

  /// Measures the next bursts in the queue in the background (up to about a dozen photos past the one on screen),
  /// so their Best badge is there when they come up. Called by the review screen as it draws.
  void measureAhead() {
    if (!bestShot || !bursts || queue.isEmpty) return;
    final g = group;
    if (g.isEmpty || g.last.id == _aheadFrom) return;
    _aheadFrom = g.last.id;
    final at = queue.indexOf(g.last);
    if (at < 0) return;
    final gap = groupGap * 1000;
    final todo = <Item>[];
    for (var k = at + 1; k < queue.length && k <= at + 40 && todo.length < 12; k++) {
      final i = queue[k];
      // In a burst: within the gap of the photo before or after it (not counting the one on screen).
      final near = (k - 1 > at && (i.taken - queue[k - 1].taken).abs() <= gap) ||
          (k + 1 < queue.length && (queue[k + 1].taken - i.taken).abs() <= gap);
      if (near && !i.isVideo && !_scores.containsKey(i.id)) todo.add(i);
    }
    if (todo.isNotEmpty) _measure(todo);
  }

  /// Checks only the burst's best photo (and shows it), so Keep keeps it and, with "unchecked get the opposite",
  /// deletes the rest; undoable like any burst decision.
  void pickBest() {
    final g = group;
    final best = bestOf(g);
    if (best == null) return;
    flipped = {for (final i in g) if ((i.id == best.id) != checkDefault) i.id};
    focus = g.indexWhere((i) => i.id == best.id);
    changed();
  }

  /// Cull to N in the grid: measuring progress (null when not running); [_cullStop] ends it early.
  ({int done, int total})? culling;
  bool _cullStop = false;

  /// The photos the last Best N picked from: Invert stays within them.
  Set<String> _cullPool = {};

  /// What "Best N" picks from: the selection when two or more are selected, else every photo the grid shows.
  List<Item> get cullPool => [for (final i in gridSel.length >= 2 ? gridChosen : backlog) if (!i.isVideo) i];

  /// Selects the best [n] of [cullPool] (best.dart's cullTo: each scene's best first; a scene is a burst, by the
  /// burst gap), measuring what isn't yet; the rest can then be deleted with Invert. Nothing is filed or deleted here.
  Future<void> selectBest(int n) async {
    if (culling != null) return;
    final pool = cullPool..sort((a, b) => a.taken.compareTo(b.taken));
    final todo = pool.where((i) => !_scores.containsKey(i.id)).toList();
    _cullStop = false;
    culling = (done: 0, total: todo.length);
    changed();
    for (var k = 0; k < todo.length && !_cullStop; k += 10) {
      await _measure(todo.sublist(k, min(k + 10, todo.length)));
      culling = (done: min(k + 10, todo.length), total: todo.length);
      changed();
    }
    final stopped = _cullStop;
    culling = null;
    if (stopped) {
      changed();
      return;
    }
    final pick = cullTo([for (final i in pool) (i.taken, _scores[i.id])], n, gapMs: max(1, groupGap) * 1000);
    gridSel = {for (final k in pick) pool[k].id};
    _cullPool = {for (final i in pool) i.id};
    changed();
  }

  void stopCull() => _cullStop = true;

  /// Selects the grid's other photos instead; right after Best N, the others it picked from (the ones to delete).
  void invertGrid() {
    final within = gridSel.isNotEmpty && _cullPool.containsAll(gridSel);
    gridSel = {for (final i in backlog) if (!gridSel.contains(i.id) && (!within || _cullPool.contains(i.id))) i.id};
    changed();
  }

  // ---------------------------------------------------------------- content search

  /// What each photo shows (clip.dart), by id; kept in the `content` table. Read in the background, newest first.
  final _content = <String, Content>{};
  bool _contentLoaded = false, _contentRunning = false;

  /// Photos that couldn't be read this run (not tried again until the next).
  final _contentFailed = <String>{};

  /// Reading progress (null when not reading).
  ({int done, int total})? contentIndexing;

  /// Why content reading is paused (shown with its progress), or null while it reads.
  String? contentWaiting;

  /// On a phone, the first read of a whole library is heavy: it runs only while charging or above 30% battery
  /// (at low charge a burst of work can make the phone shut down), and waits while a video plays.
  Future<bool> _contentGo() async {
    if (videosPlaying.isNotEmpty) return _contentWait('while a video plays');
    if (media.desktop) return _contentWait(null);
    try {
      final b = Battery();
      final state = await b.batteryState;
      if (state == BatteryState.charging || state == BatteryState.full) return _contentWait(null);
      if (await b.batteryLevel < 30) return _contentWait('until the phone charges (battery under 30%)');
    } catch (_) {
      // No battery reading (an emulator, say): carry on.
    }
    return _contentWait(null);
  }

  bool _contentWait(String? why) {
    if (why != contentWaiting) {
      contentWaiting = why;
      changed();
    }
    return why == null;
  }


  /// Search vectors, and which photos match each, by search.
  final _queryVecs = <String, Float32List?>{};
  final _matches = <String, Map<String, bool>>{};

  bool? _shows(String id, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return null;
    if (!_queryVecs.containsKey(q)) {
      _queryVecs[q] = null;
      queryVector(q).then((v) {
        if (v == null) return;
        _queryVecs[q] = v;
        changed();
      });
      return null;
    }
    final v = _queryVecs[q];
    final c = _content[id];
    if (v == null || c == null) return null;
    return (_matches[q] ??= {})[id] ??= c.matches(v);
  }

  /// The automatic tags of [item] (empty when off or not read yet).
  List<String> tagsOf(Item item) => contentSearch ? _content[item.id]?.tags ?? const [] : const [];

  Future<void> setContentSearch(bool on) async {
    contentSearch = contentOn = on;
    changed();
    await _set('contentSearch', on);
    if (on) _readContent();
  }

  /// Reads what the photos show, a few at a time in the background, until all are read or it's turned off.
  Future<void> _readContent() async {
    showsMatch = _shows;
    if (!contentSearch || _contentRunning || _db == null) return;
    _contentRunning = true;
    try {
      if (!_contentLoaded) {
        for (final j in await db.all('content')) {
          final c = Content.fromJson(j);
          if (c != null) _content['${j['id']}'] = c;
        }
        _contentLoaded = true;
        _syncTags();
        changed();
      }
      var left = [
        for (final i in items)
          if (!i.isVideo && !_content.containsKey(i.id) && !_contentFailed.contains(i.id)) i,
      ]..sort((a, b) => b.taken.compareTo(a.taken));
      if (left.isEmpty || await clipNets() == null) return;
      final total = left.length;
      var done = 0, shown = DateTime.now();
      contentIndexing = (done: 0, total: total);
      changed();
      while (contentSearch && left.isNotEmpty) {
        if (!await _contentGo()) {
          await Future<void>.delayed(const Duration(seconds: 20));
          continue;
        }
        final batch = left.take(8).toList();
        left = left.sublist(batch.length);
        final px = [for (final i in batch) await _contentPixels(i)];
        final got = await contentOf(px);
        final rows = <String, Object?>{};
        for (final (k, i) in batch.indexed) {
          final c = got[k];
          if (c == null) {
            _contentFailed.add(i.id);
            continue;
          }
          _content[i.id] = c;
          rows[i.id] = c.toJson(i.id);
        }
        if (rows.isNotEmpty) await db.putAll('content', rows);
        done += batch.length;
        contentIndexing = (done: done, total: total);
        // Redraw now and then, not on every batch (each redraw re-runs the filter).
        if (DateTime.now().difference(shown).inSeconds >= 2 || left.isEmpty) {
          shown = DateTime.now();
          _syncTags();
          changed();
        }
      }
    } catch (_) {
      // Leave what's read; the next load carries on.
    } finally {
      _contentRunning = false;
      contentIndexing = null;
      contentWaiting = null;
      _syncTags();
      changed();
    }
  }

  void _syncTags() => photoTags = {for (final MapEntry(:key, :value) in _content.entries) if (value.tags.isNotEmpty) key: value.tags};

  /// RGBA of [item]'s thumbnail with its short side about 224 px (null when it can't be read).
  Future<(Uint8List, int, int)?> _contentPixels(Item item) async {
    try {
      final bytes = await media.thumbBytes(item, 448, 448);
      if (bytes == null) return null;
      final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
      final desc = await ui.ImageDescriptor.encoded(buf);
      final short = min(desc.width, desc.height);
      final s = short > 224 ? 224 / short : 1.0;
      final codec = await desc.instantiateCodec(targetWidth: (desc.width * s).round(), targetHeight: (desc.height * s).round());
      final img = (await codec.getNextFrame()).image;
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final out = data == null ? null : (data.buffer.asUint8List(), img.width, img.height);
      img.dispose();
      codec.dispose();
      desc.dispose();
      buf.dispose();
      return out;
    } catch (_) {
      return null;
    }
  }

  /// The faces found in [item] (best.dart, faces.dart), once it's measured; empty when none or not yet.
  List<Face> facesOf(Item item) => _scores[item.id]?.faces ?? const [];

  Future<void> toggleFaceCloseUps() {
    faceCloseUps = !faceCloseUps;
    changed();
    return _set('faceCloseUps', faceCloseUps);
  }

  Future<void> setBestShot(bool on) {
    bestShot = on;
    changed();
    return _set('bestShot', on);
  }

  List<Item> get pendingTrash =>
      _cached('trash', () => [for (final i in items) if (decided[i.id]?.decision == Decision.pendingTrash) i]);

  /// When the photos in each album were taken (for "is this album near the photo's date").
  Map<String, List<int>> get _albumTimes => _cached('albumTimes', () {
        final out = <String, List<int>>{};
        for (final r in decided.values) {
          final t = r.albumId == null ? null : byId[r.id]?.taken;
          if (t != null) out.putIfAbsent(r.albumId!, () => []).add(t);
        }
        return out;
      });

  // ---------------------------------------------------------------- albums

  /// Year or month catch-alls: as set, else by year unless month albums are already in use (an older install).
  void _catchAll(Map<String, Object?> m) =>
      byYear = switch (m['catchAll']) { 'year' => true, 'month' => false, _ => !albums.any((a) => a.monthly) };

  Future<void> setCatchAll({required bool year}) async {
    byYear = year;
    await _set('catchAll', year ? 'year' : 'month');
  }

  int get _monthUsed => albums.where((a) => a.monthly).fold(0, (m, a) => max(m, a.lastUsedAt));

  int _catchStart(int t, bool year) => year ? startOfYear(t) : startOfMonth(t);

  Album? _catchFound(int t, bool year) {
    final start = _catchStart(t, year);
    return albums.where((a) => a.monthly && !a.retired && a.yearly == year && a.start == start).firstOrNull;
  }

  /// The catch-all album for [t] (its year's or month's), or a stand-in (id [monthAlbumId]) until the first photo is
  /// filed into it.
  Album monthChip(int t) =>
      _catchFound(t, byYear) ??
      Album(
          id: monthAlbumId,
          name: '',
          start: _catchStart(t, byYear),
          end: byYear ? endOfYear(t) : endOfMonth(t),
          createdAt: 0,
          lastUsedAt: _monthUsed,
          monthly: true,
          yearly: byYear);

  /// Albums by last use; the month album sits wherever its last use puts it. New, unused albums sort by creation.
  List<Album> recentFor(int? t) {
    final list = albums.where((a) => !a.monthly && !_dormant(a)).toList();
    if (t != null) list.add(monthChip(t));
    int key(Album a) => a.monthly ? _monthUsed : (a.lastUsedAt != 0 ? a.lastUsedAt : a.createdAt);
    list.sort((a, b) => key(b).compareTo(key(a)));
    return list;
  }

  /// Found in an integration and never used: offered when its dates match the photo's, or in search.
  bool _dormant(Album a) => a.pulled && a.lastUsedAt == 0 && (albumCounts[a.id] ?? 0) == 0;

  bool _near(Album a, int t) => (_albumTimes[a.id] ?? const []).any((x) => (x - t).abs() <= near);

  /// When an album starts: its start date, else the day of its oldest photo (null: undated and empty).
  int? _albumStart(Album a) {
    if (a.start != null) return a.start;
    final times = _albumTimes[a.id];
    if (times == null || times.isEmpty) return null;
    final d = DateTime.fromMillisecondsSinceEpoch(times.reduce(min));
    return DateTime(d.year, d.month, d.day).millisecondsSinceEpoch;
  }

  /// Starts after the photo was taken, so it isn't offered for it (search still finds it).
  bool _after(Album a, int? t) {
    if (t == null || a.monthly) return false;
    final s = _albumStart(a);
    return s != null && s > t;
  }

  /// Dated, and its dates start after the photo was taken: left out of the bar (search still finds it). An undated
  /// album's start is only a guess from its oldest photo, so it stays.
  bool _datedAfter(Album a, int? t) => t != null && !a.monthly && a.start != null && a.start! > t;

  /// Every album search can find (the bar shows only some): all but retired month albums and the catch-alls, which
  /// the bar's month chip stands for.
  List<Album> get searchAlbums => [
        for (final a in albums)
          if (!a.retired && !a.monthly) a,
      ];

  /// Its dates overlap the photo's month, or it holds a photo from that month.
  bool _inMonth(Album a, int t) {
    final lo = startOfMonth(t), hi = endOfMonth(t);
    if (a.start != null && a.start! <= hi && (a.end ?? a.start!) >= lo) return true;
    return (_albumTimes[a.id] ?? const []).any((x) => x >= lo && x <= hi);
  }

  /// Default album: a dated album whose range covers the time; else the album used last if it has no dates and holds
  /// a photo from within 5 days; else that month's album.
  Album? suggestFor(int? t) {
    if (t == null) return null;
    final covering = albums
        .where((a) => !a.monthly && !_dormant(a) && a.start != null && a.start! <= t && (a.end == null || t <= a.end!))
        .toList()
      ..sort((a, b) => b.start!.compareTo(a.start!));
    if (covering.isNotEmpty) return covering.first;
    final candidates = [...albums.where((a) => !a.monthly && !_dormant(a)), monthChip(t)]
      ..sort((a, b) => (b.monthly ? _monthUsed : b.lastUsedAt).compareTo(a.monthly ? _monthUsed : a.lastUsedAt));
    final last = candidates.firstOrNull;
    if (last != null && !last.monthly && last.start == null && last.lastUsedAt != 0 && _near(last, t) && !_after(last, t)) return last;
    return monthChip(t);
  }

  Album? get target {
    final g = group;
    if (g.isEmpty) return null;
    final t = g.first.taken;
    final id = chosenId ?? stickyId;
    if (id == monthAlbumId) return monthChip(t);
    final a = recentFor(t).where((a) => a.id == id).firstOrNull ?? _quiet(id);
    // The last album sticks only for photos from after it started; one picked for this photo always counts.
    if (a != null && (id == chosenId || !_after(a, t))) return a;
    return suggestFor(t);
  }

  Album? _quiet(String? id) => albums.where((a) => a.id == id && _dormant(a) && !a.retired).firstOrNull;

  /// Albums found in integrations and not used yet: searchable, but not in the bar unless their dates match.
  List<Album> get quietAlbums => [
        for (final a in albums)
          if (_dormant(a) && !a.retired) a,
      ];

  /// Quiet albums whose dates cover [t] ("2024-06 Beach" for a June 2024 photo, "2024 Kids school" for any 2024 one).
  List<Album> _quietFor(int? t) => [
        if (t != null)
          for (final a in quietAlbums)
            if (!a.monthly && a.start != null && a.start! <= t && a.end != null && t <= a.end!) a,
      ]..sort((a, b) => b.start!.compareTo(a.start!));

  /// The chosen album first, then the album used last, then albums that match the photo's month (their dates cover
  /// it, they hold a photo within 5 days, or one from that month), then its catch-all, then the rest by last use.
  /// Dated albums that start after the photo was taken are left out (search still finds them).
  List<Album> get barAlbums {
    final t = target;
    final taken = group.firstOrNull?.taken;
    final recent = recentFor(taken).where((a) => a.id == t?.id || !_datedAfter(a, taken)).toList();
    final month = recent.where((a) => a.monthly).firstOrNull;
    final last = recent.where((a) => a.id != t?.id).firstOrNull;
    bool covers(Album a) => taken != null && a.start != null && a.start! <= taken && (a.end == null || taken <= a.end!);
    final matches = taken == null
        ? const <Album>[]
        : [
            ...recent.where((a) => !a.monthly && covers(a)),
            ...recent.where((a) => !a.monthly && !covers(a) && _near(a, taken)),
            ...recent.where((a) => !a.monthly && !covers(a) && !_near(a, taken) && _inMonth(a, taken)),
            ..._quietFor(taken),
          ];
    final front = <Album>[];
    for (final a in [?t, ?last, ...matches, ?month]) {
      if (!front.any((f) => f.id == a.id)) front.add(a);
    }
    return [...front, ...recent.where((a) => !front.any((f) => f.id == a.id))];
  }

  void choose(String id) {
    chosenId = id;
    changed();
  }

  /// The catch-all album ("2026", or "2026-10" by month) for [t], created on first use.
  Future<Album> monthAlbumFor(int t) => _catchAlbum(t, byYear);

  Future<Album> _catchAlbum(int t, bool year) async {
    final found = _catchFound(t, year);
    if (found != null) return found;
    final start = _catchStart(t, year);
    // Back to months after a merge: the old month album (and its albums in the targets) comes back.
    final old = albums.where((a) => a.monthly && a.retired && a.yearly == year && a.start == start).firstOrNull;
    if (old != null) {
      old.retired = false;
      await db.put('albums', old.id, old.toJson());
      return old;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final a = Album(
        id: _uuid(),
        name: '',
        start: start,
        end: year ? endOfYear(t) : endOfMonth(t),
        createdAt: now,
        lastUsedAt: now,
        monthly: true,
        yearly: year);
    albums = [...albums, a];
    await db.put('albums', a.id, a.toJson());
    return a;
  }

  /// Month albums still in use (for the merge offer).
  int get monthAlbumCount => albums.where((a) => a.monthly && !a.yearly && !a.retired).length;

  /// Moves every photo in a month album into its year's album and retires the month albums; the next sync moves the
  /// photos in each target too (and deletes the emptied month albums in Immich). Returns how many photos moved.
  Future<int> mergeMonths() async {
    final months = {for (final a in albums.where((a) => a.monthly && !a.yearly && !a.retired)) a.id: a};
    if (months.isEmpty) return 0;
    final moved = <DecisionRecord>[];
    for (final j in await db.all('decisions')) {
      final d = DecisionRecord.fromJson(j);
      final m = months[d.albumId];
      if (m == null) continue;
      final year = await _catchAlbum(m.start!, true);
      moved.add(DecisionRecord(id: d.id, decision: d.decision, decidedAt: d.decidedAt, albumId: year.id));
    }
    await db.putAll('decisions', {for (final r in moved) r.id: r.toJson()});
    decided = {...decided, for (final r in moved) if (decided.containsKey(r.id)) r.id: r};
    for (final a in months.values) {
      a.retired = true;
    }
    await db.putAll('albums', {for (final a in months.values) a.id: a.toJson()});
    undoStack.clear();
    changed();
    runSync();
    return moved.length;
  }

  /// Saves an edited album. In Immich the album is renamed and its photos move to the new tag right away when
  /// possible; otherwise they're re-filed on the next sync.
  Future<void> updateAlbum(Album old, Album updated) async {
    final oldTitle = albumTitle(old), oldTag = albumTag(old);
    albums = [for (final a in albums) a.id == old.id ? updated : a];
    await db.put('albums', updated.id, updated.toJson());
    changed();
    final immichId = updated.immichAlbumId;
    if (immichId == null || (oldTitle == albumTitle(updated) && oldTag == albumTag(updated))) {
      runSync();
      return;
    }
    final recs = [
      for (final j in await db.all('uploads'))
        if (UploadRecord.fromJson(j).syncedAlbumId == updated.id) UploadRecord.fromJson(j),
    ];
    final api = ImmichApi(immich);
    try {
      if (!immich.ready) throw Exception('Immich not set up');
      if (oldTitle != albumTitle(updated)) await api.call('PATCH', '/albums/$immichId', {'albumName': albumTitle(updated)});
      if (oldTag != albumTag(updated) && recs.isNotEmpty) {
        final ids = [for (final r in recs) r.assetId];
        await api.call('DELETE', '/tags/${await api.ensureTag(oldTag)}/assets', {'ids': ids});
        await api.tag(await api.ensureTag(albumTag(updated)), ids);
      }
    } catch (_) {
      // Offline or not set up: the next sync renames the album, adds the new tag and removes the old one.
      for (final r in recs) {
        r.syncedAlbumId = null;
        await db.put('uploads', r.id, r.toJson());
      }
      if (oldTag != albumTag(updated) && !updated.staleTags.contains(oldTag)) {
        updated.staleTags = [...updated.staleTags, oldTag];
        await db.put('albums', updated.id, updated.toJson());
      }
    } finally {
      api.close();
    }
    // File stores and Google move or rename on the next sync: run it now.
    runSync();
  }

  Future<void> createAlbum(Album a, {bool fileAfter = false, bool grid = false}) async {
    albums = [...albums, a];
    await db.put('albums', a.id, a.toJson());
    if (grid) {
      if (fileAfter && gridSel.isNotEmpty) {
        await fileGrid(a.id);
      } else {
        gridChosenId = a.id;
      }
    } else {
      chosenId = a.id;
      if (fileAfter) await file(Dir.right, a.id);
    }
    changed();
  }

  // ---------------------------------------------------------------- deciding

  void _nextCard() {
    flipped = {};
    focus = 0;
    chosenId = null;
    pinned = null;
  }

  /// Swipe right / Keep files into the target album; left / Delete trashes.
  Future<void> decide(Dir dir, {bool fx = true}) async {
    if (_blocked()) return;
    final t = target;
    if (t == null) return;
    await file(dir, t.id, fx: fx);
  }

  /// Records a decision for the photo on screen, or for a burst: all (or none) checked = the whole burst; else the
  /// checked ones, plus the rest the opposite way (setting). Leftovers stay on screen (same album) until decided.
  /// [fx]: play the trace first (buttons, not swipes).
  Future<void> file(Dir dir, String albumId, {bool fx = true}) async {
    if (_blocked()) return;
    final g = group;
    var keep = <Item>[], del = <Item>[];
    if (g.length > 1) {
      final sel = selected;
      final picked = g.where((i) => sel.contains(i.id)).toList();
      final others = g.where((i) => !sel.contains(i.id)).toList();
      if (picked.isEmpty || picked.length == g.length) {
        dir == Dir.right ? keep = g : del = g;
      } else if (dir == Dir.right) {
        keep = picked;
        if (autoTrash) del = others;
      } else {
        del = picked;
        if (autoTrash) keep = others;
      }
    } else if (current != null) {
      dir == Dir.right ? keep = [current!] : del = [current!];
    }
    if (keep.isEmpty && del.isEmpty || animating) return;
    if (fx) await _play({for (final i in keep) i.id: true, for (final i in del) i.id: false});
    final done = {for (final i in [...keep, ...del]) i.id};
    final remaining = g.where((i) => !done.contains(i.id)).toList();
    final keepChoice = chosenId;
    if (keepChoice != null && keep.isNotEmpty) {
      final picked = albums.where((a) => a.id == albumId).firstOrNull;
      stickyId = albumId == monthAlbumId || (picked?.monthly ?? false) ? monthAlbumId : albumId;
    }
    final at = focus;
    final now = DateTime.now().millisecondsSinceEpoch;
    final records = <DecisionRecord>[];
    for (final i in keep) {
      final id = albumId == monthAlbumId ? (await monthAlbumFor(i.taken)).id : albumId;
      records.add(DecisionRecord(id: i.id, decision: Decision.keep, decidedAt: now, albumId: id));
    }
    for (final i in del) {
      records.add(DecisionRecord(id: i.id, decision: Decision.pendingTrash, decidedAt: now));
    }
    _nextCard();
    await _commit([...keep, ...del], records);
    if (remaining.isNotEmpty) {
      pinned = {for (final i in remaining) i.id};
      chosenId = keepChoice;
      focus = min(at, max(0, group.length - 1));
    }
    changed();
  }

  /// Plays the trace on these photos (only those on screen actually draw it), then returns so the decision is saved.
  Future<void> _play(Map<String, bool> marks) async {
    if (!animations || marks.isEmpty) return;
    await prepareOutlines([for (final id in marks.keys) if (byId[id] != null) byId[id]!]);
    fx = marks;
    changed();
    await Future<void>.delayed(Motion.total);
    fx = {};
  }

  // ---------------------------------------------------------------- duplicates

  /// The last scan's groups (null: not scanned yet), and progress while scanning.
  List<DupGroup>? dupGroups;
  bool dupScanning = false;

  /// Scanning's second step: measuring similar shots for the sharpest.
  bool dupMeasuring = false;
  int dupDone = 0, dupTotal = 0;

  /// Fingerprints every photo not deleted (cached, so a second scan is quick) and groups the duplicates.
  Future<void> scanDuplicates() async {
    if (dupScanning) return;
    dupScanning = true;
    final candidates = [
      for (final i in items)
        if (shown(i) && decided[i.id]?.decision != Decision.trash && decided[i.id]?.decision != Decision.pendingTrash) i,
    ];
    dupDone = 0;
    dupTotal = candidates.length;
    changed();
    final cached = {for (final j in await db.all('prints')) '${j['id']}': j};
    final prints = <Item, Prints>{};
    final fresh = <String, Object?>{};
    for (final i in candidates) {
      final c = cached[i.id];
      var pr = c == null || c['v'] != Prints.version ? null : Prints.fromJson(c);
      if (pr == null) {
        pr = await printsFor(i);
        if (pr != null) fresh[i.id] = {'id': i.id, ...pr.toJson()};
      }
      if (pr != null) prints[i] = pr;
      if (++dupDone % 25 == 0) {
        notifyListeners();
        await Future<void>.delayed(Duration.zero);
      }
    }
    if (fresh.isNotEmpty) await db.putAll('prints', fresh);
    var groups = groupDuplicates(prints);
    if (bestShot) {
      // Similar shots: measure them (best.dart), so the one kept is the sharpest, not just the biggest.
      final todo = [for (final g in groups) if (!g.exact) ...g.items.where((i) => !i.isVideo && !_scores.containsKey(i.id))];
      dupMeasuring = todo.isNotEmpty;
      dupDone = 0;
      dupTotal = todo.length;
      for (var n = 0; n < todo.length; n += 10) {
        await _measure(todo.sublist(n, min(n + 10, todo.length)));
        dupDone = min(n + 10, todo.length);
        changed();
      }
      dupMeasuring = false;
      groups = [for (final g in groups) _sharpestFirst(g)];
    }
    dupGroups = groups;
    dupScanning = false;
    changed();
  }

  /// Similar shots [g] with the best of them (best.dart) first, among those of the most pixels (a smaller one is a
  /// resized or cropped copy, which the bigger beats anyway); unchanged when none is clearly ahead.
  DupGroup _sharpestFirst(DupGroup g) {
    if (g.exact) return g;
    final px = g.items.first.width * g.items.first.height;
    final top = g.items.where((i) => i.width * i.height == px && !i.isVideo).toList();
    if (top.length < 2) return g;
    final p = bestOfScores([for (final i in top) _scores[i.id]]);
    if (p == null) return g;
    final best = top[p.index];
    return (items: [best, ...g.items.where((i) => i != best)], exact: false, why: p.reason);
  }

  /// Deletes the duplicates not kept (to the trash, for review like any other delete; undoable).
  Future<void> dropDuplicates(List<Item> drop) async {
    if (_blocked()) return;
    if (drop.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _commit(drop, [for (final i in drop) DecisionRecord(id: i.id, decision: Decision.pendingTrash, decidedAt: now)]);
    final gone = {for (final i in drop) i.id};
    dupGroups = [
      for (final g in dupGroups ?? const <DupGroup>[])
        if (g.items.where((i) => !gone.contains(i.id)).length > 1)
          (
            items: g.items.where((i) => !gone.contains(i.id)).toList(),
            exact: g.exact,
            why: gone.contains(g.items.first.id) ? null : g.why,
          ),
    ];
    changed();
  }

  // ---------------------------------------------------------------- memory cards (desktop)

  /// Cards plugged in (checked every few seconds), and the one being reviewed (null: the usual folders or library).
  List<MemoryCard> cards = [];
  String? card;
  bool _libraryBeforeCard = false;
  Timer? _cardTimer;

  /// What's being reviewed: the card, or the folders.
  List<String> get _sources => card != null ? [card!] : folders;

  MemoryCard? get cardNow => cards.where((c) => c.path == card).firstOrNull;

  void _watchCards() {
    if (!media.desktop || _cardTimer != null) return;
    _cardTimer = Timer.periodic(const Duration(seconds: 4), (_) => _scanCards());
    _scanCards();
  }

  Future<void> _scanCards() async {
    final found = await desktopFeatures?.findCards() ?? const <MemoryCard>[];
    if (found.map((c) => c.path).join('|') == cards.map((c) => c.path).join('|')) return;
    cards = found;
    // Pulled out while being reviewed: back to the usual photos.
    if (card != null && !found.any((c) => c.path == card)) return reviewFolders();
    changed();
  }

  /// Reviews a card on its own. Nothing syncs from a card: its keepers are imported first (see [importCard]).
  Future<void> reviewCard(String path) async {
    if (card == path) return;
    _libraryBeforeCard = card == null ? !media.useFolders : _libraryBeforeCard;
    media.useFolders = true;
    card = path;
    gridSel = {};
    screen = Screen.loading;
    changed();
    await reload();
    screen = mode;
    changed();
  }

  /// Back to the usual folders (or the Mac's Photos library).
  Future<void> reviewFolders() async {
    if (card == null) return;
    card = null;
    if (_libraryBeforeCard) media.useFolders = false;
    gridSel = {};
    screen = Screen.loading;
    changed();
    await reload();
    screen = mode;
    changed();
  }

  /// Where a card's keepers are copied: a folder of the user's choosing, ~/Pictures/Winnow to start.
  String importDir = '';
  String get _importDir => importDir.isNotEmpty
      ? importDir
      : p.join(Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.', 'Pictures', 'Winnow');
  String get importTo => _importDir;

  Future<void> setImportDir(String path) async {
    importDir = path;
    await _set('importDir', path);
  }

  /// Rename on import (off to start): each shot's files get a name from [importPattern] (see `lib/cardimport.dart`).
  bool importRename = false;
  String importPattern = defaultImportPattern;

  /// A second folder each import is also copied to, same layout and names ('': none).
  String importBackup = '';

  Future<void> setImportRename(bool on) {
    importRename = on;
    return _set('importRename', on);
  }

  Future<void> setImportPattern(String pattern) {
    importPattern = pattern;
    return _set('importPattern', pattern);
  }

  /// A new second folder starts empty: every keeper is copied to it again before the card is safe to format.
  Future<void> setImportBackup(String path) async {
    if (path == importBackup) return;
    importBackup = path;
    backedUp = {};
    await db.setMeta('backedUp', <String>[]);
    await _set('importBackup', path);
  }

  /// The card's keepers (kept, with an album).
  List<Item> get cardKeepers => card == null
      ? const []
      : [for (final i in items) if (decided[i.id]?.decision == Decision.keep && decided[i.id]?.albumId != null) i];

  /// Card photos already copied to the import folder (by their path on the card), and to the second folder.
  Set<String> imported = {};
  Set<String> backedUp = {};

  /// Where each renamed one went (card path -> its path in the import folder), for its copy in the second folder.
  Map<String, String> importedAs = {};
  bool importing = false;
  int importDone = 0;

  /// What went wrong in the last import, one line per photo.
  List<String> importErrors = [];

  bool _importedAll(Item i) => imported.contains(i.id) && (importBackup.isEmpty || backedUp.contains(i.id));

  int get cardToImport => cardKeepers.where((i) => !_importedAll(i)).length;

  /// Every keeper copied (to both folders, with a second one) and nothing left to delete: the card can be wiped.
  bool get cardDone => card != null && cardKeepers.isNotEmpty && cardToImport == 0 && pendingTrash.isEmpty;

  /// Copies the card's keepers into the import folder, in the usual layout (2026/2026-07 Hawaii/IMG_1234.jpg), checks
  /// each copy's size, and files each copy in the same album (so it isn't reviewed again). The import folder then
  /// joins the folders Winnow reviews and syncs. Renamed ([importRename]): every file of a shot gets the pattern's
  /// name (-2, -3 when another photo has it). With a second folder ([importBackup]) each is copied there too, same
  /// path and name, and a photo only counts once both copies are in. Renaming or a second folder: copies are checked
  /// by MD5 too. Returns how many were copied and how many failed (why: [importErrors]).
  Future<({int copied, int failed})> importCard() async {
    if (_blocked()) return (copied: 0, failed: 0);
    if (card == null || importing) return (copied: 0, failed: 0);
    importing = true;
    importDone = 0;
    importErrors = [];
    changed();
    var copied = 0, failed = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final records = <String, Object?>{};
    final backup = importBackup;
    final verify = importRename || backup.isNotEmpty;
    // The running number goes by time taken.
    final todo = cardKeepers.where((i) => !_importedAll(i)).toList()..sort((a, b) => a.taken.compareTo(b.taken));
    var seq = 0;
    try {
      for (final i in todo) {
        final albumId = decided[i.id]!.albumId!;
        final album = albums.where((a) => a.id == albumId).firstOrNull;
        if (album == null) continue;
        // The photo's RAW and sidecar come along, beside it.
        final shot = ShotCopy(i.path!, i.extras);
        var dest = importedAs[i.id] ?? storePath(_importDir, album, p.basename(i.path!));
        var step = 'import folder';
        try {
          if (!imported.contains(i.id)) {
            final dir = p.dirname(storePath(_importDir, album, 'x'));
            String? base;
            if (importRename) {
              seq++;
              final name = expandName(importPattern,
                  taken: DateTime.fromMillisecondsSinceEpoch(i.taken), name: shot.stem, album: albumTitle(album), camera: i.shot?.camera, seq: seq);
              base = await shot.freeBase(dir, name);
            }
            dest = await shot.copyTo(dir, base, verify: verify);
            records[dest] = DecisionRecord(id: dest, decision: Decision.keep, decidedAt: now, albumId: albumId).toJson();
            imported = {...imported, i.id};
            if (base != null) importedAs = {...importedAs, i.id: dest};
          }
          if (backup.isNotEmpty && !backedUp.contains(i.id)) {
            step = 'second folder';
            // Same path and names as in the import folder; a different file already there is left alone.
            final base = p.basenameWithoutExtension(dest);
            await shot.copyTo(p.dirname(storePath(backup, album, 'x')), base == shot.stem ? null : base, verify: true, overwrite: false);
            backedUp = {...backedUp, i.id};
          }
          copied++;
        } catch (e) {
          failed++;
          importErrors = [...importErrors, '${i.name} ($step): ${importError(e)}'];
        }
        importDone++;
        if (importDone % 10 == 0) changed();
      }
      await db.putAll('decisions', records);
      await db.setMeta('imported', imported.toList());
      if (importedAs.isNotEmpty) await db.setMeta('importedAs', importedAs);
      if (backup.isNotEmpty) await db.setMeta('backedUp', backedUp.toList());
      if (!folders.contains(_importDir) && records.isNotEmpty) {
        folders = [...folders, _importDir];
        await db.setMeta('folders', folders);
      }
    } finally {
      importing = false;
      changed();
    }
    return (copied: copied, failed: failed);
  }

  /// Desktop: a newer release (from the website's latest.json, or GitHub), checked at most once a day in the background.
  Update? update;

  /// While an update downloads: how far along (0..1).
  double? updating;

  Future<void> _checkUpdate() async {
    if (!media.desktop || version.contains('dev')) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = (await db.allMeta())['updateCheckedAt'] as num?;
    if (last != null && now - last < 24 * 60 * 60 * 1000) {
      final k = (await db.allMeta())['updateFound'] as Map?;
      // Still newer than this copy (not the version just installed).
      if (k != null && isNewer('${k['version']}', version)) {
        update = (version: '${k['version']}', url: '${k['url']}', sha256: k['sha256'] as String?, page: '${k['page'] ?? k['url']}');
      }
      return changed();
    }
    update = await desktopFeatures?.checkForUpdate();
    await db.setMeta('updateCheckedAt', now);
    final u = update;
    await db.setMeta('updateFound', u == null ? null : {'version': u.version, 'url': u.url, 'sha256': u.sha256, 'page': u.page});
    changed();
  }

  /// Downloads and installs the update, then quits so the new version can take this one's place (it opens itself).
  Future<void> installUpdateNow() async {
    final u = update;
    if (u == null || updating != null) return;
    updating = 0;
    changed();
    try {
      await desktopFeatures!.installUpdate(u, (p) {
        updating = p;
        changed();
      });
      exit(0);
    } finally {
      updating = null;
      changed();
    }
  }

  /// Photo info under each photo: one field on or off.
  Future<void> toggleInfo(String field) {
    infoFields = infoFields.contains(field) ? ({...infoFields}..remove(field)) : {...infoFields, field};
    changed();
    return _set('photoInfo', infoFields.toList());
  }

  /// Desktop key bindings changed in Settings, by action (keys.dart); the rest keep their defaults.
  Map<String, List<int>> customKeys = {};

  List<int> keysFor(String action) => customKeys[action] ?? defaultKeys(ratings: ratingsOn, labels: labelsOn)[action] ?? const [];

  /// Whether [k] does [action].
  bool keyDoes(String action, LogicalKeyboardKey k) => keysFor(action).contains(k.keyId);

  /// The action on [screen] that [key] does, if any.
  String? actionFor(String screen, int key) => keyActions
      .where((a) => a.screen == screen && !keyHidden(a.id, ratings: ratingsOn, labels: labelsOn) && keysFor(a.id).contains(key))
      .firstOrNull
      ?.id;

  /// Adds [key] to [action]; it leaves whichever other action had it on the same screen (or anywhere, for the keys
  /// that work everywhere). Returns that action, if any.
  Future<String?> bindKey(String action, int key) async {
    if (keysFor(action).contains(key)) return null;
    String screenOf(String id) => keyActions.firstWhere((a) => a.id == id).screen;
    final mine = screenOf(action);
    final from = keyActions
        .where((a) => a.id != action && (a.screen == mine || a.screen == 'app' || mine == 'app') && keysFor(a.id).contains(key))
        .firstOrNull
        ?.id;
    if (from != null) customKeys[from] = [for (final k in keysFor(from)) if (k != key) k];
    customKeys[action] = [...keysFor(action), key];
    await _set('keys', customKeys);
    return from;
  }

  Future<void> unbindKey(String action, int key) {
    customKeys[action] = [for (final k in keysFor(action)) if (k != key) k];
    return _set('keys', customKeys);
  }

  Future<void> resetKeys() {
    customKeys = {};
    return _set('keys', customKeys);
  }

  Future<void> setAnimations(bool on) {
    animations = on;
    return _set('animations', on);
  }

  Future<void> _commit(List<Item> cardItems, List<DecisionRecord> records) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    undoStack.add([for (final i in cardItems) (item: i, prev: decided[i.id])]);
    if (undoStack.length > 50) undoStack.removeAt(0);
    decided = {...decided, for (final r in records) r.id: r};
    final done = {for (final i in cardItems) i.id};
    queue = queue.where((i) => !done.contains(i.id)).toList();
    for (final id in {for (final r in records) r.albumId}) {
      final a = albums.where((a) => a.id == id).firstOrNull;
      if (a != null) {
        // Made before any photo was chosen: its date comes from the first (oldest) photo filed into it.
        if (a.autoDate && a.start == null) {
          final first = records.where((r) => r.albumId == id).map((r) => byId[r.id]?.taken).whereType<int>().fold<int?>(
              null, (m, t) => m == null || t < m ? t : m);
          if (first != null) {
            final d = DateTime.fromMillisecondsSinceEpoch(first);
            a.start = DateTime(d.year, d.month, d.day).millisecondsSinceEpoch;
            a.autoDate = false;
          }
        }
        a.lastUsedAt = now;
        await db.put('albums', a.id, a.toJson());
      }
    }
    await db.putAll('decisions', {for (final r in records) r.id: r.toJson()});
    changed();
    scheduleSync();
  }

  Future<void> undo() async {
    if (undoStack.isEmpty) return;
    final last = undoStack.removeLast();
    final next = {...decided};
    for (final e in last) {
      if (e.prev != null) {
        next[e.item.id] = e.prev!;
        await db.put('decisions', e.item.id, e.prev!.toJson());
      } else {
        next.remove(e.item.id);
        await db.remove('decisions', e.item.id);
      }
    }
    decided = next;
    // Undecided again and in range: back to the front of the queue (grid-filed backlog photos return to the grid).
    final again = [for (final e in last) if (inCull(e.item)) e.item];
    final back = {for (final i in again) i.id};
    queue = [...again, ...queue.where((i) => !back.contains(i.id))];
    _nextCard();
    changed();
  }

  void later() {
    final g = group;
    if (queue.length <= g.length) return;
    final moved = {for (final i in g) i.id};
    queue = [...queue.where((i) => !moved.contains(i.id)), ...g];
    _nextCard();
    changed();
  }

  // ---------------------------------------------------------------- grid

  int _backlogRev = -1;
  List<Item> _backlog = [];

  bool _unreviewed(Item i) {
    final d = decided[i.id];
    return d == null || (d.decision == Decision.keep && d.albumId == null);
  }

  /// Photos that still need an album: undecided (any date, e.g. before the start point) or kept without one.
  int get unreviewedCount => _cached('unreviewed', () => items.where((i) => shown(i) && _unreviewed(i)).length);

  /// The grid's photos, per [gridView]: unreviewed, all (kept or unreviewed; not deleted), or one album.
  List<Item> get backlog {
    if (_backlogRev != _rev) {
      _backlog = items.where((i) {
        if (!shown(i) || !filter.matches(i, album: _albumName)) return false;
        final d = decided[i.id];
        return switch (gridView) {
          'unreviewed' => _unreviewed(i),
          'all' => d == null || d.decision == Decision.keep,
          'reviewed' => d?.decision == Decision.keep && d?.albumId != null,
          'duplicates' => false,
          _ => d?.decision == Decision.keep && d?.albumId == gridView,
        };
      }).toList();
      if (byAlbum) _sortByAlbum(_backlog);
      _backlogRev = _rev;
    }
    return _backlog;
  }

  /// The grid and gallery's filter (not saved: it starts empty each time).
  PhotoFilter filter = const PhotoFilter();

  void setFilter(PhotoFilter f) {
    filter = f;
    gridSel = {};
    changed();
  }

  /// The gallery (everything, or everything reviewed) is organised by album rather than by month.
  bool get byAlbum => screen == Screen.explore && (gridView == 'all' || gridView == 'reviewed');

  /// The name of the album a photo is filed in ('' when none), for the filter.
  String _albumName(Item i) {
    final id = albumOf(i);
    if (id == null) return '';
    final a = albums.where((a) => a.id == id).firstOrNull;
    return a == null ? '' : albumTitle(a);
  }

  /// The album a kept photo is filed in (null when it isn't).
  String? albumOf(Item i) {
    final d = decided[i.id];
    return d?.decision == Decision.keep ? d!.albumId : null;
  }

  /// Albums in the order of their first photo (newest first when that's the order), each album's photos in date
  /// order; photos not in an album come last. The grid's selection ranges (Fill) follow this order.
  void _sortByAlbum(List<Item> list) {
    final first = <String, int>{};
    for (final i in list) {
      final a = albumOf(i);
      if (a != null && (first[a] == null || i.taken < first[a]!)) first[a] = i.taken;
    }
    final at = {for (final (n, i) in list.indexed) i.id: n};
    int key(Item i) => first[albumOf(i)] ?? (newestFirst ? -1 : 1 << 62);
    list.sort((x, y) {
      final ax = albumOf(x), ay = albumOf(y);
      if ((ax == null) != (ay == null)) return ax == null ? 1 : -1;
      if (ax != ay) {
        final c = newestFirst ? key(y).compareTo(key(x)) : key(x).compareTo(key(y));
        return c != 0 ? c : ax!.compareTo(ay!);
      }
      return at[x.id]!.compareTo(at[y.id]!);
    });
  }

  /// Moves every photo of album [from] into [to] (the gallery's "Move…" on an album).
  Future<void> moveAlbum(String from, String to) async {
    if (_blocked()) return;
    if (from == to) return;
    gridSel = {for (final i in backlog) if (albumOf(i) == from) i.id};
    changed();
    await fileGrid(to);
  }

  void rememberImmichAlbum(String id, String name) {
    immichAlbumNames = {...immichAlbumNames, id: name};
    db.setMeta('immichAlbumNames', immichAlbumNames);
  }

  void setGridView(String v) {
    gridView = v;
    if (screen == Screen.explore) {
      exploreView = v;
      db.setMeta('exploreView', v);
    }
    gridSel = {};
    changed();
  }

  /// Photos per album (for the album picker in the grid).
  Map<String, int> get albumCounts => _cached('albumCounts', () {
        final out = <String, int>{};
        for (final r in decided.values) {
          if (r.decision == Decision.keep && r.albumId != null && byId.containsKey(r.id)) {
            out[r.albumId!] = (out[r.albumId!] ?? 0) + 1;
          }
        }
        return out;
      });

  List<Item> get gridChosen => [for (final i in backlog) if (gridSel.contains(i.id)) i];

  int? get gridOldest {
    int? t;
    for (final i in backlog) {
      if (gridSel.contains(i.id) && (t == null || i.taken < t)) t = i.taken;
    }
    return t;
  }

  /// Nothing selected yet: suggest for the first photo in the grid; the selection takes over after.
  int? get gridBasis => gridOldest ?? backlog.firstOrNull?.taken;

  Album? get gridTarget {
    final t = gridBasis;
    if (gridChosenId == monthAlbumId && t != null) return monthChip(t);
    return recentFor(t).where((a) => a.id == gridChosenId).firstOrNull ?? _quiet(gridChosenId) ?? suggestFor(t);
  }

  List<Album> get gridAlbums {
    final t = gridTarget;
    final recent = recentFor(gridBasis).where((a) => a.id == t?.id || !_datedAfter(a, gridBasis)).toList();
    final dated = _quietFor(gridBasis);
    final front = [?t, ...dated.where((a) => a.id != t?.id)];
    return [...front, ...recent.where((a) => !front.any((f) => f.id == a.id))];
  }

  /// The catch-all periods (years or months) the chosen photos fall in.
  Set<String> get gridMonthsChosen =>
      {for (final i in gridChosen) byYear ? '${DateTime.fromMillisecondsSinceEpoch(i.taken).year}' : monthPrefix(i.taken)};

  ({int lo, int hi}) get selSpan {
    var lo = -1, hi = -1;
    final b = backlog;
    for (var i = 0; i < b.length; i++) {
      if (gridSel.contains(b[i].id)) {
        if (lo < 0) lo = i;
        hi = i;
      }
    }
    return (lo: lo, hi: hi);
  }

  int get gapCount {
    final s = selSpan;
    return s.lo < 0 ? 0 : s.hi - s.lo + 1 - gridSel.length;
  }

  /// Deleted along with filing the selection (red border) when that setting is on.
  Set<String> get gridDoomed {
    final s = selSpan;
    // Only when filing unreviewed photos; browsing All or an album never deletes the photos in between.
    if (!gridAutoTrash || s.lo < 0 || gridView != 'unreviewed') return {};
    return {for (final i in backlog.sublist(s.lo, s.hi + 1)) if (!gridSel.contains(i.id)) i.id};
  }

  void toggleGrid(String id) {
    gridSel = {...gridSel};
    if (!gridSel.remove(id)) gridSel.add(id);
    changed();
  }

  void toggleMonth(List<Item> month) {
    final all = month.every((i) => gridSel.contains(i.id));
    gridSel = {...gridSel};
    for (final i in month) {
      all ? gridSel.remove(i.id) : gridSel.add(i.id);
    }
    changed();
  }

  void selectBetween() {
    final s = selSpan;
    gridSel = {...gridSel, for (final i in backlog.sublist(s.lo, s.hi + 1)) i.id};
    changed();
  }

  void clearGrid() {
    gridSel = {};
    changed();
  }

  void chooseGrid(String id) {
    gridChosenId = id;
    changed();
  }

  /// Files the selected photos into an album (month album: each into its own month), or trashes them (albumId null).
  Future<void> fileGrid(String? albumId) async {
    if (_blocked()) return;
    final chosen = gridChosen;
    if (chosen.isEmpty) return;
    final doomedIds = albumId != null ? gridDoomed : <String>{};
    final doomed = [for (final i in backlog) if (doomedIds.contains(i.id)) i];
    if (animating) return;
    await _play({for (final i in chosen) i.id: albumId != null, for (final i in doomed) i.id: false});
    final now = DateTime.now().millisecondsSinceEpoch;
    gridSel = {};
    final records = <DecisionRecord>[];
    for (final i in chosen) {
      final id = albumId == null ? null : (albumId == monthAlbumId ? (await monthAlbumFor(i.taken)).id : albumId);
      records.add(id == null
          ? DecisionRecord(id: i.id, decision: Decision.pendingTrash, decidedAt: now)
          : DecisionRecord(id: i.id, decision: Decision.keep, decidedAt: now, albumId: id));
    }
    for (final i in doomed) {
      records.add(DecisionRecord(id: i.id, decision: Decision.pendingTrash, decidedAt: now));
    }
    await _commit([...chosen, ...doomed], records);
  }

  /// Deletes just this photo (the full-screen viewer), whatever else is selected; it leaves the selection.
  /// Sends [items] to Winnow's trash in one step (one undo), e.g. the shots compare didn't pick.
  Future<void> trashMany(List<Item> items) async {
    if (_blocked()) return;
    if (items.isEmpty || animating) return;
    final ids = {for (final i in items) i.id};
    gridSel = {...gridSel}..removeAll(ids);
    final now = DateTime.now().millisecondsSinceEpoch;
    await _commit(items, [for (final i in items) DecisionRecord(id: i.id, decision: Decision.pendingTrash, decidedAt: now)]);
  }

  Future<void> deleteOne(Item item) async {
    if (_blocked()) return;
    if (animating) return;
    if (gridSel.contains(item.id)) gridSel = {...gridSel}..remove(item.id);
    await _commit([item], [DecisionRecord(id: item.id, decision: Decision.pendingTrash, decidedAt: DateTime.now().millisecondsSinceEpoch)]);
  }

  void openGrid() {
    if (screen != Screen.grid) gridSel = {};
    gridView = 'unreviewed';
    screen = mode = Screen.grid;
    changed();
    db.setMeta('mode', 'grid');
  }

  /// Explorer: browse everything (or reviewed, or one album); select to move or delete.
  void openExplore() {
    if (screen != Screen.explore) gridSel = {};
    gridView = exploreView;
    screen = mode = Screen.explore;
    changed();
    db.setMeta('mode', 'explore');
  }

  void openSingle() {
    screen = mode = Screen.cull;
    changed();
    db.setMeta('mode', 'single');
  }

  /// Settings and trash toggle: tapping again goes back to the current mode.
  void toggleScreen(Screen s) {
    screen = screen == s ? mode : s;
    changed();
  }

  void go(Screen s) {
    screen = s;
    changed();
  }

  // ---------------------------------------------------------------- trash review

  void toggleRestore(String id) {
    restore = {...restore};
    if (!restore.remove(id)) restore.add(id);
    changed();
  }

  Future<void> restoreSelected() async {
    final back = pendingTrash.where((i) => restore.contains(i.id)).toList();
    final next = {...decided};
    for (final i in back) {
      next.remove(i.id);
      await db.remove('decisions', i.id);
    }
    decided = next;
    queue = [...back.where(inCull), ...queue];
    restore = {};
    final ids = {for (final i in back) i.id};
    undoStack.removeWhere((entry) => entry.any((u) => ids.contains(u.item.id)));
    changed();
  }

  Future<void> deleteTrash() async {
    final doomed = pendingTrash.where((i) => !restore.contains(i.id)).toList();
    if (doomed.isEmpty) return;
    busy = true;
    error = '';
    changed();
    try {
      final gone = await media.trash(doomed);
      if (gone.isEmpty) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      final records = [
        for (final id in gone) DecisionRecord(id: id, decision: Decision.trash, decidedAt: now),
      ];
      decided = {...decided, for (final r in records) r.id: r};
      await db.putAll('decisions', {for (final r in records) r.id: r.toJson()});
      items = items.where((i) => !gone.contains(i.id)).toList();
      byId.removeWhere((id, _) => gone.contains(id));
      undoStack.removeWhere((entry) => entry.any((u) => gone.contains(u.item.id)));
      // A batch that failed or was declined: those photos stay in the trash to try again.
      final left = doomed.length - gone.length;
      if (left > 0) {
        error = '$left ${left == 1 ? 'photo wasn\'t' : 'photos weren\'t'} deleted. Tap Delete again to retry.';
      } else {
        screen = mode;
      }
    } catch (e) {
      error = '$e';
    } finally {
      busy = false;
      changed();
    }
  }

  // ---------------------------------------------------------------- settings

  Future<void> _set(String key, Object? value) async {
    changed();
    await db.setMeta(key, value);
  }

  Future<void> setBursts(bool on) {
    bursts = on;
    _nextCard();
    return _set('bursts', on);
  }

  Future<void> setGroupGap(int s) {
    groupGap = s;
    _nextCard();
    return _set('groupGap', s);
  }

  Future<void> setCheckDefault(bool on) {
    checkDefault = on;
    flipped = {};
    return _set('burstChecked', on);
  }

  Future<void> setAutoTrash(bool on) {
    autoTrash = on;
    return _set('autoTrash', on);
  }

  Future<void> setGridAutoTrash(bool on) {
    gridAutoTrash = on;
    return _set('gridAutoTrash', on);
  }

  Future<void> setOrder(bool newest) {
    newestFirst = newest;
    items = [...items]..sort(_byOrder);
    queue = [...queue]..sort(_byOrder);
    _nextCard();
    return _set('newestFirst', newest);
  }

  void setThumbH(double h, {bool save = false}) {
    thumbH = h.clamp(thumbMin, thumbMax);
    changed();
    if (save) db.setMeta('thumbH', thumbH);
  }

  void setGridFrac(double f, {bool save = false}) {
    gridFrac = f.clamp(0.2, 0.6);
    changed();
    if (save) db.setMeta('gridFrac', gridFrac);
  }

  /// Shows or hides a folder's photos. Instant: the queue is rebuilt from what's loaded (no library reload).
  Future<void> toggleFolder(String bucket) async {
    final head = queue.firstOrNull?.id;
    hidden = {...hidden};
    final showing = hidden.remove(bucket);
    if (!showing) hidden.add(bucket);
    if (showing) {
      // Its photos rejoin the queue, as new photos do on a reload.
      final queued = {for (final i in queue) i.id};
      final back = items.where((i) => i.bucket == bucket && !queued.contains(i.id) && inCull(i)).toList();
      queue = newestFirst ? [...back, ...queue] : [...queue, ...back];
    } else {
      queue = queue.where(shown).toList();
    }
    // Only a new card in front loses the album picked for the old one.
    if (queue.firstOrNull?.id != head) _nextCard();
    changed();
    await db.setMeta('hiddenBuckets', hidden.toList());
  }

  List<(String, int)> get buckets {
    final counts = <String, int>{};
    for (final i in items) {
      counts[i.bucket] = (counts[i.bucket] ?? 0) + 1;
    }
    return counts.entries.map((e) => (e.key, e.value)).toList()..sort((a, b) => b.$2.compareTo(a.$2));
  }

  void changeStart() {
    queue = [];
    screen = Screen.start;
    changed();
  }

  // ---------------------------------------------------------------- backup

  /// Everything Winnow stores, as JSON (same shape as the earlier web version, so its backups import here).
  Future<String> exportAll() async {
    final meta = await db.allMeta();
    return jsonEncode({
      'app': 'winnow',
      'version': 1,
      'exportedAt': DateTime.now().millisecondsSinceEpoch,
      // With each photo's name and time, so another phone can find it (its ids differ).
      'decisions': [
        for (final r in decided.values)
          (byId[r.id]?.entity != null ? r.withPrint(byId[r.id]!.name, byId[r.id]!.taken) : r).toJson()
      ],
      // What each integration already has, so another phone doesn't upload it again.
      'tables': {
        for (final t in ['uploads', 'gphotos', for (final d in storeDefs) d.key]) t: await db.all(t),
      },
      'albums': [for (final a in albums) a.toJson()],
      'notes': [for (final n in _notes.values) n],
      'meta': [for (final e in meta.entries) [e.key, e.value]],
    });
  }

  /// Merges a backup in (same ids are overwritten). Photo ids are the phone's own, so they hold on the same phone.
  Future<({int decisions, int albums, int found, int missing})> importAll(String text) async {
    final b = jsonDecode(text) as Map<String, Object?>;
    if (b['app'] != 'winnow' && b['app'] != 'kosmos') throw Exception('Not a Winnow backup');
    final ds = [for (final j in (b['decisions'] as List)) DecisionRecord.fromJson((j as Map).cast())];
    final as = [for (final j in (b['albums'] as List)) Album.fromJson((j as Map).cast())];
    await db.putAll('decisions', {for (final r in ds) r.id: r.toJson()});
    await db.putAll('albums', {for (final a in as) a.id: a.toJson()});
    await db.putAll('notes', {for (final j in (b['notes'] as List? ?? [])) '${(j as Map)['id']}': j});
    final tables = (b['tables'] as Map?) ?? const {};
    for (final t in _photoTables.where(tables.containsKey)) {
      await db.putAll(t, {for (final j in (tables[t] as List)) '${(j as Map)['id']}': j});
    }
    for (final e in (b['meta'] as List? ?? [])) {
      final pair = e as List;
      if (pair[0] == 'immich') continue; // The web version's Immich settings: re-enter them here.
      await db.setMeta('${pair[0]}', pair[1]);
    }
    queue = [];
    undoStack.clear();
    refound = 0;
    await init();
    final missing = ds.where((r) => r.decision != Decision.trash && decided.containsKey(r.id) && !byId.containsKey(r.id)).length;
    return (decisions: ds.length, albums: as.length, found: refound, missing: missing);
  }

  // ---------------------------------------------------------------- Immich

  /// Shares every album already in Immich with the share-with users (new ones are shared as they sync).
  /// Reads an Immich album name the way Winnow writes them: "2026-11 Thanksgiving" (dated), "2026-11" or "2026" (the
  /// month's or year's album) or anything else (undated). Dates come from the album's photos when they fall in that
  /// month.
  Album _fromTitle(String? immichId, String name, DateTime? from, DateTime? to, Album? base) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final y = RegExp(r'^(19|20)\d\d$').hasMatch(name.trim()) ? DateTime(int.parse(name.trim())).millisecondsSinceEpoch : null;
    if (y != null) {
      return Album(
        id: base?.id ?? _uuid(),
        name: '',
        start: y,
        end: endOfYear(y),
        createdAt: base?.createdAt ?? now,
        lastUsedAt: base?.lastUsedAt ?? 0,
        monthly: true,
        yearly: true,
        immichAlbumId: immichId ?? base?.immichAlbumId,
        googleAlbumId: base?.googleAlbumId,
        remoteIds: base?.remoteIds ?? const {},
        syncedTitles: base?.syncedTitles ?? const {},
        pulled: base?.pulled ?? true,
      );
    }
    final yd = RegExp(r'^((?:19|20)\d\d)\s+(\S.*)$').firstMatch(name.trim());
    if (yd != null && !RegExp(r'^\d{2}\b').hasMatch(yd[2]!)) {
      final y = DateTime(int.parse(yd[1]!)).millisecondsSinceEpoch;
      final inYear = from != null && from.year == int.parse(yd[1]!);
      final keep = base?.start != null && base!.yearly && startOfYear(base.start!) == y;
      return Album(
        id: base?.id ?? _uuid(),
        name: yd[2]!.trim(),
        start: keep ? base.start : (inYear ? DateTime(from.year, from.month, from.day).millisecondsSinceEpoch : y),
        end: keep ? base.end : (inYear && to != null ? DateTime(to.year, to.month, to.day + 1).millisecondsSinceEpoch - 1 : (base == null ? endOfYear(y) : null)),
        createdAt: base?.createdAt ?? now,
        lastUsedAt: base?.lastUsedAt ?? 0,
        yearly: true,
        immichAlbumId: immichId ?? base?.immichAlbumId,
        googleAlbumId: base?.googleAlbumId,
        remoteIds: base?.remoteIds ?? const {},
        syncedTitles: base?.syncedTitles ?? const {},
        staleTags: base?.staleTags ?? const [],
        pulled: base?.pulled ?? true,
      );
    }
    final m = RegExp(r'^(\d{4})-(\d{2})(?:\s+(.+))?$').firstMatch(name.trim());
    int? start, end;
    var label = name.trim();
    var monthly = false;
    if (m != null && int.parse(m[2]!) >= 1 && int.parse(m[2]!) <= 12) {
      final month = DateTime(int.parse(m[1]!), int.parse(m[2]!)).millisecondsSinceEpoch;
      label = m[3]?.trim() ?? '';
      monthly = label.isEmpty;
      final inMonth = from != null && startOfMonth(from.millisecondsSinceEpoch) == month;
      if (monthly) {
        start = month;
        end = endOfMonth(month);
      } else if (base?.start != null && startOfMonth(base!.start!) == month) {
        // Same month as before (a rename): keep Winnow's own dates.
        start = base.start;
        end = base.end;
      } else {
        start = inMonth ? DateTime(from.year, from.month, from.day).millisecondsSinceEpoch : month;
        end = inMonth && to != null ? DateTime(to.year, to.month, to.day + 1).millisecondsSinceEpoch - 1 : (base == null ? endOfMonth(month) : null);
      }
    }
    return Album(
      id: base?.id ?? _uuid(),
      name: label,
      start: start,
      end: end,
      createdAt: base?.createdAt ?? now,
      lastUsedAt: base?.lastUsedAt ?? 0,
      monthly: monthly,
      immichAlbumId: immichId ?? base?.immichAlbumId,
      googleAlbumId: base?.googleAlbumId,
      remoteIds: base?.remoteIds ?? const {},
      syncedTitles: base?.syncedTitles ?? const {},
      staleTags: base?.staleTags ?? const [],
      pulled: base?.pulled ?? true,
    );
  }

  /// Albums already in an integration that Winnow doesn't have yet become Winnow albums: matched by the integration's
  /// own id for them ([idOf]), then by title (two integrations with the same album end up sharing one); [link] records
  /// the id. Returns how many were new.
  Future<int> _adopt(Iterable<RemoteAlbum> found, String? Function(Album) idOf, void Function(Album, String) link) async {
    var added = 0;
    final linked = {for (final a in albums) idOf(a)};
    final sw = Stopwatch()..start();
    for (final r in found) {
      if (sw.elapsedMilliseconds >= 4) {
        await Future<void>.delayed(Duration.zero);
        sw.reset();
      }
      if (r.name.trim().isEmpty || linked.contains(r.id)) continue;
      linked.add(r.id);
      final parsed = _fromTitle(null, r.name, r.start, r.end, null);
      final same = albums
          .where((a) =>
              idOf(a) == null &&
              !a.retired &&
              albumTitle(a) == albumTitle(parsed) &&
              a.monthly == parsed.monthly &&
              a.yearly == parsed.yearly)
          .firstOrNull;
      final album = same ?? parsed;
      link(album, r.id);
      if (same == null) {
        albums = [...albums, album];
        added++;
      }
      await db.put('albums', album.id, album.toJson());
    }
    if (found.isNotEmpty) changed();
    return added;
  }

  /// When each integration's albums were last read (they're read at most hourly, and when the setting is turned on).
  final _pulledAt = <String, DateTime>{};

  bool _duePull(String key) {
    final last = _pulledAt[key];
    return last == null || DateTime.now().difference(last) > const Duration(hours: 1);
  }

  Future<int> _pullImmich(ImmichApi api) async {
    _pulledAt['immich'] = DateTime.now();
    return _adopt(await api.albums(), (a) => a.immichAlbumId, (a, id) => a.immichAlbumId = id);
  }

  /// An album service's or the device's albums.
  Future<int> _pullService(StoreDef def, AlbumService api) async {
    _pulledAt[def.key] = DateTime.now();
    return _adopt(await api.albums(), (a) => a.remoteIds[def.key], (a, id) {
      a.remoteIds = {...a.remoteIds, def.key: id};
      // Already called that there: not a rename to push back.
      a.syncedTitles = {...a.syncedTitles, def.key: albumTitle(a)};
    });
  }

  /// A file store's album folders, in Winnow's layout: `<folder>/YYYY/<YYYY-MM name or YYYY name>/` and
  /// `<folder>/Albums/<name>/`. Folders under a year that aren't named for it are left out: Winnow would put new
  /// photos in a different folder than the one already there.
  Future<int> _pullFolders(StoreDef def, FileStore api) async {
    _pulledAt[def.key] = DateTime.now();
    final root = store(def.key).folder.trim().replaceAll(RegExp(r'/+$'), '');
    String at(String name) => root.isEmpty ? name : '$root/$name';
    final found = <RemoteAlbum>[];
    for (final top in await api.folders(root)) {
      if (top == 'Albums') {
        for (final name in await api.folders(at(top))) {
          // Undated wherever its name says otherwise: that's the folder it already lives in.
          found.add((id: 'Albums/$name', name: name, start: null, end: null));
        }
      } else if (RegExp(r'^(19|20)\d\d$').hasMatch(top)) {
        for (final name in await api.folders(at(top))) {
          if (name.startsWith('$top-') || name.startsWith('$top ')) found.add((id: '$top/$name', name: name, start: null, end: null));
        }
      }
    }
    // Matched by title: a folder's path follows from its album's title.
    final known = {for (final a in albums) storePath('', a, 'x')};
    final fresh = [
      for (final r in found)
        if (!known.contains('${r.id}/x')) r,
    ];
    var added = 0;
    for (final r in fresh) {
      if (r.id.startsWith('Albums/')) {
        final a = Album(id: _uuid(), name: r.name, createdAt: DateTime.now().millisecondsSinceEpoch, lastUsedAt: 0, pulled: true);
        albums = [...albums, a];
        await db.put('albums', a.id, a.toJson());
        added++;
      } else {
        added += await _adopt([r], (_) => null, (_, _) {});
      }
    }
    if (added > 0) changed();
    return added;
  }

  /// Reads the albums already in an integration now (the setting was just turned on, or from Settings).
  Future<int> pullAlbumsNow(String key) async {
    if (key == 'immich') {
      final api = ImmichApi(immich);
      try {
        return await _pullImmich(api);
      } finally {
        api.close();
      }
    }
    final def = storeDef(key);
    if (def.isAlbums) {
      final api = _makeAlbums(def);
      try {
        await api.authorize();
        return await _pullService(def, api);
      } finally {
        api.close();
      }
    }
    final api = _make(def);
    try {
      await api.authorize();
      return await _pullFolders(def, api);
    } finally {
      api.close();
    }
  }

  /// After a sync: albums renamed in Immich's own app get the new name (and dates) in Winnow, and their photos move to
  /// the new tag.
  Future<void> _pullAlbumNames(ImmichApi api) async {
    final remote = {for (final r in await api.albums()) r.id: r};
    for (final a in [...albums]) {
      final r = remote[a.immichAlbumId];
      if (r == null || r.name.trim() == albumTitle(a)) continue;
      await updateAlbum(a, _fromTitle(r.id, r.name, r.start, r.end, a));
    }
  }

  StreamSubscription<List<ConnectivityResult>>? _net;

  /// Starts a waiting sync when the phone joins Wi-Fi.
  void _watchNetwork() {
    if (media.desktop) return; // a computer uploads on any network (and Linux may have no NetworkManager to ask)
    _net ??= Connectivity().onConnectivityChanged.listen((r) {
      if (sync.waitingWifi && _isWifi(r)) runSync();
    });
  }

  bool _isWifi(List<ConnectivityResult> r) => r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet);

  Future<bool> _onWifi() async {
    if (media.desktop) return true;
    try {
      return _isWifi(await Connectivity().checkConnectivity());
    } catch (_) {
      return true;
    }
  }

  /// Saves a file store's settings: [fields] are merged in.
  Future<void> saveStore(
    String key, {
    Map<String, String>? fields,
    String? folder,
    bool? enabled,
    bool? wifiOnly,
    bool? videos,
    bool? raw,
    String? background,
    bool? pullAlbums,
  }) async {
    final c = store(key);
    stores = {
      ...stores,
      key: c.copyWith(
        fields: fields == null ? null : {...c.fields, for (final e in fields.entries) e.key: e.value.trim()},
        folder: folder?.trim(),
        enabled: enabled,
        wifiOnly: wifiOnly,
        videos: videos,
        raw: raw,
        background: background,
        pullAlbums: pullAlbums,
      ),
    };
    await _set(key, store(key).toJson());
    _reschedule();
    if (enabled == true || wifiOnly != null || videos != null || raw != null) runSync();
  }

  void openStore(String key) {
    storeKey = key;
    go(Screen.store);
  }

  Future<void> saveGoogle({
    String? email,
    bool? enabled,
    bool? wifiOnly,
    bool? videos,
    bool? raw,
    String? background,
    bool? backupOffSeen,
  }) async {
    google = google.copyWith(
      email: email,
      enabled: enabled,
      wifiOnly: wifiOnly,
      videos: videos,
      raw: raw,
      background: background,
      backupOffSeen: backupOffSeen,
    );
    await _set('google', google.toJson());
    _reschedule();
    if (enabled == true || wifiOnly != null || videos != null || raw != null) runSync();
  }

  Future<void> setFreeUp(String v) async {
    freeUp = v;
    await _set('freeUp', v);
    if (v != 'off') runSync();
  }

  Future<int> shareAllAlbums() async {
    final api = ImmichApi(immich);
    var n = 0;
    try {
      for (final a in albums) {
        if (a.immichAlbumId == null) continue;
        await api.share(a.immichAlbumId!);
        n++;
      }
    } finally {
      api.close();
    }
    return n;
  }

  Future<void> saveImmich(
      {String? server,
      String? key,
      bool? enabled,
      Map<String, String>? shareWith,
      bool? wifiOnly,
      bool? videos,
      bool? raw,
      String? background,
      bool? pullAlbums}) async {
    immich = immich.copyWith(
        server: server == null ? null : cleanServer(server),
        key: key?.trim(),
        enabled: enabled,
        shareWith: shareWith,
        wifiOnly: wifiOnly,
        videos: videos,
        raw: raw,
        background: background,
        pullAlbums: pullAlbums);
    await _set('immich', immich.toJson());
    _reschedule();
    if (enabled == true || wifiOnly != null || videos != null || raw != null) runSync();
  }

  /// Desktop: the trial is over without a license (see DesktopFeatures.locked).
  bool get locked => desktopFeatures?.locked ?? false;

  /// Set by the UI: shows the trial-over notice (with Buy) when a locked action is tried.
  void Function()? onLocked;

  /// True (after telling the user) when the trial is over: the action doesn't happen.
  bool _blocked() {
    if (!locked) return false;
    onLocked?.call();
    return true;
  }

  /// Uploads start a few seconds after the last decision, so quick culling isn't interrupted.
  void scheduleSync() {
    _syncTimer?.cancel();
    _syncTimer = Timer(const Duration(seconds: 3), runSync);
  }

  /// Each RAW or sidecar file -> the photo it came with (see [Item.extras]), for the item list it was built from.
  Map<String, Item> get _parents {
    if (!identical(_parentsOf, items)) {
      _parentsOf = items;
      _parentMap = {for (final i in items) for (final f in i.extras) f: i};
    }
    return _parentMap;
  }

  List<Item>? _parentsOf;
  Map<String, Item> _parentMap = {};

  /// A photo's decision; a RAW or sidecar file has its photo's.
  DecisionRecord? _dec(String id) => decided[id] ?? decided[_parents[id]?.id];

  /// What an integration syncs: the photos, each followed by its RAW files when [raw] is on (and its .xmp sidecars
  /// too, for [sidecars]: file storage keeps them beside the RAW; photo libraries can't take them).
  Iterable<Item> _syncItems(bool raw, {bool sidecars = false}) sync* {
    for (final i in items) {
      yield i;
      if (!raw) continue;
      for (final f in i.extras) {
        if (sidecars || !isSidecarPath(f)) yield Item.extra(i, f);
      }
    }
  }

  Future<List<Item>> _pendingUploads(Map<String, UploadRecord> records) => _scan(_syncItems(immich.raw),
      (i) => _keptFiled(i, immich.videos, 'immich') && records[i.id]?.syncedAlbumId != _dec(i.id)!.albumId);

  bool get _immichOn => immich.enabled && immich.ready;
  List<StoreDef> get _storesOn => [for (final d in storeDefs) if (storeOn(d.key)) d];
  bool get _googleOn => google.enabled && google.ready && Platform.isAndroid; // sign-in needs Play Services
  /// The last sync's error for one integration ('' if it went fine), by the name it reports under.
  String errorFor(String name) =>
      sync.error.split('\n').where((l) => l.startsWith('$name: ')).map((l) => l.substring(name.length + 2)).join('\n');

  bool get anyIntegration => _immichOn || _storesOn.isNotEmpty || _googleOn;

  /// What background upload should do: one entry per integration that's on and wants it.
  List<({String bg, bool wifi})> get _bgWants => [
        if (_immichOn && immich.background != 'off') (bg: immich.background, wifi: immich.wifiOnly),
        for (final d in _storesOn)
          if (!d.library && store(d.key).background != 'off') (bg: store(d.key).background, wifi: store(d.key).wifiOnly),
        if (_googleOn && google.background != 'off') (bg: google.background, wifi: google.wifiOnly),
      ];

  void _reschedule() => scheduleBackground(_bgWants);

  Future<Map<String, FileRecord>> _files(String table) async => _byId(await db.all(table), FileRecord.fromJson);

  Future<Map<String, GRecord>> _gRecords() async => _byId(await db.all('gphotos'), GRecord.fromJson);

  /// The items of [xs] that pass [keep], pausing for the screen every few ms: a pass over a big library otherwise
  /// freezes it (long enough to be killed on a slow phone).
  static Future<List<T>> _scan<T>(Iterable<T> xs, bool Function(T) keep) async {
    final out = <T>[];
    final sw = Stopwatch()..start();
    for (final x in xs) {
      if (keep(x)) out.add(x);
      if (sw.elapsedMilliseconds >= 4) {
        await Future<void>.delayed(Duration.zero);
        sw.reset();
      }
    }
    return out;
  }

  /// Records by id from rows, pausing like [_scan].
  static Future<Map<String, R>> _byId<R>(List<Map<String, Object?>> rows, R Function(Map<String, Object?>) from) async {
    final out = <String, R>{};
    final sw = Stopwatch()..start();
    for (final j in rows) {
      out['${j['id']}'] = from(j);
      if (sw.elapsedMilliseconds >= 4) {
        await Future<void>.delayed(Duration.zero);
        sw.reset();
      }
    }
    return out;
  }

  Future<Map<String, UploadRecord>> _uploadRecords() async => _byId(await db.all('uploads'), UploadRecord.fromJson);

  /// Albums each integration leaves out, by its key ('immich', 'google' or a store's): their photos stay off it.
  /// Albums made later sync by default.
  Map<String, Set<String>> syncSkip = {};

  bool syncsAlbum(String key, String albumId) => !(syncSkip[key]?.contains(albumId) ?? false);

  Future<void> setSyncSkip(String key, Set<String> skip) async {
    final back = (syncSkip[key] ?? {}).difference(skip).isNotEmpty;
    syncSkip = {...syncSkip, key: skip};
    await _set('syncSkip', {for (final e in syncSkip.entries) if (e.value.isNotEmpty) e.key: e.value.toList()});
    if (back) runSync(); // albums turned back on: their photos go up
  }

  /// Kept and filed, in an album integration [key] syncs (any album when null), and a video only if [videos].
  bool _keptFiled(Item i, bool videos, [String? key]) {
    final d = _dec(i.id);
    return d != null &&
        d.decision == Decision.keep &&
        d.albumId != null &&
        (videos || !i.isVideo) &&
        (key == null || syncsAlbum(key, d.albumId!));
  }

  /// Kept, filed photos a file store doesn't have at their current path yet, and sidecars edited since they went up.
  Future<List<Item>> _pendingFiles(String key, Map<String, FileRecord> recs, String prefix, bool videos, bool raw) {
    final byAlbum = {for (final a in albums) a.id: a};
    return _scan(_syncItems(raw, sidecars: true), (i) {
      if (!_keptFiled(i, videos, key)) return false;
      final r = recs[i.id];
      return r == null || !_fileAt(r, i, byAlbum[_dec(i.id)!.albumId!], prefix) || _sidecarEdited(i, r);
    });
  }

  /// An .xmp sidecar's size and modification time ("size:mtime"), or null (not a sidecar, or gone).
  static String? _stamp(Item i) {
    final f = i.path;
    if (f == null || !isSidecarPath(f)) return null;
    try {
      final st = File(f).statSync();
      return st.type == FileSystemEntityType.notFound ? null : '${st.size}:${st.modified.millisecondsSinceEpoch}';
    } catch (_) {
      return null;
    }
  }

  /// Whether sidecar [i] changed since [r] went up (one uploaded before Winnow kept track goes up once more).
  static bool _sidecarEdited(Item i, FileRecord r) {
    final now = _stamp(i);
    return now != null && now != r.stamp;
  }

  /// Whether [r] is already where [i] belongs (its album's folder, with or without the clash suffix).
  bool _fileAt(FileRecord r, Item i, Album? album, String prefix) {
    if (album == null) return true;
    // Any name in the album's folder: the file may carry a clash suffix, or be one that was already there.
    return dirOf(r.fileName) == dirOf(storePath(prefix, album, i.name));
  }

  Future<List<Item>> _pendingGoogle(Map<String, GRecord> recs) =>
      _scan(_syncItems(google.raw), (i) => _keptFiled(i, google.videos, 'google') && recs[i.id]?.albumId != _dec(i.id)!.albumId);

  Future<int> _pendingCount() async {
    var n = 0;
    if (_immichOn) {
      n += (await _pendingUploads(await _uploadRecords())).length;
    }
    for (final d in _storesOn) {
      n += d.isAlbums
          ? (await _pendingAlbums(d.key, await _albumRecords(d.key), store(d.key).videos, store(d.key).raw)).length
          : (await _pendingFiles(d.key, await _files(d.key), store(d.key).folder, store(d.key).videos, store(d.key).raw)).length;
    }
    if (_googleOn) n += (await _pendingGoogle(await _gRecords())).length;
    return n;
  }

  int _done = 0;
  bool _background = false;

  String _syncLabel = '';

  void _status(int left) {
    sync = SyncStatus(running: true, label: _syncLabel, pending: left, done: _done);
    changed();
    _showUpload(left);
  }

  /// Android: the upload notification is up, so Winnow keeps running (and uploading) off screen.
  bool uploadingForeground = false;
  DateTime _shownAt = DateTime(0);
  bool _askedNotify = false;
  bool _cancelSync = false;

  /// Shows or updates the upload notification (at most once a second).
  void _showUpload(int left) {
    if (_background || !Platform.isAndroid || _cancelSync || (left == 0 && !uploadingForeground)) return;
    final now = DateTime.now();
    if (now.difference(_shownAt) < const Duration(seconds: 1)) return;
    _shownAt = now;
    if (!_askedNotify) {
      _askedNotify = true;
      WinnowNative.askNotifications();
    }
    final total = left + _done;
    WinnowNative.uploadShow('Uploading to $_syncLabel', left == 0 ? 'Finishing…' : '$left to go', _done, total, cancelSync)
        .then((ok) {
      if (_syncing) {
        uploadingForeground = ok;
      } else if (ok) {
        WinnowNative.uploadHide(); // the sync ended meanwhile
      }
    });
  }

  /// The notification's Cancel: stops before the next upload. The rest goes on the next sync.
  void cancelSync() {
    if (_syncing) _cancelSync = true;
  }

  /// Backs up kept photos to each integration that's on (Immich, B2, WebDAV, Google Photos), then frees up space if
  /// that's on. One run at a time; a call during a run schedules another pass.
  Future<void> runSync() async {
    if (_db == null || !anyIntegration || locked) return;
    // Nothing uploads straight from a memory card: its keepers are imported, and sync from there.
    if (card != null) return;
    _watchNetwork();
    final wifi = await _onWifi();
    bool go(bool on, bool wifiOnly) => on && (wifi || !wifiOnly);
    final doImmich = go(_immichOn, immich.wifiOnly);
    // On-device albums need no network; Android's folder moves need the app on screen (a write grant).
    final doStores = [
      for (final d in _storesOn)
        if (d.library ? !(d.device == 'android' && _background) : go(true, store(d.key).wifiOnly)) d,
    ];
    final doGoogle = go(_googleOn, google.wifiOnly);
    final waiting =
        (_immichOn && !doImmich) || doStores.length < _storesOn.length || (_googleOn && !doGoogle);
    if (!doImmich && doStores.isEmpty && !doGoogle) {
      sync = SyncStatus(pending: await _pendingCount(), done: sync.done, waitingWifi: true);
      changed();
      return;
    }
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    // The other copy (the background upload, or the app while this is the background one) may be syncing: two at once
    // upload the same photos twice and each make their own albums.
    var got = await db.lease('syncLease', _syncOwner, _leaseTtl);
    // The background copy waits out a lease the app left when the phone froze it (it lapses within [_leaseTtl]).
    for (var n = 0; !got && _background && n < 14; n++) {
      await Future<void>.delayed(const Duration(seconds: 15));
      got = await db.lease('syncLease', _syncOwner, _leaseTtl);
    }
    if (!got) {
      _syncing = false;
      if (!_background) {
        syncElsewhere = true;
        changed();
        _syncRetry?.cancel();
        _syncRetry = Timer(const Duration(minutes: 1), runSync);
      }
      return;
    }
    syncElsewhere = false;
    _cancelSync = false;
    final renew = Timer.periodic(const Duration(minutes: 1), (_) => db.lease('syncLease', _syncOwner, _leaseTtl));
    _done = 0;
    final errors = <String>[];
    // One failing integration doesn't stop the others.
    Future<void> run(String name, Future<void> Function() f) async {
      _syncLabel = name;
      sync = SyncStatus(running: true, label: name, pending: sync.pending, done: _done);
      changed();
      try {
        await f();
      } on _LeaseLost {
        rethrow;
      } catch (e) {
        errors.add('$name: ${netDropped(e) ? _dropped() : '$e'.replaceFirst('Exception: ', '')}');
      }
    }

    try {
      do {
        _syncAgain = false;
        errors.clear();
        await _freshRemoteIds();
        // Albums already there first, so photos filed into them go to the same album, not a second one.
        if (doImmich && immich.pullAlbums && _duePull('immich')) await run('Immich', () => pullAlbumsNow('immich'));
        if (doImmich) await run('Immich', _syncImmich);
        for (final d in doStores) {
          if (store(d.key).pullAlbums && _duePull(d.key)) await run(d.label, () => pullAlbumsNow(d.key));
          await run(d.label, () => d.isAlbums ? _syncAlbums(d) : _syncFiles(d));
        }
        if (doGoogle) await run('Google Photos', _syncGoogle);
      } while (_syncAgain);
      if (errors.isEmpty) await run('Free up space', _freeUp);
      sync = SyncStatus(
        done: _done,
        waitingWifi: waiting,
        pending: waiting || errors.isNotEmpty ? await _pendingCount() : 0,
        error: errors.join('\n'),
      );
    } on _LeaseLost catch (e) {
      // Cancelled, or the background upload took over (this screen shows that meanwhile).
      syncElsewhere = !_background && !e.cancelled;
      sync = SyncStatus(done: _done, pending: e.cancelled ? await _pendingCount() : sync.pending);
      if (!_background && !e.cancelled) {
        _syncRetry?.cancel();
        _syncRetry = Timer(const Duration(minutes: 1), runSync);
      }
    } catch (e) {
      // Never leave a stale "up to date" behind.
      sync = SyncStatus(done: _done, error: [...errors, '$e'.replaceFirst('Exception: ', '')].join('\n'));
    } finally {
      renew.cancel();
      await db.release('syncLease', _syncOwner);
      _syncing = false;
      _cancelSync = false;
      if (uploadingForeground) {
        uploadingForeground = false;
        WinnowNative.uploadHide();
      }
      changed();
    }
  }

  /// Album ids in each service as saved, for albums this copy loaded before the other copy (background upload, or the
  /// app) made them there: without these it would make a second album of the same name.
  Future<void> _freshRemoteIds() async {
    final saved = {for (final j in await db.all('albums')) j['id']: Album.fromJson(j)};
    for (final a in albums) {
      final d = saved[a.id];
      if (d == null) continue;
      a.googleAlbumId ??= d.googleAlbumId;
      a.immichAlbumId ??= d.immichAlbumId;
      a.remoteIds = {...d.remoteIds, ...a.remoteIds};
    }
  }

  /// Uploads kept photos to Immich, then adds them to their album (same name) and tag (Albums/YYYY/MM/name).
  Future<void> _syncImmich() async {
    final api = ImmichApi(immich);
    try {
      final records = await _uploadRecords();
      final todo = await _pendingUploads(records);
      var here = 0;
      _status(todo.length);
      // A file that won't upload doesn't hold up the rest; three in a row means the server or network is down.
      final failed = <String>[];
      var inARow = 0;
      for (final item in todo) {
        if (records.containsKey(item.id)) continue;
        try {
          await _holdLease();
          final assetId = await api.upload(item);
          final rec = UploadRecord(id: item.id, assetId: assetId, uploadedAt: DateTime.now().millisecondsSinceEpoch);
          records[item.id] = rec;
          await db.put('uploads', rec.id, rec.toJson());
          inARow = 0;
          // A RAW goes into a stack under its JPEG, so Immich shows them as one photo. Needs stack.create; without
          // it they're just side by side.
          final of = records[_parents[item.id]?.id];
          if (of != null) {
            try {
              await api.call('POST', '/stacks', {'assetIds': [of.assetId, assetId]});
            } catch (_) {}
          }
        } catch (e) {
          failed.add('$e'.replaceFirst('Exception: ', ''));
          if (++inARow == 3) break;
        }
      }
      todo.removeWhere((i) => !records.containsKey(i.id));
      final byAlbum = <String, List<UploadRecord>>{};
      for (final item in todo) {
        byAlbum.putIfAbsent(_dec(item.id)!.albumId!, () => []).add(records[item.id]!);
      }
      // Photos moved to another album in Winnow: take them out of the old Immich album and tag first.
      final moved = <String, List<String>>{};
      for (final item in todo) {
        final r = records[item.id]!;
        final old = r.syncedAlbumId;
        if (old != null && old != _dec(item.id)!.albumId) moved.putIfAbsent(old, () => []).add(r.assetId);
      }
      final taken = {for (final i in todo) records[i.id]!.assetId: i.taken};
      for (final entry in moved.entries) {
        final old = albums.where((a) => a.id == entry.key).firstOrNull;
        if (old == null) continue;
        if (old.immichAlbumId != null) {
          await api.call('DELETE', '/albums/${old.immichAlbumId}/assets', {'ids': entry.value});
        }
        for (final t in _byTag(old, entry.value, taken).entries) {
          await api.call('DELETE', '/tags/${await api.ensureTag(t.key)}/assets', {'ids': t.value});
        }
      }
      for (final entry in byAlbum.entries) {
        final album = albums.where((a) => a.id == entry.key).firstOrNull;
        if (album == null) continue;
        final immichId = await api.ensureAlbum(album);
        await db.put('albums', album.id, album.toJson());
        await api.share(immichId);
        final ids = [for (final r in entry.value) r.assetId];
        await api.addToAlbum(immichId, ids);
        for (final t in _byTag(album, ids, taken).entries) {
          await api.tag(await api.ensureTag(t.key), t.value);
        }
        if (album.staleTags.isNotEmpty) {
          final all = [
            for (final j in await db.all('uploads'))
              if (UploadRecord.fromJson(j).syncedAlbumId == album.id || entry.value.any((r) => r.id == j['id']))
                UploadRecord.fromJson(j).assetId,
          ];
          for (final t in album.staleTags) {
            await api.call('DELETE', '/tags/${await api.ensureTag(t)}/assets', {'ids': all});
          }
          album.staleTags = [];
          await db.put('albums', album.id, album.toJson());
        }
        for (final r in entry.value) {
          r.syncedAlbumId = album.id;
          await db.put('uploads', r.id, r.toJson());
          _done++;
          here++;
        }
        _status(todo.length - here);
      }
      // Descriptions, for photos already in Immich. A key without asset.update stops here, not the rest.
      String? noteError;
      for (final e in _notesFor('immich').entries) {
        final r = records[e.key];
        if (r == null) continue;
        try {
          await api.call('PUT', '/assets/${r.assetId}', {'description': e.value});
          await _noteSynced('immich', e.key, e.value);
        } catch (err) {
          noteError = 'Descriptions didn\'t sync (the API key needs asset.update): $err';
          break;
        }
      }
      // Ratings (unrated is null in Immich) and keywords (as Immich tags), the same way.
      if (noteError == null) {
        try {
          for (final e in _ratingsFor('immich').entries) {
            final r = records[e.key];
            if (r == null) continue;
            await api.call('PUT', '/assets/${r.assetId}', {'rating': e.value == 0 ? null : e.value});
            await _noteSynced('immich', e.key, e.value, field: 'rating');
          }
          for (final e in _keywordsFor('immich').entries) {
            final r = records[e.key];
            if (r == null) continue;
            final (now, had) = e.value;
            for (final k in now.where((k) => !had.contains(k))) {
              await api.tag(await api.ensureTag(k), [r.assetId]);
            }
            for (final k in had.where((k) => !now.contains(k))) {
              await api.call('DELETE', '/tags/${await api.ensureTag(k)}/assets', {'ids': [r.assetId]});
            }
            await _noteSynced('immich', e.key, now.join('\n'), field: 'keywords');
          }
          // A color label is an Immich tag under Label/ ("Label/Red").
          for (final e in _labelsFor('immich').entries) {
            final r = records[e.key];
            if (r == null) continue;
            final (now, had) = e.value;
            if (had.isNotEmpty) await api.call('DELETE', '/tags/${await api.ensureTag('Label/$had')}/assets', {'ids': [r.assetId]});
            if (now.isNotEmpty) await api.tag(await api.ensureTag('Label/$now'), [r.assetId]);
            await _noteSynced('immich', e.key, now, field: 'label');
          }
        } catch (err) {
          noteError = 'Ratings or keywords didn\'t sync (the API key needs asset.update, tag.create, tag.asset): $err';
        }
      }
      await _dropRetired(api, records.values);
      await _pullAlbumNames(api);
      if (noteError != null && failed.isEmpty) throw Exception(noteError);
      if (failed.isNotEmpty) {
        throw Exception([
          if (failed.length > 1) '${failed.length} didn\'t upload',
          ...failed.take(3),
          if (failed.length > 3) '…',
        ].join('\n'));
      }
    } finally {
      api.close();
    }
  }

  /// [ids] by the Immich tag each gets in [a] (a year album tags each photo by its month).
  Map<String, List<String>> _byTag(Album a, List<String> ids, Map<String, int> taken) {
    final out = <String, List<String>>{};
    for (final id in ids) {
      out.putIfAbsent(photoTag(a, taken[id]), () => []).add(id);
    }
    return out;
  }

  /// Deletes the Immich albums of month albums merged into years once nothing is left in them.
  Future<void> _dropRetired(ImmichApi api, Iterable<UploadRecord> records) async {
    for (final a in albums.where((a) => a.retired && a.immichAlbumId != null)) {
      if (records.any((r) => r.syncedAlbumId == a.id)) continue;
      Map? info;
      try {
        info = await api.call('GET', '/albums/${a.immichAlbumId}?withoutAssets=true') as Map?;
      } catch (_) {
        // Already gone.
      }
      // Something else was put in it in Immich: leave it.
      if (info != null && (info['assetCount'] as num? ?? 0) > 0) continue;
      if (info != null) await api.call('DELETE', '/albums/${a.immichAlbumId}');
      a.immichAlbumId = null;
      await db.put('albums', a.id, a.toJson());
    }
  }

  /// A file store's client; values it learns (an SFTP host key) are saved into its settings.
  FileStore _make(StoreDef def) => def.make!(store(def.key), (k, v) => saveStore(def.key, fields: {k: v}));

  /// Albums a service already has under an older title (renamed in Winnow since).
  List<Album> _renamedFor(String key, String? Function(Album) remoteId) => [
        for (final a in albums)
          if (remoteId(a) != null && a.syncedTitles[key] != null && a.syncedTitles[key] != albumTitle(a)) a,
      ];

  Future<void> _markSynced(Album a, String key) async {
    a.syncedTitles = {...a.syncedTitles, key: albumTitle(a)};
    await db.put('albums', a.id, a.toJson());
  }

  AlbumService _makeAlbums(StoreDef def) => def.albums!(store(def.key), (k, v) => saveStore(def.key, fields: {k: v}));

  Future<Map<String, AlbumRecord>> _albumRecords(String table) async => _byId(await db.all(table), AlbumRecord.fromJson);

  Future<List<Item>> _pendingAlbums(String key, Map<String, AlbumRecord> recs, bool videos, bool raw) =>
      _scan(_syncItems(raw), (i) => _keptFiled(i, videos, key) && recs[i.id]?.albumId != _dec(i.id)!.albumId);

  /// Uploads kept photos to an album service (PhotoPrism, Synology Photos) into albums of the same names; photos
  /// refiled in Winnow move between those albums, renamed albums are renamed there.
  Future<void> _syncAlbums(StoreDef def) async {
    final c = store(def.key);
    final recs = await _albumRecords(def.key);
    final todo = await _pendingAlbums(def.key, recs, c.videos, c.raw);
    final renamed = _renamedFor(def.key, (a) => a.remoteIds[def.key]);
    if (todo.isEmpty && renamed.isEmpty) return;
    final api = _makeAlbums(def);
    try {
      await api.authorize();
      for (final a in renamed) {
        final rid = await api.ensureAlbum(albumTitle(a), a.remoteIds[def.key]);
        a.remoteIds = {...a.remoteIds, def.key: rid};
        await _markSynced(a, def.key);
      }
      var here = 0;
      _status(todo.length);
      final byAlbum = <String, List<Item>>{};
      for (final i in todo) {
        byAlbum.putIfAbsent(_dec(i.id)!.albumId!, () => []).add(i);
      }
      for (final entry in byAlbum.entries) {
        final album = albums.where((a) => a.id == entry.key).firstOrNull;
        if (album == null) continue;
        final rid = await api.ensureAlbum(albumTitle(album), album.remoteIds[def.key]);
        album.remoteIds = {...album.remoteIds, def.key: rid};
        await _markSynced(album, def.key);
        // Already there, filed elsewhere: out of the old album, into this one.
        final moving = entry.value.where((i) => recs[i.id] != null).toList();
        final byOld = <String, List<String>>{};
        for (final i in moving) {
          final old = albums.where((a) => a.id == recs[i.id]!.albumId).firstOrNull?.remoteIds[def.key];
          if (old != null && old != rid) byOld.putIfAbsent(old, () => []).add(recs[i.id]!.remoteId);
        }
        for (final o in byOld.entries) {
          await api.remove(o.key, o.value);
        }
        if (moving.isNotEmpty) await api.add(rid, [for (final i in moving) recs[i.id]!.remoteId]);
        for (final i in moving) {
          recs[i.id]!.albumId = album.id;
          await db.put(def.key, i.id, recs[i.id]!.toJson());
          _done++;
          _status(todo.length - ++here);
        }
        for (final i in entry.value.where((i) => recs[i.id] == null)) {
          await _holdLease();
          final rec = AlbumRecord(id: i.id, remoteId: await api.upload(i, rid), albumId: album.id);
          recs[i.id] = rec;
          await db.put(def.key, rec.id, rec.toJson());
          _done++;
          _status(todo.length - ++here);
        }
      }
    } finally {
      api.close();
    }
  }

  /// Uploads kept photos to a file store (B2, WebDAV, S3, SFTP) at their album's path; photos whose album changed (or was
  /// renamed) move there.
  Future<void> _syncFiles(StoreDef def) async {
    final c = store(def.key);
    final api = _make(def);
    final table = def.key;
    try {
      final recs = await _files(table);
      final todo = await _pendingFiles(def.key, recs, c.folder, c.videos, c.raw);
      if (todo.isEmpty) return;
      await api.authorize();
      final taken = {for (final r in recs.values) r.fileName: r.id};
      // What's already in each destination folder, listed once per sync, by file name.
      final listed = <String, Map<String, RemoteFile>>{};
      Future<Map<String, RemoteFile>> there(String dir) async =>
          listed[dir] ??= {for (final f in await api.list(dir)) f.name: f};
      var here = 0;
      _status(todo.length);
      for (final item in todo) {
        final album = albums.firstWhere((a) => a.id == _dec(item.id)!.albumId);
        var name = storePath(c.folder, album, item.name);
        final dir = dirOf(name);
        final inDir = await there(dir);
        final old = recs[item.id];
        String fileId;
        var stamp = _stamp(item);
        if (old != null && _fileAt(old, item, album, c.folder)) {
          // In place already, only edited (an .xmp sidecar): upload over it.
          await _holdLease();
          final newId = await api.upload(item, old.fileName);
          final rec = FileRecord(id: item.id, fileId: newId, fileName: old.fileName, album: old.album, stamp: stamp);
          recs[item.id] = rec;
          await db.put(table, rec.id, rec.toJson());
          _done++;
          _status(todo.length - ++here);
          continue;
        }
        final match = old == null ? await _alreadyThere(api, item, inDir.values, taken) : null;
        if (match != null) {
          // The same file is already there (an earlier upload, another device): keep it, don't upload a copy.
          name = match.path;
          fileId = match.id;
        } else {
          // Never overwrite a different file with the same name.
          bool clash(String n) => inDir.containsKey(n.split('/').last) || (taken[n] != null && taken[n] != item.id);
          if (clash(name)) name = withSuffix(name, clashTag(item.id));
          for (var k = 2; clash(name); k++) {
            name = withSuffix(storePath(c.folder, album, item.name), '${clashTag(item.id)}_$k');
          }
          await _holdLease();
          fileId = old == null ? await api.upload(item, name) : await api.move(old, name);
          // A move takes the copy that's there; if the sidecar changed since, the next sync uploads it over that.
          if (old != null) stamp = old.stamp;
          if (old != null) listed[dirOf(old.fileName)]?.remove(old.fileName.split('/').last);
          inDir[name.split('/').last] = RemoteFile(name, fileId, -1);
        }
        if (old != null) taken.remove(old.fileName);
        taken[name] = item.id;
        final rec = FileRecord(id: item.id, fileId: fileId, fileName: name, album: albumTitle(album), stamp: stamp);
        await api.filed(rec, old);
        recs[item.id] = rec;
        await db.put(table, rec.id, rec.toJson());
        _done++;
        _status(todo.length - ++here);
      }
      await api.finish();
    } finally {
      api.close();
    }
  }

  /// A file among [files] with the same bytes as [item] that no other photo's record points at, if any (same name
  /// checked first).
  Future<RemoteFile?> _alreadyThere(FileStore api, Item item, Iterable<RemoteFile> files, Map<String, String> taken) async {
    final local = await item.file();
    if (local == null) return null;
    final size = await local.length();
    final candidates = files.where((f) => f.size == size && (taken[f.path] == null || taken[f.path] == item.id)).toList()
      ..sort((a, b) => (a.name == item.name ? 0 : 1).compareTo(b.name == item.name ? 0 : 1));
    for (final f in candidates) {
      if (await sameFile(api, local, size, f)) return f;
    }
    return null;
  }

  /// What the one-time duplicate repair did, for the Google Photos page ('' if nothing to report).
  String googleRepairNote = '';

  Future<void> clearGoogleRepairNote() async {
    googleRepairNote = '';
    await _set('gphotosRepairNote', '');
  }

  /// Once: undoes duplicates left by two syncs at once (before 0.75.2): every photo Winnow tracks goes into the album
  /// it tracks for it; copies it doesn't track go to a "Winnow duplicates" album to delete; emptied albums are renamed
  /// "Empty, delete: …". Google doesn't let Winnow delete anything, so the user finishes in Google Photos. Adds come
  /// before removes, so an interrupted repair leaves nothing outside an album, and it runs again until it finishes.
  Future<void> _repairGoogle(GPhotosApi api, Map<String, GRecord> recs) async {
    if (recs.isEmpty || await db.getMeta<bool>('gphotosRepaired') == true) return;
    final byId = {for (final a in albums) a.id: a};
    // Where each tracked photo belongs.
    final want = <String, String>{};
    for (final r in recs.values) {
      final gid = byId[r.albumId]?.googleAlbumId;
      if (gid != null) want[r.mediaItemId] = gid;
    }
    final tracked = {for (final a in albums) if (a.googleAlbumId != null) a.googleAlbumId!};
    const dupTitle = 'Winnow duplicates';
    final all = await api.albums();
    final has = <String, Set<String>>{};
    for (final g in all) {
      has[g.id] = (await api.albumItems(g.id)).toSet();
    }
    var dup = all.where((g) => g.title == dupTitle).firstOrNull?.id;
    final strays = <String>{for (final items in has.values) ...items.where((m) => !want.containsKey(m))};
    // Adds first.
    final missing = <String, List<String>>{};
    want.forEach((m, gid) {
      if (has.containsKey(gid) && !has[gid]!.contains(m)) missing.putIfAbsent(gid, () => []).add(m);
    });
    for (final e in missing.entries) {
      await api.add(e.key, e.value);
    }
    final strayList = strays.where((m) => dup == null || !has[dup]!.contains(m)).toList();
    if (strayList.isNotEmpty) {
      dup ??= await api.newAlbum(dupTitle);
      await api.add(dup, strayList);
    }
    // Then out of the albums they don't belong in.
    var emptied = 0;
    for (final g in all) {
      if (g.id == dup) continue;
      final out = [for (final m in has[g.id]!) if (want[m] != g.id) m];
      if (out.isNotEmpty) await api.remove(g.id, out);
      if (!tracked.contains(g.id) && has[g.id]!.length == out.length && !g.title.startsWith('Empty, delete: ')) {
        await api.retitle(g.id, 'Empty, delete: ${g.title}');
        emptied++;
      }
    }
    await db.setMeta('gphotosRepaired', true);
    if (strays.isNotEmpty || emptied > 0) {
      googleRepairNote = [
        if (strays.isNotEmpty)
          '${strays.length} extra ${strays.length == 1 ? 'copy' : 'copies'} moved to "$dupTitle": open it in Google '
              'Photos, select all, delete, then delete the album.',
        if (emptied > 0)
          '$emptied duplicate ${emptied == 1 ? 'album is' : 'albums are'} now empty and named "Empty, delete: …": '
              'delete ${emptied == 1 ? 'it' : 'them'} in Google Photos.',
      ].join(' ');
      await _set('gphotosRepairNote', googleRepairNote);
    }
  }

  /// Uploads kept photos to Google Photos into albums Winnow makes there (same names); photos refiled in Winnow move
  /// between those albums.
  Future<void> _syncGoogle() async {
    final recs = await _gRecords();
    final todo = await _pendingGoogle(recs);
    final renamed = _renamedFor('google', (a) => a.googleAlbumId);
    final repaired = recs.isEmpty || await db.getMeta<bool>('gphotosRepaired') == true;
    if (todo.isEmpty && renamed.isEmpty && repaired && !_notesFor('google').keys.any(recs.containsKey)) return;
    final api = await GPhotosApi.connect();
    if (api == null) {
      if (_background) return;
      throw Exception('sign in again (Settings > Google Photos)');
    }
    try {
      await _repairGoogle(api, recs);
      for (final a in renamed) {
        await api.ensureAlbum(a);
        await _markSynced(a, 'google');
      }
      var here = 0;
      _status(todo.length);
      final byAlbum = <String, List<Item>>{};
      for (final i in todo) {
        byAlbum.putIfAbsent(_dec(i.id)!.albumId!, () => []).add(i);
      }
      for (final entry in byAlbum.entries) {
        final album = albums.where((a) => a.id == entry.key).firstOrNull;
        if (album == null) continue;
        final gid = await api.ensureAlbum(album);
        await _markSynced(album, 'google');
        // Already in Google, filed elsewhere: out of the old album, into this one.
        final moving = entry.value.where((i) => recs[i.id] != null).toList();
        final byOld = <String, List<String>>{};
        for (final i in moving) {
          final old = albums.where((a) => a.id == recs[i.id]!.albumId).firstOrNull?.googleAlbumId;
          if (old != null) byOld.putIfAbsent(old, () => []).add(recs[i.id]!.mediaItemId);
        }
        for (final o in byOld.entries) {
          await api.remove(o.key, o.value);
        }
        if (moving.isNotEmpty) await api.add(gid, [for (final i in moving) recs[i.id]!.mediaItemId]);
        for (final i in moving) {
          recs[i.id]!.albumId = album.id;
          await db.put('gphotos', i.id, recs[i.id]!.toJson());
          _done++;
          _status(todo.length - ++here);
        }
        // New: upload, then create in batches of 50 straight into the album.
        final fresh = entry.value.where((i) => recs[i.id] == null).toList();
        for (var b = 0; b < fresh.length; b += 50) {
          final batch = fresh.sublist(b, (b + 50).clamp(0, fresh.length));
          await _holdLease();
          final uploads = [for (final i in batch) (token: await api.upload(i), name: i.name)];
          await _holdLease(); // uploading the batch can take minutes
          final ids = await api.create(uploads, gid);
          for (var k = 0; k < batch.length && k < ids.length; k++) {
            final id = ids[k];
            if (id == null) continue;
            final rec = GRecord(id: batch[k].id, mediaItemId: id, albumId: album.id);
            recs[rec.id] = rec;
            await db.put('gphotos', rec.id, rec.toJson());
            _done++;
            _status(todo.length - ++here);
          }
        }
      }
      // Descriptions, for photos already in Google Photos.
      for (final e in _notesFor('google').entries) {
        final r = recs[e.key];
        if (r == null) continue;
        await api.describe(r.mediaItemId, e.value);
        await _noteSynced('google', e.key, e.value);
      }
    } finally {
      api.close();
    }
  }

  /// Free up space: kept photos every integration that's on has filed (checked on the server first) go to the
  /// phone's trash (30 days to restore). Photos restored from there are never removed again. Not in the background:
  /// Android may ask to confirm.
  Future<void> _freeUp() async {
    // Something that holds a copy has to be on (Apple albums are the same photos).
    if (freeUp == 'off' || _background || !(_immichOn || _googleOn || _storesOn.any((d) => d.backup))) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final before = freeUp == '30d' ? now - 30 * day : now;
    final freed = ((await db.getMeta<List>('freed')) ?? []).cast<String>().toSet();
    final ups = await _uploadRecords();
    final byAlbum = {for (final a in albums) a.id: a};
    final files = {for (final d in _storesOn) if (!d.isAlbums) d.key: await _files(d.key)};
    final remote = {for (final d in _storesOn) if (d.isAlbums) d.key: await _albumRecords(d.key)};
    final gs = await _gRecords();
    // A photo goes with its RAW and sidecar files: the RAW has to be everywhere the photo is (each integration that's
    // on uploads RAW), a sidecar in every file storage that keeps them, and somewhere at least.
    final parents = _parents;
    bool carries(bool raw, bool fileStore, Item x) =>
        !parents.containsKey(x.id) || (raw && (fileStore || !isSidecarPath(x.id)));
    final rawEverywhere = !(_immichOn && !immich.raw) &&
        !(_googleOn && !google.raw) &&
        _storesOn.every((d) => store(d.key).raw);
    List<Item> group(Item i) => [i, for (final f in i.extras) Item.extra(i, f)];
    bool held(Item x, String album) {
      if (parents.containsKey(x.id) && !isSidecarPath(x.id) && !rawEverywhere) return false;
      var somewhere = false;
      if (_immichOn && syncsAlbum('immich', album) && carries(immich.raw, false, x)) {
        if (ups[x.id]?.syncedAlbumId != album) return false;
        somewhere = true;
      }
      for (final d in _storesOn) {
        if (!syncsAlbum(d.key, album) || !carries(store(d.key).raw, !d.isAlbums, x)) continue;
        if (d.isAlbums) {
          if (remote[d.key]![x.id]?.albumId != album) return false;
        } else {
          final r = files[d.key]![x.id];
          if (r == null || !_fileAt(r, x, byAlbum[album], store(d.key).folder)) return false;
        }
        somewhere = true;
      }
      if (_googleOn && syncsAlbum('google', album) && carries(google.raw, false, x)) {
        if (gs[x.id]?.albumId != album) return false;
        somewhere = true;
      }
      return somewhere;
    }

    final candidates = (await _scan(items, (i) {
      if (!_keptFiled(i, true) || freed.contains(i.id) || i.taken >= before) return false;
      final album = decided[i.id]!.albumId!;
      return group(i).every((x) => held(x, album));
    }))
        .take(300)
        .toList();
    if (candidates.isEmpty) return;
    final safe = <Item>[];
    final immichApi = _immichOn ? ImmichApi(immich) : null;
    final storeApis = {for (final d in _storesOn) if (!d.isAlbums) d.key: _make(d)};
    final albumApis = {for (final d in _storesOn) if (d.isAlbums) d.key: _makeAlbums(d)};
    final gApi = _googleOn ? await GPhotosApi.connect() : null;
    if (_googleOn && gApi == null) return;
    // Still there, checked on each server, for the photo and each of its files.
    Future<bool> there(Item x, String album) async {
      if (immichApi != null && syncsAlbum('immich', album) && carries(immich.raw, false, x)) {
        final a = await immichApi.call('GET', '/assets/${ups[x.id]!.assetId}') as Map;
        if (a['isTrashed'] == true) return false;
      }
      for (final e in storeApis.entries) {
        if (syncsAlbum(e.key, album) && carries(store(e.key).raw, true, x) && !await e.value.exists(files[e.key]![x.id]!)) return false;
      }
      for (final e in albumApis.entries) {
        if (syncsAlbum(e.key, album) && carries(store(e.key).raw, false, x) && !await e.value.exists(remote[e.key]![x.id]!.remoteId)) return false;
      }
      if (gApi != null && syncsAlbum('google', album) && carries(google.raw, false, x) && !await gApi.exists(gs[x.id]!.mediaItemId)) return false;
      return true;
    }

    try {
      for (final a in storeApis.values) {
        await a.authorize();
      }
      for (final a in albumApis.values) {
        await a.authorize();
      }
      for (final i in candidates) {
        var all = true;
        for (final x in group(i)) {
          if (!await there(x, decided[i.id]!.albumId!)) {
            all = false;
            break;
          }
        }
        if (all) safe.add(i);
      }
    } finally {
      immichApi?.close();
      for (final a in storeApis.values) {
        a.close();
      }
      for (final a in albumApis.values) {
        a.close();
      }
      gApi?.close();
    }
    if (safe.isEmpty) return;
    final moved = await media.trash(safe);
    if (moved.isEmpty) return;
    await db.setMeta('freed', [...freed, ...moved]);
    freedCount += moved.length;
    await reload();
  }
}

final _rand = Random.secure();

String _uuid() {
  final b = List<int>.generate(16, (_) => _rand.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
  final s = [for (var i = 0; i < 16; i++) h(i)].join();
  return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-${s.substring(16, 20)}-${s.substring(20)}';
}

String newId() => _uuid();

/// This copy's sync lease went to the other copy: stop quietly, the other one carries on.
class _LeaseLost implements Exception {
  const _LeaseLost({this.cancelled = false});

  /// Stopped by the notification's Cancel, not by the other copy.
  final bool cancelled;
}
