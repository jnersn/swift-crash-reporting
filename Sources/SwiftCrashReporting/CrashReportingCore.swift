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
    /// Known as soon as the app calls `start`, before the environment is.
    private var dsn: String?
    /// Consent for the current start; `nil` while the backend is not running.
    private var permit: UploadPermit?
    /// Whether the backend was started and not stopped since.
    private var backendStarted = false
    /// Turned off: waiting reports must be deleted before the backend may start again.
    private var needsDeletion = false
    /// Whether `applyState()` is running, so a call from inside a backend call does not nest.
    private var isApplying = false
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
            lock.lock()
            defaults.set(newValue, forKey: Self.enabledKey)
            if !newValue { revokeConsent() }
            lock.unlock()
            if !newValue { backend.cancelUploads() }
            scheduleApplyState()
        }
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return permit != nil
    }

    func start(dsn: String, distribution: CrashReportingDistribution, isUITest: Bool) {
        guard !isUITest else { return }
        guard DSN.isEU(dsn) else {
            #if DEBUG
            assertionFailure("CrashReporting: the DSN must be an EU Sentry DSN (*.de.sentry.io).")
            #endif
            return
        }
        guard environment.context != .never else { return }

        // Off: delete what an earlier launch or version left waiting. This doesn't depend on the
        // store check below, which can fail or take a while.
        lock.lock()
        self.dsn = dsn
        if !isEnabled { revokeConsent() }
        lock.unlock()
        scheduleApplyState()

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
                await MainActor.run {
                    begin(dsn: dsn, distribution: distribution, name: sandbox ? .testflight : .production)
                }
            }
            lock.lock(); verificationTask = task; lock.unlock()
        }
    }

    private func begin(dsn: String, distribution: CrashReportingDistribution, name: CrashReportingEnvironmentName) {
        lock.lock()
        configuration = CrashReportingConfiguration(dsn: dsn, environment: name, distribution: distribution)
        lock.unlock()
        scheduleApplyState()
    }

    /// Takes effect at once, also while the backend is starting on another thread: from here on
    /// no upload begins. Caller holds the lock.
    private func revokeConsent() {
        permit?.revoke()
        permit = nil
        needsDeletion = dsn != nil
    }

    /// Applies at once on the main thread. Other threads don't wait for it: waiting could deadlock,
    /// and consent is already revoked by then.
    private func scheduleApplyState() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { applyState() }
        } else {
            DispatchQueue.main.async { self.applyState() }
        }
    }

    /// Brings the backend in line with the settings, one step at a time. A change made meanwhile
    /// is picked up by the loop. Backend calls never run under the lock.
    @MainActor private func applyState() {
        lock.lock()
        guard !isApplying else { lock.unlock(); return }
        isApplying = true
        while let step = nextStep() {
            lock.unlock()
            step()
            lock.lock()
        }
        isApplying = false
        lock.unlock()
    }

    /// Caller holds the lock; the returned closure must run after unlocking.
    @MainActor private func nextStep() -> (@MainActor () -> Void)? {
        let backend = backend
        if needsDeletion, let dsn {
            needsDeletion = false
            guard backendStarted else { return { backend.deleteWaitingReports(dsn: dsn) } }
            backendStarted = false
            return { backend.stop() }
        }
        if let configuration, !backendStarted, isEnabled {
            let permit = UploadPermit()
            self.permit = permit
            backendStarted = true
            return { backend.start(configuration, permit: permit) }
        }
        return nil
    }

    func capture(_ error: Error, category: String) {
        guard isRunning else { return }
        backend.capture(error, category: CrashReportingLabel.isValid(category) ? category : "invalid")
    }

    func breadcrumb(_ label: String) {
        guard isRunning, CrashReportingLabel.isValid(label) else { return }
        backend.addBreadcrumb(label)
    }
}
