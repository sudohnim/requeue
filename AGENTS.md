# Requeue: instructions for agents

Requeue is a macOS menu bar app that keeps a clipboard history and copies text from the screen.
It is a small, local app: memory, storage and latency come before features.

## Domain

Use these words in code, in the interface and in commit messages.

- **Item**: one entry in the history, with a `Kind`: text, code, link, color, image or file.
- **Clip**: a copy that is not stored yet.
- **Group**: a named, colored set of items. An item is in one group or in none.
- **Main panel**: the panel at the bottom of the screen. It shows the history or the settings.
- **Card**: the view of one item in the main panel.
- **Capture**: a selection on the screen that becomes text or an image.
- **Bar**: the row of icons below a capture.
- **Watcher**: the part that sees a new copy and stores it.

There are no pins. A person who wants to keep an item puts it in a group.

These rules must stay true:

- The app never stores a copy that is marked as concealed, transient or automatic, a copy from an ignored app, or its own copy.
- The history has no duplicates. A second copy of the same content moves the item to the front.
- Item ids grow with recency, so a list reads in id order without a sort. A move to the front changes the id, and the `uuid` stays.
- Items in a group do not expire. `Delete All` deletes them too.
- Deleted content leaves the disk: `secure_delete` is on, and image files without an item are removed.
- The history stays on this Mac. The app makes no network request.
- The app has no Dock icon and does not take the focus from the active app.

## Layout

- `Core/`: the `RequeueCore` library, with no windows. It holds the store, the watcher, the pasteboard code, and text recognition.
- `App/`: the `Requeue` executable, in AppKit.
- `Tests/`: one test target for both.
- `bin/`: the commands.

Files to know:

- `Core/Store.swift`: the only code that writes SQL for items and groups. Search uses FTS5.
- `Core/Pasteboard.swift`: what the app reads and writes on the pasteboard, the size limits, and the `Watcher`.
- `App/MainPanel.swift`: the panel, tabs, cards, group names and keys.
- `App/SettingsView.swift`: the settings in the panel.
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
```

You need macOS 26 and Xcode with Swift 6.2.
`bin/build` signs with a Developer ID when the keychain has one.
An ad hoc signature works too, but macOS then forgets the permissions after each build.

## Run a test copy

Never test against the real history.
These variables make a separate copy of the app:

- `REQUEUE_HOME`: the data folder. It also selects separate preferences, prints timings, and stops Cmd+V and permission prompts.
- `REQUEUE_BOARD`: the name of a private pasteboard.
- `REQUEUE_OPEN`: what opens at the start: `main`, `settings`, or a capture area such as `{{200,300},{400,120}}`.
- `REQUEUE_DARK`: dark mode.
- `REQUEUE_KEYS`: lets the test copy take the keyboard. Without it, the person at the Mac can continue to type.

```bash
REQUEUE_HOME=/tmp/requeue REQUEUE_BOARD=requeue.test REQUEUE_OPEN=settings build/Requeue.app/Contents/MacOS/Requeue
```

## Tests

- `CoreTests`, `StoreTests` and `ReaderTests` test `Core/`.
- `AppTests`, `MainPanelTests`, `SettingsTests` and `CaptureTests` use the real windows in the test process. They are one serialized suite, because they share one `NSApplication`.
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

- Coral `#E4573D` is the only accent. Group colors are the only other strong colors.
- The octopus is a small sign of the brand. It never covers content or slows a task.
- Settings are one view in the main panel, with no tabs, no separate window and no menu.
- An icon without a label shows its name on hover, and has an accessibility label.
- Each action works with the keyboard.
- Respect Reduce Motion, light mode and dark mode. Look at both modes before you finish.
- Do not open a dialog from the main panel, because the panel closes when it loses the keyboard. Ask in place.

## How to contribute

1. For a bug, reproduce it first in a test copy of the app. Then add a test that fails.
2. Make the smallest change that solves the problem. Do not add a dependency; the app has none.
3. Run `bin/test`. Fix each failure and each warning, also when your change is not the cause.
4. For a visible change, run a test copy and look at it.
5. Update this file and `README.md` when a rule, a command or a feature changes.

Style:

- Four spaces, and lines up to 120 characters.
- A comment only when the code cannot carry the meaning.
- Short interface text: sentence case for settings, and title case for menu items and buttons.
- Show an error through `System.report`. Do not hide it.
- Do not commit, stage or push unless the owner asks for it. Do not add an agent as an author.
