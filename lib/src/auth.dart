part of 'client.dart';

/// An access token and optional rotated refresh token. Never log these values.
final class Credentials {
  /// Creates one immutable credential pair.
  const Credentials(this.accessToken, {this.refreshToken});

  /// Bearer token, used only on the client's HTTPS origin.
  final String accessToken;

  /// Opaque renewal credential for the application's refresh function.
  final String? refreshToken;
}

/// Persist one credential pair as a unit. Use a separate namespace per session.
abstract interface class CredentialStore {
  /// Restores credentials before constructing the client.
  Future<Credentials?> read();

  /// Replaces the whole pair.
  Future<void> write(Credentials credentials);

  /// Removes this session's credentials.
  Future<void> clear();
}

/// Coordinates a single renewal for concurrent GETs with the same token.
/// Use a separate client for [renew]. Throw an unauthorized [Failure] for
/// invalid grants and a network [Failure] for a temporary outage.
final class AuthSession {
  /// Constructs a session for one client and one sign-in.
  AuthSession(
    Credentials initial, {
    required this.renew,
    this.store,
    this.expired = _invalidToken,
  }) : _current = initial;

  /// Refresh using a separate, unauthenticated transport.
  final Future<Credentials> Function(Credentials previous) renew;

  /// Optional platform credential storage.
  final CredentialStore? store;

  /// Called only on a 401. Recognizes Bearer invalid_token by default.
  final bool Function(Reply reply) expired;
  Credentials? _current;
  final _serial = _Serial();
  int _version = 0;
  bool _closed = false;
  bool _bound = false;
  Future<void>? _renewing;

  static bool _invalidToken(Reply reply) {
    final value = reply.headers['www-authenticate'] ?? '';
    return value.toLowerCase().startsWith('bearer ') &&
        RegExp(
          r'\berror\s*=\s*"?invalid_token"?(?:\s|,|$)',
          caseSensitive: false,
        ).hasMatch(value);
  }

  Future<void> _refresh(int version, DataX client) {
    if (_closed) throw _cancelled;
    if (_version != version) return Future.value();
    return _renewing ??= Future<void>.microtask(() async {
      if (_closed) throw _cancelled;
      client.onEvent?.call(DataEvent.renewing);
      try {
        final next = await renew(_current!);
        await _serial.queue(() async {
          if (_closed) throw _cancelled;
          try {
            await store?.write(next);
          } on Exception {
            throw const Failure(FailureKind.storage);
          }
          if (_closed) throw _cancelled;
          _current = next;
          _version++;
        });
      } on Failure catch (failure) {
        if (!_closed && failure.kind == FailureKind.unauthorized) {
          unawaited(client.logout().onError<Failure>((_, _) {}));
        }
        rethrow;
      }
    }).whenComplete(() => _renewing = null);
  }

  Future<void> _clear() async {
    _current = null;
    await store?.clear();
  }
}
