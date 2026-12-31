import CryptoKit
import Foundation
import Sentry

/// The reports Sentry keeps on the device until they can be sent.
///
/// Sentry has no public call to delete them. So each app gives Sentry a caches folder of its own,
/// which can be deleted as a whole without knowing what is in it.
///
/// Versions before 0.2.2 used the shared caches folder, where Sentry's layout is
/// `io.sentry/<hash of the DSN>/envelopes` for reports ready to send, and
/// `SentryCrash/<bundle name>/Reports` for crashes not yet turned into one. Reports waiting there
/// are moved to the new folder when reporting starts, and deleted when it is off. Mac apps without
/// a sandbox share that folder, and two of them can have the same bundle name. Their crashes are
/// therefore left alone: neither sent nor deleted.
struct WaitingReports: Sendable {
    var sharedCaches = URL.cachesDirectory
    var appIdentifier = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    var bundleName = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "Unknown"
    /// Whether no other app uses `sharedCaches`.
    var hasOwnCaches = Self.isSandboxed

    static var isSandboxed: Bool {
        #if os(macOS)
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
        #else
        true
        #endif
    }

    /// The folder Sentry gets as its caches folder.
    var cacheDirectory: URL {
        sharedCaches.appending(path: "SwiftCrashReporting").appending(path: appIdentifier)
    }

    /// Sentry's folder for a DSN. It hashes the URL it parsed, not the text it was given.
    static func reportsDirectory(in caches: URL, dsn: String) -> URL? {
        guard let url = try? SentryDsn(string: dsn).url else { return nil }
        let hash = Insecure.SHA1.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return caches.appending(path: "io.sentry").appending(path: hash)
    }

    func crashesDirectory(in caches: URL) -> URL {
        caches.appending(path: "SentryCrash")
            .appending(path: bundleName.replacingOccurrences(of: "/", with: "-"))
            .appending(path: "Reports")
    }

    func delete(dsn: String) {
        let earlier = [
            Self.reportsDirectory(in: sharedCaches, dsn: dsn),
            hasOwnCaches ? crashesDirectory(in: sharedCaches) : nil
        ]
        for directory in [cacheDirectory] + earlier.compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Moves what an earlier version left in the shared caches folder, so it is still sent.
    func adoptEarlierReports(dsn: String) {
        if let old = Self.reportsDirectory(in: sharedCaches, dsn: dsn),
           let new = Self.reportsDirectory(in: cacheDirectory, dsn: dsn) {
            moveFiles(from: old.appending(path: "envelopes"), to: new.appending(path: "envelopes"))
        }
        if hasOwnCaches {
            moveFiles(from: crashesDirectory(in: sharedCaches), to: crashesDirectory(in: cacheDirectory))
        }
    }

    private func moveFiles(from old: URL, to new: URL) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: old.path), !names.isEmpty else { return }
        try? manager.createDirectory(at: new, withIntermediateDirectories: true)
        for name in names {
            try? manager.moveItem(at: old.appending(path: name), to: new.appending(path: name))
        }
    }
}

/// Consent to upload, given to one start of the SDK. Once revoked it never becomes valid again;
/// turning reports back on starts the SDK again with a new one.
final class UploadPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true

    var isValid: Bool { lock.withLock { valid } }
    func revoke() { lock.withLock { valid = false } }
}

/// Refuses every request of the session it is installed in, unless `permit` is valid.
final class UploadBlocker: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: UploadPermit?

    static var permit: UploadPermit? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    override static func canInit(with request: URLRequest) -> Bool { permit?.isValid != true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }
    override func stopLoading() {}
}
