import Foundation
import Sentry

/// The `beforeSend` / `beforeBreadcrumb` logic: removes identifiers and content from events.
enum EventSanitizer {
    static func sanitize(_ event: Event, homeDirectories: [String] = Scrubber.currentHomeDirectories) -> Event {
        func scrub(_ text: String) -> String { Scrubber.scrub(text, homeDirectories: homeDirectories) }

        // No persistent identifier.
        event.user = nil
        event.serverName = nil
        event.request = nil
        event.extra = nil
        event.dist = nil

        if let message = event.message {
            let scrubbed = SentryMessage(formatted: scrub(message.formatted))
            event.message = scrubbed
        }
        event.exceptions?.forEach { exception in
            exception.value = exception.value.map(scrub)
            exception.mechanism?.data = nil
            exception.mechanism?.desc = exception.mechanism?.desc.map(scrub)
        }
        event.breadcrumbs = event.breadcrumbs?.compactMap { sanitize($0, homeDirectories: homeDirectories) }
        event.threads?.forEach { thread in
            thread.stacktrace?.frames.forEach { frame in
                frame.fileName = frame.fileName.map(scrub)
                frame.package = frame.package.map(scrub)
                frame.vars = nil
            }
        }
        event.exceptions?.forEach { exception in
            exception.stacktrace?.frames.forEach { frame in
                frame.fileName = frame.fileName.map(scrub)
                frame.package = frame.package.map(scrub)
                frame.vars = nil
            }
        }
        // Contexts: allow-list; `user info` (NSError userInfo) and `device_app_hash` are identifiers/content.
        event.context = event.context?.reduce(into: [String: [String: Any]]()) { result, entry in
            guard allowedContexts.contains(entry.key) else { return }
            var value = entry.value
            if entry.key == "app" { value.removeValue(forKey: "device_app_hash") }
            result[entry.key] = value.mapValues { scrubValue($0, scrub: scrub) }
        }
        event.debugMeta?.forEach { image in
            image.codeFile = image.codeFile.map(scrub)
        }
        // Keep only the tags this package sets itself.
        event.tags = event.tags?.filter { allowedTags.contains($0.key) }
        event.fingerprint = event.fingerprint?.map(scrub)
        event.transaction = event.transaction.map(scrub)
        return event
    }

    private static func scrubValue(_ item: Any, scrub: (String) -> String) -> Any {
        if let text = item as? String { return scrub(text) }
        if let dict = item as? [String: Any] { return dict.mapValues { scrubValue($0, scrub: scrub) } }
        if let array = item as? [Any] { return array.map { scrubValue($0, scrub: scrub) } }
        return item
    }

    /// Explicit breadcrumbs only: anything automatic is dropped, labels and messages are scrubbed.
    static func sanitize(_ breadcrumb: Breadcrumb, homeDirectories: [String] = Scrubber.currentHomeDirectories) -> Breadcrumb? {
        guard breadcrumb.category == CrashReportingCore.breadcrumbCategory else { return nil }
        breadcrumb.data = nil
        breadcrumb.message = breadcrumb.message.map { Scrubber.scrub($0, homeDirectories: homeDirectories) }
        return breadcrumb
    }

    static let allowedContexts: Set<String> = ["os", "device", "app", "runtime"]
    static let allowedTags: Set<String> = ["category", "distribution"]
}
