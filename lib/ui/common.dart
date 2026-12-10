import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:video_player/video_player.dart';
import 'package:winnow_native/winnow_native.dart';

import '../fx.dart';
import '../keys.dart' show keyFor;
import '../media.dart' as media;
import '../models.dart';
import '../state.dart';
import '../desktop.dart';
import '../version.dart';
import '../info.dart';

class C {
  static const bg = Color(0xFF0B0B0F);
  static const text = Color(0xFFE8E6EE);
  static const muted = Color(0xFF8C8899);
  static const surface = Color(0xFF17161D);
  static const line = Color(0xFF2A2833);
  static const accent = Color(0xFF60A5FA);
  static const keep = Color(0xFF4ADE80);
  static const trash = Color(0xFFF87171);

  /// Checked / selected photos (not green: a check isn't "keep").
  static const select = Color(0xFF60A5FA);
}

final fmtDay = DateFormat('EEE, MMM d, y');
final fmtTime = DateFormat.jm();
final fmtMonth = DateFormat('MMMM y');

String dayOf(int ms) => fmtDay.format(DateTime.fromMillisecondsSinceEpoch(ms));
String timeOf(int ms) => fmtTime.format(DateTime.fromMillisecondsSinceEpoch(ms));

/// The top bar on every screen: single/grid switch, title, uploads, trash, settings.
const _integrationPages = {Screen.immich, Screen.store, Screen.google};

/// The top bar's subtitle: [idle] normally; while syncing, what's syncing and how many are left; with uploads held
/// back (no Wi-Fi, or the last sync failed), how many, after [idle].
class SyncLine extends StatelessWidget {
  const SyncLine(this.s, this.idle, {super.key});

  final AppState s;
  final String idle;

  @override
  Widget build(BuildContext context) {
    final y = s.sync;
    if (y.running) {
      final what = y.label == 'Free up space'
          ? 'Freeing up space'
          : y.pending > 0
              ? '${y.label} · ${y.pending} to go'
              : 'Syncing ${y.label}';
      return Row(mainAxisSize: MainAxisSize.min, children: [
        const SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.5, color: C.accent)),
        const SizedBox(width: 6),
        Flexible(child: Text(what)),
      ]);
    }
    final failed = y.error.isNotEmpty;
    final note = y.pending <= 0
        ? null
        : failed
            ? '${y.pending} not synced'
            : y.waitingWifi
                ? '${y.pending} wait for Wi-Fi'
                : null;
    if (note == null) return Text(idle);
    return Text.rich(TextSpan(children: [
      TextSpan(text: '$idle · '),
      TextSpan(text: note, style: TextStyle(color: failed ? C.trash : C.muted)),
    ]));
  }
}

class TopBar extends StatelessWidget {
  const TopBar(this.s, {super.key, required this.title, this.subtitle});

  final AppState s;
  final Widget title;
  final Widget? subtitle;

  @override
  Widget build(BuildContext context) {
    final sync = s.sync;
    return SizedBox(
      height: 56,
      child: Row(children: [
        _Modes(s),
        Expanded(
          child: DefaultTextStyle.merge(
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              // Shrinks (rather than overflowing) when the upload pill takes room.
              FittedBox(
                fit: BoxFit.scaleDown,
                child: DefaultTextStyle.merge(style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14), child: title),
              ),
              if (subtitle != null)
                DefaultTextStyle.merge(style: const TextStyle(color: C.muted, fontSize: 13), child: subtitle!),
            ]),
          ),
        ),
        Pill(
          icon: Icons.delete_outline,
          label: '${s.pendingTrash.length}',
          on: s.screen == Screen.trash,
          onTap: s.pendingTrash.isEmpty && s.screen != Screen.trash ? null : () => s.toggleScreen(Screen.trash),
        ),
        // A newer release (desktop): installs it, or opens the download when this copy can't replace itself.
        if (s.update != null)
          Pill(
            icon: Icons.system_update_alt,
            label: s.updating != null ? 'Updating ${(s.updating! * 100).round()}%' : 'Update ${s.update!.version}',
            color: C.accent,
            onTap: s.updating != null ? null : () => _update(context, s),
          ),
        Pill(icon: Icons.help_outline, onTap: () => showHelp(context)),
        // A small dot when the last sync had an error (details on the integration's page).
        Pill(
          icon: Icons.settings_outlined,
          dot: sync.error.isNotEmpty,
          on: s.screen == Screen.settings || _integrationPages.contains(s.screen),
          onTap: () => _integrationPages.contains(s.screen) ? s.go(Screen.settings) : s.toggleScreen(Screen.settings),
        ),
      ]),
    );
  }
}

class _Modes extends StatelessWidget {
  const _Modes(this.s);

  final AppState s;

  @override
  Widget build(BuildContext context) {
    Widget seg(IconData icon, bool on, VoidCallback tap, String label) => Semantics(
          label: label,
          button: true,
          child: InkWell(
            onTap: tap,
            child: Container(
              width: 44,
              height: 40,
              color: on ? C.accent : C.surface,
              child: Icon(icon, size: 20, color: on ? C.bg : C.text),
            ),
          ),
        );
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Container(
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          seg(Icons.crop_portrait, s.screen == Screen.cull, s.openSingle, 'Single'),
          seg(Icons.grid_view, s.screen == Screen.grid, s.openGrid, 'Grid'),
          seg(Icons.photo_library_outlined, s.screen == Screen.explore, s.openExplore, 'Explorer'),
        ]),
      ),
    );
  }
}

class Pill extends StatelessWidget {
  const Pill({super.key, required this.icon, this.label, this.onTap, this.on = false, this.color, this.dot = false});

  final IconData icon;
  final String? label;
  final VoidCallback? onTap;
  final bool on;
  final Color? color;

  /// A small amber dot: something to look at (a sync problem), without alarm.
  final bool dot;

  @override
  Widget build(BuildContext context) {
    final fg = on ? C.bg : (color ?? C.text);
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Opacity(
        opacity: onTap == null ? 0.4 : 1,
        child: Material(
          color: on ? C.accent : C.surface,
          shape: StadiumBorder(side: BorderSide(color: on ? C.accent : C.line)),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: onTap,
            child: Container(
              height: 40,
              constraints: const BoxConstraints(minWidth: 40),
              padding: EdgeInsets.symmetric(horizontal: label == null ? 0 : 10),
              alignment: Alignment.center,
              child: Stack(clipBehavior: Clip.none, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(icon, size: 18, color: fg),
                  if (label != null) ...[const SizedBox(width: 4), Text(label!, style: TextStyle(color: fg))],
                ]),
                if (dot)
                  Positioned(
                    right: -3,
                    top: -3,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(color: const Color(0xFFFBBF24), shape: BoxShape.circle, border: Border.all(color: C.surface, width: 1.5)),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// The widest settings pages and the bottom rows of buttons get; a wider (desktop) window centres them.
const pageWidth = 720.0;
const barWidth = 600.0;

/// [child], at most [width] wide and centred.
class Narrow extends StatelessWidget {
  const Narrow({super.key, this.width = barWidth, required this.child});

  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Center(child: ConstrainedBox(constraints: BoxConstraints(maxWidth: width), child: child));
}

/// A scrolling settings page: [children] at most [pageWidth] wide and centred, with the scrollbar still at the
/// window's edge.
Widget pageList(List<Widget> children) => LayoutBuilder(
      builder: (context, c) =>
          ListView(padding: EdgeInsets.symmetric(horizontal: max(0, (c.maxWidth - pageWidth) / 2)), children: children),
    );

/// A full-width-ish button used in bars and settings.
class Btn extends StatelessWidget {
  const Btn(this.label,
      {super.key, this.onTap, this.icon, this.trailingIcon, this.color, this.bg, this.sub, this.flex = 1, this.bold = false, this.tip});

  /// A tooltip (what it does and its key).
  final String? tip;

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final IconData? trailingIcon;
  final Color? color;
  final Color? bg;
  final String? sub;
  final int flex;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final fg = color ?? C.text;
    if (tip != null && tip!.isNotEmpty) return Tooltip(message: tip!, child: Btn(label, onTap: onTap, icon: icon, trailingIcon: trailingIcon, color: color, bg: bg, sub: sub, flex: flex, bold: bold));
    return Opacity(
      opacity: onTap == null ? 0.4 : 1,
      child: Material(
        color: bg ?? C.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12), side: BorderSide(color: bg ?? C.line)),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            // An icon on its own needs no side padding (narrow slots, like Undo beside the grid's buttons).
            padding: EdgeInsets.symmetric(horizontal: label.isEmpty ? 0 : 6, vertical: 4),
            alignment: Alignment.center,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                if (icon != null) ...[Icon(icon, size: 18, color: fg), if (label.isNotEmpty) const SizedBox(width: 4)],
                if (label.isNotEmpty)
                Flexible(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fg, fontWeight: bold ? FontWeight.w700 : FontWeight.w400, fontSize: 15)),
                ),
                if (trailingIcon != null) ...[const SizedBox(width: 4), Icon(trailingIcon, size: 18, color: fg)],
              ]),
              if (sub != null) Text(sub!, style: TextStyle(color: fg.withValues(alpha: 0.8), fontSize: 11.5)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A row of options with the current one highlighted (settings).
class Choices<T> extends StatelessWidget {
  const Choices({super.key, required this.options, required this.value, required this.onPick});

  final List<(T, String)> options;
  final T value;
  final void Function(T) onPick;

  @override
  Widget build(BuildContext context) => Wrap(spacing: 6, runSpacing: 6, children: [
        for (final (v, label) in options)
          ChoiceChip(
            label: Text(label),
            selected: v == value,
            onSelected: (_) => onPick(v),
            selectedColor: C.accent,
            labelStyle: TextStyle(color: v == value ? C.bg : C.text, fontWeight: v == value ? FontWeight.w600 : null),
            backgroundColor: C.surface,
            side: BorderSide(color: v == value ? C.accent : C.line),
            showCheckmark: false,
          ),
      ]);
}

/// Album chip in the album bars. The target is green with an arrow.
class AlbumChip extends StatelessWidget {
  const AlbumChip(
      {super.key,
      required this.label,
      this.icon,
      this.target = false,
      this.hover = false,
      this.onTap,
      this.onLongPress,
      this.dashed = false});

  final String label;
  final IconData? icon;
  final bool target;
  final bool hover;
  final bool dashed;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final fg = target ? C.bg : (dashed ? C.accent : C.text);
    return Opacity(
      opacity: onTap == null ? 0.4 : 1,
      child: AnimatedScale(
      scale: hover ? 1.08 : 1,
      duration: const Duration(milliseconds: 100),
      child: Material(
        color: target ? C.keep : C.surface,
        shape: StadiumBorder(side: BorderSide(color: hover ? C.accent : (target ? C.keep : C.line), width: hover ? 3 : 1)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Container(
            height: 40,
            padding: EdgeInsets.symmetric(horizontal: label.isEmpty ? 10 : 14),
            alignment: Alignment.center,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (target) ...[Icon(Icons.arrow_forward, size: 18, color: fg), const SizedBox(width: 4)],
              if (icon != null) Icon(icon, size: 20, color: fg),
              if (label.isNotEmpty) Text(label, style: TextStyle(color: fg, fontWeight: target ? FontWeight.w700 : null)),
            ]),
          ),
        ),
      ),
      ),
    );
  }
}

/// The Winnow wordmark: the two n's offset, one dropped and one raised, like grain being winnowed. With [busy] (loading)
/// the letters ripple in a wave; with [tap], a tap plays one wave.
class Logo extends StatefulWidget {
  const Logo({super.key, this.size = 22, this.busy = false, this.tap = false});

  final double size;

  /// Waves continuously (loading).
  final bool busy;

  /// At rest; a tap plays one wave.
  final bool tap;

  @override
  State<Logo> createState() => _LogoState();
}

class _LogoState extends State<Logo> with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200));

  @override
  void initState() {
    super.initState();
    if (widget.busy) _anim.repeat();
  }

  @override
  void didUpdateWidget(Logo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.busy && !_anim.isAnimating) _anim.repeat();
    if (!widget.busy && _anim.isAnimating) _anim.stop();
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final row = _letters();
    if (!widget.tap) return row;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _anim.isAnimating ? null : _anim.forward(from: 0),
      child: row,
    );
  }

  double _wave(double shift, int i) {
    if (widget.busy) return shift * 1.2 * sin(2 * pi * _anim.value - i * 0.9);
    if (!_anim.isAnimating) return 0;
    // One tap: a single wave that starts and ends at rest.
    final t = _anim.value;
    return shift * 1.2 * sin(pi * t) * sin(2 * pi * t * 1.5 - i * 0.9);
  }

  Widget _letters() {
    final style = TextStyle(fontSize: widget.size, fontWeight: FontWeight.w800, color: C.text, height: 1);
    final accent = style.copyWith(color: C.accent);
    final shift = widget.size * 0.14;
    const letters = ['w', 'i', 'n', 'n', 'o', 'w'];
    // At rest the first n sits low and the second high.
    final base = [0.0, 0.0, shift, -shift, 0.0, 0.0];
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < letters.length; i++)
          Transform.translate(
            offset: Offset(0, base[i] + _wave(shift, i)),
            child: Text(letters[i], style: i == 2 || i == 3 ? accent : style),
          ),
      ]),
    );
  }
}

class Label extends StatelessWidget {
  const Label(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Text(text.toUpperCase(),
      style: const TextStyle(color: C.muted, fontSize: 12, letterSpacing: 0.8), maxLines: 1, overflow: TextOverflow.ellipsis);
}

/// Learns a video's real shape from its thumbnail ([Item.seenAspect]); [changed] runs when it differs from the size the
/// library reported, so a justified row can be laid out again.
void measureVideo(Item item, VoidCallback changed) {
  if (!item.isVideo || Item.seenAspect.containsKey(item.id) || !_measuring.add(item.id)) return;
  final stream = media.thumbImage(item, 256).resolve(ImageConfiguration.empty);
  late final ImageStreamListener l;
  l = ImageStreamListener((info, _) {
    stream.removeListener(l);
    final w = info.image.width, h = info.image.height;
    if (w <= 0 || h <= 0) return;
    final before = item.aspect;
    Item.seenAspect[item.id] = (w / h).clamp(0.4, 2.5);
    if ((item.aspect - before).abs() > 0.05) changed();
  }, onError: (_, _) => stream.removeListener(l));
  stream.addListener(l);
}

final _measuring = <String>{};

/// A thumbnail sized for its cell (two cached sizes keep scrolling cheap).
class PhotoThumb extends StatelessWidget {
  const PhotoThumb(this.item, {super.key, this.height = 150});

  final Item item;
  final double height;

  @override
  Widget build(BuildContext context) {
    final px = height * MediaQuery.devicePixelRatioOf(context);
    final size = px > 300 ? 512 : 256;
    return Container(
      color: C.surface,
      child: Image(
        image: media.thumbImage(item, size),
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) =>
            Center(child: Icon(item.isVideo ? Icons.movie_outlined : Icons.broken_image_outlined, color: C.muted)),
      ),
    );
  }
}

/// Large view of a photo, or an inline video player once [play] is set.
class Preview extends StatefulWidget {
  const Preview(this.item,
      {super.key, this.play = false, this.onStop, this.selected = false, this.onCheck, this.caption = false, this.fx});

  /// Playing the keep (true) / delete (false) trace.
  final bool? fx;

  final Item item;
  final bool play;

  /// Checked in a burst: blue border around the photo itself, with the check.
  final bool selected;

  /// In a burst: shows the check circle (filled or empty) on the photo; tapping it toggles.
  final VoidCallback? onCheck;

  /// Date and time overlaid at the bottom of the photo.
  final bool caption;
  final VoidCallback? onStop;

  @override
  State<Preview> createState() => _PreviewState();
}

class _PreviewState extends State<Preview> {
  VideoPlayerController? _video;

  /// The shape of the frame actually shown. Android sometimes reports a video's size unrotated (or not at all), so
  /// the decoded thumbnail decides, not the library's width and height.
  double? _aspect;
  ImageStream? _stream;
  late final _listener = ImageStreamListener((info, _) {
    final w = info.image.width, h = info.image.height;
    if (w > 0 && h > 0 && mounted) {
      setState(() => _aspect = (w / h).clamp(0.4, 2.5));
      if (widget.item.isVideo) Item.seenAspect[widget.item.id] = _aspect!;
    }
  });

  ImageProvider get _image => media.thumbImage(widget.item, 1600);

  void _watch() {
    _stream?.removeListener(_listener);
    _stream = _image.resolve(ImageConfiguration.empty)..addListener(_listener);
  }

  @override
  void didUpdateWidget(Preview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.play && _video == null) _start();
    if (!widget.play || oldWidget.item.id != widget.item.id) _stop();
    if (oldWidget.item.id != widget.item.id) {
      _aspect = null;
      _watch();
    }
  }

  @override
  void initState() {
    super.initState();
    _watch();
    if (widget.play) _start();
  }

  Future<void> _start() async {
    final f = await widget.item.playable();
    if (f == null || !mounted) return;
    final c = VideoPlayerController.file(f);
    _video = c;
    videosPlaying.add(this);
    await c.initialize();
    if (!mounted || _video != c) return c.dispose();
    c.addListener(() {
      if (c.value.isCompleted) widget.onStop?.call();
    });
    await c.play();
    setState(() {});
  }

  void _stop() {
    final c = _video;
    _video = null;
    videosPlaying.remove(this);
    c?.dispose();
  }

  @override
  void dispose() {
    _stop();
    _stream?.removeListener(_listener);
    super.dispose();
  }

  Widget _caption() => InfoCaption(widget.item);

  @override
  Widget build(BuildContext context) {
    final v = _video;
    if (widget.play && v != null && v.value.isInitialized) {
      // The reported size is already the upright shape; VideoPlayer turns the picture into it by rotationCorrection.
      final size = v.value.size;
      final ar = size.width > 0 && size.height > 0 ? size.width / size.height : _aspect ?? widget.item.aspect;
      return Column(children: [
        Expanded(
          child: Center(
            child: GestureDetector(
              onTap: () => setState(() => v.value.isPlaying ? v.pause() : v.play()),
              child: AspectRatio(aspectRatio: ar, child: VideoPlayer(v)),
            ),
          ),
        ),
        VideoProgressIndicator(v, allowScrubbing: true, padding: const EdgeInsets.symmetric(vertical: 8)),
      ]);
    }
    // Sized to the photo's own shape, so the border and check sit on the photo, not the empty space around it.
    final photo = Stack(fit: StackFit.expand, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image(
              image: _image,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, e, _) => Padding(
                padding: const EdgeInsets.all(16),
                child: Text("Can't show ${widget.item.name}\n$e", textAlign: TextAlign.center, style: const TextStyle(color: C.muted)),
              ),
            ),
          ),
          if (widget.selected)
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(border: Border.all(color: C.select, width: 4), borderRadius: BorderRadius.circular(12)),
              ),
            ),
          if (widget.onCheck != null)
            Positioned(top: 2, left: 2, child: CheckBadge(size: 36, checked: widget.selected, onTap: widget.onCheck)),
          if (widget.caption && (infoFields.isNotEmpty || hasDetails(widget.item.id)))
            Positioned(left: 10, right: 10, bottom: 10, child: IgnorePointer(child: _caption())),
        ]);
    return Center(
      child: AspectRatio(
        aspectRatio: _aspect ?? widget.item.aspect,
        child: widget.fx == null ? photo : TraceFx(item: widget.item, keep: widget.fx!, radius: 12, child: photo),
      ),
    );
  }
}

/// Check circle: filled when [checked], an empty ring otherwise. With [onTap] it toggles directly (no need to tap the
/// photo twice); the hit area is larger than the circle.
class CheckBadge extends StatelessWidget {
  const CheckBadge({super.key, this.size = 24, this.checked = true, this.onTap});

  final double size;
  final bool checked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final circle = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: checked ? C.select : Colors.black38,
        shape: BoxShape.circle,
        border: Border.all(color: checked ? Colors.black.withValues(alpha: 0.35) : Colors.white70, width: 2),
      ),
      child: checked ? Icon(Icons.check, size: size * 0.62, color: C.bg) : null,
    );
    if (onTap == null) return circle;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(padding: const EdgeInsets.all(8), child: circle),
    );
  }
}

/// Big play button over a video (single mode and the full-size viewer), with its length.
class PlayButton extends StatelessWidget {
  const PlayButton({super.key, required this.seconds, required this.onTap});

  final int seconds;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: Colors.black54,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white70, width: 2),
            ),
            child: const Icon(Icons.play_arrow_rounded, size: 52, color: Colors.white),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
            child: Text(seconds >= 60 ? '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}' : '0:${seconds.toString().padLeft(2, '0')}',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
          ),
        ]),
      );
}

class VideoBadge extends StatelessWidget {
  const VideoBadge({super.key});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)),
        child: const Icon(Icons.play_arrow, size: 16, color: Colors.white),
      );
}

/// Justified rows: photos keep their real shape. Full rows are scaled to fill the width exactly (height near [h]);
/// the last row stays at [h].
List<({double h, List<Item> items})> justify(List<Item> list, double width, double h, {double gap = 3}) {
  final rows = <({double h, List<Item> items})>[];
  if (width <= 0) return rows;
  var row = <Item>[];
  var sum = 0.0;
  for (final item in list) {
    row.add(item);
    sum += item.aspect;
    final gaps = (row.length - 1) * gap;
    if (sum * h + gaps >= width) {
      rows.add((h: (width - gaps) / sum, items: row));
      row = [];
      sum = 0;
    }
  }
  if (row.isNotEmpty) rows.add((h: h, items: row));
  return rows;
}

/// Thumbnail size slider (burst grid and grid mode).
class SizeSlider extends StatelessWidget {
  const SizeSlider(this.s, {super.key, this.compact = false});

  final AppState s;

  /// Thinner, beside the filter button.
  final bool compact;

  @override
  Widget build(BuildContext context) => Row(children: [
        Icon(Icons.photo_size_select_small, size: compact ? 15 : 18, color: C.muted),
        Expanded(
          child: SliderTheme(
            data: compact
                ? SliderTheme.of(context).copyWith(
                    trackHeight: 2,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 14))
                : SliderTheme.of(context),
            child: Slider(
            value: s.thumbH,
            min: thumbMin,
            max: thumbMax,
            activeColor: C.accent,
            onChanged: (v) => s.setThumbH(v),
            onChangeEnd: (v) => s.setThumbH(v, save: true),
          ),
          ),
        ),
        Icon(Icons.photo_size_select_large, size: compact ? 15 : 18, color: C.muted),
      ]);
}

/// Shows an "AlbumSheet"-style message.
void toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));

/// Asks for a folder of photos to review (on a computer).
Future<void> pickFolder(AppState s, [BuildContext? context]) async {
  try {
    final dir = await FilePicker.pickDirectory(dialogTitle: 'Folder of photos to review');
    if (dir != null) await s.addFolder(dir.isScheme('file') ? dir.toFilePath() : dir.path);
  } catch (e) {
    // Never a silent button: say what went wrong.
    if (context != null && context.mounted) toast(context, "Couldn't open the folder picker: $e");
  }
}

/// Pages follow a mouse drag too (Flutter's default is touch only).
final pagerScroll = const MaterialScrollBehavior().copyWith(dragDevices: PointerDeviceKind.values.toSet());

/// Keyboard for a full-screen pager: ← / → page, Esc closes.
/// With [shown] (the photo on screen) and [refresh], the review keys for rating (1–5) and the description (E) work
/// on it too.
Widget pagerKeys(BuildContext context, PageController pages, Widget child, {Item? Function()? shown, VoidCallback? refresh}) {
  void on(void Function(Item) f) {
    final i = shown?.call();
    if (i != null) f(i);
  }

  final keys = actionKeys;
  return CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
          pages.previousPage(duration: const Duration(milliseconds: 180), curve: Curves.easeOut),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
          pages.nextPage(duration: const Duration(milliseconds: 180), curve: Curves.easeOut),
      const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.maybePop(context),
      if (keys != null) ...{
        for (final k in keys('full.clipping')) SingleActivator(keyFor(k)): () => desktopFeatures?.toggleClipping(),
        for (final k in keys('full.histogram')) SingleActivator(keyFor(k)): () => desktopFeatures?.toggleHistogram(),
        for (final k in keys('full.peaking')) SingleActivator(keyFor(k)): () => desktopFeatures?.togglePeaking(),
      },
      if (shown != null && keys != null) ...{
        for (final (a, t) in [('full.rotateRight', 1), ('full.rotateLeft', -1)])
          for (final k in keys(a))
            SingleActivator(keyFor(k)): () => on((i) => rotateAndTell(context, [i], t, refresh)),
        for (final k in keys('review.note'))
          SingleActivator(keyFor(k)): () => on((i) async {
                await editNote(context, i);
                refresh?.call();
              }),
        if (labelsOn)
          for (final (l, _) in colorLabels)
            for (final k in keys('review.label$l'))
              SingleActivator(keyFor(k)): () => on((i) async {
                    await saveLabel?.call(i.id, l);
                    refresh?.call();
                  }),
        if (ratingsOn)
          for (var n = 1; n <= 5; n++)
            for (final k in keys('review.rate$n'))
              SingleActivator(keyFor(k)): () => on((i) async {
                    await saveRating?.call(i.id, n);
                    refresh?.call();
                  }),
      },
    },
    child: Focus(autofocus: true, child: child),
  );
}

/// Turns [items] and says what the user should know (ones that couldn't be turned, copies already backed up).
Future<void> rotateAndTell(BuildContext context, List<Item> items, int turns, [VoidCallback? refresh]) async {
  final msg = await rotatePhotos?.call(items, turns);
  refresh?.call();
  if (msg != null && context.mounted) toast(context, msg);
}

/// Full-size view of [items] from the swipe card: pinch or double-tap to zoom, swipe for the next one, tap or Esc to
/// close.
/// The photo info chosen in Settings (General > Photo info), at the bottom of a photo: date and time on the first
/// line, the rest (camera, lens, exposure…) under it. On the review card and in full screen.
/// Asks for a photo's description ("First walk, Prospect Park"); it syncs to Immich and Google Photos.
Future<void> editNote(BuildContext context, Item item) async {
  final save = saveNote;
  if (save == null) return;
  final out = await showDialog<(String, List<String>)>(context: context, builder: (_) => _DetailsDialog(item));
  if (out == null) return;
  await save(item.id, out.$1);
  if (keywordsOn) await saveKeywords?.call(item.id, out.$2);
}

/// The description (and keywords) dialog. It owns its text controller, so the controller is disposed only once the
/// dialog has fully closed: disposing it as soon as showDialog returns, while the closing animation still uses it,
/// breaks the app.
class _DetailsDialog extends StatefulWidget {
  const _DetailsDialog(this.item);

  final Item item;

  @override
  State<_DetailsDialog> createState() => _DetailsDialogState();
}

class _DetailsDialogState extends State<_DetailsDialog> {
  late final _text = TextEditingController(text: photoNotes[widget.item.id] ?? '');
  late var _keywords = [...?photoKeywords[widget.item.id]];

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(keywordsOn ? 'Description and keywords' : 'Description'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(
              controller: _text,
              autofocus: true,
              maxLines: 4,
              minLines: 1,
              maxLength: 1000,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'First walk, Prospect Park'),
            ),
            if (keywordsOn) KeywordField(_keywords, key: ValueKey(_keywords.length), onChanged: (k) => _keywords = k),
            // What it shows (content search's tags): with keywords on, a tap makes one a keyword.
            if (contentOn && (photoTags[widget.item.id] ?? const []).isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  const Text('Shows', style: TextStyle(color: C.muted, fontSize: 13)),
                  for (final t in photoTags[widget.item.id]!)
                    keywordsOn && !_keywords.contains(t)
                        ? ActionChip(
                            avatar: const Icon(Icons.add, size: 16),
                            label: Text(t),
                            tooltip: 'Add as a keyword',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(() => _keywords = [..._keywords, t]),
                          )
                        : Chip(label: Text(t), visualDensity: VisualDensity.compact),
                ]),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, (_text.text, _keywords)), child: const Text('Save')),
        ],
      );
}

/// A photo's keywords as chips (× removes one), and a field that adds them: Enter or a comma, with the keywords
/// already used on other photos suggested as you type.
class KeywordField extends StatefulWidget {
  const KeywordField(this.initial, {super.key, required this.onChanged});

  final List<String> initial;
  final ValueChanged<List<String>> onChanged;

  @override
  State<KeywordField> createState() => _KeywordFieldState();
}

class _KeywordFieldState extends State<KeywordField> {
  late var _words = [...widget.initial];
  final _known = knownKeywords();

  void _add(String raw, TextEditingController field) {
    final add = raw.split(',').map((w) => w.trim()).where((w) => w.isNotEmpty);
    setState(() {
      for (final w in add) {
        if (!_words.any((x) => x.toLowerCase() == w.toLowerCase())) _words = [..._words, w];
      }
    });
    field.clear();
    widget.onChanged(_words);
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      if (_words.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Wrap(spacing: 6, runSpacing: 6, children: [
            for (final w in _words)
              InputChip(
                label: Text(w),
                onDeleted: () {
                  setState(() => _words = [..._words]..remove(w));
                  widget.onChanged(_words);
                },
              ),
          ]),
        ),
      Autocomplete<String>(
        optionsBuilder: (v) {
          final q = v.text.trim().toLowerCase();
          if (q.isEmpty) return const [];
          return _known.where((k) => k.toLowerCase().contains(q) && !_words.contains(k)).take(8);
        },
        fieldViewBuilder: (context, field, focus, _) => TextField(
          controller: field,
          focusNode: focus,
          decoration: const InputDecoration(hintText: 'Add keywords: dog, beach'),
          onChanged: (v) {
            if (v.contains(',')) _add(v, field);
          },
          onSubmitted: (v) {
            _add(v, field);
            focus.requestFocus();
          },
        ),
        onSelected: (k) => _add(k, TextEditingController()),
      ),
    ]);
  }
}

/// A photo's color label: a dot in its color (hollow when none); tap for the choice.
class LabelPicker extends StatefulWidget {
  const LabelPicker(this.item, {super.key});

  final Item item;

  @override
  State<LabelPicker> createState() => _LabelPickerState();
}

class _LabelPickerState extends State<LabelPicker> {
  @override
  Widget build(BuildContext context) {
    final now = photoLabels[widget.item.id] ?? '';
    final color = labelColor(now);
    return PopupMenuButton<String>(
      tooltip: '${now.isEmpty ? 'Color label' : '$now label'}${keyHint('review.labelRed').isEmpty ? '' : ' (6–9)'}',
      onSelected: (l) async {
        await saveLabel?.call(widget.item.id, l);
        if (mounted) setState(() {});
      },
      itemBuilder: (_) => [
        for (final (l, c) in colorLabels)
          PopupMenuItem(
            value: l,
            child: Row(children: [
              Icon(l == now ? Icons.check_circle : Icons.circle, color: Color(c), size: 18),
              const SizedBox(width: 10),
              Text(l),
            ]),
          ),
        if (now.isNotEmpty) PopupMenuItem(value: now, child: const Text('No label')),
      ],
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(color == null ? Icons.circle_outlined : Icons.circle, size: 18, color: color == null ? Colors.white70 : Color(color)),
      ),
    );
  }
}

/// A photo's rating as five stars: tap one to rate, the same one again to clear.
class RatingStars extends StatefulWidget {
  const RatingStars(this.item, {super.key, this.color = Colors.white, this.size = 22});

  final Item item;
  final Color color;
  final double size;

  @override
  State<RatingStars> createState() => _RatingStarsState();
}

class _RatingStarsState extends State<RatingStars> {
  @override
  Widget build(BuildContext context) {
    final n = photoRatings[widget.item.id] ?? 0;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      for (var i = 1; i <= 5; i++)
        Tooltip(
          message: '${'★' * i}${keyHint('review.rate$i')}',
          child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () async {
            await saveRating?.call(widget.item.id, i);
            if (mounted) setState(() {});
          },
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: Icon(i <= n ? Icons.star_rounded : Icons.star_outline_rounded,
                size: widget.size, color: i <= n ? const Color(0xFFFBBF24) : widget.color.withValues(alpha: 0.7)),
          ),
          ),
        ),
    ]);
  }
}

class InfoCaption extends StatelessWidget {
  const InfoCaption(this.item, {super.key});

  final Item item;

  @override
  Widget build(BuildContext context) {
    final i = item;
    Widget box(PhotoInfo? info) {
      final (top, what) = captionLines(i, info, day: dayOf(i.taken), time: timeOf(i.taken));
      final note = photoNotes[i.id] ?? '';
      final rated = ratingsOn ? stars(photoRatings[i.id] ?? 0) : '';
      final label = labelsOn ? photoLabels[i.id] ?? '' : '';
      final words = keywordsOn ? (photoKeywords[i.id] ?? const []).join(', ') : '';
      if (top.isEmpty && what.isEmpty && note.isEmpty && rated.isEmpty && words.isEmpty && label.isEmpty) return const SizedBox();
      return Align(
        alignment: Alignment.bottomLeft,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            if (top.isNotEmpty) Text(top, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
            if (what.isNotEmpty)
              Text(what, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
            if (note.isNotEmpty)
              Text(note, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 13)),
            if (rated.isNotEmpty || words.isNotEmpty || label.isNotEmpty)
              Text.rich(
                TextSpan(children: [
                  if (label.isNotEmpty) TextSpan(text: '● $label  ', style: TextStyle(color: Color(labelColor(label) ?? 0xFFFFFFFF))),
                  if (rated.isNotEmpty) TextSpan(text: rated, style: const TextStyle(color: Color(0xFFFBBF24))),
                  if (rated.isNotEmpty && words.isNotEmpty) const TextSpan(text: '  '),
                  if (words.isNotEmpty) TextSpan(text: words),
                ]),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
          ]),
        ),
      );
    }

    if (!infoNeedsFile) return box(null);
    return FutureBuilder(future: infoFor(i), builder: (_, snap) => box(snap.data));
  }
}

class FullView extends StatefulWidget {
  const FullView(this.items, {super.key, this.start = 0});

  final List<Item> items;
  final int start;

  static Future<void> open(BuildContext context, List<Item> items, Item at) => Navigator.of(context).push(
        MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => FullView(items, start: max(0, items.indexOf(at)))),
      );

  @override
  State<FullView> createState() => _FullViewState();
}

class _FullViewState extends State<FullView> {
  late final PageController _pages = PageController(initialPage: widget.start);
  late int index = widget.start;
  final _zoom = TransformationController();
  bool zoomed = false;
  String? playing;
  TapDownDetails? _tap;

  /// Fingers on the screen: with two, it's a pinch, so the pages hold still (or the pinch would swipe to the next).
  int _fingers = 0;
  void _touch(int d) {
    final was = _fingers > 1;
    _fingers = max(0, _fingers + d);
    if (was != _fingers > 1) setState(() {});
  }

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

  void _doubleTap() {
    if (zoomed) {
      _zoom.value = Matrix4.identity();
      return;
    }
    final p = _tap?.localPosition ?? Offset.zero;
    _zoom.value = Matrix4.identity()
      ..translateByDouble(-p.dx * 1.5, -p.dy * 1.5, 0, 1)
      ..scaleByDouble(2.5, 2.5, 1, 1);
  }

  Widget _page(Item item) {
    if (item.isVideo) {
      return Stack(alignment: Alignment.center, children: [
        Preview(item, play: playing == item.id, onStop: () => setState(() => playing = null)),
        if (playing != item.id) PlayButton(seconds: item.duration, onTap: () => setState(() => playing = item.id)),
      ]);
    }
    return GestureDetector(
      onTap: () => Navigator.maybePop(context),
      onDoubleTapDown: (d) => _tap = d,
      onDoubleTap: _doubleTap,
      child: InteractiveViewer(
        transformationController: _zoom,
        maxScale: 8,
        child: SizedBox.expand(
          child: Stack(fit: StackFit.expand, children: [
            Image(image: media.thumbImage(item, 4096), fit: BoxFit.contain, gaplessPlayback: true),
            if (desktopFeatures != null) desktopFeatures!.peakingOverlay(item),
            if (desktopFeatures != null) desktopFeatures!.clippingOverlay(item),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.items[index];
    return pagerKeys(shown: () => widget.items[index], refresh: () => setState(() {}), context, _pages, Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: LayoutBuilder(builder: (context, box) => Stack(children: [
          Listener(
            onPointerDown: (_) => _touch(1),
            onPointerUp: (_) => _touch(-1),
            onPointerCancel: (_) => _touch(-1),
            child: PageView.builder(
            controller: _pages,
            scrollBehavior: pagerScroll,
            physics: zoomed || _fingers > 1 ? const NeverScrollableScrollPhysics() : null,
            itemCount: widget.items.length,
            onPageChanged: (i) => setState(() {
              index = i;
              playing = null;
              _zoom.value = Matrix4.identity();
            }),
            itemBuilder: (_, i) => _page(widget.items[i]),
          ),
          ),
          // Out of the way while zoomed in.
          if ((infoFields.isNotEmpty || hasDetails(item.id)) && !zoomed && !(item.isVideo && playing == item.id))
            Positioned(left: 12, right: 12, bottom: 56, child: IgnorePointer(child: InfoCaption(item))),
          if (!item.isVideo)
            Positioned(left: 12, right: 12, bottom: 8, child: Center(child: ZoomSlider(_zoom, box.biggest))),
          if (!item.isVideo && desktopFeatures != null) Positioned(left: 12, top: 52, child: desktopFeatures!.histogramBox(item)),
          Positioned(
            top: 4,
            left: 12,
            right: 4,
            child: Row(children: [
              Expanded(
                child: Text(
                  // The date is in the photo info at the bottom when that's on.
                  [
                    if (infoFields.isEmpty) '${dayOf(item.taken)} · ${timeOf(item.taken)}',
                    if (widget.items.length > 1) '${index + 1} of ${widget.items.length}',
                  ].join('  ·  '),
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, shadows: [Shadow(blurRadius: 4)]),
                ),
              ),
              if (labelsOn && saveLabel != null) LabelPicker(item, key: ValueKey('label ${item.id}')),
              if (ratingsOn && saveRating != null) RatingStars(item, key: ValueKey('stars ${item.id}')),
              if (rotatePhotos != null && media.canRotate(item))
                IconButton(
                  icon: const Icon(Icons.rotate_right, color: Colors.white),
                  tooltip: 'Rotate${keyHint('full.rotateRight')}',
                  onPressed: () => rotateAndTell(context, [item], 1, () => setState(() {})),
                ),
              if (saveNote != null)
                IconButton(
                  icon: const Icon(Icons.edit_note, color: Colors.white),
                  tooltip: '${keywordsOn ? 'Description and keywords' : 'Description'}${keyHint('review.note')}',
                  onPressed: () async {
                    await editNote(context, item);
                    setState(() {});
                  },
                ),
              IconButton(icon: const Icon(Icons.close, color: Colors.white), onPressed: () => Navigator.maybePop(context)),
            ]),
          ),
        ])),
      ),
    ));
  }
}

/// Zoom for a full-size photo: 1× (the whole photo) to 8×, about the middle of what's on screen. Moves with pinch
/// and scroll zoom too.
class ZoomSlider extends StatelessWidget {
  const ZoomSlider(this.zoom, this.viewport, {super.key});

  final TransformationController zoom;
  final Size viewport;

  static const maxZoom = 8.0;

  void _set(double scale) {
    final m = zoom.value;
    final now = m.getMaxScaleOnAxis();
    final c = viewport.center(Offset.zero);
    // The point of the photo in the middle of the screen stays there.
    final scene = (c - Offset(m.storage[12], m.storage[13])) / now;
    var dx = c.dx - scene.dx * scale, dy = c.dy - scene.dy * scale;
    // Keep the photo covering the screen (as InteractiveViewer does), so 1x is the whole photo again.
    dx = dx.clamp(viewport.width * (1 - scale), 0);
    dy = dy.clamp(viewport.height * (1 - scale), 0);
    zoom.value = Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Matrix4>(
        valueListenable: zoom,
        builder: (_, m, _) {
          final scale = m.getMaxScaleOnAxis().clamp(1.0, maxZoom);
          return Container(
            constraints: const BoxConstraints(maxWidth: 340),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(20)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                  icon: const Icon(Icons.zoom_out, color: Colors.white, size: 20),
                  tooltip: 'Zoom out',
                  onPressed: scale <= 1 ? null : () => _set(max(1, scale / 1.5))),
              Expanded(
                child: Slider(
                  value: scale,
                  min: 1,
                  max: maxZoom,
                  activeColor: C.accent,
                  onChanged: _set,
                ),
              ),
              IconButton(
                  icon: const Icon(Icons.zoom_in, color: Colors.white, size: 20),
                  tooltip: 'Zoom in',
                  onPressed: scale >= maxZoom ? null : () => _set(min(maxZoom, scale * 1.5))),
              SizedBox(width: 34, child: Text('${scale.toStringAsFixed(scale < 10 ? 1 : 0)}×', style: const TextStyle(color: Colors.white, fontSize: 12))),
            ]),
          );
        },
      );
}

/// A mailto query: spaces as %20, not '+', which mail apps show literally.
String _query(Map<String, String> q) =>
    q.entries.map((e) => '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}').join('&');

/// Where support email goes (the Help sheet's first button).
const supportEmail = 'james@winnow.photos';

/// Help & feedback: an email to support, or (for people with a GitHub account) a public issue; both with the app
/// version and device filled in.
Future<void> showHelp(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      backgroundColor: C.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (c) {
        String issue(String title, String body) => Uri.https('github.com', '/jamespatedev/winnow/issues/new', {
              'title': title,
              'body': '$body\n\n---\nWinnow $version · ${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
            }).toString();
        final device = 'Winnow $version · ${Platform.operatingSystem} ${Platform.operatingSystemVersion}';
        String mail(String subject, String body) =>
            Uri(scheme: 'mailto', path: supportEmail, query: _query({'subject': subject, 'body': '$body\n\n---\n$device'})).toString();
        Future<void> open(String url) async {
          Navigator.pop(c);
          await WinnowNative.openUrl(url);
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Help & feedback', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              const Text(
                'Ideas, questions or something not working? Email support ($supportEmail), or post on Winnow\'s issue '
                'tracker on GitHub (a free account is needed). Either way the app version and device are filled in; no '
                'photos or settings are sent.',
                style: TextStyle(color: C.muted),
              ),
              const SizedBox(height: 14),
              Btn('Email support', icon: Icons.mail_outline,
                  onTap: () => open(mail('Winnow: ', 'What happened, or what would make Winnow better for you?\n\n'))),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: Btn('Idea on GitHub', icon: Icons.chat_bubble_outline,
                      onTap: () => open(issue('Feedback: ', 'What would make Winnow better for you?\n\n'))),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Btn('Problem on GitHub', icon: Icons.bug_report_outlined,
                      onTap: () => open(issue('Problem: ', 'What happened, and what did you expect?\n\nSteps to see it again:\n1. '))),
                ),
              ]),
              const SizedBox(height: 4),
              TextButton(
                onPressed: () => open('https://winnow.photos'),
                child: const Text('How Winnow works', style: TextStyle(color: C.accent)),
              ),
              Center(child: Text('Winnow $version', style: const TextStyle(color: C.muted, fontSize: 12))),
            ]),
          ),
        );
      },
    );

/// Desktop: what's being reviewed, switchable from the main screen: the folders, the Mac's Photos library, or a memory
/// card. A card just plugged in is offered right away; reviewing one adds Import (its keepers to the import folder).
class SourceBar extends StatelessWidget {
  const SourceBar(this.s, {super.key});

  final AppState s;

  @override
  Widget build(BuildContext context) {
    if (!media.desktop) return const SizedBox.shrink();
    final card = s.cardNow;
    final label = card != null
        ? 'SD card · ${card.name}'
        : !media.useFolders
            ? 'Photos library'
            : s.folders.length == 1
                ? s.folders.first.split(RegExp(r'[\\/]')).where((x) => x.isNotEmpty).lastOrNull ?? s.folders.first
                : '${s.folders.length} folders';
    final fresh = card == null ? s.cards.firstOrNull : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(children: [
        PopupMenuButton<String>(
          tooltip: 'What to review',
          color: C.surface,
          onSelected: (v) async {
            if (v == 'folders') {
              await s.reviewFolders();
              if (Platform.isMacOS && !media.useFolders) await s.setSource(folders: true);
            } else if (v == 'library') {
              await s.reviewFolders();
              await s.setSource(folders: false);
            } else if (v == 'add') {
              if (context.mounted) await pickFolder(s, context);
            } else if (v.startsWith('card:')) {
              await s.reviewCard(v.substring(5));
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(
                value: 'folders',
                child: _item(Icons.folder_outlined, s.folders.isEmpty ? 'Folders' : 'Your folders (${s.folders.length})',
                    card == null && media.useFolders)),
            if (Platform.isMacOS) PopupMenuItem(value: 'library', child: _item(Icons.photo_library_outlined, 'Photos library', card == null && !media.useFolders)),
            for (final c in s.cards) PopupMenuItem(value: 'card:${c.path}', child: _item(Icons.sd_card_outlined, 'SD card · ${c.name}', card?.path == c.path)),
            const PopupMenuDivider(),
            PopupMenuItem(value: 'add', child: _item(Icons.create_new_folder_outlined, 'Add folder…', false)),
          ],
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(color: C.surface, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.line)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(card != null ? Icons.sd_card_outlined : (media.useFolders ? Icons.folder_outlined : Icons.photo_library_outlined), size: 16, color: C.muted),
              const SizedBox(width: 6),
              Text(label, style: const TextStyle(fontSize: 13)),
              const Icon(Icons.arrow_drop_down, color: C.muted),
            ]),
          ),
        ),
        const SizedBox(width: 8),
        // A card just plugged in: one tap to review it.
        if (fresh != null)
          ActionChip(
            avatar: const Icon(Icons.sd_card, size: 16, color: C.bg),
            label: Text('Review SD card · ${fresh.name}'),
            labelStyle: const TextStyle(color: C.bg, fontWeight: FontWeight.w600),
            backgroundColor: C.accent,
            side: BorderSide.none,
            onPressed: () => s.reviewCard(fresh.path),
          ),
        const Spacer(),
        if (card != null) ..._cardActions(context),
      ]),
    );
  }

  List<Widget> _cardActions(BuildContext context) {
    final keepers = s.cardKeepers.length, left = s.cardToImport;
    if (s.importing) return [Text('Importing… ${s.importDone} of ${s.importDone + left}', style: const TextStyle(color: C.muted))];
    if (s.cardDone) return [const Icon(Icons.check_circle, color: C.keep, size: 18), const SizedBox(width: 6), const Text('All imported · safe to format the card', style: TextStyle(color: C.keep))];
    if (keepers == 0) return [Text('Keepers get imported to ${s.importTo}', style: const TextStyle(color: C.muted, fontSize: 13))];
    return [
      if (left == 0) const Text('Imported · review the trash to finish', style: TextStyle(color: C.muted)),
      if (left > 0)
        Btn('Import $left kept', icon: Icons.download, bold: true, color: C.bg, bg: C.keep, onTap: () async {
          final r = await s.importCard();
          if (!context.mounted) return;
          if (r.failed == 0) {
            toast(context, 'Imported ${r.copied} to ${s.importTo}${s.importBackup.isEmpty ? '' : ' and ${s.importBackup}'}');
            return;
          }
          await showDialog<void>(
            context: context,
            builder: (c) => AlertDialog(
              title: Text('${r.failed} couldn\'t be copied'),
              content: SizedBox(
                width: 520,
                child: SingleChildScrollView(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text('Imported ${r.copied}. The card isn\'t safe to format yet: import again to retry.', style: const TextStyle(color: C.muted)),
                    const SizedBox(height: 10),
                    for (final e in s.importErrors) Padding(padding: const EdgeInsets.only(bottom: 4), child: SelectableText(e, style: const TextStyle(fontSize: 13))),
                  ]),
                ),
              ),
              actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
            ),
          );
        }),
    ];
  }

  Widget _item(IconData icon, String text, bool on) => Row(children: [
        Icon(icon, size: 18, color: on ? C.accent : C.muted),
        const SizedBox(width: 10),
        Text(text, style: TextStyle(color: on ? C.accent : C.text, fontWeight: on ? FontWeight.w600 : null)),
      ]);
}

/// Asks, then installs the update in place and restarts; where it can't (a read-only folder, say), opens the download.
Future<void> _update(BuildContext context, AppState s) async {
  final u = s.update!;
  if (!await desktopFeatures!.canInstall(u)) return WinnowNative.openUrl(u.url);
  if (!context.mounted) return;
  final go = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('Update to ${u.version}?'),
      content: const Text('Winnow downloads the new version, closes, and opens again updated. Your albums and settings stay.'),
      actions: [
        TextButton(onPressed: () => WinnowNative.openUrl(u.page), child: const Text("What's new")),
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Later')),
        TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Update')),
      ],
    ),
  );
  if (go != true) return;
  try {
    await s.installUpdateNow();
  } catch (e) {
    if (context.mounted) toast(context, "Couldn't update: ${'$e'.replaceFirst('Exception: ', '')}");
  }
}

/// Tap, or hold for anything longer than a tap (not the usual half second) — the grid and gallery open a photo this way.
class QuickHold extends StatelessWidget {
  const QuickHold({super.key, required this.onTap, required this.onHold, required this.child});

  final VoidCallback onTap;
  final VoidCallback onHold;
  final Widget child;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
        gestures: {
          TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            TapGestureRecognizer.new,
            (r) => r.onTap = onTap,
          ),
          LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
            () => LongPressGestureRecognizer(duration: const Duration(milliseconds: 200)),
            (r) => r.onLongPress = onHold,
          ),
        },
        child: child,
      );
}

/// A full-screen view that fades in quickly instead of sliding up.
Route<void> quickRoute(WidgetBuilder builder) => PageRouteBuilder<void>(
      fullscreenDialog: true,
      transitionDuration: const Duration(milliseconds: 120),
      reverseTransitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (c, _, _) => builder(c),
      transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
    );
