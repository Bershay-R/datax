# Projects read comparison

Run `flutter pub get` and `flutter test` in this directory. The widget fixture mounts two consumers for one list, remounts a warm view, injects a 503 and checks recovery. Dio, Cached Query and DataX receive the same response bytes through a Dio interceptor. The fixture uses virtual time.

## Device profile

The entry point `profile/main.dart` is designed for an isolated test app. It writes synthetic credentials, a boolean setting and a SQLite snapshot in that app's private storage. Use a new application ID for a disposable build. No API credentials or server are needed.

From a clean checkout, use an Android device and a separate temporary project.

```sh
work=$(mktemp -d)
flutter create --platforms=android --org dev.datax --project-name datax_profile "$work"
cp benchmark/profile/*.dart "$work/lib/"
cd "$work"
flutter pub add datax datax_storage dio cached_query_flutter
flutter run --profile
```

The first run warms up each screen, then records Flutter frame timings for a 2,000-row list during scrolling and six manual refreshes. Look for the three `DXPROFILE` JSON lines followed by `DXPROFILE seeded`. Stop the app completely and start the same installed build again. On the second launch `DXPROFILE restored` confirms that the SQLite result survived a timed-out read, the preference restored, and the rotated credential pair could be read and cleared. Remove the test app after the run.

Use local path dependencies for both DataX packages with a root DataX path override to test unreleased code. Keep the same test build and device conditions for each implementation. Read the [results and limitations](../doc/verification.md) and the [package comparison](../doc/research.md).
