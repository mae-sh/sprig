<img src="assets/icon.svg" width="64" height="64" alt="sprig">

# sprig

A lightweight macOS menu-bar launcher, clipboard history, and Writing Tools–style Claude panel.

Website: <https://mae-sh.github.io/sprig/> (source in [`docs/`](docs), published by GitHub Pages)

- **Search (`⌘Space`)** — launch apps, run system commands, switch settings such as Wi-Fi, Dark Mode, or Reduce Motion on and off, calculate and convert units, find files, search the frontmost app's menu bar, and trigger app commands or Apple Shortcuts.
- **Claude Panel (`⌥Space`)** — ask questions from anywhere, or explain, summarize, and rewrite selected text in place. Uses your Claude subscription via `claude` (Claude Code CLI) or an Anthropic API key stored in your Keychain.
- **Clipboard History** — searchable, in-memory history of recent text, files, and images (skips concealed and transient items).
- **Custom Plugins** — add your own Search commands and "Open in …" targets with JSON files or scripts.

## Download

[Download sprig.dmg](https://github.com/mae-sh/sprig/releases/latest/download/sprig.dmg) for macOS 26 on Apple Silicon, and drag sprig to Applications.

sprig is signed with its own certificate and isn't notarised by Apple, so macOS blocks it the first time you open it. To allow it, open System Settings › Privacy & Security and choose **Open Anyway**.

## Requirements

- macOS 26 (Apple Silicon)
- Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), only to build it yourself
- [Claude Code](https://code.claude.com/docs/en/setup) logged in on your Claude plan, or an Anthropic API key

## Building

- `scripts/build.sh` generates `sprig.xcodeproj` and builds into `build/`, treating warnings as errors.
- `scripts/run.sh` builds and launches the Debug app. Turn off Spotlight's own `⌘Space` shortcut in System Settings to use `⌘Space` for Search.
- `scripts/make-signing-cert.sh` creates a local self-signed code-signing certificate once so macOS keeps your Accessibility permission across rebuilds.
- `scripts/install.sh` builds Release, signs it with your certificate, and installs it to `/Applications/sprig.app`.
- `scripts/package.sh` builds the signed `build/sprig.dmg` that goes on a GitHub release.
- `scripts/test.sh` runs the `SprigCore` test suite.
- `scripts/look-shots.sh OUTDIR [SHOT…]` captures screenshots of sprig's screens with canned content. Set `SPRIG_LOOK_KEYS="down enter"` to send keystrokes first.
- `scripts/capture-fixture.sh NAME MESSAGE…` records `claude` CLI output (or `--api` for the Messages API) as a `SprigCore` test fixture.

## Custom Plugins

Built-in integrations cover Obsidian, Spotify, Apple Music, Ghostty, Tailscale, and Apple Shortcuts.

To add integrations for other apps or workflows, place files in:

```
~/Library/Application Support/sprig/Plugins/
```

sprig loads:
- **Static `.json` files** — declarative commands and file-open targets.
- **Executable scripts** — any executable file (such as `.sh` or `.py`) that prints the same JSON format to stdout (3-second timeout).

### Example static plugin (`my-app.json`)

```json
{
  "requiresApp": "com.example.myapp",
  "commands": [
    {
      "id": "myapp.quickAdd",
      "title": "Quick Add",
      "detail": "My App",
      "kind": "Command",
      "verb": "Add",
      "keywords": ["add", "inbox"],
      "prompt": {
        "placeholder": "Add item…",
        "verb": "Add",
        "allowsEmpty": false
      },
      "action": {
        "type": "openURLTemplate",
        "prefix": "myapp://add?text="
      }
    }
  ],
  "openInTargets": [
    {
      "bundleID": "com.example.myapp",
      "label": "My App",
      "foldersOnly": true,
      "cliExecutable": "~/.local/bin/myapp",
      "cliArguments": ["open", "{path}"]
    }
  ]
}
```

Supported action types: `openURL`, `openURLTemplate`, `reopenApp`, `menuBarExtra`, `globalShortcut`, `shell`, `appleScript`, `copy`, and `browseCommands`.

## Permissions

macOS ties permissions to the app's signature, so ad-hoc builds must be re-approved after each rebuild unless signed with `scripts/make-signing-cert.sh`.

- **Accessibility** — reads selected text, pastes results and clipboard items back, and presses switches such as Reduce Motion in System Settings for you.
- **Desktop, Documents, Downloads, and iCloud Drive** — lets Search find files in those folders via Spotlight's index.
- **Paste from Other Apps** — lets sprig maintain its in-memory clipboard history.
- **Bluetooth** — turns Bluetooth on and off when you choose that in Search; macOS asks the first time.
- **Automation** — controls Finder, System Events, and supported apps (such as Spotify, Music, or Ghostty) when you run those commands.

## License

[MIT](LICENSE)
