import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../fx.dart';
import '../info.dart';
import '../media.dart' as media;
import '../keys.dart';
import '../models.dart';
import '../state.dart';
import 'album_sheet.dart';
import 'common.dart';
import 'faces.dart';
import '../desktop.dart';

/// The swipe screen: one photo (swipe right = keep into the green album, left = delete) or a burst card.
class CullScreen extends StatefulWidget {
  const CullScreen(this.s, {super.key});

  final AppState s;

  @override
  State<CullScreen> createState() => _CullScreenState();
}

class _CullScreenState extends State<CullScreen> {
  final chipKeys = <String, GlobalKey>{};
  final card = GlobalKey<SwipeCardState>();
  String? hover;
  String? playing;

  /// The album search; the keyboard shortcuts are off while it's typing.
  final searching = FocusNode();

  AppState get s => widget.s;

  @override
  void initState() {
    super.initState();
    searching.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    searching.dispose();
    super.dispose();
  }

  /// Album chip under a drag point (chips grow a little vertically so they're easy to hit).
  String? targetAt(Offset p) {
    for (final e in chipKeys.entries) {
      final box = e.value.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      final r = (box.localToGlobal(Offset.zero) & box.size).inflate(24);
      if (r.contains(p)) return e.key;
    }
    return null;
  }

  Future<void> decide(Dir dir, bool fx) async {
    playing = null;
    await s.decide(dir, fx: fx);
  }

  /// Keyboard (computers), as set in Settings: delete / keep like the buttons but with the swipe's speed, later, play a
  /// video, undo (also ⌘Z / Ctrl+Z), full size, search albums (also ⌘F / Ctrl+F).
  @override
  Widget build(BuildContext context) {
    // The next bursts get measured now, so their Best badge is ready when they come up (async; no rebuild here).
    s.measureAhead();
    void fling(Dir dir) {
      if (s.current != null) card.currentState?.fling(dir, fx: false);
    }

    void later() {
      if (s.queue.length > s.group.length) s.later();
    }

    void undo() {
      if (s.undoStack.isNotEmpty) s.undo();
    }

    void play() {
      final cur = s.current;
      if (cur != null && cur.isVideo) setState(() => playing = playing == cur.id ? null : cur.id);
    }

    return CallbackShortcuts(
      bindings: searching.hasFocus
          ? const {}
          : {
              // Settings > General > Keyboard; several keys can do one thing.
              for (final (action, run) in <(String, VoidCallback)>[
                ('review.delete', () => fling(Dir.left)),
                ('review.keep', () => fling(Dir.right)),
                ('review.later', later),
                ('review.play', play),
                ('review.undo', undo),
                ('review.search', searching.requestFocus),
                ('review.full', () {
                  final cur = s.current;
                  if (cur != null) FullView.open(context, s.group, cur);
                }),
                ('review.best', s.pickBest),
                ('review.faces', s.toggleFaceCloseUps),
                ('review.compare', () {
                  // A burst, its shots side by side (desktop).
                  if (media.desktop && s.group.length > 1) desktopFeatures?.openCompare(context, s, s.group);
                }),
                ('review.note', () {
                  final cur = s.current;
                  if (cur != null) editNote(context, cur);
                }),
                for (final (a, t) in [('review.rotateRight', 1), ('review.rotateLeft', -1)])
                  (a, () {
                    final cur = s.current;
                    if (cur != null) rotateAndTell(context, [cur], t);
                  }),
                if (labelsOn)
                  for (final l in labelNames)
                    ('review.label$l', () {
                      final cur = s.current;
                      if (cur != null) s.label([cur], l);
                    }),
                if (ratingsOn)
                  for (var n = 1; n <= 5; n++)
                    ('review.rate$n', () {
                      final cur = s.current;
                      if (cur != null) s.rate([cur], n);
                    }),
              ])
                for (final k in s.keysFor(action)) SingleActivator(keyFor(k)): run,
              const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): undo,
              const SingleActivator(LogicalKeyboardKey.keyZ, control: true): undo,
              const SingleActivator(LogicalKeyboardKey.keyF, meta: true): searching.requestFocus,
              const SingleActivator(LogicalKeyboardKey.keyF, control: true): searching.requestFocus,
            },
      child: Focus(autofocus: true, child: _body(context)),
    );
  }

  Widget _body(BuildContext context) {
    final cur = s.current;
    final g = s.group;
    final sel = s.selected;
    final target = s.target;
    return Column(children: [
      TopBar(s,
          title: const Logo(tap: true),
          subtitle: SyncLine(s, cur == null ? 'All caught up' : '${s.queue.length} left')),
      SourceBar(s),
      Align(alignment: Alignment.centerLeft, child: Label(sel.isNotEmpty && !s.burstAll ? 'Choose album for ${sel.length}' : 'Choose album')),
      const SizedBox(height: 4),
      AlbumBar(
        albums: s.barAlbums,
        more: s.searchAlbums,
        label: albumTitle,
        isTarget: (a) => a.id == target?.id,
        onPick: (a) => a.id == target?.id ? editAlbum(context, s, a) : s.choose(a.id),
        onEdit: (a) => editAlbum(context, s, a),
        onNew: cur == null ? null : (name) => newAlbum(context, s, g.first.taken, name: name),
        newLabel: s.barAlbums.isEmpty ? '+ New album' : '+ New',
        focus: searching,
        chipKey: (id) => chipKeys.putIfAbsent(id, GlobalKey.new),
        hover: hover,
      ),
      const SizedBox(height: 8),
      Expanded(
        child: cur == null
            ? _caughtUp(context)
            : SwipeCard(
                key: card,
                cardId: '${g.first.id}/${s.queue.length}',
                zoomId: cur.id,
                disabled: s.isGroup,
                keepLabel: s.isGroup ? (s.burstAll ? 'Keep all ${g.length}' : 'Keep ${sel.length}') : 'Keep in ${target == null ? 'a new album' : albumTitle(target)}',
                trashLabel: s.isGroup ? (s.burstAll ? 'Delete all ${g.length}' : 'Delete ${sel.length}') : 'Delete',
                onSwipe: decide,
                onTap: s.isGroup ? () => s.toggleCheck(cur.id) : null,
                onLongPress: () => FullView.open(context, g, cur),
                onDrag: (p) => setState(() => hover = p == null ? null : targetAt(p)),
                onDrop: (p) {
                  final t = targetAt(p);
                  setState(() => hover = null);
                  if (t == 'new') {
                    newAlbum(context, s, g.first.taken, fileAfter: true);
                    return false;
                  }
                  if (t != null) {
                    s.file(Dir.right, t, fx: false);
                    return true;
                  }
                  return false;
                },
                child: _cardBody(cur),
              ),
      ),
      if (s.isGroup) ...[
        Narrow(child: SizeSlider(s)),
        Text(
          s.burstAll
              ? (sel.isEmpty ? 'Nothing checked · tap a circle to check a photo' : 'All checked · tap a circle to uncheck a photo')
              : '${sel.length} checked · ${g.length - sel.length} unchecked',
          style: const TextStyle(color: C.muted, fontSize: 12.5),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 6),
      ],
      Narrow(child: _footer(context, cur)),
    ]);
  }

  Widget _caughtUp(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('All caught up', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          if (s.pendingTrash.isNotEmpty)
            Btn('Review trash (${s.pendingTrash.length})', color: C.bg, bg: C.accent, onTap: () => s.go(Screen.trash))
          else
            const Text('New photos show up here.', style: TextStyle(color: C.muted)),
          if (s.backlog.isNotEmpty) ...[
            const SizedBox(height: 8),
            Btn('File older photos (${s.backlog.length})', onTap: s.openGrid),
          ],
        ]),
      );

  Widget _cardBody(Item cur) {
    final g = s.group;
    final sel = s.selected;
    final large = Stack(alignment: Alignment.center, children: [
      Positioned.fill(
        child: CardZoomView(child: Preview(cur,
            play: playing == cur.id,
            onStop: () => setState(() => playing = null),
            selected: s.isGroup && sel.contains(cur.id),
            fx: s.fx[cur.id],
            caption: true,
            onCheck: s.isGroup ? () => s.toggleCheck(cur.id) : null)),
      ),
      if (cur.isVideo && playing != cur.id)
        PlayButton(seconds: cur.duration, onTap: () => setState(() => playing = cur.id)),
      // In a burst, the faces up close (F), to compare eyes and expressions shot to shot.
      if (s.isGroup && s.faceCloseUps)
        Positioned(
          right: 8,
          top: 8,
          child: IgnorePointer(child: FaceCloseUps(cur, s.facesOf(cur), size: media.desktop ? 96 : 60, max: media.desktop ? 6 : 4)),
        ),
    ]);
    if (!s.isGroup) return large;
    final best = s.bestOf(g);
    final strong = s.standoutsOf(g), bad = s.flawsOf(g);
    return LayoutBuilder(builder: (context, box) {
      final gridH = box.maxHeight * s.gridFrac;
      return Column(children: [
        Expanded(child: large),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragUpdate: (d) {
            final local = (context.findRenderObject() as RenderBox).globalToLocal(d.globalPosition);
            s.setGridFrac((box.maxHeight - local.dy) / box.maxHeight);
          },
          onVerticalDragEnd: (_) => s.setGridFrac(s.gridFrac, save: true),
          child: SizedBox(
            height: 36,
            width: double.infinity,
            child: Stack(alignment: Alignment.center, children: [
              Container(width: 48, height: 5, decoration: BoxDecoration(color: C.line, borderRadius: BorderRadius.circular(3))),
              Positioned(
                left: 0,
                child: Text('${sel.length} of ${g.length} selected', style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              Positioned(
                right: 0,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  // Check only the suggested best one.
                  if (best != null)
                    Tooltip(
                      message: '${best.reason}: check only it${keyHint('review.best')}',
                      child: TextButton.icon(
                        onPressed: s.pickBest,
                        icon: const Icon(Icons.auto_awesome, size: 18),
                        label: const Text('Best'),
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact, foregroundColor: C.accent),
                      ),
                    ),
                  // Check / uncheck the whole burst.
                  TextButton.icon(
                    onPressed: () => s.setAllChecked(sel.length != g.length),
                    icon: Icon(sel.length == g.length ? Icons.remove_done : Icons.done_all, size: 18),
                    label: Text(sel.length == g.length ? 'Uncheck all' : 'Check all'),
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact, foregroundColor: C.accent),
                  ),
                ]),
              ),
            ]),
          ),
        ),
        SizedBox(
          height: gridH,
          child: LayoutBuilder(builder: (context, gbox) {
            for (final i in g) {
              measureVideo(i, () => mounted ? setState(() {}) : null);
            }
            final rows = justify(g, gbox.maxWidth, s.thumbH);
            return ListView(padding: EdgeInsets.zero, children: [
              for (final row in rows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Row(children: [
                    for (final (n, item) in row.items.indexed) ...[
                      if (n > 0) const SizedBox(width: 3),
                      _burstCell(item, row.h, g.indexOf(item), best: best?.id == item.id ? best!.reason : null, strong: strong[item.id], bad: bad[item.id]),
                    ],
                  ]),
                ),
            ]);
          }),
        ),
      ]);
    });
  }

  Widget _burstCell(Item item, double h, int i, {String? best, List<String>? strong, List<String>? bad}) {
    final checked = s.selected.contains(item.id);
    return GestureDetector(
      onTap: () => i == s.focus ? s.toggleCheck(item.id) : s.setFocus(i),
      onLongPress: () => FullView.open(context, s.group, item),
      child: SizedBox(
        width: item.aspect * h,
        height: h,
        child: _fx(item, Stack(fit: StackFit.expand, children: [
          PhotoThumb(item, height: h),
          if (item.isVideo) const Positioned(bottom: 6, right: 6, child: VideoBadge()),
          // What it does well on top, what's wrong at the bottom.
          if (best != null) Positioned(top: 5, left: 5, right: 5, child: Align(alignment: Alignment.topLeft, child: BestBadge(reason: best))),
          if (best == null && strong != null) Positioned(top: 5, left: 5, child: StrongBadge(strong)),
          if (bad != null) Positioned(bottom: 5, left: 5, right: item.isVideo ? 40 : 5, child: Align(alignment: Alignment.bottomLeft, child: FlawBadge(bad))),
          if (i == s.focus || checked)
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(border: Border.all(color: checked ? C.select : C.text, width: checked ? 3 : 2)),
              ),
            ),
          // Last, so it's on top of the frame and gets the tap.
          Positioned(top: -3, left: -3, child: CheckBadge(checked: checked, onTap: () => s.toggleCheck(item.id))),
        ])),
      ),
    );
  }

  /// Wraps a photo in the keep/delete trace while it's playing.
  Widget _fx(Item item, Widget child) {
    final f = s.fx[item.id];
    return f == null ? child : TraceFx(item: item, keep: f, child: child);
  }

  Widget _footer(BuildContext context, Item? cur) {
    final g = s.group;
    final sel = s.selected;
    final target = s.target;
    final rest = s.burstRest;
    return Row(children: [
      Expanded(flex: 6, child: Btn('', icon: Icons.undo, tip: 'Undo${keyHint('review.undo')}', onTap: s.undoStack.isEmpty ? null : s.undo)),
      const SizedBox(width: 6),
      if (s.isGroup) ...[
        // Desktop: the burst's shots side by side.
        if (media.desktop) ...[
          Expanded(
            flex: 5,
            child: Btn('', icon: Icons.compare, tip: 'Compare side by side${keyHint('review.compare')}', onTap: () => desktopFeatures?.openCompare(context, s, g)),
          ),
          const SizedBox(width: 6),
        ],
        Expanded(
          flex: 15,
          child: Btn(s.burstAll ? 'Delete all ${g.length}' : 'Delete ${sel.length}',
              color: C.trash, tip: 'Delete${keyHint('review.delete')}', sub: rest > 0 ? 'keep $rest' : null, onTap: () => card.currentState?.fling(Dir.left)),
        ),
        const SizedBox(width: 6),
        Expanded(
          flex: 15,
          child: Btn(s.burstAll ? 'Keep all ${g.length}' : 'Keep ${sel.length}',
              tip: 'Keep${keyHint('review.keep')}',
              bold: true, color: C.bg, bg: C.keep, sub: rest > 0 ? 'delete $rest' : null, onTap: () => card.currentState?.fling(Dir.right)),
        ),
      ] else ...[
        Expanded(
          flex: 13,
          child: Btn('Delete', icon: Icons.arrow_back, color: C.trash, tip: 'Delete${keyHint('review.delete')}', onTap: cur == null ? null : () => card.currentState?.fling(Dir.left)),
        ),
        const SizedBox(width: 6),
        Expanded(
          flex: 16,
          child: Btn(target == null ? 'New album' : albumTitle(target),
              icon: Icons.arrow_forward, bold: true, color: C.bg, bg: C.keep, tip: 'Keep${keyHint('review.keep')}', onTap: cur == null ? null : () => card.currentState?.fling(Dir.right)),
        ),
      ],
      const SizedBox(width: 6),
      Expanded(flex: 7, child: Btn('Later', tip: 'Later${keyHint('review.later')}', onTap: s.queue.length <= g.length ? null : s.later)),
    ]);
  }
}

/// A card that follows the finger and flies off left/right; an upward drag can drop it on an album chip.
class SwipeCard extends StatefulWidget {
  const SwipeCard({
    super.key,
    required this.cardId,
    required this.child,
    required this.onSwipe,
    this.onTap,
    this.onLongPress,
    this.onDrag,
    this.onDrop,
    this.keepLabel = 'Keep',
    this.trashLabel = 'Delete',
    this.disabled = false,
    this.zoomId,
  });

  /// Changes when a new photo or burst comes up; the card starts fresh in the middle.
  final String cardId;

  /// The photo being zoomed (in a burst, the large one); zoom resets when it changes.
  final String? zoomId;
  final Widget child;
  /// [fx]: play the trace (buttons); a swipe already flew the card off.
  final Future<void> Function(Dir, bool fx) onSwipe;
  final VoidCallback? onTap;

  /// Full-size view (a press that doesn't move; moving first is a swipe).
  final VoidCallback? onLongPress;
  final void Function(Offset?)? onDrag;
  final bool Function(Offset)? onDrop;
  final String keepLabel;
  final String trashLabel;

  /// No dragging (bursts are decided with the buttons); taps and fling() still work.
  final bool disabled;

  @override
  State<SwipeCard> createState() => SwipeCardState();
}

class SwipeCardState extends State<SwipeCard> with SingleTickerProviderStateMixin {
  // Touches this close to the screen's left/right edge belong to Android's back gesture.
  static const edge = 28.0;

  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 180));
  Offset _pos = Offset.zero;
  double _w = 0;
  Offset _from = Offset.zero;
  Offset _to = Offset.zero;
  bool _dragging = false;
  bool _leaving = false;

  /// Pinch zoom (applied by the [CardZoomView] inside the card), whether a pinch or a pan of the zoomed photo is
  /// going on, and the last pointer position of a swipe (for dropping on an album).
  final zoom = CardZoom();
  bool _pinching = false;
  bool _panning = false;
  Offset _last = Offset.zero;
  TapDownDetails? _doubleAt;

  @override
  void initState() {
    super.initState();
    _anim.addListener(() => setState(() => _pos = Offset.lerp(_from, _to, Curves.easeOut.transform(_anim.value))!));
  }

  @override
  void didUpdateWidget(SwipeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.zoomId != widget.zoomId) zoom.reset();
    if (oldWidget.cardId != widget.cardId) {
      _anim.stop();
      _pos = Offset.zero;
      _leaving = false;
      _dragging = false;
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    zoom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CardZoomScope(zoom: zoom, child: _build(context));
  }

  Widget _build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
        final w = _w = box.maxWidth;
        final hint = _pos.dy.abs() > _pos.dx.abs() ? 0.0 : min(1.0, _pos.dx.abs() / 120);
        // One finger swipes (keep / delete / drag onto an album); two fingers (or a trackpad pinch, or the mouse
        // wheel) zoom into the photo, and it stays zoomed: one finger then moves around it instead of swiping, and a
        // double-tap (or pinching back out) fits it again.
        return Listener(
          onPointerSignal: (e) {
            if (e is PointerScrollEvent && e.scrollDelta.dy != 0) zoom.zoomBy(e.position, e.scrollDelta.dy < 0 ? 1.25 : 0.8);
          },
          child: GestureDetector(
          onTap: widget.onTap,
          // Single photos only: in a burst a tap checks the photo, and waiting to see if it's a double would slow that.
          onDoubleTapDown: widget.onTap == null ? (d) => _doubleAt = d : null,
          onDoubleTap: widget.onTap == null ? () => zoom.toggleAt(_doubleAt?.globalPosition ?? Offset.zero) : null,
          onLongPress: _leaving ? null : widget.onLongPress,
          onScaleStart: (d) {
            _last = d.focalPoint;
            if (d.pointerCount >= 2) {
              _pinching = true;
              zoom.begin(d.focalPoint);
              return;
            }
            if (zoom.zoomed) {
              _panning = true;
              return;
            }
            final x = d.focalPoint.dx;
            if (widget.disabled || _leaving || x < edge || x > MediaQuery.sizeOf(context).width - edge) return;
            _dragging = true;
          },
          onScaleUpdate: (d) {
            if (d.pointerCount >= 2 || (d.scale - 1).abs() > 0.02 || _pinching) {
              if (!_pinching) {
                // A second finger joined a swipe or a pan: it becomes a zoom, and the card goes back to the middle.
                _pinching = true;
                _panning = false;
                zoom.begin(d.focalPoint);
                if (_dragging) {
                  _dragging = false;
                  widget.onDrag?.call(null);
                  setState(() => _pos = Offset.zero);
                }
              }
              zoom.update(d.focalPoint, d.scale);
              return;
            }
            if (_panning) return zoom.pan(d.focalPointDelta);
            if (!_dragging) return;
            _last = d.focalPoint;
            setState(() => _pos += d.focalPointDelta);
            widget.onDrag?.call(d.focalPoint);
          },
          onScaleEnd: (d) {
            if (_pinching || _panning) {
              _pinching = _panning = false;
              zoom.end();
              return;
            }
            if (!_dragging) return;
            _dragging = false;
            widget.onDrag?.call(null);
            final v = d.velocity.pixelsPerSecond;
            if (_pos.dy < -60 && _pos.dy.abs() > _pos.dx.abs() && widget.onDrop != null) {
              final global = (context.findRenderObject() as RenderBox).localToGlobal(Offset(w / 2, box.maxHeight / 2) + _pos);
              if (widget.onDrop!(_last) || widget.onDrop!(global)) {
                _animate(Offset(_pos.dx, -MediaQuery.sizeOf(context).height));
                _leaving = true;
                return;
              }
              return reset();
            }
            if (_pos.dx.abs() > w * 0.3 || (v.dx.abs() > 800 && _pos.dx.abs() > 40)) {
              fling(_pos.dx > 0 ? Dir.right : Dir.left, fx: false);
            } else {
              reset();
            }
          },
          child: Transform.translate(
            offset: Offset(_pos.dx, _leaving || _pos.dy < 0 ? _pos.dy : _pos.dy * 0.3),
            child: Transform.rotate(
              angle: _pos.dx / w * 0.25,
              child: Stack(children: [
                Positioned.fill(child: widget.child),
                Positioned(top: 24, left: 20, child: _label(widget.keepLabel, C.keep, -0.2, _pos.dx > 0 ? hint : 0)),
                Positioned(top: 24, right: 20, child: _label(widget.trashLabel, C.trash, 0.2, _pos.dx < 0 ? hint : 0)),
              ]),
            ),
          ),
        ),
        );
      });
  }

  Widget _label(String text, Color c, double angle, double opacity) => IgnorePointer(
        child: Opacity(
          opacity: opacity,
          child: Transform.rotate(
            angle: angle,
            child: Container(
              constraints: const BoxConstraints(maxWidth: 220),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.black45,
                border: Border.all(color: c, width: 3),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(text,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c, fontSize: 20, fontWeight: FontWeight.w800)),
            ),
          ),
        ),
      );

  void _animate(Offset to) {
    _from = _pos;
    _to = to;
    _anim.forward(from: 0);
  }

  /// Reports the decision. A swipe ([fx] false) flies the card off first; the buttons settle it in place and the
  /// trace plays on the photo.
  Future<void> fling(Dir dir, {bool fx = true}) async {
    if (_leaving) return;
    _leaving = true;
    if (fx) {
      _animate(Offset.zero);
    } else {
      _from = _pos;
      _to = Offset((dir == Dir.right ? 1 : -1) * _w * 1.4, _pos.dy);
      await _anim.forward(from: 0);
    }
    await widget.onSwipe(dir, fx);
    if (!mounted) return;
    if (fx) return reset();
    _anim.stop();
    setState(() {
      _pos = Offset.zero;
      _leaving = false;
    });
  }

  void reset() {
    _leaving = false;
    _animate(Offset.zero);
  }
}

/// The zoom of the photo on a [SwipeCard]: scale and offset, in the [CardZoomView]'s own coordinates. Pinch, pan and
/// wheel come in as global positions, so a pinch anywhere on the card (in a burst, even over the thumbnails) zooms
/// the large photo around the point under the fingers.
class CardZoom extends ChangeNotifier {
  double scale = 1;
  Offset offset = Offset.zero;
  final key = GlobalKey();

  bool get zoomed => scale > 1.01;
  Size get _size => (key.currentContext?.findRenderObject() as RenderBox?)?.size ?? Size.zero;
  Offset _local(Offset global) => (key.currentContext?.findRenderObject() as RenderBox?)?.globalToLocal(global) ?? Offset.zero;

  double _s0 = 1;
  Offset _content = Offset.zero;

  /// A pinch starts: remember which point of the photo is under the fingers, to keep it there.
  void begin(Offset global) {
    _s0 = scale;
    _content = (_local(global) - offset) / scale;
  }

  /// [s]: the pinch's scale since [begin].
  void update(Offset global, double s) {
    scale = (_s0 * s).clamp(1.0, 8.0);
    offset = _local(global) - _content * scale;
    _fit();
  }

  void pan(Offset delta) {
    offset += delta;
    _fit();
  }

  /// Nearly back to fit: snap to it.
  void end() {
    if (scale < 1.05) reset();
  }

  void zoomBy(Offset global, double factor) {
    begin(global);
    update(global, factor);
    end();
  }

  void toggleAt(Offset global) => zoomed ? reset() : zoomBy(global, 2.5);

  void reset() {
    if (scale == 1 && offset == Offset.zero) return;
    scale = 1;
    offset = Offset.zero;
    notifyListeners();
  }

  /// The photo always covers its frame: no panning past its edges.
  void _fit() {
    final z = _size;
    offset = Offset(offset.dx.clamp(z.width - z.width * scale, 0.0), offset.dy.clamp(z.height - z.height * scale, 0.0));
    notifyListeners();
  }
}

class CardZoomScope extends InheritedWidget {
  const CardZoomScope({super.key, required this.zoom, required super.child});

  final CardZoom zoom;

  static CardZoom? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<CardZoomScope>()?.zoom;

  @override
  bool updateShouldNotify(CardZoomScope old) => old.zoom != zoom;
}

/// Where a [SwipeCard]'s zoom applies (the photo, not the burst's thumbnails or the buttons).
class CardZoomView extends StatelessWidget {
  const CardZoomView({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final z = CardZoomScope.of(context);
    if (z == null) return child;
    return ClipRect(
      key: z.key,
      child: ListenableBuilder(
        listenable: z,
        builder: (_, child) => Transform(
          transform: Matrix4.identity()
            ..translateByDouble(z.offset.dx, z.offset.dy, 0, 1)
            ..scaleByDouble(z.scale, z.scale, 1, 1),
          child: child,
        ),
        child: child,
      ),
    );
  }
}

/// "Best" on the burst photo best.dart suggests, with why on hover or long press.
/// What a photo that isn't the burst's best does best ("Sharpest", "Eyes open"…): quieter than the Best badge.
class StrongBadge extends StatelessWidget {
  const StrongBadge(this.what, {super.key});
  final List<String> what;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: '${what.join(', ')} of the burst',
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(8)),
          child: Text(what.join(' · '), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.white70)),
        ),
      );
}

/// What's wrong with a photo against the rest of its burst ("Blurry", "Eyes closed"…), in red.
class FlawBadge extends StatelessWidget {
  const FlawBadge(this.what, {super.key});
  final List<String> what;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: '${what.join(', ')}, against the rest of the burst',
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(color: C.trash.withValues(alpha: 0.85), borderRadius: BorderRadius.circular(8)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (what.contains('Eyes closed')) ...[const Icon(Icons.visibility_off, size: 12, color: Colors.white), const SizedBox(width: 3)],
            Flexible(
              child: Text(what.join(' · '),
                  overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white)),
            ),
          ]),
        ),
      );
}

class BestBadge extends StatelessWidget {
  const BestBadge({super.key, required this.reason});
  final String reason;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: reason,
        // The reason shows on the badge itself (a phone has no hover for the tooltip), cut short on a narrow tile.
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 260),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.65), borderRadius: BorderRadius.circular(8)),
            child: Text.rich(
              TextSpan(children: [
                const WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Padding(padding: EdgeInsets.only(right: 3), child: Icon(Icons.auto_awesome, size: 12, color: C.keep))),
                const TextSpan(text: 'Best', style: TextStyle(fontWeight: FontWeight.w700, color: Colors.white)),
                TextSpan(text: ' · $reason', style: const TextStyle(fontWeight: FontWeight.w600, color: Colors.white70)),
              ]),
              style: const TextStyle(fontSize: 11),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      );
}

