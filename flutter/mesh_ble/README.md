# mesh_ble

Encrypted messages between phones, for Flutter. Text goes over Bluetooth with no
internet; text and files go through a relay when there is some. No third-party
Bluetooth package.

| Part | Where | Job |
| --- | --- | --- |
| Dart | `lib/` | Commands and events for the screens |
| Kotlin | `android/` | Android Bluetooth, background service, storage key |
| Swift | `ios/` | iPhone Bluetooth, relaunch in the background, storage key |
| Rust | `../../node`, `../../core` | Encryption, relaying, link handling |

The radio and the engine run outside Flutter, so they keep relaying when the
screens are closed.

## Run the test app

    ./build-rust.sh android     # or: ios (Mac with Xcode)
    cd example && flutter run --release

The Android test app must always be signed with the same key (`~/.android/debug.keystore`),
or phones refuse the update. This one is a test key, never for the real app.

Start it on two phones. On the first tap **Copy invitation** and send it to the
second. There tap **Paste card**, and send the answer back. Paste that on the
first. **Copy log** gives the times of every radio event, for the locked tests.

## Test on real phones first

Nothing here has run on a phone yet. In this order:

1. Two phones, both open: does a message cross, and how fast?
2. Android locked for 1 hour, then for a night. Some makers stop background
   apps even with the notice showing.
3. iPhone locked next to an open Android, then a locked Android.
4. Two iPhones, both locked. This may not work at all: iOS hides the service id
   of a background app from everything except iPhones scanning for it.
5. iPhone restarted and not yet unlocked. It cannot read its keys until then.
6. iPhone with the app swiped away. iOS does not relaunch such an app.

7. A locked app (PIN set, then **Lock**): does the alert come, and does the
   message appear after **Unlock**?
8. **Set relay** with an `https://` address, then **Test file**. Both systems
   refuse plain `http://` by default.

## PIN and storage

- `state` holds the keys for receiving and relaying, under the phone's hardware
  key. It opens without the PIN, or a locked phone could not receive.
- `vault` holds the chats and the key to sealed messages, under the PIN as well.
- `bulk` holds other people's packets and files still to upload.
- So someone who breaks into a seized phone's hardware key, without the PIN, gets
  the contact names and can receive future messages. Past chats stay closed, as
  long as the PIN is hard to guess. Use more than 4 digits.
- After 5 wrong PINs each try waits longer, up to an hour. The wait goes by the
  phone's clock, so a person who can change the clock can skip it.
- The decoy PIN opens an empty app. **Copy log** in the test app still shows
  message times; the real app must not have it.

## Limits

- The app must save its chats with `saveChats`, then `acknowledge`.
- iOS gives a background app about 10 seconds at a time, so a big file may need
  the app open. There is no push service, so with Bluetooth quiet, a closed iPhone
  app fetches nothing from the relay.
- The relay sees your internet address. Tor is not built.
- The service id is fixed, because iOS needs one to scan in the background. So
  anyone nearby can tell that a phone runs this app, though not whose it is.
- `../checks` compiles the native code and runs both bridges on Linux. The Apple
  check uses hand-written stand-ins, so Xcode may still find errors.
