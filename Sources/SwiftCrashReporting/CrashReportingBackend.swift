import Foundation
import Sentry

/// Settings handed to the backend when it starts.
struct CrashReportingConfiguration: Sendable, Equatable {
    var dsn: String
    var environment: CrashReportingEnvironmentName
    var distribution: CrashReportingDistribution
}

/// The seam to the Sentry SDK; tests use a fake so nothing touches the network.
protocol CrashReportingBackend: Sendable {
    func start(_ configuration: CrashReportingConfiguration)
    /// Stops at once: sends nothing more and deletes the reports still waiting on the device.
    func stop()
    /// Deletes reports an earlier launch left waiting, while reporting is off.
    func deleteWaitingReports(for configuration: CrashReportingConfiguration)
    func capture(_ error: Error, category: String)
    func addBreadcrumb(_ label: String)
}

final class SentryBackend: CrashReportingBackend, @unchecked Sendable {
    private let store: WaitingReports
    /// Handles the requests in tests, so nothing reaches the network.
    private let testProtocol: URLProtocol.Type?
    private let lock = NSLock()
    private var active: (dsn: String, session: URLSession)?

    init(store: WaitingReports = WaitingReports(), testProtocol: URLProtocol.Type? = nil) {
        self.store = store
        self.testProtocol = testProtocol
    }

    /// Every option that could carry content or an identifier is set explicitly.
    static func configure(_ options: Options, with configuration: CrashReportingConfiguration) {
        options.dsn = configuration.dsn
        options.environment = configuration.environment.rawValue
        options.sendDefaultPii = false
        options.enableAutoBreadcrumbTracking = false
        options.enableNetworkBreadcrumbs = false
        options.enableNetworkTracking = false
        options.enableCaptureFailedRequests = false
        options.enableAppHangTracking = false
        options.enableAutoPerformanceTracing = false
        options.enableFileIOTracing = false
        options.enableCoreDataTracing = false
        options.enableAutoSessionTracking = false
        options.enableWatchdogTerminationTracking = false
        options.tracesSampleRate = 0
        options.enableLogs = false
        options.enableMetrics = false
        options.enableMetricKit = false
        options.enableSpotlight = false
        #if os(iOS) || os(tvOS) || os(visionOS)
        options.attachScreenshot = false
        options.attachViewHierarchy = false
        options.enableUserInteractionTracing = false
        options.enableUIViewControllerTracing = false
        options.enablePreWarmedAppStartTracing = false
        options.sessionReplay.sessionSampleRate = 0
        options.sessionReplay.onErrorSampleRate = 0
        #endif
        options.attachStacktrace = true
        options.maxBreadcrumbs = 20
        options.beforeSend = { EventSanitizer.sanitize($0) }
        options.beforeBreadcrumb = { EventSanitizer.sanitize($0) }
    }

    func start(_ configuration: CrashReportingConfiguration) {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [UploadBlocker.self] + [testProtocol].compactMap { $0 }
            + (sessionConfiguration.protocolClasses ?? [])
        let session = URLSession(configuration: sessionConfiguration)
        lock.withLock { active = (configuration.dsn, session) }
        UploadBlocker.isBlocking = false

        SentrySDK.start { [store] options in
            Self.configure(options, with: configuration)
            options.cacheDirectoryPath = store.cacheDirectory.path
            options.urlSession = session
        }
        SentrySDK.setUser(nil)
        SentrySDK.configureScope { scope in
            scope.setTag(value: configuration.distribution.rawValue, key: "distribution")
            scope.clearAttachments()
        }
    }

    func stop() {
        // `close()` flushes: it tries to send everything still waiting. Block uploads first, so
        // the flush ends at once with the reports still on disk, then delete them.
        UploadBlocker.isBlocking = true
        let stopped = lock.withLock {
            defer { active = nil }
            return active
        }
        stopped?.session.getAllTasks { $0.forEach { $0.cancel() } }
        SentrySDK.close()
        if let stopped { store.delete(dsn: stopped.dsn) }
    }

    func deleteWaitingReports(for configuration: CrashReportingConfiguration) {
        store.delete(dsn: configuration.dsn)
    }

    func capture(_ error: Error, category: String) {
        SentrySDK.capture(error: error) { scope in
            scope.setTag(value: category, key: "category")
        }
    }

    func addBreadcrumb(_ label: String) {
        let crumb = Breadcrumb(level: .info, category: CrashReportingCore.breadcrumbCategory)
        crumb.message = label
        SentrySDK.addBreadcrumb(crumb)
    }
}
