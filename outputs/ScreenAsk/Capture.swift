import AppKit
import ScreenCaptureKit

/// Rectangles in this result use AppKit's global, bottom-left-origin coordinates.
struct ScreenSelection {
    let image: NSImage
    let rect: NSRect
    let visibleFrame: NSRect
}

/// The UI can offer permission settings for permission failures without guessing
/// from translated error text. Other failures only need the normal retry path.
enum CaptureFailure: Error, LocalizedError, Equatable {
    case unsupportedSystem
    case permissionDenied
    case permissionNotEffective
    case displayConfigurationChanged
    case timedOut
    case noDisplay
    case cropFailed
    case captureFailed

    var message: String {
        switch self {
        case .unsupportedSystem:
            return "截图模式需要 macOS 14 或更新版本。仍可使用「选择截图」导入图片。"
        case .permissionDenied:
            return "请在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中开启 ScreenAsk，然后按 F2 重试。如果系统要求重启，请退出并重新打开 ScreenAsk。"
        case .permissionNotEffective:
            return "macOS 仍未允许 ScreenAsk 截图。请确认录屏权限已开启，退出并重新打开 ScreenAsk，然后按 F2 重试。"
        case .displayConfigurationChanged:
            return "显示器设置已改变，请重新进入截图模式。"
        case .timedOut:
            return "准备截图超时，请重试。若仍超时，请退出并重新打开 ScreenAsk。"
        case .noDisplay:
            return "没有找到可以截图的显示器，请重试。"
        case .cropFailed:
            return "无法裁剪选区，请重新截图。"
        case .captureFailed:
            return "暂时无法准备屏幕截图，请重试。若问题持续，请退出并重新打开 ScreenAsk。"
        }
    }

    var requiresPermissionSettings: Bool {
        self == .permissionDenied || self == .permissionNotEffective
    }

    var errorDescription: String? { message }

    /// A ScreenCaptureKit denial after the native permission preflight/request
    /// succeeds needs separate guidance from a request that was never approved.
    @available(macOS 12.3, *)
    init(captureError: Error) {
        let error = captureError as NSError
        if error.domain == SCStreamErrorDomain && error.code == SCStreamError.userDeclined.rawValue {
            self = .permissionNotEffective
        } else {
            self = .captureFailed
        }
    }
}

/// Selection geometry is independent of the capture service, so scaling and
/// multi-display coordinates can be checked without recording the user's screen.
enum CaptureGeometry {
    static func selection(from start: NSPoint, to end: NSPoint, within bounds: NSRect) -> NSRect {
        let a = NSPoint(x: min(max(start.x, bounds.minX), bounds.maxX),
                        y: min(max(start.y, bounds.minY), bounds.maxY))
        let b = NSPoint(x: min(max(end.x, bounds.minX), bounds.maxX),
                        y: min(max(end.y, bounds.minY), bounds.maxY))
        return NSRect(x: min(a.x, b.x), y: min(a.y, b.y),
                      width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// `selection` is in a flipped view (top-left origin), matching image pixels.
    static func pixelRect(_ selection: NSRect, logicalSize: NSSize, imageWidth: Int, imageHeight: Int) -> CGRect {
        guard logicalSize.width > 0, logicalSize.height > 0 else { return .zero }
        let sx = CGFloat(imageWidth) / logicalSize.width
        let sy = CGFloat(imageHeight) / logicalSize.height
        let x0 = max(0, floor(selection.minX * sx))
        let y0 = max(0, floor(selection.minY * sy))
        let x1 = min(CGFloat(imageWidth), ceil(selection.maxX * sx))
        let y1 = min(CGFloat(imageHeight), ceil(selection.maxY * sy))
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    static func globalRect(_ selection: NSRect, screenFrame: NSRect) -> NSRect {
        NSRect(x: screenFrame.minX + selection.minX,
               y: screenFrame.maxY - selection.maxY,
               width: selection.width, height: selection.height)
    }
}

private final class CaptureWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class CaptureView: NSView {
    let bitmap: CGImage
    let screenshot: NSImage
    var onSelection: ((NSRect) -> Void)?
    var onCancel: (() -> Void)?
    private var origin: NSPoint?
    private var selection: NSRect?
    private var message = "拖动框选截图 · 松开后直接提问 · Esc 取消"

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    init(bitmap: CGImage, size: NSSize) {
        self.bitmap = bitmap
        screenshot = NSImage(cgImage: bitmap, size: size)
        super.init(frame: NSRect(origin: .zero, size: size))
        setAccessibilityLabel("截图模式：拖动框选区域，松开后打开提问框；Escape 取消")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        screenshot.draw(in: bounds, from: .zero, operation: .copy, fraction: 1,
                        respectFlipped: true, hints: nil)
        let mask = NSBezierPath(rect: bounds)
        if let selected = selection, selected.width > 0, selected.height > 0 {
            mask.appendRect(selected)
            mask.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.35).setFill()
        mask.fill()
        if let selected = selection, selected.width > 0, selected.height > 0 {
            NSColor.white.setStroke()
            let outline = NSBezierPath(rect: selected.insetBy(dx: 0.5, dy: 0.5))
            outline.lineWidth = 1.5
            outline.stroke()
        }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: style
        ]
        let textWidth = min(bounds.width - 32, max(320, (message as NSString).size(withAttributes: attributes).width + 32))
        let hintRect = NSRect(x: (bounds.width - textWidth) / 2, y: 36, width: textWidth, height: 36)
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: hintRect, xRadius: 8, yRadius: 8).fill()
        (message as NSString).draw(in: hintRect.insetBy(dx: 12, dy: 8), withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        origin = convert(event.locationInWindow, from: nil)
        selection = nil
        message = "拖动框选截图 · 松开后直接提问 · Esc 取消"
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = origin else { return }
        selection = CaptureGeometry.selection(from: start, to: convert(event.locationInWindow, from: nil), within: bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let start = origin else { return }
        origin = nil
        let selected = CaptureGeometry.selection(from: start, to: convert(event.locationInWindow, from: nil), within: bounds)
        guard selected.width >= 8, selected.height >= 8 else {
            selection = nil
            message = "选区太小，请重新拖动框选 · Esc 取消"
            needsDisplay = true
            return
        }
        selection = selected
        onSelection?(selected)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() }
        else { super.keyDown(with: event) }
    }
}

@MainActor
final class CaptureController {
    var onComplete: ((ScreenSelection) -> Void)?
    var onCancel: (() -> Void)?
    var onError: ((CaptureFailure) -> Void)?

    private var windows: [NSWindow] = []
    private var generation: UUID?
    private var captureTask: Task<Void, Never>?
    private var timeout: DispatchWorkItem?
    private var keyMonitor: Any?
    private var screenObserver: NSObjectProtocol?

    func start() {
        guard generation == nil else { return }
        guard #available(macOS 14.0, *) else {
            onError?(.unsupportedSystem)
            return
        }
        // This invokes the normal macOS consent flow only on an explicit capture
        // action. It neither edits TCC nor opens/grants permissions by itself.
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            onError?(.permissionDenied)
            return
        }
        let token = UUID()
        generation = token
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.cancel()
                return nil
            }
            return event
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.fail(.displayConfigurationChanged) }
        }
        let deadline = DispatchWorkItem { [weak self] in
            self?.fail(.timedOut)
        }
        timeout = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: deadline)

        captureTask = Task { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let self = self, self.generation == token, !Task.isCancelled else { return }
                let ownApplications = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                let screens = NSScreen.screens
                var snapshots: [(NSScreen, CGImage)] = []
                for screen in screens {
                    guard self.generation == token, !Task.isCancelled else { return }
                    guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                          let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else { continue }
                    let filter = SCContentFilter(display: display, excludingApplications: ownApplications, exceptingWindows: [])
                    let config = SCStreamConfiguration()
                    config.width = max(1, Int((screen.frame.width * screen.backingScaleFactor).rounded()))
                    config.height = max(1, Int((screen.frame.height * screen.backingScaleFactor).rounded()))
                    config.captureResolution = .best
                    config.showsCursor = false
                    config.scalesToFit = true
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    guard self.generation == token, !Task.isCancelled else { return }
                    snapshots.append((screen, image))
                }
                guard !snapshots.isEmpty else { self.fail(.noDisplay); return }
                self.timeout?.cancel()
                self.timeout = nil
                self.showOverlays(snapshots)
            } catch {
                guard let self = self, self.generation == token, !Task.isCancelled else { return }
                self.fail(CaptureFailure(captureError: error))
            }
        }
    }

    private func showOverlays(_ snapshots: [(NSScreen, CGImage)]) {
        let pointer = NSEvent.mouseLocation
        var active: NSWindow?
        for (screen, image) in snapshots {
            let window = CaptureWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.setFrame(screen.frame, display: false)
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = true
            let view = CaptureView(bitmap: image, size: screen.frame.size)
            view.onSelection = { [weak self, weak view] localRect in
                guard let self = self, let view = view, self.generation != nil else { return }
                let pixelRect = CaptureGeometry.pixelRect(localRect, logicalSize: view.bounds.size,
                                                          imageWidth: image.width, imageHeight: image.height)
                guard let cropped = image.cropping(to: pixelRect), cropped.width > 0, cropped.height > 0 else {
                    self.fail(.cropFailed)
                    return
                }
                let result = ScreenSelection(image: NSImage(cgImage: cropped, size: localRect.size),
                                             rect: CaptureGeometry.globalRect(localRect, screenFrame: screen.frame),
                                             visibleFrame: screen.visibleFrame)
                self.closeOverlays()
                DispatchQueue.main.async { [weak self] in self?.onComplete?(result) }
            }
            view.onCancel = { [weak self] in self?.cancel() }
            window.contentView = view
            windows.append(window)
            window.orderFrontRegardless()
            if screen.frame.contains(pointer) { active = window }
        }
        NSApp.activate(ignoringOtherApps: true)
        let window = active ?? windows.first
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(window?.contentView)
    }

    func cancel() {
        guard generation != nil else { return }
        closeOverlays()
        onCancel?()
    }

    private func fail(_ failure: CaptureFailure) {
        guard generation != nil else { return }
        closeOverlays()
        onError?(failure)
    }

    private func closeOverlays() {
        generation = nil
        captureTask?.cancel()
        captureTask = nil
        timeout?.cancel()
        timeout = nil
        if let keyMonitor = keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let screenObserver = screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        for window in windows { window.orderOut(nil); window.close() }
        windows.removeAll()
    }
}
