import 'dart:async';

import 'package:datax/datax.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

String _decode(Object? raw) => raw as String;

void main() {
  testWidgets(
    'swapping a view cancels its old read and ignores a late completion',
    (tester) async {
      final old = Completer<Reply>();
      late Cancellation previous;
      final api = DataX(
        'https://example.test',
        transport: (r, token) async {
          if (r.uri.path == '/a') {
            previous = token;
            return old.future;
          }
          return Reply(200, '"new"');
        },
      );
      final a = api.query('/a', decode: _decode);
      final b = api.query('/b', decode: _decode);
      Widget screen(Query<String> q) => MaterialApp(
        home: Scaffold(
          body: DataView(query: q, builder: (_, name) => Text(name)),
        ),
      );
      await tester.pumpWidget(screen(a));
      await tester.pump();
      await tester.pumpWidget(screen(b));
      await tester.pumpAndSettle();
      expect(previous.isCancelled, isTrue);
      expect(find.text('new'), findsOneWidget);
      old.complete(Reply(200, '"old"'));
      await tester.pumpAndSettle();
      expect(find.text('old'), findsNothing);
      expect(a.value.data, isNull);
      await tester.pumpWidget(const SizedBox());
      await api.close();
    },
  );

  testWidgets(
    'blocking failure, retry button, custom empty UI and false data',
    (tester) async {
      var calls = 0;
      final q = Query<List<String>>(() async {
        if (++calls == 1) throw const Failure(FailureKind.timeout);
        return [];
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DataView(
              query: q,
              empty: (_) => const Text('Empty'),
              builder: (_, _) => const Text('Unexpected'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Empty'), findsOneWidget);
      final boolQuery = Query(() async => false);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DataView(
              query: boolQuery,
              builder: (_, value) => Text(value.toString()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('false'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      q.dispose();
      boolQuery.dispose();
    },
  );

  testWidgets(
    'resume refreshes a stale query once and selectors skip equal lengths',
    (tester) async {
      var sends = 0, updates = 0;
      final api = DataX(
        'https://example.test',
        transport: (_, _) async => Reply(200, '["${++sends}"]'),
      );
      final q = api.query('/list', decode: listOf(_decode));
      final also = api.query('/list', decode: listOf(_decode));
      final count = q.select((s) => s.data?.length);
      void changed() => updates++;
      void listener() {}
      count.addListener(changed);
      also.addListener(listener);
      await tester.pump();
      expect(sends, 1);
      expect(updates, 1);
      await tester.pump(const Duration(seconds: 31));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(sends, 2);
      expect(updates, 1);
      expect(also.value.data, ['2']);
      count.removeListener(changed);
      also.removeListener(listener);
      expect(api.observedCount, 0);
      await api.close();
    },
  );
}
