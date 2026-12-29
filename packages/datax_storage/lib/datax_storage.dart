/// Optional platform adapters for DataX. Initialize Flutter bindings first.
library;

import 'dart:convert';

import 'package:datax/datax.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

/// Noncritical local settings backed by SharedPreferencesAsync.
final class SharedPreferenceStore implements PreferenceStore {
  /// Allows a custom preferences backend.
  SharedPreferenceStore([SharedPreferencesAsync? preferences])
    : _preferences = preferences ?? SharedPreferencesAsync();
  final SharedPreferencesAsync _preferences;

  @override
  Future<bool?> readBool(String key) async {
    try {
      return await _preferences.getBool(key);
    } on TypeError {
      // SharedPreferencesAsync throws if an older app stored a different type.
      throw const Failure(FailureKind.storage);
    }
  }

  @override
  Future<void> writeBool(String key, bool value) =>
      _preferences.setBool(key, value);
  @override
  Future<void> remove(String key) => _preferences.remove(key);
}

/// Stores both tokens as one versioned value. Supply a fresh [key] per session.
final class SecureCredentialStore implements CredentialStore {
  /// Configure [storage] according to your platform and app's security model.
  SecureCredentialStore(this.key, {FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  /// Opaque storage identifier. Keep sensitive information out of key names.
  final String key;
  final FlutterSecureStorage _storage;

  @override
  Future<Credentials?> read() async {
    final raw = await _storage.read(key: key);
    if (raw == null) return null;
    try {
      if (jsonDecode(raw) case {
        'version': 1,
        'access': String access,
        'refresh': String? refresh,
      }) {
        return Credentials(access, refreshToken: refresh);
      }
    } on FormatException {
      throw const Failure(FailureKind.storage);
    }
    throw const Failure(FailureKind.storage);
  }

  @override
  Future<void> write(Credentials credentials) => _storage.write(
    key: key,
    value: jsonEncode({
      'version': 1,
      'access': credentials.accessToken,
      'refresh': credentials.refreshToken,
    }),
  );
  @override
  Future<void> clear() => _storage.delete(key: key);
}

/// SQLite storage for public snapshots. The encoded value contains schema,
/// validated JSON, timestamps, byte count, ETag and cache directives.
final class SqliteCacheStore implements CacheStore {
  SqliteCacheStore._(this._database);
  final Database _database;

  /// Opens a dedicated database. Inject [factory] for sqflite_common_ffi.
  static Future<SqliteCacheStore> open({
    String path = 'datax.db',
    DatabaseFactory? factory,
  }) async {
    final db = await (factory ?? databaseFactory).openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => db.execute(
          'CREATE TABLE snapshots (scope TEXT NOT NULL, id TEXT NOT NULL, '
          'value TEXT NOT NULL, PRIMARY KEY (scope, id))',
        ),
      ),
    );
    return SqliteCacheStore._(db);
  }

  @override
  Future<String?> read(String scope, String key) async {
    final rows = await _database.query(
      'snapshots',
      columns: ['value'],
      where: 'scope = ? AND id = ?',
      whereArgs: [scope, key],
    );
    final value = rows.firstOrNull?['value'];
    return value is String ? value : null;
  }

  @override
  Future<void> write(String scope, String key, String value) async {
    await _database.transaction(
      (tx) => tx.insert('snapshots', {
        'scope': scope,
        'id': key,
        'value': value,
      }, conflictAlgorithm: ConflictAlgorithm.replace),
    );
  }

  @override
  Future<void> remove(String scope, String key) async {
    await _database.delete(
      'snapshots',
      where: 'scope = ? AND id = ?',
      whereArgs: [scope, key],
    );
  }

  @override
  Future<void> clear(String scope) async {
    await _database.delete('snapshots', where: 'scope = ?', whereArgs: [scope]);
  }

  /// Call after closing all clients using this database.
  Future<void> close() => _database.close();
}
