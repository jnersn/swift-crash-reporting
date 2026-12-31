import Foundation

/// Testable core behind the ``CrashReporting`` facade.
final class CrashReportingCore: @unchecked Sendable {
    static let enabledKey = "SwiftCrashReporting.isEnabled"
    static let breadcrumbCategory = "app"

    private let backend: CrashReportingBackend
    private let environment: CrashReportingEnvironment
    private let defaults: UserDefaults
    private let lock = NSLock()

    private var configuration: CrashReportingConfiguration?
    private var running = false
    /// The pending macOS store check, if any (exposed for tests).
    private(set) var verificationTask: Task<Void, Never>?

    init(backend: CrashReportingBackend, environment: CrashReportingEnvironment, defaults: UserDefaults = .standard) {
        self.backend = backend
        self.environment = environment
        self.defaults = defaults
    }

    var isEnabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set {
            // Backend calls (`SentrySDK.close()` waits on the main queue) never run under the lock.
            let action: () -> Void
            lock.lock()
            defaults.set(newValue, forKey: Self.enabledKey)
            action = newValue ? startBackendIfPossible() : stopBackend()
            lock.unlock()
            action()
        }
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    func start(dsn: String, distribution: CrashReportingDistribution, isUITest: Bool) {
        guard !isUITest else { return }
        guard DSN.isEU(dsn) else {
            #if DEBUG
            assertionFailure("CrashReporting: the DSN must be an EU Sentry DSN (*.de.sentry.io).")
            #endif
            return
        }
        switch environment.context {
        case .never:
            return
        case .production:
            begin(dsn: dsn, distribution: distribution, name: .production)
        case .testFlight:
            begin(dsn: dsn, distribution: distribution, name: .testflight)
        case .needsStoreCheck:
            let check = environment.sandboxCheck
            let task = Task { [self] in
                let sandbox = await check()
                // Unknown: send nothing rather than guess the environment.
                guard let sandbox else { return }
                begin(dsn: dsn, distribution: distribution, name: sandbox ? .testflight : .production)
            }
            lock.lock(); verificationTask = task; lock.unlock()
        }
    }

    private func begin(dsn: String, distribution: CrashReportingDistribution, name: CrashReportingEnvironmentName) {
        lock.lock()
        let configuration = CrashReportingConfiguration(dsn: dsn, environment: name, distribution: distribution)
        self.configuration = configuration
        let isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        let backend = backend
        // Off: remove what an earlier launch or app version may have left waiting.
        let action = isEnabled ? startBackendIfPossible() : { backend.deleteWaitingReports(for: configuration) }
        lock.unlock()
        action()
    }

    /// Caller holds the lock; the returned closure must run after unlocking.
    private func startBackendIfPossible() -> () -> Void {
        guard let configuration, !running, defaults.object(forKey: Self.enabledKey) as? Bool ?? true else { return {} }
        running = true
        let backend = backend
        return { backend.start(configuration) }
    }

    /// Caller holds the lock; the returned closure must run after unlocking.
    private func stopBackend() -> () -> Void {
        guard running else { return {} }
        running = false
        let backend = backend
        return { backend.stop() }
    }

    func capture(_ error: Error, category: String) {
        lock.lock(); let active = running; lock.unlock()
        guard active else { return }
        backend.capture(error, category: CrashReportingLabel.isValid(category) ? category : "invalid")
    }

    func breadcrumb(_ label: String) {
        lock.lock(); let active = running; lock.unlock()
        guard active, CrashReportingLabel.isValid(label) else { return }
        backend.addBreadcrumb(label)
    }
}
