# How Codeword is built

For people who want to read, build or check the code. The engine has run only on simulated phones, the Bluetooth code has never run on a phone, and nobody outside has reviewed its security. Do not rely on it for real secrets.

| Folder | What it is |
|---|---|
| `core` | Encryption, contacts, groups, Bluetooth mesh routing, files, PIN vault, threat scanner, Nostr and satellite adapters |
| `relay` | A small mailbox server for the internet path. It sees only encrypted packets |
| `directory` | The username server |
| `server` | `codeword-server`, one program with both for people who run their own. Start with its README |
| `sim` | Simulated phones and the tests |
| `node` | The engine as Kotlin and Swift call it: link handling, storage, commands, with a simulated faulty radio |
| `voice` | Turns voice notes into text on the phone, with TinyASR |
| `tool` | `codeword-mcp`, for people who connect their own AI tool. Start with its README |
| `flutter/app` | The app |
| `flutter/mesh_ble` | The Flutter Bluetooth library and test app. Start with its README |
| `flutter/checks` | Compiles the phone code and runs both bridges on Linux |
| `nostr-check` | Tests the Nostr adapter against independent Nostr software |

    ./run-on-mac.sh                                         # runs the app from a Mac
    cargo test                                              # all tests
    # One person's whole way through the app, with the real engine and servers:
    cargo build --release -p mesh-node -p mesh-relay -p codeword-directory -p codeword-server
    (cd flutter/app && flutter test test/journey_test.dart test/private_test.dart)
    cargo run --release -p mesh-sim --example compare       # compares relay methods
    cargo run -p mesh-relay -- 127.0.0.1:8787               # starts a relay

## Telling a closed iPhone about a message

iOS lets no app keep a connection open once it is closed, so the relay can ask Apple to show a notice. Everyone gets the same
one: "New message". Apple learns that a phone got something, and when. The relay learns which mailboxes belong to one phone, and
which packets hold something a person wrote. Anyone can switch this off in Settings. On Android the app keeps running and needs none of it.

To run your own relay with this, set `APNS_KEY` (what is in the .p8 file), `APNS_KEY_ID`, `APNS_TEAM` and `APNS_APP` (the app's
bundle ID, here `dev.codeword`). The workflow `google-play.yml` builds and signs the file for Google Play. The workflow `testflight.yml` signs the app and sends it to TestFlight; its first lines name the secrets it needs.

Cryptography: vodozemac (Double Ratchet) inside an outer envelope of X25519 and ML-KEM-1024 (libcrux), HKDF and HMAC
with SHA-512, and ChaCha20-Poly1305. Bluetooth links use Noise NN. The envelope and the way these parts are combined are
this project's own design and need an outside audit.

Licence: Apache-2.0.

## Moving to a new phone

`node/src/moving.rs`. Both phones need internet, and each scans a code from the other's screen.

1. The new phone shows its public key. The old one checks the PIN, scans it, and shows its own key, 32 random bytes and the relay's address. The new phone scans that. Both derive the keys from the key exchange and the random bytes, so someone at the relay, or with a picture of only the first code, has nothing to open it with. Someone who photographs the second code still lacks the new phone's private key.
2. Everything goes through the relay in pieces. Each piece has its own key and its own random-looking place, so the relay cannot tell that pieces belong together by their names. It does see addresses, sizes and times.
3. The new phone has to confirm that it stored everything. Only then does the old one write down that it gives the account away, and sends the last key. From there the old phone never sends as this account again, and erases itself when the new one answers.

From then on each phone repeats its last word, first after a minute and later every hour, until it hears the answer. That covers a relay that loses something, a phone that is off for days, and restarts. The old phone cannot answer once it is erased, so the new one repeats "done" for a month.

Until step 3 either side can cancel and nothing is lost. After it, only the new phone can use the account, and it can once the last key reaches it. If the old phone is erased or broken before that, the account is gone, except for what the recovery key brings back. The tests in `node/tests/radio.rs` stop either phone at every step, and make the relay lose the last words. An offer runs out after ten minutes.

The PIN, groups, username, files, pinned chats and waiting messages move. The decoy PIN, Face ID or fingerprint, and the language for voice notes do not.

## Private servers

`server`. A private server is the relay and the username server behind one secret key, which is the first part of every path:
`https://host/KEY/...`, and `https://host/KEY/names/...` for usernames. Without the key every path answers 404. The join code is
`codeword-server:` and that address. A phone uses one server at a time. Recovery backups and the codes for linking a device and
moving to a new phone carry the address, so these stay on the same server.

Because the key is in the path, whatever stands in front must not log paths. The app takes only `https://` addresses, and plain `http://` for
127.0.0.1 and localhost in tests. Connections are limited in number (`Options::connections`, `Options::per_address`), and one
that has not asked for anything under the key within 20 seconds is closed.

The workflow `server.yml` builds it for Linux, Windows and Mac, and follows the steps in `server/README.md` on each.

## Versions

Packets carry a version, and both phones need the same one. Version 2 also locks the version and expiry inside the packet's seal. It does not talk to version 1.
