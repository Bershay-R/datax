import 'dart:async';

import 'package:datax/datax.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store extends MemoryPreferences {
  final attempts = <bool>[];
  final gate = Completer<void>();
  @override
  Future<bool?> readBool(String key) async => throw Exception('broken');
  @override
  Future<void> writeBool(String key, bool value) async {
    attempts.add(value);
    await gate.future;
    if (!value) throw Exception('failed');
    await super.writeBool(key, value);
  }
}

void main() {
  test(
    'one preference per key, restoration warning and ordered acknowledged writes',
    () async {
      final store = _Store();
      final prefs = Preferences(store);
      final setting = await prefs.openBool('compact', initial: false);
      expect(await prefs.openBool('compact', initial: true), same(setting));
      expect(setting.warning?.kind, FailureKind.storage);
      expect(store.attempts, isEmpty);
      final first = setting.set(true);
      final second = setting.set(false);
      await Future<void>.delayed(Duration.zero);
      expect(store.attempts, [true]);
      expect(setting.value, isFalse);
      store.gate.complete();
      expect((await first).data, isTrue);
      expect((await second).error?.kind, FailureKind.storage);
      expect(setting.value, isTrue);
      expect(store.attempts, [true, false]);
      await setting.reset();
      expect(setting.value, isFalse);
      expect(setting.warning, isNull);
      await prefs.close();
    },
  );
}
