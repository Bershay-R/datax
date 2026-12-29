# Choosing a Flutter data layer for a shared REST screen

Reviewed 28 December 2026. This comparison covers the packages in the design
guide and related approaches found in package documentation. The test case is
a projects list shared by two widgets, with a refresh action and a create form.
Package descriptions below come from their maintainers. The small experiment
uses one pinned package version. It measures behavior. Speed and usability need separate trials.

**Recommendation.** Keep the common path to a typed declaration and a view.
Make the distinction between a failed read and an unconfirmed write visible
in the API. The hardest case is a read that began *before* a successful write
but finishes *after* it. A shared future alone cannot tell which result the
screen should display.

## The closest alternatives

| Approach | How it works | When to consider it |
| --- | --- | --- |
| [Cached Query](https://pub.dev/packages/cached_query) | A key and asynchronous function back a stream or one-time fetch. Freshness and retention after the last listener have separate clocks. [Flutter bindings](https://pub.dev/packages/cached_query_flutter) supply builders and resume/reconnect triggers. [Cached Storage](https://pub.dev/packages/cached_storage) adds SQLite. | A repository already returns typed futures and needs a shared cache. |
| [LIKE](https://pub.dev/packages/like) | Combines Dio, session scopes, cache tags, ETag revalidation, pagination, optimistic updates and an optional offline queue. Its [2.7.4 source](https://pub.dev/api/archives/like-2.7.4.tar.gz) joins token renewals by scope in `like_auth_interceptor.dart` and checks the method before transport retries in `like_retry_interceptor.dart`. | The service has a contract for delayed writes and reconciliation. |
| [Query Kit](https://pub.dev/packages/query_kit) and [its Flutter adapter](https://pub.dev/packages/query_kit_flutter) | A single cache supports builders, controllers implementing `ValueListenable`, context reads and a mixin. Selectors limit rebuilds and separate listeners handle effects. | Multiple UI styles must coexist, or only a projection of a large result should rebuild. |
| [FQuery](https://pub.dev/packages/fquery) | A `CacheProvider` owns keyed queries. Options control polling, freshness, refetch on mount and whether a dependent query can run. | A second read depends on the first or a screen needs periodic updates. |
| [GetX](https://pub.dev/packages/get) and [get_query](https://pub.dev/packages/get_query) | GetConnect provides decoders and authentication hooks. GetX observers consume reactive values. The add-on supplies keyed reads, background refresh and pagination. | A feature already uses GetX controllers and observers. |
| [Riverpod](https://riverpod.dev/docs/concepts2/auto_dispose) | Auto-disposal tracks listeners. A thrown provider failure can trigger [automatic retries](https://riverpod.dev/docs/concepts2/retry). Its [experimental persistence](https://riverpod.dev/docs/concepts2/offline) connects notifiers to storage. | A provider already owns the feature. Choose one layer to retry each operation. |

## What happens when invalidation overlaps a read?

In [Cached Query 3.7.1](https://pub.dev/api/archives/cached_query-3.7.1.tar.gz),
`lib/src/query/query_controller.dart` marks a query stale on invalidation and
calls `fetch` for active queries. That method joins a running future. A success
clears the invalidation flag. This makes two concurrent reads cheap. It also
means an invalidation can finish with the earlier read's value.

The following probe ran in an isolated Dart 3.14.4 project with
`cached_query: 3.7.1` and default settings. The first loader represents a
server snapshot taken before the form saved. A second call would return 2.

```dart
import 'dart:async';
import 'package:cached_query/cached_query.dart';

Future<void> main() async {
  final first = Completer<int>();
  var calls = 0;
  final q = Query<int>(
    key: 'projects',
    queryFn: () => ++calls == 1 ? first.future : Future.value(2),
  );
  final a = q.stream.listen((_) {});
  final b = q.stream.listen((_) {});
  await Future<void>.delayed(Duration.zero);
  final refresh = q.invalidate();
  first.complete(1);
  await refresh;
  await Future<void>.delayed(Duration.zero);
  print((calls, q.state.data, q.stale));
  await a.cancel();
  await b.cancel();
  await q.dispose();
}
```

All three runs printed `(1, 1, false)`. Both subscribers shared one call.
After invalidation, the earlier value was considered fresh at the time of the
check. In a separate sequence, a successful load followed by a throwing
refresh retained the previous list with an error. That behavior follows
`FetchError` in [the same release](https://pub.dev/api/archives/cached_query-3.7.1.tar.gz),
in `lib/src/query/query.dart`. These probes used fake loaders with no HTTP or
storage and say nothing about custom recovery code.

For DataX, join equivalent reads within one generation. After a confirmed
write, invalidate just the affected queries and reject earlier completions.
An adapter around another query engine would need to preserve this rule.
Use one owner for freshness, retention and replay to avoid conflicting decisions.

## Other approaches worth borrowing from

| Need | Mechanisms documented by maintainers |
| --- | --- |
| Simple Flutter state | [FutureBuilder](https://api.flutter.dev/flutter/widgets/FutureBuilder-class.html) expects a future acquired before build. [ValueNotifier](https://api.flutter.dev/flutter/foundation/ValueNotifier-class.html) compares replacement values. Use immutable snapshots. Flutter's [command](https://docs.flutter.dev/app-architecture/design-patterns/command) and [result](https://docs.flutter.dev/app-architecture/design-patterns/result) patterns separate running actions and typed outcomes. |
| Transport | [Dio](https://pub.dev/packages/dio) supports cancellation, timeouts and interceptors. [http](https://pub.dev/packages/http) offers injectable clients, abortable requests and a retry wrapper. [Retrofit](https://pub.dev/packages/retrofit) generates Dio clients. [Chopper](https://pub.dev/packages/chopper) generates HTTP clients with interceptors. |
| HTTP caching | [dio_cache_interceptor](https://pub.dev/packages/dio_cache_interceptor) handles validators, freshness, configurable fallback on errors and pluggable stores. It can satisfy a request from a stored body after a 304. |
| Hooks and events | [flutter_query](https://pub.dev/packages/flutter_query) documents deduplication, resume and optimistic rollback. [flutter_query_plus](https://pub.dev/packages/flutter_query_plus) adds an inspection overlay. [FluQuery](https://pub.dev/packages/fluquery) covers polling and stale request cancellation. [tanstack_query](https://pub.dev/packages/tanstack_query) lets the app feed focus and online managers. [signals_query](https://pub.dev/packages/signals_query) exposes reactive state and explicit mutation calls. |
| Persistent settings | [GetStorage](https://pub.dev/packages/get_storage) updates memory immediately and exposes a write future. [PersistentValueNotifier](https://pub.dev/packages/flutter_persistent_value_notifier) saves assignments asynchronously. [Persist Notifier](https://pub.dev/packages/persist_notifier) offers defaults and resynchronization. [hydrated_bloc](https://pub.dev/packages/hydrated_bloc) restores entire Bloc or Cubit states through a storage interface. |
| Storage boundaries | [SharedPreferencesAsync](https://pub.dev/packages/shared_preferences) avoids a local preference cache. The plugin offers no durability guarantee after a write returns. [sqflite](https://pub.dev/packages/sqflite) provides transactions. [flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage) provides platform-specific encrypted storage for secrets. |
| Offline models | [Flutter Data](https://pub.dev/packages/flutter_data) watches local models and their relationships while fetching remote data. [Brick](https://pub.dev/packages/brick_offline_first) combines remote providers with SQLite and per-operation policies. Both are worth evaluating when local edits and relationships drive the UI. |
| GraphQL | [graphql_flutter](https://pub.dev/packages/graphql_flutter) connects query and mutation widgets to a client with links and a cache. Optimistic mutations can rebroadcast updated data before the server replies. |

## Which events should be automatic?

These are design recommendations. See the package README
for the implemented API and its limits.

| Event | Recommended behavior and rationale |
| --- | --- |
| First listener, resume or reconnect | Load once, then refresh observed stale reads. [TanStack Query](https://tanstack.com/query/latest/docs/framework/react/guides/important-defaults) distinguishes stale refetch from polling. [connectivity_plus](https://pub.dev/packages/connectivity_plus) warns that a network interface cannot establish server reachability. |
| Timeout or cancellation | Bound the entire operation. Cancel transport when nobody still needs it and ignore late results. Dart's [Future.timeout](https://api.dart.dev/dart-async/Future/timeout.html) allows the source to finish later. |
| Refresh failure | Show permitted data alongside a warning, as in [SWR](https://swr.vercel.app/docs/error-handling). Honor [representation matching](https://www.rfc-editor.org/rfc/rfc9111.html#section-4.1) and [cache directives](https://www.rfc-editor.org/rfc/rfc9111.html#section-5.2.2). Never reuse a no-store response. Validate no-cache before reuse and stale must-revalidate even when offline. |
| Access denied | Hide restricted rows. Use the service's [bearer challenge](https://www.rfc-editor.org/rfc/rfc6750.html#section-3.1) to distinguish insufficient scope from an invalid token. Join renewal by session and check the failed credential version before renewing. |
| Validation error | Use the HTTP status and map known field codes to local messages. The [Problem Details status member](https://www.rfc-editor.org/rfc/rfc9457.html#section-3.1.2) is advisory. |
| Save completes | Refresh only affected active reads, following [RTK Query's invalidation model](https://redux-toolkit.js.org/rtk-query/usage/automated-refetching). A [202 response](https://www.rfc-editor.org/rfc/rfc9110.html#section-15.3.3) means work remains pending. Keep a confirmed save successful if its follow-up GET fails. |
| Save times out | Preserve input and let the user check the server. [HTTP retry guidance](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.2.2) cautions against repeating a non-idempotent request whose outcome is unknown. For eligible reads, respect [Retry-After](https://www.rfc-editor.org/rfc/rfc9110.html#section-10.2.3). |

To evaluate simplicity, give developers the same screen, fixtures and failure
cases with Dio and Flutter primitives, Cached Query and DataX. Rotate the order.
Record time to a correct screen, setup and handwritten code, request counts,
and whether developers predict both timeout outcomes. Check listener counts
after repeated navigation and profile frame times on the same device. The verification topic reports results for the shared read fixture. A developer trial and device profiling remain open.
