part of 'client.dart';

typedef _Key = (String, Type, Function);
typedef _Loader<T extends Object> =
    Future<_Snapshot<T>> Function(_Run run, _Snapshot<T>? previous);

/// One immutable observation. A refresh failure can coexist with usable data.
final class QueryState<T extends Object> {
  /// Creates an idle or populated observation.
  const QueryState({
    this.data,
    this.busy = false,
    this.error,
    this.warning,
    this.updatedAt,
  });

  /// Latest permitted value, including an empty collection.
  final T? data;

  /// True during first load, refresh and retry backoff.
  final bool busy;

  /// Final read failure after recovery.
  final Failure? error;

  /// A non-blocking storage problem.
  final Failure? warning;

  /// Last successful fetch or revalidation, adjusted for server age.
  final DateTime? updatedAt;

  /// Age at the time of reading.
  Duration? get age =>
      updatedAt == null ? null : clock.now().difference(updatedAt!);

  /// Whether usable data is still displayed during a read.
  bool get refreshing => busy && data != null;
}

/// A lazy [ValueListenable]. The first listener starts the read. Releasing the
/// last cancels unneeded work. Multiple handles from one [DataX] can share it.
final class Query<T extends Object> extends ChangeNotifier
    implements ValueListenable<QueryState<T>> {
  /// Wraps an existing repository method. Let the repository own retry policy.
  /// Throw [Failure] for expected problems. Dispose this standalone handle.
  factory Query(
    Future<T> Function() load, {
    Duration timeout = const Duration(seconds: 15),
    Duration freshness = const Duration(seconds: 30),
  }) {
    final cache = CachePolicy(freshness: freshness);
    final key = ('local', T, load as Function);
    return Query._(
      null,
      key,
      () => _Entry<T>(
        null,
        key,
        cache,
        null,
        (run, previous) async =>
            _Snapshot(await load(), '', clock.now(), cache, {}, {}),
        RequestPolicy(timeout: timeout, retry: false),
        const {},
      ),
    );
  }

  Query._(this._owner, this._key, this._create);
  final DataX? _owner;
  final _Key _key;
  final _Entry<T> Function() _create;
  final _waiters = <Cancellation>{};
  _Entry<T>? _local;
  bool _disposed = false;

  bool get _closed => _disposed || _owner?._closed == true;
  _Entry<T>? get _current =>
      _owner == null ? _local : _owner._entries[_key] as _Entry<T>?;
  _Entry<T> _obtain() {
    final owner = _owner;
    if (owner == null) return _local ??= _create();
    return owner._entries.putIfAbsent(_key, _create) as _Entry<T>;
  }

  /// Read-only observable state. The query itself is also listenable.
  ValueListenable<QueryState<T>> get state => this;
  @override
  QueryState<T> get value =>
      _closed ? QueryState<T>() : _current?.visible ?? QueryState<T>();

  @override
  void addListener(VoidCallback listener) {
    final first = !hasListeners;
    super.addListener(listener);
    if (first && !_closed) _obtain().attach(notifyListeners);
  }

  @override
  void removeListener(VoidCallback listener) {
    final listening = hasListeners;
    super.removeListener(listener);
    if (listening && !hasListeners) _current?.detach(notifyListeners);
  }

  /// Observes only changes to a projection, such as a list length. The
  /// returned listenable subscribes lazily and compares results using ==.
  ValueListenable<R> select<R>(R Function(QueryState<T> state) project) =>
      _Selection(this, project);

  /// Forces a read or joins one in flight. [cancel] affects this waiter only.
  Future<Result<T>> refresh({Cancellation? cancel}) async {
    if (_closed || cancel?.isCancelled == true) return Err<T>(_cancelled);
    final waiter = Cancellation();
    _waiters.add(waiter);
    final detach = cancel?.onCancel(waiter.cancel);
    try {
      return await _obtain().join(waiter);
    } finally {
      detach?.call();
      _waiters.remove(waiter);
    }
  }

  /// Rejects any earlier completion and refreshes observed data once.
  /// Inactive entries and the saved representation are discarded.
  void invalidate() {
    if (_closed) return;
    final entry = _current ?? _obtain();
    entry.invalidate();
  }

  @override
  void dispose() {
    if (_disposed) return;
    if (hasListeners) _current?.detach(notifyListeners);
    _disposed = true;
    for (final waiter in _waiters.toList()) {
      waiter.cancel();
    }
    _local?.close();
    super.dispose();
  }
}

final class _Selection<T extends Object, R> extends ChangeNotifier
    implements ValueListenable<R> {
  _Selection(this.query, this.project);
  final Query<T> query;
  final R Function(QueryState<T>) project;
  late R _previous;

  @override
  R get value => project(query.value);

  void _update() {
    final next = value;
    if (next == _previous) return;
    _previous = next;
    notifyListeners();
  }

  @override
  void addListener(VoidCallback listener) {
    if (!hasListeners) {
      _previous = value;
      query.addListener(_update);
    }
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) query.removeListener(_update);
  }
}

final class _Entry<T extends Object> extends ChangeNotifier {
  _Entry(
    this.owner,
    this.key,
    this.cache,
    this.decode,
    this.loader,
    this.rules,
    this.representation,
  );
  final DataX? owner;
  final _Key key;
  final CachePolicy cache;
  final Decoder<T>? decode;
  final _Loader<T> loader;
  final RequestPolicy rules;
  final Map<String, String> representation;
  _Snapshot<T>? _snapshot;
  QueryState<T> _state = QueryState<T>();
  _Run? _run;
  Future<Result<T>>? _shared;
  Timer? eviction;
  Timer? _expiry;
  bool _closed = false;
  bool _checkedDisk = false;
  int _waiters = 0;
  Failure? _warning;
  int get bytes => _snapshot?.bytes ?? 0;
  bool get observed => hasListeners;
  bool get reusable => _snapshot?.reusable == true;
  bool get fresh =>
      !_invalidated && _state.error == null && _snapshot?.fresh == true;
  bool _invalidated = false;

  bool get shouldRevalidate {
    if (fresh || !observed) return false;
    final failure = _state.error;
    if (failure == null) return true;
    final after = failure.retryAt;
    if (after != null && clock.now().isBefore(after)) return false;
    return failure.isTransient &&
        (failure.kind != FailureKind.rateLimited || after != null);
  }

  bool get _idle => !observed && _waiters == 0;
  bool get _persistent => cache.schema != null;
  bool _current(_Run run) => !_closed && identical(run, _run);
  QueryState<T> get visible {
    if (_idle && owner != null && !fresh && _snapshot?.offline != true) {
      return QueryState<T>();
    }
    return _state;
  }

  void _publish({_Snapshot<T>? snapshot, bool busy = false, Failure? error}) {
    if (_closed) return;
    _state = QueryState<T>(
      data: snapshot?.data,
      updatedAt: snapshot?.updated,
      busy: busy,
      error: error,
      warning: _warning,
    );
    notifyListeners();
  }

  void _activate() {
    eviction?.cancel();
    owner?._idle.remove(key);
    if (_idle && owner != null && !fresh && _snapshot?.offline != true) {
      _state = QueryState<T>();
    }
  }

  void attach(VoidCallback listener) {
    _activate();
    final first = !observed;
    addListener(listener);
    if (!first) return;
    owner?._observe();
    // Leave the current build before triggering a shared notification.
    scheduleMicrotask(() {
      if (!_closed && observed && !fresh) start();
    });
  }

  void detach(VoidCallback listener) {
    removeListener(listener);
    _release();
  }

  void _release() {
    if (_closed || !_idle) return;
    _stop();
    _expiry?.cancel();
    owner?._retain(this);
  }

  void _stop() {
    final previous = _run;
    _run = null;
    _shared = null;
    previous?.cancel();
    if (_state.busy) {
      _state = QueryState<T>(
        data: _state.data,
        updatedAt: _state.updatedAt,
        warning: _warning,
      );
    }
  }

  Future<Result<T>> join(Cancellation waiter) async {
    _activate();
    _waiters++;
    final cancelled = Completer<Result<T>>();
    final detach = waiter.onCancel(
      () => cancelled.complete(Err<T>(_cancelled)),
    );
    try {
      return await Future.any([_begin(force: true), cancelled.future]);
    } finally {
      detach();
      _waiters--;
      _release();
    }
  }

  void start() {
    if (_closed || _shared != null) return;
    unawaited(
      _begin(force: false).then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stack,
              library: 'datax',
            ),
          );
        },
      ),
    );
  }

  Future<Result<T>> _begin({required bool force}) {
    if (_shared != null) return _shared!;
    final run = _run = _Run(rules);
    final done = Completer<Result<T>>();
    _shared = done.future;
    // Install the future first so synchronous listeners can join it.
    done.complete(_execute(run, force));
    return done.future;
  }

  Future<Result<T>> _execute(_Run run, bool force) async {
    try {
      final previous = _state.data != null && _snapshot?.mayShow == true
          ? _snapshot
          : null;
      _publish(snapshot: previous, busy: true);
      run.check();
      if (_persistent && !_checkedDisk) {
        await run.wait(_restore(run));
        run.check();
        if (!force && fresh) {
          _publish(snapshot: _snapshot);
          return Ok(_snapshot!.data);
        }
        if (_snapshot?.offline == true) {
          _publish(snapshot: _snapshot, busy: true);
        }
      }
      run.check();
      final next = await run.wait(loader(run, _snapshot));
      run.check();
      if (!_current(run)) throw _cancelled;
      _checkedDisk = true;
      if (_persistent) {
        await run.wait(
          _save(run, next.persist && next.withinAge ? next.encode() : null),
        );
      }
      run.check();
      if (!_current(run)) throw _cancelled;
      _snapshot = next;
      _invalidated = false;
      _publish(snapshot: next);
      return Ok(next.data);
    } on TimeoutException {
      return _fail(run, _timeout);
    } on Failure catch (error) {
      return _fail(run, error);
    } catch (_) {
      if (_current(run)) _publish(error: const Failure(FailureKind.unexpected));
      rethrow;
    } finally {
      run.finish();
      if (_current(run)) {
        _run = null;
        _shared = null;
      }
    }
  }

  Result<T> _fail(_Run run, Failure failure) {
    if (!_current(run)) return Err<T>(_cancelled);
    if (failure.kind == FailureKind.cancelled) {
      _publish(snapshot: _state.data == null ? null : _snapshot);
      return Err<T>(failure);
    }
    _invalidated = true;
    final keep =
        !run.accessDenied &&
        failure.isTransient &&
        _state.data != null &&
        _snapshot?.mayShow == true;
    if (!failure.isTransient || run.accessDenied) {
      _snapshot = null;
      if (_persistent) unawaited(_save(null, null));
    }
    _publish(snapshot: keep ? _snapshot : null, error: failure);
    if (_current(run) && keep) {
      _expiry?.cancel();
      final saved = _snapshot!;
      DateTime? until = saved.mustValidate ? saved.freshUntil : null;
      if (cache.maxAge case final limit?) {
        final expires = saved.updated.add(limit);
        if (until == null || expires.isBefore(until)) until = expires;
      }
      if (until != null) {
        _expiry = Timer(until.difference(clock.now()), () {
          if (_snapshot == saved && _state.error != null) {
            _publish(error: failure);
          }
        });
      }
    }
    owner?.onFailure?.call(failure);
    return Err<T>(failure);
  }

  Future<void> _restore(_Run run) async {
    final client = owner!;
    try {
      final raw = await client._disk.queue(
        () => client.storage!.read(client.scope, key.$1),
      );
      if (!_current(run) || run.signal.isCancelled) return;
      _checkedDisk = true;
      if (raw == null) return;
      _snapshot = _Snapshot.restore(raw, decode!, cache, representation);
      if (_snapshot == null) {
        await _save(run, null);
      } else {
        client.onEvent?.call(DataEvent.restored);
      }
    } on Exception {
      if (_current(run)) _warning = const Failure(FailureKind.storage);
    }
  }

  Future<void> _save(_Run? run, String? row) async {
    final client = owner!;
    try {
      await client._disk.queue(() async {
        if (run != null && !_current(run)) return;
        final store = client.storage!;
        if (row == null) {
          await store.remove(client.scope, key.$1);
        } else {
          await store.write(client.scope, key.$1, row);
        }
      });
      if (run != null && _current(run)) _warning = null;
    } on Exception {
      if (run == null || _current(run)) {
        _warning = const Failure(FailureKind.storage);
      }
    }
  }

  void invalidate() {
    _stop();
    _invalidated = true;
    _checkedDisk = true;
    if (_persistent) unawaited(_save(null, null));
    owner?.onEvent?.call(DataEvent.invalidated);
    if (observed) {
      start();
    } else {
      _snapshot = null;
      _state = QueryState<T>();
      owner?._evict(this);
    }
  }

  void close() {
    _closed = true;
    eviction?.cancel();
    _expiry?.cancel();
    _stop();
    _snapshot = null;
    _state = QueryState<T>();
    if (observed) notifyListeners();
  }
}
