/// A confirmed value, a known problem, or a write awaiting confirmation.
sealed class Result<T> {
  const Result();

  /// The confirmed value, if any.
  T? get data => switch (this) {
    Ok<T>(:final value) => value,
    _ => null,
  };

  /// The problem, if any. Pending operations have no failure.
  Failure? get error => switch (this) {
    Err<T>(:final failure) => failure,
    _ => null,
  };
}

/// The server or local adapter confirmed the operation.
final class Ok<T> extends Result<T> {
  /// Wraps a confirmed [value].
  const Ok(this.value);

  /// The decoded response or acknowledged setting.
  final T value;
}

/// The operation failed, was cancelled, or could not be confirmed.
final class Err<T> extends Result<T> {
  /// Wraps a classified [failure].
  const Err(this.failure);

  /// Details suitable for application logic.
  final Failure failure;
}

/// HTTP 202. Use the service's status endpoint before confirming a write.
final class Pending<T> extends Result<T> {
  /// Creates an accepted but incomplete result.
  const Pending({this.requestId});

  /// Optional correlation identifier, never the response body.
  final String? requestId;
}

/// Why an operation did not produce a confirmed value.
enum FailureKind {
  /// The caller cancelled, invalidated or closed this operation.
  cancelled,

  /// A connection failed.
  network,

  /// A transport timer or total deadline expired.
  timeout,

  /// The TLS handshake or certificate failed.
  tls,

  /// HTTP 400 or 422.
  validation,

  /// HTTP 401, or a definitively expired session.
  unauthorized,

  /// HTTP 403.
  forbidden,

  /// HTTP 404.
  missing,

  /// HTTP 409.
  conflict,

  /// HTTP 412.
  precondition,

  /// HTTP 429.
  rateLimited,

  /// An unhandled HTTP status.
  status,

  /// Invalid JSON, unsupported body or unexpected schema.
  invalid,

  /// The server may already have applied the write.
  unknownOutcome,

  /// A local read, write or removal failed.
  storage,

  /// An unclassified transport failure or a reported programming error.
  unexpected,
}

/// A safe description of an operation failure. Never include server text,
/// credentials, input values or payloads in keys or field descriptions.
final class Failure implements Exception {
  /// Creates a failure. [fields] should contain only known local message keys.
  const Failure(
    this.kind, {
    this.status,
    this.fields = const {},
    this.retryAt,
    this.requestId,
    this.path,
    this.expected,
  });

  /// The category used for branching and recovery.
  final FailureKind kind;

  /// HTTP response status, when available.
  final int? status;

  /// Known form fields mapped to local message keys.
  final Map<String, String> fields;

  /// Earliest retry time indicated by the server.
  final DateTime? retryAt;

  /// A bounded correlation identifier from the response.
  final String? requestId;

  /// Optional schema path supplied by the decoder.
  final String? path;

  /// Optional expected shape supplied by the decoder.
  final String? expected;

  /// Stable localization key.
  String get messageKey => 'datax.${kind.name}';

  /// True for temporary problems that may permit a previous value.
  bool get isTransient => switch (kind) {
    FailureKind.network ||
    FailureKind.timeout ||
    FailureKind.rateLimited => true,
    FailureKind.status => status == 408 || (status ?? 0) >= 500,
    _ => false,
  };

  @override
  String toString() => 'Failure(${kind.name}, status: $status)';
}

/// Maps parsed JSON to a non-null domain value. Throw [FormatException] or
/// [Failure] for a schema mismatch. Programming errors are allowed to escape.
typedef Decoder<T extends Object> = T Function(Object? json);

/// Maps untrusted validation responses to allowlisted field/message pairs.
typedef ValidationDecoder = Map<String, String> Function(Object? json);

// Keep the source decoder as the key for equivalent list declarations.
// Expando entries expire with their wrappers.
final _listItems = Expando<Function>();

/// Internal identity of a decoder used by the query registry.
Function decoderIdentity(Function decoder) => _listItems[decoder] ?? decoder;

/// Decodes each item or rejects the entire response, including a bad row.
Decoder<List<T>> listOf<T extends Object>(Decoder<T> item) {
  List<T> decode(Object? raw) {
    if (raw is! List) {
      throw const Failure(FailureKind.invalid, expected: 'array');
    }
    return List<T>.unmodifiable(raw.map(item));
  }

  final wrapper = decode;
  _listItems[wrapper] = item;
  return wrapper;
}

/// Explicit result for an endpoint that returns no body.
enum NoContent {
  /// Acknowledged without content.
  done,
}

/// Pass as the decoder for a successful empty response such as HTTP 204.
NoContent noContent(Object? body) {
  if (body != null) throw const FormatException();
  return NoContent.done;
}
