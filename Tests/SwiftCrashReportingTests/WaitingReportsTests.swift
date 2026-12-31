import Foundation
import Sentry
@testable import SwiftCrashReporting
import Testing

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

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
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

/// The real backend, but the first start waits until the test lets it continue.
private final class PausedBackend: CrashReportingBackend, @unchecked Sendable {
    let inner: SentryBackend
    let reached = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var log: [String] = []
    var calls: [String] { lock.withLock { log } }

    init(_ inner: SentryBackend) { self.inner = inner }

    private func record(_ call: String) -> Int { lock.withLock { log.append(call); return log.count } }

    func start(_ configuration: CrashReportingConfiguration, permit: UploadPermit) {
        if record("start") == 1 {
            reached.signal()
            resume.wait()
        }
        inner.start(configuration, permit: permit)
    }
    func cancelUploads() { inner.cancelUploads() }
    func stop() { _ = record("stop"); inner.stop() }
    func deleteWaitingReports(dsn: String) { _ = record("delete"); inner.deleteWaitingReports(dsn: dsn) }
    func capture(_ error: Error, category: String) { inner.capture(error, category: category) }
    func addBreadcrumb(_ label: String) { inner.addBreadcrumb(label) }
}

/// Runs the real Sentry SDK against `FakeNetwork` and a temporary caches folder.
@Suite(.serialized) @MainActor struct WaitingReportsTests {
    private let configuration = CrashReportingConfiguration(
        dsn: "https://abc123@o1.ingest.de.sentry.io/42", environment: .production, distribution: .appStore
    )
    private let store = WaitingReports(
        sharedCaches: FileManager.default.temporaryDirectory.appending(path: "waiting-reports-\(UUID().uuidString)"),
        appIdentifier: "com.example.app",
        bundleName: "Tests",
        hasOwnCaches: true
    )

    private func envelopes(in caches: URL, dsn: String? = nil) throws -> URL {
        try #require(WaitingReports.reportsDirectory(in: caches, dsn: dsn ?? configuration.dsn))
            .appending(path: "envelopes")
    }

    private var waiting: [String] {
        guard let folder = try? envelopes(in: store.cacheDirectory) else { return [] }
        return (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func addFile(in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "report.json")
        try Data("{}".utf8).write(to: file)
        return file
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
    }

    /// Starts the SDK offline and captures an error, so one report is left waiting.
    private func leaveReportWaiting(_ backend: SentryBackend) async throws {
        FakeNetwork.reset()
        backend.start(configuration, permit: UploadPermit())
        backend.capture(SampleError(), category: "export")
        try await wait { !waiting.isEmpty && FakeNetwork.uploads > 0 }
        #expect(!waiting.isEmpty)
        #expect(FakeNetwork.uploads > 0)
    }

    @Test func stoppingSendsNothingAndDeletesWaitingReports() async throws {
        defer { try? FileManager.default.removeItem(at: store.sharedCaches) }
        let backend = SentryBackend(store: store, testProtocol: FakeNetwork.self)
        try await leaveReportWaiting(backend)

        let uploads = FakeNetwork.uploads
        FakeNetwork.isOnline = true
        backend.stop()
        #expect(FakeNetwork.uploads == uploads)
        #expect(waiting.isEmpty)

        // The next launch, with reporting on again: the old report is gone.
        let nextLaunch = SentryBackend(store: store, testProtocol: FakeNetwork.self)
        nextLaunch.start(configuration, permit: UploadPermit())
        try await Task.sleep(for: .seconds(1))
        #expect(FakeNetwork.uploads == uploads)

        // Uploads work again after the restart.
        nextLaunch.capture(SampleError(), category: "export")
        try await wait { FakeNetwork.uploads > uploads }
        #expect(FakeNetwork.uploads > uploads)
        nextLaunch.stop()
    }

    enum Change: CaseIterable { case none, off, offAndOn }

    /// A report waits from an earlier launch and the network works. The setting changes on another
    /// thread while the main thread is in the middle of starting Sentry.
    @Test(arguments: Change.allCases) func changingTheSettingDuringStart(_ change: Change) async throws {
        defer { try? FileManager.default.removeItem(at: store.sharedCaches) }
        let earlier = SentryBackend(store: store, testProtocol: FakeNetwork.self)
        try await leaveReportWaiting(earlier)
        SentrySDK.close()  // the app quits: the report stays, still unsent
        #expect(!waiting.isEmpty)
        FakeNetwork.reset()
        FakeNetwork.isOnline = true

        let backend = PausedBackend(SentryBackend(store: store, testProtocol: FakeNetwork.self))
        let core = CrashReportingCore(
            backend: backend,
            environment: .init(isDebugBuild: false, isRunningTests: false, isPreview: false),
            defaults: try #require(UserDefaults(suiteName: "crash-tests-\(UUID().uuidString)"))
        )
        let dsn = configuration.dsn
        DispatchQueue.global().async {
            backend.reached.wait()
            if change != .none { core.isEnabled = false }
            if change == .offAndOn { core.isEnabled = true }
            backend.resume.signal()
        }
        core.start(dsn: dsn, distribution: .appStore, isUITest: false)
        try await Task.sleep(for: .seconds(1))

        switch change {
        case .none:
            // Without a change the report is sent, so the zeros below mean something.
            #expect(FakeNetwork.uploads == 1)
            #expect(backend.calls == ["start"])
        case .off:
            #expect(FakeNetwork.uploads == 0)
            #expect(waiting.isEmpty)
            #expect(backend.calls == ["start", "stop"])
            #expect(!core.isRunning)
        case .offAndOn:
            // The old report is deleted, not sent. Sentry runs again and sends new ones.
            #expect(FakeNetwork.uploads == 0)
            #expect(backend.calls == ["start", "stop", "start"])
            #expect(core.isRunning)
            core.capture(SampleError(), category: "export")
            try await wait { FakeNetwork.uploads > 0 }
            #expect(FakeNetwork.uploads == 1)
        }
        core.isEnabled = false
    }

    enum BackgroundChange: CaseIterable { case start, turnOn }

    /// Runs `work` on another thread while the main thread is busy, so nothing queued there runs.
    private func onBackgroundThread(_ work: @escaping @Sendable () -> Void) {
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { work(); done.signal() }
        done.wait()
    }

    /// Off the main thread, Sentry queues part of its start there. Turning reports off before
    /// that ran must not leave Sentry on, or it would go on recording crashes.
    @Test(arguments: BackgroundChange.allCases, [true, false])
    func sentryIsOffAfterABackgroundStart(_ change: BackgroundChange, turnOff: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: store.sharedCaches) }
        FakeNetwork.reset()
        let core = CrashReportingCore(
            backend: SentryBackend(store: store, testProtocol: FakeNetwork.self),
            environment: .init(isDebugBuild: false, isRunningTests: false, isPreview: false),
            defaults: try #require(UserDefaults(suiteName: "crash-tests-\(UUID().uuidString)"))
        )
        let dsn = configuration.dsn
        switch change {
        case .start:
            onBackgroundThread { core.start(dsn: dsn, distribution: .appStore, isUITest: false) }
        case .turnOn:
            core.isEnabled = false
            core.start(dsn: dsn, distribution: .appStore, isUITest: false)
            onBackgroundThread { core.isEnabled = true }
        }
        if turnOff { core.isEnabled = false }
        try await Task.sleep(for: .milliseconds(500))  // the main queue drains

        #expect(SentrySDK.isEnabled == !turnOff)
        #expect(core.isRunning == !turnOff)
        core.isEnabled = false
        SentrySDK.close()
    }

    /// The folder name must be the one the real SDK uses, also for a DSN it has to clean up.
    @Test func findsTheFolderSentryUsesForAnUntidyDSN() async throws {
        defer { try? FileManager.default.removeItem(at: store.sharedCaches) }
        for dsn in [configuration.dsn, configuration.dsn + "\n", "  " + configuration.dsn + " "] {
            try? FileManager.default.removeItem(at: store.sharedCaches)
            FakeNetwork.reset()
            let backend = SentryBackend(store: store, testProtocol: FakeNetwork.self)
            backend.start(.init(dsn: dsn, environment: .production, distribution: .appStore), permit: UploadPermit())
            let folder = try #require(WaitingReports.reportsDirectory(in: store.cacheDirectory, dsn: dsn))
            try await wait { exists(folder) }
            #expect(exists(folder), "\(dsn.debugDescription)")
            backend.stop()
        }
    }

    @Test func deletesNewAndEarlierReportsOfThisAppOnly() throws {
        defer { try? FileManager.default.removeItem(at: store.sharedCaches) }
        var otherApp = store
        otherApp.appIdentifier = "com.example.other"
        let own = try [
            addFile(in: envelopes(in: store.cacheDirectory)),
            addFile(in: envelopes(in: store.sharedCaches)),
            addFile(in: store.crashesDirectory(in: store.sharedCaches))
        ]
        let others = try [
            addFile(in: envelopes(in: otherApp.cacheDirectory)),
            addFile(in: envelopes(in: store.sharedCaches, dsn: "https://other@o1.ingest.de.sentry.io/43"))
        ]

        // An untidy DSN still finds the reports.
        SentryBackend(store: store).deleteWaitingReports(dsn: configuration.dsn + "\n")

        for file in own { #expect(!exists(file)) }
        for file in others { #expect(exists(file)) }
    }

    @Test func leavesCrashesInASharedCachesFolderAlone() throws {
        defer { try? FileManager.default.removeItem(at: store.sharedCaches) }
        var shared = store
        shared.hasOwnCaches = false
        let crash = try addFile(in: store.crashesDirectory(in: store.sharedCaches))

        shared.adoptEarlierReports(dsn: configuration.dsn)
        shared.delete(dsn: configuration.dsn)

        #expect(exists(crash))
    }

    @Test func movesEarlierReportsToTheNewFolder() throws {
        defer { try? FileManager.default.removeItem(at: store.sharedCaches) }
        let report = try addFile(in: envelopes(in: store.sharedCaches))
        let crash = try addFile(in: store.crashesDirectory(in: store.sharedCaches))

        store.adoptEarlierReports(dsn: configuration.dsn)

        #expect(!exists(report) && !exists(crash))
        #expect(waiting == ["report.json"])
        #expect(exists(store.crashesDirectory(in: store.cacheDirectory).appending(path: "report.json")))
    }
}
