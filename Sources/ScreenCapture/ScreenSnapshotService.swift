import AppKit
import CoreGraphics
import Foundation
import MacPowerToysCore
import ScreenCaptureKit

public struct CapturedDisplay: Sendable {
    public let displayID: CGDirectDisplayID
    public let frame: CGRect
    public let visibleFrame: CGRect
    public let scaleFactor: CGFloat
    public let image: CGImage
    public let windows: [WindowCandidate]
}

public enum ScreenSnapshotError: Error, Sendable {
    case permissionDenied
    case captureFailed
}

public enum ScreenSnapshotService {
    @MainActor
    public static func captureAllDisplays() async throws -> [CapturedDisplay] {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenSnapshotError.permissionDenied
        }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { throw ScreenSnapshotError.captureFailed }
        let primaryHeight = screens.first(where: { $0.frame.origin == .zero })?.frame.height ?? screens[0].frame.height

        struct ScreenDescriptor: Sendable {
            let displayID: CGDirectDisplayID
            let frame: CGRect
            let visibleFrame: CGRect
            let scaleFactor: CGFloat
        }

        let descriptors: [ScreenDescriptor] = screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else {
                return nil
            }
            return ScreenDescriptor(
                displayID: id,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame,
                scaleFactor: screen.backingScaleFactor
            )
        }
        guard !descriptors.isEmpty else { throw ScreenSnapshotError.captureFailed }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownPID = getpid()
        let ownApps = content.applications.filter {
            $0.processID == ownPID || $0.bundleIdentifier == AppIdentity.bundleIdentifier
        }

        let allWindows: [WindowCandidate] = content.windows.compactMap { window in
            guard window.isOnScreen, window.windowLayer >= 0 else { return nil }
            if let app = window.owningApplication,
               app.processID == ownPID || app.bundleIdentifier == AppIdentity.bundleIdentifier {
                return nil
            }
            guard window.frame.width >= 16, window.frame.height >= 16 else { return nil }
            let appKitFrame = CaptureGeometry.cgRectToAppKit(window.frame, primaryScreenHeight: primaryHeight)
            return WindowCandidate(
                windowID: window.windowID,
                frame: appKitFrame,
                ownerName: window.owningApplication?.applicationName ?? "",
                title: window.title ?? ""
            )
        }

        var results: [CapturedDisplay] = []
        for descriptor in descriptors {
            try Task.checkCancellation()
            guard let scDisplay = content.displays.first(where: { $0.displayID == descriptor.displayID }) else {
                continue
            }
            let filter = SCContentFilter(display: scDisplay, excludingApplications: ownApps, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(origin: .zero, size: filter.contentRect.size)
            config.width = max(1, Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded()))
            config.height = max(1, Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded()))
            config.showsCursor = false

            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let displayWindows = allWindows.filter { !$0.frame.intersection(descriptor.frame).isNull }
            results.append(
                CapturedDisplay(
                    displayID: descriptor.displayID,
                    frame: descriptor.frame,
                    visibleFrame: descriptor.visibleFrame,
                    scaleFactor: descriptor.scaleFactor,
                    image: image,
                    windows: displayWindows
                )
            )
        }

        guard !results.isEmpty else { throw ScreenSnapshotError.captureFailed }
        return results
    }
}
