import Foundation
import MacPowerToysCore

struct SpeechWindow {
    let token: OperationToken
    let sequence: Int
    let frames: Range<Int>
    let samples: [Int16]

    var wav: Data {
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + samples.count * 2))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(16000))
        append(UInt32(32000))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(samples.count * 2))
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

struct RollingRecognition {
    private let token: OperationToken
    private var samples: [Int16] = []
    private var start = 0
    private var next = 11200
    private var sequence = 0
    private var outstanding: Range<Int>?
    private var stable = ""
    private var previousEnd = 0
    private var anchor = ""
    private var beforeOverlap: String?
    private var lastGoodEnd = 0
    private var lastGoodValue = ""
    private var missingSegment = false
    private(set) var text = ""
    private(set) var frozen = false
    private(set) var failed = false
    var end: Int { start + samples.count }

    init(token: OperationToken) { self.token = token }

    mutating func append(_ chunk: [Int16]) {
        guard !frozen else { return }
        samples.append(contentsOf: chunk.prefix(1_920_000 - end))
    }

    mutating func freeze() { frozen = true }

    // Only the newest end offset is pending. Never slide past an unprocessed boundary.
    mutating func take() -> SpeechWindow? {
        guard outstanding == nil, !samples.isEmpty, end >= next || (frozen && end > previousEnd) else { return nil }
        let count = min(samples.count, 128000)
        let frames = start..<(start + count)
        outstanding = frames
        sequence += 1
        next = min(frames.upperBound + 6400, start + 128000)
        return SpeechWindow(token: token, sequence: sequence, frames: frames, samples: Array(samples.prefix(count)))
    }

    mutating func receive(_ window: SpeechWindow, _ response: String?) -> Bool {
        guard window.token == token, window.sequence == sequence, window.frames == outstanding else { return false }
        outstanding = nil
        previousEnd = window.frames.upperBound
        let value = response?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        failed = missingSegment || response == nil
        if !value.isEmpty {
            text = stable + Self.aligned(value, overlap: anchor)
            lastGoodEnd = previousEnd
            lastGoodValue = value
            if (105600...112000).contains(window.frames.count) { beforeOverlap = value }
        }
        if window.frames.count == 128000 {
            let covered = lastGoodEnd - start
            let advance: Int
            if response == nil && covered > 16000 {
                previousEnd = lastGoodEnd
                advance = covered - 16000
            } else {
                advance = 112000
                if response == nil { missingSegment = true }
            }
            stable = text
            if covered <= advance {
                anchor = ""
            } else if let beforeOverlap, advance == 112000, lastGoodValue.hasPrefix(beforeOverlap) {
                anchor = String(lastGoodValue.dropFirst(beforeOverlap.count))
            } else {
                let overlap = covered - advance
                let count = (lastGoodValue.count * overlap + covered - 1) / covered
                anchor = String(lastGoodValue.suffix(count))
            }
            beforeOverlap = nil
            lastGoodEnd = 0
            lastGoodValue = ""
            samples.removeFirst(advance)
            start += advance
            next = window.frames.upperBound + 6400
        }
        return true
    }

    static func aligned(_ value: String, overlap: String) -> String {
        guard !overlap.isEmpty else { return value }
        for n in stride(from: min(value.count, overlap.count), through: 1, by: -1) {
            let prefix = value.prefix(n)
            guard overlap.suffix(n) == prefix else { continue }
            if prefix.last?.isASCII == true, prefix.last?.isLetter == true,
               let following = value.dropFirst(n).first, following.isASCII && following.isLetter { continue }
            return String(value.dropFirst(n))
        }
        return value
    }
}
