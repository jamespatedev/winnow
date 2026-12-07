import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:winnow/info.dart';
import 'package:winnow/models.dart';
import 'package:winnow/ui/common.dart';

void main() {
  for (final kw in [false, true]) {
    testWidgets('saving a description closes cleanly (keywords ${kw ? 'on' : 'off'})', (t) async {
      keywordsOn = kw;
      String? saved;
      List<String>? words;
      saveNote = (id, text) async => saved = text;
      saveKeywords = (id, k) async => words = k;
      final item = Item.file('/x/a.jpg', taken: 0, bucket: 'x');
      await t.pumpWidget(MaterialApp(
        home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => editNote(c, item), child: const Text('edit')))),
      ));
      await t.tap(find.text('edit'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, 'Golden hour');
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(saved, 'Golden hour');
      if (kw) expect(words, isEmpty);
    });
  }
}
