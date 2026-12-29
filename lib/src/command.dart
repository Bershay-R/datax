import 'dart:async';

import 'package:flutter/foundation.dart';

import 'result.dart';

/// Observable state for a form action, independent of the list it updates.
typedef CommandState<T> = ({bool busy, Result<T>? result});

/// Guards a single form action. Concurrent taps join the first submission.
/// Read current form fields in the callback. Retain the draft on failures.
final class Command<T> extends ChangeNotifier
    implements ValueListenable<CommandState<T>> {
  /// Binds an action to this command.
  Command(this._submit);
  final Future<Result<T>> Function() _submit;
  Future<Result<T>>? _pending;
  bool _closed = false;
  CommandState<T> _value = (busy: false, result: null);

  @override
  CommandState<T> get value => _value;

  /// Runs at most one submission at a time.
  Future<Result<T>> run() {
    if (_closed) {
      return Future.value(Err<T>(const Failure(FailureKind.cancelled)));
    }
    if (_pending != null) return _pending!;
    final done = Completer<Result<T>>();
    _pending = done.future;
    _value = (busy: true, result: null);
    notifyListeners();
    done.complete(_execute());
    return done.future;
  }

  Future<Result<T>> _execute() async {
    Result<T>? result;
    try {
      if (_closed) return Err<T>(const Failure(FailureKind.cancelled));
      return result = await _submit();
    } finally {
      _pending = null;
      if (!_closed) {
        _value = (busy: false, result: result);
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }
}
