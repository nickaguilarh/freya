# AGENTS.md

Guide for AI agents working on Freya, a native macOS 15+ notch assistant (SwiftUI + AppKit, Swift 5 mode, `Freya.xcodeproj` only, no `Package.swift`). The README covers the user-facing features; this file covers what is easy to get wrong.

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

The kanban board (`BoardStore`: `Board`, `BoardColumn`, `BoardCard`; several boards, each with its own columns) and the chat history (`ChatHistoryStore`: `ConversationRecord`, `StoredMessage`) are **always on** and always stored in the local libSQL file; they are not behind `FeatureFlags.workStore`. `BoardSession` (selected board, search `query`, `BoardLens` views) and `ChatHistorySession` in `Models/` hold the use cases; `BoardView` and `ChatHistoryView` only call them. `LibsqlWorkStore` implements all three ports (schema v7: `boards` table with a nullable `parent_id` for sub-boards, `board_columns.board_id`, `checklist_items`). `AppDelegate.stores(settings:debug:)` builds one instance, and `FeatureFlags.workStore` plus the Turso URL and token only decide whether it opens as an embedded replica. The sessions keep the instance they were built with, so a change of Turso settings applies to them at the next launch. Debug runs use `InMemoryBoardStore`, `InMemoryChatHistoryStore` and `InMemoryWorkStore`.

## Card activity (metrics trail)

`CardActivityStore` (+ `InMemoryCardActivityStore`) in `Models/CardActivity.swift`, implemented by `LibsqlWorkStore` (table `card_events`, schema v11). Append-only and with no foreign keys, so events outlive their card or column (column titles are copied into `from`/`to`). `BoardSession` records them best effort (failures never block an edit): created, deleted, moved between columns (with `toIsDone`), and one event per changed field on edit (title, notes, priority, due date, labels), plus checklist add/done/reopened/removed. Reordering inside a column is not recorded. Metrics read `activity(since:)`; the expanded card shows `history(of:)`. Nothing aggregates them yet.

## Card checklist

Each card has an optional checklist; its progress is done/total. Port `ChecklistStore` (+ `InMemoryChecklistStore`) in `Models/ChecklistStore.swift`, implemented by `LibsqlWorkStore` (table `checklist_items`; deleting a card, column or board also deletes its items in SQL). `BoardSession(store:checklist:)` exposes `allChecklistItems`, `checklist(for:)`, `progress(of:)` and the add/toggle/rename/delete/move use cases; `BoardToolbox` has `board_add_checklist_item`, `board_toggle_checklist_item` and `board_delete_checklist_item`.

## Assistant wire (Chat Completions and Responses)

`OpenAICompatibleClient` talks to OpenAI through the **Responses API** (`OpenAIResponsesWire`, `AssistantRequestConfig.useResponses` = provider OpenAI) because Chat Completions refuses function tools while a model reasons. It is stateless (`store: false`): after a tool call the model's output items, reasoning included, go back verbatim (`Turn.raw`, `WireMessage.assistantToolCalls(raw:)`). Tool definitions are flat with `strict: false`. Compatible servers (Ollama, LM Studio) stay on Chat Completions, where a 400 about `reasoning_effort` retries with `reasoning_effort: "none"` and any other first-request 400 retries without tools. If Responses refuses the first request of a reply (400/404/405/422) the client falls back to Chat Completions for the session and records why in the message context ("## Notes"); an error after a tool round is never swallowed. Verified against stubs only: the first real run against OpenAI is the check.

Each MCP server can carry the user's own notes for the AI (`MCPServerConfig.instructions`, edited from the bubble button on its row in Integrations). `AIToolRegistry.usageNotes(for:)` returns them only for integrations whose tools are offered in that request, and the chat client and the automation runner append them to the instructions, so they cost nothing otherwise. Editing the notes does not reconnect the server (`sameConnection`).

## Chat memory

`ChatHistoryToolbox` (`memory_search`, `memory_read`; read-only, `features.chatMemory`, on by default) lets the assistant look things up in the saved chats only when the answer is not in the conversation: nothing is added to the prompt, so the standing cost is two short tool schemas. `memory_search` without a query returns a map of the newest chats (id | date | title); with a query it returns the best matching messages. It reads through `ChatHistoryStore` and the `ChatSearchStore` port (`searchMessages(query:limit:)`), implemented by `LibsqlWorkStore` with an FTS5 index (`chat_messages_fts`, schema v10, kept in sync by triggers on `chat_messages`; words are prefix terms ORed and ranked by bm25) and by `InMemoryChatHistoryStore`. No embeddings: on real commit messages a vector search (OpenAI or local e5) did not beat keyword search, so add vectors only if recall proves weak.

## Automations and projects

`Automation` (schedule `manual`/`once`/`daily`, action `reminder`/`prompt`/`tool`, deliveries, `ToolPolicy`) and `Project` (repo paths, Slack channel, board) are always on and stored in the local libSQL file (`LibsqlWorkStore` implements `AutomationStore` and `ProjectStore`; structured fields are JSON text). `AutomationSession` arms ONE one-shot timer through `SchedulerPort` for the earliest next fire, re-planned after every change, run and wake (`systemDidWake` runs missed fires of the last 12 h once); it never runs an automation concurrently with itself and delivers through `NotificationPort` and the `AutomationDeliveryPorts` closures. `ProjectSession` holds the project CRUD. Projects can nest via `parentID`; a sub-project inherits repos, Slack channel and board from the nearest ancestor when its own are empty (`ProjectSession.effective`). Automations take parameters (`{{name}}` in the prompt, overridable per run, exposed as arguments of the `shortcut_<name>` tool and of `automation_run_now`); `ToolPolicy` is `readOnly` or `all`, and an automation can instead list the exact tools it may use (`allowedTools`, the editor's Tools → Custom), so a run can send a message or reply in a thread only if you pick the send tool; each run leaves an in-memory `AutomationRunTrace` (details sheet, "Ask in chat"), and chat messages carry a hidden persisted `context` so follow-ups know how the answer was produced. Debug runs use `InMemoryAutomationStore` and `InMemoryProjectStore`.

## Slack integration

Slack goes through the tools of the Slack MCP server (OAuth sign-in in Integrations → MCP servers), so there is no bot token and no separate card. Port `SlackPort` (+ `InMemorySlack`) in `Models/`; adapter `SlackMCPClient` (`Models/SlackMCPPort.swift`) finds the `*send_message` and `*search_channels` tools by suffix, reads the argument names from their schemas and resolves `#name` to a channel id; `SlackShareSession` builds the messages (`SlackMessageFormatter`, mrkdwn) and reports `status`. The default channel is `Preferences.slackChannel` (a field in the MCP servers card, shown when a slack.com server exists). `AppDelegate` is the only place that builds the client; debug runs use `InMemorySlack`. `MainView` shows a toast when the share status becomes sent or failed.

## Voice

Replies are spoken by `RoutingSynthesizer` (`Speech/VoiceRouter.swift`), which picks from `FeatureFlags.speechVoice` (`kokoro` default, `openAI`, `apple`) on every reply; `voiceEngine` is only for speech to text. `KokoroSynthesizer` runs Kokoro-82M (v3, streaming per sentence, played with `AVAudioPlayerNode`) through the FluidAudio package (0.18.6 pinned with `exactVersion`, app target only). The model is **never downloaded implicitly**: Settings ▸ Voice ▸ Download calls `KokoroSynthesizer.download()` (one opaque step, so the UI shows an indeterminate "Downloading…"), and a flag in `UserDefaults` remembers it finished. Until the model is ready, or if loading or synthesis fails before any audio, the reply goes to the Apple voice (`fallback`) and the conversation goes on. The state is exposed through the `VoiceModelStatus` port (+ `InMemoryVoiceModel`). `KokoroVoices.resolve` picks `ef_dora` for `es*` and `af_heart` otherwise when the voice setting is empty. `--debug-*` runs use Apple for the Kokoro slot and never download anything.

FluidAudio is added with the `TTS` trait only (`traits = ( TTS, );` on its package reference in the pbxproj). Its default `NemoTextProcessing` trait links a Rust static library that exports the same `_rust_eh_personality` as libsql-swift and fails the link with a duplicate symbol; without it the TTS frontends pass text through unchanged (no NeMo number normalization). Do not re-enable it unless libsql or FluidAudio stop clashing.

Barge-in: while a reply is spoken in a continuous conversation, `MicVoiceActivityDetector` opens the microphone with voice processing (echo cancellation) and a sustained-level threshold, and cuts the speech off when the user talks (`FeatureFlags.voiceBargeIn`). The wake word is postponed.

## Work store (Turso / libSQL)

The sync and the cron/log/task records are opt-in (`FeatureFlags.workStore`, off by default). The same database file also holds the board and chat history (above). The work store holds cron jobs, the work log and tasks. Daily reports and weekly plans are **not** stored; they go to Slack in a later change.

- Port, record types and `InMemoryWorkStore`: `Models/WorkStore.swift`. Adapter: `Storage/LibsqlWorkStore.swift`, an `actor` that owns the `Database` and `Connection`.
- Default file: `~/Library/Application Support/Freya/freya.db`. With a Turso URL and token it opens as an embedded replica. It syncs explicitly on open and after each write, never on an interval. A failed sync after a write keeps the local write and is reported by `checkConnection()`.
- Schema is versioned with `PRAGMA user_version` (v11: v2 added the board and chat history tables, v3 `boards` and `board_columns.board_id`, v4 the nullable `boards.parent_id` for sub-boards, v5 `checklist_items`, v6 `automations` and `projects`, v7 `chat_messages.context` and `automations.parameters_json`, v8 `automations.allowed_tools_json`, v9 `projects.parent_id` for sub-projects, v10 the FTS5 index `chat_messages_fts`, v11 `card_events`). IDs are UUID text, dates are ISO-8601 text, every table has `created_at` and `updated_at`. A database with a newer version is refused.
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
- A new file under `Models/` must be added to the Sources phases of **both** targets (this includes `MainSection`, `BoardLens`, `SlackPort`, `SlackShareSession`, `SlackMessageFormatter`, `SlackMCPPort`, `MCPOAuth`, `BoardStore`, `BoardSession`, `ChatHistoryStore`, `ChatHistorySession`, `VoiceModelStatus`). Files under `Window/`, `Views/` (including `Views/Main/MainRail` and `TasksPanel`, `Views/Integrations/`) and `Integrations/` go only in the app target. A new adapter that imports `Libsql` and is tested must be in both too, and `Libsql` must be linked to both targets.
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
