# Security Policy

## Local-First Storage & Strict Network Boundary

Otus is a personal local-first macOS companion built specifically for Capacities:

- **Zero third-party dependencies** in `Package.swift`.
- **App Sandbox enabled** (`com.apple.security.app-sandbox = true`) in `Resources/Otus.entitlements`.
- **Single remote origin:** Outbound HTTPS (`com.apple.security.network.client`) connects exclusively to the official Capacities API (`https://api.capacities.io`) when you explicitly sync or hydrate notes. Zero analytics, telemetry, crash reporters, or third-party endpoints.
- **Keychain credential storage:** Your Capacities personal API token is stored strictly in macOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) — never written to SQLite, plist preferences, or logs.
- **Recoverable deletes:** Every Trash sync calls `DELETE /object?id=<uuid>&hardDelete=false` so objects move to recoverable Capacities Trash.
- **Idempotent writes:** Create and append mutations attach deterministic `Idempotency-Key` headers so retries never duplicate blocks or objects.
- **No sensitive logging:** Note titles, Markdown contents, URLs, personal reflections, and tokens are never logged.

## Updates & Zero Phone-Home Policy

Otus follows the suite's minimum-necessary-network convention:

- **No update pings or telemetry:** While Otus enables `com.apple.security.network.client` solely to reach `https://api.capacities.io` on explicit user sync or hydration, it **never** contacts GitHub or any author-controlled endpoint for update checks, telemetry, or analytics.
- **External updates only:** Updates happen strictly outside the app via GitHub Releases, and via the `otherhours/tap` Homebrew Cask once `otherhours/otus` is public (ready-to-publish template at [`packaging/homebrew/otus.rb.template`](packaging/homebrew/otus.rb.template)).
- **Checksummed release assets:** Release DMGs are ad-hoc signed (not notarized with an Apple Developer ID) and ship with published `.sha256` checksums (`Otus-<version>-arm64.dmg.sha256`).
