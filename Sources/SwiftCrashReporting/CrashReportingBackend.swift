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
    func stop()
    func capture(_ error: Error, category: String)
    func addBreadcrumb(_ label: String)
}

struct SentryBackend: CrashReportingBackend {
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
        SentrySDK.start { options in
            Self.configure(options, with: configuration)
        }
        SentrySDK.setUser(nil)
        SentrySDK.configureScope { scope in
            scope.setTag(value: configuration.distribution.rawValue, key: "distribution")
            scope.clearAttachments()
        }
    }

    func stop() {
        SentrySDK.close()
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
