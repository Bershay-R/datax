import 'package:datax/datax.dart';
import 'package:datax_storage/datax_storage.dart';
import 'package:material_ui/material_ui.dart';

import 'screens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final view = ValueNotifier<Widget>(
    const Center(child: Text('Checking local storage…')),
  );
  runApp(
    MaterialApp(
      home: Scaffold(
        body: SafeArea(
          child: ValueListenableBuilder(
            valueListenable: view,
            builder: (_, child, _) => child,
          ),
        ),
      ),
    ),
  );
  try {
    if (await _storageRoundTrip()) {
      view.value = const Center(child: Text('Restart check passed'));
      debugPrint('DXPROFILE restored');
    } else {
      await runProfiles(view);
      view.value = const Center(child: Text('Ready for restart'));
      debugPrint('DXPROFILE seeded');
    }
  } catch (error, stack) {
    debugPrint(
      'DXPROFILE failed ${error.runtimeType} ${stack.toString().split("\n").first}',
    );
  }
}

/// Use a disposable Android application ID. These values are synthetic.
Future<bool> _storageRoundTrip() async {
  final prefs = Preferences(SharedPreferenceStore());
  final flag = await prefs.openBool('datax.profile', initial: false);
  final reading = flag.value;
  final credentials = SecureCredentialStore('datax.profile.test');
  final disk = await SqliteCacheStore.open(path: 'profile.db');
  final api = DataX(
    'https://offline.invalid',
    policy: const RequestPolicy(retry: false),
    storage: disk,
    transport: (_, _) async {
      if (reading) throw const Failure(FailureKind.timeout);
      return Reply(200, '"Inbox"');
    },
  );
  final q = api.query(
    '/projects',
    decode: (raw) => raw as String,
    cache: const CachePolicy.disk(
      schema: 'projects.v1',
      maxAge: Duration(hours: 1),
      freshness: Duration.zero,
    ),
  );
  q.addListener(() {});
  final result = await q.refresh();
  if (q.value.data != 'Inbox' || q.value.warning != null) {
    throw StateError('Snapshot');
  }
  if (reading) {
    final pair = await credentials.read();
    if (result.error?.kind != FailureKind.timeout ||
        pair?.accessToken != 'synthetic2' ||
        pair?.refreshToken != 'rotated') {
      throw StateError('Restart');
    }
    await credentials.clear();
    if (await credentials.read() != null) {
      throw StateError('Credentials not cleared');
    }
    await flag.reset();
    await api.logout();
  } else {
    await credentials.write(
      const Credentials('synthetic1', refreshToken: 'first'),
    );
    await credentials.write(
      const Credentials('synthetic2', refreshToken: 'rotated'),
    );
    if ((await flag.set(true)).data != true) throw StateError('Preference');
    await api.close();
  }
  await prefs.close();
  await disk.close();
  return reading;
}
