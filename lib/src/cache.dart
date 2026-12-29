part of 'client.dart';

/// Controls local freshness, idle retention and optional offline access.
/// More restrictive response directives always win.
final class CachePolicy {
  /// Memory only. A mounted view may keep rows through transient errors.
  const CachePolicy({
    this.freshness = const Duration(seconds: 30),
    this.retention = const Duration(minutes: 5),
  }) : schema = null,
       maxAge = null;

  /// Opts a public endpoint into storage. Change [schema] when the model changes.
  const CachePolicy.disk({
    required String this.schema,
    required Duration this.maxAge,
    this.freshness = const Duration(seconds: 30),
    this.retention = const Duration(minutes: 5),
  });

  /// Maximum age at which a new observer can skip the network.
  final Duration freshness;

  /// Time to keep unused memory entries.
  final Duration retention;

  /// Maximum offline age. Null disables disk restoration.
  final Duration? maxAge;

  /// Version of the saved representation.
  final String? schema;
}

/// Atomic, scoped storage for public JSON snapshots. Keep a single writer
/// per scope. Never use this for credentials or confidential documents.
abstract interface class CacheStore {
  /// Reads one serialized snapshot.
  Future<String?> read(String scope, String key);

  /// Atomically replaces a single snapshot.
  Future<void> write(String scope, String key, String value);

  /// Deletes only the indicated snapshot.
  Future<void> remove(String scope, String key);

  /// Deletes this namespace.
  Future<void> clear(String scope);
}

/// An in-memory store useful for testing persistence across client instances.
class MemoryCacheStore implements CacheStore {
  /// Encoded rows keyed by scope and canonical key.
  final rows = <(String, String), String>{};
  @override
  Future<String?> read(String scope, String key) async => rows[(scope, key)];
  @override
  Future<void> write(String scope, String key, String value) async =>
      rows[(scope, key)] = value;
  @override
  Future<void> remove(String scope, String key) async =>
      rows.remove((scope, key));
  @override
  Future<void> clear(String scope) async =>
      rows.removeWhere((k, _) => k.$1 == scope);
}

final class _Serial {
  Future<void> done = Future.value();
  Future<T> queue<T>(Future<T> Function() action) {
    final result = done.then((_) => action());
    done = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

const _cacheHeaders = {
  'age',
  'date',
  'cache-control',
  'etag',
  'expires',
  'vary',
};

final class _Snapshot<T extends Object> {
  _Snapshot(
    this.data,
    this.body,
    this.saved,
    this.policy,
    Map<String, String> incoming,
    Map<String, String> representation, {
    int? knownBytes,
  }) : headers = {
         for (final h in incoming.entries)
           if (_cacheHeaders.contains(h.key)) h.key: h.value,
       },
       bytes = knownBytes ?? utf8.encode(body).length {
    final directives = (headers['cache-control'] ?? '')
        .toLowerCase()
        .split(',')
        .map((part) => part.trim())
        .toList();
    final names = directives
        .map((item) => item.split('=').first.trim())
        .toSet();
    final varies =
        headers['vary']?.toLowerCase().split(',').map((v) => v.trim()) ??
        const [];
    reusable =
        !names.contains('no-store') && varies.every(representation.containsKey);
    persist =
        reusable &&
        !names.contains('private') &&
        !incoming.containsKey('set-cookie');
    mustCheck = names.contains('no-cache');
    mustValidate = names.contains('must-revalidate');
    final age = int.tryParse(headers['age'] ?? '0');
    final date = _httpDate(headers['date']);
    final expires = _httpDate(headers['expires']);
    if (age == null ||
        age < 0 ||
        age > 2147483647 ||
        (headers.containsKey('date') && date == null) ||
        (headers.containsKey('expires') && expires == null)) {
      reusable = persist = false;
    }
    final apparent = date == null ? Duration.zero : saved.difference(date);
    final declared = Duration(seconds: (age ?? 0).clamp(0, 2147483647));
    final initialAge = apparent > declared ? apparent : declared;
    updated = saved.subtract(initialAge);
    var lifetime = policy.freshness;
    void limit(Duration? value) {
      if (value != null && value < lifetime) lifetime = value;
    }

    final limits = directives.where(
      (part) => part.split('=').first.trim() == 'max-age',
    );
    if (limits.isNotEmpty) {
      final match = RegExp(
        r'^max-age\s*=\s*"?(\d+)"?$',
      ).firstMatch(limits.first);
      final seconds = int.tryParse(match?.group(1) ?? '');
      if (limits.length > 1 || seconds == null || seconds > 2147483647) {
        reusable = persist = false;
      } else {
        limit(Duration(seconds: seconds));
      }
    } else if (expires != null) {
      limit(expires.difference(date ?? saved));
    }
    limit(policy.maxAge);
    freshUntil = updated.add(lifetime);
  }

  final T data;
  final String body;
  final DateTime saved;
  final CachePolicy policy;
  final Map<String, String> headers;
  final int bytes;
  late bool reusable, persist, mustCheck, mustValidate;
  late DateTime updated, freshUntil;
  String? get etag => reusable ? headers['etag'] : null;
  bool get fresh =>
      reusable &&
      !mustCheck &&
      !clock.now().isBefore(saved) &&
      clock.now().isBefore(freshUntil);
  bool get withinAge =>
      !clock.now().isBefore(saved) &&
      (policy.maxAge == null ||
          clock.now().difference(updated) < policy.maxAge!);
  bool get mayShow =>
      reusable && withinAge && !mustCheck && (!mustValidate || fresh);
  bool get offline => persist && policy.maxAge != null && mayShow;

  String encode() => jsonEncode({
    'schema': policy.schema,
    'body': body,
    'headers': headers,
    'bytes': bytes,
    'saved': saved.millisecondsSinceEpoch,
    'expires': updated.add(policy.maxAge!).millisecondsSinceEpoch,
  });

  static _Snapshot<V>? restore<V extends Object>(
    String raw,
    Decoder<V> decode,
    CachePolicy policy,
    Map<String, String> representation,
  ) {
    try {
      if (jsonDecode(raw) case {
        'body': String body,
        'saved': int time,
        'headers': Map<String, dynamic> headers,
        'schema': String schema,
        'bytes': int size,
        'expires': int expires,
      }) {
        if (schema != policy.schema ||
            time < 0 ||
            time > clock.now().millisecondsSinceEpoch ||
            expires <= clock.now().millisecondsSinceEpoch ||
            headers.values.any((h) => h is! String)) {
          return null;
        }
        final snapshot = _Snapshot<V>(
          _decode(body, decode),
          body,
          DateTime.fromMillisecondsSinceEpoch(time),
          policy,
          headers.cast<String, String>(),
          representation,
        );
        if (snapshot.bytes == size && snapshot.persist && snapshot.withinAge) {
          return snapshot;
        }
      }
    } on TypeError {
      // A decoder from a newer app may reject the old stored JSON shape.
      return null;
    } on FormatException {
      return null;
    } on Failure {
      return null;
    }
    return null;
  }
}
