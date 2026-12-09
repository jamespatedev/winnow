import 'info.dart';
import 'models.dart';

// The grid and gallery's filter: rules the user adds, each a field (description, date, rating…), a condition that
// fits that field (contains, before, at least…) and a value. All of them must match, or any one (the user's choice).

enum FieldKind { text, words, choice, number, date, content }

/// A field a rule can test.
class FilterField {
  const FilterField(this.id, this.label, this.kind, {this.options = const [], this.unit = '', this.when});

  final String id, label;
  final FieldKind kind;

  /// For a choice: (value, label).
  final List<(String, String)> options;

  /// After a number ("MP", "s").
  final String unit;

  /// Listed only while this is true (ratings, labels and keywords are opt-in).
  final bool Function()? when;

  bool get shown => when?.call() ?? true;
}

final filterFields = <FilterField>[
  const FilterField('text', 'Any text', FieldKind.text),
  const FilterField('description', 'Description', FieldKind.text),
  FilterField('shows', 'Content', FieldKind.content, when: () => contentOn),
  FilterField('keyword', 'Keyword', FieldKind.words, when: () => keywordsOn),
  const FilterField('name', 'File name', FieldKind.text),
  const FilterField('folder', 'Folder', FieldKind.text),
  const FilterField('album', 'Album', FieldKind.text),
  const FilterField('type', 'Type', FieldKind.choice, options: [('photo', 'Photo'), ('video', 'Video')]),
  const FilterField('date', 'Date taken', FieldKind.date),
  FilterField('rating', 'Rating', FieldKind.number, when: () => ratingsOn),
  FilterField('label', 'Color label', FieldKind.choice,
      options: [for (final (l, _) in colorLabels) (l, l), ('', 'None')], when: () => labelsOn),
  FilterField('camera', 'Camera', FieldKind.text, when: () => shotFieldsOn),
  FilterField('lens', 'Lens', FieldKind.text, when: () => shotFieldsOn),
  FilterField('iso', 'ISO', FieldKind.number, when: () => shotFieldsOn),
  FilterField('aperture', 'Aperture (ƒ/)', FieldKind.number, when: () => shotFieldsOn),
  FilterField('shutter', 'Shutter speed', FieldKind.number, unit: 's', when: () => shotFieldsOn),
  FilterField('focal', 'Focal length', FieldKind.number, unit: 'mm', when: () => shotFieldsOn),
  const FilterField('mp', 'Resolution', FieldKind.number, unit: 'MP'),
  const FilterField('shape', 'Orientation', FieldKind.choice,
      options: [('landscape', 'Landscape'), ('portrait', 'Portrait'), ('square', 'Square')]),
  const FilterField('raw', 'RAW file', FieldKind.choice, options: [('yes', 'Has one'), ('no', 'Has none')]),
  const FilterField('length', 'Video length', FieldKind.number, unit: 's'),
];

/// A number as typed: "2.8", "400", or a fraction like a shutter speed ("1/250").
double? parseNumber(String v) {
  final t = v.trim().replaceAll(',', '.');
  final slash = t.indexOf('/');
  if (slash < 0) return double.tryParse(t);
  final a = double.tryParse(t.substring(0, slash).trim()), b = double.tryParse(t.substring(slash + 1).trim());
  return a == null || b == null || b == 0 ? null : a / b;
}

FilterField fieldOf(String id) => filterFields.firstWhere((f) => f.id == id, orElse: () => filterFields.first);

/// The conditions for each kind of field: (id, label, how many values it takes).
const filterOps = <FieldKind, List<(String, String, int)>>{
  FieldKind.text: [
    ('contains', 'contains', 1),
    ('not', "doesn't contain", 1),
    ('is', 'is', 1),
    ('starts', 'starts with', 1),
    ('empty', 'is empty', 0),
    ('set', "isn't empty", 0),
  ],
  FieldKind.words: [
    ('has', 'includes', 1),
    ('lacks', "doesn't include", 1),
    ('any', 'has any', 0),
    ('none', 'has none', 0),
  ],
  FieldKind.content: [('has', 'shows', 1), ('lacks', "doesn't show", 1)],
  FieldKind.choice: [('is', 'is', 1), ('isnt', "isn't", 1)],
  FieldKind.number: [('min', 'at least', 1), ('max', 'at most', 1), ('eq', 'is', 1), ('between', 'between', 2)],
  FieldKind.date: [('on', 'on', 1), ('before', 'before', 1), ('after', 'after', 1), ('between', 'between', 2)],
};

/// One rule. Values are strings: text, a choice's value, a number, or a date as epoch ms (start of that day).
class FilterRule {
  FilterRule(this.field, this.op, [this.value = '', this.value2 = '', int? id]) : id = id ?? ++_ids;

  final String field, op, value, value2;

  /// Tells rules apart on screen (so removing one doesn't hand its neighbour's typing to another).
  final int id;
  static int _ids = 0;

  /// A new rule on [field] with its first condition and, for a choice, its first option.
  factory FilterRule.on(String field) {
    final f = fieldOf(field);
    return FilterRule(field, filterOps[f.kind]!.first.$1, f.kind == FieldKind.choice ? f.options.first.$1 : '');
  }

  FilterRule copy({String? op, String? value, String? value2}) =>
      FilterRule(field, op ?? this.op, value ?? this.value, value2 ?? this.value2, id);

  int get _values => filterOps[fieldOf(field).kind]!.firstWhere((o) => o.$1 == op, orElse: () => ('', '', 1)).$3;

  /// Whether it's filled in enough to apply (a rule still waiting for its value doesn't hide anything yet).
  bool get complete {
    final f = fieldOf(field);
    if (f.kind == FieldKind.choice) return true;
    return switch (_values) { 0 => true, 1 => value.isNotEmpty, _ => value.isNotEmpty && value2.isNotEmpty };
  }

  bool matches(Item i, {String Function(Item)? album}) {
    final f = fieldOf(field);
    switch (f.kind) {
      case FieldKind.text:
        final all = switch (field) {
          'description' => [photoNotes[i.id] ?? ''],
          'name' => [i.name],
          'folder' => [i.bucket],
          'album' => [album?.call(i) ?? ''],
          'camera' => [i.shot?.camera ?? ''],
          'lens' => [i.shot?.lens ?? ''],
          _ => [
              photoNotes[i.id] ?? '',
              ...?photoKeywords[i.id],
              if (contentOn) ...?photoTags[i.id],
              i.name,
              i.bucket,
              album?.call(i) ?? '',
              i.shot?.camera ?? '',
              i.shot?.lens ?? '',
            ],
        }.map((t) => t.toLowerCase()).toList();
        final q = value.toLowerCase().trim();
        return switch (op) {
          'not' => !all.any((t) => t.contains(q)),
          'is' => all.any((t) => t == q),
          'starts' => all.any((t) => t.startsWith(q)),
          'empty' => all.every((t) => t.isEmpty),
          'set' => all.any((t) => t.isNotEmpty),
          _ => all.any((t) => t.contains(q)),
        };
      case FieldKind.words:
        final ks = [for (final k in photoKeywords[i.id] ?? const <String>[]) k.toLowerCase()];
        final q = value.toLowerCase().trim();
        return switch (op) {
          'lacks' => !ks.contains(q),
          'any' => ks.isNotEmpty,
          'none' => ks.isEmpty,
          _ => ks.contains(q),
        };
      case FieldKind.content:
        // A photo not read yet matches neither way.
        final m = showsMatch?.call(i.id, value);
        return m != null && (op == 'lacks' ? !m : m);
      case FieldKind.choice:
        final v = switch (field) {
          'type' => i.isVideo ? 'video' : 'photo',
          'label' => photoLabels[i.id] ?? '',
          'raw' => i.extras.any(isRawPath) ? 'yes' : 'no',
          _ => _shape(i),
        };
        if (v == null) return false;
        return op == 'isnt' ? v != value : v == value;
      case FieldKind.number:
        final n = switch (field) {
          'rating' => (photoRatings[i.id] ?? 0).toDouble(),
          'mp' => i.width > 0 && i.height > 0 ? i.width * i.height / 1e6 : null,
          'iso' => i.shot?.iso?.toDouble(),
          'aperture' => i.shot?.aperture,
          'shutter' => i.shot?.exposure,
          'focal' => i.shot?.focal,
          _ => i.isVideo ? i.duration.toDouble() : null,
        };
        final a = parseNumber(value), b = parseNumber(value2);
        if (n == null || a == null) return false;
        // "is" allows for rounding: 12 MP, ƒ/2.8 (stored 2.79…), 1/250 s (stored 0.004 or 1/256), 50 mm.
        final near = switch (field) {
          'mp' || 'focal' => 0.5,
          'aperture' => 0.06,
          'shutter' => a * 0.04,
          _ => 0.0,
        };
        return switch (op) {
          'max' => n <= a + near,
          'eq' => (n - a).abs() <= near,
          'between' => b != null && n >= (a < b ? a : b) && n <= (a < b ? b : a),
          _ => n >= a - near,
        };
      case FieldKind.date:
        final a = int.tryParse(value), b = int.tryParse(value2);
        if (a == null) return false;
        int end(int day) => DateTime.fromMillisecondsSinceEpoch(day).add(const Duration(days: 1)).millisecondsSinceEpoch;
        final t = i.taken;
        return switch (op) {
          'before' => t < a,
          'after' => t >= end(a),
          'between' => b != null && t >= (a < b ? a : b) && t < end(a < b ? b : a),
          _ => t >= a && t < end(a),
        };
    }
  }

  static String? _shape(Item i) {
    if (i.width <= 0 || i.height <= 0) return null;
    final r = i.width / i.height;
    return r > 1.05 ? 'landscape' : (r < 0.95 ? 'portrait' : 'square');
  }

  /// "Rating at least 4", for the filter button's tooltip and tests.
  String describe() {
    final f = fieldOf(field);
    final o = filterOps[f.kind]!.firstWhere((x) => x.$1 == op, orElse: () => filterOps[f.kind]!.first);
    String show(String v) => switch (f.kind) {
          FieldKind.choice => f.options.where((x) => x.$1 == v).firstOrNull?.$2 ?? v,
          FieldKind.date => v.isEmpty ? '…' : DateTime.fromMillisecondsSinceEpoch(int.parse(v)).toString().substring(0, 10),
          _ => v.isEmpty ? '…' : '$v${f.unit.isEmpty ? '' : ' ${f.unit}'}',
        };
    return [f.label, o.$2, if (o.$3 >= 1) show(value), if (o.$3 == 2) 'and ${show(value2)}'].join(' ');
  }
}

/// The rules, all of which ([any] false) or any of which must match.
class PhotoFilter {
  const PhotoFilter({this.rules = const [], this.any = false});

  final List<FilterRule> rules;
  final bool any;

  List<FilterRule> get _live => [for (final r in rules) if (r.complete) r];

  bool get isEmpty => _live.isEmpty;

  /// Rules in force (for "Filter · 2").
  int get count => _live.length;

  PhotoFilter withRules(List<FilterRule> rules) => PhotoFilter(rules: rules, any: any);
  PhotoFilter matching({required bool any}) => PhotoFilter(rules: rules, any: any);

  bool matches(Item i, {String Function(Item)? album}) {
    final live = _live;
    if (live.isEmpty) return true;
    return any ? live.any((r) => r.matches(i, album: album)) : live.every((r) => r.matches(i, album: album));
  }
}
