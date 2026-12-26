<div align="center">
  <img src="docs/assets/app-icon.png" alt="Clipster App Icon" width="112" height="112" />

  <h1>Clipster</h1>

  <p>
    A lightweight, native macOS menu bar clipboard manager built with Swift, SwiftUI, AppKit, and SQLite.<br />
    Zero third-party dependencies.
  </p>

  <p>
    <sub>macOS 14+ &middot; Swift 6 &middot; Local SQLite &middot; Zero Dependencies &middot; MIT License</sub>
  </p>

  <p>
    <a href="https://tsndr.github.io/clipster/">Website</a> &middot;
    <a href="https://github.com/tsndr/clipster/releases">Releases</a> &middot;
    <a href="#features">Features</a> &middot;
    <a href="#screenshots">Screenshots</a> &middot;
    <a href="#installation">Installation</a> &middot;
    <a href="#keyboard-shortcuts">Shortcuts</a> &middot;
    <a href="#privacy--storage">Privacy</a>
  </p>

  <br />

  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/history-popup-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/history-popup-light.png" />
    <img src="docs/assets/history-popup-light.png" alt="Clipster floating clipboard history popup" width="680" />
  </picture>
</div>

<br />

## Features

- **Text, images, and files**: Automatically captures copied plain text, PNG images with thumbnail previews, and Finder file selections.
- **Instant search**: Filter across text snippets, image metadata, and file names or paths as you type.
- **Keyboard-first workflow**: Open the floating popup near your cursor with a global shortcut (default <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>V</kbd>, customizable in the menu bar popover) and navigate without touching the mouse.
- **Auto-paste with clean fallback**: Automatically pastes the selected item into your active app when Accessibility permission is granted, or copies it to the clipboard otherwise.
- **Configurable local history**: Persists `1` to `10,000` items (default `100`) locally in SQLite with SHA-256 deduplication that promotes repeated copies to the top.
- **Minimal menu bar control**: Adjust history size, record a custom shortcut, check Accessibility status, or hide the menu bar icon (relaunch Clipster to show it again).
- **Built-in verified updates**: Automatically checks GitHub Releases on startup, daily in the background, and up to once per hour when opened. Downloads are verified with SHA-256, Apple Developer ID Team ID pinning, and Gatekeeper notarization checks before installing and restarting. Disabled automatically for local dev builds and Homebrew Cask installations.
- **Privacy by default**: Skips concealed, transient, and password-manager pasteboard items and restricts local storage permissions (`0700`/`0600`).

## Screenshots

<table>
  <tr>
    <td align="center" width="62%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/history-search-dark.png" />
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/history-search-light.png" />
        <img src="docs/assets/history-search-light.png" alt="Clipster instant search filtering images and files" width="100%" />
      </picture>
      <br />
      <sub><b>Instant Search</b>: Filter across text, images, and copied files in real time.</sub>
    </td>
    <td align="center" width="38%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/menubar-dropdown-dark.png" />
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/menubar-dropdown-light.png" />
        <img src="docs/assets/menubar-dropdown-light.png" alt="Clipster menu bar popover and settings" width="100%" />
      </picture>
      <br />
      <sub><b>Menu Bar Popover</b>: Configure history limits, shortcuts, and auto-paste.</sub>
    </td>
  </tr>
</table>

## Installation

### Download Release

Download `Clipster-<version>.dmg` from [GitHub Releases](https://github.com/tsndr/clipster/releases), open the disk image, and drag **Clipster.app** into `/Applications`.

To verify the downloaded DMG against its published SHA-256 checksum, download the matching `.dmg.sha256` file into the same directory and run:

```bash
shasum -a 256 -c Clipster-1.0.0.dmg.sha256
```

Maintainers cutting signed and notarized releases should see [docs/RELEASING.md](docs/RELEASING.md).

### Requirements

- macOS 14.0 (Sonoma) or later (universal binary for Apple Silicon and Intel)
- Swift 6 / Xcode 26+ (for building from source)

### Build and Install from Source

Build a universal Release `.app` bundle and install it to `/Applications/Clipster.app`:

```bash
git clone https://github.com/tsndr/clipster.git
cd clipster
make install
open /Applications/Clipster.app
```

### Development Commands

| Command | Description |
| --- | --- |
| `make build` | Build Debug `.app` bundle (`build/Debug/Clipster.app`) |
| `make run` | Build Debug and launch `Clipster.app` |
| `make release` | Build universal Release `.app` bundle (`build/Clipster.app`) |
| `make package` | Build local ad-hoc universal DMG (`build/release/Clipster-0.0.0.dmg`) |
| `make install` | Build Release, verify code signature, and install to `/Applications` |
| `make test` | Run unit tests (`swift test`) |
| `make test-release` | Run release pipeline contract tests (`./scripts/test-release-pipeline.sh`) |
| `make uninstall` | Remove `/Applications/Clipster.app` |
| `make clean` | Remove build artifacts |

You can also bundle directly with `./scripts/bundle.sh [debug|release]` or run tests via `swift test`.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>V</kbd> | Toggle history popup (configurable in menu bar popover) |
| <kbd>↑</kbd> / <kbd>↓</kbd> | Move selection |
| <kbd>↩</kbd> | Paste (or copy) selected item |
| <kbd>⌘</kbd> <kbd>⌫</kbd> | Delete selected item |
| <kbd>Esc</kbd> | Close popup |

## Privacy & Storage

- **Local-only storage**: Clipboard history and image blobs are stored locally in `~/Library/Application Support/Clipster/` with `0700` directory and `0600` file permissions. No data leaves your Mac.
- **Sensitive item filtering**: Respects standard `nspasteboard.org` conventions (`ConcealedType`, `TransientType`, `AutoGeneratedType`) as well as common password manager markers (such as 1Password) so secrets are not recorded.
- **Accessibility permission**: Optional, used only to send <kbd>⌘</kbd> <kbd>V</kbd> when auto-paste is enabled. Without it, selecting an item copies it cleanly so you can paste manually.

## License

Clipster is released under the [MIT License](LICENSE).
