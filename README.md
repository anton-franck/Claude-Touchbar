# ClaudeTouch

**English** · [Deutsch](README.de.md)

Control Claude Code from the Touch Bar. A small native macOS app (Swift, AppKit) for MacBooks with a Touch Bar. Tested on a 13" MacBook Pro M1.

The app is available in English and German and follows your system language.

## What it does

- **Status at a glance:** working, waiting, done, with a timer. Yellow means Claude needs you.
- **Answer prompts:** Allow, Always, Deny. The request itself (command, file) scrolls by so you know what you're approving.
- **Usage rings** for the 5-hour and weekly limits, plus context usage, cost and a reset countdown.
- **Multiple sessions:** dots on the left. Tap once to select a session, twice to bring its terminal window to the front.
- **Dictation:** hold the mic button to use Claude Code's own voice input (`/voice hold`).
- **Switch mode, model and effort,** and resend from your **prompt history**.
- **Your own commands,** global and per project, editable in the settings window.
- **Swipe** to shrink the bar to a single Claude button next to the regular Control Strip. Tap it to bring the bar back.

## Download

1. Get `ClaudeTouch.zip` from the [latest release](https://github.com/anton-franck/Claude-Touchbar/releases/latest), unzip it and move `ClaudeTouch.app` to Applications.
2. Open it. The app isn't notarized by Apple, so macOS blocks the first launch. Go to System Settings → Privacy & Security and click "Open Anyway" at the bottom.
3. In the settings window, click **Connect to Claude Code**. This adds the hooks and the status line to `~/.claude/settings.json` (a backup is saved next to it) and puts the scripts in `~/.claude/touchbar/`.
4. Allow **Accessibility** access when macOS asks. The app needs it to send keystrokes to your terminal.
5. Restart any running Claude Code sessions.

Runs on macOS 14 and later, on Apple Silicon and Intel. On macOS 14 you also need `brew install jq`.

## Build it yourself

Requires the Xcode Command Line Tools (`xcode-select --install`) and `jq` (included from macOS 15 on).

```sh
git clone https://github.com/anton-franck/Claude-Touchbar.git
cd Claude-Touchbar
./build.sh
open ~/Applications/ClaudeTouch.app
```

The settings window opens on first launch; connect as described above. If you'd rather add the hooks by hand, there's a template in [`examples/settings-snippet.json`](examples/settings-snippet.json).

### Signing

`build.sh` signs with a certificate named "ClaudeTouch Local Signing" if it's in your keychain, and ad hoc otherwise. With an ad hoc signature, macOS asks for Accessibility access again after every rebuild. A self-made code signing certificate with that name (Keychain Access → Certificate Assistant → Create a Certificate, type "Code Signing") avoids this.

### Publishing a release

Push a tag and GitHub Actions does the rest (`.github/workflows/release.yml`): it builds a universal app with `release.sh` and attaches `ClaudeTouch.zip` to a new release.

```sh
git tag v0.2 && git push origin v0.2
```

## Commands

Global commands live in `~/.claude/touchbar/buttons.json`, project commands in `<project>/.claude/touchbar.json`. The easiest way to edit them is the settings window (menu bar → ✳︎ → Settings…). Examples are in [`examples/`](examples/).

```json
[{ "title": "Tests", "symbol": "checkmark.seal", "text": "run the tests\n" }]
```

`text` is typed into the terminal (`\n` sends it); use `key` instead for a single key such as `esc` or `shift-tab`. `symbol` is an SF Symbol name.

## How it works

The hooks write each session's latest event to `~/.claude/touchbar/sessions/`, and the status line script writes the usage data there (it prints nothing in your terminal). The app reads these files and sends your input to the terminal as keystrokes.

To keep the bar visible in every app, ClaudeTouch uses private AppKit APIs (`presentSystemModalTouchBar`). That rules out the App Store, and a macOS update could break it.
