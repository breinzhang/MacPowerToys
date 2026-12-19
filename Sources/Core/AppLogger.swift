import OSLog

public struct AppLogger: Sendable {
    public enum Category: String, Sendable { case settings, cleanup, lifecycle }
    public enum Event: String, Sendable { case load, save, remove, shutdown }
    public enum Failure: String, Sendable { case readOnly, storage, partial, timeout }

    public let category: Category
    public let eventCode: Event
    public let errorCategory: Failure
    public let durationMs: UInt64

    public init(_ category: Category, _ eventCode: Event, _ errorCategory: Failure, since start: ContinuousClock.Instant) {
        self.category = category
        self.eventCode = eventCode
        self.errorCategory = errorCategory
        let elapsed = start.duration(to: .now).components
        durationMs = UInt64(clamping: elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }

    public func record() {
        let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: category.rawValue)
        logger.error("eventCode=\(eventCode.rawValue, privacy: .public) errorCategory=\(errorCategory.rawValue, privacy: .public) durationMs=\(durationMs)")
    }
}
