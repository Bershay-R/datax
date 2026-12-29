import 'dart:async';

import 'package:datax/datax.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

String _string(Object? value) =>
    value is String ? value : throw const FormatException();
Future<void> _tick() => Future<void>.delayed(Duration.zero);
void _listen() {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a repository query keeps permitted data, clears the error and surfaces bugs',
    () async {
      var calls = 0;
      final query = Query(
        () async => switch (++calls) {
          2 => throw const Failure(FailureKind.timeout),
          4 => throw StateError('programmer error'),
          _ => 'Inbox',
        },
      );
      addTearDown(query.dispose);
      expect(calls, 0);
      await query.refresh();
      await query.refresh();
      expect(query.state.value.data, 'Inbox');
      expect(query.value.busy, isFalse);
      expect(query.value.error?.kind, FailureKind.timeout);
      await query.refresh();
      expect(query.value.error, isNull);
      await expectLater(query.refresh(), throwsStateError);
      expect(query.value.error?.kind, FailureKind.unexpected);
    },
  );

  test(
    'two declarations and a reentrant refresh share work, release independently',
    () async {
      final gate = Completer<Reply>();
      var calls = 0, notifications = 0;
      final api = DataX(
        'https://example.test',
        transport: (_, cancel) {
          calls++;
          return gate.future;
        },
      );
      addTearDown(api.close);
      final first = api.query('/list', decode: _string);
      final second = api.query('/list', decode: _string);
      expect(api.entryCount, 0);
      Future<Result<String>>? joined;
      first.addListener(() {
        notifications++;
        if (first.value.busy) joined ??= first.refresh();
      });
      second.addListener(_listen);
      await _tick();
      expect(calls, 1);
      first.dispose();
      expect((await joined!).error?.kind, FailureKind.cancelled);
      gate.complete(Reply(200, '"OK"'));
      await _tick();
      expect(second.value.data, 'OK');
      expect(notifications, 1);
      second.removeListener(_listen);
      second.addListener(_listen);
      await _tick();
      expect(calls, 1);
      second.dispose();
      expect(api.observedCount, 0);
    },
  );

  test('cancelling one waiter keeps the shared transport alive', () async {
    final gate = Completer<Reply>();
    late Cancellation physical;
    final api = DataX(
      'https://example.test',
      transport: (_, token) {
        physical = token;
        return gate.future;
      },
    );
    addTearDown(api.close);
    final cancel = Cancellation();
    final first = api.get('/one', decode: _string, cancel: cancel);
    final second = api.get('/one', decode: _string);
    cancel.cancel();
    expect((await first).error?.kind, FailureKind.cancelled);
    expect(physical.isCancelled, isFalse);
    gate.complete(Reply(200, '"yes"'));
    expect((await second).data, 'yes');
  });

  test(
    'a confirmed mutation supersedes a pre-save GET even if it finishes last',
    () async {
      final stale = Completer<Reply>();
      var calls = 0;
      final api = DataX(
        'https://example.test',
        transport: (req, cancel) async {
          if (req.method == 'POST') return Reply(201, '"saved"');
          return ++calls == 1 ? stale.future : Reply(200, '"current"');
        },
      );
      addTearDown(api.close);
      final q = api.query('/list', decode: _string)..addListener(_listen);
      final earlier = q.refresh();
      final result = await api.post(
        '/list',
        decode: _string,
        invalidates: [q, q],
      );
      expect(result.data, 'saved');
      expect((await earlier).error?.kind, FailureKind.cancelled);
      await _tick();
      stale.complete(Reply(200, '"stale"'));
      await _tick();
      expect(calls, 2);
      expect(q.value.data, 'current');
    },
  );

  test('keys preserve repeated values and normalize header names', () async {
    final requests = <Request>[];
    final api = DataX(
      'https://example.test',
      locale: 'en',
      transport: (req, _) async {
        requests.add(req);
        return Reply(200, '"list"');
      },
    );
    addTearDown(api.close);
    await Future.wait([
      api.get(
        '/a',
        params: {
          'q': ['a', 'b'],
        },
        headers: {'X-Lang': '1'},
        decode: _string,
      ),
      api.get('/a?q=a&q=b', headers: {'x-lang': '1'}, decode: _string),
      api.get('/a?q=b&q=a', headers: {'x-lang': '1'}, decode: _string),
      api.get('/a?q=a&q=b', headers: {'x-lang': '2'}, decode: _string),
    ]);
    expect(requests, hasLength(3));
    expect(requests.first.headers['accept-language'], 'en');
    expect(
      () => api.query('//evil.test/a', decode: _string),
      throwsArgumentError,
    );
    expect(
      () => api.query('/a', decode: _string, headers: {'Authorization': 'x'}),
      throwsArgumentError,
    );
  });

  test(
    'refresh failures are reported once and forbidden data is removed',
    () async {
      final errors = <Failure>[];
      var calls = 0;
      final api = DataX(
        'https://example.test',
        onFailure: errors.add,
        policy: const RequestPolicy(retryDelay: Duration.zero),
        transport: (_, _) async => switch (++calls) {
          1 => Reply(200, '"safe"'),
          2 || 3 => throw const Failure(FailureKind.network),
          _ => Reply(403),
        },
      );
      addTearDown(api.close);
      final q = api.query('/list', decode: _string)..addListener(_listen);
      await q.refresh();
      await q.refresh();
      expect(errors, hasLength(1));
      expect(q.value.data, 'safe');
      await q.refresh();
      expect(q.value.data, isNull);
      expect(q.value.error?.kind, FailureKind.forbidden);
      expect(errors, hasLength(2));
    },
  );

  test('50 navigation cycles stay within idle count, byte and time limits', () {
    fakeAsync((time) {
      final api = DataX(
        'https://example.test',
        maxIdleEntries: 4,
        maxIdleBytes: 9,
        refreshOnResume: false,
        transport: (_, _) async => Reply(200, '"ok"'),
      );
      for (var i = 0; i < 50; i++) {
        final q = api.query('/$i', decode: _string)..addListener(_listen);
        time.flushMicrotasks();
        q.removeListener(_listen);
      }
      expect(api.observedCount, 0);
      expect(api.entryCount, 2);
      time.elapse(const Duration(minutes: 5));
      expect(api.entryCount, 0);
      unawaited(api.close());
      time.flushMicrotasks();
      expect(time.nonPeriodicTimerCount, 0);
    });
  });

  test('reconnect hints only revalidate observed stale reads and coalesce', () {
    fakeAsync((time) {
      final hints = StreamController<void>.broadcast(sync: true);
      var count = 0;
      final api = DataX(
        'https://example.test',
        reconnect: hints.stream,
        refreshOnResume: false,
        transport: (_, _) async => Reply(200, '"${++count}"'),
      );
      final q = api.query('/a', decode: _string)..addListener(_listen);
      time.flushMicrotasks();
      hints.add(null);
      time.flushMicrotasks();
      expect(count, 1);
      time.elapse(const Duration(seconds: 31));
      hints.add(null);
      hints.add(null);
      time.flushMicrotasks();
      expect(count, 2);
      q.dispose();
      time.elapse(const Duration(seconds: 31));
      hints.add(null);
      time.flushMicrotasks();
      expect(count, 2);
      unawaited(api.close());
      unawaited(hints.close());
      time.flushMicrotasks();
    });
  });

  test('release during backoff cancels the timer and suppresses reports', () {
    fakeAsync((time) {
      var calls = 0;
      final api = DataX(
        'https://example.test',
        refreshOnResume: false,
        transport: (_, _) async {
          calls++;
          return Reply(503);
        },
        onFailure: (_) => fail('cancelled'),
      );
      final q = api.query('/a', decode: _string)..addListener(_listen);
      time.flushMicrotasks();
      q.dispose();
      time.elapse(const Duration(seconds: 20));
      expect(calls, 1);
      expect(time.nonPeriodicTimerCount, 0);
      unawaited(api.close());
    });
  });
}
