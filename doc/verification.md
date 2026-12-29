# Verification and comparisons

The local environment was Flutter 3.50.4 stable and Dart 3.14.4 on Linux x64. The original 0.1.0 device results below used this toolchain.

## Reproduce the checks

```sh
flutter pub get
dart format --output=none --set-exit-if-changed lib test example/lib example/test packages/datax_storage/lib packages/datax_storage/test packages/datax_storage/tool packages/datax_storage/example benchmark/test benchmark/profile
flutter analyze
flutter test
(cd example && flutter pub get && flutter analyze && flutter test && flutter build web --release)
(cd example && flutter build apk --debug)
(cd packages/datax_storage && flutter pub get && flutter analyze && flutter test)
bash packages/datax_storage/tool/check_restart.sh
(cd benchmark && flutter pub get && flutter analyze && flutter test)
dart doc --validate-links
dart pub publish --dry-run
# Stage the companion outside the core package exclusion rules.
stage=$(mktemp -d)
git archive HEAD:packages/datax_storage | tar -x -C "$stage"
(cd "$stage" && dart pub publish --dry-run)
```

The core tests exercise two-view sharing, replacement and cancellation, application resume, reconnect hints, refresh failures, HTTP directives, deadlines, 401 races, typed decoding, command submission, preferences and 50 navigation cycles. The loopback test uses Dio against a real local HTTP server. It checks GET, JSON POST and refusal of a redirect. Mocked responses exercise other failure modes.

The demo widget tests cover the count and list, pull-to-refresh, field errors and the distinction between a failed refresh after a successful save and an unconfirmed save. The release web build was inspected at 412 × 820 in Chrome. The Android debug APK compiled locally. A separate profile build ran on a physical phone as described below. The SQLite FFI suite reopens a real database in Linux. The restart script seeds it in one test process and restores it during a timeout in another. The host tests use mock platform backends for preferences and secure storage. All 42 tests and the two separate SQLite restart checks passed.

## A repeatable read comparison

The checkout contains `benchmark/test/comparison_test.dart`, a Flutter widget fixture with the same Dio interceptor, endpoint, two consumers, list decoder, no persistent storage and three responses. Each attempt waits 10 ms on a virtual clock. The second attempt returns 503 with an empty body. The first and third return two project names in a 37-byte JSON body. DataX has its extra GET disabled for this comparison so the 503 is visible in all three cases.

| Implementation | First mount, two widgets | Extra GETs on warm remount | Failed refresh | Recovery | Response body bytes |
| --- | ---: | ---: | --- | --- | ---: |
| Dio 5.12.0 and ValueNotifier | 1 | 0 | Rows and warnings | Warnings clear | 74 |
| Cached Query Flutter 3.4.1 with Cached Query 3.7.1 | 1 | 0 | Rows and warnings | Warnings clear | 74 |
| DataX 0.1.0 | 1 | 0 | Rows and warnings | Warnings clear | 74 |

Each version used three attempts in total. The controller or query survived the warm remount. The byte count excludes headers and transport framing. This test measures observable behavior. It cannot establish the fastest library or the easiest API.

For orientation, the formatted implementation classes in `benchmark/profile/screens.dart` occupy 35, 14 and 20 nonblank lines respectively. These counts exclude the shared harness, decoder, view function and endpoint. Dio and Cached Query use an additional shared loader in the endpoint. DataX includes the Dio adapter and retry override in its class. The counts should not be used to rank complete applications.

The research topic describes a separate overlapping-invalidation probe against Cached Query. The DataX regression test in `test/query_test.dart` starts a GET, confirms a POST, loads the current value, then finishes the old GET. The earlier waiter receives cancellation and the current value stays visible.

## Android device profile

One profile-mode run on 29 December 2026 used a V2206 running Android 14 with a 60 Hz display. The three implementations shared the same offline Dio fixture and rendered 2,000 names with a lazy list. Each performed seven reads including one simulated 503, with 281,346 JSON body bytes in total. After warm-up, the fixture scrolled for three seconds while requesting six refreshes. See the [profile harness](https://github.com/Bershay-R/datax/tree/main/benchmark/profile) and [reproduction steps](https://github.com/Bershay-R/datax/blob/main/benchmark/README.md).

| Implementation | Recorded frames | 95th percentile build | 95th percentile raster | Frames over stage budget |
| --- | ---: | ---: | ---: | ---: |
| Dio and ValueNotifier | 133 | 3.565 ms | 5.414 ms | 0 |
| Cached Query | 191 | 5.347 ms | 4.887 ms | 0 |
| DataX | 192 | 5.020 ms | 4.507 ms | 0 |

A frame counts as over budget when its build or raster duration exceeds 16.67 ms. The callback measured individual Flutter stages. It cannot establish the number of missed display deadlines. Sample sizes differed, run order was fixed and the test used one device. Treat these as smoke-test measurements.

After a force-stop and relaunch, the app restored its boolean preference, displayed the SQLite snapshot during a simulated timeout, checked both rotated synthetic tokens in platform secure storage, and verified their removal. The temporary app was uninstalled.

## Further validation

Run a small developer trial with the same list, form and failure conditions. Vary which library is tried first. Record time to a correct screen, setup, incorrect retries and misunderstandings of old data. Repeat device checks across deployment targets and with an authorized test backend. No external developer usability trial or real account sign-in to an application backend was performed.

The source, device profiling entry point and comparison tests are available in the [DataX repository](https://github.com/Bershay-R/datax). The verification commands use a publication dry run.

## Patch verification for datax 0.1.2 and datax_storage 0.1.1

[GitHub Actions](https://github.com/Bershay-R/datax/actions/runs/52437699279) passed on Flutter 3.44.0 and stable. The workflow tests core, the example, storage against the local core, and SQLite in two separate processes. On Flutter 3.50.4 the 37 core tests passed separately with Dio 5.9.0 and 5.12.0. The four storage tests also passed with hosted datax 0.1.0. The example passed four tests and a release web build. All three comparison tests passed.

Regression cases cover a malformed 201 response after a write, foreign and local invalidation targets with identical keys, a decoder cast on an old disk row, mutable retry status sets, idle eviction and binary SQLite values. An incompatible snapshot is a cache miss. Keep changing the schema identifier when changing models.

The idle cache now updates a byte counter on admission and removal. This avoids a scan of all idle entries on each release. A matching HTTP 304 reuses the original byte count, avoiding a UTF-8 conversion of the full response. Neither change removes initial JSON decoding costs. Large responses still need profiling in the target app.

A new ARM64 profile build ran on the V2206 with the same simulated 2,000-row workload. Each implementation received 281,346 bytes in seven attempts. The temporary app restored the SQLite snapshot, preference and rotated credentials after a force-stop and was uninstalled. These are single-run measurements with different sample counts. They do not establish a speed ranking or a change from the earlier release.

| Implementation | Frames | Build p95 | Raster p95 | Frames over stage budget |
| --- | ---: | ---: | ---: | ---: |
| Dio and ValueNotifier | 186 | 4.496 ms | 3.283 ms | 0 |
| Cached Query | 190 | 4.264 ms | 3.103 ms | 0 |
| DataX 0.1.2 | 185 | 4.988 ms | 2.966 ms | 0 |
