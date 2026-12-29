import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'result.dart';
import 'tls.dart' if (dart.library.io) 'tls_io.dart';

/// A one-use signal. Cancelling an individual read waiter leaves other readers
/// on the same shared request undisturbed.
final class Cancellation {
  final _callbacks = <VoidCallback>{};
  bool _cancelled = false;

  /// Whether cancellation has been requested.
  bool get isCancelled => _cancelled;

  /// Registers a synchronous callback and returns a function to unregister it.
  VoidCallback onCancel(VoidCallback callback) {
    if (_cancelled) {
      callback();
    } else {
      _callbacks.add(callback);
    }
    return () => _callbacks.remove(callback);
  }

  /// Calls registered callbacks once.
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final callback in _callbacks.toList()) {
      callback();
    }
    _callbacks.clear();
  }
}

/// One physical request. [headers] and [body] may contain sensitive data.
final class Request {
  /// Describes a request for a [Transport].
  const Request(this.method, this.uri, {this.headers = const {}, this.body});

  /// HTTP verb.
  final String method;

  /// Resolved endpoint, including ordered query parameters.
  final Uri uri;

  /// Headers for this attempt.
  final Map<String, String> headers;

  /// JSON-compatible request payload.
  final Object? body;
}

/// Raw HTTP response. A transport returns all statuses including 304 and 4xx.
final class Reply {
  /// Wraps a raw response, normalizing header names to lower case.
  Reply(this.status, [this.body = '', Map<String, String> headers = const {}])
    : headers = Map.unmodifiable({
        for (final h in headers.entries) h.key.toLowerCase(): h.value,
      });

  /// HTTP status.
  final int status;

  /// Unparsed text, decoded only after status classification.
  final String body;

  /// Lowercase response headers.
  final Map<String, String> headers;

  /// The correlation ID if it conforms to a conservative format.
  String? get requestId {
    final id = headers['x-request-id'];
    return id != null && RegExp(r'^[A-Za-z0-9._-]{1,96}$').hasMatch(id)
        ? id
        : null;
  }
}

/// Sends exactly one attempt. Throw [Failure] for known transport problems.
/// A callback makes a fixture or an existing HTTP stack easy to inject.
typedef Transport =
    Future<Reply> Function(Request request, Cancellation cancel);

/// Dio adapter. Prefer a dedicated Dio without caching, redirects or retries.
final class DioTransport {
  /// A supplied Dio remains owned by the caller.
  DioTransport([Dio? dio])
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 5),
              receiveTimeout: const Duration(seconds: 10),
            ),
          ),
      _ownsDio = dio == null;

  final Dio _dio;
  final bool _ownsDio;

  /// Sends one attempt and cancels the corresponding Dio token on request.
  Future<Reply> send(Request request, Cancellation cancel) async {
    final token = CancelToken();
    final detach = cancel.onCancel(() => token.cancel());
    try {
      final response = await _dio.requestUri<String>(
        request.uri,
        data: request.body,
        cancelToken: token,
        options: Options(
          method: request.method,
          headers: request.headers,
          followRedirects: false,
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );
      return Reply(response.statusCode ?? 0, response.data ?? '', {
        for (final header in response.headers.map.entries)
          header.key: header.value.join(', '),
      });
    } on DioException catch (e) {
      if (isTlsError(e.error)) throw const Failure(FailureKind.tls);
      throw Failure(switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.receiveTimeout ||
        DioExceptionType.sendTimeout => FailureKind.timeout,
        DioExceptionType.connectionError => FailureKind.network,
        DioExceptionType.badCertificate => FailureKind.tls,
        DioExceptionType.cancel => FailureKind.cancelled,
        DioExceptionType.badResponse => FailureKind.status,
        // Older Dio 5 releases predate the transformTimeout enum member.
        _ =>
          e.type.name == 'transformTimeout'
              ? FailureKind.timeout
              : FailureKind.unexpected,
      }, status: e.response?.statusCode);
    } finally {
      detach();
    }
  }

  /// Closes only a Dio created by this adapter.
  void close() {
    if (_ownsDio) _dio.close(force: true);
  }
}
