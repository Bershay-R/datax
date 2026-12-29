part of 'screens.dart';

/// Profiles one list at a time, after warm-up, without a live server.
Future<void> runProfiles(ValueNotifier<Widget> view) async {
  final payload = jsonEncode(
    List.generate(2000, (i) => {'name': 'Project $i'}),
  );
  final binding = WidgetsBinding.instance;
  final hz = binding.platformDispatcher.views.first.display.refreshRate;
  final frameBudget = (1000000 / hz).round();
  for (final entry in screens.entries) {
    final timings = <FrameTiming>[];
    final endpoint = Endpoint(payload);
    final controller = ScrollController();
    _activeScroll = controller;
    final watch = Stopwatch()..start();
    final screen = entry.value(endpoint);
    view.value = screen.view();
    for (var attempt = 0; attempt < 100 && !controller.hasClients; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    if (!controller.hasClients) throw StateError('Initial load');
    final firstMs = watch.elapsedMilliseconds;
    await controller.animateTo(
      840,
      duration: const Duration(milliseconds: 350),
      curve: Curves.linear,
    );
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    void record(List<FrameTiming> frames) => timings.addAll(frames);
    binding.addTimingsCallback(record);
    final moving = controller.animateTo(
      8400,
      duration: const Duration(seconds: 3),
      curve: Curves.linear,
    );
    for (var i = 0; i < 6; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 360));
      await screen.refresh();
    }
    await moving;
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    binding.removeTimingsCallback(record);
    final build = timings.map((f) => f.buildDuration.inMicroseconds).toList()
      ..sort();
    final raster = timings.map((f) => f.rasterDuration.inMicroseconds).toList()
      ..sort();
    final slow = timings
        .where(
          (f) =>
              f.buildDuration.inMicroseconds > frameBudget ||
              f.rasterDuration.inMicroseconds > frameBudget,
        )
        .length;
    if (timings.isEmpty || endpoint.calls != 7) {
      throw StateError('Timing or request count');
    }
    int p95(List<int> values) => values[(values.length * 0.95).ceil() - 1];
    debugPrint(
      'DXPROFILE ${jsonEncode({"library": entry.key, "frames": timings.length, "hz": hz, "firstMs": firstMs, "p95BuildUs": p95(build), "p95RasterUs": p95(raster), "overBudget": slow, "attempts": endpoint.calls, "bytes": endpoint.bytes})}',
    );
    view.value = const SizedBox.shrink();
    await binding.endOfFrame;
    _activeScroll = null;
    controller.dispose();
    await screen.close();
    endpoint.dio.close();
  }
}
