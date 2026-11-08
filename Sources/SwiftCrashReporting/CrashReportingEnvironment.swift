import Foundation
import StoreKit

/// How the app is distributed. Passed to ``CrashReporting/start(dsn:distribution:isUITest:)``.
public enum CrashReportingDistribution: String, Sendable, Equatable {
    /// Mac App Store, iOS App Store or TestFlight (default).
    case appStore
    /// Developer ID / direct download.
    case direct
}

/// The Sentry `environment` value.
public enum CrashReportingEnvironmentName: String, Sendable, Equatable {
    case production
    case testflight
}

/// Where the process runs; decides whether anything may be sent.
struct CrashReportingEnvironment: Sendable {
    enum Context: Sendable, Equatable {
        /// Release build: send as `production`.
        case production
        /// TestFlight (sandbox receipt): send as `testflight`.
        case testFlight
        /// macOS receipt file present: App Store and TestFlight look alike; decided by an async check.
        case needsStoreCheck
        /// DEBUG build, XCTest or SwiftUI preview: never send.
        case never
    }

    var isDebugBuild: Bool
    var isRunningTests: Bool
    var isPreview: Bool
    var receipt: Receipt = .production
    /// `true` sandbox (TestFlight), `false` not, `nil` unknown.
    var sandboxCheck: @Sendable () async -> Bool? = CrashReportingEnvironment.appTransactionIsSandbox

    enum Receipt: Sendable, Equatable {
        case production, testFlight, needsStoreCheck

        static func classify(_ url: URL?, receiptExists: Bool, isMacOS: Bool) -> Receipt {
            guard let url else { return .production }
            if url.lastPathComponent == "sandboxReceipt" { return .testFlight }
            return isMacOS && receiptExists ? .needsStoreCheck : .production
        }

        static var current: Receipt {
            let url = Bundle.main.appStoreReceiptURL
            #if os(macOS)
            let isMac = true
            #else
            let isMac = false
            #endif
            return classify(url, receiptExists: url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false, isMacOS: isMac)
        }
    }

    var context: Context {
        if isRunningTests || isPreview || isDebugBuild { return .never }
        switch receipt {
        case .production: return .production
        case .testFlight: return .testFlight
        case .needsStoreCheck: return .needsStoreCheck
        }
    }

    static func appTransactionIsSandbox() async -> Bool? {
        guard let result = try? await AppTransaction.shared else { return nil }
        switch result {
        case .verified(let transaction), .unverified(let transaction, _):
            return transaction.environment == .sandbox
        }
    }

    static var current: CrashReportingEnvironment {
        let env = ProcessInfo.processInfo.environment
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        return CrashReportingEnvironment(
            isDebugBuild: debug,
            isRunningTests: env["XCTestConfigurationFilePath"] != nil
                || env["XCTestBundlePath"] != nil
                || env["XCTestSessionIdentifier"] != nil
                || NSClassFromString("XCTestCase") != nil,
            isPreview: env["XCODE_RUNNING_FOR_PREVIEWS"] == "1",
            receipt: .current
        )
    }
}
