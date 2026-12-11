import 'package:material_ui/material_ui.dart';
import 'package:winnow_native/winnow_native.dart';

import '../gphotos.dart';
import '../media.dart' as media;
import '../models.dart';
import '../state.dart';
import '../store.dart';
import '../stores.dart';
import 'common.dart';

// Settings pages for the file stores (Nextcloud / WebDAV, SFTP, S3, B2) and Google Photos.

/// Page frame: top bar, back to Settings, then [children].
Widget _page(AppState s, String title, bool on, String doing, List<Widget> children) => Column(children: [
      TopBar(s, title: Text(title), subtitle: Text(on ? doing : 'Off')),
      Expanded(
        child: pageList([
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
                onPressed: () => s.go(Screen.settings), icon: const Icon(Icons.chevron_left), label: const Text('Settings')),
          ),
          ...children,
          const SizedBox(height: 24),
        ]),
      ),
    ]);

Widget _muted(String text) =>
    Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(text, style: const TextStyle(color: C.muted)));

Widget _field(String label, TextEditingController c, String hint, VoidCallback save,
        {bool secret = false, TextInputType? type, int lines = 1}) =>
    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 14),
      Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      TextField(
        controller: c,
        obscureText: secret,
        autocorrect: false,
        keyboardType: type,
        minLines: lines,
        maxLines: lines,
        decoration: InputDecoration(hintText: hint, border: const OutlineInputBorder(), isDense: true),
        onSubmitted: (_) => save(),
      ),
    ]);

/// What "Use existing albums" does (album services and Immich).
const existingAlbumsHelp =
    'Albums already there become Winnow albums you can file into. "2024-06 Beach" or "2024 Kids school" show in the '
    'album bar for photos from that month or year; any album can be found by searching. Renames come back too.';

const _folderAlbumsHelp =
    'Album folders already there (YYYY/YYYY-MM name, YYYY/YYYY name and Albums/name) become Winnow albums you can '
    'file into. Dated ones show in the album bar for photos from that month or year; any album can be found by searching.';

const _deviceAlbumsHelp =
    'Albums already in your library become Winnow albums you can file into. Ones named like "2024-06 Beach" show in the '
    'album bar for photos from that month; any album can be found by searching.';

Widget _choice<T>(String label, String? help, List<(T, String)> options, T value, ValueChanged<T> pick) =>
    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 14),
      Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
      if (help != null) ...[const SizedBox(height: 4), Text(help, style: const TextStyle(color: C.muted))],
      const SizedBox(height: 6),
      Choices(options: options, value: value, onPick: pick),
    ]);

/// What the RAW files choice means, under it.
const rawHelp = 'A photo shot as RAW and JPEG is one photo here. Upload sends the RAW with it (and its .xmp edits, to file '
    'storage); JPEG only leaves the RAW on this computer.';

/// Which Winnow albums go to integration [storeKey]: all by default; the ones turned off stay on the device.
class SyncAlbums extends StatelessWidget {
  const SyncAlbums(this.s, this.storeKey, {super.key});

  final AppState s;
  final String storeKey;

  List<Album> get _albums => [for (final a in s.albums) if (!a.retired) a]..sort((a, b) => b.lastUsedAt.compareTo(a.lastUsedAt));

  Future<void> _pick(BuildContext context) async {
    final all = _albums;
    final skip = {...?s.syncSkip[storeKey]}..retainAll(all.map((a) => a.id));
    final counts = s.albumCounts;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Albums'),
          content: SizedBox(
            width: 400,
            child: all.isEmpty
                ? const Text('No albums yet.')
                : Column(mainAxisSize: MainAxisSize.min, children: [
                    Row(children: [
                      TextButton(onPressed: () => set(skip.clear), child: const Text('All')),
                      TextButton(onPressed: () => set(() => skip.addAll(all.map((a) => a.id))), child: const Text('None')),
                    ]),
                    Flexible(
                      child: ListView(shrinkWrap: true, children: [
                        for (final a in all)
                          CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            controlAffinity: ListTileControlAffinity.leading,
                            activeColor: C.accent,
                            value: !skip.contains(a.id),
                            title: Text(albumTitle(a)),
                            secondary: Text('${counts[a.id] ?? 0}', style: const TextStyle(color: C.muted)),
                            onChanged: (v) => set(() => v == true ? skip.remove(a.id) : skip.add(a.id)),
                          ),
                      ]),
                    ),
                  ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok == true) await s.setSyncSkip(storeKey, skip);
  }

  @override
  Widget build(BuildContext context) {
    final all = _albums;
    final off = all.where((a) => !s.syncsAlbum(storeKey, a.id)).length;
    final on = all.length - off;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 14),
      const Text('Albums', style: TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      _muted(off == 0
          ? 'Every album, and new ones too.'
          : '$on of ${all.length} albums. New albums upload too; the ones turned off stay on this device '
              '(anything already uploaded stays there).'),
      const SizedBox(height: 6),
      Btn('Choose albums', onTap: () => _pick(context)),
    ]);
  }
}

/// The options every integration has: upload on/off, network, background, videos, RAW, and its status.
List<Widget> _options(
  AppState s,
  String name, {
  required bool enabled,
  required bool wifiOnly,
  required String background,
  required bool videos,
  required bool raw,
  required Future<void> Function(bool) setEnabled,
  required ValueChanged<bool> setWifi,
  required ValueChanged<String> setBackground,
  required ValueChanged<bool> setVideos,
  required ValueChanged<bool> setRaw,
  // The integration's key, for its album choice ('immich', 'google' or a store's).
  required String storeKey,
  // On the device itself (Apple albums): no network options, nothing is uploaded.
  bool local = false,
}) {
  final sync = s.sync;
  final error = s.errorFor(name);
  return [
    _choice('Upload', null, const [(true, 'On'), (false, 'Off')], enabled, setEnabled),
    // A computer uploads while Winnow is open, on whatever network it has.
    if (!media.desktop && !local) _choice('Upload on', null, const [(false, 'Any network'), (true, 'Wi-Fi only')], wifiOnly, setWifi),
    if (media.backgroundUploads && !local) ...[
      _choice('Upload in the background', 'Keeps uploading when Winnow is closed, about every 15 minutes.',
          const [('off', 'Off'), ('charging', 'While charging'), ('always', 'Always')], background, setBackground),
    ],
    _choice('Videos', null, [(true, local ? 'Into albums' : 'Upload'), (false, local ? 'Leave out' : media.desktop ? 'Computer only' : 'Phone only')], videos, setVideos),
    // A photo's RAW (IMG_1234.CR2 beside IMG_1234.JPG) is one photo in Winnow; this is whether it goes up too.
    if (media.useFolders && !local) _choice('RAW files', rawHelp, const [(true, 'Upload'), (false, 'JPEG only')], raw, setRaw),
    SyncAlbums(s, storeKey),
    if (enabled) ...[
      const SizedBox(height: 12),
      Text(
        sync.running
            ? 'Uploading… ${sync.pending} to go'
            : s.syncElsewhere
                ? 'Uploading in the background…'
            : sync.waitingWifi
                ? '${sync.pending} waiting for Wi-Fi'
                : (sync.pending > 0 ? '${sync.pending} waiting' : local ? 'Everything kept is in its album.' : 'Everything kept is backed up.'),
        style: const TextStyle(color: C.muted),
      ),
      if (error.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 6), child: Text(error, style: const TextStyle(color: C.trash))),
      const SizedBox(height: 8),
      Btn('Upload now', onTap: sync.running || s.syncElsewhere ? null : s.runSync),
    ],
  ];
}

/// A file store's page: its fields, folder, Test connection, and the common options.
class StoreScreen extends StatefulWidget {
  const StoreScreen(this.s, {super.key});

  final AppState s;

  @override
  State<StoreScreen> createState() => _StoreScreenState();
}

class _StoreScreenState extends State<StoreScreen> implements SignInUi {
  AppState get s => widget.s;
  StoreDef get def => storeDef(s.storeKey);
  late final _c = {for (final f in def.fields.where((f) => !f.hidden)) f.key: TextEditingController(text: s.store(def.key)[f.key])};
  late final _folder = TextEditingController(text: s.store(def.key).folder);
  String _msg = '';

  bool _codeOpen = false;

  @override
  Future<void> showCode(String code, String url) async {
    await WinnowNative.openUrl(url);
    if (!mounted) return;
    _codeOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: Text('Sign in to ${def.title}'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('On the page that opened ($url), enter this code:'),
          const SizedBox(height: 12),
          SelectableText(code, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: 3)),
          const SizedBox(height: 12),
          const Text('Winnow carries on by itself once you have allowed access.', style: TextStyle(color: C.muted)),
        ]),
        actions: [TextButton(onPressed: () => WinnowNative.openUrl(url), child: const Text('Open the page again'))],
      ),
    ).then((_) => _codeOpen = false);
  }

  @override
  Future<String?> askCode(String url) async {
    await WinnowNative.openUrl(url);
    if (!mounted) return null;
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Sign in to ${def.title}'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Allow access on the page that opened, then copy the code it shows and paste it here.'),
          const SizedBox(height: 12),
          TextField(controller: c, autofocus: true, decoration: const InputDecoration(hintText: 'Code', border: OutlineInputBorder())),
        ]),
        actions: [
          TextButton(onPressed: () => WinnowNative.openUrl(url), child: const Text('Open the page again')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Done')),
        ],
      ),
    );
  }

  @override
  void done() {
    if (_codeOpen && mounted) Navigator.of(context).pop();
  }

  Future<void> _signIn() async {
    setState(() => _msg = 'Signing in…');
    try {
      final fields = await def.signIn!(this);
      await s.saveStore(def.key, fields: fields);
      setState(() => _msg = '');
    } catch (e) {
      setState(() => _msg = "Couldn't sign in: ${'$e'.replaceFirst('Exception: ', '')}");
    }
  }

  Future<void> _save() =>
      s.saveStore(def.key, fields: {for (final e in _c.entries) e.key: e.value.text}, folder: _folder.text);

  Future<void> _test() async {
    await _save();
    setState(() => _msg = 'Checking…');
    try {
      final where = await def.test(s.store(def.key), (k, v) => s.saveStore(def.key, fields: {k: v}));
      setState(() => _msg = 'Connected · $where');
    } catch (e) {
      setState(() => _msg = "Can't connect: ${'$e'.replaceFirst('Exception: ', '')}");
    }
  }

  Future<void> _pull(bool on) async {
    await s.saveStore(def.key, pullAlbums: on);
    if (!on || !def.ready(s.store(def.key))) return;
    setState(() => _msg = 'Reading albums…');
    try {
      final n = await s.pullAlbumsNow(def.key);
      setState(() => _msg = n == 0 ? 'No new albums found' : 'Found $n album${n == 1 ? '' : 's'}');
    } catch (e) {
      setState(() => _msg = "Can't read albums: ${'$e'.replaceFirst('Exception: ', '')}");
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = s.store(def.key);
    return _page(s, def.title, c.enabled, def.library ? 'Filing kept photos' : 'Backing up kept photos', [
      for (final t in def.intro) _muted(t),
      if (!def.isAlbums)
        _muted(
            'Layout: ${_slash(c.folder)}2026/2026-11 Thanksgiving/IMG_1234.jpg; the year\'s catch-all straight in ${_slash(c.folder)}2026/ (by month: 2026/2026-11/); undated albums under ${_slash(c.folder)}Albums/.'),
      if (def.signIn != null)
        if (c['refreshToken'].isNotEmpty)
          Row(children: [
            Expanded(child: Text('Signed in as ${c['account']}', style: const TextStyle(fontWeight: FontWeight.w600))),
            TextButton(
              onPressed: () => s.saveStore(def.key, fields: {'refreshToken': '', 'account': ''}, enabled: false),
              child: const Text('Sign out'),
            ),
          ])
        else
          Btn('Sign in to ${def.title}', icon: Icons.login, onTap: _signIn),
      for (final f in def.fields.where((f) => !f.hidden))
        _field(f.label, _c[f.key]!, f.hint, _save,
            secret: f.secret, type: f.url ? TextInputType.url : (f.lines > 1 ? TextInputType.multiline : null), lines: f.lines),
      if (!def.isAlbums) _field(def.folderLabel, _folder, 'Photos/', _save),
      if (c['hostKey'].isNotEmpty && def.key == 'sftp')
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(children: [
            Expanded(child: _muted('Server identity: ${c['hostKey']}')),
            TextButton(onPressed: () => s.saveStore(def.key, fields: {'hostKey': ''}), child: const Text('Forget')),
          ]),
        ),
      const SizedBox(height: 8),
      Btn(def.library ? 'Check access' : 'Test connection', onTap: _test),
      if (_msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: _muted(_msg)),
      _choice('Existing albums', def.library ? _deviceAlbumsHelp : def.isAlbums ? existingAlbumsHelp : _folderAlbumsHelp,
          const [(true, 'Use them'), (false, "Winnow's only")], c.pullAlbums, _pull),
      ..._options(
        s,
        def.label,
        enabled: c.enabled,
        wifiOnly: c.wifiOnly,
        background: c.background,
        videos: c.videos,
        raw: c.raw,
        storeKey: def.key,
        local: def.library,
        setEnabled: (on) async {
          await _save();
          if (on && !def.ready(s.store(def.key))) {
            return setState(() => _msg = def.signIn != null
                ? 'Sign in first.'
                : 'Fill in ${def.fields.where((f) => !f.optional && !f.hidden).map((f) => f.label.toLowerCase()).join(', ')} first.');
          }
          await s.saveStore(def.key, enabled: on);
        },
        setWifi: (v) => s.saveStore(def.key, wifiOnly: v),
        setBackground: (v) => s.saveStore(def.key, background: v),
        setVideos: (v) => s.saveStore(def.key, videos: v),
        setRaw: (v) => s.saveStore(def.key, raw: v),
      ),
    ]);
  }
}

class GoogleScreen extends StatefulWidget {
  const GoogleScreen(this.s, {super.key});

  final AppState s;

  @override
  State<GoogleScreen> createState() => _GoogleScreenState();
}

class _GoogleScreenState extends State<GoogleScreen> {
  String _msg = '';

  AppState get s => widget.s;

  Future<void> _signIn() async {
    setState(() => _msg = 'Signing in…');
    try {
      final email = await googleSignIn();
      await s.saveGoogle(email: email);
      setState(() => _msg = '');
    } catch (e) {
      setState(() => _msg = "Couldn't sign in: ${'$e'.replaceFirst('Exception: ', '')}");
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = s.google;
    return _page(s, 'Google Photos', c.enabled, 'Backing up kept photos', [
      if (c.enabled && !c.backupOffSeen)
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(border: Border.all(color: C.trash), borderRadius: BorderRadius.circular(12)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Turn off backup in the Google Photos app',
                style: TextStyle(fontWeight: FontWeight.w700, color: C.trash)),
            const SizedBox(height: 4),
            const Text(
              'Otherwise every photo on the phone, culled or not, also uploads from there. In Google Photos: tap your '
              'profile picture → Photos settings → Backup → off.',
              style: TextStyle(color: C.muted),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: Btn('Open Google Photos', onTap: () => WinnowNative.openApp('com.google.android.apps.photos'))),
              const SizedBox(width: 8),
              Expanded(child: Btn("It's off", onTap: () => s.saveGoogle(backupOffSeen: true))),
            ]),
          ]),
        ),
      _muted('Kept photos upload in original quality into albums Winnow makes in Google Photos, named like Winnow\'s. '
          'Moving a photo or renaming an album updates them. Uploads count against your Google storage.'),
      if (s.googleRepairNote.isNotEmpty)
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(border: Border.all(color: C.accent), borderRadius: BorderRadius.circular(12)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Duplicates sorted out', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(s.googleRepairNote, style: const TextStyle(color: C.muted)),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(onPressed: s.clearGoogleRepairNote, child: const Text('Done')),
            ),
          ]),
        ),
      _muted('Google only lets Winnow see and change what it uploaded itself: it can\'t add to albums you made in Google '
          'Photos, and nothing can be deleted from Google through Winnow.'),
      const SizedBox(height: 6),
      if (c.ready) ...[
        Row(children: [
          Expanded(child: Text('Signed in as ${c.email}', style: const TextStyle(fontWeight: FontWeight.w600))),
          TextButton(onPressed: () => s.saveGoogle(email: '', enabled: false), child: const Text('Sign out')),
        ]),
      ] else
        Btn('Sign in with Google', icon: Icons.login, onTap: _signIn),
      if (_msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: _muted(_msg)),
      ..._options(
        s,
        'Google Photos',
        storeKey: 'google',
        enabled: c.enabled,
        wifiOnly: c.wifiOnly,
        background: c.background,
        videos: c.videos,
        raw: c.raw,
        setEnabled: (on) async {
          if (on && !s.google.ready) return setState(() => _msg = 'Sign in first.');
          await s.saveGoogle(enabled: on, backupOffSeen: on ? false : null);
        },
        setWifi: (v) => s.saveGoogle(wifiOnly: v),
        setBackground: (v) => s.saveGoogle(background: v),
        setVideos: (v) => s.saveGoogle(videos: v),
        setRaw: (v) => s.saveGoogle(raw: v),
      ),
    ]);
  }
}

/// "Photos" -> "Photos/", "" -> "" (for showing where files go).
String _slash(String folder) {
  final f = folder.replaceAll(RegExp(r'^/+|/+$'), '');
  return f.isEmpty ? '' : '$f/';
}
