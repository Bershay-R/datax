import 'package:material_ui/material_ui.dart';

import 'client.dart';
import 'result.dart';

/// A lifecycle-aware query builder. Loading, retry, empty, progress and stale
/// data warnings have Material defaults. Wrap a scrollable in a
/// [RefreshIndicator] using [Query.refresh] to support pull-to-refresh.
class DataView<T extends Object> extends StatelessWidget {
  /// Acquires a subscription when mounted, swaps it when [query] changes and
  /// releases it when removed, via [ValueListenableBuilder].
  const DataView({
    super.key,
    required this.query,
    required this.builder,
    this.loading,
    this.empty,
    this.error,
    this.warning,
    this.isEmpty,
    this.progress,
  });

  /// Owned by the screen or repository.
  final Query<T> query;

  /// Builds the content when a non-empty value is available.
  final Widget Function(BuildContext, T) builder;

  /// First-load placeholder.
  final WidgetBuilder? loading;

  /// Empty content. Collections and maps are checked by default.
  final WidgetBuilder? empty;

  /// Blocking error with access to the retry callback.
  final Widget Function(BuildContext, Failure, VoidCallback)? error;

  /// Non-blocking error or storage warning, with the age of visible data.
  final Widget Function(BuildContext, Failure, Duration?)? warning;

  /// Custom emptiness test. Zero and false count as data by default.
  final bool Function(T)? isEmpty;

  /// Refresh indicator displayed above existing content.
  final WidgetBuilder? progress;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: query,
    builder: (context, state, _) {
      final data = state.data;
      final failure = state.error;
      void retry() async {
        await query.refresh();
      }

      if (data == null) {
        if (failure != null) {
          return error?.call(context, failure, retry) ??
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Could not load data (${failure.kind.name}).'),
                    TextButton(onPressed: retry, child: const Text('Retry')),
                  ],
                ),
              );
        }
        return loading?.call(context) ??
            const Center(child: CircularProgressIndicator());
      }
      final blank =
          isEmpty?.call(data) ??
          (data is Iterable && data.isEmpty || data is Map && data.isEmpty);
      final issue = failure ?? state.warning;
      final content = blank
          ? empty?.call(context) ?? const Center(child: Text('No items yet'))
          : builder(context, data);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (state.busy)
            progress?.call(context) ?? const LinearProgressIndicator(),
          if (issue != null)
            warning?.call(context, issue, state.age) ??
                Semantics(
                  liveRegion: true,
                  child: Text(
                    '${issue.kind == FailureKind.storage ? "Storage warning" : "Refresh failed"} '
                    '(${issue.kind.name}) · Updated ${state.age?.inSeconds ?? 0}s ago',
                  ),
                ),
          Flexible(key: const ValueKey('content'), child: content),
        ],
      );
    },
  );
}
