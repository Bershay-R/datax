import 'package:datax/datax.dart';
import 'package:datax_example/main.dart';
import 'package:datax_example/projects.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('project shape is validated and empty arrays are valid', () {
    final decode = listOf(Project.decode);
    expect(
      () => decode([
        {'name': 7},
      ]),
      throwsA(isA<Failure>()),
    );
    expect(decode([]), isEmpty);
  });

  testWidgets(
    'two observers share the GET and recover after a failed refresh',
    (tester) async {
      final server = DemoServer();
      await tester.pumpWidget(MaterialApp(home: Projects(server: server)));
      await tester.pumpAndSettle();
      expect(server.reads, 1);
      expect(find.text('Projects (2)'), findsOneWidget);
      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();
      expect(find.text('Inbox'), findsOneWidget);
      expect(find.textContaining('timeout'), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, 320));
      await tester.pumpAndSettle();
      expect(server.reads, 3);
      expect(find.textContaining('timeout'), findsNothing);
    },
  );

  testWidgets(
    'form keeps rejected draft and confirms save despite a list error',
    (tester) async {
      final server = DemoServer();
      await tester.pumpWidget(MaterialApp(home: Projects(server: server)));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'AB');
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(find.text('AB'), findsOneWidget);
      expect(find.text('Enter at least 3 characters.'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Roadmap');
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Saved. The list could not refresh'),
        findsOneWidget,
      );
      expect(server.writes, 2);
      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();
      expect(find.text('Roadmap'), findsOneWidget);
      expect(server.writes, 2);
    },
  );

  testWidgets('unconfirmed save retains input and is never replayed', (
    tester,
  ) async {
    final server = DemoServer()..loseNextSave = true;
    await tester.pumpWidget(MaterialApp(home: Projects(server: server)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Planned');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(find.textContaining('couldn’t confirm'), findsOneWidget);
    expect(find.text('Planned'), findsOneWidget);
    expect(server.writes, 1);
    expect(server.reads, 1);
  });
}
