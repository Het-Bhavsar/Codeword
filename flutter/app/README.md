# The chat app

Flutter screens over `mesh_ble`. Build the engine first with `../mesh_ble/build-rust.sh android` or `ios`, then `flutter run`.

- `lib/store.dart` holds the chats and talks to the engine. It saves them through the engine, so they sit behind the PIN.
- `flutter test` runs the app against a made-up phone. `flutter test test/shots.dart --update-goldens` draws the screens into `test/shots/`.

Not built yet: scanning QR codes, voice notes, sending files other than photos, opening links and files, calls.
