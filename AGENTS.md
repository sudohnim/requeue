# Requeue: instructions for agents

Requeue is a macOS menu bar app that keeps a clipboard history and copies text from the screen.
It is a small, local app: memory, storage and latency come before features.

## Domain

Use these words in code, in the interface and in commit messages.

- **Item**: one entry in the history, with a `Kind`: text, code, link, image or file.
- **Clip**: a copy that is not stored yet.
- **Group**: a named, colored set of items. An item is in one group or in none.
- **Main panel**: the panel at the bottom of the screen. It shows the history or one page: the settings or sync.
- **Card**: the view of one item in the main panel. The header color shows the group, and coral means no group. The mark in the header shows the kind.
- **Capture**: a selection on the screen that becomes text or an image.
- **Bar**: the row of icons below a capture.
- **Watcher**: the part that sees a new copy and stores it.

- **Guide**: the window that shows a new person each part of the app. The settings open it again, as "Tutorial".
- **Taco**: the octopus. Taco speaks only in the guide.
- **Relay**: the server in `relay/`. It signs people in and passes sealed items between their Macs.
- **Approved Mac**: a Mac that holds the key of the account, sealed for it by another Mac or opened with the recovery key.
- **Recovery key**: 24 letters and digits that open the account when no approved Mac is left.

There are no pins. A person who wants to keep an item puts it in a group.

These rules must stay true:

- The app never stores a copy that is marked as concealed, transient or automatic, a copy from an ignored app, or its own copy.
- The history has no duplicates. A second copy of the same content moves the item to the front.
- Item ids grow with recency, so a list reads in id order without a sort. A move to the front changes the id, and the `uuid` stays.
- Items in a group do not expire. `Delete All` deletes them too.
- Deleted content leaves the disk: `secure_delete` is on, and image files without an item are removed.
- The app works without an account. It makes no network request until a person signs in.
- Only the groups that a person chooses sync. The rest of the history stays on this Mac. Files never sync, because they are only paths.
- The newest edit of an item or a group wins, and deletions sync.
- A copy and a paste never wait for the relay. Changes wait in the `outbox` table while the relay is away.
- A new Mac needs a code that a person reads on it and types on an approved Mac. The person then confirms on the new Mac.
- The relay never gets readable content or an open key. A sign-in alone does not open the data.
- The app has no Dock icon and does not take the focus from the active app.

## Layout

- `Core/`: the `RequeueCore` library, with no windows. It holds the store, the watcher, the pasteboard code, and text recognition.
- `App/`: the `Requeue` executable, in AppKit.
- `Tests/`: one test target for both.
- `relay/`: the server, in Rust with axum and SQLite. It has its own tests in `relay/tests/`.
- `bin/`: the commands.

Files to know:

- `Core/Store.swift`: the only code that writes SQL for items and groups. Search uses FTS5.
- `Core/Pasteboard.swift`: what the app reads and writes on the pasteboard, the size limits, and the `Watcher`.
- `App/MainPanel.swift`: the panel, tabs, cards, group names and keys.
- `App/SettingsView.swift`: the settings in the panel.
- `App/Guide.swift`: the guide, one step at a time.
- `App/LoginView.swift`: the sign-in page and its buttons.
- `App/Account.swift`: the sign-in through the browser. A link, `requeue://login`, brings a one-time code back.
- `App/Sync.swift`: the sync engine: the event stream, the exchange of changes, and the approval of a Mac. `App/Relay.swift` has its requests.
- `App/SyncView.swift`: the sync page.
- `Core/Changes.swift`: the triggers that write the outbox, and how a change of another Mac reaches the store.
- `Core/Seal.swift`: all encryption: the account key, the recovery key, and the code between two Macs.
- `App/Capture.swift`: the selection, the screenshot, and the bar.
- `App/System.swift`: each macOS call that blocks, needs a permission, or acts outside the app. Tests replace them.
- `App/Theme.swift`: every color, and the octopus.

The app data is in `~/Library/Application Support/Requeue`: `requeue.db`, and `blobs/` with images named by SHA-256.

## Commands

```bash
bin/test                      # all tests, then the line coverage of each file
bin/test --filter endToEnd    # some tests
bin/build                     # a signed release app in build/Requeue.app
bin/launch                    # build, then restart the app
cd relay && cargo test        # the relay tests
cd relay && cargo run         # a local relay on port 8790
cd relay && railway up --service relay --environment staging
```

You need macOS 26 and Xcode with Swift 6.2.
`bin/build` signs with a Developer ID when the keychain has one.
An ad hoc signature works too, but macOS then forgets the permissions after each build.

The relay runs in the Railway project `requeue`, with the environments `staging` and `production`.
Deploy to `staging` first.
Each environment has a volume at `/data` and these variables:

- `RELAY_URL`: the public address, which is also in the callback address of each provider.
- `R2_ENDPOINT`, `R2_BUCKET`, `R2_ACCESS_KEY_ID` and `R2_SECRET_ACCESS_KEY`. The buckets are `requeue-staging` and `requeue-production`.
- `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`.
- `APPLE_CLIENT_ID`, `APPLE_TEAM_ID`, `APPLE_KEY_ID` and `APPLE_PRIVATE_KEY`.

SQLite keeps accounts, devices and the list of items. R2 keeps the sealed content.
Without the R2 variables, the content goes to the volume. `/health` shows which storage is in use.
A provider without its variables shows a page that says that it is not ready.
Never put a secret in the repository.

## Run a test copy

Never test against the real history.
These variables make a separate copy of the app:

- `REQUEUE_HOME`: the data folder. It also selects separate preferences, prints timings, and stops Cmd+V and permission prompts.
- `REQUEUE_BOARD`: the name of a private pasteboard.
- `REQUEUE_OPEN`: what opens at the start: `main`, `settings`, `sync`, `guide0` to `guide5`, or a capture area such as `{{200,300},{400,120}}`.
- `REQUEUE_DARK`: dark mode.
- `REQUEUE_RELAY`: the address of another relay.
- `REQUEUE_KEYS`: lets the test copy take the keyboard. Without it, the person at the Mac can continue to type.

```bash
REQUEUE_HOME=/tmp/requeue REQUEUE_BOARD=requeue.test REQUEUE_OPEN=settings build/Requeue.app/Contents/MacOS/Requeue
```

## Tests

- `CoreTests`, `StoreTests` and `ReaderTests` test `Core/`.
- `AppTests`, `MainPanelTests`, `GuideTests`, `SettingsTests` and `CaptureTests` use the real windows in the test process. They are one serialized suite, because they share one `NSApplication`.
- `EndToEndTests` start the built app and use it through accessibility. They need the Accessibility and Screen Recording permissions, and they are skipped without them.

The aim is full line coverage.
The lines that stay open are the real calls in `App/System.swift` and fallbacks for macOS failures.
A new macOS call that prompts, blocks or leaves the app goes in `App/System.swift`, and `Tests/Stage.swift` gives it a safe replacement.

Wait for a result with `until`, not with a fixed sleep.
Use a fixed sleep only to show that something does not happen.
The tests open windows on the screen for about 30 seconds.

## Performance limits

Measure a release build before you finish a change that can affect these:

| What | Limit |
| --- | --- |
| Memory when idle | 40 MB |
| CPU when idle | 0.1% |
| Main panel opens | 50 ms |
| Search in 100,000 items | 20 ms |
| Text recognition | 300 ms |
| App size | 10 MB |

## Design rules

- Coral `#E4573D` is the only accent. Group colors are the only other strong colors, and no group color can look like coral.
- The octopus is a small sign of the brand. It never covers content or slows a task.
- Settings are one view in the main panel, with no tabs, no separate window and no menu.
- The guide is the only separate window. It leaves room for the main panel below it.
- An icon without a label shows its name on hover, and has an accessibility label.
- Each action works with the keyboard.
- Respect Reduce Motion, light mode and dark mode. Look at both modes before you finish.
- Do not open a dialog from the main panel, because the panel closes when it loses the keyboard. Ask in place.

## How to contribute

1. For a bug, reproduce it first in a test copy of the app. Then add a test that fails.
2. Make the smallest change that solves the problem. Do not add a dependency to the app; it has none.
3. Run `bin/test`. For the relay, run `cargo fmt`, `cargo clippy --all-targets` and `cargo test`. Fix each failure and each warning, also when your change is not the cause.
4. For a visible change, run a test copy and look at it.
5. Update this file and `README.md` when a rule, a command or a feature changes.

Style:

- Four spaces, and lines up to 120 characters.
- A comment only when the code cannot carry the meaning.
- Short interface text: sentence case for settings, and title case for menu items and buttons.
- Show an error through `System.report`. Do not hide it.
- Do not commit, stage or push unless the owner asks for it. Do not add an agent as an author.
