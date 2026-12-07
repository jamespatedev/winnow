import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:winnow/filter.dart';
import 'package:winnow/info.dart';
import 'package:winnow/state.dart';
import 'package:winnow/ui/grid.dart';

void main() {
  testWidgets('the sheet draws a rule for every field and condition', (t) async {
    ratingsOn = labelsOn = keywordsOn = true;
    final s = AppState();
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => showFilter(c, s), child: const Text('open')))),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('Add filter'), findsOneWidget);
    for (final f in filterFields) {
      for (final o in filterOps[f.kind]!) {
        s.setFilter(PhotoFilter(rules: [FilterRule.on(f.id).copy(op: o.$1)]));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: '${f.id} ${o.$1}');
      }
    }
    await t.tap(find.text('Add filter'));
    await t.pumpAndSettle();
    expect(find.text('Match all'), findsOneWidget);
  });
}
