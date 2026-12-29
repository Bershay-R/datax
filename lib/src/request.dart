part of 'client.dart';

const _cancelled = Failure(FailureKind.cancelled);
const _timeout = Failure(FailureKind.timeout);

/// A single cancellation and time budget across disk lookup and all attempts.
final class _Run {
  _Run(this.rules) {
    _deadline = Timer(rules.timeout, () => cancel(_timeout));
  }
  final RequestPolicy rules;
  final signal = Cancellation();
  // Use a monotonic production clock. A zone clock makes virtual time
  // deterministic in tests, including time spent in the first attempt.
  final _watch =
      (identical(clock, const Clock()) ? Stopwatch() : clock.stopwatch())
        ..start();
  bool accessDenied = false;
  late final Timer _deadline;
  Failure _reason = _cancelled;

  void cancel([Failure reason = _cancelled]) {
    if (signal.isCancelled) return;
    _reason = reason;
    signal.cancel();
    finish();
  }

  void finish() {
    _deadline.cancel();
    _watch.stop();
  }

  void check() {
    if (signal.isCancelled) throw _reason;
    if (_watch.elapsed >= rules.timeout) {
      cancel(_timeout);
      throw _timeout;
    }
  }

  // Do not leave a waiter blocked on a loader that ignores cancellation.
  Future<T> wait<T>(Future<T> source) {
    final done = Completer<T>();
    final detach = signal.onCancel(() => done.completeError(_reason));
    source.then<void>(
      (value) {
        detach();
        if (!done.isCompleted) done.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        detach();
        if (!done.isCompleted) done.completeError(error, stack);
      },
    );
    return done.future;
  }

  Future<void> sleep(Duration delay) async {
    final ready = Completer<void>();
    final timer = Timer(delay, ready.complete);
    try {
      await wait(ready.future);
    } finally {
      timer.cancel();
    }
  }
}

DateTime? _httpDate(String? text) {
  if (text == null) return null;
  try {
    return parseHttpDate(text);
  } on FormatException {
    return null;
  }
}

DateTime? _retryAt(Reply reply) {
  final text = reply.headers['retry-after']?.trim();
  if (text == null) return null;
  if (!RegExp(r'^\d+$').hasMatch(text)) return _httpDate(text);
  // Saturate very large delays instead of overflowing to an immediate retry.
  final seconds = min(int.tryParse(text) ?? 2147483647, 2147483647);
  return clock.now().add(Duration(seconds: seconds));
}

Failure _status(Reply reply, ValidationDecoder? validation) {
  final kind = switch (reply.status) {
    400 || 422 => FailureKind.validation,
    401 => FailureKind.unauthorized,
    403 => FailureKind.forbidden,
    404 => FailureKind.missing,
    409 => FailureKind.conflict,
    412 => FailureKind.precondition,
    429 => FailureKind.rateLimited,
    _ => FailureKind.status,
  };
  Map<String, String> fields = const {};
  if (validation != null && kind == FailureKind.validation) {
    try {
      fields = Map.unmodifiable(validation(jsonDecode(reply.body)));
    } on FormatException {
      // A malformed error body must not change the authoritative HTTP status.
    } on Failure {
      // The service supplied an unsupported validation envelope.
    }
  }
  return Failure(
    kind,
    status: reply.status,
    fields: fields,
    retryAt: _retryAt(reply),
    requestId: reply.requestId,
  );
}

T _decode<T extends Object>(String body, Decoder<T> decode) {
  try {
    if (body.isEmpty) {
      if (decode != noContent) {
        throw const Failure(FailureKind.invalid, expected: 'JSON');
      }
      return decode(null);
    }
    return decode(jsonDecode(body));
  } on FormatException {
    throw const Failure(FailureKind.invalid);
  }
}

extension on DataX {
  Future<Reply> _request(
    _Run run,
    String method,
    Uri uri, {
    required Map<String, String> headers,
    String? etag,
    Object? body,
    ValidationDecoder? validation,
  }) async {
    final read = method == 'GET';
    final rules = run.rules;
    for (var attempt = 0; ; attempt++) {
      run.check();
      final session = auth;
      final version = session?._version;
      final again = read && attempt == 0 && rules.retry;
      final request = Request(
        method,
        uri,
        body: body,
        headers: {
          ...headers,
          'if-none-match': ?etag,
          if (session != null)
            'authorization': 'Bearer ${session._current!.accessToken}',
        },
      );
      Failure failure;
      var renewing = false;
      try {
        onEvent?.call(DataEvent.request);
        run.check();
        final reply = await _send(request, run.signal);
        run.check();
        final code = reply.status;
        if (read ? (code == 200 || code == 204) : (code >= 200 && code < 300)) {
          return reply;
        }
        if (code == 304 && read) {
          final returned = reply.headers['etag'];
          if (etag != null && (returned == null || returned == etag)) {
            return reply;
          }
          if (again) {
            etag = null;
            onEvent?.call(DataEvent.retry);
            continue;
          }
        }
        if (code == 401 || code == 403) run.accessDenied = true;
        if (code == 401 && again && session != null && session.expired(reply)) {
          renewing = true;
          await run.wait(session._refresh(version!, this));
          run.check();
          onEvent?.call(DataEvent.retry);
          continue;
        }
        failure = _status(reply, validation ?? this.validation);
      } on TimeoutException {
        failure = _timeout;
      } on Failure catch (e) {
        failure = e;
      }
      run.check();
      final eligible = switch (failure.kind) {
        FailureKind.network || FailureKind.timeout => true,
        FailureKind.status => rules.retryStatuses.contains(failure.status),
        FailureKind.rateLimited => failure.retryAt != null,
        _ => false,
      };
      // Never turn a failed renewal into another send with expired credentials.
      if (renewing || !again || !eligible || session?._closed == true) {
        throw failure;
      }
      var delay =
          rules.retryDelay ??
          Duration(milliseconds: 250 + Random().nextInt(501));
      final minimum = failure.retryAt?.difference(clock.now());
      if (minimum != null && minimum > delay) delay = minimum;
      if (delay >= rules.timeout - run._watch.elapsed) throw failure;
      onEvent?.call(DataEvent.retry);
      await run.sleep(delay);
    }
  }
}
