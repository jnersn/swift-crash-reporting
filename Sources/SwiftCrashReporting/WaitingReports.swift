import CryptoKit
import Foundation

/// The reports Sentry keeps on the device until they can be sent.
///
/// Sentry has no public call to delete them, so this follows its folder layout in the caches
/// folder: `io.sentry/<SHA-1 of the DSN>` for reports ready to send, and
/// `SentryCrash/<bundle name>/Reports` for crashes not yet turned into one. A test runs the real
/// SDK and fails if an update moves the first of them.
struct WaitingReports: Sendable {
    var cacheDirectory = URL.cachesDirectory
    var bundleName = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "Unknown"

    /// Only this DSN's folder: apps without a sandbox share the caches folder.
    func reportsDirectory(dsn: String) -> URL {
        let hash = Insecure.SHA1.hash(data: Data(dsn.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appending(path: "io.sentry").appending(path: hash)
    }

    var crashesDirectory: URL {
        cacheDirectory.appending(path: "SentryCrash")
            .appending(path: bundleName.replacingOccurrences(of: "/", with: "-"))
            .appending(path: "Reports")
    }

    func delete(dsn: String) {
        for directory in [reportsDirectory(dsn: dsn), crashesDirectory] {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

/// Refuses every request of the session it is installed in while `isBlocking`.
final class UploadBlocker: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var blocking = false

    static var isBlocking: Bool {
        get { lock.withLock { blocking } }
        set { lock.withLock { blocking = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { isBlocking }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }
    override func stopLoading() {}
}
