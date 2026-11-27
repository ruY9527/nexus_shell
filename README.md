# Nexus Shell

A native iOS SSH terminal client for managing remote server connections and executing commands from your iPhone or iPad.

## Features

### Server Management
- Add, edit, delete, and list SSH server configurations
- In-place SwiftData updates on edit — server ID, creation date and last-connected time are preserved
- Password and private key (PEM) authentication, stored securely in iOS Keychain
- Credentials are never overwritten by blank fields; switching auth method clears stale credentials
- Server groups (Production, Staging, Development, Personal) with custom icons and colors
- Freeform tag system with search support (name, host, username, tags)
- Connection test from the edit screen before saving (falls back to stored credentials)
- Per-server color picker with hex color codes
- Swipe actions: edit and delete
- Cascade cleanup on delete: disconnects any live session, removes Keychain credentials and all command history for that server
- Automatic list refresh when returning from a terminal/session or when connection data changes

### Terminal
- Full interactive SSH shell via NMSSH with PTY allocation
- ANSI escape parsing: 16 standard colors, 16 bright colors, 24-bit RGB, bold, italic, underline, dim, blink, reverse, strikethrough
- Streaming line assembly for chunked output with safe handling of split escape sequences
- Scrollback buffer with a configurable limit (default 10,000 lines)
- Monospaced terminal output with auto-scroll and text selection
- Special keys toolbar: ESC, Tab, Ctrl+C, Ctrl+D, Ctrl+Z, arrow keys
- Command history navigation (up/down arrows) with per-server history
- Quick commands: one-tap pre-configured commands by category (System, Network, Docker, Files)
- Font size (10–24) and font family picker (Menlo, SF Mono, Courier New, Courier)
- Color-coded connection status bar (green / orange / red / gray)
- Dynamic terminal resize with PTY size negotiation

### SSH Service
- Auto-reconnect: up to 3 attempts with configurable delay
- Keep-alive to prevent idle disconnection
- Configurable connection timeout (5–60s) and command timeout (10–120s)
- Session state machine: Disconnected, Connecting, Connected, Reconnecting, Error

### Security
- Keychain storage with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
- Biometric lock: Face ID / Touch ID with device passcode fallback
- Cancel or failure always keeps the app locked — no silent unlock bypass
- Biometric enable/disable and "Reset to Defaults" require identity verification
- Privacy blur overlay on the app switcher (`.inactive` / `.background`)
- Auto-lock timeout (1 min, 5 min, 15 min, or never) with a cold-start-safe default
- Cold start renders the correct lock state immediately — no unlocked-screen flash

### Settings
- Security: biometric toggle, auto-lock timeout
- SSH: default port, connection/command timeout sliders
- Terminal: font size, font family, haptic feedback toggle
- Appearance: language (English / Simplified Chinese), color scheme (System / Light / Dark)
- Quick Commands: view, delete, add custom commands with icon and category
- Data: clear command history, reset to defaults (guarded by authentication)
- About: version and build read dynamically from the app bundle
- Runtime language switching without rebuilding the root view — no forced re-lock or dropped connections

### Localization
- English and Simplified Chinese (zh-Hans)
- All user-facing strings localized via `Localizable.xcstrings`

## Architecture

MVVM pattern with `@Observable` (Swift Observation framework) ViewModels. UI-state mutations are confined to `@MainActor`; critical SwiftData and Keychain errors are logged through `OSLog` and surfaced in the UI instead of being silently discarded.

```
App/                    App entry point + startup UserDefaults registration (AppDefaults)
Models/                 SwiftData @Model classes (Server, ServerGroup, CommandHistory, QuickCommand, TerminalBuffer)
ViewModels/             @Observable business logic classes
Views/
  ContentView.swift     Root tab bar + biometric lock + privacy overlay
  Servers/              Server list and edit views
  Terminal/             Terminal view and toolbar
  Settings/             Settings view
  Components/           Reusable UI components
Services/               SSHService, KeychainService, BiometricService, CommandHistoryService
Utilities/              ANSIParser, Extensions, AppLogger (OSLog categories)
Resources/              Info.plist, Assets.xcassets, Localizable.xcstrings
```

Cross-screen refresh uses named `Notification`s (`nexusShellDataDidSave`, `nexusShellDidDeleteServer`) so the server list and any active terminal stay in sync after writes and deletions.

## Tech Stack

| Component | Technology |
|-----------|-----------|
| UI | SwiftUI |
| Persistence | SwiftData |
| State Management | Swift Observation (`@Observable`) |
| SSH | NMSSH (libssh2) via local Swift Package |
| Biometrics | LocalAuthentication (Face ID / Touch ID / device passcode) |
| Credentials | Security.framework (Keychain) |
| Haptics | UIKit (`UIImpactFeedbackGenerator`) |
| Logging | OSLog (`Logger`, categorized by AppLogger) |

## Requirements

- iOS 17.0+
- Xcode 15.0+
- Swift 5.9
- iPhone and iPad

## Build

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project nexus_shell.xcodeproj \
  -scheme nexus_shell \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  build
```

The Xcode project can be regenerated from `project.yml` with XcodeGen.

## License

MIT
