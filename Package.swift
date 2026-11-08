// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftCrashReporting",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
        .macOS(.v15),
    ],
    products: [
        .library(name: "SwiftCrashReporting", targets: ["SwiftCrashReporting"]),
    ],
    dependencies: [
        .package(url: "https://github.com/getsentry/sentry-cocoa.git", .upToNextMajor(from: "9.33.0")),
    ],
    targets: [
        .target(
            name: "SwiftCrashReporting",
            dependencies: [
                .product(name: "Sentry", package: "sentry-cocoa"),
            ],
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "SwiftCrashReportingTests",
            dependencies: ["SwiftCrashReporting"]
        ),
    ]
)
