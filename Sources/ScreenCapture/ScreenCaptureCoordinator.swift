import AppKit
import CoreGraphics
import Foundation
import MacPowerToysCore
import SwiftUI

@MainActor
public final class ScreenCaptureCoordinator: NSObject {
    private let lifecycle: LifecycleCoordinator
    private let settings: () -> ScreenCapturePreferencesRecord

    public var onPresentEditorWindow: ((NSWindow) -> Void)?

    private var lifecycleObserver: Task<Void, Never>?
    private var launchTask: Task<Void, Never>?
    private var areaController: AreaCaptureOverlayController?
    private var scrollingController: ScrollingCaptureController?
    private var editorController: LongImageEditorWindowController?
    private(set) var pinnedPanels: [PinnedImagePanel] = []
    private var toastPanel: CaptureOverlayPanel?
    private var toastTimeout: Task<Void, Never>?

    public init(
        lifecycle: LifecycleCoordinator,
        settings: @escaping () -> ScreenCapturePreferencesRecord
    ) {
        self.lifecycle = lifecycle
        self.settings = settings
        super.init()
    }

    public func start() {
        guard lifecycleObserver == nil else { return }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        lifecycleObserver = Task { [weak self, lifecycle] in
            for await state in await lifecycle.states() {
                guard let self, !Task.isCancelled else { return }
                let active = state.enabled.contains(.screenCapture)
                    && state.suspensionReasons.isEmpty
                    && !state.revoked.contains(.screenCapture)
                if !active {
                    self.dismissCaptureOverlayAndScrolling()
                }
                if !state.enabled.contains(.screenCapture)
                    || state.suspensionReasons.contains(.terminating)
                    || state.revoked.contains(.screenCapture) {
                    self.dismissAllPins()
                }
            }
        }
    }

    public func stop() {
        lifecycleObserver?.cancel()
        lifecycleObserver = nil
        NotificationCenter.default.removeObserver(self)
        dismiss()
        dismissAllPins()
    }

    public func dismiss() {
        dismissCaptureOverlayAndScrolling()
        editorController?.dismiss()
        editorController = nil
        clearToast()
    }

    public func dismissAllPins() {
        let panels = pinnedPanels
        pinnedPanels.removeAll()
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
        }
    }

    private func dismissCaptureOverlayAndScrolling() {
        launchTask?.cancel()
        launchTask = nil
        areaController?.close()
        areaController = nil
        scrollingController?.close()
        scrollingController = nil
    }

    @objc private func handleScreenParametersChanged() {
        dismissCaptureOverlayAndScrolling()
    }

    public func startAreaCapture() {
        beginCapture(startScrollingOnSelection: false)
    }

    public func startScrollingCapture() {
        beginCapture(startScrollingOnSelection: true)
    }

    private func beginCapture(startScrollingOnSelection: Bool) {
        dismissCaptureOverlayAndScrolling()
        launchTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let state = await lifecycle.state
            guard state.enabled.contains(.screenCapture),
                  state.suspensionReasons.isEmpty,
                  !state.revoked.contains(.screenCapture) else { return }

            guard CGPreflightScreenCaptureAccess() else {
                _ = CGRequestScreenCaptureAccess()
                self.showPermissionToast(
                    message: "屏幕截图需要屏幕录制权限",
                    actionTitle: "打开系统设置",
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
                )
                return
            }

            do {
                let displays = try await ScreenSnapshotService.captureAllDisplays()
                guard !Task.isCancelled else { return }
                self.presentAreaOverlay(displays: displays, startScrollingOnSelection: startScrollingOnSelection)
            } catch ScreenSnapshotError.permissionDenied {
                _ = CGRequestScreenCaptureAccess()
                self.showPermissionToast(
                    message: "请授予屏幕录制权限后重试",
                    actionTitle: "打开系统设置",
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.showToast("无法捕获屏幕画面，请重试")
            }
        }
    }

    private func presentAreaOverlay(displays: [CapturedDisplay], startScrollingOnSelection: Bool) {
        areaController = AreaCaptureOverlayController(
            displays: displays,
            startScrollingOnSelection: startScrollingOnSelection,
            onCopy: { [weak self] image in
                self?.handleCopy(image, closeArea: true)
            },
            onSave: { [weak self] image in
                self?.handleSave(image, closeArea: true)
            },
            onPin: { [weak self] image, appKitRect, scaleFactor in
                self?.dismissCaptureOverlayAndScrolling()
                self?.pinImage(image, at: appKitRect, scaleFactor: scaleFactor)
            },
            onStartScrolling: { [weak self] display, appKitRect in
                self?.transitionToScrolling(display: display, selectionAppKitRect: appKitRect)
            },
            onCancel: { [weak self] in
                self?.dismissCaptureOverlayAndScrolling()
            }
        )
    }

    private func transitionToScrolling(display: CapturedDisplay, selectionAppKitRect: CGRect) {
        areaController?.close()
        areaController = nil
        let maxPixels = settings().maxScrollHeightPixels
        scrollingController = ScrollingCaptureController(
            display: display,
            selectionAppKitRect: selectionAppKitRect,
            maxHeightPixels: maxPixels,
            onFinish: { [weak self] stitchedImage, scaleFactor in
                self?.scrollingController = nil
                self?.presentLongImageEditor(image: stitchedImage, scaleFactor: scaleFactor)
            },
            onCancel: { [weak self] in
                self?.scrollingController = nil
            }
        )
    }

    private func presentLongImageEditor(image: CGImage, scaleFactor: CGFloat) {
        editorController?.dismiss()
        let controller = LongImageEditorWindowController(
            image: image,
            scaleFactor: scaleFactor,
            onCopy: { [weak self] finalImage in
                self?.handleCopy(finalImage, closeArea: false)
            },
            onSave: { [weak self] finalImage in
                self?.handleSave(finalImage, closeArea: false)
            },
            onPin: { [weak self] finalImage, scale in
                self?.pinCenteredImage(finalImage, scaleFactor: scale)
            },
            onClose: { [weak self] in
                self?.editorController = nil
            }
        )
        editorController = controller
        if let onPresentEditorWindow, let window = controller.window {
            onPresentEditorWindow(window)
            controller.present()
        } else {
            controller.present()
        }
    }

    @discardableResult
    public func pinImage(_ image: CGImage, at appKitFrame: CGRect, scaleFactor: CGFloat) -> PinnedImagePanel {
        let panel = PinnedImagePanel(image: image, initialAppKitFrame: appKitFrame, scaleFactor: scaleFactor)
        panel.onCopy = { [weak self] img in
            self?.handleCopy(img, closeArea: false)
        }
        panel.onSave = { [weak self] img in
            self?.handleSave(img, closeArea: false)
        }
        panel.onDelete = { [weak self] target in
            self?.removePin(target)
        }
        panel.onDeleteAll = { [weak self] in
            self?.dismissAllPins()
        }
        panel.totalPinCount = { [weak self] in
            self?.pinnedPanels.count ?? 0
        }
        pinnedPanels.append(panel)
        panel.present()
        return panel
    }

    private func pinCenteredImage(_ image: CGImage, scaleFactor: CGFloat) {
        let screen = (NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let effectiveScale = max(1, scaleFactor)
        let logicalW = CGFloat(image.width) / effectiveScale
        let logicalH = CGFloat(image.height) / effectiveScale
        let maxW = screen.width * 0.72
        let maxH = screen.height * 0.78
        let ratio = min(1.0, min(maxW / max(1, logicalW), maxH / max(1, logicalH)))
        let size = CGSize(width: max(48, (logicalW * ratio).rounded()), height: max(48, (logicalH * ratio).rounded()))
        let frame = CGRect(
            x: (screen.midX - size.width / 2).rounded(),
            y: (screen.midY - size.height / 2).rounded(),
            width: size.width,
            height: size.height
        )
        _ = pinImage(image, at: frame, scaleFactor: effectiveScale)
    }

    private func removePin(_ target: PinnedImagePanel) {
        pinnedPanels.removeAll { $0 === target }
        target.orderOut(nil)
        target.contentView = nil
    }

    private func handleCopy(_ image: CGImage, closeArea: Bool) {
        if closeArea {
            dismissCaptureOverlayAndScrolling()
        }
        if CaptureStorage.copyToPasteboard(image) {
            showToast("已复制到剪贴板")
        } else {
            showToast("复制到剪贴板失败")
        }
    }

    private func handleSave(_ image: CGImage, closeArea: Bool) {
        if closeArea {
            dismissCaptureOverlayAndScrolling()
        }
        let preferences = settings()
        do {
            let url = try CaptureStorage.save(image, preferences: preferences)
            showToast("已保存至 \(url.lastPathComponent)")
        } catch let error as CaptureStorageError {
            showToast(error.rawValue)
        } catch {
            showToast("保存截图失败，请检查保存目录权限")
        }
    }

    private func clearToast() {
        toastTimeout?.cancel()
        toastTimeout = nil
        toastPanel?.orderOut(nil)
        toastPanel?.contentView = nil
        toastPanel = nil
    }

    private func showToast(_ text: String) {
        clearToast()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
            return
        }
        let view = Text(text)
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .fixedSize()
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let bounds = screen.visibleFrame
        let frame = NSRect(
            x: bounds.midX - size.width / 2,
            y: bounds.minY + 34,
            width: size.width,
            height: size.height
        )
        let panel = CaptureOverlayPanel(frame: frame, acceptsKeyInput: false, level: .floating)
        panel.ignoresMouseEvents = true
        panel.hasShadow = true
        panel.contentView = host
        panel.orderFrontRegardless()
        toastPanel = panel
        toastTimeout = Task { [weak self, weak panel] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled, let panel, self?.toastPanel === panel else { return }
            self?.clearToast()
        }
    }

    private func showPermissionToast(message: String, actionTitle: String, settingsURL: String) {
        clearToast()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
            return
        }
        let view = HStack(spacing: 10) {
            Text(message).font(.callout)
            Button(actionTitle) { [weak self] in
                if let url = URL(string: settingsURL) {
                    NSWorkspace.shared.open(url)
                }
                self?.clearToast()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .fixedSize()

        let host = FirstMouseHostingView(rootView: view)
        let size = host.fittingSize
        let bounds = screen.visibleFrame
        let frame = NSRect(
            x: bounds.midX - size.width / 2,
            y: bounds.minY + 34,
            width: size.width,
            height: size.height
        )
        let panel = CaptureOverlayPanel(frame: frame, acceptsKeyInput: false, level: .floating)
        panel.hasShadow = true
        panel.contentView = host
        panel.orderFrontRegardless()
        toastPanel = panel
        toastTimeout = Task { [weak self, weak panel] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard !Task.isCancelled, let panel, self?.toastPanel === panel else { return }
            self?.clearToast()
        }
    }
}
