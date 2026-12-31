# swift-crash-reporting

Privacy-first crash and error reporting for Swift apps (macOS 15+ and iOS 17+): a small wrapper around the
[Sentry Cocoa SDK](https://github.com/getsentry/sentry-cocoa) (EU region, no persistent identifier,
no content, opt-out switch). macOS 15+ and iOS 17+. Companion to `swift-telemetry`.

## Privacy guarantees

- **EU only.** The DSN must be `*.de.sentry.io`; any other DSN is rejected (`assertionFailure` in DEBUG, ignored in release).
- **No persistent identifier.** `user` and the installation ID are removed in `beforeSend`; `sendDefaultPii = false`;
  session tracking is off; server name, request and extra data are dropped.
- **Minimal content & scrubbing.** Screenshots, view hierarchy, session replay, automatic breadcrumbs, network breadcrumbs and tracking,
  failed-request capture, app hang and performance tracing, logs, metrics, `extra`, `NSError` `user info`, and stack-frame local variables are all off or dropped.
  Only breadcrumbs added with `CrashReporting.breadcrumb(_:)` are kept, and only short labels (letters, digits, `_-.+`, at most 40 characters,
  the same idea as SwiftTelemetry's `.label`).
- **Scrubbing.** Messages, exception values, breadcrumb messages, stack frame file names, debug image paths, and nested values in allowed contexts (`os`, `device`, `app`, `runtime`) have home-folder paths (`/Users/…`, `/home/…` → `~`), mounted volumes (`/Volumes/…` → `<volume>`), UUID folder names such as the iOS app container (`<container>`), URLs (`<url>`), email addresses (`<email>`), host names, and IP addresses (`<host>`) scrubbed. Tags other than `category` and `distribution` are dropped. Relative file names after `~`/`<volume>` and non-matching text in exception messages are kept for debugging, so callers should still avoid embedding user text in error descriptions.
- **Nothing is sent** in DEBUG builds, unit tests, SwiftUI previews, UI tests, or while the user has the switch off.
  Turning the switch off closes the SDK immediately and deletes reports still waiting to be sent, without sending them; no restart is needed. Turning it on again restarts it for the current launch.
- **Environment:** `production` for App Store and direct releases, `testflight` for TestFlight (sandbox receipt; on macOS an
  `AppTransaction` check decides, and nothing is sent if it cannot be resolved). The `distribution` tag is `appStore` or `direct`.

## API

```swift
import SwiftCrashReporting

CrashReporting.start(
    dsn: "https://<key>@<org>.ingest.de.sentry.io/<project>",
    distribution: .appStore,   // or .direct for Developer ID
    isUITest: ProcessInfo.processInfo.arguments.contains("-UITest")
)

CrashReporting.capture(error, category: "export")   // label-only category
CrashReporting.breadcrumb("export_started")          // optional, label only

CrashReporting.isEnabled = false                     // the user's switch (default true)
```

Settings row, next to `TelemetrySettingsRow` (own defaults key `SwiftCrashReporting.isEnabled`):

```swift
Form {
    TelemetrySettingsRow()
    CrashReportingSettingsRow()
}
```

## dSYM upload

`scripts/upload-dsyms.sh <org> <project> [dsym-path]` uploads dSYMs to the EU Sentry with `sentry-cli`
(`brew install getsentry/tools/sentry-cli`). The token comes from `SENTRY_AUTH_TOKEN` or the login Keychain item
`sentry-auth-token`; never from the repo. Use an organization token (Sentry: Settings > Developer Settings >
Organization Tokens), copy it and add it from the clipboard, because the interactive `-w` prompt silently cuts input at
128 characters and organization tokens are longer:

```sh
security add-generic-password -U -s sentry-auth-token -a "$USER" -w "$(pbpaste)"; pbcopy < /dev/null
```

Source bundles are not uploaded.

Call it from the app's release script or a post-archive step, not on every build. With SPM the script lives in the
package checkout:

```sh
"$BUILD_DIR/../../SourcePackages/checkouts/swift-crash-reporting/scripts/upload-dsyms.sh" my-org my-project "$DWARF_DSYM_FOLDER_PATH"
```

If you use an Xcode Run Script phase instead, guard it with `[ "$CONFIGURATION" = Release ]` and turn off
`ENABLE_USER_SCRIPT_SANDBOXING` for it, since the script needs the Keychain and the network.

## App Store privacy label

Declare **Crash Data** and **Diagnostics** (performance data is not collected): **not linked to the user**,
**not used for tracking**, purpose *App Functionality*.

## Sentry project setting

In the Sentry project: *Settings → Security & Privacy → **Prevent storing of IP addresses*** must be **on**.
The app cannot enforce this; without it Sentry stores the sender IP.

## Tests

`swift test`. The tests use a fake backend and never touch the network. The screenshot, view-hierarchy and session-replay\nassertions are iOS-only (those options do not exist on macOS), so they only run with `xcodebuild test` on an iOS simulator.

Lint with `swiftlint` in the repository root (not with `--config`, which ignores the config in `Tests`). An error fails the Lint workflow. `.swiftlint-base.yml` and `Tests/.swiftlint.yml` are shared copies and are not edited here.
