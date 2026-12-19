import Carbon
import Foundation
import Observation

public struct InputSourceKey: Hashable, Sendable {
    public let sourceID: String
    public let modeID: String?

    public init(sourceID: String, modeID: String?) {
        self.sourceID = sourceID
        self.modeID = modeID
    }
}

public struct InputSourceDescriptor: Identifiable, Hashable, Sendable {
    public let id: InputSourceKey
    public let localizedName: String
    public let isKeyboardLayout: Bool
    public let isInputMode: Bool
    public var sourceID: String { id.sourceID }
    public var modeID: String? { id.modeID }
}

@MainActor @Observable
public final class TISInputSourceCatalog: NSObject {
    public private(set) var sources: [InputSourceDescriptor] = []
    private var references: [InputSourceKey: TISInputSource] = [:]

    public override init() {
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(sourcesChanged),
            name: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
            object: nil, suspensionBehavior: .coalesce
        )
        enumerate()
    }

    isolated deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func sourcesChanged(_ notification: Notification) {
        enumerate()
    }

    public func lookup(_ key: InputSourceKey) -> TISInputSource? {
        references[key]
    }

    @discardableResult
    public func enumerate() -> [InputSourceDescriptor] {
        references.removeAll()
        guard let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] else {
            sources = []
            return []
        }
        var entries: [InputSourceDescriptor] = []
        var seen = Set<InputSourceKey>()
        for source in list {
            guard let entry = Self.describe(source) else { continue }
            guard seen.insert(entry.id).inserted else {
                references[entry.id] = nil
                continue
            }
            entries.append(entry)
            references[entry.id] = source
        }
        sources = entries.filter { references[$0.id] != nil }
        return sources
    }

    private static func describe(_ source: TISInputSource) -> InputSourceDescriptor? {
        func property(_ key: CFString) -> AnyObject? {
            guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
            return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
        }
        guard property(kTISPropertyInputSourceCategory) as? String == kTISCategoryKeyboardInputSource as String,
              property(kTISPropertyInputSourceIsEnabled) as? Bool == true,
              property(kTISPropertyInputSourceIsSelectCapable) as? Bool == true,
              let sourceID = property(kTISPropertyInputSourceID) as? String, !sourceID.isEmpty,
              let type = property(kTISPropertyInputSourceType) as? String else { return nil }
        let modeID = property(kTISPropertyInputModeID) as? String
        let isMode = type == kTISTypeKeyboardInputMode as String
        guard !isMode || modeID?.isEmpty == false else { return nil }
        return InputSourceDescriptor(
            id: InputSourceKey(sourceID: sourceID, modeID: modeID),
            localizedName: property(kTISPropertyLocalizedName) as? String ?? sourceID,
            isKeyboardLayout: type == kTISTypeKeyboardLayout as String, isInputMode: isMode
        )
    }
}
