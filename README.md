# Freya — Phase 1: Notch Shell

Native macOS 14+ agent app (SwiftUI + AppKit). The only third-party dependency is the libSQL SDK, used by the optional work store. This phase only has the notch overlay, the geometry detection and the expand/collapse state machine. AI modules plug in later.

## Build and run

Open `Freya.xcodeproj` in Xcode and run the `Freya` scheme (⌘R). There is no Dock icon, and the notch appears at the top of the screen.

Already configured: macOS 14.0 target, `LSUIElement = YES` in `Resources/Info.plist`, bundle id `com.freya.app`, Swift 5 mode, sandbox off, ad-hoc signing (Sign to Run Locally). To use your own signing, change Team and Bundle Identifier under Signing & Capabilities. Stop the app with the Stop button, or `pkill -x Freya`.

New `.swift` files: create them inside `Sources/Freya/<folder>` through Xcode (File ▸ New ▸ File, target Freya).

## Main window
Freya opens its main window on launch and whenever you open Freya again (Finder, Spotlight, `open`). It has an icon rail with **Tasks**, **History**, **Integrations** and a **Settings** button. Turn it off in Settings > Features > "Open the main window"; then launch and reopen open the settings, as before. On first launch the settings open in front of it. The notch and its gear work as always. While a window is open Freya shows a Dock icon and a menu bar, and drops back to a menu-bar-less agent app when the last window closes.

- **Tasks**: a panel with a search field (⌘F, it filters the cards, Esc clears it), your boards with a progress bar each (a new board with the "+"; right-click to rename, recolor or delete) and the views Today, This week and Overdue with their counters. Beside it, the selected board is a kanban board.
- **Integrations**: Slack. Turn it on, paste a bot token (Keychain item `com.freya.app.slack`, scope `chat:write`), set a channel such as `#general` and invite the bot to it with `/invite`. Then right-click a card > "Send to Slack", or send a board summary from this page.
- Each board is a kanban board. Add, edit, delete and drag cards between columns. The columns are customizable: rename, reorder, add, delete (moving or deleting their cards), set a color, mark one as "done" and set a WIP limit. A new board starts with To Do, Doing and Done.
- **History**: your chat conversations, saved as you chat. Search, preview, rename, delete, or "Continue in notch" to reopen one in the notch chat.
- **Stored where**: the board and the history live in the local database `~/Library/Application Support/Freya/freya.db`, always, with no account and no flag. Turning on the work store and entering a Turso URL and token makes that same file an embedded replica (changes apply at the next launch). Debug runs keep everything in memory. Nothing else leaves your Mac unless you set up Turso.

## Using the AI
Open Settings with the gear in the top-right corner of the expanded notch, or with the Settings button in the main window's rail. Then go to the AI tab.

- **OpenAI**: paste your API key and press Save key. The model defaults to `gpt-4o-mini`.
- **OpenAI-compatible**: set the base URL (for example `http://localhost:11434/v1` for Ollama, or `https://openrouter.ai/api/v1`) and the model. A key is optional for local servers.
- **Model**: once the key (or local URL) works, the model is a picker filled from the provider's own `GET {base}/models` list, newest first. For OpenAI, embedding, speech and image models are hidden. Until then it's a text field.
- **Test connection** reloads that list and reports how many models were found.

The key is stored in the Keychain and never in the preferences file. Plain `http` is accepted only for local hosts (`localhost`, `127.0.0.1`, `*.local`), so a key can't cross the internet unencrypted. With ad-hoc signing (Sign to Run Locally) macOS may ask for Keychain access again after each rebuild. Setting a Team under Signing & Capabilities makes it stable.

## Settings
The settings open by themselves the first time you launch Freya, so you can add your API key. Later, use the gear in the expanded notch or the Settings button in the main window. The window has a sidebar like System Settings.

- **AI**: provider, base URL, model, API key, test connection
- **Storage**: optional Turso work store (URL, token, test connection). Off by default, see [Work store (Turso)](#work-store-turso)
- **Personalization**: assistant instructions (system prompt), status-dot color, text size, panel size, hover delay, auto-collapse delay
- **Features** (flags): open the main window, work store (off by default), expand on hover, collapse automatically, show status dot, animate status dot, focus the prompt on open, stream replies
- **About**: version, reset settings, quit

Everything applies immediately, with no restart.

## Teleprompter
Choose it with the icon at the top left of the notch (Settings > Teleprompter turns it off). Write or paste a script and press Start. In Settings > Teleprompter, "AI replies" can open each finished reply in the teleprompter automatically. The text scrolls under the camera; the controls are restart, play/pause, slower/faster and edit. Keys: Space plays or pauses, Up/Down change the speed, Left restarts, Esc closes the notch. While reading, the notch ignores outside clicks (turn this off in Settings > Teleprompter > Keep open while reading). Text size and speed are in Settings > Teleprompter. The scrolling runs on Core Animation, so it costs no CPU.

## Work store (Turso)
An opt-in database for your cron jobs, work log and tasks, with optional Turso sync. It is off by default. The board and chat history (see Main window) are stored in the same local file regardless of this flag; the flag only enables these records and the Turso replica.

- **Stored**: cron jobs (name, expression, action kind `reminder` or `llmPrompt`, payload), work log entries and tasks. Cron jobs are only saved for now; nothing runs them yet.
- **Not stored**: daily reports and weekly plans. They are built from the work log and tasks and go to Slack in a later change.
- **Local file**: `~/Library/Application Support/Freya/freya.db`. It works on its own, with no account.
- **Turso sync (optional)**: turn on the work store flag in Settings > Features, then open Settings > Storage, enter the database URL (`libsql://...`) and the auth token, and press Save and Test connection. The token goes to the Keychain, never to the preferences file. Without a URL and token the database stays local.
- **How it syncs**: the local file is an embedded replica of the Turso database. Freya syncs explicitly when it opens the database and after each write. There is no sync interval and no polling.
- **Privacy**: besides preferences and the Keychain secrets, Freya persists only this database (work store records, the board and the chat history). With a Turso URL set, the stored rows are sent to that database and nowhere else.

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
  - `MainSection`: the rail sections of the main window
  - `SlackPort`, `SlackShareSession`, `SlackMessageFormatter`, `SlackWire`: the Slack port with its fake, the share use case, the mrkdwn formatter and the request/response builder
  - `BoardStore`, `BoardSession`: the kanban board port, its in-memory fake and the board use cases
  - `ChatHistoryStore`, `ChatHistorySession`: the chat history port, its fake and the history use cases
  - `WorkStore`: the `WorkStore` port plus `WorkEntry`, `TaskItem`, `CronJob` and an in-memory implementation
  - `NotchGeometry`, `ScreenMetrics`, `NotchState` (`@Observable`), `NotchBehavior`
- `Assistant/`: `OpenAICompatibleClient` (`URLSession` only)
- `Integrations/`: `SlackWebAPIClient` (`URLSession` only)
- `Storage/`: `KeychainSecretStore`, `UserDefaultsPreferencesStore`, `LibsqlWorkStore` (local file plus optional Turso replica)
- `Window/`: AppKit adapters. `NotchPanel`, `NotchHostingView`, `NotchWindowController` (`PanelPort`), `MainWindowController`, `SettingsWindowController`, `NSEventDismissalMonitor`, `TaskScheduler`, `ScreenMetricsProvider`
- `Views/Teleprompter/`: the teleprompter module and its Core Animation scroller (`Models/TeleprompterSession` holds the reading state)
- `Views/Main/`, `Views/Board/`, `Views/History/`, `Views/Integrations/`: the main window (rail, Tasks panel), the kanban board, the chat history and the integrations page
- `Views/`: SwiftUI. Notch views, `ChatModule`, `StatusDot`, and `Settings/` (one file per tab)
- `App/`: `@main`, `AppDelegate` (the composition root) and `DebugOptions` (`--debug-main` opens the main window in a debug run)

## Tests
`Cmd+U` in Xcode, or `xcodebuild -project Freya.xcodeproj -scheme Freya test`. The `FreyaTests` target compiles `Models/` and `Storage/` directly, so it needs no host app and never opens the panel.

## Plugging in a module
Implement `NotchModule` (`Views/NotchModule.swift`) and pass it to `NotchWindowController` in `AppDelegate`. `ChatModule` is the reference. Call the `notchSetInteraction` environment value to say how much your module needs the notch to stay open: `.active` while it is busy or being typed into (no auto-collapse), `.pinned` to also ignore outside clicks (Esc still closes), `.none` otherwise.

To connect a real LLM, implement `AssistantPort` (`Assistant/OpenAICompatibleClient.swift` is the reference implementation) and pass it to `ChatSession` in `AppDelegate`.

## Verification
1. **Hover**: rest the pointer on the notch for 150 ms or more and it expands. A quick pass does nothing.
2. **Click**: clicking the collapsed notch expands it immediately.
3. **Collapse**: click outside, press Esc, or press the chevron button.
4. **Menu bar**: while collapsed, the status items next to the notch stay clickable.
5. **Full screen and Spaces**: put an app in full screen (⌃⌘F) and switch Spaces. The notch stays visible and works.
6. **External monitor**: on a display with no notch you get a centered 200×34 pill. Connecting, disconnecting or changing resolution repositions it without a relaunch.

## Developer launch arguments
Any `--debug-*` run uses in-memory storage, so it never touches your real preferences, Keychain or work store database.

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
