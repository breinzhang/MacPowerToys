import MacPowerToysCore
import ScreenCaptureKit
import Vision

enum LocalVisionOCR {
    private final class Recognition: @unchecked Sendable {
        // 只有 cancel 可从执行 Vision 的线程之外调用。
        let request = VNRecognizeTextRequest()
        func cancel() { request.cancel() }
    }
    enum Failure: Error { case inaccessible }
    static func capture(_ id: CGDirectDisplayID) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() else { throw Failure.inaccessible }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw Failure.inaccessible
        }
        let own = content.applications.filter {
            $0.processID == getpid() || $0.bundleIdentifier == AppIdentity.bundleIdentifier
        }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(origin: .zero, size: filter.contentRect.size)
        config.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        config.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        config.showsCursor = false
        try Task.checkCancellation()
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    @concurrent static func recognize(_ image: CGImage) async throws -> String {
        try Task.checkCancellation()
        let operation = Recognition()
        let request = operation.request
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US", "ja-JP"]
        request.usesLanguageCorrection = true
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try VNImageRequestHandler(cgImage: image).perform([request])
        } onCancel: {
            operation.cancel()
        }
        try Task.checkCancellation()
        let observations = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var rows: [[VNRecognizedTextObservation]] = []
        for item in observations {
            if let first = rows.last?.first,
                abs(first.boundingBox.midY - item.boundingBox.midY) < min(
                    first.boundingBox.height, item.boundingBox.height) * 0.5
            {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        return rows.map {
            $0.sorted { $0.boundingBox.minX < $1.boundingBox.minX }.compactMap {
                $0.topCandidates(1).first?.string
            }.joined(separator: " ")
        }.joined(separator: "\n")
    }
}
