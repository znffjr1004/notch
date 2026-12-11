<p align="center">
  <img src="icon.png" width="128" alt="ClangNotch icon">
</p>

<h1 align="center">ClangNotch</h1>

<p align="center">
  English · <a href="README.ko.md">한국어</a>
</p>

<p align="center">
  Watch Claude Code and Codex work, right in your Mac's notch.
</p>

<p align="center">
  <img src="assets/demo-both.webp" width="100%" alt="Claude Code and Codex working together: answering a question from the notch, then done">
</p>

<p align="center">
  <img src="assets/demo-claude.webp" width="49%" alt="Claude Code working → question → done">
  <img src="assets/demo-codex.webp" width="49%" alt="Codex working → question → done">
</p>

---

ClangNotch sits in the notch and shows what your coding agents are doing: which tool is running, whether a reply has finished, and whether one is waiting on you. It reads the session files Claude Code and Codex already write, so there's nothing to set up.


## Install

There are no prebuilt releases. Build the app from source (see [Build](#build)) and copy `ClangNotch.app` into your Applications folder.

Requires macOS 14.2 or later. On a Mac without a notch, or on the display you pick in Settings → Notch, it appears in the same shape at the top of the screen.

A build signed only for this Mac counts as a new app to macOS each time you rebuild it, so after installing a new build you may have to allow Accessibility and Bluetooth again.

## Features

**Agents**

- Live status for Claude Code (CLI, desktop app, VS Code) and Codex (CLI, desktop app), read from `~/.claude/projects` and `~/.codex/sessions`
- The closed notch shows the tool that's running, then Done with a checkmark when a turn ends
- When a turn ends, the first line of the reply and how long it took drop down, with Open terminal / Open app to jump to the terminal tab or app the session runs in. In Orca it switches to the session's own terminal tab
- Answer permission requests and `AskUserQuestion` questions from the notch. **Always allow** also saves the rule Claude Code suggests for that request, so it stops asking (Claude only). A request left for 30 seconds goes back to the agent's own prompt. Codex questions show in the notch and are answered in Codex
- **⌃⌥⌘J** from anywhere brings up the terminal of a session waiting on you for a permission or an answer; press it again for the next one. It needs no Accessibility permission and can be turned off in Settings → Agents
- A session waiting on you is announced again every 3, 5 or 10 minutes. The done and waiting sounds stay quiet while the screen is locked
- Sessions grouped by repository: a session in a git worktree (`.claude/worktrees/…`, `.worktrees/…`) sits with its repository. Each row shows its branch (or the worktree's folder when there's no branch), with a chip for a Jira key in the branch name such as `APTS-1234`
- Click a session for its session view with each step and the file changes, and jump from there to its terminal or app. Right-click a session to copy its ID or mute its sounds. A Claude session can also be hidden until its next prompt, and ended when it runs in a terminal on this Mac
- Subagents Claude starts show under their session. Codex sessions go by their thread names from the Codex app
- A context bar at the top of the session view, with a note when the session is about to compact
- 5-hour and weekly usage for Claude and Codex. Claude's is off by default: turn it on in Settings → Agents
- Claude Code sessions running on an SSH host: hooks over a reverse tunnel on Linux and macOS, the transcripts read on Windows
- Codex sessions running on an SSH host: Linux, macOS or Windows (reads the host's session logs, installs nothing there)
- Experimental, off by default: answer Codex's multiple-choice questions and Claude's next-step box from the notch

<p align="center">
  <img src="assets/demo-ssh.webp" width="80%" alt="A Claude Code session on an SSH host next to a local one: its question answered from the notch, then done">
</p>

**Tabs**

The open notch has up to five tabs: Agents, Shelf, Volume, Battery and Keyboard. Agents and Shelf are always there and Battery is on by default; Volume and Keyboard show once you turn them on in Settings. The order can be changed in Settings → Notch.

- Shelf: drop files on the notch to keep them at hand, and drag them out again into any app. Only their location is kept, not a copy, and a file that's gone shows dimmed. Click one to show it in Finder, right-click it to take it off the shelf, or empty the shelf with Clear All
- Per-app volume (off by default; needs audio capture)
- Battery for your Mac, Bluetooth devices (third-party headsets and keyboards too), iPhone and iPad. Right-click a device to show it in the header or rank it for the closed notch
- A ranked device below 20% (and not charging) shows in the closed notch's wings: the device on the left, its battery on the right. Each one can be turned off
- Keyboard lock and key test (off by default; needs Accessibility)

<p align="center">
  <img src="assets/demo-lowbattery.webp" width="60%" alt="An iPhone at 12% in the closed notch's wings, then the Battery tab">
</p>

In the open notch, ⌘1–⌘5 switch tabs (needs Accessibility).

**Network**

- Tethering: while the Mac is on your iPhone's Personal Hotspot at a saved place (home, office), the notch suggests switching to Wi-Fi. Any carrier. Set the places up in Settings → Network
- SKT (Korea) subscribers only, off by default: how much of the data your plan lets you share (통합공유 데이터) is left, read from your T world account and shown in the menu bar popover while you tether

**Volume, brightness and media**

The volume and brightness keys show ClangNotch's own slider instead of the system one, under the menu bar on the left, in the middle or on the right. It's on by default and needs Accessibility.

- The volume keys also turn down outputs macOS can't, such as HDMI and DisplayPort monitor speakers. Apps whose screen share would pick up the sound can be left out
- If MonitorControl, Lunar or BetterDisplay sets your external display's brightness, the brightness keys can be passed through to it while that display is connected

<p align="center">
  <img src="assets/demo-osd.webp" width="60%" alt="Volume and brightness sliders under the notch">
</p>

When music or a video plays, the closed notch shows its artwork on the left and bars that move with the sound on the right. A player card drops when a track starts, with a scrubber, previous, play and next, and the output picker. Pin the card and it stays, wherever you drag it.

<p align="center">
  <img src="assets/demo-media.webp" width="80%" alt="A player card dropping from the notch, artwork and sound bars in the closed notch, then the card pinned and dragged">
</p>

Connect AirPods or a Bluetooth headset and a card drops from the notch with its battery. AirPods show the moment the case opens, and the card folds when the lid shuts. With one bud out of the case each bud gets its own battery, and with one bud in, only the bud you're wearing shows. AirPods Max show when you put them on and fold when you take them off.

<p align="center">
  <img src="assets/demo-airpods.webp" width="60%" alt="AirPods Pro: the case opens, one bud comes out, the lid shuts and the card folds; then an AirPods Max card">
</p>

When your AirPods, headset or Mac run low, the card drops at 20% and again at 10%. The Mac's is drawn as your Mac's model.

<p align="center">
  <img src="assets/demo-macbattery.webp" width="60%" alt="A MacBook Pro low battery card dropping from the notch at 20%, then at 10%">
</p>

**Notch and settings**

- Hovering never opens the notch: click it to open, and click outside to close. The closed notch's wings step aside when you point at one: it fades into the menu bar and the click goes to the menu bar under it
- The display for the notch: automatic (the MacBook's notch first) or a monitor you choose
- Notch colour: follow the wallpaper, auto, light or dark, a colour taken from a wallpaper photo, or an eyedropper
- Haptics on open and on finish, how long each dropdown stays, showing over full-screen apps
- Battery saver mode with less glow on battery
- Menu bar icon (off by default): session count, keyboard lock, Claude and Codex usage, SKT shared data, settings
- Settings search

The app's interface follows your system language: Korean on a Korean system, English on any other. To pick one yourself, use **Settings → General → Display language**.

## Permissions

| Permission | Used for |
|---|---|
| Accessibility | Volume and brightness keys, keyboard lock, key test, the ⌘1–⌘5 tab keys, moving the system overlay |
| Bluetooth | AirPods and other Bluetooth accessory batteries, and seeing an AirPods case open |
| Local network | iPhone and iPad battery over Wi-Fi |
| Notifications | Low battery alerts |
| Location | Reading the Wi-Fi name (macOS won't share it without location access) and telling whether you're at a saved tethering place |
| Audio capture | Per-app volume, and the bars that move with the sound in the closed notch |
| Automation (Terminal) | Going to a session's tab, only if the session runs in Terminal |

While Claude Code or Codex is turned on in Settings, ClangNotch adds its hooks to `~/.claude/settings.json` and `~/.codex/hooks.json` when it starts, and backs up each file once first (`*.clangnotch-*-bak`). Codex only runs a new hook after you trust it once in `/hooks`.

iPhone and iPad battery needs [libimobiledevice](https://libimobiledevice.org). The install button in the Battery tab runs `brew install libimobiledevice` in Terminal.

## Build

Building needs Xcode and Rust: the Xcode build also builds the Rust core in `core/`.

```bash
brew install rustup && rustup default stable && rustup target add aarch64-apple-darwin x86_64-apple-darwin
git clone https://github.com/znffjr1004/notch.git
cd notch
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release build
```

Before building, set the project's Signing team to your own. Without a signing certificate, build a copy signed for this Mac only; the app lands in `build/Build/Products/Release/ClangNotch.app`:

```bash
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release -derivedDataPath build \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= build
```

If `xcodebuild` says it requires Xcode, point it at Xcode first: `sudo xcode-select -s /Applications/Xcode.app`.

Run every check with `python3 tests/run_standalone_checks.py`.

## License

[MIT](LICENSE)
