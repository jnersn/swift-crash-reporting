import Foundation

/// Privacy-first crash and error reporting (Sentry, EU region, no identifier, no content).
///
/// Call ``start(dsn:distribution:isUITest:)`` once at launch. Nothing is sent in DEBUG builds,
/// unit tests, SwiftUI previews or UI tests, nor while ``isEnabled`` is `false`.
public enum CrashReporting {
    static let core = CrashReportingCore(backend: SentryBackend(), environment: .current)

    /// The user's "Send crash reports" choice (default `true`). Turning it off closes the SDK immediately.
    public static var isEnabled: Bool {
        get { core.isEnabled }
        set { core.isEnabled = newValue }
    }

    /// Starts reporting if the environment allows it and ``isEnabled`` is on.
    /// Can be called on any thread. Off the main thread, reporting begins once the main thread is free.
    /// A DSN outside the EU region (`*.de.sentry.io`) is rejected: `assertionFailure` in DEBUG, ignored in release.
    public static func start(dsn: String, distribution: CrashReportingDistribution = .appStore, isUITest: Bool = false) {
        core.start(dsn: dsn, distribution: distribution, isUITest: isUITest)
    }

    /// Reports an error. The error's type, code and scrubbed description are sent (NSError `userInfo` is dropped), plus the label-only `category`
    /// (letters, digits and `_-.+`, at most 40 characters; an invalid category is sent as `invalid`).
    public static func capture(_ error: Error, category: String) {
        core.capture(error, category: category)
    }

    /// Adds a label-only breadcrumb (same rules as `category`); invalid labels are dropped.
    public static func breadcrumb(_ label: String) {
        core.breadcrumb(label)
    }
}
