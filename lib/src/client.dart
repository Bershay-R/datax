import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http_parser/http_parser.dart';

import 'result.dart';
import 'transport.dart';

part 'auth.dart';
part 'cache.dart';
part 'query.dart';
part 'request.dart';

/// Options shared by read retries and authentication replay.
final class RequestPolicy {
  /// By default one retry is allowed within a 15 second total budget.
  const RequestPolicy({
    this.timeout = const Duration(seconds: 15),
    this.retry = true,
    this.retryDelay,
    this.retryStatuses = const {408, 502, 503, 504},
  });

  /// Deadline including transport, authentication and backoff.
  final Duration timeout;

  /// Enables one extra GET attempt, including authentication replay.
  final bool retry;

  /// Override random 250–750 ms jitter. Server minimums still apply.
  final Duration? retryDelay;

  /// HTTP errors eligible for a retry. 429 requires Retry-After.
  final Set<int> retryStatuses;
}

/// A sanitized event for observing automatic recovery without logging URLs.
enum DataEvent {
  /// A physical request started.
  request,

  /// A second GET was scheduled.
  retry,

  /// A credential renewal started.
  renewing,

  /// A snapshot was restored from persistent storage.
  restored,

  /// A query was invalidated.
  invalidated,

  /// A write was confirmed.
  saved,

  /// A session ended and the application may present sign-in.
  signedOut,
}

/// One REST origin and session. Keep the instance outside build and close it
/// when its owner is disposed. Use a new instance after changing accounts.
final class DataX {
  /// Creates a client. A custom [transport] remains owned by the caller.
  /// [reconnect] is a hint stream. Each event checks observed, stale queries.
  DataX(
    String origin, {
    Transport? transport,
    this.scope = 'public',
    this.tenant = '',
    this.locale = '',
    this.storage,
    this.auth,
    this.policy = const RequestPolicy(),
    this.validation,
    this.onFailure,
    this.onEvent,
    this.maxIdleEntries = 50,
    this.maxIdleBytes = 4 * 1024 * 1024,
    Stream<void>? reconnect,
    this.refreshOnResume = true,
  }) : _origin = Uri.parse(origin) {
    if (!['http', 'https'].contains(_origin.scheme) ||
        _origin.host.isEmpty ||
        _origin.userInfo.isNotEmpty ||
        _origin.hasQuery ||
        _origin.hasFragment ||
        (_origin.path.isNotEmpty && _origin.path != '/')) {
      throw ArgumentError(
        'Provide an HTTP(S) origin without path, credentials, query or fragment.',
      );
    }
    if (auth != null &&
        (_origin.scheme != 'https' || scope.isEmpty || scope == 'public')) {
      throw ArgumentError(
        'Authentication requires HTTPS and a distinct session scope.',
      );
    }
    if (maxIdleEntries < 0 || maxIdleBytes < 0) {
      throw ArgumentError('Invalid cache limit');
    }
    if (auth?._bound == true) {
      throw ArgumentError('Create a separate AuthSession for each client.');
    }
    auth?._bound = true;
    _send = transport ?? (_dio = DioTransport()).send;
    _hints = reconnect?.listen((_) => revalidate());
  }

  final Uri _origin;
  final _entries = <_Key, _Entry<Object>>{};
  final _idle = <_Key, _Entry<Object>>{};
  int _idleBytes = 0;
  final _writes = <_Run>{};
  final _disk = _Serial();
  late final Transport _send;
  DioTransport? _dio;
  StreamSubscription<void>? _hints;
  AppLifecycleListener? _lifecycle;
  bool _closed = false;
  Future<void>? _closing;
  Future<void>? _logout;

  /// Stable namespace for public data or unique opaque login identifier.
  final String scope;

  /// Tenant dimension of a representation. Configure actual routing in the URL.
  final String tenant;

  /// Optional Accept-Language header.
  final String locale;

  /// Optional store for explicitly allowed public snapshots.
  final CacheStore? storage;

  /// Optional bearer session.
  final AuthSession? auth;

  /// Default retry and deadline configuration.
  final RequestPolicy policy;

  /// Client-wide field validation decoder.
  final ValidationDecoder? validation;

  /// Called once after recovery ends. Cancellation is silent.
  final ValueChanged<Failure>? onFailure;

  /// Observes automatic operations. Do not throw from the callback.
  final ValueChanged<DataEvent>? onEvent;

  /// Maximum retained registry entries without observers or waiters.
  final int maxIdleEntries;

  /// Maximum combined serialized body bytes of idle entries.
  final int maxIdleBytes;

  /// Revalidate observed stale queries when the app resumes.
  final bool refreshOnResume;

  /// Whether this client rejects new work.
  bool get isClosed => _closed;

  /// Number of live and retained query entries, useful for diagnostics.
  int get entryCount => _entries.length;

  /// Number of entries with at least one listener.
  int get observedCount =>
      _entries.values.where((entry) => entry.observed).length;

  Uri _uri(String path, Map<String, dynamic>? params) {
    if (!path.startsWith('/') || path.startsWith('//') || path.contains('\\')) {
      throw ArgumentError(
        'Use an origin-relative path beginning with a single slash.',
      );
    }
    final uri = _origin.resolve(path);
    if (uri.origin != _origin.origin ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty) {
      throw ArgumentError(
        'Endpoint must belong to this origin and omit fragments.',
      );
    }
    if (params == null || params.isEmpty) return uri;
    if (uri.hasQuery) {
      throw ArgumentError('Supply parameters in the path or params, not both.');
    }
    return uri.replace(
      queryParameters: {
        for (final e in params.entries)
          e.key: e.value is Iterable
              ? (e.value as Iterable).map((v) => v.toString()).toList()
              : e.value?.toString(),
      },
    );
  }

  Map<String, String> _headers(Map<String, String> headers) {
    final result = <String, String>{
      if (locale.isNotEmpty) 'accept-language': locale,
    };
    for (final h in headers.entries) {
      final name = h.key.toLowerCase();
      if (const {
        'cookie',
        'authorization',
        'proxy-authorization',
        'host',
        'if-none-match',
        'x-api-key',
        'range',
      }.contains(name)) {
        throw ArgumentError(
          'Credentials and transport headers must not be representation keys.',
        );
      }
      result[name] = h.value;
    }
    return Map.unmodifiable(
      Map.fromEntries(
        result.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
      ),
    );
  }

  /// Declares a lazy GET. Use stable decoder functions and non-secret
  /// representation [headers]. Ordered repeated [params] can be lists.
  Query<T> query<T extends Object>(
    String path, {
    required Decoder<T> decode,
    Map<String, dynamic>? params,
    Map<String, String> headers = const {},
    CachePolicy cache = const CachePolicy(),
    RequestPolicy? policy,
  }) {
    final uri = _uri(path, params);
    final representation = _headers(headers);
    if (cache.schema != null &&
        (auth != null ||
            storage == null ||
            cache.schema!.isEmpty ||
            cache.maxAge! <= Duration.zero)) {
      throw ArgumentError(
        'Disk caching requires a public client, store, schema and positive maxAge.',
      );
    }
    final supplied = policy ?? this.policy;
    // Keep the policy consistent with its serialized key even if a caller
    // later changes the source set.
    final rules = RequestPolicy(
      timeout: supplied.timeout,
      retry: supplied.retry,
      retryDelay: supplied.retryDelay,
      retryStatuses: Set.unmodifiable(supplied.retryStatuses),
    );
    final id = jsonEncode([
      1,
      scope,
      tenant,
      'GET',
      uri.toString(),
      representation,
      cache.schema,
      cache.freshness.inMicroseconds,
      cache.retention.inMicroseconds,
      cache.maxAge?.inMicroseconds,
      rules.timeout.inMicroseconds,
      rules.retry,
      rules.retryDelay?.inMicroseconds,
      rules.retryStatuses.toList()..sort(),
    ]);
    final key = (id, T, decoderIdentity(decode));
    return Query<T>._(
      this,
      key,
      () => _Entry<T>(
        this,
        key,
        cache,
        decode,
        (run, old) async {
          final response = await _request(
            run,
            'GET',
            uri,
            headers: representation,
            etag: old?.etag,
          );
          if (response.status == 304 && old != null && old.etag != null) {
            return _Snapshot<T>(
              old.data,
              old.body,
              clock.now(),
              cache,
              {
                ...({...old.headers}
                  ..remove('age')
                  ..remove('date')),
                ...response.headers,
                if (!old.persist) 'set-cookie': '',
              },
              representation,
              knownBytes: old.bytes,
            );
          }
          final data = _decode(response.body, decode);
          return _Snapshot<T>(
            data,
            response.body,
            clock.now(),
            cache,
            response.headers,
            representation,
          );
        },
        rules,
        representation,
      ),
    );
  }

  /// Fetches once, joining a matching in-flight query. Bypasses freshness.
  Future<Result<T>> get<T extends Object>(
    String path, {
    required Decoder<T> decode,
    Map<String, dynamic>? params,
    Map<String, String> headers = const {},
    RequestPolicy? policy,
    Cancellation? cancel,
  }) => query(
    path,
    decode: decode,
    params: params,
    headers: headers,
    policy: policy,
  ).refresh(cancel: cancel);

  /// Creates a resource. Successful completion invalidates the provided queries.
  Future<Result<T>> post<T extends Object>(
    String path, {
    Object? body,
    required Decoder<T> decode,
    Iterable<Query<Object>> invalidates = const [],
    ValidationDecoder? validation,
    Map<String, String> headers = const {},
    Cancellation? cancel,
    RequestPolicy? policy,
  }) => _write(
    'POST',
    path,
    body,
    decode,
    invalidates,
    validation,
    headers,
    cancel,
    policy,
  );

  /// Partially updates a resource. Use If-Match in [headers] for revision checks.
  Future<Result<T>> patch<T extends Object>(
    String path, {
    Object? body,
    required Decoder<T> decode,
    Iterable<Query<Object>> invalidates = const [],
    ValidationDecoder? validation,
    Map<String, String> headers = const {},
    Cancellation? cancel,
    RequestPolicy? policy,
  }) => _write(
    'PATCH',
    path,
    body,
    decode,
    invalidates,
    validation,
    headers,
    cancel,
    policy,
  );

  /// Replaces a resource once, without automatic replay.
  Future<Result<T>> put<T extends Object>(
    String path, {
    Object? body,
    required Decoder<T> decode,
    Iterable<Query<Object>> invalidates = const [],
    ValidationDecoder? validation,
    Map<String, String> headers = const {},
    Cancellation? cancel,
    RequestPolicy? policy,
  }) => _write(
    'PUT',
    path,
    body,
    decode,
    invalidates,
    validation,
    headers,
    cancel,
    policy,
  );

  /// Deletes a resource. Pass [noContent] for a 204 response.
  Future<Result<T>> delete<T extends Object>(
    String path, {
    required Decoder<T> decode,
    Iterable<Query<Object>> invalidates = const [],
    ValidationDecoder? validation,
    Map<String, String> headers = const {},
    Cancellation? cancel,
    RequestPolicy? policy,
  }) => _write(
    'DELETE',
    path,
    null,
    decode,
    invalidates,
    validation,
    headers,
    cancel,
    policy,
  );

  Future<Result<T>> _write<T extends Object>(
    String method,
    String path,
    Object? body,
    Decoder<T> decode,
    Iterable<Query<Object>> invalidates,
    ValidationDecoder? validation,
    Map<String, String> headers,
    Cancellation? cancel,
    RequestPolicy? policy,
  ) async {
    if (_closed || cancel?.isCancelled == true) return Err<T>(_cancelled);
    final targets = <_Key, Query<Object>>{};
    for (final q in invalidates) {
      if (q._owner != this) {
        throw ArgumentError('Invalidation must target this session.');
      }
      targets[q._key] = q;
    }
    final run = _Run(policy ?? this.policy);
    _writes.add(run);
    final detach = cancel?.onCancel(run.cancel);
    try {
      final response = await run.wait(
        _request(
          run,
          method,
          _uri(path, null),
          headers: _headers(headers),
          body: body,
          validation: validation,
        ),
      );
      run.check();
      if (response.status == 202) {
        return Pending<T>(requestId: response.requestId);
      }
      // A final 2xx can change server state even if the response schema changed.
      for (final q in targets.values) {
        // The submitting widget may have been removed while the POST ran.
        // Other handles for the same key still need invalidation.
        if (!_closed) q._obtain().invalidate();
      }
      final value = _decode(response.body, decode);
      onEvent?.call(DataEvent.saved);
      return Ok(value);
    } on Failure catch (error) {
      final failure = switch (error.kind) {
        FailureKind.timeout ||
        FailureKind.network => const Failure(FailureKind.unknownOutcome),
        _ => error,
      };
      if (failure.kind != FailureKind.cancelled) onFailure?.call(failure);
      return Err(failure);
    } finally {
      detach?.call();
      run.finish();
      _writes.remove(run);
    }
  }

  void _observe() {
    if (refreshOnResume && _lifecycle == null) {
      _lifecycle = AppLifecycleListener(onResume: revalidate);
    }
  }

  /// Triggers a single check per observed stale query, e.g. after reconnect.
  void revalidate() {
    if (_closed) return;
    for (final entry in _entries.values.toList()) {
      if (entry.shouldRevalidate) entry.start();
    }
  }

  void _removeIdle(_Key key) {
    _idleBytes -= _idle.remove(key)?.bytes ?? 0;
  }

  void _retain(_Entry<Object> entry) {
    if (_closed || _entries[entry.key] != entry) return;
    if (!entry.reusable || entry.cache.retention <= Duration.zero) {
      _evict(entry);
      return;
    }
    _idle[entry.key] = entry;
    _idleBytes += entry.bytes;
    entry.eviction = Timer(entry.cache.retention, () => _evict(entry));
    while (_idle.length > maxIdleEntries || _idleBytes > maxIdleBytes) {
      _evict(_idle.values.first);
    }
  }

  void _evict(_Entry<Object> entry) {
    if (_entries[entry.key] != entry) return;
    _entries.remove(entry.key);
    _removeIdle(entry.key);
    entry.close();
  }

  /// Cancels pending work, drops all memory and waits for queued disk writes.
  /// Persistent data and credentials are preserved across an ordinary close.
  Future<void> close() {
    if (_closed) return _closing ?? Future.value();
    _closed = true;
    _lifecycle?.dispose();
    auth?._closed = true;
    for (final run in _writes.toList()) {
      run.cancel();
    }
    for (final entry in _entries.values.toList()) {
      _evict(entry);
    }
    _dio?.close();
    return _closing = Future.wait<void>([
      if (_hints != null) _hints!.cancel(),
      _disk.done,
      if (auth != null) auth!._serial.done,
    ]);
  }

  /// Closes immediately, then erases this namespace and credentials. A failed
  /// purge is reported. Always allocate a fresh scope for the next login.
  Future<void> logout() => _logout ??= _signOut();

  Future<void> _signOut() async {
    await close();
    onEvent?.call(DataEvent.signedOut);
    try {
      await Future.wait<void>([
        if (storage != null) storage!.clear(scope),
        if (auth != null) auth!._clear(),
      ]);
    } on Exception {
      onFailure?.call(const Failure(FailureKind.storage));
      throw const Failure(FailureKind.storage);
    }
  }
}
