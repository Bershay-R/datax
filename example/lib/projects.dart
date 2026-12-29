import 'dart:convert';

import 'package:datax/datax.dart';

/// Only fields used by this screen are required.
final class Project {
  const Project(this.name);
  final String name;

  static Project decode(Object? row) => switch (row) {
    {'name': String name} when name.trim().isNotEmpty => Project(name),
    _ => throw const Failure(
      FailureKind.invalid,
      path: 'name',
      expected: 'nonempty string',
    ),
  };
}

/// Map known validation codes to app text. Never display raw server messages.
Map<String, String> projectErrors(Object? raw) {
  if (raw case {'detail': List errors}) {
    for (final item in errors) {
      if (item case {'loc': ['body', 'name'], 'type': 'string_too_short'}) {
        return {'name': 'tooShort'};
      }
    }
  }
  return {};
}

/// A small, deterministic REST fixture. The second GET times out. When asked,
/// the next POST commits a project but loses the response.
final class DemoServer {
  final _rows = [
    {'name': 'Inbox'},
    {'name': 'Release'},
  ];
  int reads = 0;
  int writes = 0;
  bool loseNextSave = false;

  Future<Reply> send(Request request, Cancellation cancel) async {
    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (cancel.isCancelled) throw const Failure(FailureKind.cancelled);
    if (request.method == 'GET') {
      if (++reads == 2) throw const Failure(FailureKind.timeout);
      return Reply(200, jsonEncode(_rows));
    }
    writes++;
    final body = request.body as Map<String, String>;
    if (body['name']!.length < 3) {
      return Reply(
        422,
        '{"detail":[{"loc":["body","name"],"type":"string_too_short"}]}',
      );
    }
    _rows.add(body);
    if (loseNextSave) {
      loseNextSave = false;
      throw const Failure(FailureKind.timeout);
    }
    return Reply(201, jsonEncode(body));
  }
}
