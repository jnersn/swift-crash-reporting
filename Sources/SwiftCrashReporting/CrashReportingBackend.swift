import Foundation
import Sentry

/// Settings handed to the backend when it starts.
struct CrashReportingConfiguration: Sendable, Equatable {
    var dsn: String
    var environment: CrashReportingEnvironmentName
    var distribution: CrashReportingDistribution
}

/// The seam to the Sentry SDK; tests use a fake so nothing touches the network.
///
/// `start` and `stop` run on the main thread. Elsewhere Sentry queues part of its start there and
/// returns early, so a stop could run first and Sentry would come back on after it.
protocol CrashReportingBackend: Sendable {
    /// Uploads only while the permit is valid. It can be revoked at any time, also before or
    /// during this call.
    @MainActor func start(_ configuration: CrashReportingConfiguration, permit: UploadPermit)
    /// Cancels uploads under way. May be called at any time, on any thread.
    func cancelUploads()
    /// Stops: sends nothing more and deletes the reports still waiting on the device.
    @MainActor func stop()
    /// Deletes reports an earlier launch left waiting, while reporting is off and not running.
    @MainActor func deleteWaitingReports(dsn: String)
    func capture(_ error: Error, category: String)
    func addBreadcrumb(_ label: String)
}

final class SentryBackend: CrashReportingBackend, @unchecked Sendable {
    private let store: WaitingReports
    /// Handles the requests in tests, so nothing reaches the network.
    private let testProtocol: URLProtocol.Type?
    private let lock = NSLock()
    private var active: (dsn: String, session: URLSession, permit: UploadPermit)?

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

    func start(_ configuration: CrashReportingConfiguration, permit: UploadPermit) {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [UploadBlocker.self] + [testProtocol].compactMap { $0 }
            + (sessionConfiguration.protocolClasses ?? [])
        let session = URLSession(configuration: sessionConfiguration)
        lock.withLock { active = (configuration.dsn, session, permit) }
        UploadBlocker.permit = permit
        store.adoptEarlierReports(dsn: configuration.dsn)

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

    func cancelUploads() {
        lock.withLock { active }?.session.getAllTasks { $0.forEach { $0.cancel() } }
    }

    func stop() {
        // `close()` flushes: it tries to send everything still waiting. Block uploads first, so
        // the flush ends at once with the reports still on disk, then delete them.
        lock.withLock { active }?.permit.revoke()
        cancelUploads()
        SentrySDK.close()
        let stopped = lock.withLock {
            defer { active = nil }
            return active
        }
        if let stopped { store.delete(dsn: stopped.dsn) }
    }

    func deleteWaitingReports(dsn: String) {
        store.delete(dsn: dsn)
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
