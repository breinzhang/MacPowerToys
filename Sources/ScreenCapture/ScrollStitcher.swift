import CoreGraphics
import Foundation

public enum ScrollStitchOutcome: Equatable, Sendable {
    case initialized(totalHeight: Int)
    case appended(deltaY: Int, totalHeight: Int)
    case unchanged
    case scrolledUp
    case overlapLost
    case reachedLimit(totalHeight: Int)
}

public final class ScrollStitcher: @unchecked Sendable {
    private struct LumaFrame {
        let width: Int
        let height: Int
        let strideWidth: Int
        let bytes: [UInt8]
        let rowMeans: [Float]
    }

    public let maxHeightPixels: Int
    public private(set) var frameWidth: Int = 0
    public private(set) var frameHeight: Int = 0
    public private(set) var totalHeightPixels: Int = 0
    public private(set) var stickyTopRows: Int = 0
    public private(set) var stickyBottomRows: Int = 0

    private var hasLockedStickyBands = false
    private var firstFrame: CGImage?
    private var lastAcceptedImage: CGImage?
    private var lastAcceptedLuma: LumaFrame?
    private var headerStrip: CGImage?
    private var bodyStrips: [CGImage] = []
    private var footerStrip: CGImage?

    public init(maxHeightPixels: Int = 20_000) {
        self.maxHeightPixels = max(1_000, maxHeightPixels)
    }

    public func append(frame image: CGImage) -> ScrollStitchOutcome {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return .unchanged }

        guard let luma = extractLuma(from: image) else { return .unchanged }

        guard let previousLuma = lastAcceptedLuma, let firstFrame else {
            self.firstFrame = image
            self.frameWidth = width
            self.frameHeight = height
            self.totalHeightPixels = height
            self.lastAcceptedImage = image
            self.lastAcceptedLuma = luma
            return .initialized(totalHeight: height)
        }

        guard width == frameWidth, height == frameHeight else {
            return .overlapLost
        }

        if totalHeightPixels >= maxHeightPixels {
            return .reachedLimit(totalHeight: totalHeightPixels)
        }

        // Check if entire frame is effectively unchanged (excluding minor right-edge scrollbar flicker).
        if wholeFrameMAD(previousLuma, luma) < 0.8 {
            return .unchanged
        }

        let candidateTop: Int
        let candidateBottom: Int
        if hasLockedStickyBands {
            candidateTop = stickyTopRows
            candidateBottom = stickyBottomRows
        } else {
            let detected = detectStickyBands(previous: previousLuma, current: luma)
            candidateTop = detected.top
            candidateBottom = detected.bottom
        }

        let viewportTop = candidateTop
        let viewportBottom = height - candidateBottom
        let viewportHeight = viewportBottom - viewportTop
        guard viewportHeight >= 24 else { return .overlapLost }

        // Check if the scrolling viewport itself did not change (e.g. only blinking caret in header/footer).
        let zeroShiftMAD = rangeMAD(previousLuma, luma, startRow: viewportTop, endRow: viewportBottom)
        if zeroShiftMAD < 0.8 {
            return .unchanged
        }

        let bestDown = findShift(
            previous: previousLuma,
            current: luma,
            viewportTop: viewportTop,
            viewportBottom: viewportBottom,
            downward: true,
            zeroShiftMAD: zeroShiftMAD
        )
        let bestUp = findShift(
            previous: previousLuma,
            current: luma,
            viewportTop: viewportTop,
            viewportBottom: viewportBottom,
            downward: false,
            zeroShiftMAD: zeroShiftMAD
        )

        // Compare downward vs upward matches head-to-head so scrolling up on repeating list/card UIs
        // never aliases onto a worse downward shift.
        if let up = bestUp {
            if let down = bestDown {
                if up.mad + 0.5 < down.mad || (abs(up.mad - down.mad) <= 0.5 && up.shift < down.shift) {
                    return .scrolledUp
                }
            } else {
                return .scrolledUp
            }
        }

        guard let shift = bestDown?.shift else {
            // If most rows in the viewport did not move (e.g. cursor hover highlight, scrollbar fade, blinking caret),
            // treat as unchanged rather than falsely warning that scrolling was too fast.
            if zeroShiftMAD < 6.0 || unchangedRowRatio(
                previousLuma,
                luma,
                startRow: viewportTop,
                endRow: viewportBottom,
                threshold: 4.5
            ) >= 0.55 {
                return .unchanged
            }
            return .overlapLost
        }

        if shift <= 0 {
            return .unchanged
        }

        // Lock sticky bands on the first confirmed downward shift.
        if !hasLockedStickyBands {
            hasLockedStickyBands = true
            stickyTopRows = candidateTop
            stickyBottomRows = candidateBottom
            if stickyTopRows > 0 {
                headerStrip = cropVertical(firstFrame, y: 0, height: stickyTopRows)
            }
            if let initialBody = cropVertical(firstFrame, y: stickyTopRows, height: viewportHeight) {
                bodyStrips = [initialBody]
            }
            if stickyBottomRows > 0 {
                footerStrip = cropVertical(firstFrame, y: height - stickyBottomRows, height: stickyBottomRows)
            }
            totalHeightPixels = height
        }

        let remainingBudget = maxHeightPixels - totalHeightPixels
        let acceptedShift = min(shift, remainingBudget)
        guard acceptedShift > 0 else {
            return .reachedLimit(totalHeight: totalHeightPixels)
        }

        let sliceY = viewportBottom - acceptedShift
        guard let newSlice = cropVertical(image, y: sliceY, height: acceptedShift) else {
            return .overlapLost
        }

        bodyStrips.append(newSlice)
        if stickyBottomRows > 0 {
            footerStrip = cropVertical(image, y: height - stickyBottomRows, height: stickyBottomRows)
        }
        totalHeightPixels += acceptedShift
        lastAcceptedImage = image
        lastAcceptedLuma = luma

        if totalHeightPixels >= maxHeightPixels {
            return .reachedLimit(totalHeight: totalHeightPixels)
        }
        return .appended(deltaY: acceptedShift, totalHeight: totalHeightPixels)
    }

    public func buildImage() -> CGImage? {
        guard frameWidth > 0, totalHeightPixels > 0 else { return nil }
        if !hasLockedStickyBands {
            return firstFrame
        }
        let colorSpace = firstFrame?.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: frameWidth,
            height: totalHeightPixels,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return firstFrame
        }

        // CGContext origin is bottom-left; track top-down cursor yFromTop.
        var yFromTop = 0
        func drawStrip(_ strip: CGImage?) {
            guard let strip else { return }
            let h = strip.height
            let cgY = totalHeightPixels - yFromTop - h
            context.draw(strip, in: CGRect(x: 0, y: cgY, width: frameWidth, height: h))
            yFromTop += h
        }

        drawStrip(headerStrip)
        for strip in bodyStrips {
            drawStrip(strip)
        }
        drawStrip(footerStrip)
        return context.makeImage()
    }

    public func buildPreviewImage(maxWidth: Int = 220, maxHeight: Int = 2400) -> CGImage? {
        guard frameWidth > 0, totalHeightPixels > 0 else { return nil }
        let widthScale = min(1.0, Double(maxWidth) / Double(frameWidth))
        let scaledHeight = Int((Double(totalHeightPixels) * widthScale).rounded())
        let finalScale = scaledHeight > maxHeight ? Double(maxHeight) / Double(totalHeightPixels) : widthScale
        let targetWidth = max(1, Int((Double(frameWidth) * finalScale).rounded()))
        let targetHeight = max(1, Int((Double(totalHeightPixels) * finalScale).rounded()))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .low

        if !hasLockedStickyBands, let firstFrame {
            context.draw(firstFrame, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            return context.makeImage()
        }

        var yFromTop: Double = 0
        func drawScaled(_ strip: CGImage?) {
            guard let strip else { return }
            let h = Double(strip.height) * finalScale
            let cgY = Double(targetHeight) - yFromTop - h
            context.draw(strip, in: CGRect(x: 0, y: cgY, width: Double(targetWidth), height: max(1, h)))
            yFromTop += h
        }

        drawScaled(headerStrip)
        for strip in bodyStrips {
            drawScaled(strip)
        }
        drawScaled(footerStrip)
        return context.makeImage()
    }

    private func cropVertical(_ image: CGImage, y: Int, height: Int) -> CGImage? {
        guard height > 0, y >= 0, y + height <= image.height else { return nil }
        return image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: height))
    }

    private func extractLuma(from image: CGImage) -> LumaFrame? {
        let width = image.width
        let height = image.height
        // Exclude right-side overlay scrollbar margin (~16px on wide frames) from matching.
        let rightMargin = width > 160 ? min(20, width / 12) : 0
        let activeWidth = max(1, width - rightMargin)
        let targetWidth = min(activeWidth, 256)

        let colorSpace = CGColorSpaceCreateDeviceGray()
        var bytes = [UInt8](repeating: 0, count: targetWidth * height)
        let ok = bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: targetWidth,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: targetWidth,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            context.interpolationQuality = .none
            let sourceCrop = rightMargin > 0
                ? (image.cropping(to: CGRect(x: 0, y: 0, width: activeWidth, height: height)) ?? image)
                : image
            context.draw(sourceCrop, in: CGRect(x: 0, y: 0, width: targetWidth, height: height))
            return true
        }
        guard ok else { return nil }

        var means = [Float](repeating: 0, count: height)
        let invW = 1.0 / Float(targetWidth)
        for y in 0..<height {
            let offset = y * targetWidth
            var sum: Int = 0
            for x in 0..<targetWidth {
                sum += Int(bytes[offset + x])
            }
            means[y] = Float(sum) * invW
        }

        return LumaFrame(width: width, height: height, strideWidth: targetWidth, bytes: bytes, rowMeans: means)
    }

    private func rowMAD(_ a: LumaFrame, rowA: Int, _ b: LumaFrame, rowB: Int) -> Float {
        let w = a.strideWidth
        let offA = rowA * w
        let offB = rowB * w
        var sum = 0
        for x in 0..<w {
            sum += abs(Int(a.bytes[offA + x]) - Int(b.bytes[offB + x]))
        }
        return Float(sum) / Float(w)
    }

    private func wholeFrameMAD(_ a: LumaFrame, _ b: LumaFrame) -> Float {
        rangeMAD(a, b, startRow: 0, endRow: a.height)
    }

    private func rangeMAD(_ a: LumaFrame, _ b: LumaFrame, startRow: Int, endRow: Int) -> Float {
        let count = endRow - startRow
        guard count > 0 else { return 0 }
        let samples = min(count, 48)
        let step = max(1, count / samples)
        var total: Float = 0
        var measured = 0
        var y = startRow
        while y < endRow {
            total += rowMAD(a, rowA: y, b, rowB: y)
            measured += 1
            y += step
        }
        return measured > 0 ? total / Float(measured) : 0
    }

    private func detectStickyBands(previous: LumaFrame, current: LumaFrame) -> (top: Int, bottom: Int) {
        let h = previous.height
        let maxBand = (h * 35) / 100

        var top = 0
        while top < maxBand {
            if rowMAD(previous, rowA: top, current, rowB: top) < 2.5 {
                top += 1
            } else {
                break
            }
        }

        var bottom = 0
        while bottom < maxBand {
            let row = h - 1 - bottom
            if row <= top + 32 { break }
            if rowMAD(previous, rowA: row, current, rowB: row) < 2.5 {
                bottom += 1
            } else {
                break
            }
        }

        // Ignore tiny 1-3px coincidental border rows so we only lock genuine headers/footers.
        let confirmedTop = top >= 8 ? top : 0
        let confirmedBottom = bottom >= 8 ? bottom : 0
        guard h - confirmedTop - confirmedBottom >= max(32, h / 3) else {
            return (0, 0)
        }
        return (confirmedTop, confirmedBottom)
    }

    private func unchangedRowRatio(
        _ a: LumaFrame,
        _ b: LumaFrame,
        startRow: Int,
        endRow: Int,
        threshold: Float
    ) -> Float {
        let count = endRow - startRow
        guard count > 0 else { return 1 }
        let samples = min(count, 48)
        let step = max(1, count / samples)
        var unchanged = 0
        var measured = 0
        var y = startRow
        while y < endRow {
            if rowMAD(a, rowA: y, b, rowB: y) < threshold {
                unchanged += 1
            }
            measured += 1
            y += step
        }
        return measured > 0 ? Float(unchanged) / Float(measured) : 1
    }

    private func findShift(
        previous: LumaFrame,
        current: LumaFrame,
        viewportTop: Int,
        viewportBottom: Int,
        downward: Bool,
        zeroShiftMAD: Float
    ) -> (shift: Int, mad: Float)? {
        let viewportHeight = viewportBottom - viewportTop
        let minOverlap = max(24, Int(Double(viewportHeight) * 0.12))
        let maxShift = viewportHeight - minOverlap
        guard maxShift >= 1 else { return nil }

        func meanScore(shift: Int, sampleTarget: Int) -> Float {
            let overlap = viewportHeight - shift
            guard overlap > 0 else { return Float.greatestFiniteMagnitude }
            let samples = min(overlap, sampleTarget)
            var sum: Float = 0
            if samples == overlap {
                for i in 0..<overlap {
                    let rowA = downward ? viewportTop + shift + i : viewportTop + i
                    let rowB = downward ? viewportTop + i : viewportTop + shift + i
                    sum += abs(previous.rowMeans[rowA] - current.rowMeans[rowB])
                }
                return sum / Float(overlap)
            }
            for k in 0..<samples {
                let i = (k * (overlap - 1)) / max(1, samples - 1)
                let rowA = downward ? viewportTop + shift + i : viewportTop + i
                let rowB = downward ? viewportTop + i : viewportTop + shift + i
                sum += abs(previous.rowMeans[rowA] - current.rowMeans[rowB])
            }
            return sum / Float(samples)
        }

        func score(shift: Int, sampleTarget: Int) -> Float {
            let overlap = viewportHeight - shift
            guard overlap > 0 else { return Float.greatestFiniteMagnitude }
            let samples = min(overlap, sampleTarget)
            var sum: Float = 0
            if samples == overlap {
                for i in 0..<overlap {
                    let rowA = downward ? viewportTop + shift + i : viewportTop + i
                    let rowB = downward ? viewportTop + i : viewportTop + shift + i
                    sum += rowMAD(previous, rowA: rowA, current, rowB: rowB)
                }
                return sum / Float(overlap)
            }
            for k in 0..<samples {
                let i = (k * (overlap - 1)) / max(1, samples - 1)
                let rowA = downward ? viewportTop + shift + i : viewportTop + i
                let rowB = downward ? viewportTop + i : viewportTop + shift + i
                sum += rowMAD(previous, rowA: rowA, current, rowB: rowB)
            }
            return sum / Float(samples)
        }

        // Stage 1: fast 1px row-mean lower-bound scan across full range.
        var meanCandidates: [(shift: Int, mad: Float)] = []
        meanCandidates.reserveCapacity(maxShift)
        for dy in 1...maxShift {
            meanCandidates.append((dy, meanScore(shift: dy, sampleTarget: 32)))
        }
        meanCandidates.sort { $0.mad < $1.mad }

        // Stage 2: verify top mean-filtered candidates + dense micro-scrolls + uniform backup grid with full rowMAD.
        var coarseTested = Set<Int>()
        var coarseCandidates: [(shift: Int, mad: Float)] = []
        let meanSeeds = meanCandidates.prefix(24).map(\.shift)
        for s in meanSeeds where coarseTested.insert(s).inserted {
            coarseCandidates.append((s, score(shift: s, sampleTarget: 28)))
        }
        for s in 1...min(12, maxShift) where coarseTested.insert(s).inserted {
            coarseCandidates.append((s, score(shift: s, sampleTarget: 28)))
        }
        let backupStride = max(4, maxShift / 80)
        var dy = 1
        while dy <= maxShift {
            if coarseTested.insert(dy).inserted {
                coarseCandidates.append((dy, score(shift: dy, sampleTarget: 28)))
            }
            dy += backupStride
        }
        coarseCandidates.sort { $0.mad < $1.mad }

        // Stage 3: refine top candidates at 1px precision.
        var tested = Set<Int>()
        var fineScores: [(shift: Int, mad: Float)] = []
        let seeds = coarseCandidates.prefix(8).map(\.shift) + Array(1...min(10, maxShift))
        for seed in seeds {
            let lo = max(1, seed - 2)
            let hi = min(maxShift, seed + 2)
            for s in lo...hi where tested.insert(s).inserted {
                let mad = score(shift: s, sampleTarget: 72)
                fineScores.append((s, mad))
            }
        }

        guard let best = fineScores.min(by: { $0.mad < $1.mad }) else { return nil }

        // Reject low-confidence matches (scrolled too fast / non-overlapping jump).
        let confidenceThreshold: Float = 10.5
        guard best.mad <= confidenceThreshold else { return nil }

        // Verify the match is actually better than zero shift.
        guard best.mad + 0.5 < zeroShiftMAD else { return nil }

        // Among distinct near-identical minima (e.g. repeating list rows), prefer the smallest positive shift,
        // without pulling off the exact local minimum onto an adjacent +/-1..4px slope on mostly-white pages.
        let nearBest = fineScores
            .filter { candidate in
                if candidate.mad <= best.mad + 0.05 {
                    return true
                }
                return candidate.shift <= best.shift - 8 && candidate.mad <= best.mad + 0.35
            }
            .min(by: { $0.shift < $1.shift })

        return nearBest ?? best
    }
}
