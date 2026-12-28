import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../filter.dart';
import '../fx.dart';
import '../immich.dart';
import '../info.dart';
import '../media.dart' as media;
import '../models.dart';
import '../remote.dart';
import '../state.dart';
import 'album_sheet.dart';
import 'common.dart';
import 'cull.dart' show BestBadge, FlawBadge, StrongBadge;
import '../desktop.dart';
import 'dupes.dart';
import 'remote.dart';

/// Grid mode: every photo without an album, by month, in justified rows. Built lazily, so only rows near the screen
/// exist (thousands of photos scroll without holding thousands of thumbnails).
class GridScreen extends StatefulWidget {
  const GridScreen(this.s, {super.key});

  final AppState s;

  @override
  State<GridScreen> createState() => _GridScreenState();
}

sealed class _Entry {}

class _Header extends _Entry {
  _Header(this.items);
  final List<Item> items;
}

class _Row extends _Entry {
  _Row(this.h, this.items);
  final double h;
  final List<Item> items;
}

class _GridScreenState extends State<GridScreen> {
  // Two-finger pinch: spread for bigger thumbnails, pinch for smaller.
  final _pointers = <int, Offset>{};
  double? _pinchBase;
  final searching = FocusNode();
  final _scroll = ScrollController();

  /// The photo the keyboard is on (a white ring), and the grid as laid out last: rows with each photo's centre.
  String? _cursor;
  var _rows = <({double top, double h, List<({String id, double cx})> cells})>[];

  /// The row each group (a month, or an album in the gallery) starts at, for Tab / Shift+Tab.
  var _groupStarts = <int>[];

  AppState get s => widget.s;

  @override
  void dispose() {
    searching.dispose();
    _scroll.dispose();
    super.dispose();
  }

  static const _headerH = 40.0;

  /// Remembers where each photo sits, so ↑/↓ can find the one above or below and the view can follow the ring.
  void _remember(List<_Entry> entries) {
    var y = 0.0;
    final rows = <({double top, double h, List<({String id, double cx})> cells})>[];
    final starts = <int>[];
    for (final e in entries) {
      switch (e) {
        case _Header():
          starts.add(rows.length);
          y += _headerH;
        case _Row(:final h, :final items):
          var x = 0.0;
          final cells = <({String id, double cx})>[];
          for (final i in items) {
            final w = i.aspect * h;
            cells.add((id: i.id, cx: x + w / 2));
            x += w + 3;
          }
          rows.add((top: y, h: h, cells: cells));
          y += h + 3;
      }
    }
    _rows = rows;
    _groupStarts = starts;
  }

  /// The keys set in Settings (arrow keys and h/j/k/l to start) move the ring, select, delete the selection, clear it
  /// and undo; Tab / Shift+Tab jump between months. Ignored while typing in the album search.
  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (searching.hasFocus || _rows.isEmpty) return KeyEventResult.ignored;
    final k = e.logicalKey;
    // Tab: the first photo of the next month (or album); Shift+Tab: of this one, or the one before.
    if (k == LogicalKeyboardKey.tab) return _group(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
    switch (s.actionFor('grid', k.keyId)) {
      case 'grid.left':
        return _move(0, -1);
      case 'grid.right':
        return _move(0, 1);
      case 'grid.up':
        return _move(-1, 0);
      case 'grid.down':
        return _move(1, 0);
      case 'grid.select':
        if (_cursor == null) return _move(0, 0);
        s.toggleGrid(_cursor!);
        return KeyEventResult.handled;
      case 'grid.clear' when s.gridSel.isNotEmpty:
        s.clearGrid();
        return KeyEventResult.handled;
      case 'grid.delete' when s.gridSel.isNotEmpty:
        s.fileGrid(null);
        return KeyEventResult.handled;
      case 'grid.undo' when s.undoStack.isNotEmpty:
        s.undo();
        return KeyEventResult.handled;
      case 'grid.note' when _cursor != null:
        final on = s.items.where((i) => i.id == _cursor).firstOrNull;
        if (on == null) return KeyEventResult.ignored;
        editNote(context, on);
        return KeyEventResult.handled;
      case 'grid.filter':
        showFilter(context, s);
        return KeyEventResult.handled;
      case 'grid.best' when s.culling == null:
        askBest(context, s);
        return KeyEventResult.handled;
      case 'grid.compare' when s.gridSel.length >= 2:
        desktopFeatures?.openCompare(context, s, s.gridChosen);
        return KeyEventResult.handled;
      case final a? when a.startsWith('grid.label'):
        final on = s.gridSel.isNotEmpty ? s.gridChosen : [for (final i in s.items) if (i.id == _cursor) i];
        if (on.isEmpty) return KeyEventResult.ignored;
        s.label(on, a.substring('grid.label'.length));
        return KeyEventResult.handled;
      case final a? when a.startsWith('grid.rotate'):
        final on = s.gridSel.isNotEmpty ? s.gridChosen : [for (final i in s.items) if (i.id == _cursor) i];
        if (on.isEmpty) return KeyEventResult.ignored;
        rotateAndTell(context, on, a == 'grid.rotateRight' ? 1 : -1);
        return KeyEventResult.handled;
      // The selected photos, else the one under the cursor.
      case final a? when a.startsWith('grid.rate'):
        final n = int.parse(a.substring(a.length - 1));
        final on = s.gridSel.isNotEmpty ? s.gridChosen : [for (final i in s.items) if (i.id == _cursor) i];
        if (on.isEmpty) return KeyEventResult.ignored;
        s.rate(on, n);
        return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _move(int dRow, int dCol) {
    var r = 0, c = 0;
    final at = _cursor == null ? null : _where(_cursor!);
    if (at != null) {
      (r, c) = at;
      if (dCol != 0) {
        // Left/right run on through the rows, in the grid's order.
        c += dCol;
        if (c < 0 && r > 0) {
          r--;
          c = _rows[r].cells.length - 1;
        } else if (c >= _rows[r].cells.length && r < _rows.length - 1) {
          r++;
          c = 0;
        }
        c = c.clamp(0, _rows[r].cells.length - 1);
      } else if (dRow != 0) {
        // Up/down: the photo in the next row whose centre is nearest.
        final cx = _rows[r].cells[c].cx;
        r = (r + dRow).clamp(0, _rows.length - 1);
        final cells = _rows[r].cells;
        c = 0;
        for (var j = 1; j < cells.length; j++) {
          if ((cells[j].cx - cx).abs() < (cells[c].cx - cx).abs()) c = j;
        }
      }
    }
    setState(() => _cursor = _rows[r].cells[c].id);
    _follow(_rows[r]);
    return KeyEventResult.handled;
  }

  KeyEventResult _group(int dir) {
    if (_groupStarts.isEmpty) return KeyEventResult.handled;
    final at = _cursor == null ? null : _where(_cursor!);
    final row = at?.$1 ?? -1;
    int? to;
    if (dir > 0) {
      to = _groupStarts.where((g) => g > row).firstOrNull ?? (at == null ? _groupStarts.first : null);
    } else {
      final here = _groupStarts.lastWhere((g) => g <= row, orElse: () => 0);
      to = (at != null && (at.$1 != here || at.$2 != 0)) ? here : _groupStarts.lastWhere((g) => g < here, orElse: () => here);
    }
    if (to == null) return KeyEventResult.handled;
    setState(() => _cursor = _rows[to!].cells.first.id);
    _follow(_rows[to]);
    return KeyEventResult.handled;
  }

  (int, int)? _where(String id) {
    for (final (r, row) in _rows.indexed) {
      for (final (c, cell) in row.cells.indexed) {
        if (cell.id == id) return (r, c);
      }
    }
    return null;
  }

  /// Scrolls just enough to show the row with the ring.
  void _follow(({double top, double h, List<({String id, double cx})> cells}) row) {
    if (!_scroll.hasClients) return;
    final p = _scroll.position, top = row.top - _headerH, bottom = row.top + row.h + 8;
    final to = top < p.pixels ? top : (bottom > p.pixels + p.viewportDimension ? bottom - p.viewportDimension : null);
    if (to != null) _scroll.animateTo(to.clamp(0, p.maxScrollExtent), duration: const Duration(milliseconds: 120), curve: Curves.easeOut);
  }

  List<_Entry> _entries(double width) {
    final out = <_Entry>[];
    var month = <Item>[];
    String? key;
    void flush() {
      if (month.isEmpty) return;
      out.add(_Header(month));
      for (final r in justify(month, width, s.thumbH)) {
        out.add(_Row(r.h, r.items));
      }
    }

    for (final i in s.backlog) {
      final k = s.byAlbum ? (s.albumOf(i) ?? '') : monthPrefix(i.taken);
      if (k != key) {
        flush();
        month = [];
        key = k;
      }
      month.add(i);
    }
    flush();
    return out;
  }

  double _dist() {
    final p = _pointers.values.toList();
    return (p[0] - p[1]).distance;
  }

  @override
  Widget build(BuildContext context) {
    final sel = s.gridSel;
    final target = s.gridTarget;
    final doomed = s.gridDoomed;
    final months = s.gridMonthsChosen.length;
    String chipLabel(Album a) => a.monthly && months > 1 ? '${s.byYear ? 'By year' : 'By month'} ($months)' : albumTitle(a);
    if (s.screen == Screen.explore && s.gridView == 'duplicates') {
      return Column(children: [
        TopBar(s, title: const Logo(tap: true), subtitle: const Text('Duplicates')),
        SourceBar(s),
        _viewBar(context),
        const SizedBox(height: 6),
        Expanded(child: DuplicatesView(s)),
      ]);
    }
    if (s.screen == Screen.explore && isImmichView(s.gridView)) {
      return Column(children: [
        TopBar(s, title: const Logo(tap: true), subtitle: const Text('Immich')),
        _viewBar(context),
        const SizedBox(height: 6),
        Expanded(child: RemoteExplorer(s, key: ValueKey(s.gridView), view: s.gridView)),
      ]);
    }
    return Focus(
      autofocus: true,
      onKeyEvent: _key,
      child: Column(children: [
      TopBar(
        s,
        title: const Logo(tap: true),
        subtitle:
            SyncLine(s, s.screen == Screen.explore ? '${s.backlog.length} photos' : '${s.unreviewedCount} unreviewed'),
      ),
      SourceBar(s),
      if (s.screen == Screen.explore) ...[_viewBar(context), const SizedBox(height: 6)],
      // The label, with the selection's actions (fill the gaps, clear) on the same line: no row of its own.
      SizedBox(
        height: 24,
        child: Row(children: [
          if (s.culling case final c?) ...[
            Expanded(child: Label('Measuring ${c.done} of ${c.total} photos for the best…')),
            _link(Icons.close, 'Stop', s.stopCull),
          ] else ...[
            Expanded(
              child: Label(sel.isEmpty
                  ? (s.gridView == 'unreviewed' ? 'Pick an album, then select photos' : 'Select photos to move or delete them')
                  : 'Choose album for ${sel.length}${doomed.isNotEmpty ? ' · deletes ${doomed.length} in red' : ''}'),
            ),
            if (sel.isNotEmpty) ...[_link(Icons.flip, 'Invert', s.invertGrid), const SizedBox(width: 12)],
            if (sel.isNotEmpty) _link(Icons.close, 'Clear', s.clearGrid),
          ],
        ]),
      ),
      const SizedBox(height: 4),
      AlbumBar(
        albums: s.gridAlbums,
        more: s.searchAlbums,
        label: chipLabel,
        isTarget: (a) => a.id == target?.id,
        // Only chooses the album; the Move button below does the moving.
        onPick: (a) => a.id == target?.id ? editAlbum(context, s, a) : s.chooseGrid(a.monthly ? monthAlbumId : a.id),
        onEdit: (a) => editAlbum(context, s, a),
        // Dated from the selected photos (oldest); with none selected yet, from the first photo filed into it.
        onNew: (name) => newAlbum(context, s, s.gridOldest, grid: true, name: name),
        focus: searching,
        // "Photos with …": text (keywords, descriptions, names, tags) or, with content search on, what they show.
        onFind: (t) => s.setFilter(PhotoFilter(any: true, rules: [
          FilterRule('text', 'contains', t),
          if (contentOn) FilterRule('shows', 'has', t),
        ])),
      ),
      const SizedBox(height: 4),
      Expanded(
        child: s.backlog.isEmpty
            ? Center(
                child: Text(!s.filter.isEmpty ? 'Nothing matches the filter' : s.gridView == 'unreviewed' ? 'Everything has an album' : 'Nothing here',
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)))
            : Listener(
                onPointerDown: (e) {
                  _pointers[e.pointer] = e.position;
                  if (_pointers.length == 2) _pinchBase = _dist();
                },
                onPointerMove: (e) {
                  _pointers[e.pointer] = e.position;
                  if (_pointers.length == 2 && _pinchBase != null) {
                    final d = _dist();
                    s.setThumbH(s.thumbH * d / _pinchBase!);
                    _pinchBase = d;
                  }
                },
                onPointerUp: (e) => _lift(e.pointer),
                onPointerCancel: (e) => _lift(e.pointer),
                child: LayoutBuilder(builder: (context, box) {
                  final entries = _entries(box.maxWidth);
                  _remember(entries);
                  return ListView.builder(
                    controller: _scroll,
                    itemCount: entries.length,
                    itemBuilder: (context, i) => switch (entries[i]) {
                      // A fixed height, so the keyboard ring can work out where each row is.
                      _Header(:final items) => SizedBox(
                          height: _headerH, child: s.byAlbum ? _albumHeader(items) : _monthHeader(items)),
                      _Row(:final h, :final items) => Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Row(children: [
                            for (final (n, item) in items.indexed) ...[
                              if (n > 0) const SizedBox(width: 3),
                              _cell(item, h, doomed.contains(item.id)),
                            ],
                          ]),
                        ),
                    },
                  );
                }),
              ),
      ),
      Narrow(
        child: Row(children: [
          FilterButton(s),
          const SizedBox(width: 8),
          Expanded(child: SizedBox(height: 36, child: SizeSlider(s, compact: true))),
        ]),
      ),
      Narrow(
        child: Row(children: [
          // Undo is just an icon: half the width it had, which leaves room for Fill when there are gaps.
          Expanded(flex: 3, child: Btn('', icon: Icons.undo, tip: 'Undo${keyHint('grid.undo')}', onTap: s.undoStack.isEmpty ? null : s.undo)),
          const SizedBox(width: 6),
          // Desktop: the selected photos side by side (C).
          if (media.desktop && sel.length >= 2) ...[
            Expanded(flex: 3, child: Btn('', icon: Icons.compare, tip: 'Compare side by side${keyHint('grid.compare')}', onTap: () => desktopFeatures?.openCompare(context, s, s.gridChosen))),
            const SizedBox(width: 6),
          ],
          // Cull to N (desktop): select the best of what's shown (or of the selection). On a phone the review
          // screen's Best button does this burst by burst.
          if (media.desktop) ...[
            Expanded(
              flex: 3,
              child: Btn('', icon: Icons.auto_awesome, tip: 'Select the best…${keyHint('grid.best')}', onTap: s.culling == null ? () => askBest(context, s) : null),
            ),
            const SizedBox(width: 6),
          ],
          if (sel.isNotEmpty && s.gapCount > 0) ...[
            Expanded(flex: 8, child: Btn('Fill ${s.gapCount}', icon: Icons.swap_horiz, color: C.accent, onTap: s.selectBetween)),
            const SizedBox(width: 6),
          ],
          Expanded(
            flex: 13,
            child: Btn(sel.isEmpty ? 'Delete' : 'Delete ${sel.length}', icon: Icons.arrow_back, color: C.trash, tip: 'Delete selected${keyHint('grid.delete')}', onTap: sel.isEmpty ? null : () => s.fileGrid(null)),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 17,
            child: Btn(target == null ? 'Album' : chipLabel(target),
                icon: Icons.arrow_forward,
                bold: true,
                color: C.bg,
                bg: C.keep,
                // With "Delete the gaps" on, filing also deletes the red ones: say so, as the burst buttons do.
                sub: sel.isNotEmpty && doomed.isNotEmpty ? 'keep ${sel.length} · delete ${doomed.length}' : null,
                onTap: sel.isEmpty || target == null ? null : () => s.fileGrid(target.monthly ? monthAlbumId : target.id)),
          ),
        ]),
      ),
    ]),
    );
  }

  /// Which photos the grid shows: Unreviewed, All, or one album (an explorer; selecting + an album moves them).
  Widget _viewBar(BuildContext context) {
    final view = s.gridView;
    final album = s.albums.where((a) => a.id == view).firstOrNull;
    Widget chip(String label, bool on, VoidCallback tap) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: ChoiceChip(
            label: Text(label),
            selected: on,
            onSelected: (_) => tap(),
            selectedColor: C.accent,
            backgroundColor: C.surface,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            labelStyle: TextStyle(color: on ? C.bg : C.text, fontWeight: on ? FontWeight.w600 : null),
            side: BorderSide(color: on ? C.accent : C.line),
          ),
        );
    return SizedBox(
      height: 40,
      child: ListView(scrollDirection: Axis.horizontal, children: [
        chip('All on ${media.device}', view == 'all', () => s.setGridView('all')),
        chip('Reviewed', view == 'reviewed', () => s.setGridView('reviewed')),
        chip('Duplicates', view == 'duplicates', () => s.setGridView('duplicates')),
        chip(album == null ? 'Albums ▾' : '${albumTitle(album)} ▾', album != null, () => _pickAlbum(context)),
        if (s.immich.ready)
          chip(isImmichView(view) ? '${_immichLabel(view)} ▾' : 'Immich ▾', isImmichView(view), () => _pickImmich(context)),
      ]),
    );
  }

  String _immichLabel(String view) => switch (view) {
        immichAll => 'Immich',
        immichOnly => 'Only on Immich',
        _ => s.immichAlbumNames[view.substring(immichAlbumPrefix.length)] ?? 'Immich album',
      };

  /// Immich as the source: everything, only what isn't on this phone, or one Immich album.
  Future<void> _pickImmich(BuildContext context) async {
    final api = ImmichApi(s.immich);
    final albums = api.albums().then((l) => l..sort((a, b) => b.name.compareTo(a.name))).whenComplete(api.close);
    final view = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: C.surface,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.7),
          child: FutureBuilder(
            future: albums,
            builder: (c, snap) => ListView(shrinkWrap: true, children: [
              ListTile(
                leading: const Icon(Icons.cloud_outlined),
                title: const Text('Everything on Immich'),
                onTap: () => Navigator.pop(c, immichAll),
              ),
              ListTile(
                leading: const Icon(Icons.cloud_off_outlined),
                title: const Text('Only on Immich'),
                subtitle: Text('Not on this ${media.device}'),
                onTap: () => Navigator.pop(c, immichOnly),
              ),
              const Divider(),
              if (snap.hasError) ListTile(title: Text("Can't load albums: ${snap.error}")),
              if (!snap.hasData && !snap.hasError) const ListTile(title: Text('Loading albums…')),
              for (final a in snap.data ?? const <({String id, String name, DateTime? start, DateTime? end})>[])
                ListTile(
                  title: Text(a.name),
                  onTap: () {
                    s.rememberImmichAlbum(a.id, a.name);
                    Navigator.pop(c, '$immichAlbumPrefix${a.id}');
                  },
                ),
            ]),
          ),
        ),
      ),
    );
    if (view != null) s.setGridView(view);
  }

  Future<void> _pickAlbum(BuildContext context) async {
    final counts = s.albumCounts;
    final list = [...s.albums.where((a) => (counts[a.id] ?? 0) > 0)]..sort((a, b) => albumTitle(b).compareTo(albumTitle(a)));
    final id = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: C.surface,
      builder: (c) => SafeArea(
        child: list.isEmpty
            ? const Padding(padding: EdgeInsets.all(24), child: Text('No albums with photos yet.'))
            : ListView(shrinkWrap: true, children: [
                for (final a in list)
                  ListTile(
                    title: Text(albumTitle(a)),
                    trailing: Text('${counts[a.id]}', style: const TextStyle(color: C.muted)),
                    onTap: () => Navigator.pop(c, a.id),
                  ),
              ]),
      ),
    );
    if (id != null) s.setGridView(id);
  }

  void _lift(int pointer) {
    _pointers.remove(pointer);
    if (_pointers.length < 2 && _pinchBase != null) {
      _pinchBase = null;
      s.setThumbH(s.thumbH, save: true);
    }
  }

  Widget _link(IconData? icon, String text, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 16, color: C.accent), const SizedBox(width: 3)],
          Text(text, style: const TextStyle(color: C.accent, fontSize: 13)),
        ]),
      );

  Widget _monthHeader(List<Item> items) {
    final all = items.every((i) => s.gridSel.contains(i.id));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(children: [
        Expanded(child: Text(fmtMonth.format(DateTime.fromMillisecondsSinceEpoch(items.first.taken)), style: const TextStyle(fontWeight: FontWeight.w700))),
        GestureDetector(
          onTap: () => s.toggleMonth(items),
          child: Text('${all ? 'Clear' : 'Select'} ${items.length}', style: const TextStyle(color: C.accent)),
        ),
      ]),
    );
  }

  /// A gallery section: the album (and when its first photo was taken), Move… for the whole album, Select.
  Widget _albumHeader(List<Item> items) {
    final id = s.albumOf(items.first);
    final album = s.albums.where((a) => a.id == id).firstOrNull;
    final all = items.every((i) => s.gridSel.contains(i.id));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(children: [
        Expanded(
          child: Text.rich(
            TextSpan(text: album == null ? 'Not in an album yet' : albumTitle(album), children: [
              if (album != null)
                TextSpan(
                    text: '  ·  ${fmtDay.format(DateTime.fromMillisecondsSinceEpoch(items.map((i) => i.taken).reduce(min)))}',
                    style: const TextStyle(color: C.muted, fontWeight: FontWeight.w400)),
            ]),
            style: const TextStyle(fontWeight: FontWeight.w700),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (album != null) ...[
          GestureDetector(
            onTap: () async {
              final to = await pickAlbum(context, s.albums.where((a) => a.id != album.id && !a.retired).toList(),
                  title: 'Move ${albumTitle(album)} into');
              if (to != null) await s.moveAlbum(album.id, to.id);
            },
            child: const Text('Move…', style: TextStyle(color: C.accent)),
          ),
          const SizedBox(width: 16),
        ],
        GestureDetector(
          onTap: () => s.toggleMonth(items),
          child: Text('${all ? 'Clear' : 'Select'} ${items.length}', style: const TextStyle(color: C.accent)),
        ),
      ]),
    );
  }

  /// Wraps a photo in the keep/delete trace while it's playing.
  Widget _fx(Item item, Widget child) {
    final f = s.fx[item.id];
    return f == null ? child : TraceFx(item: item, keep: f, child: child);
  }

  Widget _cell(Item item, double h, bool doomed) {
    final checked = s.gridSel.contains(item.id);
    // Burst labels, as in review; left out on small tiles, where they'd cover the photo.
    final shot = h >= 90 ? s.gridLabels(item) : null;
    final rated = ratingsOn && (photoRatings[item.id] ?? 0) > 0;
    return QuickHold(
      onTap: () => s.toggleGrid(item.id),
      onHold: () => Navigator.of(context).push(quickRoute(
        (_) => Viewer(s, start: s.backlog.indexWhere((i) => i.id == item.id)),
      )),
      child: SizedBox(
        width: item.aspect * h,
        height: h,
        child: _fx(item, Stack(fit: StackFit.expand, children: [
          Opacity(opacity: doomed ? 0.55 : 1, child: PhotoThumb(item, height: h)),
          if (item.isVideo) const Positioned(bottom: 6, right: 6, child: VideoBadge()),
          if (checked) const Positioned(top: 5, left: 5, child: CheckBadge()),
          if (shot?.best != null)
            Positioned(top: checked ? 34 : 5, left: 5, right: 20, child: Align(alignment: Alignment.topLeft, child: BestBadge(reason: shot!.best!))),
          if (shot != null && shot.best == null && shot.strong != null)
            Positioned(top: checked ? 34 : 5, left: 5, right: 20, child: Align(alignment: Alignment.topLeft, child: StrongBadge(shot.strong!))),
          if (shot?.bad != null)
            Positioned(
              bottom: rated ? 26 : 5,
              left: 5,
              right: item.isVideo ? 40 : 5,
              child: Align(alignment: Alignment.bottomLeft, child: FlawBadge(shot!.bad!)),
            ),
          if (labelsOn && labelColor(photoLabels[item.id] ?? '') != null)
            Positioned(
              top: 6,
              right: 6,
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                    color: Color(labelColor(photoLabels[item.id]!)!), shape: BoxShape.circle, border: Border.all(color: Colors.black54)),
              ),
            ),
          if (rated)
            Positioned(
              bottom: 5,
              left: 5,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(5)),
                child: Text(stars(photoRatings[item.id]!), style: const TextStyle(color: Color(0xFFFBBF24), fontSize: 10, height: 1.2)),
              ),
            ),
          if (checked || doomed)
            IgnorePointer(
              child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: checked ? C.select : C.trash, width: 3))),
            ),
          // The keyboard's place: a white ring (inside any selection border).
          if (item.id == _cursor)
            IgnorePointer(
              child: Padding(
                padding: EdgeInsets.all(checked || doomed ? 3 : 0),
                child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: C.text, width: 2))),
              ),
            ),
        ])),
      ),
    );
  }
}

/// Full-size view from the grid: swipe through neighbours, select, close.
class Viewer extends StatefulWidget {
  const Viewer(this.s, {super.key, required this.start});

  final AppState s;
  final int start;

  @override
  State<Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<Viewer> {
  late final PageController _pages = PageController(initialPage: widget.start);
  late int index = widget.start;
  String? playing;

  /// Pinch zoom (one finger then moves around); pages hold still while zoomed or while two fingers are down.
  final _zoom = TransformationController();
  bool zoomed = false;
  int _fingers = 0;

  /// The photo's area, for the zoom slider.
  Size _box = Size.zero;

  @override
  void initState() {
    super.initState();
    _zoom.addListener(() {
      final z = _zoom.value.getMaxScaleOnAxis() > 1.01;
      if (z != zoomed) setState(() => zoomed = z);
    });
  }

  @override
  void dispose() {
    _pages.dispose();
    _zoom.dispose();
    super.dispose();
  }

  void _touch(int d) {
    final was = _fingers > 1;
    _fingers = max(0, _fingers + d);
    if (was != _fingers > 1) setState(() {});
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.s,
        builder: (context, _) {
          final s = widget.s;
          final list = s.backlog;
          if (list.isEmpty) {
            // The last one was deleted.
            WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) Navigator.pop(context); });
            return const SizedBox();
          }
          final item = list[index.clamp(0, list.length - 1)];
          final sel = s.gridSel.contains(item.id);
          return pagerKeys(shown: () => item, context, _pages, Scaffold(
            backgroundColor: Colors.black,
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Column(children: [
                  Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        // With photo info on, the date is under the photo.
                        if (infoFields.isEmpty) ...[
                          Text(dayOf(item.taken), style: const TextStyle(fontWeight: FontWeight.w700)),
                          Text('${timeOf(item.taken)} · ${item.bucket}', style: const TextStyle(color: C.muted, fontSize: 13)),
                        ] else
                          Text(item.bucket, style: const TextStyle(fontWeight: FontWeight.w700)),
                      ]),
                    ),
                    Text('${index + 1} of ${list.length}', style: const TextStyle(color: C.muted)),
                    if (labelsOn) LabelPicker(item, key: ValueKey('label ${item.id}')),
                    if (ratingsOn) RatingStars(item, key: ValueKey('stars ${item.id}'), color: C.text, size: 20),
                    if (media.canRotate(item))
                      IconButton(icon: const Icon(Icons.rotate_right), tooltip: 'Rotate${keyHint('full.rotateRight')}', onPressed: () => rotateAndTell(context, [item], 1)),
                    IconButton(icon: const Icon(Icons.edit_note), tooltip: '${keywordsOn ? 'Description and keywords' : 'Description'}${keyHint('review.note')}', onPressed: () => editNote(context, item)),
                  ]),
                  Expanded(
                    child: LayoutBuilder(builder: (context, box) {
                    _box = box.biggest;
                    return Listener(
                      onPointerDown: (_) => _touch(1),
                      onPointerUp: (_) => _touch(-1),
                      onPointerCancel: (_) => _touch(-1),
                      child: PageView.builder(
                        controller: _pages,
                        scrollBehavior: pagerScroll,
                        physics: zoomed || _fingers > 1 ? const NeverScrollableScrollPhysics() : null,
                        itemCount: list.length,
                        onPageChanged: (i) => setState(() {
                          index = i;
                          playing = null;
                          _zoom.value = Matrix4.identity();
                        }),
                        itemBuilder: (_, i) => Stack(alignment: Alignment.center, children: [
                          Positioned.fill(
                            child: InteractiveViewer(
                              transformationController: i == index ? _zoom : null,
                              maxScale: 8,
                              child: Center(
                                child: Stack(children: [
                                  Preview(list[i],
                                      play: playing == list[i].id,
                                      onStop: () => setState(() => playing = null),
                                      caption: !zoomed),
                                  if (desktopFeatures != null) Positioned.fill(child: desktopFeatures!.peakingOverlay(list[i])),
                                  if (desktopFeatures != null) Positioned.fill(child: desktopFeatures!.clippingOverlay(list[i])),
                                ]),
                              ),
                            ),
                          ),
                          if (list[i].isVideo && playing != list[i].id)
                            PlayButton(seconds: list[i].duration, onTap: () => setState(() => playing = list[i].id)),
                          // Burst labels as in review: the good at the top, the flaws at the bottom (clear of the caption).
                          if (!zoomed)
                            if (s.gridLabels(list[i]) case final shot?) ...[
                              if (shot.best != null)
                                Positioned(top: 8, child: BestBadge(reason: shot.best!))
                              else if (shot.strong != null)
                                Positioned(top: 8, child: StrongBadge(shot.strong!)),
                              if (shot.bad != null) Positioned(left: 8, bottom: 40, child: FlawBadge(shot.bad!)),
                            ],
                        ]),
                      ),
                    );
                    }),
                  ),
                  // Under the photo, clear of its caption.
                  if (!item.isVideo) ZoomSlider(_zoom, _box),
                  Text(zoomed ? (media.desktop ? 'Scroll out to see the whole photo' : 'Pinch out to see the whole photo') : (media.desktop ? '← → for the next photo · scroll to zoom' : 'Swipe for the next photo · pinch to zoom'),
                      style: const TextStyle(color: C.muted, fontSize: 12.5)),
                  const SizedBox(height: 8),
                  Narrow(
                    child: Row(children: [
                      Expanded(child: Btn('Close', icon: Icons.close, onTap: () => Navigator.pop(context))),
                      const SizedBox(width: 8),
                      // Only this photo, never the selection; the next one slides in.
                      Expanded(child: Btn('Delete', icon: Icons.delete_outline, color: C.trash, onTap: () => s.deleteOne(item))),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Btn(sel ? 'Selected' : 'Select',
                            icon: sel ? Icons.check : null,
                            bold: sel,
                            color: sel ? C.bg : null,
                            bg: sel ? C.select : null,
                            onTap: () => s.toggleGrid(item.id)),
                      ),
                    ]),
                  ),
                ]),
              ),
            ),
          ));
        },
      );
}

/// Filter by photo info (description, file name, folder; photos or videos; dates; resolution). Lit when on, with
/// a clear button beside it.
class FilterButton extends StatelessWidget {
  const FilterButton(this.s, {super.key});

  final AppState s;

  @override
  Widget build(BuildContext context) {
    final f = s.filter;
    final on = !f.isEmpty;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Tooltip(
        message: [
          'Filter${keyHint('grid.filter')}',
          for (final r in f.rules)
            if (r.complete) r.describe(),
        ].join('\n${f.any ? 'or ' : ''}'),
        child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => showFilter(context, s),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: on ? C.accent : C.surface,
            border: Border.all(color: on ? C.accent : C.line),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.filter_list, size: 16, color: on ? C.bg : C.text),
            const SizedBox(width: 4),
            Text(on ? 'Filter · ${f.count}' : 'Filter',
                style: TextStyle(fontSize: 13, color: on ? C.bg : C.text, fontWeight: on ? FontWeight.w600 : null)),
          ]),
        ),
      ),
      ),
      if (on)
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.close, size: 18, color: C.muted),
          tooltip: 'Clear filter',
          onPressed: () => s.setFilter(const PhotoFilter()),
        ),
    ]);
  }
}

/// The filter sheet: "Add filter" adds a rule, which picks a field, then a condition for that field, then a value.
/// Every change applies straight away, so the grid behind shows what matches. With two or more rules, they must all
/// match or any one.
Future<void> showFilter(BuildContext context, AppState s) {
  // A first rule ready to type into when the sheet opens on an empty filter.
  if (s.filter.rules.isEmpty) s.setFilter(s.filter.withRules([FilterRule.on('text')]));
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: C.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (c) => ListenableBuilder(
      listenable: s,
      builder: (c, _) {
        final f = s.filter;
        void set(int i, FilterRule r) => s.setFilter(f.withRules([...f.rules]..[i] = r));
        return Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(c).viewInsets.bottom),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.8),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(child: Text('Filter · ${s.backlog.length} shown', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16))),
                  if (f.rules.isNotEmpty) TextButton(onPressed: () => s.setFilter(const PhotoFilter()), child: const Text('Clear')),
                ]),
                if (f.rules.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Choices(
                      options: const [(false, 'Match all'), (true, 'Match any')],
                      value: f.any,
                      onPick: (v) => s.setFilter(f.matching(any: v)),
                    ),
                  ),
                if (s.contentIndexing case final p? when f.rules.any((r) => r.field == 'shows'))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text('Reading photos for content search: ${p.done} of ${p.total}${s.contentWaiting == null ? '' : ', paused ${s.contentWaiting}'}. More match as it goes.',
                        style: const TextStyle(color: C.muted, fontSize: 13)),
                  ),
                for (final (i, r) in f.rules.indexed)
                  _RuleRow(
                    key: ValueKey('rule ${r.id} ${r.field}'),
                    rule: r,
                    onChanged: (r) => set(i, r),
                    onRemove: () => s.setFilter(f.withRules([...f.rules]..removeAt(i))),
                  ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    icon: const Icon(Icons.add),
                    label: const Text('Add filter'),
                    onPressed: () => s.setFilter(f.withRules([...f.rules, FilterRule.on('text')])),
                  ),
                ),
              ]),
            ),
          ),
        );
      },
    ),
  );
}

/// One rule: field and condition on the first line, the value under them (none for "is empty" and the like).
class _RuleRow extends StatelessWidget {
  const _RuleRow({super.key, required this.rule, required this.onChanged, required this.onRemove});

  final FilterRule rule;
  final ValueChanged<FilterRule> onChanged;
  final VoidCallback onRemove;

  Widget _menu<T>(T value, List<(T, String)> options, ValueChanged<T> pick) => DropdownButton<T>(
        value: value,
        isDense: true,
        underline: const SizedBox(),
        dropdownColor: C.surface,
        borderRadius: BorderRadius.circular(10),
        items: [for (final (v, l) in options) DropdownMenuItem(value: v, child: Text(l))],
        onChanged: (v) => v == null ? null : pick(v),
      );

  @override
  Widget build(BuildContext context) {
    final f = fieldOf(rule.field);
    final ops = filterOps[f.kind]!;
    final takes = ops.firstWhere((o) => o.$1 == rule.op, orElse: () => ops.first).$3;
    final fields = [for (final x in filterFields) if (x.shown || x.id == rule.field) (x.id, x.label)];

    Widget text(String v, String hint, ValueChanged<String> on, {bool number = false, String suffix = ''}) =>
        TextFormField(
          initialValue: v,
          keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : null,
          decoration: InputDecoration(hintText: hint, isDense: true, suffixText: suffix.isEmpty ? null : suffix),
          onChanged: on,
        );
    // Typing, with what's already in the photos offered.
    Widget suggest(String v, String hint, List<String> Function() known, ValueChanged<String> on) => Autocomplete<String>(
          initialValue: TextEditingValue(text: v),
          optionsBuilder: (t) => known().where((k) => k.toLowerCase().contains(t.text.toLowerCase())).take(8),
          onSelected: on,
          fieldViewBuilder: (_, ctl, focus, _) => TextField(
            controller: ctl,
            focusNode: focus,
            decoration: InputDecoration(hintText: hint, isDense: true),
            onChanged: on,
          ),
        );
    Widget date(String v, ValueChanged<String> on) => Btn(
          v.isEmpty ? 'Pick a date' : dayOf(int.parse(v)),
          icon: Icons.calendar_today_outlined,
          onTap: () async {
            final now = DateTime.now();
            final d = await showDatePicker(
              context: context,
              firstDate: DateTime(1990),
              lastDate: now,
              initialDate: v.isEmpty ? now : DateTime.fromMillisecondsSinceEpoch(int.parse(v)),
            );
            if (d != null) on('${DateTime(d.year, d.month, d.day).millisecondsSinceEpoch}');
          },
        );
    Widget value(String v, ValueChanged<String> on) => switch (f.kind) {
          FieldKind.choice => _menu(v, f.options, on),
          FieldKind.date => date(v, on),
          FieldKind.number when rule.field == 'rating' =>
            _menu(v.isEmpty ? '' : v, [('', 'Stars…'), for (var n = 0; n <= 5; n++) ('$n', n == 0 ? 'Unrated' : stars(n))], on),
          FieldKind.number => text(v, rule.field == 'shutter' ? '1/250' : 'Number', on, number: rule.field != 'shutter', suffix: f.unit),
          FieldKind.words => suggest(v, 'Keyword', knownKeywords, on),
          FieldKind.content => suggest(v, 'Anything: dog, beach, red car', knownTags, on),
          FieldKind.text when rule.field == 'camera' || rule.field == 'lens' =>
            suggest(v, f.label, () => knownShotValues?.call(rule.field) ?? const [], on),
          FieldKind.text => text(v, 'Text', on),
        };

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 10),
      decoration: BoxDecoration(color: C.bg, borderRadius: BorderRadius.circular(12), border: Border.all(color: C.line)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          _menu(rule.field, fields, (id) => onChanged(FilterRule.on(id))),
          const SizedBox(width: 10),
          _menu(rule.op, [for (final o in ops) (o.$1, o.$2)], (op) => onChanged(rule.copy(op: op))),
          const Spacer(),
          IconButton(icon: const Icon(Icons.close, size: 18, color: C.muted), tooltip: 'Remove', onPressed: onRemove),
        ]),
        if (takes >= 1 || f.kind == FieldKind.choice)
          Padding(
            padding: const EdgeInsets.only(right: 8, top: 4),
            child: takes == 2
                ? Row(children: [
                    Expanded(child: value(rule.value, (v) => onChanged(rule.copy(value: v)))),
                    const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('and', style: TextStyle(color: C.muted))),
                    Expanded(child: value(rule.value2, (v) => onChanged(rule.copy(value2: v)))),
                  ])
                : value(rule.value, (v) => onChanged(rule.copy(value: v))),
          ),
      ]),
    );
  }
}

/// Asks how many to keep, then selects the best that many (AppState.selectBest).
Future<void> askBest(BuildContext context, AppState s) async {
  final pool = s.cullPool.length;
  final from = s.gridSel.length >= 2 ? 'the ${s.gridSel.length} selected' : 'the $pool shown';
  if (pool < 2) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Nothing to pick from: show or select two or more photos.')));
    return;
  }
  final c = TextEditingController(text: '${max(1, pool ~/ 5)}');
  final n = await showDialog<int>(
    context: context,
    builder: (ctx) {
      void done() => Navigator.pop(ctx, int.tryParse(c.text.trim()));
      return AlertDialog(
        title: const Text('Select the best'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('How many of $from photos to keep? Each moment\'s best comes first (a burst counts once), then the '
              'sharpest, best exposed of the rest; blurred ones last. Measured on this ${media.device}; nothing is '
              'deleted: file the selection, or Invert to select the rest.'),
          const SizedBox(height: 12),
          TextField(
            controller: c,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onSubmitted: (_) => done(),
            decoration: const InputDecoration(hintText: 'Photos to keep', border: OutlineInputBorder()),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: done, child: const Text('Select')),
        ],
      );
    },
  );
  // c isn't disposed here: the dialog's closing animation still uses it.
  if (n == null || n < 1) return;
  await s.selectBest(n);
}
