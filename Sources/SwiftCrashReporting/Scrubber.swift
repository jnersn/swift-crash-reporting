import Foundation

/// Removes content from free-form strings: home-folder paths, container identifiers, URLs, host names and IP addresses.
enum Scrubber {
    static let urlPlaceholder = "<url>"
    static let hostPlaceholder = "<host>"
    static let emailPlaceholder = "<email>"
    static let volumePlaceholder = "<volume>"
    static let containerPlaceholder = "<container>"

    static func scrub(_ text: String, homeDirectories: [String] = Scrubber.currentHomeDirectories) -> String {
        var result = text
        // URLs with a scheme (http, https, ws, file, ...). First, because a placeholder put inside a
        // URL would end this match early and leave the rest of the URL, such as a token, readable.
        result = result.replacing(/[A-Za-z][A-Za-z0-9+.\-]*:\/\/[^\s"'<>)\]]*/, with: urlPlaceholder)
        // Longest first so `/Users/a/b` wins over `/Users/a`.
        for home in homeDirectories.sorted(by: { $0.count > $1.count }) where !home.isEmpty && home != "/" {
            result = result.replacingOccurrences(of: home, with: "~")
        }
        // Any other user's home folder and mounted external volumes.
        result = result.replacing(/\/Users\/[^\/\s"'<>:]+/, with: "~")
        result = result.replacing(/\/home\/[^\/\s"'<>:]+/, with: "~")
        result = result.replacing(/\/Volumes\/[^\/\s"'<>:]+/, with: volumePlaceholder)
        // iOS puts the app in a folder named by a random UUID that stays the same until the next
        // update, so it would link the reports of one installation. Only that path component goes:
        // the rest tells app code from system code.
        result = result.replacing(
            /\/[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}(?![0-9A-Za-z\-])/,
            with: "/" + containerPlaceholder
        )
        // Email addresses (before host names so the local part is scrubbed too).
        result = result.replacing(/\b[A-Za-z0-9._%+\-]+@(?:[A-Za-z0-9\-]+\.)+[A-Za-z]{2,24}\b/, with: emailPlaceholder)
        // IPv4 addresses, optionally with a port.
        result = result.replacing(/\b\d{1,3}(?:\.\d{1,3}){3}(?::\d{1,5})?\b/, with: hostPlaceholder)
        // Bracketed or bare IPv6 addresses.
        result = result.replacing(/\[[0-9A-Fa-f:]{2,}\](?::\d{1,5})?/, with: hostPlaceholder)
        result = result.replacing(/\b(?:[0-9A-Fa-f]{1,4}:){4,7}[0-9A-Fa-f]{1,4}\b/, with: hostPlaceholder)
        // `name:port` with a single label (localhost:8188, comfy-pc:8188).
        result = result.replacing(/[\w.\-\/]+:\d{4,5}\b/, with: { (match: Regex<Substring>.Match) -> String in
            let text = String(match.output)
            // Dotted or pathlike tokens are handled elsewhere (file names, qualified types, FQDNs).
            return text.contains(".") || text.contains("/") ? text : hostPlaceholder
        })
        // Host names: dotted names ending in a letter TLD (also `.local`), with optional port.
        result = result.replacing(/\b(?:[A-Za-z0-9](?:[A-Za-z0-9\-]*[A-Za-z0-9])?\.)+(?:[A-Za-z]{2,24})(?::\d{1,5})?\b/, with: { (match: Regex<Substring>.Match) -> String in
            // Keep source file names and Swift qualified type names.
            let text = String(match.output)
            let name = text.split(separator: ":").first.map(String.init) ?? text
            let hasPort = text.contains(":")
            // `file.swift:12` is a source location; a port on a real host is not.
            let keep = isKeepable(name) && (!hasPort || fileExtensions.contains(name.split(separator: ".").last?.lowercased() ?? ""))
            return keep ? text : hostPlaceholder
        })
        return result
    }

    private static let fileExtensions: Set<String> = [
        "swift", "m", "mm", "h", "c", "cpp", "hpp", "json", "plist", "xib", "storyboard", "dylib", "framework", "app", "png", "jpg", "jpeg", "gif", "heic", "txt", "log", "pdf",
    ]

    private static func isKeepable(_ text: String) -> Bool {
        let parts = text.split(separator: ".")
        guard let last = parts.last else { return false }
        if fileExtensions.contains(last.lowercased()) { return true }
        // Swift-qualified names: `MyApp.ExportError.failed` (UpperCamel segments, no hyphens, not a local host).
        let local: Set<String> = ["local", "lan", "home", "internal"]
        return parts.count >= 2 && !local.contains(last.lowercased()) 
            && parts.dropLast().allSatisfy { $0.first?.isUppercase == true && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } }
    }

    static var currentHomeDirectories: [String] {
        [NSHomeDirectory(), NSHomeDirectoryForUser(NSUserName())].compactMap { $0 }
    }
}
