import AppKit
import QuartzCore
import UniformTypeIdentifiers

struct PinSnapshot {
    let id: UUID
    let number: Int
    let image: NSImage
}

enum PinAccent {
    private static let palette: [(light: UInt32, dark: UInt32)] = [
        (0x2563EB, 0x60A5FA), (0xD97706, 0xFBBF24), (0x059669, 0x34D399), (0xE11D48, 0xFB7185)
    ]

    static func color(for number: Int) -> NSColor {
        let pair = palette[max(0, number - 1) % palette.count]
        return NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? pair.dark : pair.light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }
}

final class PinnedImageController {
    var onAsk: ((UUID, NSImage, NSRect, NSRect) -> Void)?
    var onTranslate: ((UUID, NSImage) -> Void)?
    var onReopen: ((UUID) -> Void)?
    var onHighlightRequest: ((UUID, Bool) -> Void)?
    var onGeometryChange: ((UUID, NSRect, NSRect) -> Void)?
    var onCloseRequested: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    private var pins: [UUID: PinnedImageWindow] = [:]
    private var nextNumber = 1

    var snapshots: [PinSnapshot] { pins.values.map(\.snapshot).sorted { $0.number < $1.number } }

    @discardableResult
    func pin(image: NSImage, rect: NSRect, visibleFrame: NSRect) -> UUID {
        let id = UUID()
        let snapshot = PinSnapshot(id: id, number: nextNumber, image: image)
        nextNumber += 1
        let pin = PinnedImageWindow(snapshot: snapshot, rect: rect, visibleFrame: visibleFrame)
        pin.onAsk = { [weak self] geometry in self?.onAsk?(id, image, geometry.rect, geometry.visibleFrame) }
        pin.onTranslate = { [weak self] in self?.onTranslate?(id, image) }
        pin.onReopen = { [weak self, weak pin] in
            if let reopen = self?.onReopen { reopen(id) } else { pin?.ask() }
        }
        pin.onHighlight = { [weak self] in self?.onHighlightRequest?(id, $0) }
        pin.onGeometryChange = { [weak self] rect, frame in
            self?.refreshBadges()
            self?.onGeometryChange?(id, rect, frame)
        }
        pin.onCloseRequested = { [weak self] in self?.requestClose(id) }
        pin.onClose = { [weak self] in
            guard let self else { return }
            self.pins.removeValue(forKey: id)
            if self.pins.isEmpty { self.nextNumber = 1 }
            self.refreshBadges()
            self.onClose?(id)
        }
        pins[id] = pin
        pin.show(entrance: true)
        refreshBadges()
        return id
    }

    func geometry(for id: UUID) -> (rect: NSRect, visibleFrame: NSRect)? { pins[id]?.geometry }
    func window(for id: UUID) -> NSWindow? { pins[id]?.panel }
    func showsNumber(for id: UUID) -> Bool { pins[id]?.showsNumber == true }
    func visibleFrames(excluding id: UUID) -> [NSRect] {
        pins.flatMap { otherID, pin in
            otherID != id && pin.panel.isVisible ? pin.visibleFrames : []
        }
    }
    func setQuestionVisible(_ visible: Bool, for id: UUID) { pins[id]?.setQuestionVisible(visible) }
    func setHighlighted(_ active: Bool, for id: UUID) { pins[id]?.setHighlighted(active) }
    func setContentState(_ state: String, canReopen: Bool, for id: UUID) {
        pins[id]?.setContentState(state, canReopen: canReopen)
    }
    func setDisplayed(_ displayed: Bool, for id: UUID) {
        guard let pin = pins[id], pin.isDisplayed != displayed else { return }
        if displayed { pin.show() } else { pin.hide() }
        refreshBadges()
    }
    func locate(_ id: UUID) { pins[id]?.locate() }
    func requestClose(_ id: UUID) {
        guard pins[id] != nil else { return }
        if let onCloseRequested { onCloseRequested(id) } else { close(id) }
    }
    func close(_ id: UUID) { pins[id]?.close() }
    func closeAll() {
        for pin in Array(pins.values) { pin.close() }
    }

    private func refreshBadges() {
        let displayed = pins.values.filter(\.isDisplayed)
        for pin in displayed {
            let frame = pin.geometry.visibleFrame
            pin.showsNumber = displayed.contains { $0 !== pin && $0.geometry.visibleFrame == frame }
        }
    }
}

private final class PinnedImagePanel: NSPanel {
    var onCloseRequested: (() -> Void)?
    var onAsk: (() -> Void)?
    var onCopy: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onCloseRequested?()
        case 36, 76: onAsk?()
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            onCopy?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class PinToolbarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PinActionButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private func configurePinButton(_ button: NSButton, symbol: String, title: String) {
    button.title = title
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    button.imagePosition = .imageOnly
    button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
    button.isBordered = false
    button.bezelStyle = .inline
    button.contentTintColor = .labelColor
    button.toolTip = title
    button.setAccessibilityLabel(title)
}

private final class PinToolbarView: NSVisualEffectView {
    let ask = PinActionButton()
    let opacity = PinActionButton()
    let copy = PinActionButton()
    let more = PinActionButton()
    private let dot = CALayer()
    private var tracking: NSTrackingArea?
    var onHover: ((Bool) -> Void)?
    var canReopen = false { didSet { updateAsk() } }
    var reopenTitle = "展开回答" { didSet { updateAsk() } }
    let accent: NSColor

    init(accent: NSColor) {
        self.accent = accent
        super.init(frame: NSRect(x: 0, y: 0, width: 120, height: 32))
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.addSublayer(dot)
        dot.cornerRadius = 2.5
        dot.frame = NSRect(x: 24, y: 21, width: 5, height: 5)
        for (index, item) in [(ask, "text.bubble", "提问"), (opacity, "circle.lefthalf.filled", "切换透明度"),
                              (copy, "doc.on.doc", "复制图片"), (more, "ellipsis", "贴图操作")].enumerated() {
            configurePinButton(item.0, symbol: item.1, title: item.2)
            item.0.frame = NSRect(x: 4 + 28 * index, y: 3, width: 28, height: 26)
            addSubview(item.0)
        }
        updateAsk()
        updateAppearance()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateAppearance() }
    func updateAsk() {
        let title = canReopen ? reopenTitle : "提问"
        ask.toolTip = title
        ask.setAccessibilityLabel(title)
        dot.isHidden = !canReopen
    }
    private func updateAppearance() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (dark ? NSColor(srgbRed: 0.15, green: 0.15, blue: 0.17, alpha: 0.92)
                                           : NSColor.white.withAlphaComponent(0.90)).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            dot.backgroundColor = accent.cgColor
        }
    }
}

private final class PinNumberBadge: NSTextField {
    private let number: Int
    private let accent: NSColor
    private var diameter: CGFloat = 0

    init(number: Int, accent: NSColor) {
        self.number = number
        self.accent = accent
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBezeled = false
        drawsBackground = false
        alignment = .center
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        setAccessibilityElement(false)
        updateAppearance()
    }
    required init?(coder: NSCoder) { fatalError() }

    func setDiameter(_ diameter: CGFloat) {
        guard diameter != self.diameter else { return }
        self.diameter = diameter
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.84)
        shadow.shadowBlurRadius = 1
        shadow.shadowOffset = NSSize(width: 0, height: -0.4)
        attributedStringValue = NSAttributedString(string: String(number), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: diameter == 14 ? 8 : 11, weight: .semibold),
            .foregroundColor: NSColor.white, .shadow: shadow
        ])
        layer?.cornerRadius = diameter / 2
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateAppearance() }
    func updateAppearance() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let color = highContrast ? accent.blended(withFraction: 0.46, of: .black) ?? accent : accent
            layer?.backgroundColor = color.cgColor
            layer?.borderColor = NSColor.white.withAlphaComponent(dark ? 0.72 : 0.9).cgColor
        }
    }
}

private final class PinnedImageView: NSView {
    let snapshot: PinSnapshot
    let accent: NSColor
    let zoomHUD = PinActionButton()
    let marker = PinActionButton()
    private let badge: PinNumberBadge
    private let markerDot = CALayer()
    private let ring = CALayer()
    private var hoverArea: NSTrackingArea?
    private var zoomTimer: Timer?
    var onHover: ((Bool) -> Void)?
    var onZoom: ((CGFloat) -> Void)?
    var onCloseRequested: (() -> Void)?
    var contentOpacity: CGFloat = 1 { didSet { needsDisplay = true } }
    var showsNumber = false { didSet { if showsNumber != oldValue { needsLayout = true } } }
    var questionVisible = false { didSet { if questionVisible != oldValue { needsLayout = true } } }
    var canReopen = false { didSet { if canReopen != oldValue { needsLayout = true } } }
    var associationHighlighted = false { didSet { if associationHighlighted != oldValue { updateAppearance(animate: true) } } }
    var contentState = "仅贴图" { didSet { if contentState != oldValue { updateAccessibility() } } }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(snapshot: PinSnapshot, accent: NSColor) {
        self.snapshot = snapshot
        self.accent = accent
        badge = PinNumberBadge(number: snapshot.number, accent: accent)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        ring.cornerRadius = 4
        ring.borderWidth = 1.5
        ring.opacity = 0
        layer?.addSublayer(ring)

        addSubview(badge)

        configurePinButton(marker, symbol: "text.bubble", title: "展开回答")
        marker.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        marker.wantsLayer = true
        marker.layer?.cornerRadius = 6
        marker.layer?.addSublayer(markerDot)
        markerDot.frame = NSRect(x: 18, y: 13, width: 4, height: 4)
        markerDot.cornerRadius = 2
        addSubview(marker)

        zoomHUD.isBordered = false
        zoomHUD.wantsLayer = true
        zoomHUD.layer?.cornerRadius = 6
        zoomHUD.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        zoomHUD.isHidden = true
        zoomHUD.toolTip = "恢复原始大小"
        zoomHUD.setAccessibilityLabel("恢复原始大小")
        addSubview(zoomHUD)
        updateAppearance()
        updateAccessibility()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { zoomTimer?.invalidate() }

    private func updateAccessibility() {
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("置顶贴图 \(snapshot.number)，\(contentState)，双击关闭")
        setAccessibilityHelp("拖动移动，滚轮或双指缩放，回车提问，Command 加 C 复制。右键显示更多操作。")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSGraphicsContext.current?.imageInterpolation = .high
        snapshot.image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: contentOpacity,
                            respectFlipped: true, hints: nil)
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateAppearance() }

    func updateAppearance(animate: Bool = false) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.black.withAlphaComponent(dark ? (highContrast ? 0.75 : 0.55)
                                                                        : (highContrast ? 0.35 : 0.14)).cgColor
            marker.layer?.backgroundColor = (dark ? NSColor(white: 0.16, alpha: 0.94) : NSColor(white: 1, alpha: 0.94)).cgColor
            markerDot.backgroundColor = accent.cgColor
            ring.borderColor = accent.withAlphaComponent(dark ? 0.65 : 0.55).cgColor
        }
        if animate {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = ring.presentation()?.opacity ?? ring.opacity
            fade.toValue = associationHighlighted ? 1 : 0
            fade.duration = 0.12
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ring.add(fade, forKey: "association")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.opacity = associationHighlighted ? 1 : 0
        CATransaction.commit()
        badge.updateAppearance()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.frame = bounds
        CATransaction.commit()
        let diameter: CGFloat = bounds.width < 60 || bounds.height < 60 ? 14 : 18
        badge.isHidden = !showsNumber || bounds.width < diameter || bounds.height < diameter
        badge.setDiameter(diameter)
        badge.frame = NSRect(x: min(6, max(0, bounds.width - diameter)),
                             y: max(0, bounds.height - diameter - 6), width: diameter, height: diameter)
        let margin = CGFloat(5)
        marker.isHidden = questionVisible || !canReopen || !zoomHUD.isHidden || bounds.width < 24 || bounds.height < 20
        marker.frame = NSRect(x: max(0, bounds.width - 24 - margin), y: min(margin, max(0, bounds.height - 20)), width: 24, height: 20)
        let zoomWidth = min(49, bounds.width)
        let zoomHeight = min(21, bounds.height)
        zoomHUD.frame = NSRect(x: max(0, bounds.width - zoomWidth - 8), y: min(8, max(0, bounds.height - zoomHeight)),
                               width: zoomWidth, height: zoomHeight)
    }

    func flashZoom(_ percent: Int) {
        zoomHUD.attributedTitle = NSAttributedString(string: "\(percent)%", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ])
        zoomHUD.setAccessibilityLabel("缩放 \(percent)%，恢复原始大小")
        zoomHUD.alphaValue = 1
        zoomHUD.isHidden = false
        needsLayout = true
        zoomTimer?.invalidate()
        let timer = Timer(timeInterval: 1.2, repeats: false) { [weak self] _ in self?.fadeZoomHUD() }
        zoomTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func fadeZoomHUD() {
        zoomTimer = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.12 : 0.20
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            zoomHUD.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.zoomTimer == nil else { return }
            self.zoomHUD.isHidden = true
            self.needsLayout = true
        })
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onCloseRequested?(); return }
        window?.makeKey()
        window?.makeFirstResponder(self)
        window?.performDrag(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.scrollingDeltaY != 0 else { return }
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.07
        let exponent = max(-0.3, min(0.3, event.scrollingDeltaY * sensitivity))
        onZoom?(exp(exponent))
    }

    override func magnify(with event: NSEvent) {
        guard event.magnification != 0 else { return }
        onZoom?(exp(event.magnification))
    }
}

private final class PinnedImageWindow: NSObject, NSWindowDelegate {
    typealias Geometry = (rect: NSRect, visibleFrame: NSRect)
    var onAsk: ((Geometry) -> Void)?
    var onTranslate: (() -> Void)?
    var onReopen: (() -> Void)?
    var onHighlight: ((Bool) -> Void)?
    var onGeometryChange: ((NSRect, NSRect) -> Void)?
    var onCloseRequested: (() -> Void)?
    var onClose: (() -> Void)?
    let panel: PinnedImagePanel
    let snapshot: PinSnapshot
    private let originalSize: NSSize
    private let fallbackVisibleFrame: NSRect
    private let imageView: PinnedImageView
    private let toolbar: PinToolbarView
    private let toolbarPanel: PinToolbarPanel
    private let smallBadge: PinNumberBadge
    private let smallBadgePanel: PinToolbarPanel
    private var scale: CGFloat = 1
    private var opacityIndex = 0
    private let opacities: [CGFloat] = [1, 0.65, 0.35]
    private var isAdjustingFrame = false
    private var savePanel: NSSavePanel?
    private var moveTimer: Timer?
    private var hideToolbarTimer: Timer?
    private var pulseTimer: Timer?
    private var copyTimer: Timer?
    private var displayObserver: NSObjectProtocol?
    private var lastGeometry: Geometry?
    private var imageHovered = false
    private var toolbarHovered = false
    private var externalHighlight = false
    private var localHighlight = false
    private var pulsing = false
    private(set) var isDisplayed = false
    var showsNumber: Bool {
        get { imageView.showsNumber }
        set {
            guard imageView.showsNumber != newValue else { return }
            imageView.showsNumber = newValue
            updateSmallBadgePlacement()
        }
    }
    var visibleFrames: [NSRect] { [panel, toolbarPanel, smallBadgePanel].filter(\.isVisible).map(\.frame) }

    init(snapshot: PinSnapshot, rect: NSRect, visibleFrame: NSRect) {
        self.snapshot = snapshot
        let accent = PinAccent.color(for: snapshot.number)
        imageView = PinnedImageView(snapshot: snapshot, accent: accent)
        toolbar = PinToolbarView(accent: accent)
        smallBadge = PinNumberBadge(number: snapshot.number, accent: accent)
        // Screen selections use points, including on Retina displays.
        originalSize = NSSize(width: max(1, rect.width), height: max(1, rect.height))
        fallbackVisibleFrame = visibleFrame
        panel = PinnedImagePanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        toolbarPanel = PinToolbarPanel(contentRect: toolbar.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        smallBadgePanel = PinToolbarPanel(contentRect: NSRect(x: 0, y: 0, width: 14, height: 14),
                                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        for window in [panel as NSPanel, toolbarPanel, smallBadgePanel] {
            window.level = .floating
            window.isFloatingPanel = true
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.animationBehavior = .none
        }
        panel.delegate = self
        panel.contentView = imageView
        toolbarPanel.contentView = toolbar
        toolbarPanel.becomesKeyOnlyIfNeeded = true
        smallBadge.setDiameter(14)
        smallBadgePanel.contentView = smallBadge
        smallBadgePanel.ignoresMouseEvents = true
        smallBadgePanel.hasShadow = false
        imageView.onCloseRequested = { [weak self] in self?.onCloseRequested?() }
        imageView.onZoom = { [weak self] in self?.zoom(by: $0) }
        imageView.onHover = { [weak self] inside in
            self?.imageHovered = inside
            self?.updateHover()
        }
        toolbar.onHover = { [weak self] inside in
            self?.toolbarHovered = inside
            self?.updateHover()
        }
        panel.onCloseRequested = { [weak self] in self?.onCloseRequested?() }
        panel.onAsk = { [weak self] in self?.ask() }
        panel.onCopy = { [weak self] in self?.copyImage(nil) }
        for (button, action) in [(imageView.marker, #selector(askOrReopen(_:))), (imageView.zoomHUD, #selector(restoreSize(_:))),
                                 (toolbar.ask, #selector(askOrReopen(_:))), (toolbar.opacity, #selector(cycleOpacity(_:))),
                                 (toolbar.copy, #selector(copyImage(_:))), (toolbar.more, #selector(showMenu(_:)))] {
            button.target = self
            button.action = action
        }
        imageView.menu = makeMenu()
        displayObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.imageView.updateAppearance()
            self?.smallBadge.updateAppearance()
        }
        applyScale(1, center: NSPoint(x: rect.midX, y: rect.midY), screenFrame: visibleFrame)
    }

    deinit {
        if let displayObserver { NSWorkspace.shared.notificationCenter.removeObserver(displayObserver) }
    }

    var geometry: Geometry { (panel.frame, panel.screen?.visibleFrame ?? fallbackVisibleFrame) }

    func show(entrance: Bool = false) {
        isDisplayed = true
        lastGeometry = nil
        if entrance {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            panel.alphaValue = reduceMotion ? 0 : 0.82
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0.12 : 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
            if !reduceMotion {
                let bounce = CAKeyframeAnimation(keyPath: "transform.scale")
                bounce.values = [1, 1.015, 1]
                bounce.keyTimes = [0, 0.48, 1]
                bounce.duration = 0.18
                bounce.timingFunctions = [.init(name: .easeOut), .init(name: .easeInEaseOut)]
                imageView.layer?.add(bounce, forKey: "entrance")
            }
        } else {
            panel.orderFrontRegardless()
        }
        notifyGeometry()
    }

    func hide() {
        isDisplayed = false
        imageHovered = false
        toolbarHovered = false
        hideToolbar(immediately: true)
        hideSmallBadge()
        panel.orderOut(nil)
        updateHighlight()
    }

    func close() { panel.close() }
    func ask() { onAsk?(geometry) }

    func locate() {
        guard isDisplayed else { return }
        panel.orderFrontRegardless()
        pulsing = true
        updateHighlight()
        pulseTimer?.invalidate()
        let timer = Timer(timeInterval: 0.6, repeats: false) { [weak self] _ in
            self?.pulsing = false
            self?.updateHighlight()
        }
        pulseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func setQuestionVisible(_ visible: Bool) {
        imageView.questionVisible = visible
        toolbar.canReopen = imageView.canReopen && !visible
        if !visible { setHighlighted(false) }
    }
    func setHighlighted(_ active: Bool) {
        externalHighlight = active
        updateHighlight()
    }
    func setContentState(_ state: String, canReopen: Bool) {
        imageView.contentState = state
        imageView.canReopen = canReopen
        let title = state.contains("译") ? "展开译文" : "展开回答"
        imageView.marker.toolTip = title
        imageView.marker.setAccessibilityLabel(title)
        toolbar.reopenTitle = title
        toolbar.canReopen = canReopen && !imageView.questionVisible
    }

    private func updateHighlight() {
        let local = isDisplayed && (imageHovered || toolbarHovered || pulsing || panel.isKeyWindow)
        imageView.associationHighlighted = isDisplayed && (local || externalHighlight)
        if local != localHighlight {
            localHighlight = local
            onHighlight?(local)
        }
    }

    private func updateHover() {
        guard isDisplayed else { return }
        updateHighlight()
        if imageHovered || toolbarHovered {
            hideToolbarTimer?.invalidate()
            hideToolbarTimer = nil
            updateToolbarPlacement()
        } else if toolbarPanel.isVisible {
            hideToolbarTimer?.invalidate()
            let timer = Timer(timeInterval: 0.18, repeats: false) { [weak self] _ in self?.hideToolbar(immediately: false) }
            hideToolbarTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func updateToolbarPlacement() {
        guard isDisplayed, imageHovered || toolbarHovered else { return }
        let (rect, visible) = geometry
        let size = toolbar.frame.size
        let gap: CGFloat = 6
        let x = min(max(visible.minX, rect.maxX - size.width), visible.maxX - size.width)
        let y = min(max(visible.minY, rect.maxY - size.height), visible.maxY - size.height)
        let candidates = [NSPoint(x: x, y: rect.maxY + gap), NSPoint(x: x, y: rect.minY - gap - size.height),
                          NSPoint(x: rect.maxX + gap, y: y), NSPoint(x: rect.minX - gap - size.width, y: y)]
        guard let frame = candidates.map({ NSRect(origin: $0, size: size) }).first(where: { visible.contains($0) }) else {
            // A full-screen pin may leave no room for an external tool. Right-click remains available.
            hideToolbar(immediately: true)
            return
        }
        toolbarPanel.setFrame(frame, display: true)
        if toolbarPanel.parent !== panel { panel.addChildWindow(toolbarPanel, ordered: .above) }
        toolbarPanel.alphaValue = 1
        toolbarPanel.orderFrontRegardless()
    }

    private func hideToolbar(immediately: Bool) {
        hideToolbarTimer?.invalidate()
        hideToolbarTimer = nil
        if immediately {
            toolbarPanel.orderOut(nil)
            if toolbarPanel.parent === panel { panel.removeChildWindow(toolbarPanel) }
            toolbarHovered = false
        } else {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.12
                toolbarPanel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, !self.imageHovered, !self.toolbarHovered else { return }
                self.hideToolbar(immediately: true)
            })
        }
    }

    private func updateSmallBadgePlacement() {
        let (rect, visible) = geometry
        let size = NSSize(width: 14, height: 14)
        guard isDisplayed, showsNumber, min(rect.width, rect.height) < size.width else {
            hideSmallBadge()
            return
        }
        let x = min(rect.minX, visible.maxX - size.width)
        let y = max(visible.minY, rect.maxY - size.height)
        let candidates = [NSPoint(x: x, y: rect.maxY + 2), NSPoint(x: rect.minX - size.width - 2, y: y),
                          NSPoint(x: x, y: rect.minY - size.height - 2), NSPoint(x: rect.maxX + 2, y: y)]
        guard let frame = candidates.map({ NSRect(origin: $0, size: size) }).first(where: { visible.contains($0) }) else {
            hideSmallBadge()
            return
        }
        smallBadgePanel.setFrame(frame, display: true)
        if smallBadgePanel.parent !== panel { panel.addChildWindow(smallBadgePanel, ordered: .above) }
        smallBadgePanel.orderFrontRegardless()
    }

    private func hideSmallBadge() {
        smallBadgePanel.orderOut(nil)
        if smallBadgePanel.parent === panel { panel.removeChildWindow(smallBadgePanel) }
    }

    private func notifyGeometry() {
        let current = geometry
        guard panel.isVisible, lastGeometry?.rect != current.rect || lastGeometry?.visibleFrame != current.visibleFrame else { return }
        lastGeometry = current
        updateToolbarPlacement()
        updateSmallBadgePlacement()
        onGeometryChange?(current.rect, current.visibleFrame)
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "贴图")
        let actions: [(String, Selector)] = [
            ("提问", #selector(askAboutImage(_:))),
            ("翻译此图", #selector(translateImage(_:))),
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
        imageView.menu?.popUp(positioning: nil, at: NSPoint(x: sender.bounds.midX, y: sender.bounds.minY), in: sender)
    }

    private func zoom(by factor: CGFloat) {
        guard savePanel == nil else { return }
        applyScale(scale * factor, center: NSPoint(x: panel.frame.midX, y: panel.frame.midY), screenFrame: geometry.visibleFrame)
        imageView.flashZoom(Int((scale * 100).rounded()))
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
        panel.title = "贴图 \(snapshot.number) · \(Int((scale * 100).rounded()))%"
        notifyGeometry()
    }

    @objc private func restoreSize(_ sender: Any?) {
        applyScale(1, center: NSPoint(x: panel.frame.midX, y: panel.frame.midY), screenFrame: geometry.visibleFrame)
        imageView.flashZoom(Int((scale * 100).rounded()))
    }

    @objc private func askAboutImage(_ sender: Any?) { ask() }
    @objc private func askOrReopen(_ sender: Any?) {
        if imageView.canReopen && !imageView.questionVisible { onReopen?() } else { ask() }
    }
    @objc private func translateImage(_ sender: Any?) { onTranslate?() }
    @objc private func cycleOpacity(_ sender: Any?) {
        opacityIndex = (opacityIndex + 1) % opacities.count
        imageView.contentOpacity = opacities[opacityIndex]
        let current = Int(opacities[opacityIndex] * 100)
        let next = Int(opacities[(opacityIndex + 1) % opacities.count] * 100)
        let label = "图片透明度 \(current)%，点按切换为 \(next)%"
        toolbar.opacity.toolTip = label
        toolbar.opacity.setAccessibilityLabel(label)
    }

    @objc private func copyImage(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects([snapshot.image]) else { return }
        configurePinButton(toolbar.copy, symbol: "checkmark", title: "已复制图片")
        toolbar.copy.contentTintColor = .systemGreen
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let scale = CAKeyframeAnimation(keyPath: "transform.scale")
            scale.values = [0.86, 1.10, 1]
            scale.duration = 0.15
            toolbar.copy.wantsLayer = true
            toolbar.copy.layer?.add(scale, forKey: "copied")
        }
        copyTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: false) { [weak self] _ in
            guard let self else { return }
            configurePinButton(self.toolbar.copy, symbol: "doc.on.doc", title: "复制图片")
        }
        copyTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func saveImage(_ sender: Any?) {
        guard savePanel == nil else { return }
        guard let tiff = snapshot.image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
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
    @objc private func closeImage(_ sender: Any?) { onCloseRequested?() }

    func windowDidBecomeKey(_ notification: Notification) { updateHighlight() }
    func windowDidResignKey(_ notification: Notification) { updateHighlight() }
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
        let timer = Timer(timeInterval: 0.15, repeats: false) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            if NSEvent.pressedMouseButtons != 0 {
                self.scheduleMoveAdjustment()
                return
            }
            self.moveTimer = nil
            self.applyScale(self.scale, center: NSPoint(x: self.panel.frame.midX, y: self.panel.frame.midY), screenFrame: self.geometry.visibleFrame)
        }
        moveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func windowWillClose(_ notification: Notification) {
        isDisplayed = false
        [moveTimer, hideToolbarTimer, pulseTimer, copyTimer].forEach { $0?.invalidate() }
        savePanel?.cancel(nil)
        savePanel = nil
        hideToolbar(immediately: true)
        hideSmallBadge()
        toolbarPanel.close()
        smallBadgePanel.close()
        onClose?()
    }
}
