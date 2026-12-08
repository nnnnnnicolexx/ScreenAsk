import AppKit

enum QuestionSide: Int, CaseIterable {
    case right, below, left, above
}

/// Compare positions along each side of the owning pin, in AppKit screen coordinates.
/// Only the new or changing panel moves. Other pins and their answers are obstacles.
func questionPanelPlacement(selection: NSRect, visible: NSRect, size: NSSize,
                            minimumHeight: CGFloat = 46, obstacles: [NSRect] = [],
                            preferred: QuestionSide? = nil) -> (rect: NSRect, side: QuestionSide) {
    let gap: CGFloat = 8
    let usable = visible.insetBy(dx: min(gap, visible.width / 4), dy: min(gap, visible.height / 4))
    let width = min(size.width, usable.width)
    let fullHeight = min(size.height, usable.height)
    let others = obstacles.filter { $0.intersects(usable) }.map { $0.insetBy(dx: -gap, dy: -gap) }
    var best = (rect: NSRect(origin: usable.origin, size: .zero), side: QuestionSide.right)
    var bestScore = CGFloat.infinity
    for side in QuestionSide.allCases {
        let verticalEdge = side == .left || side == .right
        var height = fullHeight
        let space = side == .below ? selection.minY - gap - usable.minY : usable.maxY - selection.maxY - gap
        if !verticalEdge && space >= minimumHeight { height = min(height, space) }
        let base: NSPoint
        switch side {
        case .right: base = NSPoint(x: selection.maxX + gap, y: selection.minY)
        case .below: base = NSPoint(x: selection.maxX - width, y: selection.minY - gap - height)
        case .left:  base = NSPoint(x: selection.minX - gap - width, y: selection.minY)
        case .above: base = NSPoint(x: selection.maxX - width, y: selection.maxY + gap)
        }
        // Sliding along a side can clear another pin without detaching this answer from its owner.
        let start = verticalEdge ? base.y : base.x
        var offsets = [start]
        for other in others {
            offsets.append(verticalEdge ? other.minY - height : other.minX - width)
            offsets.append(verticalEdge ? other.maxY : other.maxX)
        }
        for offset in offsets {
            let x = verticalEdge ? base.x : min(selection.maxX - 1, max(offset, selection.minX - width + 1))
            let y = verticalEdge ? min(selection.maxY - 1, max(offset, selection.minY - height + 1)) : base.y
            let frame = NSRect(x: max(usable.minX, min(x, usable.maxX - width)),
                               y: max(usable.minY, min(y, usable.maxY - height)), width: width, height: height)
            func overlap(_ obstacle: NSRect) -> CGFloat {
                let r = frame.intersection(obstacle)
                return r.isNull ? 0 : r.width * r.height
            }
            let occupied = others.reduce(overlap(selection)) { $0 + overlap($1) }
            // First clear the images and answers, then retain the reading side and usable height.
            let displacement = abs(frame.minX - base.x) + abs(frame.minY - base.y)
            let sideCost: CGFloat = side == preferred ? 0 : CGFloat(side.rawValue + 1) * 8
            let score = occupied * 100 + sideCost + (fullHeight - height) * 0.04 + displacement * 0.01
            if score < bestScore { bestScore = score; best = (frame, side) }
        }
    }
    return best
}

struct FloatingQuestionState {
    var latestQuestion = ""
    var latestAnswer = ""
    var errorMessage = ""
    var showsAnswer = false
}

/// Completed lines do not change during a stream. Only the unfinished line must be parsed again.
private struct CornerMarkdown {
    private var tail = ""
    private var committedLength = 0
    private var fence: String?
    private var codeID = 0
    let bodySize: CGFloat

    init(bodySize: CGFloat = 13.5) { self.bodySize = bodySize }

    mutating func append(_ delta: String, to storage: NSTextStorage) {
        let lines = (tail + delta).components(separatedBy: "\n")
        let replacement = NSMutableAttributedString()
        let start = committedLength
        for line in lines.dropLast() {
            if let styled = Self.line(line, fence: &fence, codeID: &codeID, bodySize: bodySize) {
                replacement.append(styled)
                var style = styled.length > 0 ? styled.attributes(at: styled.length - 1, effectiveRange: nil) : Self.base(bodySize)
                if styled.length == 0, fence != nil { style[.screenAskCodeBlock] = codeID }
                replacement.append(NSAttributedString(string: "\n", attributes: style))
            }
        }
        committedLength += replacement.length
        tail = lines.last ?? ""
        var tentativeFence = fence
        var tentativeCodeID = codeID
        if let tentative = Self.line(tail, fence: &tentativeFence, codeID: &tentativeCodeID, bodySize: bodySize) {
            replacement.append(tentative)
        }
        storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start), with: replacement)
    }

    private static let list = try! NSRegularExpression(pattern: #"^(\s*)([-+*]|\d+[.)])\s+(.+)$"#)
    private static func base(_ size: CGFloat) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor]
    }

    private static func line(_ raw: String, fence: inout String?, codeID: inout Int, bodySize: CGFloat) -> NSAttributedString? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let close = fence, trimmed.hasPrefix(close) {
            fence = nil
            return nil
        }
        if fence == nil, trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
            fence = String(trimmed.prefix(while: { $0 == trimmed.first }))
            codeID += 1
            return nil
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = 4.5
        if raw.isEmpty { style.paragraphSpacing = 3.5 }
        var attributes = base(bodySize)
        attributes[.paragraphStyle] = style
        if fence != nil {
            attributes[.font] = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            attributes[.backgroundColor] = NSColor(name: nil) { appearance in
                .black.withAlphaComponent(appearance.isDarkScreenAsk ? 0.35 : 0.04)
            }
            attributes[.screenAskCodeBlock] = codeID
            style.lineBreakMode = .byClipping
            style.lineSpacing = 0
            style.minimumLineHeight = 18
            style.paragraphSpacing = 0
            return NSAttributedString(string: raw, attributes: attributes)
        }
        let result = NSMutableAttributedString()
        let ns = raw as NSString
        var body = raw
        var heading = false
        if let match = list.firstMatch(in: raw, options: [], range: NSRange(location: 0, length: ns.length)) {
            let marker = ns.substring(with: match.range(at: 2))
            style.firstLineHeadIndent = min(40, CGFloat(match.range(at: 1).length) * 4)
            style.headIndent = style.firstLineHeadIndent + (marker.count == 1 ? 14 : 22)
            style.tabStops = [NSTextTab(textAlignment: .left, location: style.headIndent)]
            let prefix = marker.count == 1 ? "•" : marker
            result.append(NSAttributedString(string: prefix + "\t", attributes: attributes))
            body = ns.substring(with: match.range(at: 3))
        } else if let firstSpace = trimmed.firstIndex(of: " "),
                  (1...6).contains(trimmed[..<firstSpace].count),
                  trimmed[..<firstSpace].allSatisfy({ $0 == "#" }) {
            heading = true
            body = String(trimmed[trimmed.index(after: firstSpace)...])
            style.lineSpacing = 3.5
            style.paragraphSpacing = 4
        }
        guard let rich = try? AttributedString(markdown: body,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            result.append(NSAttributedString(string: body, attributes: attributes))
            return result
        }
        for run in rich.runs {
            var runAttributes = attributes
            let strong = heading || run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
            let code = run.inlinePresentationIntent?.contains(.code) == true
            var font = code ? NSFont.monospacedSystemFont(ofSize: 12, weight: strong ? .semibold : .regular)
                            : NSFont.systemFont(ofSize: heading ? bodySize + 0.5 : bodySize, weight: strong ? .semibold : .regular)
            if run.inlinePresentationIntent?.contains(.emphasized) == true {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            runAttributes[.font] = font
            if let link = run.link { runAttributes[.toolTip] = link.absoluteString }
            result.append(NSAttributedString(string: String(rich[run.range].characters), attributes: runAttributes))
        }
        return result
    }
}

private extension NSAppearance {
    var isDarkScreenAsk: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

private extension NSAttributedString.Key {
    static let screenAskCodeBlock = Self("ScreenAsk.codeBlock")
}

func renderAnswerMarkdown(_ text: String, bodySize: CGFloat = 13.5) -> NSAttributedString {
    let storage = NSTextStorage()
    var markdown = CornerMarkdown(bodySize: bodySize)
    markdown.append(text, to: storage)
    return NSAttributedString(attributedString: storage)
}

final class QuestionPanel: NSPanel {
    var dismiss: (() -> Void)?
    var keyChanged: (() -> Void)?
    override func becomeKey() { super.becomeKey(); keyChanged?() }
    override func resignKey() { super.resignKey(); keyChanged?() }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { dismiss?() }
}

// Let the input method receive Return while a candidate is being composed.
private final class CornerComposer: NSTextView {
    var send: (() -> Void)?
    var dismiss: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            if (event.keyCode == 36 || event.keyCode == 76),
               event.modifierFlags.intersection([.shift, .option, .control]).isEmpty {
                send?()
                return
            }
            if event.keyCode == 53 { dismiss?(); return }
        }
        super.keyDown(with: event)
    }
}

final class CornerSurface: NSVisualEffectView {
    var onHover: ((Bool) -> Void)?
    var highlighted = false { didSet { if oldValue != highlighted { updateBorder() } } }
    var accent: NSColor? { didSet { updateBorder() } }
    private var usesHandoffAppearance = false
    private let tint = CALayer()
    private let innerRim = CAShapeLayer()
    private var tracking: NSTrackingArea?

    func applyQuestionAppearance() {
        usesHandoffAppearance = true
        material = .hudWindow
        state = .active
        blendingMode = .behindWindow
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.insertSublayer(tint, at: 0)
        innerRim.fillColor = NSColor.clear.cgColor
        innerRim.lineWidth = 1
        layer?.addSublayer(innerRim)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateBorder()
    }

    override func layout() {
        super.layout()
        guard usesHandoffAppearance else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.frame = bounds
        innerRim.frame = bounds
        innerRim.path = CGPath(roundedRect: bounds.insetBy(dx: 1.25, dy: 1.25), cornerWidth: 10.75,
                               cornerHeight: 10.75, transform: nil)
        CATransaction.commit()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateBorder() }
    @objc private func displayOptionsChanged() { updateBorder() }

    private func updateBorder() {
        guard usesHandoffAppearance else {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.borderColor = (highlighted ? (accent ?? .controlAccentColor).withAlphaComponent(0.6) : .separatorColor).cgColor
            }
            return
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.isDarkScreenAsk
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            let base = dark ? NSColor(srgbRed: 28 / 255, green: 28 / 255, blue: 32 / 255, alpha: 1) : .white
            let border = highlighted ? (accent ?? .controlAccentColor).withAlphaComponent(dark ? 0.65 : 0.55) :
                NSColor.black.withAlphaComponent(highContrast ? (dark ? 0.75 : 0.35) : (dark ? 0.55 : 0.14))
            let previous = layer?.presentation()?.borderColor ?? layer?.borderColor
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tint.backgroundColor = base.withAlphaComponent(reduceTransparency ? 1 : (dark ? 0.84 : 0.82)).cgColor
            layer?.borderWidth = highlighted ? 1.5 : 0.5
            layer?.borderColor = border.cgColor
            innerRim.strokeColor = NSColor.white.withAlphaComponent(dark ? 0.12 : 0.75).cgColor
            CATransaction.commit()
            if window?.isVisible == true, let previous {
                let transition = CABasicAnimation(keyPath: "borderColor")
                transition.fromValue = previous
                transition.duration = 0.12
                transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer?.add(transition, forKey: "pairBorder")
            }
        }
    }
}

private final class QuestionHeader: NSView {
    var onDragFinished: ((NSRect) -> Void)?

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let origin = window.frame.origin
        window.performDrag(with: event)
        if window.frame.origin != origin { onDragFinished?(window.frame) }
    }
}

private final class ReadingTextView: NSTextView {
    var reply: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let blocked: NSEvent.ModifierFlags = [.shift, .control, .option, .command]
        if event.charactersIgnoringModifiers?.lowercased() == "r", event.modifierFlags.intersection(blocked).isEmpty {
            reply?()
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class QuestionFade: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let color = effectiveAppearance.isDarkScreenAsk
            ? NSColor(srgbRed: 28 / 255, green: 28 / 255, blue: 32 / 255, alpha: 1)
            : .white
        NSGradient(starting: color.withAlphaComponent(0.92), ending: color.withAlphaComponent(0))?.draw(in: bounds, angle: 90)
    }
}

private final class QuestionStateDot: NSView {
    var color: NSColor = .controlAccentColor { didSet { needsDisplay = true } }
    var number: Int? { didSet { needsDisplay = true } }

    func setStreaming(_ streaming: Bool) {
        let pulsing = streaming && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !pulsing { layer?.removeAnimation(forKey: "streamPulse"); return }
        guard layer?.animation(forKey: "streamPulse") == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.52
        pulse.duration = 0.7
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(pulse, forKey: "streamPulse")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let size: CGFloat = number == nil ? 7 : 18
        let circle = NSRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
        color.setFill()
        NSBezierPath(ovalIn: circle).fill()
        if let number {
            let title = String(number) as NSString
            let color: NSColor = effectiveAppearance.isDarkScreenAsk ? .black : .white
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: number > 99 ? 8 : 10, weight: .semibold),
                .foregroundColor: color
            ]
            let nameSize = title.size(withAttributes: attributes)
            title.draw(at: NSPoint(x: bounds.midX - nameSize.width / 2, y: bounds.midY - nameSize.height / 2), withAttributes: attributes)
        }
    }
}

private final class QuestionChip: NSButton {
    var subtle = false { didSet { updateFill() } }
    private var tracking: NSTrackingArea?
    private var hovering = false { didSet { updateFill() } }

    func prepareAppearance() {
        wantsLayer = true
        layer?.cornerRadius = 6
        updateFill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFill()
    }

    private func updateFill() {
        let dark = effectiveAppearance.isDarkScreenAsk
        let opacity = dark ? (hovering ? 0.14 : subtle ? 0.06 : 0.08) : (hovering ? 0.09 : subtle ? 0.04 : 0.05)
        layer?.backgroundColor = (dark ? NSColor.white : .black).withAlphaComponent(opacity).cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

final class FloatingQuestionController: NSObject, NSTextViewDelegate {
    var canInteract: (() -> Bool)?
    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var onCapture: (() -> Void)?
    var onPin: (() -> Void)?
    var onMainWindow: (() -> Void)?
    var onReconnect: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onTranslate: (() -> Void)?
    var hasTranslationPanel: (() -> Bool)?
    var placementObstacles: (() -> [NSRect])?
    var onHighlight: ((Bool) -> Void)?

    var pinNumber = 0 { didSet { if oldValue != pinNumber { updateControls() } } }
    var showsPinNumber = false { didSet { if oldValue != showsPinNumber { updateControls() } } }
    var pinAccent: NSColor? {
        didSet {
            surface.accent = pinAccent
            badge.color = pinAccent ?? .controlAccentColor
        }
    }

    private(set) var panel: QuestionPanel!
    var isVisible: Bool { panel.isVisible }
    var hasPersistentAnswer: Bool { !active.latestAnswer.isEmpty || !active.errorMessage.isEmpty || !history.isEmpty }
    var hasError: Bool { !active.errorMessage.isEmpty }
    var latestQuestion: String { active.latestQuestion }
    var turnCount: Int { history.count + (active.latestAnswer.isEmpty ? 0 : 1) }

    private enum Mode { case prompt, queued, answer, followUp }
    private let surface = CornerSurface()
    private let header = QuestionHeader()
    private let headerTitle = NSTextField(labelWithString: "")
    private let badge = QuestionStateDot()
    private let promptSymbol = NSImageView()
    private let progress = NSProgressIndicator()
    private let headerDivider = NSBox()
    private let footerDivider = NSBox()
    private let composer = CornerComposer()
    private let composerScroll = NSScrollView()
    private let answer = ReadingTextView()
    private let answerScroll = NSScrollView()
    private let queuePreview = NSTextField(wrappingLabelWithString: "")
    private let placeholder = NSTextField(labelWithString: "对这张图提问…")
    private let privacy = NSTextField(labelWithString: "发送时将附上此截图")
    private let send = NSButton()
    private let more = NSButton()
    private let showMainButton = NSButton()
    private let collapseButton = NSButton()
    private let cancelButton = QuestionChip()
    private let copyButton = NSButton()
    private let followButton = NSButton()
    private let previousButton = NSButton()
    private let nextButton = NSButton()
    private let pagingLabel = NSTextField(labelWithString: "")
    private let latestButton = QuestionChip()
    private let fade = QuestionFade()
    private let chipDivider = NSBox()
    private let chips = [
        ("翻译成中文", "请按原文顺序把这张截图中可辨认的文字翻译成简体中文。"),
        ("解释重点", "请用简明的中文解释这张截图的重点。"),
        ("提取文字", "请按阅读顺序提取这张截图中可辨认的全部文字，保留换行。"),
        ("总结要点", "请用中文分点总结这张截图的主要内容。")
    ]
    private var chipButtons: [QuestionChip] = []
    private var active: FloatingQuestionState
    private var history: [FloatingQuestionState] = []
    private var selectedTurn: Int?
    private var ready = false
    private var busy = false
    private var blocked = false
    private var stopping = false
    private var queued = false
    private var queueAhead = 1
    private var wantsFollowUp = false
    private var hasImage = false
    private var hovering = false
    private var highlighted = false
    private var pinHighlighted = false
    private var statusMessage = ""
    private var markdown = CornerMarkdown()
    private var shownLength = -1
    private var shownNote: String?
    private var previousMode: Mode?
    private var previousChipsShown = false
    private var anchor = NSRect.zero
    private var visible = NSRect.zero
    private var side: QuestionSide?
    private var manualOffset: NSPoint?
    private var previousPlacement: (NSSize, CGFloat, NSRect, NSRect)?
    private let codeOverlays = MarkdownCodeOverlays()
    private var copyFeedback: DispatchWorkItem?
    private static let submittedKey = "ScreenAsk.HasSubmittedScreenshot"

    private var mode: Mode {
        if queued && active.showsAnswer { return .queued }
        if wantsFollowUp && hasPersistentAnswer { return .followUp }
        return active.showsAnswer ? .answer : .prompt
    }
    private var chipsShown: Bool { mode == .prompt && composer.string.isEmpty }
    private var displayed: FloatingQuestionState {
        selectedTurn.flatMap { history.indices.contains($0) ? history[$0] : nil } ?? active
    }

    init(state: FloatingQuestionState = .init(), history: [FloatingQuestionState] = []) {
        self.history = history
        active = state
        super.init()
        panel = QuestionPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 84),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "截图提问"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isOpaque = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.dismiss = { [weak self] in self?.dismiss() }
        panel.keyChanged = { [weak self] in self?.refreshHighlight() }
        surface.onHover = { [weak self] in
            self?.hovering = $0
            self?.refreshHighlight()
        }
        surface.applyQuestionAppearance()
        panel.contentView = surface
        badge.wantsLayer = true
        header.onDragFinished = { [weak self] frame in
            guard let self else { return }
            self.manualOffset = NSPoint(x: frame.minX - self.anchor.minX, y: frame.minY - self.anchor.minY)
        }

        configure(text: answer, scroll: answerScroll)
        configure(text: composer, scroll: composerScroll)
        composer.font = .systemFont(ofSize: 14)
        composer.isRichText = false
        composer.allowsUndo = true
        composer.delegate = self
        composer.setAccessibilityLabel("截图旁的问题输入框")
        composer.toolTip = "回车发送，Shift + 回车换行"
        composer.send = { [weak self] in self?.submit() }
        composer.dismiss = { [weak self] in self?.editorEscape() }
        answer.isEditable = false
        answer.isSelectable = true
        answer.reply = { [weak self] in self?.followUp() }
        answer.setAccessibilityLabel("截图回答")
        answerScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrollChanged),
            name: NSView.boundsDidChangeNotification, object: answerScroll.contentView)

        headerTitle.font = .systemFont(ofSize: 12, weight: .medium)
        headerTitle.textColor = .secondaryLabelColor
        headerTitle.lineBreakMode = .byTruncatingTail
        queuePreview.font = .systemFont(ofSize: 12.5)
        queuePreview.textColor = .secondaryLabelColor
        queuePreview.maximumNumberOfLines = 2
        queuePreview.lineBreakMode = .byTruncatingTail
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        promptSymbol.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)
        promptSymbol.contentTintColor = .secondaryLabelColor
        promptSymbol.imageScaling = .scaleProportionallyDown
        placeholder.font = .systemFont(ofSize: 14)
        placeholder.textColor = .placeholderTextColor
        placeholder.setAccessibilityElement(false)
        privacy.font = .systemFont(ofSize: 11)
        privacy.textColor = .secondaryLabelColor
        privacy.lineBreakMode = .byTruncatingTail
        pagingLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        pagingLabel.textColor = .secondaryLabelColor
        pagingLabel.alignment = .center
        for line in [headerDivider, footerDivider, chipDivider] {
            line.boxType = .custom
            line.borderWidth = 0
            line.fillColor = NSColor(name: nil) { appearance in
                appearance.isDarkScreenAsk ? .white.withAlphaComponent(0.10) : .black.withAlphaComponent(0.08)
            }
        }

        configure(send, label: "发送", symbol: "arrow.up.circle.fill", action: #selector(submit))
        send.contentTintColor = .controlAccentColor
        send.symbolConfiguration = .init(pointSize: 22, weight: .medium)
        configure(more, label: "更多操作", symbol: "ellipsis", action: #selector(showMenu))
        configure(showMainButton, label: "展开到主窗口", symbol: "arrow.up.left.and.arrow.down.right", action: #selector(showMain))
        configure(collapseButton, label: "收起问答", symbol: "chevron.down", action: #selector(dismiss))
        configure(cancelButton, label: "停止", action: #selector(stopAnswer))
        cancelButton.subtle = true
        cancelButton.prepareAppearance()
        configure(copyButton, label: "复制回答", symbol: "doc.on.doc", showsLabel: true, action: #selector(copyAnswer))
        configure(followButton, label: "追问", symbol: "text.bubble", showsLabel: true, action: #selector(primaryAnswerAction))
        configure(previousButton, label: "上一轮", symbol: "chevron.left", action: #selector(previousTurn))
        configure(nextButton, label: "下一轮", symbol: "chevron.right", action: #selector(nextTurn))
        configure(latestButton, label: "最新", symbol: "arrow.down", showsLabel: true, action: #selector(scrollLatest))
        latestButton.prepareAppearance()
        for (index, chip) in chips.enumerated() {
            let button = QuestionChip()
            configure(button, label: chip.0, action: #selector(submitChip(_:)))
            button.prepareAppearance()
            button.tag = index
            button.toolTip = chip.1
            chipButtons.append(button)
        }
        for view: NSView in [header, headerDivider, footerDivider, chipDivider, answerScroll, queuePreview,
                             placeholder, composerScroll, privacy, send, copyButton, followButton, previousButton,
                             nextButton, pagingLabel, fade, latestButton] + chipButtons {
            surface.addSubview(view)
        }
        for view: NSView in [badge, promptSymbol, progress, headerTitle, showMainButton, collapseButton, cancelButton] {
            header.addSubview(view)
        }
        surface.addSubview(more)
        render()
    }

    private func configure(text: NSTextView, scroll: NSScrollView) {
        text.font = .systemFont(ofSize: 13.5)
        text.textColor = .labelColor
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 0, height: 3)
        text.textContainer?.lineFragmentPadding = 0
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = text
    }

    private func configure(_ button: NSButton, label: String, symbol: String? = nil,
                           showsLabel: Bool = false, action: Selector) {
        button.bezelStyle = .inline
        button.isBordered = false
        button.refusesFirstResponder = true
        button.font = .systemFont(ofSize: 11.5, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = action
        setButton(button, label: label, symbol: symbol, showsLabel: showsLabel)
    }

    private func setButton(_ button: NSButton, label: String, symbol: String? = nil, showsLabel: Bool = false) {
        button.title = label
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        button.imagePosition = button.image == nil ? .noImage : showsLabel ? .imageLeading : .imageOnly
    }

    func show(rect: NSRect, visibleFrame: NSRect, focus shouldFocus: Bool = true) {
        hasImage = true
        anchor = rect
        visible = visibleFrame
        resize()
        if shouldFocus {
            panel.makeKeyAndOrderFront(nil)
            focus()
        } else {
            panel.orderFrontRegardless()
        }
        badge.setStreaming(busy && mode == .answer && !stopping)
    }

    func updateAnchor(rect: NSRect, visibleFrame: NSRect) {
        anchor = rect
        visible = visibleFrame
        if isVisible { resize() }
    }

    func hide() {
        previousPlacement = nil
        hovering = false
        badge.setStreaming(false)
        panel.orderOut(nil)
        refreshHighlight()
    }

    private func refreshHighlight() {
        let value = isVisible && (hovering || panel.isKeyWindow)
        surface.highlighted = value || (isVisible && pinHighlighted)
        guard highlighted != value else { return }
        highlighted = value
        onHighlight?(value)
    }

    func setPinHighlighted(_ value: Bool) {
        guard pinHighlighted != value else { return }
        pinHighlighted = value
        refreshHighlight()
    }

    private func focus() {
        guard isVisible else { return }
        if mode == .queued {
            panel.makeFirstResponder(cancelButton)
        } else {
            panel.makeFirstResponder(mode == .prompt || mode == .followUp ? composer : answer)
        }
    }

    func setState(ready: Bool, busy: Bool, message: String, blocked: Bool = false, stopping: Bool = false) {
        guard self.ready != ready || self.busy != busy || self.blocked != blocked ||
                self.stopping != stopping || statusMessage != message else { return }
        self.stopping = stopping
        self.ready = ready
        self.busy = busy
        self.blocked = blocked
        statusMessage = message
        render()
    }

    func setQueueAhead(_ count: Int) {
        let value = max(0, count)
        guard queueAhead != value else { return }
        queueAhead = value
        if queued { updateControls() }
    }

    func setQueued(_ queued: Bool) {
        guard self.queued != queued else { return }
        self.queued = queued
        render()
    }

    func beginQuestion(_ text: String, queued: Bool = false) {
        guard hasImage else { return }
        if !active.latestAnswer.isEmpty { history.append(active) }
        self.queued = queued
        if queued { queueAhead = max(1, queueAhead) }
        stopping = false
        busy = true
        wantsFollowUp = false
        selectedTurn = nil
        active = FloatingQuestionState(latestQuestion: text, showsAnswer: true)
        composer.string = ""
        UserDefaults.standard.set(true, forKey: Self.submittedKey)
        render(resetDocument: true)
        if panel.isKeyWindow { focus() }
    }

    func appendAnswer(_ text: String) {
        guard hasImage, active.showsAnswer, !active.latestQuestion.isEmpty, !text.isEmpty,
              let storage = answer.textStorage else { return }
        let reading = readingPosition()
        if active.latestAnswer.isEmpty {
            markdown = CornerMarkdown()
            storage.setAttributedString(NSAttributedString())
        }
        active.latestAnswer += text
        if selectedTurn == nil {
            markdown.append(text, to: storage)
            shownLength = (active.latestAnswer as NSString).length
            shownNote = ""
            if isVisible { resize(); restore(reading) }
        }
    }

    func finish(cancelled: Bool = false) {
        guard hasImage else { return }
        let reading = readingPosition()
        let restoresDraft = cancelled && active.latestAnswer.isEmpty
        if restoresDraft {
            let draft = active.latestQuestion
            active = history.popLast() ?? .init()
            wantsFollowUp = !active.latestAnswer.isEmpty
            active.showsAnswer = wantsFollowUp
            composer.string = draft
        }
        queued = false
        stopping = false
        busy = false
        selectedTurn = nil
        render(resetDocument: restoresDraft)
        restore(reading)
        if restoresDraft && panel.isKeyWindow { focus() }
    }

    func showError(_ text: String) {
        guard hasImage else { return }
        let reading = readingPosition()
        busy = false
        queued = false
        stopping = false
        wantsFollowUp = false
        selectedTurn = nil
        active.errorMessage = text
        active.showsAnswer = true
        render()
        restore(reading)
    }

    private func render(resetDocument: Bool = false) {
        if resetDocument { shownLength = -1 }
        if mode == .answer || mode == .followUp { updateAnswerText() }
        updateControls()
        if isVisible { resize() }
    }

    private func updateAnswerText() {
        guard let storage = answer.textStorage else { return }
        let item = displayed
        let note: String
        if !item.errorMessage.isEmpty { note = item.errorMessage }
        else if item.latestAnswer.isEmpty { note = stopping ? "正在停止…" : busy ? "正在回答…" : "未收到回答。" }
        else { note = "" }
        let length = (item.latestAnswer as NSString).length
        guard shownLength != length || shownNote != note else { return }
        let selection = answer.selectedRange()
        storage.setAttributedString(NSAttributedString())
        markdown = CornerMarkdown()
        if !item.latestAnswer.isEmpty { markdown.append(item.latestAnswer, to: storage) }
        if !note.isEmpty {
            storage.append(NSAttributedString(string: (storage.length == 0 ? "" : "\n\n") + note, attributes: [
                .font: NSFont.systemFont(ofSize: 13.5),
                .foregroundColor: item.errorMessage.isEmpty ? NSColor.secondaryLabelColor : NSColor.labelColor
            ]))
        }
        if selection.length > 0, NSMaxRange(selection) <= storage.length { answer.setSelectedRange(selection) }
        shownLength = length
        shownNote = note
    }

    private func readingPosition() -> (origin: NSPoint, follow: Bool) {
        let bounds = answerScroll.contentView.bounds
        return (bounds.origin, answer.frame.maxY - bounds.maxY <= 8 && answer.selectedRange().length == 0)
    }

    private func restore(_ reading: (origin: NSPoint, follow: Bool)) {
        guard !answerScroll.isHidden else { return }
        if let container = answer.textContainer { answer.layoutManager?.ensureLayout(for: container) }
        let clip = answerScroll.contentView
        let maxY = max(0, answer.frame.maxY - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: reading.follow ? maxY : min(maxY, reading.origin.y)))
        answerScroll.reflectScrolledClipView(clip)
        scrollChanged()
    }

    private func updateControls() {
        let current = mode
        let reading = current == .answer || current == .followUp
        let editing = current == .prompt || current == .followUp
        let offline = !ready && !statusMessage.isEmpty
        let wasSubmitted = UserDefaults.standard.bool(forKey: Self.submittedKey)
        let hasText = !composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasHistory = history.isEmpty == false && !busy
        let currentIndex = selectedTurn ?? history.count
        let question = displayed.latestQuestion

        headerTitle.stringValue = current == .queued
            ? (queueAhead == 0 ? "排队中 · 即将开始" : "排队中 · 前方还有 \(queueAhead) 个问题")
            : (question.isEmpty ? "截图回答" : question.replacingOccurrences(of: "\n", with: " "))
        headerTitle.toolTip = current == .queued ? nil : question
        headerTitle.isHidden = current == .prompt
        header.toolTip = current == .prompt ? nil : "拖动顶栏可以移动回答"
        badge.number = showsPinNumber && pinNumber > 0 ? pinNumber : nil
        badge.isHidden = current == .prompt && badge.number == nil
        badge.setStreaming(busy && current == .answer && !stopping && isVisible)
        headerTitle.setAccessibilityLabel(badge.number.map { "贴图 \($0)，\(headerTitle.stringValue)" } ?? headerTitle.stringValue)
        promptSymbol.isHidden = current != .prompt || badge.number != nil
        progress.isHidden = current != .queued
        if progress.isHidden { progress.stopAnimation(nil) } else { progress.startAnimation(nil) }
        queuePreview.stringValue = active.latestQuestion
        queuePreview.isHidden = current != .queued
        answerScroll.isHidden = !reading
        composerScroll.isHidden = !editing
        privacy.isHidden = current != .prompt || (wasSubmitted && !offline)
        if offline {
            if statusMessage.hasPrefix("等待 Codex 登录") { privacy.stringValue = "等待 Codex 登录，登录后自动连接" }
            else if statusMessage.hasPrefix("正在连接") || statusMessage.hasPrefix("正在重新连接") {
                privacy.stringValue = "正在连接 Codex…"
            } else { privacy.stringValue = "连接未就绪，点「…」重新连接" }
        } else {
            privacy.stringValue = "发送时将附上此截图"
        }
        privacy.toolTip = offline ? statusMessage : "发送时，截图会提交给当前 Codex 账号的模型。"
        placeholder.stringValue = current == .followUp ? "继续追问…" : offline ? "连接未就绪，可先输入…" : "对这张图提问…"
        composer.setAccessibilityPlaceholderValue(placeholder.stringValue)
        placeholder.isHidden = !editing || !composer.string.isEmpty
        send.isHidden = !editing
        send.isEnabled = ready && !busy && !blocked && hasText
        send.contentTintColor = send.isEnabled ? .controlAccentColor : .tertiaryLabelColor
        for chip in chipButtons {
            chip.isHidden = !chipsShown
            chip.isEnabled = ready && !busy && !blocked
        }
        chipDivider.isHidden = !chipsShown
        headerDivider.isHidden = !reading
        footerDivider.isHidden = !reading
        cancelButton.isHidden = !busy || editing
        let cancelTitle = current == .queued ? "取消等待" : stopping ? "正在停止…" : "停止"
        setButton(cancelButton, label: cancelTitle)
        cancelButton.isEnabled = !stopping
        cancelButton.contentTintColor = current == .queued ? .secondaryLabelColor : .systemRed
        showMainButton.isHidden = !reading || busy
        collapseButton.isHidden = !reading || busy
        more.isHidden = busy || current == .followUp
        copyButton.isHidden = current != .answer || displayed.latestAnswer.isEmpty
        followButton.isHidden = current != .answer || busy
        followButton.isEnabled = !blocked
        setButton(followButton, label: active.errorMessage.isEmpty ? "追问" : "重试",
                  symbol: active.errorMessage.isEmpty ? "text.bubble" : "arrow.clockwise", showsLabel: true)
        previousButton.isHidden = current != .answer || !hasHistory
        nextButton.isHidden = previousButton.isHidden
        pagingLabel.isHidden = previousButton.isHidden
        pagingLabel.stringValue = "\(currentIndex + 1)/\(history.count + 1)"
        previousButton.isEnabled = currentIndex > 0
        nextButton.isEnabled = currentIndex < history.count
        if !reading { fade.isHidden = true; latestButton.isHidden = true }
        scrollChanged()
    }

    private func resize() {
        guard visible.width > 0, visible.height > 0 else { return }
        let current = mode
        let answered = current == .answer || current == .followUp
        let width = min(answered ? (answer.string.count > 210 || answer.string.contains("\n") ? 440 : 400) : 360,
                        max(1, visible.width - 16))
        func measured(_ text: NSAttributedString, width: CGFloat, limit: CGFloat) -> CGFloat {
            let rect = text.boundingRect(with: NSSize(width: width, height: limit),
                options: [.usesLineFragmentOrigin, .usesFontLeading])
            return max(18, min(limit, ceil(rect.height) + 6))
        }
        let privacyHeight: CGFloat = privacy.isHidden ? 0 : 16
        let chipsHeight: CGFloat = chipsShown ? 32 : 0
        let promptEditor = max(48, measured(composer.attributedString(), width: max(12, width - 98), limit: 94) + 14)
        let size: NSSize
        let minimum: CGFloat
        switch current {
        case .prompt:
            minimum = (chipsShown ? 84 : 48) + privacyHeight
            size = NSSize(width: width, height: max(minimum, min(140, promptEditor + chipsHeight + privacyHeight)))
        case .queued:
            minimum = 76
            let estimated = measured(NSAttributedString(string: active.latestQuestion, attributes: [.font: queuePreview.font!]),
                                     width: max(12, width - 28), limit: 45)
            size = NSSize(width: width, height: max(minimum, min(110, 45 + estimated)))
        case .answer, .followUp:
            minimum = current == .answer ? 120 : 176
            let limit: CGFloat = current == .answer ? 340 : 400
            let footer: CGFloat = current == .answer ? 36 : 56
            let body = measured(answer.attributedString(), width: max(12, width - 29), limit: limit - 32 - footer)
            size = NSSize(width: width, height: max(minimum, min(limit, 32 + body + footer + 12)))
        }

        let frame: NSRect
        if let manualOffset {
            let usable = visible.insetBy(dx: 8, dy: 8)
            let w = min(size.width, usable.width), h = min(size.height, usable.height)
            frame = NSRect(x: min(max(anchor.minX + manualOffset.x, usable.minX), usable.maxX - w),
                           y: min(max(anchor.minY + manualOffset.y, usable.minY), usable.maxY - h), width: w, height: h)
        } else if let previousPlacement,
                  previousPlacement == (size, minimum, anchor, visible) {
            frame = panel.frame
        } else {
            let placement = questionPanelPlacement(selection: anchor, visible: visible, size: size, minimumHeight: minimum,
                                                   obstacles: placementObstacles?() ?? [], preferred: side)
            side = placement.side
            frame = placement.rect
            previousPlacement = (size, minimum, anchor, visible)
        }
        let animate = isVisible && previousMode != nil && (previousMode != current || previousChipsShown != chipsShown) && panel.frame.size != frame.size
        previousMode = current
        previousChipsShown = chipsShown
        if panel.frame != frame {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            panel.setFrame(frame, display: isVisible, animate: animate && !reduceMotion)
            if animate && reduceMotion {
                surface.alphaValue = 0.82
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    surface.animator().alphaValue = 1
                }
            }
        }
        layout(width: frame.width, height: frame.height)
    }

    private func layout(width: CGFloat, height: CGFloat) {
        let current = mode
        let controlsY: CGFloat
        switch current {
        case .prompt:
            let base: CGFloat = (privacy.isHidden ? 0 : 16) + (chipsShown ? 32 : 0)
            header.frame = NSRect(x: 0, y: base, width: width, height: height - base)
            badge.frame = NSRect(x: 11, y: max(0, header.bounds.height - 35), width: 20, height: 20)
            promptSymbol.frame = NSRect(x: 14, y: max(0, header.bounds.height - 32), width: 14, height: 14)
            controlsY = height - 36
            let moreWidth: CGFloat = chipsShown ? 0 : 25
            composerScroll.frame = NSRect(x: 41, y: base + 6, width: max(8, width - 77 - moreWidth), height: max(24, height - base - 12))
            placeholder.frame = NSRect(x: 41, y: height - 31, width: max(8, width - 77 - moreWidth), height: 18)
            send.frame = NSRect(x: width - 34 - moreWidth, y: controlsY, width: 26, height: 26)
            more.frame = NSRect(x: width - 31, y: chipsShown ? base - 27 : controlsY, width: 24, height: 26)
            privacy.frame = NSRect(x: 14, y: 4, width: max(8, width - 28), height: 13)
            chipDivider.frame = NSRect(x: 13, y: base, width: max(8, width - 26), height: 0.5)
            let available = max(88, width - 60)
            let chipWidth = min(62, floor((available - 18) / 4))
            for (index, item) in chipButtons.enumerated() {
                item.frame = NSRect(x: 13 + CGFloat(index) * (chipWidth + 6), y: base - 27, width: chipWidth, height: 22)
            }
        case .queued:
            header.frame = NSRect(x: 0, y: height - 36, width: width, height: 36)
            progress.frame = NSRect(x: 13, y: 11, width: 14, height: 14)
            badge.frame = NSRect(x: 32, y: 8, width: 19, height: 20)
            headerTitle.frame = NSRect(x: 58, y: 10, width: max(1, width - 146), height: 16)
            cancelButton.frame = NSRect(x: width - 76, y: 7, width: 64, height: 22)
            let measured = queuePreview.sizeThatFits(NSSize(width: max(1, width - 28), height: 44))
            queuePreview.frame = NSRect(x: 14, y: max(8, height - 40 - measured.height),
                                        width: max(1, width - 28), height: min(44, measured.height))
        case .answer, .followUp:
            let footerHeight: CGFloat = current == .answer ? 36 : 56
            header.frame = NSRect(x: 0, y: height - 32, width: width, height: 32)
            badge.frame = NSRect(x: 11, y: 6, width: 20, height: 20)
            headerTitle.frame = NSRect(x: 37, y: 8, width: max(1, width - (busy ? 116 : 126)), height: 16)
            cancelButton.frame = NSRect(x: width - 72, y: 5, width: 60, height: 22)
            showMainButton.frame = NSRect(x: width - 87, y: 4, width: 24, height: 24)
            collapseButton.frame = NSRect(x: width - 62, y: 4, width: 24, height: 24)
            more.frame = NSRect(x: width - 37, y: height - 28, width: 24, height: 24)
            headerDivider.frame = NSRect(x: 0, y: height - 32, width: width, height: 0.5)
            footerDivider.frame = NSRect(x: 0, y: footerHeight, width: width, height: 0.5)
            answerScroll.frame = NSRect(x: 14, y: footerHeight + 5, width: max(1, width - 28),
                                        height: max(10, height - footerHeight - 42))
            fade.frame = NSRect(x: 14, y: footerHeight + 5, width: max(1, width - 28), height: 18)
            latestButton.frame = NSRect(x: width - 77, y: footerHeight + 6, width: 60, height: 23)
            copyButton.frame = NSRect(x: 11, y: 5, width: 78, height: 26)
            followButton.frame = NSRect(x: 90, y: 5, width: 66, height: 26)
            previousButton.frame = NSRect(x: width - 90, y: 5, width: 23, height: 26)
            pagingLabel.frame = NSRect(x: width - 66, y: 10, width: 32, height: 16)
            nextButton.frame = NSRect(x: width - 35, y: 5, width: 23, height: 26)
            if current == .followUp {
                composerScroll.frame = NSRect(x: 14, y: 8, width: max(8, width - 55), height: 40)
                placeholder.frame = NSRect(x: 14, y: 26, width: max(8, width - 55), height: 18)
                send.frame = NSRect(x: width - 36, y: 15, width: 26, height: 26)
            }
            if let container = answer.textContainer { answer.layoutManager?.ensureLayout(for: container) }
        }
        updateCodeBlocks()
        scrollChanged()
    }

    func textDidChange(_ notification: Notification) {
        updateControls()
        if isVisible { resize() }
    }

    @objc private func submit() {
        let question = composer.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready, !busy, !blocked, !question.isEmpty, mode == .prompt || mode == .followUp,
              canInteract?() != false else { return }
        onSubmit?(question)
    }

    @objc private func submitChip(_ sender: NSButton) {
        guard chips.indices.contains(sender.tag), chipsShown, ready, !busy, !blocked else { return }
        composer.string = chips[sender.tag].1
        submit()
    }

    @objc private func primaryAnswerAction() {
        if active.errorMessage.isEmpty { followUp() }
        else { retry() }
    }

    @objc private func followUp() {
        guard !busy, !blocked, canInteract?() != false else { return }
        beginComposing()
    }

    func composeFollowUp() {
        guard !busy, !blocked else { return }
        beginComposing()
    }

    private func beginComposing() {
        let reading = readingPosition()
        wantsFollowUp = hasPersistentAnswer
        active.showsAnswer = wantsFollowUp
        render()
        restore(reading)
        focus()
    }

    private func editorEscape() {
        if mode == .followUp {
            wantsFollowUp = false
            active.showsAnswer = true
            render()
            focus()
        } else { dismiss() }
    }

    @objc private func retry() {
        guard !busy, !blocked, canInteract?() != false else { return }
        if !active.latestQuestion.isEmpty, composer.string.isEmpty { composer.string = active.latestQuestion }
        if !ready { onReconnect?() }
        beginComposing()
    }

    @objc private func previousTurn() {
        let index = (selectedTurn ?? history.count) - 1
        guard history.indices.contains(index) else { return }
        selectedTurn = index
        render(resetDocument: true)
        restore((.zero, false))
    }

    @objc private func nextTurn() {
        guard let selectedTurn else { return }
        let index = selectedTurn + 1
        self.selectedTurn = history.indices.contains(index) ? index : nil
        render(resetDocument: true)
        restore((.zero, false))
    }

    @objc private func scrollChanged() {
        let below = answer.frame.maxY - answerScroll.contentView.bounds.maxY > 8
        fade.isHidden = answerScroll.isHidden || !below
        latestButton.isHidden = answerScroll.isHidden || !below || selectedTurn != nil
    }

    @objc private func scrollLatest() {
        let clip = answerScroll.contentView
        let y = max(0, answer.frame.maxY - clip.bounds.height)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            clip.scroll(to: NSPoint(x: 0, y: y))
            answerScroll.reflectScrolledClipView(clip)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
            }
        }
        scrollChanged()
    }

    private func add(_ title: String, _ action: Selector?, enabled: Bool = true, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
    }

    @objc private func showMenu() {
        let menu = NSMenu(title: "更多操作")
        menu.autoenablesItems = false
        if mode == .answer { add("继续提问", #selector(followUp), enabled: !busy && !blocked, to: menu) }
        add("复制回答", #selector(copyAnswer), enabled: !displayed.latestAnswer.isEmpty, to: menu)
        if !ready { add("重新连接", #selector(reconnect), enabled: !busy && !blocked, to: menu) }
        menu.addItem(.separator())
        if onTranslate != nil {
            add(hasTranslationPanel?() == true ? "查看译文" : "翻译此图", #selector(translate), enabled: !blocked, to: menu)
        }
        add("再贴一份", #selector(pinImage), enabled: !blocked, to: menu)
        add("重新截图", #selector(capture), enabled: !blocked, to: menu)
        add(latestQuestion.isEmpty && !hasPersistentAnswer ? "打开主窗口" : "查看此图完整对话", #selector(showMain), enabled: !blocked, to: menu)
        add("收起问答", #selector(dismiss), to: menu)
        if !statusMessage.isEmpty {
            menu.addItem(.separator())
            add(statusMessage, nil, enabled: false, to: menu)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.minY - 3), in: more)
    }

    @objc private func stopAnswer() { onCancel?() }
    @objc private func reconnect() { onReconnect?() }
    @objc private func capture() { onCapture?() }
    @objc private func pinImage() { onPin?() }
    @objc private func translate() { onTranslate?() }
    @objc private func showMain() { onMainWindow?() }
    @objc private func dismiss() { hide(); onDismiss?() }
    @objc private func copyAnswer() {
        let text = displayed.latestAnswer
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copyFeedback?.cancel()
        setButton(copyButton, label: "已复制", symbol: "checkmark", showsLabel: true)
        copyButton.contentTintColor = .systemGreen
        copyButton.alphaValue = 0.65
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            copyButton.animator().alphaValue = 1
        }
        let reset = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.setButton(self.copyButton, label: "复制回答", symbol: "doc.on.doc", showsLabel: true)
            self.copyButton.contentTintColor = .secondaryLabelColor
        }
        copyFeedback = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: reset)
    }

    private func updateCodeBlocks() {
        if answerScroll.isHidden || busy { codeOverlays.removeAll() }
        else { codeOverlays.update(in: answer, scroll: answerScroll) }
    }
}

final class MarkdownCodeOverlays {
    private var overlays: [(range: NSRange, view: QuestionCodeBlock)] = []

    func update(in text: NSTextView, scroll: NSScrollView) {
        guard let storage = text.textStorage, let manager = text.layoutManager,
              let container = text.textContainer else {
            removeAll()
            return
        }
        var blocks: [(NSRange, String)] = []
        storage.enumerateAttribute(.screenAskCodeBlock, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil, range.length > 0 else { return }
            let code = (storage.string as NSString).substring(with: range)
            blocks.append((range, code.hasSuffix("\n") ? String(code.dropLast()) : code))
        }
        if blocks.count != overlays.count || zip(blocks, overlays).contains(where: {
            $0.0.0 != $0.1.range || $0.0.1 != $0.1.view.code
        }) {
            removeAll()
            for (range, code) in blocks {
                let view = QuestionCodeBlock(code: code)
                view.onVerticalScroll = { [weak scroll] in scroll?.scrollWheel(with: $0) }
                text.addSubview(view)
                overlays.append((range, view))
            }
        }
        manager.ensureLayout(for: container)
        for overlay in overlays {
            let gl = manager.glyphRange(forCharacterRange: overlay.range, actualCharacterRange: nil)
            guard gl.length > 0 else { continue }
            let start = manager.lineFragmentRect(forGlyphAt: gl.location, effectiveRange: nil)
            let end = manager.lineFragmentRect(forGlyphAt: NSMaxRange(gl) - 1, effectiveRange: nil)
            let origin = text.textContainerOrigin
            overlay.view.frame = NSRect(x: origin.x, y: start.minY + origin.y,
                                        width: max(0, scroll.contentSize.width - 2 * origin.x), height: end.maxY - start.minY)
        }
    }

    func removeAll() {
        for overlay in overlays { overlay.view.removeFromSuperview() }
        overlays.removeAll()
    }
}

private final class CodeScrollView: NSScrollView {
    var onVerticalScroll: ((NSEvent) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) || event.modifierFlags.contains(.shift) {
            super.scrollWheel(with: event)
        } else { onVerticalScroll?(event) }
    }
}

private final class QuestionCodeBlock: NSView {
    let code: String
    var onVerticalScroll: ((NSEvent) -> Void)? {
        didSet { scroll.onVerticalScroll = onVerticalScroll }
    }
    private let scroll = CodeScrollView()
    private let codeView = NSTextView()
    private let copyButton = NSButton()
    private var tracking: NSTrackingArea?
    private var copyFeedback: DispatchWorkItem?

    init(code: String) {
        self.code = code
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        updateColor()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        codeView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        codeView.textColor = .labelColor
        codeView.drawsBackground = false
        codeView.isEditable = false
        codeView.isSelectable = true
        codeView.isRichText = false
        codeView.isHorizontallyResizable = true
        codeView.isVerticallyResizable = false
        codeView.textContainer?.widthTracksTextView = false
        codeView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        codeView.textContainer?.lineFragmentPadding = 0
        codeView.textContainerInset = NSSize(width: 0, height: 0)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 18
        codeView.textStorage?.setAttributedString(NSAttributedString(string: code, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.labelColor, .paragraphStyle: style
        ]))
        codeView.setAccessibilityLabel("代码块")
        scroll.documentView = codeView
        addSubview(scroll)
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyButton.imagePosition = .imageOnly
        copyButton.isBordered = false
        copyButton.bezelStyle = .inline
        copyButton.toolTip = "复制代码"
        copyButton.setAccessibilityLabel("复制代码")
        copyButton.target = self
        copyButton.action = #selector(copyCode)
        copyButton.wantsLayer = true
        copyButton.layer?.cornerRadius = 4
        copyButton.alphaValue = 0
        addSubview(copyButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColor() }

    private func updateColor() {
        let dark = effectiveAppearance.isDarkScreenAsk
        layer?.backgroundColor = NSColor(white: dark ? 0.085 : 0.94, alpha: 1).cgColor
        copyButton.layer?.backgroundColor = NSColor(white: dark ? 0.18 : 0.97, alpha: 1).cgColor
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds.insetBy(dx: min(8, bounds.width / 4), dy: 0)
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let lineWidth = code.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(CGFloat.zero) { max($0, (String($1) as NSString).size(withAttributes: [.font: font]).width) }
        codeView.frame = NSRect(x: 0, y: 0, width: max(scroll.contentSize.width, ceil(lineWidth) + 12), height: bounds.height)
        copyButton.frame = NSRect(x: bounds.maxX - 26, y: max(0, bounds.maxY - 21), width: 23, height: min(21, bounds.height))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { copyButton.alphaValue = 1 }
    override func mouseExited(with event: NSEvent) { if copyFeedback == nil { copyButton.alphaValue = 0 } }

    @objc private func copyCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        copyButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        copyButton.contentTintColor = .systemGreen
        copyButton.toolTip = "已复制代码"
        copyFeedback?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.copyFeedback = nil
            self.copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
            self.copyButton.contentTintColor = .secondaryLabelColor
            self.copyButton.toolTip = "复制代码"
            if let window {
                self.copyButton.alphaValue = self.bounds.contains(self.convert(window.mouseLocationOutsideOfEventStream, from: nil)) ? 1 : 0
            }
        }
        copyFeedback = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: reset)
    }
}
