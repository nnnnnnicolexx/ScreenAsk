import AppKit
import UniformTypeIdentifiers

final class PinnedImageController {
    var onAsk: ((UUID, NSImage, NSRect, NSRect) -> Void)?
    var onGeometryChange: ((UUID, NSRect, NSRect) -> Void)?
    var onClose: ((UUID) -> Void)?
    private var pins: [UUID: PinnedImageWindow] = [:]

    @discardableResult
    func pin(image: NSImage, rect: NSRect, visibleFrame: NSRect) -> UUID {
        let id = UUID()
        let pin = PinnedImageWindow(image: image, rect: rect, visibleFrame: visibleFrame)
        pin.onAsk = { [weak self] image, rect, frame in self?.onAsk?(id, image, rect, frame) }
        pin.onGeometryChange = { [weak self] rect, frame in self?.onGeometryChange?(id, rect, frame) }
        pin.onClose = { [weak self] in
            self?.onClose?(id)
            self?.pins.removeValue(forKey: id)
        }
        pins[id] = pin
        pin.show()
        return id
    }

    func geometry(for id: UUID) -> (rect: NSRect, visibleFrame: NSRect)? { pins[id]?.geometry }
    func window(for id: UUID) -> NSWindow? { pins[id]?.panel }
    func visibleFrames(excluding id: UUID) -> [NSRect] {
        pins.compactMap { otherID, pin in
            otherID != id && pin.panel.isVisible ? pin.panel.frame : nil
        }
    }
    func setQuestionVisible(_ visible: Bool, for id: UUID) { pins[id]?.setQuestionVisible(visible) }
    func setHighlighted(_ active: Bool, for id: UUID) { pins[id]?.setHighlighted(active) }
    func close(_ id: UUID) { pins[id]?.close() }

    func closeAll() {
        for pin in Array(pins.values) { pin.close() }
    }
}

private final class PinnedImagePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }
}

private final class PinnedImageView: NSImageView {
    var onZoom: ((CGFloat) -> Void)?
    var questionVisible = false { didSet { needsLayout = true } }
    var associationHighlighted = false {
        didSet {
            guard associationHighlighted != oldValue else { return }
            updateAssociationBorder()
            setAccessibilityLabel(associationHighlighted ? "置顶贴图，与当前问答关联" : "置顶贴图")
        }
    }
    let ask = NSButton()
    let more = NSButton()
    private let controls = NSVisualEffectView()
    private var hoverArea: NSTrackingArea?
    private var pointerInside = false { didSet { needsLayout = true } }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        imageAlignment = .alignCenter
        imageScaling = .scaleProportionallyUpOrDown
        isEditable = false
        wantsLayer = true
        setAccessibilityLabel("置顶贴图")
        setAccessibilityHelp("拖动移动，滚轮缩放，双击或按 Esc 关闭这张贴图和它的回答。右键显示更多操作。")
        controls.material = .popover
        controls.blendingMode = .withinWindow
        controls.state = .active
        controls.wantsLayer = true
        controls.layer?.cornerRadius = 6
        controls.layer?.masksToBounds = true
        controls.isHidden = true
        addSubview(controls)
        for (button, symbol, label) in [(ask, "text.bubble", "提问"), (more, "ellipsis", "贴图操作")] {
            button.title = label
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageOnly
            button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            button.isBordered = false
            button.bezelStyle = .inline
            button.toolTip = label
            button.setAccessibilityLabel(label)
            controls.addSubview(button)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAssociationBorder()
    }

    private func updateAssociationBorder() {
        // Draw inside the image's bounds without changing its geometry or hit area.
        // The accessibility label also identifies the association without relying on color.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
        layer?.borderWidth = associationHighlighted ? 2 : 0
    }

    override func layout() {
        super.layout()
        let width: CGFloat = 25, height: CGFloat = 22, margin: CGFloat = 3
        // Very small clips retain the image and the context menu at every scale.
        controls.isHidden = !pointerInside || bounds.width < width + 2 * margin || bounds.height < height + 2 * margin
        ask.isHidden = questionVisible || bounds.width < 2 * width + 2 * margin
        let toolbarWidth = ask.isHidden ? width : 2 * width
        let y = isFlipped ? bounds.minY + margin : bounds.maxY - height - margin
        controls.frame = NSRect(x: bounds.maxX - toolbarWidth - margin, y: y, width: toolbarWidth, height: height)
        ask.frame = NSRect(x: 0, y: 0, width: width, height: height)
        more.frame = NSRect(x: toolbarWidth - width, y: 0, width: width, height: height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        if let window { pointerInside = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }
    override func mouseEntered(with event: NSEvent) { pointerInside = true }
    override func mouseExited(with event: NSEvent) { pointerInside = false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            window?.close()
            return
        }
        window?.makeKey()
        window?.makeFirstResponder(self)
        window?.performDrag(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.scrollingDeltaY != 0 else { return }
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.07
        let exponent = max(-0.3, min(0.3, event.scrollingDeltaY * sensitivity))
        onZoom?(CGFloat(exp(Double(exponent))))
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { window?.close() } else { super.keyDown(with: event) }
    }
}

private final class PinnedImageWindow: NSObject, NSWindowDelegate {
    var onAsk: ((NSImage, NSRect, NSRect) -> Void)?
    var onGeometryChange: ((NSRect, NSRect) -> Void)?
    var onClose: (() -> Void)?
    let panel: PinnedImagePanel
    private let image: NSImage
    private let originalSize: NSSize
    private let fallbackVisibleFrame: NSRect
    private let imageView = PinnedImageView(frame: .zero)
    private var scale: CGFloat = 1
    private var isAdjustingFrame = false
    private var savePanel: NSSavePanel?
    private var moveTimer: Timer?
    private var lastGeometry: (rect: NSRect, visibleFrame: NSRect)?

    init(image: NSImage, rect: NSRect, visibleFrame: NSRect) {
        self.image = image
        // Screen selections use points, including on Retina displays.
        originalSize = NSSize(width: max(1, rect.width), height: max(1, rect.height))
        fallbackVisibleFrame = visibleFrame
        panel = PinnedImagePanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.title = "贴图"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.contentView = imageView
        imageView.image = image
        imageView.onZoom = { [weak self] factor in self?.zoom(by: factor) }
        imageView.ask.target = self
        imageView.ask.action = #selector(askAboutImage(_:))
        imageView.more.target = self
        imageView.more.action = #selector(showMenu(_:))
        imageView.menu = makeMenu()
        applyScale(1, center: NSPoint(x: rect.midX, y: rect.midY), screenFrame: visibleFrame)
    }

    var geometry: (rect: NSRect, visibleFrame: NSRect) {
        (panel.frame, panel.screen?.visibleFrame ?? fallbackVisibleFrame)
    }
    func show() { panel.orderFrontRegardless(); notifyGeometry() }
    func close() { panel.close() }
    func setQuestionVisible(_ visible: Bool) {
        imageView.questionVisible = visible
        if !visible { setHighlighted(false) }
    }
    func setHighlighted(_ active: Bool) { imageView.associationHighlighted = active }

    private func notifyGeometry() {
        let current = geometry
        guard panel.isVisible, lastGeometry?.rect != current.rect || lastGeometry?.visibleFrame != current.visibleFrame else { return }
        lastGeometry = current
        onGeometryChange?(current.rect, current.visibleFrame)
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "贴图")
        let actions: [(String, Selector)] = [
            ("提问", #selector(askAboutImage(_:))),
            ("复制图片", #selector(copyImage(_:))),
            ("保存 PNG…", #selector(saveImage(_:))),
            ("恢复原始大小", #selector(restoreSize(_:)))
        ]
        for (title, action) in actions {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        menu.addItem(.separator())
        let close = menu.addItem(withTitle: "关闭贴图（双击或 Esc）", action: #selector(closeImage(_:)), keyEquivalent: "")
        close.target = self
        return menu
    }

    @objc private func showMenu(_ sender: NSButton) {
        let point = NSPoint(x: sender.bounds.midX, y: sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY)
        imageView.menu?.popUp(positioning: nil, at: point, in: sender)
    }

    private func zoom(by factor: CGFloat) {
        guard savePanel == nil else { return }
        applyScale(scale * factor, center: NSPoint(x: panel.frame.midX, y: panel.frame.midY), screenFrame: geometry.visibleFrame)
    }

    private func applyScale(_ proposedScale: CGFloat, center: NSPoint, screenFrame: NSRect) {
        guard screenFrame.width > 0, screenFrame.height > 0 else { return }
        let maxScale = min(8, screenFrame.width / originalSize.width, screenFrame.height / originalSize.height)
        let minScale = min(maxScale, max(0.05, min(1, 32 / max(originalSize.width, originalSize.height))))
        scale = min(maxScale, max(minScale, proposedScale))
        let size = NSSize(width: max(1, originalSize.width * scale), height: max(1, originalSize.height * scale))
        let x = max(screenFrame.minX, min(center.x - size.width / 2, screenFrame.maxX - size.width))
        let y = max(screenFrame.minY, min(center.y - size.height / 2, screenFrame.maxY - size.height))
        let frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
        if panel.frame != frame {
            isAdjustingFrame = true
            panel.setFrame(frame, display: true)
            isAdjustingFrame = false
        }
        panel.title = "贴图 · \(Int((scale * 100).rounded()))%"
        notifyGeometry()
    }

    @objc private func restoreSize(_ sender: Any?) {
        applyScale(1, center: NSPoint(x: panel.frame.midX, y: panel.frame.midY), screenFrame: geometry.visibleFrame)
    }
    @objc private func askAboutImage(_ sender: Any?) {
        let current = geometry
        onAsk?(image, current.rect, current.visibleFrame)
    }
    @objc private func copyImage(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }

    @objc private func saveImage(_ sender: Any?) {
        guard savePanel == nil else { return }
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            showError("无法保存图片", detail: "无法把这张贴图转换为 PNG。")
            return
        }
        let picker = NSSavePanel()
        picker.allowedContentTypes = [.png]
        picker.canCreateDirectories = true
        picker.nameFieldStringValue = "ScreenAsk-贴图.png"
        picker.title = "保存贴图"
        savePanel = picker
        picker.beginSheetModal(for: panel) { [weak self] result in
            guard let self else { return }
            self.savePanel = nil
            guard result == .OK, let url = picker.url else { return }
            do { try png.write(to: url, options: .atomic) }
            catch { self.showError("保存失败", detail: error.localizedDescription) }
        }
    }

    private func showError(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.beginSheetModal(for: panel)
    }
    @objc private func closeImage(_ sender: Any?) { close() }

    func windowDidChangeScreen(_ notification: Notification) { didMove() }
    func windowDidMove(_ notification: Notification) { didMove() }
    private func didMove() {
        guard !isAdjustingFrame else { return }
        notifyGeometry()
        scheduleMoveAdjustment()
    }
    private func scheduleMoveAdjustment() {
        moveTimer?.invalidate()
        // Let the mouse drag across displays before fitting the image back on screen.
        moveTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            if NSEvent.pressedMouseButtons != 0 {
                self.scheduleMoveAdjustment()
                return
            }
            self.moveTimer = nil
            self.applyScale(self.scale, center: NSPoint(x: self.panel.frame.midX, y: self.panel.frame.midY), screenFrame: self.geometry.visibleFrame)
        }
    }
    func windowWillClose(_ notification: Notification) {
        moveTimer?.invalidate()
        moveTimer = nil
        savePanel?.cancel(nil)
        savePanel = nil
        onClose?()
    }
}
