# Product

<!-- impeccable:product-schema 1 -->

## Platform

macos

## Stack

delegated: Native macOS 26+ SwiftUI + system `sqlite3` + `URLSession` (Capacities REST API 2.0) + macOS Keychain (`Security.framework`) + Apple `NaturalLanguage` + `Compression`, Swift Package Manager (`Package.swift`), zero third-party dependencies.

## Users

- **Primary:** Hugo (personal Capacities space cleanup on macOS).

## Product Purpose

Otus is **"Kerb for Capacities"**: a simple, calm macOS app that caches your Capacities space locally in SQLite, finds notes that are *potentially* useless, outdated, redundant, or disconnected, and lets you review them **one at a time** with four honest actions:

1. **Keep (`K`)** — still worth having; permanently hidden from the Queue.
2. **Rework (`R`)** — mark as needing rework (optional note) and open it directly in Capacities.
3. **Merge into… (`M`)** — append its content into another existing Capacities note and queue the old note for Trash.
4. **Trash (`⌫`)** — queue soft-delete (`hardDelete=false`) to recoverable Capacities Trash.

Nothing in Capacities changes until you review **Pending** and click **Sync to Capacities (`⇧⌘S`)**.

## Hard Invariants

- Zero third-party dependencies in `Package.swift`.
- Outbound network strictly for `https://api.capacities.io`; API token stored only in macOS Keychain.
- Safe merge ordering: `POST /blocks/append` on target always runs **before** `DELETE /object?hardDelete=false` on source; a failed append skips the paired trash.
- Timezone-independent `YYYY-MM-DD` calendar dates.
- Never log note titles, bodies, URLs, or API tokens.
