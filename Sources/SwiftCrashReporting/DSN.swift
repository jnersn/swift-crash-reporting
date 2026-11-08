import Foundation

/// Validation of the Sentry DSN: the organization lives in the EU region (`*.de.sentry.io`).
enum DSN {
    static func isEU(_ dsn: String) -> Bool {
        guard let host = URL(string: dsn)?.host?.lowercased() else { return false }
        return host == "de.sentry.io" || host.hasSuffix(".de.sentry.io")
    }
}
