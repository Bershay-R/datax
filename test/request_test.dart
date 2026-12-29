import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:datax/datax.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_parser/http_parser.dart';

String _string(Object? x) => x is String ? x : throw const FormatException();

void main() {
  test('Retry-After seconds, HTTP dates and the shared deadline', () {
    fakeAsync((time) {
      for (final asDate in [true, false]) {
        final now = clock.now();
        final after = asDate
            ? formatHttpDate(now.add(const Duration(seconds: 3)))
            : '3';
        var calls = 0;
        final api = DataX(
          'https://example.test',
          transport: (_, _) async => ++calls == 1
              ? Reply(429, '', {'Retry-After': after})
              : Reply(200, '"read"'),
        );
        Result<String>? result;
        unawaited(api.get('/a', decode: _string).then((v) => result = v));
        time.elapse(const Duration(seconds: 2));
        expect(calls, 1);
        time.elapse(const Duration(seconds: 1));
        expect(result?.data, 'read');
        expect(calls, 2);
        unawaited(api.close());
        time.flushMicrotasks();
      }
      final start = clock.now();
      var calls = 0;
      final api = DataX(
        'https://example.test',
        transport: (_, _) async {
          calls++;
          await Future<void>.delayed(const Duration(seconds: 4));
          return Reply(503, '', {'retry-after': '20'});
        },
      );
      Result<String>? result;
      unawaited(api.get('/a', decode: _string).then((v) => result = v));
      time.elapse(const Duration(seconds: 4));
      expect(result?.error?.retryAt, start.add(const Duration(seconds: 24)));
      expect(calls, 1);
      unawaited(api.close());
    }, initialTime: DateTime.utc(2026, 12, 28));
  });

  test(
    'one total timeout cancels a transport even if its future never completes',
    () {
      fakeAsync((time) {
        late Cancellation cancel;
        final api = DataX(
          'https://example.test',
          transport: (_, token) {
            cancel = token;
            return Completer<Reply>().future;
          },
        );
        Result<String>? result;
        unawaited(api.get('/a', decode: _string).then((v) => result = v));
        time.elapse(const Duration(seconds: 15));
        expect(result?.error?.kind, FailureKind.timeout);
        expect(cancel.isCancelled, isTrue);
        expect(time.nonPeriodicTimerCount, 0);
        unawaited(api.close());
      });
    },
  );

  test(
    'classifies HTTP failures with no unsafe payloads or default 500 retry',
    () async {
      var calls = 0;
      final api = DataX(
        'https://example.test',
        transport: (r, _) async {
          calls++;
          return Reply(
            int.parse(r.uri.pathSegments.last),
            '{"status":200,"detail":"secret"}',
            {'X-Request-ID': 'r-1'},
          );
        },
      );
      addTearDown(api.close);
      const kinds = {
        400: FailureKind.validation,
        401: FailureKind.unauthorized,
        403: FailureKind.forbidden,
        404: FailureKind.missing,
        409: FailureKind.conflict,
        412: FailureKind.precondition,
        422: FailureKind.validation,
        429: FailureKind.rateLimited,
        500: FailureKind.status,
      };
      for (final e in kinds.entries) {
        final f = (await api.get('/${e.key}', decode: _string)).error!;
        expect(f.kind, e.value);
        expect(f.status, e.key);
        expect(f.requestId, 'r-1');
        expect(f.toString(), isNot(contains('secret')));
      }
      expect(calls, kinds.length);
    },
  );

  test(
    '204 requires explicit noContent, invalid rows fail the whole list',
    () async {
      final api = DataX(
        'https://example.test',
        transport: (r, _) async => switch (r.uri.path) {
          '/bad' => Reply(200, '["good",7]'),
          '/json' => Reply(200, '{'),
          '/empty' => Reply(200, '[]'),
          _ => Reply(204),
        },
      );
      addTearDown(api.close);
      expect((await api.delete('/a', decode: noContent)).data, NoContent.done);
      expect(
        (await api.get('/a', decode: _string)).error?.kind,
        FailureKind.invalid,
      );
      for (final path in ['/bad', '/json']) {
        expect(
          (await api.get(path, decode: listOf(_string))).error?.kind,
          FailureKind.invalid,
        );
      }
      expect((await api.get('/empty', decode: listOf(_string))).data, isEmpty);
    },
  );

  test(
    'writes do not replay, pending and ambiguous results do not invalidate',
    () async {
      final events = <DataEvent>[];
      var calls = 0;
      final api = DataX(
        'https://example.test',
        onEvent: events.add,
        transport: (r, _) async {
          calls++;
          return switch (r.method) {
            'POST' => throw const Failure(FailureKind.timeout),
            'PATCH' => Reply(202),
            'PUT' => Reply(422, '{"field":"name","message":"untrusted"}'),
            _ => Reply(204),
          };
        },
      );
      addTearDown(api.close);
      final list = api.query('/list', decode: _string);
      final command = Command(
        () => api.post('/list', decode: _string, invalidates: [list]),
      );
      addTearDown(command.dispose);
      final first = command.run();
      expect(command.run(), same(first));
      expect(command.value.busy, isTrue);
      expect((await first).error?.kind, FailureKind.unknownOutcome);
      expect(command.value.busy, isFalse);
      expect(
        await api.patch('/list', decode: _string, invalidates: [list]),
        isA<Pending<String>>(),
      );
      final validation = await api.put(
        '/list',
        decode: _string,
        validation: (json) => switch (json) {
          {'field': 'name'} => {'name': 'tooShort'},
          _ => {},
        },
      );
      expect(validation.error?.fields, {'name': 'tooShort'});
      expect(calls, 3);
      expect(events, isNot(contains(DataEvent.invalidated)));
      await api.delete('/list', decode: noContent, invalidates: [list]);
      expect(events.where((e) => e == DataEvent.invalidated), hasLength(1));
    },
  );

  test(
    'real Dio sends JSON to a loopback server and refuses HTTP redirects',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final calls = <String>[];
      server.listen((request) async {
        calls.add(request.method);
        if (request.uri.path == '/redirect') {
          request.response.statusCode = 302;
          request.response.headers.set('Location', '/projects');
        } else {
          if (request.method == 'POST') {
            expect(
              await const SystemEncoding().decoder.bind(request).join(),
              '{"name":"Inbox"}',
            );
            request.response.statusCode = 201;
          }
          request.response.write('"Inbox"');
        }
        await request.response.close();
      });
      final api = DataX('http://127.0.0.1:${server.port}');
      addTearDown(api.close);
      expect((await api.get('/projects', decode: _string)).data, 'Inbox');
      expect(
        (await api.post(
          '/projects',
          body: {'name': 'Inbox'},
          decode: _string,
        )).data,
        'Inbox',
      );
      expect((await api.get('/redirect', decode: _string)).error?.status, 302);
      expect(calls, ['GET', 'POST', 'GET']);
    },
  );
}
