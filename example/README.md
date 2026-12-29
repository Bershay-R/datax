# DataX Projects

Run `flutter pub get` and `flutter run -d chrome` here. You can also use a configured Android target. The default mode talks to an in-memory demo server in `lib/projects.dart`.

1. The count and list both observe one GET. Inbox and Release appear.
2. Tap **Refresh**. The demo disables automatic retries so you can see a timeout alongside the same rows. Pull down or tap **Refresh** to recover.
3. Enter a two-letter name and press **Create**. The draft stays editable with a field error. Try a longer name. A successful POST triggers one list refresh.
4. Open **Demo options** and choose **Lose next save response**. Create a project. The server accepts it, but the client cannot confirm that. Refresh to check the list before sending another POST.

For your own server, run `flutter run --dart-define=API_ORIGIN=https://api.example.com` with the origin replaced. This enables real GET and POST operations and the default GET retry policy. Use a test service where writes are safe. GET /projects should return a JSON array of objects with nonempty string names. POST /projects receives `{"name":"Release"}` and should return a created object. Configure CORS on a web backend. The demo does not send credentials.

Run `flutter test` to exercise the fixture and widgets.
