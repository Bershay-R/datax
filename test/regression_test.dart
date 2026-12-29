import 'package:datax/datax.dart';
import 'package:flutter_test/flutter_test.dart';

String _text(Object? value) =>
    value is String ? value : throw const FormatException();
void _listen() {}

void main() {
  test('confirmed write invalidates even if response format changed', () async {
    var reads = 0;
    final api = DataX(
      'https://test.example',
      transport: (request, _) async => request.method == 'GET'
          ? Reply(200, '"${++reads}"')
          : Reply(201, 'broken'),
    );
    addTearDown(api.close);
    final list = api.query('/projects', decode: _text);
    await list.refresh();
    final result = await api.post(
      '/projects',
      decode: _text,
      invalidates: [list],
    );
    expect(result.error?.kind, FailureKind.invalid);
    expect(list.value.data, isNull);
  });

  test(
    'foreign invalidation cannot hide behind a matching local key',
    () async {
      final api = DataX(
        'https://test.example',
        transport: (_, _) async => Reply(204),
      );
      final other = DataX('https://test.example');
      addTearDown(api.close);
      addTearDown(other.close);
      await expectLater(
        api.delete(
          '/a',
          decode: noContent,
          invalidates: [
            other.query('/a', decode: _text),
            api.query('/a', decode: _text),
          ],
        ),
        throwsArgumentError,
      );
    },
  );

  test('an old disk shape with a cast failure falls back to HTTP', () async {
    final store = MemoryCacheStore();
    const cache = CachePolicy.disk(schema: 'v1', maxAge: Duration(hours: 1));
    final first = DataX(
      'https://test.example',
      storage: store,
      transport: (_, _) async => Reply(200, '42'),
    );
    await first.query('/a', decode: (v) => v as int, cache: cache).refresh();
    await first.close();
    final api = DataX(
      'https://test.example',
      storage: store,
      transport: (_, _) async => Reply(200, '"current"'),
    );
    addTearDown(api.close);
    final q = api.query('/a', decode: (v) => v as String, cache: cache);
    expect((await q.refresh()).data, 'current');
    expect(store.rows.length, 1);
  });

  test('retry policy cannot drift after query creation', () async {
    final statuses = <int>{};
    var requests = 0;
    final api = DataX(
      'https://test.example',
      transport: (_, _) async {
        requests++;
        return Reply(503);
      },
    );
    addTearDown(api.close);
    final q = api.query(
      '/a',
      decode: _text,
      policy: RequestPolicy(retryStatuses: statuses, retryDelay: Duration.zero),
    );
    statuses.add(503);
    await q.refresh();
    expect(requests, 1);
  });

  test('active entries are excluded from idle eviction', () async {
    final api = DataX(
      'https://test.example',
      maxIdleEntries: 1,
      refreshOnResume: false,
      transport: (req, signal) async => Reply(200, '"abc"'),
    );
    addTearDown(api.close);
    final q = api.query('/a', decode: _text)..addListener(_listen);
    await q.refresh();
    await api.get('/b', decode: _text);
    q.removeListener(_listen);
    expect(api.entryCount, 1);
    expect(q.value.data, 'abc');
    await api.get('/c', decode: _text);
    expect(q.value.data, isNull);
  });
}
