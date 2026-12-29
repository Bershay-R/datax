import 'dart:async';
import 'dart:io';

import 'package:datax/datax.dart';
import 'package:datax_storage/datax_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test(
    'SharedPreferencesAsync handles old types and restores new values',
    () async {
      final previous = SharedPreferencesAsyncPlatform.instance;
      addTearDown(() => SharedPreferencesAsyncPlatform.instance = previous);
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.withData({'compact': 'yes'});
      final prefs = Preferences(SharedPreferenceStore());
      final compact = await prefs.openBool('compact', initial: false);
      expect(compact.warning?.kind, FailureKind.storage);
      expect(compact.value, isFalse);
      await compact.set(true);
      await prefs.close();
      final store = SharedPreferenceStore();
      expect(await store.readBool('compact'), isTrue);
      await store.remove('compact');
      expect(await store.readBool('compact'), isNull);
    },
  );

  test(
    'SQLite preserves validated rows across database close and reopen',
    () async {
      final dir = await Directory.systemTemp.createTemp('datax-test-');
      addTearDown(() => dir.delete(recursive: true));
      Future<SqliteCacheStore> open() => SqliteCacheStore.open(
        path: '${dir.path}/projects.db',
        factory: databaseFactoryFfi,
      );
      var store = await open();
      const cache = CachePolicy.disk(schema: 'v1', maxAge: Duration(hours: 2));
      String decode(Object? raw) => raw as String;
      final first = DataX(
        'https://example.test',
        storage: store,
        transport: (_, _) async => Reply(200, '"Inbox"'),
      );
      await first.query('/projects', decode: decode, cache: cache).refresh();
      await first.close();
      await store.write('other', 'k', 'a');
      await store.write('other', 'k', 'b');
      await store.close();
      store = await open();
      final next = DataX(
        'https://example.test',
        storage: store,
        refreshOnResume: false,
        transport: (_, _) async => fail('fresh disk value must prevent HTTP'),
      );
      final q = next.query('/projects', decode: decode, cache: cache);
      final loaded = Completer<void>();
      q.addListener(() {
        if (!q.value.busy && !loaded.isCompleted) loaded.complete();
      });
      await loaded.future.timeout(const Duration(seconds: 5));
      expect(q.value.data, 'Inbox');
      await next.logout();
      expect(await store.read('other', 'k'), 'b');
      await store.remove('other', 'k');
      expect(await store.read('other', 'k'), isNull);
      await store.close();
    },
  );

  test("SQLite ignores a legacy binary snapshot", () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final path = "${dir.path}/legacy.db";
    final store = await SqliteCacheStore.open(
      path: path,
      factory: databaseFactoryFfi,
    );
    addTearDown(store.close);
    final db = await databaseFactoryFfi.openDatabase(path);
    await db.execute("INSERT INTO snapshots VALUES ('public', 'a', X'0102')");
    expect(await store.read("public", "a"), isNull);
    await store.write("public", "a", "current");
    expect(await store.read("public", "a"), "current");
  });

  test('credentials rotate atomically in the plugin test backend', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = SecureCredentialStore('test-session');
    expect(await store.read(), isNull);
    await store.write(const Credentials('a', refreshToken: 'b'));
    expect((await store.read())!.refreshToken, 'b');
    await store.write(const Credentials('c'));
    expect((await store.read())!.accessToken, 'c');
    expect((await store.read())!.refreshToken, isNull);
    await store.clear();
    expect(await store.read(), isNull);
  });
}
