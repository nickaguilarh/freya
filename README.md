# Freya — Phase 1: Notch Shell

Native macOS 14+ agent app (SwiftUI + AppKit, no dependencies). This phase only has the notch overlay, the geometry detection and the expand/collapse state machine. AI modules plug in later.

## Build and run

Open `Freya.xcodeproj` in Xcode and run the `Freya` scheme (⌘R). There is no Dock icon, and the notch appears at the top of the screen.

Already configured: macOS 14.0 target, `LSUIElement = YES` in `Resources/Info.plist`, bundle id `com.freya.app`, Swift 5 mode, sandbox off, ad-hoc signing (Sign to Run Locally). To use your own signing, change Team and Bundle Identifier under Signing & Capabilities. Stop the app with the Stop button, or `pkill -x Freya`.

New `.swift` files: create them inside `Sources/Freya/<folder>` through Xcode (File ▸ New ▸ File, target Freya).

## Using the AI
Open Settings with the gear in the top-right corner of the expanded notch, or by opening Freya again (Finder, Spotlight or `open Freya.app`). Then go to the AI tab.

- **OpenAI**: paste your API key and press Save key. The model defaults to `gpt-4o-mini`.
- **OpenAI-compatible**: set the base URL (for example `http://localhost:11434/v1` for Ollama, or `https://openrouter.ai/api/v1`) and the model. A key is optional for local servers.
- **Model**: once the key (or local URL) works, the model is a picker filled from the provider's own `GET {base}/models` list, newest first. For OpenAI, embedding, speech and image models are hidden. Until then it's a text field.
- **Test connection** reloads that list and reports how many models were found.

The key is stored in the Keychain and never in the preferences file. Plain `http` is accepted only for local hosts (`localhost`, `127.0.0.1`, `*.local`), so a key can't cross the internet unencrypted. With ad-hoc signing (Sign to Run Locally) macOS may ask for Keychain access again after each rebuild. Setting a Team under Signing & Capabilities makes it stable.

## Settings
The settings open by themselves the first time you launch Freya, so you can add your API key. Later, use the gear in the expanded notch or open Freya again. The window has a sidebar like System Settings.

- **AI**: provider, base URL, model, API key, test connection
- **Personalization**: assistant instructions (system prompt), status-dot color, text size, panel size, hover delay, auto-collapse delay
- **Features** (flags): expand on hover, collapse automatically, show status dot, animate status dot, focus the prompt on open, stream replies
- **About**: version, reset settings, quit

Everything applies immediately, with no restart.

## Teleprompter
Choose it with the icon at the top left of the notch (Settings > Teleprompter turns it off). Write or paste a script and press Start. In Settings > Teleprompter, "AI replies" can open each finished reply in the teleprompter automatically. The text scrolls under the camera; the controls are restart, play/pause, slower/faster and edit. Keys: Space plays or pauses, Up/Down change the speed, Left restarts, Esc closes the notch. While reading, the notch ignores outside clicks (turn this off in Settings > Teleprompter > Keep open while reading). Text size and speed are in Settings > Teleprompter. The scrolling runs on Core Animation, so it costs no CPU.

## Energy
- Collapsed idle, expanded idle and "thinking" all measure 0.0 % CPU in `top` (Debug build, no debugger).
- The "thinking" pulse is a Core Animation layer animation run by the render server. A SwiftUI `repeatForever` animation cost about 5 % CPU.
- Streamed text reaches the UI at most every 100 ms.
- No polling and no repeating timers: every delay is a one-shot task that is cancelled when it stops being relevant.
- To measure it yourself, run the Release build outside Xcode and watch Activity Monitor's Energy tab. Xcode's gauge includes the debugger.

## Layout
Dependencies point inward: `App` → `Window`/`Views`/`Assistant`/`Storage` → `Models`. `Models` imports only Foundation.

- `Models/`: the core, free of AppKit and SwiftUI
  - `NotchStateMachine`: pure expand/collapse rules (events in, commands out)
  - `NotchInteractor`: runs the machine and carries out its commands through the ports in `NotchPorts`
  - `ChatSession` (+ `AssistantPort`): one conversation, with coalesced streaming
  - `OpenAIWire`: builds requests and parses responses for OpenAI and compatible servers
  - `Preferences`, `AppSettings`, `SettingsPorts`: settings, feature flags and their storage ports
  - `NotchGeometry`, `ScreenMetrics`, `NotchState` (`@Observable`), `NotchBehavior`
- `Assistant/`: `OpenAICompatibleClient` (`URLSession` only)
- `Storage/`: `KeychainSecretStore`, `UserDefaultsPreferencesStore`
- `Window/`: AppKit adapters. `NotchPanel`, `NotchHostingView`, `NotchWindowController` (`PanelPort`), `SettingsWindowController`, `NSEventDismissalMonitor`, `TaskScheduler`, `ScreenMetricsProvider`
- `Views/Teleprompter/`: the teleprompter module and its Core Animation scroller (`Models/TeleprompterSession` holds the reading state)
- `Views/`: SwiftUI. Notch views, `ChatModule`, `StatusDot`, and `Settings/` (one file per tab)
- `App/`: `@main`, `AppDelegate` (the composition root) and `DebugOptions`

## Tests
`Cmd+U` in Xcode, or `xcodebuild -project Freya.xcodeproj -scheme Freya test`. The `FreyaTests` target compiles `Models/` and `Storage/` directly, so it needs no host app and never opens the panel.

## Plugging in a module
Implement `NotchModule` (`Views/NotchModule.swift`) and pass it to `NotchWindowController` in `AppDelegate`. `ChatModule` is the reference. Call the `notchSetInteraction` environment value to say how much your module needs the notch to stay open: `.active` while it is busy or being typed into (no auto-collapse), `.pinned` to also ignore outside clicks (Esc still closes), `.none` otherwise.

To connect a real LLM, implement `AssistantPort` (see `Assistant/EchoAssistant.swift`) and pass it to `ChatSession` in `AppDelegate`.

## Verification
1. **Hover**: rest the pointer on the notch for 150 ms or more and it expands. A quick pass does nothing.
2. **Click**: clicking the collapsed notch expands it immediately.
3. **Collapse**: click outside, press Esc, or press the chevron button.
4. **Menu bar**: while collapsed, the status items next to the notch stay clickable.
5. **Full screen and Spaces**: put an app in full screen (⌃⌘F) and switch Spaces. The notch stays visible and works.
6. **External monitor**: on a display with no notch you get a centered 200×34 pill. Connecting, disconnecting or changing resolution repositions it without a relaunch.

## Developer launch arguments
Any `--debug-*` run uses in-memory storage, so it never touches your real preferences or Keychain.

- `--debug-expand`: expand after 2 s, collapse 3 s later
- `--debug-hold`: stay open and turn auto-collapse off
- `--debug-settings`: open the settings window on launch
- `--debug-base-url=URL`: use an OpenAI-compatible server at URL (model `mock`)
- `--debug-no-stream`: disable streaming
- `--debug-send=TEXT`: send TEXT as the first message

## Development

- **Tests:** `xcodebuild test -project Freya.xcodeproj -scheme Freya -destination 'platform=macOS'` (or ⌘U).
- **Lint:** `swiftlint lint` (config in `.swiftlint.yml`; errors fail CI).
- **CI:** `.github/workflows/ci.yml` runs lint, the unit tests and a Release build on every pull request.
- **Releases:** commits follow [Conventional Commits](https://www.conventionalcommits.org). On `main`, release-please keeps a release PR up to date (changelog and `MARKETING_VERSION`). Merging it tags the release, and `.github/workflows/release.yml` builds, ad-hoc signs and attaches `Freya.dmg` and `Freya.zip` to it.
- **App icon:** `swift Resources/Icon/make-icon.swift` regenerates `Resources/AppIcon.icns`.
