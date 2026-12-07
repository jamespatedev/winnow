import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../info.dart';
import '../keys.dart';
import '../state.dart';
import 'common.dart';

/// Settings > General > Keyboard (computers): each action with its keys. Click a key to remove it, + to add one; a key
/// added to one action leaves whichever other action on that screen had it.
class KeySettings extends StatelessWidget {
  const KeySettings(this.s, {super.key});

  final AppState s;

  Future<void> _add(BuildContext context, KeyAction a) async {
    final key = await showDialog<int>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Key for ${a.label}'),
        content: Focus(
          autofocus: true,
          // First, so Esc is a key to bind rather than closing the dialog.
          onKeyEvent: (_, e) {
            if (e is KeyDownEvent && bindable(e.logicalKey)) Navigator.pop(c, e.logicalKey.keyId);
            return KeyEventResult.handled;
          },
          child: const Text('Press a key.', style: TextStyle(color: C.muted)),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel'))],
      ),
    );
    if (key == null) return;
    final from = await s.bindKey(a.id, key);
    if (from != null && context.mounted) {
      toast(context, '${keyName(key)} no longer does ${keyActions.firstWhere((x) => x.id == from).label}');
    }
  }

  Widget _chip({required Widget child, VoidCallback? onTap, String? tip}) => Tooltip(
        message: tip ?? '',
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: C.surface,
              border: Border.all(color: C.line),
              borderRadius: BorderRadius.circular(6),
            ),
            child: child,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (screen, title) in keyScreens) ...[
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 4),
          child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
        for (final a in keyActions.where((a) => a.screen == screen && !keyHidden(a.id, ratings: ratingsOn, labels: labelsOn)))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 140, child: Padding(padding: const EdgeInsets.only(top: 3), child: Text(a.label))),
              Expanded(
                child: Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final k in s.keysFor(a.id))
                    _chip(
                      tip: 'Remove',
                      onTap: () => s.unbindKey(a.id, k),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text(keyName(k), style: const TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(width: 4),
                        const Icon(Icons.close, size: 12, color: C.muted),
                      ]),
                    ),
                  _chip(tip: 'Add a key', onTap: () => _add(context, a), child: const Icon(Icons.add, size: 16, color: C.accent)),
                ]),
              ),
            ]),
          ),
      ],
      const SizedBox(height: 4),
      const Text('Also: ⌘Z / Ctrl+Z undo, ⌘F / Ctrl+F search albums, Tab / Shift+Tab next / previous month in the grid.',
          style: TextStyle(color: C.muted, fontSize: 13)),
      const SizedBox(height: 8),
      if (s.customKeys.isNotEmpty) Btn('Reset to defaults', onTap: s.resetKeys),
    ]);
  }
}
