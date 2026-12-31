# Changelog

The project uses semantic versioning. Before 1.0.0, a minor version may change the `CrashReporting` API or what is scrubbed from events.

## 0.2.2

- Turning crash reports off sends nothing more and deletes the reports still waiting on the device. Before, closing Sentry tried to send them, and those that could not be sent stayed for later. This also holds when reports are turned off while Sentry is still starting.
- Sentry is always started and stopped on the main thread. Before, a start from another thread could turn Sentry back on just after reports were turned off. Reports left by an earlier launch or version are deleted at the next start while the switch is off.
- Waiting reports are kept in a folder per app, `SwiftCrashReporting/<bundle identifier>` in the caches folder, so deleting them never touches another app's. Reports left by an earlier version are moved there and still sent. The exception is a crash left by an earlier version of a Mac app without a sandbox: it stays where it is, because it cannot be told apart from one of another app with the same name.

## 0.2.0

- The scrubber now also replaces email addresses with `<email>` and mounted volumes (`/Volumes/…`) with `<volume>`, and reaches nested values inside the allowed contexts.
- `scripts/upload-dsyms.sh` works with Sentry organization tokens: they use their own URL, and `SENTRY_URL` is set to the EU address only for other tokens. The README explains how to add the token from the clipboard, since the interactive prompt cuts input at 128 characters.

## 0.1.0

First release.

- `CrashReporting`: a small wrapper around the Sentry Cocoa SDK for macOS 15+ and iOS 17+, started with `CrashReporting.start(dsn:distribution:)` and used through `capture` and `breadcrumb`.
- EU only: any DSN other than `*.de.sentry.io` is rejected.
- No user, installation or device identifier; screenshots, view hierarchy, automatic breadcrumbs, `extra` data and similar content are off or dropped. Events are scrubbed of home-folder paths, URLs and host names, and only short label breadcrumbs are kept.
- Nothing is sent in DEBUG builds, unit tests, previews, UI tests or while the user's switch is off. `CrashReporting.isEnabled = false` closes the SDK at once.
- `CrashReportingSettingsRow`: a SwiftUI settings row for the opt-out switch.
- `scripts/upload-dsyms.sh` uploads dSYMs to the EU Sentry.
