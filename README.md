<p align="center">
  <a href="https://mae-sh.github.io/sprig/"><img src="docs/img/share.png" width="820" alt="sprig: ⌘ Space finds it, ⌥ Space asks Claude"></a>
</p>

<p align="center">
  A small launcher for your Mac that lives in the menu bar.
</p>

<p align="center">
  <a href="https://github.com/mae-sh/sprig/releases/latest/download/sprig.dmg"><b>Download for Mac</b></a>
  &nbsp;&nbsp;&nbsp;
  <a href="https://mae-sh.github.io/sprig/">Website</a>
  &nbsp;&nbsp;&nbsp;
  <a href="#build-it-yourself">Build it yourself</a>
</p>

## What it does

**Search** opens with <kbd>⌘</kbd> <kbd>Space</kbd>. It opens apps, finds files, does sums and unit conversions, and searches the menus of the app you're in. It also runs system commands, app commands and Apple Shortcuts, and switches settings such as Wi-Fi, Dark Mode and Reduce Motion.

**Claude** opens with <kbd>⌥</kbd> <kbd>Space</kbd>. Ask a question from anywhere, or select some text first to explain, summarise or rewrite it in place.

**Clipboard history** keeps recent text, images and files in memory until sprig quits. It skips anything an app marks as concealed or temporary.

**Plugins** add [your own commands](#custom-plugins) to Search.

<p align="center">
  <img src="docs/img/readme/switches.png" width="407" alt="Search showing switches for Dark Mode, Wi-Fi and Mute">
  <img src="docs/img/readme/rewrite.png" width="407" alt="A proofread message with a Replace button">
</p>

## Install

You need macOS 26 on Apple Silicon.

1. [Download sprig.dmg](https://github.com/mae-sh/sprig/releases/latest/download/sprig.dmg), drag sprig to Applications and open it.
2. macOS blocks it the first time, because it isn't notarised by Apple. If you're happy to trust it, go to System Settings › Privacy & Security and choose **Open Anyway**.
3. Allow Accessibility when sprig asks.
4. To use <kbd>⌘</kbd> <kbd>Space</kbd>, turn off Spotlight's own shortcut in System Settings, under Keyboard Shortcuts. You can also choose another hotkey in sprig.

To ask Claude, you also need [Claude Code](https://code.claude.com/docs/en/setup) logged in on your Claude plan, or an Anthropic API key, which sprig keeps in your Keychain. Everything else works without it.

## Permissions

| Permission | What sprig uses it for |
| --- | --- |
| Accessibility | Reads selected text, pastes results and clipboard items, and presses switches such as Reduce Motion in System Settings |
| Desktop, Documents, Downloads and iCloud Drive | Finds files in those folders through Spotlight's index |
| Paste from Other Apps | Keeps the clipboard history |
| Bluetooth | Turns Bluetooth on and off when you choose that in Search |
| Automation | Controls Finder, System Events and apps such as Spotify, Music and Ghostty when you run their commands |

## Custom plugins

sprig already works with Obsidian, Spotify, Apple Music, Ghostty, Tailscale and Apple Shortcuts. To add something else, put a file in this folder:

```
~/Library/Application Support/sprig/Plugins/
```

- **A `.json` file** lists commands and apps to open files in.
- **An executable script**, such as a `.sh` or `.py` file, prints the same JSON. It has 3 seconds to finish.

<details>
<summary>Example plugin</summary>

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

</details>

An action's `type` can be `openURL`, `openURLTemplate`, `reopenApp`, `menuBarExtra`, `globalShortcut`, `shell`, `appleScript`, `copy` or `browseCommands`.

## Build it yourself

You need Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
git clone https://github.com/mae-sh/sprig.git
cd sprig
scripts/make-signing-cert.sh &&
  scripts/install.sh
```

The certificate script asks you to choose a password, and you only run it once. macOS ties permissions to an app's signature, so without the certificate you have to approve sprig again after every build.

| Script | What it does |
| --- | --- |
| `scripts/build.sh` | Generates `sprig.xcodeproj` and builds into `build/`. Any warning fails the build |
| `scripts/run.sh` | Builds and opens the Debug app |
| `scripts/test.sh` | Runs the `SprigCore` tests |
| `scripts/install.sh` | Builds and signs the Release app, then installs it in `/Applications` |
| `scripts/package.sh` | Makes the signed `build/sprig.dmg` for a GitHub release |
| `scripts/look-shots.sh OUTDIR [SHOT…]` | Takes screenshots of sprig with sample content. Set `SPRIG_LOOK_KEYS="down enter"` to press keys first |
| `scripts/capture-fixture.sh NAME MESSAGE…` | Records `claude` output as a test fixture, or the Messages API's with `--api` |

The website is in [`docs/`](docs). GitHub Pages publishes it from `main`.

## Licence

[MIT](LICENSE)
