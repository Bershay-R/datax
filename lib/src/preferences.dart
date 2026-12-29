import 'package:flutter/foundation.dart';

import 'result.dart';

/// Small non-critical settings. Platform adapters must throw on failed writes.
abstract interface class PreferenceStore {
  /// Returns null if the key is absent.
  Future<bool?> readBool(String key);

  /// Acknowledges the new value.
  Future<void> writeBool(String key, bool value);

  /// Resets a key.
  Future<void> remove(String key);
}

/// Nonpersistent settings for tests and demos.
class MemoryPreferences implements PreferenceStore {
  final _data = <String, bool>{};
  @override
  Future<bool?> readBool(String key) async => _data[key];
  @override
  Future<void> writeBool(String key, bool value) async => _data[key] = value;
  @override
  Future<void> remove(String key) async => _data.remove(key);
}

/// Owns one observable setting per key and serializes writes through it.
final class Preferences {
  /// Uses the provided store for all settings.
  Preferences(this._store);
  final PreferenceStore _store;
  final _open = <String, Future<BoolPreference>>{};
  bool _closed = false;

  /// The first open supplies the default. A failed restore exposes a warning
  /// and never writes the fallback over the original value.
  Future<BoolPreference> openBool(String key, {required bool initial}) {
    if (_closed) throw StateError('Preferences disposed');
    return _open.putIfAbsent(key, () async {
      final preference = BoolPreference._(_store, key, initial);
      try {
        preference._value = await _store.readBool(key) ?? initial;
      } on Exception {
        preference._warning = const Failure(FailureKind.storage);
      }
      return preference;
    });
  }

  /// Waits for acknowledged writes and disposes the observable values.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final pending in _open.values) {
      final preference = await pending;
      preference._closed = true;
      await preference._tail;
      preference.dispose();
    }
    _open.clear();
  }
}

/// A restored, read-only listenable. Use [set] or [reset] to request a change.
final class BoolPreference extends ChangeNotifier
    implements ValueListenable<bool> {
  BoolPreference._(this._store, this._key, this._initial) : _value = _initial;
  final PreferenceStore _store;
  final String _key;
  final bool _initial;
  bool _value;
  Failure? _warning;
  bool _closed = false;
  Future<void> _tail = Future.value();

  @override
  bool get value => _value;

  /// A restore or write failure, cleared after a successful update.
  Failure? get warning => _warning;

  /// Changes the visible value after the store acknowledges the write.
  Future<Result<bool>> set(bool value) => _enqueue(value);

  /// Removes the stored value and restores the initial value.
  Future<Result<bool>> reset() => _enqueue(null);

  Future<Result<bool>> _enqueue(bool? next) {
    if (_closed) return Future.value(const Err(Failure(FailureKind.cancelled)));
    final result = _tail.then<Result<bool>>((_) async {
      try {
        if (next == null) {
          await _store.remove(_key);
        } else {
          await _store.writeBool(_key, next);
        }
        _value = next ?? _initial;
        _warning = null;
        notifyListeners();
        return Ok(_value);
      } on Exception {
        _warning = const Failure(FailureKind.storage);
        notifyListeners();
        return Err(_warning!);
      }
    });
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}
