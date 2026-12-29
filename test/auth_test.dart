import 'dart:async';

import 'package:datax/datax.dart';
import 'package:flutter_test/flutter_test.dart';

String _string(Object? x) => x as String;
final _denied = Reply(401, '', {
  'WWW-Authenticate': 'Bearer error="invalid_token"',
});
Future<void> _tick() => Future<void>.delayed(Duration.zero);

class _Store implements CredentialStore {
  int saves = 0;
  Credentials? value;
  @override
  Future<Credentials?> read() async => value;
  @override
  Future<void> write(Credentials credentials) async {
    value = credentials;
    saves++;
  }

  @override
  Future<void> clear() async => value = null;
}

void main() {
  test('ten 401s and a delayed old 401 cause one credential renewal', () async {
    var renewals = 0;
    final store = _Store();
    final delayed = Completer<Reply>();
    final refresh = Completer<Credentials>();
    final session = AuthSession(
      const Credentials('v1'),
      store: store,
      renew: (_) {
        renewals++;
        return refresh.future;
      },
    );
    final api = DataX(
      'https://example.test',
      auth: session,
      scope: 'one',
      transport: (r, _) async {
        if (r.headers['authorization'] == 'Bearer v2') {
          return Reply(200, '"yes"');
        }
        if (r.uri.path == '/late') return delayed.future;
        return _denied;
      },
    );
    addTearDown(api.close);
    final lateResult = api.get('/late', decode: _string);
    final batch = Future.wait([
      for (var i = 0; i < 10; i++) api.get('/$i', decode: _string),
    ]);
    await _tick();
    expect(renewals, 1);
    refresh.complete(const Credentials('v2'));
    for (final result in await batch) {
      expect(result.data, 'yes');
    }
    delayed.complete(_denied);
    expect((await lateResult).data, 'yes');
    expect(renewals, 1);
    expect(store.saves, 1);
  });

  test(
    'logout closes scope before a shared refresh can store credentials',
    () async {
      final store = _Store();
      final events = <DataEvent>[];
      final refresh = Completer<Credentials>();
      final api = DataX(
        'https://example.test',
        scope: 'one',
        onEvent: events.add,
        auth: AuthSession(
          const Credentials('v1'),
          store: store,
          renew: (_) => refresh.future,
        ),
        transport: (_, _) async => _denied,
      );
      final calls = Future.wait([
        for (var i = 0; i < 10; i++) api.get('/$i', decode: _string),
      ]);
      await _tick();
      await api.logout();
      await api.logout();
      refresh.complete(const Credentials('v2'));
      await _tick();
      expect(store.saves, 0);
      expect(events.where((e) => e == DataEvent.signedOut), hasLength(1));
      for (final result in await calls) {
        expect(result.error?.kind, FailureKind.cancelled);
      }
      expect(
        (await api.get('/x', decode: _string)).error?.kind,
        FailureKind.cancelled,
      );
      expect(api.entryCount, 0);
    },
  );

  test('no replay on writes, a failed renewal, or a second denial', () async {
    var sends = 0, renewals = 0;
    final auth = AuthSession(
      const Credentials('a'),
      renew: (_) async {
        if (++renewals == 1) throw const Failure(FailureKind.network);
        return const Credentials('b');
      },
    );
    final api = DataX(
      'https://example.test',
      scope: 'one',
      auth: auth,
      transport: (_, _) async {
        sends++;
        return _denied;
      },
    );
    addTearDown(api.close);
    expect(
      (await api.post('/a', decode: _string)).error?.kind,
      FailureKind.unauthorized,
    );
    expect(renewals, 0);
    expect(
      (await api.get('/a', decode: _string)).error?.kind,
      FailureKind.network,
    );
    expect(sends, 2);
    expect(
      (await api.get('/a', decode: _string)).error?.kind,
      FailureKind.unauthorized,
    );
    expect(sends, 4);
    expect(renewals, 2);
    expect(
      () => DataX('http://example.test', scope: 'two', auth: auth),
      throwsArgumentError,
    );
    expect(
      () => api.query(
        '/a',
        decode: _string,
        cache: const CachePolicy.disk(schema: 'v1', maxAge: Duration(hours: 1)),
      ),
      throwsArgumentError,
    );
  });
}
