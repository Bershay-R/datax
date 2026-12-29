import 'dart:async';
import 'dart:convert';
import 'dart:ui' show FrameTiming;

import 'package:cached_query_flutter/cached_query_flutter.dart' as cached;
import 'package:datax/datax.dart';
import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

part 'profile_run.dart';

const _origin = 'https://demo.invalid';
const _smallBody = '[{"name":"Inbox"},{"name":"Release"}]';

List<String> _decode(Object? raw) => listOf<String>(
  (row) => switch (row) {
    {'name': String name} => name,
    _ => throw const FormatException(),
  },
)(raw);

int get sampleBytes => utf8.encode(_smallBody).length;

class Endpoint {
  final String _body;
  int calls = 0;
  int bytes = 0;
  final dio = Dio(
    BaseOptions(
      baseUrl: _origin,
      responseType: ResponseType.plain,
      validateStatus: (_) => true,
    ),
  );
  Endpoint([this._body = _smallBody]) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          final failed = ++calls == 2;
          final body = failed ? '' : _body;
          bytes += utf8.encode(body).length;
          handler.resolve(
            Response<String>(
              requestOptions: options,
              statusCode: failed ? 503 : 200,
              data: body,
            ),
          );
        },
      ),
    );
  }
  Future<List<String>> load() async {
    final response = await dio.get<String>('/projects');
    if (response.statusCode != 200) throw const Failure(FailureKind.status);
    return _decode(jsonDecode(response.data!));
  }
}

ScrollController? _activeScroll;

Widget _items(List<String>? items, bool error) {
  if (_activeScroll != null && items != null) {
    return Column(
      children: [
        if (error) const Text('Warning'),
        Expanded(
          child: ListView.builder(
            controller: _activeScroll,
            itemExtent: 56,
            itemCount: items.length,
            itemBuilder: (_, index) => ListTile(title: Text(items[index])),
          ),
        ),
      ],
    );
  }
  return Column(
    children: [
      if (error) const Text('Warning'),
      if (items != null)
        for (final name in items) Text(name),
    ],
  );
}

abstract interface class ReadScreen {
  Widget view();
  Future<void> refresh();
  Future<void> close();
}

class _DioScreen implements ReadScreen {
  _DioScreen(this.endpoint) {
    unawaited(refresh());
  }
  final Endpoint endpoint;
  final _state = ValueNotifier<({List<String>? rows, bool error})>((
    rows: null,
    error: false,
  ));
  bool _busy = false;
  bool _closed = false;

  @override
  Future<void> refresh() async {
    if (_busy || _closed) return;
    _busy = true;
    try {
      final rows = await endpoint.load();
      if (!_closed) _state.value = (rows: rows, error: false);
    } on Failure {
      if (!_closed) _state.value = (rows: _state.value.rows, error: true);
    } finally {
      _busy = false;
    }
  }

  @override
  Widget view() => ValueListenableBuilder(
    valueListenable: _state,
    builder: (_, state, _) => _items(state.rows, state.error),
  );
  @override
  Future<void> close() async {
    _closed = true;
    _state.dispose();
  }
}

class _CachedScreen implements ReadScreen {
  _CachedScreen(Endpoint endpoint)
    : _query = cached.Query(key: 'projects', queryFn: endpoint.load);
  final cached.Query<List<String>> _query;
  @override
  Widget view() => cached.QueryBuilder(
    query: _query,
    builder: (_, state) => _items(state.data, state.isError),
  );
  @override
  Future<void> refresh() => _query.refetch();
  @override
  Future<void> close() => _query.dispose();
}

class _DataXScreen implements ReadScreen {
  _DataXScreen(Endpoint endpoint)
    : _api = DataX(
        _origin,
        transport: DioTransport(endpoint.dio).send,
        policy: const RequestPolicy(retry: false),
      );
  final DataX _api;
  late final _query = _api.query('/projects', decode: _decode);
  @override
  Widget view() => DataView(
    query: _query,
    warning: (_, _, _) => const Text('Warning'),
    builder: (_, items) => _items(items, false),
  );
  @override
  Future<void> refresh() => _query.refresh();
  @override
  Future<void> close() => _api.close();
}

final screens = <String, ReadScreen Function(Endpoint)>{
  'Dio + ValueNotifier': _DioScreen.new,
  'Cached Query': _CachedScreen.new,
  'DataX': _DataXScreen.new,
};
