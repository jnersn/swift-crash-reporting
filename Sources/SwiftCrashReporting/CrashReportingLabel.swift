import Foundation

/// Same rules as SwiftTelemetry's `.label`: short, code-like, no whitespace.
enum CrashReportingLabel {
    static let maxLength = 40
    private static let extraCharacters = Set("_-.+")

    static func isValid(_ text: String) -> Bool {
        !text.isEmpty && text.count <= maxLength
            && text.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || extraCharacters.contains($0) }
    }
}
