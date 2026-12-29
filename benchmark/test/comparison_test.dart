import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../profile/screens.dart';

void main() {
  for (final entry in screens.entries) {
    testWidgets(
      '${entry.key} shares a read, retains rows on 503 and recovers',
      (tester) async {
        final endpoint = Endpoint();
        final screen = entry.value(endpoint);
        Widget pair() => MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                Expanded(child: screen.view()),
                Expanded(child: screen.view()),
              ],
            ),
          ),
        );
        await tester.pumpWidget(pair());
        await tester.pumpAndSettle();
        expect(find.text('Inbox'), findsNWidgets(2));
        expect(endpoint.calls, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(pair());
        await tester.pumpAndSettle();
        expect(endpoint.calls, 1);
        for (final expected in [2, 3]) {
          final pending = screen.refresh();
          await tester.pumpAndSettle();
          await pending;
          expect(find.text('Inbox'), findsNWidgets(2));
          expect(
            find.text('Warning'),
            expected == 2 ? findsNWidgets(2) : findsNothing,
          );
          expect(endpoint.calls, expected);
        }
        expect(endpoint.bytes, 2 * sampleBytes);
        await tester.pumpWidget(const SizedBox.shrink());
        await screen.close();
        endpoint.dio.close();
      },
    );
  }
}
