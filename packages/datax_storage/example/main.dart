import 'package:datax/datax.dart';
import 'package:datax_storage/datax_storage.dart';
import 'package:flutter/widgets.dart';

/// A small platform storage example. Use a target configured for sqflite.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final preferences = Preferences(SharedPreferenceStore());
  final compact = await preferences.openBool('compact', initial: false);
  final storage = await SqliteCacheStore.open();

  // Replace this fixture with your public API origin and omit transport.
  final client = DataX(
    'https://demo.invalid',
    storage: storage,
    transport: (_, _) async => Reply(200, '["Inbox","Release"]'),
  );
  final projects = client.query(
    '/projects',
    decode: listOf(
      (row) => row is String ? row : throw const FormatException(),
    ),
    cache: const CachePolicy.disk(
      schema: 'projects.v1',
      maxAge: Duration(hours: 1),
    ),
  );
  final result = await projects.refresh();
  final saved = await compact.set(!compact.value);
  final text = result.data?.join(saved.data == true ? ', ' : '\n');
  await client.close();
  await storage.close();
  await preferences.close();
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text(text ?? 'Unable to load projects')),
    ),
  );
}
