import Foundation
import Sentry
import Testing
@testable import SwiftCrashReporting

final class FakeBackend: CrashReportingBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var _starts: [CrashReportingConfiguration] = []
    private var _stops = 0
    private var _deletions = 0
    private var _captures: [(String, String)] = []
    private var _breadcrumbs: [String] = []
    var starts: [CrashReportingConfiguration] { lock.withLock { _starts } }
    var stops: Int { lock.withLock { _stops } }
    var deletions: Int { lock.withLock { _deletions } }
    var captures: [(String, String)] { lock.withLock { _captures } }
    var breadcrumbs: [String] { lock.withLock { _breadcrumbs } }
    func start(_ configuration: CrashReportingConfiguration, permit: UploadPermit) { lock.withLock { _starts.append(configuration) } }
    func cancelUploads() {}
    func stop() { lock.withLock { _stops += 1 } }
    func deleteWaitingReports(dsn: String) { lock.withLock { _deletions += 1 } }
    func capture(_ error: Error, category: String) { lock.withLock { _captures.append((String(describing: error), category)) } }
    func addBreadcrumb(_ label: String) { lock.withLock { _breadcrumbs.append(label) } }
}

private struct SampleError: Error {}

private let euDSN = "https://abc123@o1.ingest.de.sentry.io/42"

private func makeCore(
    _ environment: CrashReportingEnvironment = .init(isDebugBuild: false, isRunningTests: false, isPreview: false)
) -> (CrashReportingCore, FakeBackend, UserDefaults) {
    let suite = "crash-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let backend = FakeBackend()
    return (CrashReportingCore(backend: backend, environment: environment, defaults: defaults), backend, defaults)
}

@Suite @MainActor struct CoreTests {
    @Test func releaseStartsAsProduction() {
        let (core, backend, _) = makeCore()
        core.start(dsn: euDSN, distribution: .direct, isUITest: false)
        #expect(backend.starts == [.init(dsn: euDSN, environment: .production, distribution: .direct)])
        core.capture(SampleError(), category: "export")
        #expect(backend.captures.count == 1)
    }

    @Test func testFlightEnvironment() {
        var env = CrashReportingEnvironment(isDebugBuild: false, isRunningTests: false, isPreview: false)
        env.receipt = .testFlight
        let (core, backend, _) = makeCore(env)
        core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
        #expect(backend.starts.first?.environment == .testflight)
    }

    @Test func nothingInDebugTestsPreviewOrUITest() {
        for env in [
            CrashReportingEnvironment(isDebugBuild: true, isRunningTests: false, isPreview: false),
            CrashReportingEnvironment(isDebugBuild: false, isRunningTests: true, isPreview: false),
            CrashReportingEnvironment(isDebugBuild: false, isRunningTests: false, isPreview: true),
        ] {
            let (core, backend, _) = makeCore(env)
            core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
            core.capture(SampleError(), category: "export")
            core.breadcrumb("opened")
            #expect(backend.starts.isEmpty && backend.captures.isEmpty && backend.breadcrumbs.isEmpty)
        }
        let (core, backend, _) = makeCore()
        core.start(dsn: euDSN, distribution: .appStore, isUITest: true)
        core.capture(SampleError(), category: "export")
        #expect(backend.starts.isEmpty && backend.captures.isEmpty)
    }

    @Test func switchOffStopsImmediatelyAndBlocksStart() {
        let (core, backend, defaults) = makeCore()
        core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
        core.isEnabled = false
        #expect(backend.stops == 1)
        core.capture(SampleError(), category: "export")
        #expect(backend.captures.isEmpty)
        core.isEnabled = true
        #expect(backend.starts.count == 2)

        defaults.set(false, forKey: CrashReportingCore.enabledKey)
        let (off, offBackend, _) = makeCore()
        off.isEnabled = false
        off.start(dsn: euDSN, distribution: .appStore, isUITest: false)
        #expect(offBackend.starts.isEmpty)
        #expect(offBackend.deletions == 1)
    }

    @Test func launchingWhileOffDeletesReportsWhateverTheStoreCheckSays() async {
        for sandbox in [nil, true, false] as [Bool?] {
            var env = CrashReportingEnvironment(isDebugBuild: false, isRunningTests: false, isPreview: false)
            env.receipt = .needsStoreCheck
            env.sandboxCheck = { sandbox }
            let (core, backend, _) = makeCore(env)
            core.isEnabled = false
            core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
            #expect(backend.deletions == 1, "deleted at once, before the check ends")
            await core.verificationTask?.value
            #expect(backend.starts.isEmpty)
        }
    }

    @Test func turningOffDuringTheStoreCheckDeletesReports() async {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        var env = CrashReportingEnvironment(isDebugBuild: false, isRunningTests: false, isPreview: false)
        env.receipt = .needsStoreCheck
        env.sandboxCheck = { for await _ in gate { break }; return false }
        let (core, backend, _) = makeCore(env)
        core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
        core.isEnabled = false
        #expect(backend.deletions == 1)
        core.isEnabled = true
        #expect(backend.starts.isEmpty)
        open.yield()
        await core.verificationTask?.value
        #expect(backend.starts.count == 1)
    }

    @Test func debugAndTestRunsDeleteNothing() {
        let (core, backend, _) = makeCore(.init(isDebugBuild: true, isRunningTests: false, isPreview: false))
        core.isEnabled = false
        core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
        #expect(backend.deletions == 0)
    }

    @Test func nonEUDSNIsRejected() {
        #expect(DSN.isEU(euDSN))
        #expect(!DSN.isEU("https://abc@o1.ingest.us.sentry.io/42"))
        #expect(!DSN.isEU("https://abc@o1.ingest.sentry.io/42"))
        #expect(!DSN.isEU("https://abc@evil.example.com/de.sentry.io"))
        #expect(!DSN.isEU("not a dsn"))
    }

    @Test func labelsAreValidated() {
        let (core, backend, _) = makeCore()
        core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
        core.capture(SampleError(), category: "/Users/me/secret file")
        #expect(backend.captures.first?.1 == "invalid")
        core.breadcrumb("has space")
        core.breadcrumb("export_started")
        #expect(backend.breadcrumbs == ["export_started"])
    }

    @Test func macStoreCheckDecidesEnvironment() async {
        for (sandbox, expected) in [(true, CrashReportingEnvironmentName.testflight), (false, .production)] {
            var env = CrashReportingEnvironment(isDebugBuild: false, isRunningTests: false, isPreview: false)
            env.receipt = .needsStoreCheck
            env.sandboxCheck = { sandbox }
            let (core, backend, _) = makeCore(env)
            core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
            await core.verificationTask?.value
            #expect(backend.starts.first?.environment == expected)
        }
        var env = CrashReportingEnvironment(isDebugBuild: false, isRunningTests: false, isPreview: false)
        env.receipt = .needsStoreCheck
        env.sandboxCheck = { nil }
        let (core, backend, _) = makeCore(env)
        core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
        await core.verificationTask?.value
        #expect(backend.starts.isEmpty)
    }
}

@Suite struct SanitizerTests {
    private let home = ["/Users/alice"]

    private func dirtyEvent() -> Event {
        let event = Event(level: .error)
        event.user = User(userId: "installation-id")
        event.message = SentryMessage(formatted: "Failed http://192.168.1.5:8188/prompt for /Users/alice/Docs/a.png on mac.local")
        let exception = Exception(value: "Cannot open /Users/alice/Movies/x.mov via https://comfy.example.com/api", type: "E")
        event.exceptions = [exception]
        let crumb = Breadcrumb(level: .info, category: "app")
        crumb.message = "loaded /Users/alice/x from 10.0.0.2"
        crumb.data = ["url": "https://example.com"]
        let auto = Breadcrumb(level: .info, category: "http")
        auto.message = "GET https://example.com"
        event.breadcrumbs = [crumb, auto]
        event.serverName = "alices-mac.local"
        event.tags = ["category": "export", "user": "alice"]
        return event
    }

    @Test func removesUserAndIdentifiers() {
        let event = EventSanitizer.sanitize(dirtyEvent(), homeDirectories: home)
        #expect(event.user == nil)
        #expect(event.serverName == nil)
        #expect(event.tags == ["category": "export"])
    }

    @Test func scrubsPathsURLsAndHosts() {
        let event = EventSanitizer.sanitize(dirtyEvent(), homeDirectories: home)
        let texts = [event.message?.formatted ?? ""]
            + (event.exceptions ?? []).compactMap(\.value)
            + (event.breadcrumbs ?? []).compactMap(\.message)
        #expect(texts.count == 3)
        for text in texts {
            for forbidden in ["alice", "192.168", "10.0.0.2", "comfy", "example.com", "mac.local", "http"] {
                #expect(!text.contains(forbidden), "\(text) contains \(forbidden)")
            }
        }
        #expect(event.message?.formatted.contains("~/Docs/a.png") == true)
    }

    @Test func keepsOnlyExplicitBreadcrumbs() {
        let event = EventSanitizer.sanitize(dirtyEvent(), homeDirectories: home)
        #expect(event.breadcrumbs?.count == 1)
        #expect(event.breadcrumbs?.first?.data == nil)
    }

    @Test func scrubberKeepsSourceFileNames() {
        #expect(Scrubber.scrub("crash in Foo.swift line 3", homeDirectories: []) == "crash in Foo.swift line 3")
        #expect(Scrubber.scrub("[::1]:8188 and fe80:0:0:0:1:2:3:4", homeDirectories: []) == "<host> and <host>")
    }

    @Test func optionsDisableContentAndIdentifiers() {
        let options = Options()
        SentryBackend.configure(options, with: .init(dsn: euDSN, environment: .production, distribution: .appStore))
        #expect(options.environment == "production")
        #expect(!options.sendDefaultPii)
        #if os(iOS)
        #expect(!options.attachScreenshot)
        #expect(!options.attachViewHierarchy)
        #expect(options.sessionReplay.sessionSampleRate == 0)
        #expect(options.sessionReplay.onErrorSampleRate == 0)
        #endif
        #expect(!options.enableLogs)
        #expect(!options.enableAutoBreadcrumbTracking)
        #expect(!options.enableNetworkBreadcrumbs)
        #expect(!options.enableNetworkTracking)
        #expect(!options.enableCaptureFailedRequests)
        #expect(!options.enableAppHangTracking)
        #expect(!options.enableAutoPerformanceTracing)
        #expect(!options.enableAutoSessionTracking)
        #expect(options.tracesSampleRate == 0)
        #expect(options.beforeSend != nil)
        let sent = options.beforeSend?(dirtyEvent())
        #expect(sent?.user == nil)
    }

    @Test func dropsErrorUserInfoAndDeviceHashFromRealBeforeSend() {
        let options = Options()
        SentryBackend.configure(options, with: .init(dsn: euDSN, environment: .production, distribution: .appStore))
        let event = Event(level: .error)
        event.context = [
            "user info": ["NSFilePath": "/Users/alice/a.png", "NSErrorFailingURLStringKey": "http://192.168.1.5:8188/prompt"],
            "app": ["device_app_hash": "abc", "app_version": "1.0"],
            "os": ["name": "macOS"],
        ]
        let image = DebugMeta()
        image.codeFile = "/Users/alice/Downloads/Example.app/Contents/MacOS/Example"
        event.debugMeta = [image]
        let sent = options.beforeSend?(event)
        #expect(sent?.context?["user info"] == nil)
        #expect(sent?.context?["app"]?["device_app_hash"] == nil)
        #expect(sent?.context?["app"]?["app_version"] as? String == "1.0")
        #expect(sent?.context?["os"] != nil)
        #expect(sent?.debugMeta?.first?.codeFile?.contains("alice") == false)
    }

    /// The UUID folder iOS installs an app in stays the same until the next update, so it would link
    /// the reports of one installation.
    @Test func removesTheAppContainerIdentifierFromEveryPath() throws {
        let uuid = "D987FC7A-629E-41DD-A043-5097EB29E2F4"
        let path = "/private/var/containers/Bundle/Application/\(uuid)/Example.app/Frameworks/Kit.framework/Kit"
        let expected = "/private/var/containers/Bundle/Application/<container>/Example.app/Frameworks/Kit.framework/Kit"
        func stacktrace() -> SentryStacktrace {
            let frame = Frame()
            frame.package = path
            frame.fileName = path
            return SentryStacktrace(frames: [frame], registers: [:])
        }
        let event = Event(level: .fatal)
        let exception = Exception(value: "failed at \(path)", type: "Error")
        exception.stacktrace = stacktrace()
        event.exceptions = [exception]
        let thread = SentryThread(threadId: 1)
        thread.stacktrace = stacktrace()
        event.threads = [thread]
        event.stacktrace = stacktrace()
        let image = DebugMeta()
        image.codeFile = path
        image.debugID = uuid
        event.debugMeta = [image]

        let options = Options()
        SentryBackend.configure(options, with: .init(dsn: euDSN, environment: .production, distribution: .appStore))
        let sent = try #require(options.beforeSend?(event))

        #expect(sent.exceptions?.first?.value == "failed at \(expected)")
        let stacktraces = [sent.stacktrace, sent.exceptions?.first?.stacktrace, sent.threads?.first?.stacktrace]
        for frame in stacktraces.map({ $0?.frames.first }) {
            #expect(frame?.package == expected)
            #expect(frame?.fileName == expected)
        }
        #expect(sent.debugMeta?.first?.codeFile == expected)
        // Symbolication needs the build's own identifier, which is the same for every user.
        #expect(sent.debugMeta?.first?.debugID == uuid)
    }

    @Test func removesContainerIdentifiersAtTheEndOfAPathOnly() {
        let uuid = "d987fc7a-629e-41dd-a043-5097eb29e2f4"
        #expect(Scrubber.scrub("/var/mobile/Containers/Shared/AppGroup/\(uuid)", homeDirectories: [])
            == "/var/mobile/Containers/Shared/AppGroup/<container>")
        #expect(Scrubber.scrub("/usr/lib/swift/libswiftCore.dylib", homeDirectories: []) == "/usr/lib/swift/libswiftCore.dylib")
    }

    /// A placeholder put inside a URL would end the URL match early and leave the rest readable.
    @Test func removesWholeURLsThatContainScrubbedFolders() {
        for folder in ["D987FC7A-629E-41DD-A043-5097EB29E2F4", "Volumes/MyDrive", "Users/alice", "home/alice"] {
            for scheme in ["https://example.com", "file://"] {
                let url = "\(scheme)/\(folder)/private.pdf?token=secret"
                #expect(Scrubber.scrub("failed: \(url) twice", homeDirectories: home) == "failed: <url> twice")
            }
        }
    }

    @Test func scrubsEmailsVolumesAndNestedContexts() {
        let scrubbed = Scrubber.scrub(
            "Contact alice.smith+1@example.com about /Volumes/MyDrive/secret/doc.pdf",
            homeDirectories: home
        )
        #expect(scrubbed == "Contact <email> about <volume>/secret/doc.pdf")

        let event = Event(level: .error)
        event.context = [
            "app": [
                "nested": ["path": "/Users/alice/file.txt", "contact": "bob@example.org"],
                "list": ["/Volumes/DiskA/a.png", ["url": "https://example.com/x"]],
            ],
        ]
        let out = EventSanitizer.sanitize(event, homeDirectories: home)
        let app = out.context?["app"]
        let nested = app?["nested"] as? [String: Any]
        #expect(nested?["path"] as? String == "~/file.txt")
        #expect(nested?["contact"] as? String == "<email>")
        let list = app?["list"] as? [Any]
        #expect(list?.first as? String == "<volume>/a.png")
        let inner = list?.last as? [String: Any]
        #expect(inner?["url"] as? String == "<url>")
    }

    @Test func scrubsSingleLabelHostsAndKeepsQualifiedNames() {
        #expect(Scrubber.scrub("connect localhost:8188 comfy-pc:8188", homeDirectories: []) == "connect <host> <host>")
        #expect(Scrubber.scrub("MyApp.ExportError.failed", homeDirectories: []) == "MyApp.ExportError.failed")
        #expect(Scrubber.scrub("Foo.swift:12", homeDirectories: []) == "Foo.swift:12")
    }
}

/// Turning off while the backend is still starting must not leave it running.
@Suite @MainActor struct StartRaceTests {
    final class SlowBackend: CrashReportingBackend, @unchecked Sendable {
        var core: CrashReportingCore?
        var isActive = false
        func start(_ configuration: CrashReportingConfiguration, permit: UploadPermit) {
            core?.isEnabled = false
            isActive = true
        }
        func stop() { isActive = false }
        func cancelUploads() {}
        func deleteWaitingReports(dsn: String) {}
        func capture(_ error: Error, category: String) {}
        func addBreadcrumb(_ label: String) {}
    }

    @Test func turningOffDuringStartStopsTheBackend() {
        let backend = SlowBackend()
        let core = CrashReportingCore(
            backend: backend,
            environment: .init(isDebugBuild: false, isRunningTests: false, isPreview: false),
            defaults: UserDefaults(suiteName: "crash-tests-\(UUID().uuidString)")!
        )
        backend.core = core
        core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
        #expect(!backend.isActive)
        backend.core = nil
    }
}

/// The setting changed from many threads at once.
@Suite @MainActor struct ConcurrencyTests {
    final class CheckingBackend: CrashReportingBackend, @unchecked Sendable {
        private let lock = NSLock()
        private var isBusy = false
        private var permit: UploadPermit?
        private(set) var isActive = false
        private(set) var problems: [String] = []
        var mayUpload: Bool { lock.withLock { permit?.isValid == true } }

        private func exclusively(_ name: String, expectActive: Bool, _ change: () -> Void) {
            lock.withLock {
                if isBusy { problems.append("\(name) overlaps another call") }
                if isActive != expectActive { problems.append("\(name) while active is \(isActive)") }
                isBusy = true
            }
            usleep(50)
            lock.withLock { change(); isBusy = false }
        }
        func start(_ configuration: CrashReportingConfiguration, permit: UploadPermit) {
            exclusively("start", expectActive: false) { isActive = true; self.permit = permit }
        }
        func cancelUploads() {}
        func stop() { exclusively("stop", expectActive: true) { isActive = false } }
        func deleteWaitingReports(dsn: String) { exclusively("delete", expectActive: false) {} }
        func capture(_ error: Error, category: String) {}
        func addBreadcrumb(_ label: String) {}
    }

    @Test(arguments: [true, false]) func callsNeverOverlapAndTheLastSettingWins(_ last: Bool) {
        let backend = CheckingBackend()
        let core = CrashReportingCore(
            backend: backend,
            environment: .init(isDebugBuild: false, isRunningTests: false, isPreview: false),
            defaults: UserDefaults(suiteName: "crash-tests-\(UUID().uuidString)")!
        )
        core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
        DispatchQueue.concurrentPerform(iterations: 500) { core.isEnabled = $0.isMultiple(of: 2) }
        core.isEnabled = last
        #expect(backend.problems.isEmpty, "\(backend.problems.prefix(3))")
        #expect(backend.isActive == last)
        #expect(backend.mayUpload == last)
        #expect(core.isRunning == last)
    }
}

@Suite @MainActor struct ReentrancyTests {
    final class ReentrantBackend: CrashReportingBackend, @unchecked Sendable {
        var core: CrashReportingCore?
        func start(_ configuration: CrashReportingConfiguration, permit: UploadPermit) {}
        func cancelUploads() {}
        func deleteWaitingReports(dsn: String) {}
        func stop() { core?.capture(SampleError(), category: "x"); core?.breadcrumb("y") }
        func capture(_ error: Error, category: String) {}
        func addBreadcrumb(_ label: String) {}
    }

    @Test func backendStopMayCallBackIntoCore() {
        let backend = ReentrantBackend()
        let core = CrashReportingCore(
            backend: backend, environment: .init(isDebugBuild: false, isRunningTests: false, isPreview: false),
            defaults: UserDefaults(suiteName: "crash-tests-\(UUID().uuidString)")!)
        backend.core = core
        core.start(dsn: euDSN, distribution: .appStore, isUITest: false)
        core.isEnabled = false  // would deadlock if the lock were held during stop()
        #expect(!core.isRunning)
    }
}
