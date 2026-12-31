import Foundation
import Testing
@testable import SwiftCrashReporting

/// Stands in for the network: counts uploads, and answers them only while `isOnline`.
private final class FakeNetwork: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var online = false
    nonisolated(unsafe) private static var count = 0

    static var isOnline: Bool {
        get { lock.withLock { online } }
        set { lock.withLock { online = newValue } }
    }
    static var uploads: Int { lock.withLock { count } }
    static func reset() { lock.withLock { online = false; count = 0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.count += 1 }
        guard Self.isOnline, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private struct SampleError: Error {}

/// Runs the real Sentry SDK against `FakeNetwork` and a temporary caches folder.
@Suite(.serialized) @MainActor struct WaitingReportsTests {
    private let configuration = CrashReportingConfiguration(
        dsn: "https://abc123@o1.ingest.de.sentry.io/42", environment: .production, distribution: .appStore
    )
    private let store = WaitingReports(
        cacheDirectory: FileManager.default.temporaryDirectory.appending(path: "waiting-reports-\(UUID().uuidString)"),
        bundleName: "Tests"
    )

    private var waiting: [String] {
        let envelopes = store.reportsDirectory(dsn: configuration.dsn).appending(path: "envelopes")
        return (try? FileManager.default.contentsOfDirectory(atPath: envelopes.path)) ?? []
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
    }

    /// Starts the SDK offline and captures an error, so one report is left waiting.
    private func leaveReportWaiting(_ backend: SentryBackend) async throws {
        FakeNetwork.reset()
        backend.start(configuration)
        backend.capture(SampleError(), category: "export")
        try await wait { !waiting.isEmpty && FakeNetwork.uploads > 0 }
        #expect(!waiting.isEmpty)
        #expect(FakeNetwork.uploads > 0)
    }

    @Test func stoppingSendsNothingAndDeletesWaitingReports() async throws {
        defer { try? FileManager.default.removeItem(at: store.cacheDirectory) }
        let backend = SentryBackend(store: store, testProtocol: FakeNetwork.self)
        try await leaveReportWaiting(backend)

        let uploads = FakeNetwork.uploads
        FakeNetwork.isOnline = true
        backend.stop()
        #expect(FakeNetwork.uploads == uploads)
        #expect(waiting.isEmpty)

        // The next launch, with reporting on again: the old report is gone.
        let nextLaunch = SentryBackend(store: store, testProtocol: FakeNetwork.self)
        nextLaunch.start(configuration)
        try await Task.sleep(for: .seconds(1))
        #expect(FakeNetwork.uploads == uploads)

        // Uploads work again after the restart.
        nextLaunch.capture(SampleError(), category: "export")
        try await wait { FakeNetwork.uploads > uploads }
        #expect(FakeNetwork.uploads > uploads)
        nextLaunch.stop()
    }

    @Test func launchingWhileOffDeletesWaitingReports() throws {
        defer { try? FileManager.default.removeItem(at: store.cacheDirectory) }
        let directories = [store.reportsDirectory(dsn: configuration.dsn), store.crashesDirectory]
        let otherApp = store.reportsDirectory(dsn: "https://other@o1.ingest.de.sentry.io/43")
        for directory in directories + [otherApp] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        SentryBackend(store: store).deleteWaitingReports(for: configuration)

        for directory in directories { #expect(!FileManager.default.fileExists(atPath: directory.path)) }
        #expect(FileManager.default.fileExists(atPath: otherApp.path))
    }
}
