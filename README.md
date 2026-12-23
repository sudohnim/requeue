<p align="center"><img src="docs/icon.png" width="96" alt="The Requeue octopus"></p>

# Requeue

Requeue keeps what you copy, and copies what you cannot select.

It is a clipboard history and a screen text reader in one small macOS app.
It lives in the menu bar, has no Dock icon, and keeps all of your data on your Mac.

![The main panel, with cards in colored groups](docs/main.png)

## What it does

- **Keeps your copies.** Text, code, links, images and files show as cards, newest first.
- **Finds them fast.** Click the magnifying glass and type. Search stays below 20 ms with 100,000 items.
- **Copies text from the screen.** Select an area of a video, a picture or a scanned page, and its text is on your clipboard. It reads QR codes too.
- **Groups what you want to keep.** Each group has a name and a color, and its items never expire.
- **Stays out of the way.** It uses less than 40 MB of memory.

## Install

There is no download yet, so you build it.
You need macOS 26 and Xcode 26.

```bash
git clone https://github.com/sudohnim/requeue.git
cd requeue
bin/launch
```

This builds `build/Requeue.app` and starts it.
Taco the octopus says hello and shows you each part.
To see the guide again, open the tutorial in the settings.
After that, Taco lives in the menu bar.

macOS asks for two permissions when you first need them:

- **Accessibility** lets Requeue paste into the active app. Without it, Requeue copies the item, and you press Cmd+V.
- **Screen Recording** lets Requeue read the area that you select.

## Use it

| Press | To |
| --- | --- |
| Cmd+Shift+V | Open or close the main panel |
| Cmd+Shift+2 | Copy text or an image from the screen |

You can change both shortcuts in the settings.

In the main panel:

| Press | To |
| --- | --- |
| Arrow keys | Select a card |
| Return | Paste the card |
| Shift+Return | Paste without the style |
| Cmd+1 to Cmd+9 | Paste one of the first nine cards |
| Cmd+C | Copy the card |
| Cmd+G | Add the card to a group |
| Tab | Go to the next group |
| Cmd+Delete | Delete the card |
| Cmd+, | Open the settings |
| Cmd+F | Open the search |
| Esc | Close the search, then the panel |

Right-click a group to change its color or name, or to delete it.

After you copy from the screen, move the pointer over the selection.
Three icons show below it: text, image, and add to group.

## Settings

![The settings in the main panel](docs/settings.png)

Click the gear in the main panel.
Requeue deletes items after 30 days, unless they are in a group.
You can change that time, ignore some apps, stop new copies, or delete everything.

## Sync

You can keep groups equal on up to ten Macs.

1. Open the settings, then Sync, and sign in.
2. Save the recovery key in your password manager.
3. Turn on each group that you want on all your Macs.
4. Sign in on your other Mac. It shows a code.
5. Press Add next to that Mac on the first one, and type the code.

Your Mac encrypts each item before it leaves, so the server cannot read it.
If you lose all your Macs, the recovery key opens your groups again. Without it, nobody can open them.
Files do not sync, because Requeue keeps only their location.

## Privacy

Requeue needs no account and has no analytics.
It uses the network only if you sign in, and then it sends only the groups that you choose.
It skips copies that password managers mark as private, and it ignores Passwords and Keychain Access.
Your history is in `~/Library/Application Support/Requeue`, and only your user account can read that folder.
The history is not encrypted, so turn on FileVault.

## Remove it

Quit Requeue from its settings, then delete the app and the folder above.

## Contribute

Run `bin/test` before you send a change.
[AGENTS.md](AGENTS.md) explains the code, the design rules and the limits.
