import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:winnow/models.dart';
import 'package:winnow/state.dart';
import 'package:winnow/ui/screens.dart';

class _S extends AppState {
  int? picked;
  @override
  Future<void> chooseStart(int from) async => picked = from;
}

void main() {
  for (final taken in [0, DateTime(2019, 3, 4).millisecondsSinceEpoch, DateTime.now().add(const Duration(days: 30)).millisecondsSinceEpoch]) {
    testWidgets('Pick a date picks (oldest $taken)', (t) async {
      final s = _S()..items = [Item.file('/a.jpg', taken: taken, bucket: 'x', width: 1, height: 1, duration: 0)];
      s.cutoff = DateTime.now().subtract(const Duration(days: 1)).millisecondsSinceEpoch;
      await t.pumpWidget(MaterialApp(home: Scaffold(body: StartScreen(s))));
      await t.tap(find.text('Pick a date…'));
      await t.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsOneWidget);
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      expect(s.picked, isNotNull);
    });
  }
}
