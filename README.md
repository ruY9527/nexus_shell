# Nexus Shell

A native iOS SSH terminal client for managing remote server connections and executing commands from your iPhone or iPad.

## Features

### Server Management
- Add, edit, delete, and list SSH server configurations
- In-place SwiftData updates on edit — server ID, creation date and last-connected time are preserved
- Password and private key (PEM) authentication, stored securely in iOS Keychain; encrypted keys supported via Passphrase
- Credentials are never overwritten by blank fields; switching auth method clears stale credentials (password, key and passphrase)
- Server groups (Production, Staging, Development, Personal) with custom icons and colors; horizontal filter pills with add/edit/delete
- Freeform tag system with search support (name, host, username, tags)
- Connection test from the edit screen before saving (falls back to stored credentials)
- Import a private key from Files with `.fileImporter`; smart quotes/autocorrection disabled for key and passphrase input
- Per-server color picker with 8 curated preset swatches plus a full color picker
- Refined server cards: gradient avatar, live-session pulse, auth badge, monospaced address, tag capsules, context menu
- Swipe actions: edit and delete; copy SSH command from the context menu
- Cascade cleanup on delete: disconnects any live session, removes Keychain credentials and all command history for that server
- Automatic list refresh when returning from a terminal/session or when connection data changes

### Terminal
- Full interactive SSH shell via NMSSH with PTY allocation
- Screen-grid terminal emulator with streaming line assembly: correct `\r` overwrite, `\b` backspace, `\e[2J` clear-screen and `\e[K` clear-line
- Persistent SGR style state across escape sequences, lines and chunks; resets only on SGR 0
- ANSI colors: 16 standard + 16 bright, 256-color palette and 24-bit RGB with safe clamping; OSC window-title sequences stripped
- Bold, italic, underline, dim, blink, reverse and strikethrough rendering; font family/size applied directly to the attributed output
- Scrollback buffer with a configurable limit (default 10,000 lines); rows rendered via `LazyVStack`
- Multi-session: keep several SSH sessions alive, switch tabs without reconnecting; active-session return bar on the server list
- Quick-launch pad when no sessions are open, with recent connections and a jump to the server list
- Special-key toolbar in a mechanical-keycap style: ESC, Tab, Ctrl+C/D/Z, arrow keys, common symbols and a latching CTRL modifier
- Command history and quick-command sheets: category grouping, search, tap-to-fill input plus a separate execute button, single-item delete
- Empty-return supported (pressing send on an empty line sends a newline to the shell)
- Dynamic, debounced terminal resize with PTY size negotiation on connect, rotation and font-size change

### Themes
- Five built-in 16-color ANSI terminal themes: Tokyo Night (default), Dracula, Catppuccin Mocha, One Dark Pro, Solarized Light
- Instant theme switching with live preview in Settings; selection persisted in `UserDefaults`
- NexusTheme design system: deep graphite dark mode and light surfaces, aurora-gradient accents, semantic status colors, unified radii and monospaced numerics

### SSH Service
- Dedicated serial queue — all `NMSSHSession`/`NMSSHChannel` access is serialized
- All `@Observable` state updates dispatched to `@MainActor`; asynchronous disconnect never blocks the main thread
- Protocol-level keep-alive (connection liveness check) — never writes into the interactive shell stdin
- Configurable connection timeout (5–60s) and command timeout (10–120s), both enforced
- Auto-reconnect (up to 3 attempts) re-establishes the shell and PTY size; explicit manual Reconnect control in the UI
- Session state machine: Disconnected, Connecting, Connected, Reconnecting, Error

### Security
- Keychain storage with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
- Host-key TOFU: first connection prompts to trust and stores the fingerprint; a changed fingerprint triggers a MITM warning and is blocked by default
- Biometric lock: Face ID / Touch ID with device passcode fallback
- Cancel or failure always keeps the app locked — no silent unlock bypass
- Biometric enable/disable and "Reset to Defaults" require identity verification
- Privacy blur overlay on the app switcher (`.inactive` / `.background`)
- Auto-lock timeout (1 min, 5 min, 15 min, or never) with a cold-start-safe default
- Cold start renders the correct lock state immediately — no unlocked-screen flash

### Settings
- Brand card with security status badge; Known Hosts management entry
- Terminal appearance: live preview, horizontal theme picker, font size/family, haptic feedback
- SSH: default port, connection/command timeout sliders, Known Hosts
- Quick Commands: add, edit, delete, grouped by category
- Appearance: language (English / Simplified Chinese), color scheme (System / Light / Dark)
- Data: clear command history, reset to defaults (guarded by authentication)
- About: version and build read dynamically from the app bundle
- Runtime language switching without rebuilding the root view — no forced re-lock or dropped connections

### Localization
- English and Simplified Chinese (zh-Hans)
- All user-facing strings localized via `Localizable.xcstrings`

### Tests
- Unit tests for the ANSI parser and style state, terminal buffer (overwrite/backspace/clear/theme/font/resize, stable line IDs, reverse/dim colors, scrollback trimming and span merging), both server ViewModels, Color hex round-trip/wide-gamut clamping, terminal themes, and multi-session selection/reuse

## Architecture

MVVM pattern with `@Observable` (Swift Observation framework) ViewModels. UI-state mutations are confined to `@MainActor`; critical SwiftData and Keychain errors are logged through `OSLog` and surfaced in the UI instead of being silently discarded. SSH I/O runs on a dedicated serial queue with an `NSLock` protecting cross-thread metadata.

```
App/                    App entry point + startup UserDefaults registration (AppDefaults)
Models/                 SwiftData @Model classes (Server, ServerGroup, CommandHistory, QuickCommand, KnownHost) + TerminalBuffer
ViewModels/             @Observable business logic classes
Views/
  ContentView.swift     Root tab bar + biometric lock + privacy overlay + session manager injection
  Servers/              Server list and edit views
  Terminal/             Terminal view, toolbar and multi-session workspace
  Settings/             Settings view
  Components/           Reusable UI components
Services/               SSHService, KeychainService, BiometricService, CommandHistoryService, TerminalSessionManager
Theme/                  TerminalTheme (ANSI palettes), NexusTheme (design system)
Utilities/              ANSIParser, Extensions, AppLogger (OSLog categories)
Tests/                  XCTest unit tests
Resources/              Info.plist, Assets.xcassets, Localizable.xcstrings
```

Cross-screen refresh uses named `Notification`s (`nexusShellDataDidSave`, `nexusShellDidDeleteServer`) so the server list and any active terminal stay in sync after writes and deletions. `TerminalSessionManager` is injected as an environment object at the app root to keep sessions alive across tab switches.

## Tech Stack

| Component | Technology |
|-----------|-----------|
| UI | SwiftUI |
| Persistence | SwiftData |
| State Management | Swift Observation (`@Observable`) |
| SSH | NMSSH (libssh2) via local Swift Package |
| Concurrency | GCD serial queue + `NSLock` + `@MainActor` |
| Biometrics | LocalAuthentication (Face ID / Touch ID / device passcode) |
| Credentials | Security.framework (Keychain) |
| Host-key trust | TOFU with SHA fingerprint verification |
| Haptics | UIKit (`UIImpactFeedbackGenerator`) |
| Logging | OSLog (`Logger`, categorized by AppLogger) |
| Testing | XCTest |

## Requirements

- iOS 17.0+
- Xcode 15.0+
- Swift 5.9
- iPhone and iPad (arm64)

## Build

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project nexus_shell.xcodeproj \
  -scheme nexus_shell \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  build

# Run unit tests
xcodebuild test -project nexus_shell.xcodeproj \
  -scheme nexus_shellTests \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

The Xcode project can be regenerated from `project.yml` with XcodeGen.

## License

MIT
