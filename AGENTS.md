# Repository Guide (`Otus`)

Otus is a simple, local-first macOS 26+ (Apple Silicon) **Kerb for Capacities** built with SwiftUI, Capacities REST API 2.0 (`URLSession`), macOS Keychain (`Security`), Apple `NaturalLanguage`, `Compression`, and system `sqlite3` — **zero third-party dependencies**.

## Layout

- `Package.swift` — Swift 6.2 tools manifest (`.swiftLanguageMode(.v5)`), exporting `OtusCore` and `Otus`.
- `Sources/OtusCore/`:
  - `Models.swift` — `CalendarDay`, `VaultNote`, `QueueFilter`, `QueueFlag`, `QueueCandidate`, `NoteDecision`, `PendingAction`, `PendingActionGroup`, `SyncProgress`, `PendingSyncReport`.
  - `KeychainTokenStore.swift` — macOS Keychain storage for the Capacities personal API token.
  - `CapacitiesAPIClient.swift` — zero-dependency `URLSession` client for `https://api.capacities.io` with `429 Retry-After` and `Idempotency-Key` support.
  - `CapacitiesSyncEngine.swift` — paginated index sync (`GET /objects/structure`), incremental delta sync (`GET /objects/time?mode=lastUpdated`), lazy Markdown/backlink hydration, and polite background body caching.
  - `SQLiteStore.swift` — local `sqlite3` mirror (`capacities_space`, `capacities_structures`, `capacities_objects`), `note_decisions`, and `pending_actions` (schema v4).
  - `PruningEngine.swift` — ranks candidates (duplicates, short notes, old bookmarks, old unlinked notes, unreviewed daily notes), computes filter counts, suggests merge targets, and composes merge Markdown.
  - `PendingSyncEngine.swift` — groups Merge pairs and applies pending changes to Capacities API 2.0 in safe order (`mergeAppend` first; skips paired `trash` if append fails).
  - `MarkdownParser.swift`, `ZipReader.swift`, `VaultLoader.swift` — Markdown/YAML/CSV parsing, duplicate detection (normalized URLs, stemmed titles, and cached body overlap), local `NaturalLanguage` similarity, and optional backup body seeding.
  - `SampleVault.swift` — small sample Capacities note set for zero-setup exploration.
- `Sources/Otus/` — 3-screen SwiftUI app: `OtusApp.swift`, `AppState.swift`, `ContentView.swift`, `QueueView.swift`, `PendingChangesView.swift`, `DoneView.swift`, `MarkdownRenderView.swift`, `Theme.swift`.
- `Resources/` — `Info.plist`, `Otus.entitlements`, `AppIcon.icns`, `app-icon-1024.png`, `app-icon-256.png`.
- `Tests/OtusCoreTests/OtusCoreTests.swift` — mocked `URLProtocol` tests for sync, lazy hydration, pruning queue ranking, merge composition, and safe ordered sync.

## Commands

```bash
swift test
./scripts/build.sh
codesign -d --entitlements - dist/Otus.app
```
