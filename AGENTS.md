# AGENTS.md

Guide for AI agents working on Freya, a native macOS 14+ notch assistant (SwiftUI + AppKit, Swift 5 mode, `Freya.xcodeproj` only, no `Package.swift`). The README covers the user-facing features; this file covers what is easy to get wrong.

## Architecture

Ports and adapters. Dependencies point inward: `App` → `Window`/`Views`/`Assistant`/`Speech`/`Storage` → `Models`.

- `Sources/Freya/Models/`: state machines, use cases and the **port protocols**. Foundation, Observation and CoreGraphics only. No AppKit, SwiftUI or third-party imports.
- `Sources/Freya/Storage/`: adapters for persistence (`KeychainSecretStore`, `UserDefaultsPreferencesStore`, `LibsqlWorkStore`).
- `App/AppDelegate.swift` is the only composition root. Dependencies are injected by hand. Any `--debug-*` run swaps in in-memory adapters, so it never touches real preferences, the Keychain or the database.
- The main window (`Window/MainWindowController`, `Views/Main/MainView`, sections in `Models/MainSection`; layout: `MainRail` 76 px + `TasksPanel` 208 px (Tasks only) + content) is the entry point: shown on launch and on reopen when `FeatureFlags.mainWindow` is on. The notch gear and the rail's Settings button open the settings window. `RegularActivation` (in `MainWindowController.swift`) keeps the app `.regular` while any window is open and returns to `.accessory` only when none is.
- Ports are `@MainActor protocol …: AnyObject`, except `WorkStore`, `BoardStore` and `ChatHistoryStore`, which are `async` and `Sendable` so blocking database calls stay off the main actor.
- New features get a flag in `FeatureFlags` (`Models/Preferences.swift`) and, if they have settings, a tab in `Views/Settings/`.
- Persisted value types are `Codable` with a custom `init(from:)` that falls back to defaults when a key is missing, so old saved data keeps loading.
- No polling or repeating timers (energy). Schedule one timer for the next fire date via `SchedulerPort`.

## Clean Architecture rules

Freya follows the Dependency Rule: source dependencies point inward, and an inner layer never names anything from an outer one.

| Circle | Freya |
|--------|-------|
| Entities | Value types and state machines in `Models/` (`Preferences`, `NotchStateMachine`, `WorkEntry`, `TaskItem`, `CronJob`, `BoardColumn`, `BoardCard`, `ConversationRecord`) |
| Use cases | Sessions and interactors in `Models/` (`ChatSession`, `ConversationSession`, `DictationSession`, `NotchInteractor`, `BoardSession`, `ChatHistorySession`) |
| Boundaries (ports) | Protocols in `Models/`, defined by the inner layer: `PreferencesStore`, `SecretStore`, `AssistantPort`, `SchedulerPort`, `WorkStore`, `BoardStore`, `ChatHistoryStore` |
| Interface adapters | `Storage/`, `Assistant/`, `Speech/`, `Window/` implement the ports |
| Frameworks and drivers | SwiftUI views, AppKit windows, Keychain, `URLSession`, the libSQL SDK |
| Main | `App/AppDelegate.swift` is the only place that builds concrete types |

Rules to follow when changing code:

1. **Direction:** `Models/` must not import AppKit, SwiftUI, Libsql, Security or anything from an outer folder. If an inner type needs an outside capability, define a port in `Models/` and implement it outside.
2. **Data crossing a boundary** uses the plain records the inner layer defines (`WorkEntry`, `CronAction`), never SDK types. Row, `Statement` and `Database` types from libsql-swift stay inside `LibsqlWorkStore`; map to and from the records there.
3. **One use case per operation.** Put orchestration in a session or interactor in `Models/`. Views and `AppDelegate` only translate input and call it, they hold no business rules.
4. **Every new port ships with an in-memory fake** in `Models/`, matching `InMemoryPreferencesStore` and `InMemoryWorkStore`, so use cases are tested with no database, network or Keychain.
5. **Frameworks stay at the edge.** A new integration (Slack, Notion) is an adapter behind a port, not a call from a view or from a use case.
6. **Construction only in `AppDelegate`.** Inner layers receive their dependencies through the initializer; they never create a concrete adapter themselves.
7. **No cycles between folders.** If two folders need each other, extract a port into `Models/`.
8. **Interfaces stay small.** Split a port instead of adding methods that only one client uses (see `SecretStore` and `PreferencesStore` as separate ports).

Known gaps, so you don't copy them: `Preferences` and `AppSettings` use `@Observable`, which ties inner types to the Observation framework; `WorkStore` has one port for three record kinds and may be split when it grows.

## Board and chat history (local database)

The kanban board (`BoardStore`: `Board`, `BoardColumn`, `BoardCard`; several boards, each with its own columns) and the chat history (`ChatHistoryStore`: `ConversationRecord`, `StoredMessage`) are **always on** and always stored in the local libSQL file; they are not behind `FeatureFlags.workStore`. `BoardSession` (selected board, search `query`, `BoardLens` views) and `ChatHistorySession` in `Models/` hold the use cases; `BoardView` and `ChatHistoryView` only call them. `LibsqlWorkStore` implements all three ports (schema v5: `boards` table with a nullable `parent_id` for sub-boards, `board_columns.board_id`, `checklist_items`). `AppDelegate.stores(settings:debug:)` builds one instance, and `FeatureFlags.workStore` plus the Turso URL and token only decide whether it opens as an embedded replica. The sessions keep the instance they were built with, so a change of Turso settings applies to them at the next launch. Debug runs use `InMemoryBoardStore`, `InMemoryChatHistoryStore` and `InMemoryWorkStore`.

## Card checklist

Each card has an optional checklist; its progress is done/total. Port `ChecklistStore` (+ `InMemoryChecklistStore`) in `Models/ChecklistStore.swift`, implemented by `LibsqlWorkStore` (table `checklist_items`; deleting a card, column or board also deletes its items in SQL). `BoardSession(store:checklist:)` exposes `allChecklistItems`, `checklist(for:)`, `progress(of:)` and the add/toggle/rename/delete/move use cases; `BoardToolbox` has `board_add_checklist_item`, `board_toggle_checklist_item` and `board_delete_checklist_item`.

## Slack integration

Opt-in (`FeatureFlags.slack`, off by default). Port `SlackPort` (+ `InMemorySlack`) in `Models/`; `SlackShareSession` builds the messages (`SlackMessageFormatter`, mrkdwn) and reports `status`; adapter `Integrations/SlackWebAPIClient` (`auth.test`, `chat.postMessage` over `URLSession`; request/response building in `Models/SlackWire`). The bot token lives in the Keychain (service `com.freya.app.slack`, account `bot-token`) behind `AppSettings.slackSecrets`; the channel is `Preferences.slackChannel`. Needs the bot scope `chat:write` and the bot invited to the channel. `AppDelegate` is the only place that builds the client; debug runs use `InMemorySlack`. `MainView` shows a toast when the share status becomes sent or failed.

## Work store (Turso / libSQL)

The sync and the cron/log/task records are opt-in (`FeatureFlags.workStore`, off by default). The same database file also holds the board and chat history (above). The work store holds cron jobs, the work log and tasks. Daily reports and weekly plans are **not** stored; they go to Slack in a later change.

- Port, record types and `InMemoryWorkStore`: `Models/WorkStore.swift`. Adapter: `Storage/LibsqlWorkStore.swift`, an `actor` that owns the `Database` and `Connection`.
- Default file: `~/Library/Application Support/Freya/freya.db`. With a Turso URL and token it opens as an embedded replica. It syncs explicitly on open and after each write, never on an interval. A failed sync after a write keeps the local write and is reported by `checkConnection()`.
- Schema is versioned with `PRAGMA user_version` (v5: v2 added the board and chat history tables, v3 `boards` and `board_columns.board_id`, v4 the nullable `boards.parent_id` for sub-boards, v5 `checklist_items`). IDs are UUID text, dates are ISO-8601 text, every table has `created_at` and `updated_at`. A database with a newer version is refused.
- The Turso token lives in the Keychain (service `com.freya.app.turso`, account `auth-token`); the URL is `Preferences.tursoURL`.
- Cron jobs are only stored. `CronAction` is `reminder(text)` or `llmPrompt(prompt)`. Nothing runs them yet.

### libsql-swift 0.3.2 gotchas (technical preview, pinned with `exactVersion`)

- Local file: `Database(path)` with **no label**. Replica: `Database(path:url:authToken:...)`. `syncInterval` defaults to 0; leave it that way.
- Rows are read by column **index** (`row.get(i)`, `getString`, `getInt`, ...). `getInt`/`getString` throw on NULL.
- Parameters are `[ValueRepresentable]`. `Bool` and `Optional` do not conform: pass 0/1 and `Value.null`.
- `Rows.next()` uses `try!`, so a row-level error crashes the app instead of throwing.
- The SDK types are not `Sendable`. Keep them inside the actor.
- The binary is a static universal (arm64 + x86_64) library, so nothing needs embedding or re-signing.
- The sync path against a real Turso instance has not been exercised yet, only the local file.

## Project file (`Freya.xcodeproj/project.pbxproj`)

- Do not let the `xcodeproj` Ruby gem or Xcode-style tooling rewrite it wholesale: the file contains pre-existing duplicate `PBXFileReference`/`PBXBuildFile`/group entries, and a rewrite deletes ~150 lines of unrelated churn. Edit it surgically.
- Only one of each duplicated group is referenced from the main group. Check which one before adding a file to a group.
- `FreyaTests` is a **hostless** bundle that compiles the app sources directly. There is no `Freya` module to import, so test files must not use `@testable import Freya`.
- A new file under `Models/` must be added to the Sources phases of **both** targets (this includes `MainSection`, `BoardLens`, `SlackPort`, `SlackShareSession`, `SlackMessageFormatter`, `SlackWire`, `BoardStore`, `BoardSession`, `ChatHistoryStore`, `ChatHistorySession`). Files under `Window/`, `Views/` (including `Views/Main/MainRail` and `TasksPanel`, `Views/Integrations/`) and `Integrations/` go only in the app target. A new adapter that imports `Libsql` and is tested must be in both too, and `Libsql` must be linked to both targets.
- Keep `Freya.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` committed. `xcuserdata` is git-ignored.

## Commands

```sh
swiftlint lint --quiet        # 8 existing warnings at the time of writing; do not add new ones
xcodebuild test -project Freya.xcodeproj -scheme Freya -destination 'platform=macOS,arch=arm64' -derivedDataPath build
xcodebuild build -project Freya.xcodeproj -scheme Freya -configuration Release -destination 'platform=macOS' -derivedDataPath build CODE_SIGNING_ALLOWED=NO
```

CI (`.github/workflows/ci.yml`, `macos-15`) runs the lint job, the test job and a Release build on every pull request. `release.yml` uses release-please and ad-hoc signs with `Resources/Freya.entitlements` under the hardened runtime. Commits follow Conventional Commits because release-please reads them.

## Tests

- Test files import only `XCTest` and use the app types directly. Write fakes inside the test file (`private final class Mic: SpeechRecognizing`).
- `LibsqlWorkStoreTests` run migrations and CRUD against a temp local file with no network.
