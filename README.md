# Clipster

A lightweight native macOS menu bar clipboard manager built with Swift, SwiftUI, AppKit, and SQLite (zero third-party dependencies).

## Features
- Captures copied **text**, **images**, and **files** automatically.
- Configurable history size (default `100`, range `1...10000`) persisted locally in `~/Library/Application Support/Clipster/`.
- Global keyboard shortcut (default `Cmd+Shift+V`, configurable in Settings) opens a floating popup with instant top search and keyboard navigation.
- Auto-pastes the selected item into the active app when Accessibility permission is granted, falling back cleanly to copy-only otherwise.
- Skips concealed and transient pasteboard items (such as password managers) and restricts local storage permissions (`0700`/`0600`).

## Build & Run

Run tests:
```bash
swift test
```

Build the macOS `.app` bundle:
```bash
./scripts/bundle.sh
open build/Clipster.app
```

## Shortcuts
- `Cmd+Shift+V` (default): Toggle history popup
- `Up` / `Down`: Navigate items
- `Return`: Paste (or copy) selected item
- `Cmd+Backspace`: Delete selected item
- `Esc`: Close popup
