![DataX — Reactive REST for Flutter with typed queries, shared GETs, caching, retries, resume refresh, reactive widgets, configurable token refresh, duplicate submission protection and optional offline reads](https://raw.githubusercontent.com/Bershay-R/datax/v0.1.1/doc/images/datax.png)

Declare a typed REST read once. Use it for the list, its count and the refresh button. DataX owns the request while Flutter owns the widgets.

```dart
final api = DataX('https://api.example.com');
final projects = api.query('/projects', decode: listOf(Project.decode));

DataView(
  query: projects,
  builder: (_, items) => ProjectList(items),
)
```

The two outcomes worth testing first are a failed refresh and an unconfirmed save. On a temporary read failure, a mounted view can show permitted rows with a warning. If a POST times out, DataX returns `FailureKind.unknownOutcome` and sends **no automatic second POST**.

Licensed under the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0).

## Install

```sh
flutter pub add datax
```

The screen below uses [Material UI](https://pub.dev/packages/material_ui). Add it directly to your app with `flutter pub add material_ui` if you use its widgets. The optional `datax_storage` companion supplies platform adapters. Token refresh requires a configured session. The core needs no database or code generation.

[Integration guide](https://github.com/Bershay-R/datax/blob/main/doc/guide.md) · [Example app](https://github.com/Bershay-R/datax/tree/main/example) · [Research](https://github.com/Bershay-R/datax/blob/main/doc/research.md) · [Verification](https://github.com/Bershay-R/datax/blob/main/doc/verification.md)

## Try the demo

To try the demo locally, run the following commands with Flutter installed.

```sh
git clone https://github.com/Bershay-R/datax.git
cd datax/example
flutter pub get
flutter run -d chrome
```

The demo needs no server, API key or code generation. Press **Refresh** twice to see failure and recovery. Open **Demo options** to simulate a lost save response. See `example/lib/main.dart` for a complete screen.

## Use it in an existing app

DataX requires Dart 3.12 or later in the 3.x series and Flutter 3.44 or later. Version 0.1.2 supports Dio 5.x starting at 5.9.0.

Here is a complete screen for a JSON array such as `[{"name":"Inbox"}]`. Supply your server origin. The decoder checks the JSON shape before the widget sees any data.

```dart
import 'dart:async';

import 'package:datax/datax.dart';
import 'package:material_ui/material_ui.dart';

String projectName(Object? row) => switch (row) {
  {'name': String name} => name,
  _ => throw const FormatException(),
};

class Projects extends StatefulWidget {
  const Projects({super.key});

  @override
  State<Projects> createState() => _ProjectsState();
}

class _ProjectsState extends State<Projects> {
  final api = DataX('https://api.example.com');
  late final projects = api.query('/projects', decode: listOf(projectName));

  @override
  Widget build(BuildContext context) => Scaffold(
    body: DataView(
      query: projects,
      empty: (_) => const Center(child: Text('No projects yet')),
      builder: (_, names) => RefreshIndicator(
        onRefresh: projects.refresh,
        child: ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          itemCount: names.length,
          itemBuilder: (_, i) => ListTile(title: Text(names[i])),
        ),
      ),
    ),
  );

  @override
  void dispose() {
    projects.dispose();
    unawaited(api.close());
    super.dispose();
  }
}
```

In a signed-in app, keep one client per session and pass it to screens. Only the owner closes it. No global initialization, router or state manager is required.

## What happens automatically

| Event | DataX behavior |
| --- | --- |
| First listener | Checks memory and any approved disk snapshot, then starts a GET when needed. |
| Another listener or tap during a read | Joins the existing request for that key. |
| Last listener and waiter leave | Cancels unused work and starts idle retention. |
| Resume or a supplied reconnect signal | Checks observed stale queries. |
| Temporary GET failure | Allows one extra attempt within 15 seconds. Honors valid Retry-After delays. |
| Refresh fails | Keeps permitted content for transient failures. Authorization denial removes it. |
| Final 2xx write except 202, even if decoding fails | Invalidates the queries you name, cancels older reads and refreshes active views. |
| Accepted or uncertain write | Returns `Pending` for 202 or an explicit failure on timeout. Leaves the draft with the app. |
| Logout | Stops work immediately and attempts to clear the session's saved state. |

## Common operations

```dart
final result = await api.get('/projects/7', decode: projectName);
final count = projects.select((state) => state.data?.length);
final save = Command(() => api.post(
  '/projects',
  body: {'name': 'Release'},
  decode: projectName,
  invalidates: [projects],
));
final outcome = await save.run();
save.dispose();
```

`Query`, its projections and `Command` work with `ValueListenableBuilder`. Declare them outside `build`. Use `Query(() => repository.listProjects())` to start with an existing repository. The standalone wrapper shares work within that instance and leaves HTTP policy to the repository.

Offline snapshots are **off by default**. Install `datax_storage` for SQLite, SharedPreferencesAsync and secure credential adapters. The core includes memory implementations for testing. See the storage and sessions section of `doc/guide.md` before enabling disk access.

## Verification and scope

![Android profile comparing Dio with ValueNotifier, Cached Query and DataX. All recorded build and raster stages stayed within 16.67 ms.](https://raw.githubusercontent.com/Bershay-R/datax/v0.1.1/doc/images/profile.png)

[Read the measurements and test method](https://github.com/Bershay-R/datax/blob/v0.1.1/doc/verification.md). The benchmark used simulated responses on one phone.

Run `flutter analyze`, `flutter test` and `dart doc --validate-links` at the package root. Run `flutter pub get`, `flutter analyze` and `flutter test` in `example`, `packages/datax_storage` and `benchmark` for their separate checks. The comparison fixture lives in the GitHub checkout.

This version targets REST screens. Offline write queues, automatic conflict merging, pagination controllers, WebSockets and background synchronization are outside its scope. The notes in `doc/verification.md` describe the tested environments, comparison fixture and Android profile results.
