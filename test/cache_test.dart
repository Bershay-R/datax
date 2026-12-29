import 'dart:async';

import 'package:datax/datax.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

const _disk = CachePolicy.disk(
  schema: 'v1',
  maxAge: Duration(hours: 1),
  freshness: Duration.zero,
);
String _string(Object? x) => x is String ? x : throw const FormatException();
void _listen() {}

class _BadDisk extends MemoryCacheStore {
  @override
  Future<void> write(String scope, String key, String value) async =>
      throw Exception('disk full');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'cold start restores only permitted data and removes the fallback at maxAge',
    () {
      fakeAsync((time) {
        final store = MemoryCacheStore();
        final first = DataX(
          'https://example.test',
          policy: const RequestPolicy(retry: false),
          storage: store,
          transport: (_, _) async => Reply(200, '"Inbox"'),
        );
        unawaited(
          first.query('/list', decode: _string, cache: _disk).refresh(),
        );
        time.flushMicrotasks();
        unawaited(first.close());
        time.elapse(const Duration(minutes: 10));
        final api = DataX(
          'https://example.test',
          storage: store,
          refreshOnResume: false,
          policy: const RequestPolicy(retry: false),
          transport: (_, _) async => throw const Failure(FailureKind.timeout),
        );
        final loaded = api.query('/list', decode: _string, cache: _disk)
          ..addListener(_listen);
        final empty = api.query('/other', decode: _string, cache: _disk)
          ..addListener(_listen);
        time.flushMicrotasks();
        expect(loaded.value.error?.kind, FailureKind.timeout);
        expect(loaded.value.data, 'Inbox');
        expect(loaded.value.age?.inMinutes, 10);
        expect(empty.value.data, isNull);
        expect(empty.value.error?.kind, FailureKind.timeout);
        time.elapse(const Duration(minutes: 50));
        expect(loaded.value.data, isNull);
        unawaited(api.close());
        time.flushMicrotasks();
        expect(time.nonPeriodicTimerCount, 0);
      }, initialTime: DateTime.utc(2026));
    },
  );

  for (final directive in [
    'no-store',
    'no-cache',
    'max-age=0, must-revalidate',
  ]) {
    test('$directive prevents stale display on a failed refresh', () async {
      final store = MemoryCacheStore();
      var calls = 0;
      final api = DataX(
        'https://example.test',
        storage: store,
        policy: const RequestPolicy(retry: false),
        transport: (_, _) async {
          if (++calls == 1) {
            return Reply(200, '"first"', {'Cache-Control': directive});
          }
          throw const Failure(FailureKind.timeout);
        },
      );
      addTearDown(api.close);
      final q = api.query('/a', decode: _string, cache: _disk)
        ..addListener(_listen);
      await q.refresh();
      expect(q.value.data, 'first');
      if (directive == 'no-store') expect(store.rows, isEmpty);
      await q.refresh();
      expect(q.value.data, isNull);
      expect(q.value.error?.kind, FailureKind.timeout);
      q.dispose();
      if (directive == 'no-store') expect(api.entryCount, 0);
    });
  }

  test(
    'ETag revalidates the exact body and a 304 without one retries unconditionally',
    () async {
      final requests = <Request>[];
      final store = MemoryCacheStore();
      final api = DataX(
        'https://example.test',
        storage: store,
        transport: (r, _) async {
          requests.add(r);
          return switch (requests.length) {
            1 => Reply(200, '"one"', {'ETag': '"v1"', 'set-cookie': 'x'}),
            2 || 3 => Reply(304),
            _ => Reply(200, '"two"'),
          };
        },
      );
      addTearDown(api.close);
      final q = api.query('/a', decode: _string, cache: _disk);
      await q.refresh();
      expect((await q.refresh()).data, 'one');
      expect(requests[1].headers['if-none-match'], '"v1"');
      expect(store.rows, isEmpty);
      expect((await api.get('/b', decode: _string)).data, 'two');
      expect(requests, hasLength(4));
      expect(requests.last.headers.containsKey('if-none-match'), isFalse);
    },
  );

  test('unknown Vary and invalid age cannot be reused', () async {
    for (final headers in [
      {'Vary': '*'},
      {'Vary': 'Accept-Language'},
      {'Age': 'xyz'},
      {'Cache-Control': 'max-age=?'},
    ]) {
      final store = MemoryCacheStore();
      final api = DataX(
        'https://example.test',
        storage: store,
        transport: (_, _) async => Reply(200, '"value"', headers),
      );
      await api.query('/a', decode: _string, cache: _disk).refresh();
      expect(store.rows, isEmpty);
      expect(api.entryCount, 0);
      await api.close();
    }
  });

  test(
    'corruption removes only its row, disk full leaves a usable network value',
    () async {
      final store = MemoryCacheStore();
      final first = DataX(
        'https://example.test',
        policy: const RequestPolicy(retry: false),
        storage: store,
        transport: (_, _) async => Reply(200, '"ok"'),
      );
      for (final path in ['/a', '/b']) {
        await first.query(path, decode: _string, cache: _disk).refresh();
      }
      await first.close();
      final key = store.rows.keys.first;
      store.rows[key] = 'bad';
      final api = DataX(
        'https://example.test',
        storage: store,
        policy: const RequestPolicy(retry: false),
        transport: (_, _) async => throw const Failure(FailureKind.network),
      );
      await api.query('/a', decode: _string, cache: _disk).refresh();
      expect(store.rows, hasLength(1));
      expect(store.rows.containsKey(key), isFalse);
      await api.close();
      final full = DataX(
        'https://example.test',
        storage: _BadDisk(),
        transport: (_, _) async => Reply(200, '"fresh"'),
      );
      addTearDown(full.close);
      final q = full.query('/a', decode: _string, cache: _disk)
        ..addListener(_listen);
      await q.refresh();
      expect(q.value.data, 'fresh');
      expect(q.value.warning?.kind, FailureKind.storage);
      expect(q.value.error, isNull);
    },
  );

  test(
    'a must-revalidate fallback expires even while the screen stays open',
    () {
      fakeAsync((time) {
        var calls = 0;
        final api = DataX(
          'https://example.test',
          refreshOnResume: false,
          policy: const RequestPolicy(retry: false),
          transport: (_, _) async {
            if (++calls == 1) {
              return Reply(200, '"first"', {
                'Cache-Control': 'max-age=2, must-revalidate',
              });
            }
            throw const Failure(FailureKind.timeout);
          },
        );
        final q = api.query('/a', decode: _string)..addListener(_listen);
        time.flushMicrotasks();
        unawaited(q.refresh());
        time.flushMicrotasks();
        expect(q.value.data, 'first');
        time.elapse(const Duration(seconds: 2));
        expect(q.value.data, isNull);
        expect(q.value.error?.kind, FailureKind.timeout);
        unawaited(api.close());
      });
    },
  );

  test('reconnect cannot bypass rate limits', () {
    fakeAsync((time) {
      var calls = 0;
      final api = DataX(
        'https://example.test',
        refreshOnResume: false,
        transport: (r, _) async {
          calls++;
          return Reply(
            429,
            '',
            r.uri.path == '/wait' ? {'retry-after': '20'} : {},
          );
        },
      );
      api.query('/wait', decode: _string).addListener(_listen);
      api.query('/manual', decode: _string).addListener(_listen);
      time.flushMicrotasks();
      api.revalidate();
      time.flushMicrotasks();
      expect(calls, 2);
      time.elapse(const Duration(seconds: 20));
      api.revalidate();
      time.flushMicrotasks();
      expect(calls, 3);
      unawaited(api.close());
    });
  });

  test(
    'scoped purge failure closes the old client and new accounts cannot see old rows',
    () async {
      final store = _FailedPurge();
      final old = DataX(
        'https://example.test',
        scope: 'one',
        storage: store,
        transport: (_, _) async => Reply(200, '"old"'),
      );
      final q = old.query('/items', decode: _string, cache: _disk)
        ..addListener(_listen);
      await q.refresh();
      expect(q.value.data, 'old');
      await expectLater(old.logout(), throwsA(isA<Failure>()));
      expect(q.value.data, isNull);
      expect((await q.refresh()).error?.kind, FailureKind.cancelled);
      expect(store.rows, hasLength(1));
      final next = DataX(
        'https://example.test',
        scope: 'two',
        storage: store,
        transport: (_, _) async => Reply(404),
      );
      final second = next.query('/items', decode: _string, cache: _disk);
      final visible = <String?>[];
      second.addListener(() => visible.add(second.value.data));
      await second.refresh();
      expect(visible, isNot(contains('old')));
      await next.close();
    },
  );
}

class _FailedPurge extends MemoryCacheStore {
  @override
  Future<void> clear(String scope) async => throw Exception('failed');
}
