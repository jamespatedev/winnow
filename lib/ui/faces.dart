import 'package:material_ui/material_ui.dart';

import '../faces.dart';
import '../media.dart' as media;
import '../models.dart';
import 'common.dart';

/// Close-ups of the faces in a photo (best shot's faces), side by side, so eyes and expressions can be compared
/// across a burst without zooming: each a square crop around the face, marked when its eyes look shut.
class FaceCloseUps extends StatelessWidget {
  const FaceCloseUps(this.item, this.faces, {super.key, this.size = 96, this.max = 6});
  final Item item;
  final List<Face> faces;
  final double size;
  final int max;

  @override
  Widget build(BuildContext context) {
    if (faces.isEmpty) return const SizedBox.shrink();
    // Left to right, as they stand in the photo.
    final shown = (faces.take(max).toList())..sort((a, b) => a.x.compareTo(b.x));
    return Row(mainAxisSize: MainAxisSize.min, children: [
      for (final f in shown) Padding(padding: const EdgeInsets.only(left: 4), child: _crop(f)),
    ]);
  }

  Widget _crop(Face f) {
    // Photo width = 1; a square 1.4× the face's longer side, centred on it.
    final a = item.aspect > 0 ? item.aspect : 1.0;
    final side = 1.4 * (f.w > f.h / a ? f.w : f.h / a);
    final w = size / side, h = w / a;
    final cx = (f.x + f.w / 2) * w, cy = (f.y + f.h / 2) * h;
    final shut = f.eyesClosed;
    return Tooltip(
      message: shut ? 'Eyes look closed' : (f.smile >= 0.5 ? 'Eyes open, smiling' : 'Eyes open'),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          border: Border.all(color: shut ? C.trash : Colors.white70, width: 2),
          borderRadius: BorderRadius.circular(6),
          boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 6)],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Stack(children: [
            Positioned(
              left: size / 2 - cx,
              top: size / 2 - cy,
              width: w,
              height: h,
              child: Image(image: media.thumbImage(item, 2048), fit: BoxFit.fill, gaplessPlayback: true),
            ),
            if (shut) const Positioned(right: 3, top: 3, child: ShutEyes()),
          ]),
        ),
      ),
    );
  }
}

/// A small "eyes closed" mark (on close-ups and burst thumbnails).
class ShutEyes extends StatelessWidget {
  const ShutEyes({super.key});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(color: C.trash, borderRadius: BorderRadius.circular(8)),
        child: const Icon(Icons.visibility_off, size: 12, color: Colors.white),
      );
}
