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
