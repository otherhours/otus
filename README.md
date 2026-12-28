<p align="center">
  <img src="Resources/app-icon-256.png" width="128" height="128" alt="Otus app icon" />
</p>

# otus

A quiet local-first macOS 26+ companion for curating your **Capacities** library — SwiftUI, system `sqlite3`, macOS Keychain, Apple `NaturalLanguage`, and Capacities REST API 2.0 with **zero third-party dependencies**.

Otus caches your Capacities space locally, flags notes that are *potentially* useless, outdated, or redundant (possible duplicates by URL, stemmed title, or body text; short notes; old bookmarks; old unlinked notes; and unreviewed daily notes), and lets you review them **one at a time**:

- **Keep (`K`)** — still worth having; permanently hidden from Queue.
- **Rework (`R`)** — mark as needing rework (optional note) and open it directly in Capacities (`O`).
- **Merge into… (`M`)** — append its text into another existing Capacities note and queue the old note for Trash.
- **Skip (`Space`)** — decide later.
- **Trash (`⌫`)** — queue soft-delete (`hardDelete=false`) to recoverable Capacities Trash.
- **`⌘Z` Undo** — instantly undo any decision before you hit **Sync**.

## Three Screens

1. **Queue (`⌘1`)** — one note at a time with filter pills (`All`, `Duplicates`, `Old Pages`, `Weblinks`, `Short Notes`, `Daily Notes`).
2. **Pending (`⌘2`)** — review queued **Merge** and **Trash** changes, then click **Sync to Capacities (`⇧⌘S`)**. Merges always append to the target note first; the source is only trashed if the append succeeds.
3. **Done (`⌘3`)** — browse `Kept`, `Needs Rework`, `Merged`, and `Trashed` notes anytime, with one-click **Put Back**.

## Download & Updates

Prebuilt Apple Silicon (`arm64`) DMGs with `.sha256` checksums are published on GitHub Releases (`v0.1.1` latest published; `otherhours/otus` is currently private). Builds are ad-hoc signed rather than notarized, so on first launch clear quarantine with `xattr -cr /Applications/Otus.app` or use **System Settings → Privacy & Security → Open Anyway**.

- **Zero phone-home updates:** Otus never contacts GitHub for update checks or telemetry. Its only remote origin is `https://api.capacities.io` when you explicitly sync or hydrate notes.
- **Homebrew tap status:** Because `otherhours/otus` is private, it is not yet listed in the public `otherhours/homebrew-tap`. A ready-to-publish Cask template lives at [`packaging/homebrew/otus.rb.template`](packaging/homebrew/otus.rb.template) for when the repository goes public (`brew update && brew outdated --cask otus` / `brew upgrade --cask otus`).

## Build & Run

```bash
swift test
./scripts/build.sh
open dist/Otus.app
```

Paste your token from **Capacities → Settings → Capacities API → Generate Token** (saved in macOS Keychain), or click **Try Sample Notes** first. Optionally choose **Capacities → Load Note Text from Local Backup…** to pre-fill note bodies and links from a local backup folder/ZIP in under a second.
