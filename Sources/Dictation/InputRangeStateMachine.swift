import Foundation

public struct InputSnapshot: Equatable, Sendable {
    public let identity: UUID
    public let revision: UInt64
    public let selection: NSRange
    public let controlledText: String
    public let surroundings: Data
    public let writableAndFocusedWithoutComposition: Bool

    public init(identity: UUID, revision: UInt64, selection: NSRange, controlledText: String,
                surroundings: Data, writableAndFocusedWithoutComposition: Bool) {
        self.identity = identity
        self.revision = revision
        self.selection = selection
        self.controlledText = controlledText
        self.surroundings = surroundings
        self.writableAndFocusedWithoutComposition = writableAndFocusedWithoutComposition
    }
}

public struct InputChange: Sendable {
    public let range: NSRange
    public let replacement: String
}

@MainActor public protocol TextInsertionTargetProtocol: AnyObject {
    func snapshot(controlledRange: NSRange?) throws -> InputSnapshot
    func replace(_ change: InputChange, expecting: InputSnapshot) throws
    var onInvalidation: (@MainActor () -> Void)? { get set }
}

public struct InputRangeStateMachine {
    public let originUTF16: Int
    public private(set) var lastWritten = ""
    public private(set) var isInvalidated = false
    private var expected: InputSnapshot
    public var expectedCursor: Int { NSMaxRange(expected.selection) }
    public var range: NSRange {
        lastWritten.isEmpty ? expected.selection : NSRange(location: originUTF16, length: lastWritten.utf16.count)
    }

    public init?(_ initial: InputSnapshot) {
        guard initial.writableAndFocusedWithoutComposition, initial.selection.location >= 0,
              initial.selection.location < NSNotFound, initial.selection.length == initial.controlledText.utf16.count,
              initial.selection.length <= Int.max - initial.selection.location else { return nil }
        originUTF16 = initial.selection.location
        expected = initial
    }

    public mutating func invalidate() { isInvalidated = true }

    public mutating func change(to text: String, observing current: InputSnapshot, polish: Bool = false) -> InputChange? {
        guard !isInvalidated, current == expected,
              current.controlledText.utf8.elementsEqual(expected.controlledText.utf8),
              text.utf16.count <= Int.max - originUTF16 else {
            invalidate()
            return nil
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.utf8.elementsEqual(lastWritten.utf8) else { return nil }
        var prefix = 0
        if !polish {
            for (a, b) in zip(lastWritten, text) {
                guard a.utf8.elementsEqual(b.utf8) else { break }
                prefix += a.utf16.count
            }
        }
        return InputChange(range: NSRange(location: originUTF16 + prefix, length: range.length - prefix),
                           replacement: String(decoding: text.utf16.dropFirst(prefix), as: UTF16.self))
    }

    public mutating func confirm(_ text: String, readback: InputSnapshot) {
        guard !isInvalidated, readback.identity == expected.identity,
              readback.surroundings == expected.surroundings, readback.writableAndFocusedWithoutComposition,
              readback.revision == expected.revision &+ 1,
              readback.controlledText.utf8.elementsEqual(text.utf8),
              text.utf16.count <= Int.max - originUTF16,
              readback.selection == NSRange(location: originUTF16 + text.utf16.count, length: 0)
        else { invalidate(); return }
        lastWritten = text
        expected = readback
    }
}
