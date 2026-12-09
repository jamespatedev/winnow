import 'package:flutter/services.dart';

/// Desktop key bindings: each action and the keys that do it, by screen. Single keys only; the modifier shortcuts
/// (⌘Z / Ctrl+Z undo, ⌘F / Ctrl+F search, Tab / Shift+Tab between months) are fixed.
typedef KeyAction = ({String id, String label, String screen});

/// 'app' keys work on every screen, so they can't also do something on one.
const keyScreens = [('app', 'Anywhere'), ('review', 'Reviewing'), ('grid', 'Grid'), ('full', 'Full screen and compare')];

final keyActions = <KeyAction>[
  (id: 'app.single', label: 'One photo', screen: 'app'),
  (id: 'app.grid', label: 'Grid', screen: 'app'),
  (id: 'app.gallery', label: 'Gallery (albums)', screen: 'app'),
  (id: 'app.mode', label: 'Next mode', screen: 'app'),
  (id: 'app.trash', label: 'Trash', screen: 'app'),
  (id: 'app.settings', label: 'Settings', screen: 'app'),
  (id: 'review.delete', label: 'Delete', screen: 'review'),
  (id: 'review.keep', label: 'Keep', screen: 'review'),
  (id: 'review.later', label: 'Later', screen: 'review'),
  (id: 'review.play', label: 'Play video', screen: 'review'),
  (id: 'review.full', label: 'Full size', screen: 'review'),
  (id: 'review.undo', label: 'Undo', screen: 'review'),
  (id: 'review.search', label: 'Search albums', screen: 'review'),
  (id: 'review.note', label: 'Description and keywords', screen: 'review'),
  (id: 'review.compare', label: 'Compare a burst side by side', screen: 'review'),
  (id: 'review.best', label: 'Check only the best of a burst', screen: 'review'),
  (id: 'review.faces', label: 'Face close-ups in a burst', screen: 'review'),
  (id: 'review.rotateRight', label: 'Rotate clockwise', screen: 'review'),
  (id: 'review.rotateLeft', label: 'Rotate anticlockwise', screen: 'review'),
  for (var n = 1; n <= 5; n++) (id: 'review.rate$n', label: 'Rate ${'★' * n}', screen: 'review'),
  for (final l in labelNames) (id: 'review.label$l', label: '$l label', screen: 'review'),
  (id: 'grid.left', label: 'Move left', screen: 'grid'),
  (id: 'grid.right', label: 'Move right', screen: 'grid'),
  (id: 'grid.up', label: 'Move up', screen: 'grid'),
  (id: 'grid.down', label: 'Move down', screen: 'grid'),
  (id: 'grid.select', label: 'Select', screen: 'grid'),
  (id: 'grid.delete', label: 'Delete selected', screen: 'grid'),
  (id: 'grid.clear', label: 'Clear selection', screen: 'grid'),
  (id: 'grid.undo', label: 'Undo', screen: 'grid'),
  (id: 'full.clipping', label: 'Clipped highlights and shadows', screen: 'full'),
  (id: 'full.histogram', label: 'Histogram', screen: 'full'),
  (id: 'full.peaking', label: 'Focus peaking (sharp edges)', screen: 'full'),
  (id: 'full.rotateRight', label: 'Rotate clockwise', screen: 'full'),
  (id: 'full.rotateLeft', label: 'Rotate anticlockwise', screen: 'full'),
  (id: 'grid.note', label: 'Description and keywords', screen: 'grid'),
  (id: 'grid.filter', label: 'Filter', screen: 'grid'),
  (id: 'grid.compare', label: 'Compare selected side by side', screen: 'grid'),
  (id: 'grid.best', label: 'Select the best N', screen: 'grid'),
  (id: 'grid.rotateRight', label: 'Rotate clockwise', screen: 'grid'),
  (id: 'grid.rotateLeft', label: 'Rotate anticlockwise', screen: 'grid'),
  for (var n = 1; n <= 5; n++) (id: 'grid.rate$n', label: 'Rate ${'★' * n}', screen: 'grid'),
  for (final l in labelNames) (id: 'grid.label$l', label: '$l label', screen: 'grid'),
];

final _arrows = <String, List<LogicalKeyboardKey>>{
  'app.single': [LogicalKeyboardKey.keyI, LogicalKeyboardKey.digit1],
  'app.grid': [LogicalKeyboardKey.keyG, LogicalKeyboardKey.digit2],
  'app.gallery': [LogicalKeyboardKey.keyA, LogicalKeyboardKey.digit3],
  'app.mode': [LogicalKeyboardKey.keyM],
  'app.trash': [LogicalKeyboardKey.keyT],
  'app.settings': [LogicalKeyboardKey.comma],
  'review.delete': [LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.backspace, LogicalKeyboardKey.delete],
  'review.keep': [LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.enter],
  'review.later': [LogicalKeyboardKey.arrowDown],
  'review.play': [LogicalKeyboardKey.space],
  'review.full': [],
  'review.undo': [LogicalKeyboardKey.keyZ],
  'review.search': [LogicalKeyboardKey.slash],
  'review.note': [LogicalKeyboardKey.keyE],
  'review.compare': [LogicalKeyboardKey.keyC],
  'review.best': [LogicalKeyboardKey.keyB],
  'review.faces': [LogicalKeyboardKey.keyF],
  'grid.left': [LogicalKeyboardKey.arrowLeft],
  'grid.right': [LogicalKeyboardKey.arrowRight],
  'grid.up': [LogicalKeyboardKey.arrowUp],
  'grid.down': [LogicalKeyboardKey.arrowDown],
  'grid.select': [LogicalKeyboardKey.enter, LogicalKeyboardKey.space],
  'grid.delete': [LogicalKeyboardKey.delete, LogicalKeyboardKey.backspace],
  'grid.clear': [LogicalKeyboardKey.escape],
  'grid.undo': [],
  'full.clipping': [LogicalKeyboardKey.keyJ],
  'full.histogram': [LogicalKeyboardKey.keyH],
  'full.peaking': [LogicalKeyboardKey.keyP],
  'grid.note': [LogicalKeyboardKey.keyE],
  'grid.filter': [LogicalKeyboardKey.keyF],
  'grid.compare': [LogicalKeyboardKey.keyC],
  'grid.best': [LogicalKeyboardKey.keyB],
  // ] and [ turn the photo, as ⌘] / ⌘[ do in Lightroom and Photos.
  for (final s in ['review', 'grid', 'full']) ...{
    '$s.rotateRight': [LogicalKeyboardKey.bracketRight],
    '$s.rotateLeft': [LogicalKeyboardKey.bracketLeft],
  },
  for (var n = 1; n <= 5; n++) ...{'review.rate$n': <LogicalKeyboardKey>[], 'grid.rate$n': <LogicalKeyboardKey>[]},
  for (final l in labelNames) ...{'review.label$l': <LogicalKeyboardKey>[], 'grid.label$l': <LogicalKeyboardKey>[]},
};

/// Color label names (as in info.dart's colorLabels); 6–9 label Red to Blue, as in Lightroom.
const labelNames = ['Red', 'Yellow', 'Green', 'Blue', 'Purple'];
const _labelKeys = {
  'Red': LogicalKeyboardKey.digit6,
  'Yellow': LogicalKeyboardKey.digit7,
  'Green': LogicalKeyboardKey.digit8,
  'Blue': LogicalKeyboardKey.digit9,
};

const _digits = [
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
  LogicalKeyboardKey.digit5,
];

final _vim = <String, List<LogicalKeyboardKey>>{
  'review.delete': [LogicalKeyboardKey.keyH],
  'review.keep': [LogicalKeyboardKey.keyL],
  'review.later': [LogicalKeyboardKey.keyJ],
  'review.full': [LogicalKeyboardKey.keyK],
  'review.undo': [LogicalKeyboardKey.keyU],
  'grid.left': [LogicalKeyboardKey.keyH],
  'grid.right': [LogicalKeyboardKey.keyL],
  'grid.up': [LogicalKeyboardKey.keyK],
  'grid.down': [LogicalKeyboardKey.keyJ],
  'grid.select': [LogicalKeyboardKey.keyX],
  'grid.undo': [LogicalKeyboardKey.keyU],
};

/// The built-in bindings: arrow keys and Vim's h/j/k/l (and x, u) together. With [ratings] on, 1–5 rate (as in
/// Lightroom and Photo Mechanic) instead of switching mode (I, G, A and M still do).
Map<String, List<int>> defaultKeys({bool ratings = false, bool labels = false}) => {
      for (final a in keyActions)
        a.id: [
          for (final k in _arrows[a.id]!)
            if (!ratings || !_digits.contains(k)) k.keyId,
          for (final k in _vim[a.id] ?? const <LogicalKeyboardKey>[]) k.keyId,
          if (ratings && (a.id.startsWith('review.rate') || a.id.startsWith('grid.rate')))
            _digits[int.parse(a.id.substring(a.id.length - 1)) - 1].keyId,
          if (labels && a.id.contains('.label') && _labelKeys[a.id.split('.label').last] != null)
            _labelKeys[a.id.split('.label').last]!.keyId,
        ],
    };

/// Whether an action is for a feature that's off (rating keys without ratings), so it isn't listed.
bool keyHidden(String id, {required bool ratings, bool labels = false}) =>
    (!ratings && id.contains('.rate')) || (!labels && id.contains('.label'));

LogicalKeyboardKey keyFor(int id) => LogicalKeyboardKey.findKeyByKeyId(id) ?? LogicalKeyboardKey(id);

/// How a key is shown in Settings.
String keyName(int id) {
  final k = keyFor(id);
  return switch (k) {
    LogicalKeyboardKey.comma => ',',
    LogicalKeyboardKey.arrowLeft => '←',
    LogicalKeyboardKey.arrowRight => '→',
    LogicalKeyboardKey.arrowUp => '↑',
    LogicalKeyboardKey.arrowDown => '↓',
    LogicalKeyboardKey.space => 'Space',
    LogicalKeyboardKey.escape => 'Esc',
    LogicalKeyboardKey.backspace => 'Backspace',
    LogicalKeyboardKey.delete => 'Delete',
    LogicalKeyboardKey.enter => 'Enter',
    _ => k.keyLabel.isNotEmpty ? k.keyLabel.toUpperCase() : (k.debugName ?? '?'),
  };
}

/// Keys that can't be bound: modifiers alone, and Tab (moves between months in the grid).
bool bindable(LogicalKeyboardKey k) =>
    k != LogicalKeyboardKey.tab &&
    !{
      ...LogicalKeyboardKey.expandSynonyms({
        LogicalKeyboardKey.shift,
        LogicalKeyboardKey.control,
        LogicalKeyboardKey.alt,
        LogicalKeyboardKey.meta,
      }),
      LogicalKeyboardKey.shift,
      LogicalKeyboardKey.control,
      LogicalKeyboardKey.alt,
      LogicalKeyboardKey.meta,
      LogicalKeyboardKey.capsLock,
      LogicalKeyboardKey.fn,
    }.contains(k);
