# DataX integration guide

Start with one screen. Create a client for an origin such as `https://api.example.com`. Put any API prefix in the endpoint path, for example `/v1/projects`. A client owns its query registry and optional bearer session. Keep the client alive when switching between screens that should share data.

## Reads and rebuilds

```dart
final projects = api.query(
  '/v1/projects',
  params: {'tag': ['app', 'design'], 'page': 1},
  decode: listOf(Project.decode),
);
final count = projects.select((state) => state.data?.length);
```

The first subscriber triggers a check after the current build. `DataView` subscribes through `ValueListenableBuilder`, swaps subscriptions on updates and releases them on disposal. Construct handles once outside `build`. For search, replace the handle when the search term changes. The last release cancels an unused request and its retry timer. Even a transport that finishes after cancellation cannot publish that result.

Use `ValueListenableBuilder(valueListenable: count, builder: ...)` for a badge. A selector compares the projected value with `==`. An equal count skips the badge update during a refresh. Return immutable data from decoders. `listOf` validates the array and returns an unmodifiable list. Use a stable top-level function or static method for each item.

| Call | When to use it |
| --- | --- |
| `api.query(path, decode: ...)` | Declare a lazy, reusable GET. |
| `query.value` or `query.state.value` | Inspect the current snapshot without subscribing. |
| `await query.refresh()` | Force a GET, joining the current operation if one is running. |
| `await api.get(path, decode: ...)` | Force a one-time GET with the default memory policy. Match an existing query's policy to join its request. |
| `query.invalidate()` | Supersede an earlier result, discard saved state and refresh only if observed. |
| `api.revalidate()` | Check all observed stale queries. |
| `Query(repository.loadProjects)` | Reuse one existing typed loader. The repository controls transport and retry. |
| `query.dispose()` | Release this handle and its waiters. Other handles can keep a shared request alive. |
| `await api.close()` | Stop this client permanently and drain queued storage operations. |

A manual waiter can be cancelled independently.

```dart
final cancel = Cancellation();
final request = projects.refresh(cancel: cancel);
cancel.cancel();
final result = await request;
```

A disposed screen should release its own handles. Keep session-owned handles alive across screens until the session ends. An unobserved client query can be evicted, so use the returned `Result` for a one-time operation. To watch ongoing UI state, subscribe. Standalone `Query` discards late results but cannot stop work inside an arbitrary repository future.

### What the user sees

| State | Default widget | Override |
| --- | --- | --- |
| No value yet | Loading indicator | `loading` |
| First load failed | Error and retry button | `error(context, failure, retry)` |
| Empty iterable or map | Empty message | `empty`, `isEmpty` |
| Data | Your content | `builder(context, value)` |
| Refreshing with permitted content | Progress bar and previous value | `progress` |
| Recoverable failure with content | Warning and age at rebuild | `warning(context, failure, age)` |

Use `isEmpty` for domain objects. Zero and false are valid data. Pass `noContent` for an endpoint that returns an empty body. Invalid JSON maps to `FailureKind.invalid`. A decoder should throw `FormatException` or `Failure(FailureKind.invalid, path: 'name', expected: 'string')` for mismatches. Programming errors such as a bad cast propagate to the caller or Flutter error reporter. A throwing loader must classify its expected failures.

For a scrollable, give the view bounded height and use `RefreshIndicator(onRefresh: projects.refresh, child: ...)`. For a custom layout or a non-Material app use `ValueListenableBuilder` directly. Localize the presentation through the builder callbacks. The defaults are English.

## Request policy and automatic events

```dart
final api = DataX(
  'https://api.example.com',
  reconnect: onlineTransitions,
  onFailure: (failure) => recordFailureKey(failure.messageKey),
  onEvent: (event) => incrementCounter(event.name),
);
```

`onlineTransitions` is an optional `Stream<void>` supplied by the app. Emit a hint when connectivity appears to return. A hint triggers a stale check, and only the response establishes success. Resume and reconnect skip non-transient errors, respect a future retry time and leave a 429 without Retry-After for manual action. App resume is enabled by default once a query is observed. Use `refreshOnResume: false` in a client without a Flutter binding. DataX has no background service.

`onEvent` reports physical requests, retries, renewal, restoration, invalidation, confirmed saves and sign-out. `onFailure` receives the final failure once per operation, excluding cancellation. It does not automatically display a dialog. Keep callbacks nonthrowing and log only safe metadata. Avoid tokens, cookies, request bodies, response text, full URLs and identifiers.

| Trigger | Default |
| --- | --- |
| Connection error, timeout, 408, 502, 503 or 504 | One more GET with random 250–750 ms backoff. |
| 429 | Retry once only with a valid Retry-After value. |
| Valid Retry-After | Take the longer of backoff and server delay. Support seconds or an HTTP date. Expose `retryAt` if the delay will not fit. |
| Bearer invalid_token on a GET | Share one renewal and replay once. Renewal and transient retry spend the same extra attempt. |
| 500, TLS failure, decoding problem, 403 | No automatic retry by default. |
| POST, PUT, PATCH or DELETE | One attempt, including after an authentication error. |

The default total budget is 15 seconds. The default Dio uses a 5-second connection timeout and 10-second receive timeout. One deadline spans the read, optional disk lookup, credential wait and backoff. The native Dio adapter disables redirect following. Browser networking controls redirects and may hide TLS or CORS details. Require a direct, trusted API origin and test browser policies before deploying an authenticated web app.

Pass `policy: const RequestPolicy(retry: false)` to the client or an endpoint to disable automatic replay. `retryStatuses` replaces the eligible status set. A configured `retryDelay` replaces jitter. When integrating with another provider or generated client, enable retries in only one layer. See [HTTP retry semantics](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.2.2) and [Retry-After](https://www.rfc-editor.org/rfc/rfc9110.html#section-10.2.3).

### Bringing your own transport

```dart
final adapter = DioTransport(existingDio);
final api = DataX('https://api.example.com', transport: adapter.send);
```

The app owns an injected Dio. Use a dedicated instance without additional retry, caching or automatic auth interceptors. A custom `Transport` receives a `Request` and a cancellation signal, performs one attempt, and returns a `Reply` for every HTTP status. Register cleanup with `cancel.onCancel` and unregister it in `finally`. Throw a classified `Failure` for known connection errors. See the fake transport in `example/lib/projects.dart`.

## Writes

```dart
final create = Command(() => api.post(
  '/projects',
  body: {'name': nameController.text.trim()},
  decode: Project.decode,
  validation: projectErrors,
  invalidates: [projects],
));
```

Keep `create` for the form's lifetime. A button can observe `create.value.busy` and call `create.run()`. Concurrent calls join the same submission. Dispose the command with the form. Disposal stops notifications. It cannot undo a request accepted by a server.

| Outcome | Application action |
| --- | --- |
| `Ok(value: ...)` | Clear the draft. A later list error leaves the write confirmed. Offer a GET refresh. |
| `Pending()` | Follow the service's documented status endpoint. No automatic invalidation occurs on 202. |
| `Err` with `unknownOutcome` | Keep the draft. Check server state or a client operation ID before retrying. |
| `validation` (400, 422) | Translate allowlisted error codes to field text. Unknown fields need a form-level message. |
| `conflict` or `precondition` (409, 412) | Preserve input and load the current revision. Use `headers: {'If-Match': revision}` when the service supports it. |
| `missing`, `unauthorized`, `forbidden` | Show the appropriate missing-resource or access flow. |
| `cancelled` | Avoid an error banner. Cancellation cannot guarantee the server discarded a write. |

A successful write result requires a final 2xx response and a valid decoder. From 0.1.2, a final 2xx other than 202 invalidates named queries even when decoding fails. Check the refreshed state before resubmitting. A 202 is returned separately. A network failure or timeout during a write yields `unknownOutcome`. For an unexpected success body or a server error, investigate before repeating a non-idempotent operation. DataX never replays writes.

```dart
await api.patch('/projects/7', body: {'name': 'New name'},
  headers: {'If-Match': revision}, decode: Project.decode, invalidates: [projects]);
await api.delete('/projects/7', decode: noContent, invalidates: [projects]);
```

Only named queries in the same client are invalidated. Include every affected list, filtered view or detail. Older in-flight reads cannot become the authoritative result after invalidation. For a deleted detail, close its view or explicitly handle the follow-up 404. The server must still provide its own consistency guarantees.

The validation decoder in `example/lib/projects.dart` accepts a known field and code from a FastAPI-style detail list. The HTTP status controls classification. Avoid displaying arbitrary response text. See [Problem Details](https://www.rfc-editor.org/rfc/rfc9457.html#section-3.1.2).

## Storage and sessions

### Know which clock controls the result

| Setting | Default | Effect |
| --- | --- | --- |
| `CachePolicy.freshness` | 30 seconds | Skip a GET on a fresh subscription or resume. Manual refresh bypasses this. |
| `CachePolicy.retention` | 5 minutes | Evict a registry entry after its last listener and waiter leave. |
| `maxIdleEntries`, `maxIdleBytes` | 50 and 4 MiB | Remove least recently used idle entries to meet both limits. Bytes measure UTF-8 response bodies, excluding object and index overhead. |
| `CachePolicy.disk(..., maxAge: ...)` | Disabled | Explicit maximum age for offline access to approved public data. |

A mounted view may keep an existing permitted value through a transient failure. A new subscription to stale memory-only data requires another GET. No-store prevents reuse after release. No-cache requires revalidation. Stale must-revalidate cannot be used as offline fallback. Unknown Vary dimensions, invalid age metadata and Vary * disable reuse. DataX limits freshness using Age, Date, max-age and Expires. An eligible ETag adds If-None-Match. A matching 304 reuses the decoded value and updates metadata. A 304 without a usable validator may trigger one unconditional GET within the same budget. These rules are a conservative REST subset of [HTTP caching](https://www.rfc-editor.org/rfc/rfc9111.html), with no shared proxy or general-purpose HTTP cache.

The key includes the origin, scope, tenant, verb, resolved path and ordered query string, sorted representation headers including locale, schema and request/cache policies. Changing policy creates a new entry. The in-memory key also distinguishes type and decoder. Pass non-secret parameters and representation headers. Never put credentials, personal data or sensitive filters into persistent keys. Use a new schema when changing the persisted decoder. Each scope should have one active writer.

### Optional adapters

Add the storage companion to an existing DataX app.

```sh
flutter pub add datax_storage
```

Import `package:datax_storage/datax_storage.dart` and initialize Flutter bindings before using plugins. See the companion package README for target-specific setup.

```dart
WidgetsFlutterBinding.ensureInitialized();
final preferences = Preferences(SharedPreferenceStore());
final compact = await preferences.openBool('projects.compact', initial: false);
final saved = await compact.set(true);
```

`compact` is a `ValueListenable<bool>`. Inspect `compact.warning` after restoration. An absent value uses the default. A failed read does not write anything. Each key queues writes, publishes acknowledged values and preserves the previous value if the adapter throws. Acknowledgment from [SharedPreferencesAsync](https://pub.dev/packages/shared_preferences) does not guarantee durability. `compact.reset()` removes the key. Close the owner with `await preferences.close()`. For a short-lived selection use Flutter's `ValueNotifier`.

```dart
final storage = await SqliteCacheStore.open();
final publicApi = DataX('https://api.example.com', storage: storage);
final projects = publicApi.query(
  '/public/projects',
  decode: listOf(Project.decode),
  cache: const CachePolicy.disk(
    schema: 'public-projects.v1',
    maxAge: Duration(hours: 1),
  ),
);
```

Disk persistence stores the original validated JSON, including fields ignored by a decoder. Use only for public responses approved for offline display. Private responses and responses with visible Set-Cookie headers are excluded from disk. An authenticated DataX client rejects disk policies. A malformed row is removed in isolation. A failed cache write leaves the network value available with a storage warning. The SQLite adapter replaces a row transactionally. There is no automatic total disk quota. Expired rows are discarded on lookup. Clear retired scopes. Close the client before `await storage.close()`. For tests use `MemoryCacheStore` and `MemoryPreferences`.

### Signing in and out

```dart
final store = SecureCredentialStore(sessionKey);
final credentials = await store.read();
if (credentials == null) return;

final api = DataX(
  'https://api.example.com',
  scope: sessionKey,
  auth: AuthSession(credentials, store: store, renew: refreshWithSeparateClient),
  onEvent: (event) {
    if (event == DataEvent.signedOut) showSignIn();
  },
);
```

Use an opaque, unique session key for each login. Save the initial credential pair after sign-in. Supply an isolated renewal function that returns `Credentials` including any rotated refresh token. Give that function a transport deadline of its own. Throw `Failure(FailureKind.unauthorized)` for a definitively invalid grant or `Failure(FailureKind.network)` for a temporary outage. A request timing out stops waiting for the shared renewal. Another request in that session may still need it.

A session binds once to a single HTTPS origin. The default rule recognizes a 401 Bearer invalid_token challenge. Override `expired` only for a known server contract. A version stamp prevents a late 401 from renewing a replaced token. The replacement is published after the store acknowledges it. A repeated denial ends automatic recovery. Use a separate client for sign-in and refresh. See [Bearer token usage](https://www.rfc-editor.org/rfc/rfc6750.html#section-3.1).

Call `await api.logout()` before switching accounts. It closes access synchronously, cancels operations, signals sign-out once and attempts scoped cleanup. A cleanup failure throws `FailureKind.storage` wrapped in a `Failure`. Keep the old namespace inaccessible and retry cleanup through the underlying store. Create a new client and scope for the next account. An ordinary `close()` preserves saved data and credentials.

## Adopting DataX incrementally

1. Wrap one existing typed repository call in a standalone `Query`. Move ownership outside `build`.
2. Use `DataView` for the list and `select` for the badge. Simulate a successful response followed by a timeout.
3. Move to a session client for shared keys, recovery policies and targeted invalidation. Choose one cache and one retry owner.
4. Add a `Command` for each independent form action. Preserve the draft on failures. Verify the service's write contract before automating anything else.
5. Enable persistence only after reviewing the full response, scope and maximum allowed age. Test a cold launch and sign-out on the actual target platform.
