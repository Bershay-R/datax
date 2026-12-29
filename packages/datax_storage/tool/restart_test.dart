import 'dart:io';

import 'package:datax/datax.dart';
import 'package:datax_storage/datax_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final dir = Platform.environment['DATAX_TEST_DIR']!;
  final reading = Platform.environment['DATAX_PHASE'] == 'read';
  test(
    'SQLite ${reading ? "restore" : "seed"} in an isolated process',
    () async {
      final store = await SqliteCacheStore.open(
        path: '$dir/public.db',
        factory: databaseFactoryFfi,
      );
      final api = DataX(
        'https://example.test',
        storage: store,
        refreshOnResume: false,
        policy: const RequestPolicy(retry: false),
        transport: (_, _) async {
          if (reading) throw const Failure(FailureKind.timeout);
          return Reply(200, '["Inbox"]');
        },
      );
      final query = api.query(
        '/projects',
        decode: listOf((item) => item as String),
        cache: const CachePolicy.disk(
          schema: 'p1',
          maxAge: Duration(hours: 1),
          freshness: Duration.zero,
        ),
      );
      query.addListener(() {});
      final result = await query.refresh();
      expect(result.error?.kind, reading ? FailureKind.timeout : null);
      expect(query.value.data, ['Inbox']);
      await api.close();
      await store.close();
    },
  );
}
