# DataX storage adapters

Add SQLite snapshots, noncritical settings and platform credential storage to a [DataX app](https://github.com/Bershay-R/datax).

```sh
flutter pub add datax datax_storage
```

## Restore a setting

```dart
import 'package:datax/datax.dart';
import 'package:datax_storage/datax_storage.dart';
import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = Preferences(SharedPreferenceStore());
  final compact = await prefs.openBool('projects.compact', initial: false);
  final saved = await compact.set(true);
  if (saved.error != null) debugPrint('Setting was not saved.');
  await prefs.close();
}
```

## Choose an adapter

* `Preferences(SharedPreferenceStore())` uses [SharedPreferencesAsync](https://pub.dev/packages/shared_preferences) for noncritical settings.
* `await SqliteCacheStore.open()` creates a dedicated [sqflite](https://pub.dev/packages/sqflite) database. Use a path you control and supply an appropriate factory for desktop. Close clients before calling `close()` on the store. Each row contains a public JSON snapshot. Old schemas are separate keys. Clear a retired scope to reclaim storage.
* `SecureCredentialStore(sessionKey)` wraps [flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage/versions/10.3.4). Configure platform-specific options, entitlements and backup exclusions as appropriate for the app. One value stores both credentials. Use a fresh, opaque key for each login and handle read or purge failures.

Read the [integration guide](https://github.com/Bershay-R/datax/blob/main/doc/guide.md#storage-and-sessions) for the public cache policy and credential rotation contract. Run `flutter pub get`, `flutter analyze` and `flutter test` in this directory. Tests use SQLite FFI on Linux and mock backends for settings and secure storage. Run `bash tool/check_restart.sh` for separate seed and restore processes using a temporary database. A separate Android 14 profile run verified all three plugins across a force-stop and restart with synthetic data. Verify your app’s configuration on its deployment targets.

Licensed under the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0).
