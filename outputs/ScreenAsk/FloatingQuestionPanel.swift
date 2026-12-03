import AppKit

enum QuestionSide: Int, CaseIterable {
    case right, below, left, above
}

/// Compare positions along each side of the owning pin, in AppKit screen coordinates.
/// Only the new or changing panel moves. Other pins and their answers are obstacles.
func questionPanelPlacement(selection: NSRect, visible: NSRect, size: NSSize,
                            minimumHeight: CGFloat = 46, obstacles: [NSRect] = [],
                            preferred: QuestionSide? = nil) -> (rect: NSRect, side: QuestionSide) {
    let gap: CGFloat = 6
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

    mutating func append(_ delta: String, to storage: NSTextStorage) {
        let lines = (tail + delta).components(separatedBy: "\n")
        let replacement = NSMutableAttributedString()
        let start = committedLength
        for line in lines.dropLast() {
            if let styled = Self.line(line, fence: &fence) {
                replacement.append(styled)
                let style = styled.length > 0 ? styled.attributes(at: styled.length - 1, effectiveRange: nil) : Self.base
                replacement.append(NSAttributedString(string: "\n", attributes: style))
            }
        }
        committedLength += replacement.length
        tail = lines.last ?? ""
        var tentativeFence = fence
        if let tentative = Self.line(tail, fence: &tentativeFence) { replacement.append(tentative) }
        storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start), with: replacement)
    }

    private static let list = try! NSRegularExpression(pattern: #"^(\s*)([-+*]|\d+[.)])\s+(.+)$"#)
    private static let base: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor
    ]

    private static func line(_ raw: String, fence: inout String?) -> NSAttributedString? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let close = fence, trimmed.hasPrefix(close) {
            fence = nil
            return nil
        }
        if fence == nil, trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
            fence = String(trimmed.prefix(while: { $0 == trimmed.first }))
            return nil
        }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        var attributes = base
        attributes[.paragraphStyle] = style
        if fence != nil {
            attributes[.font] = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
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
            style.paragraphSpacing = 3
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
                            : NSFont.systemFont(ofSize: heading ? 15 : 14, weight: strong ? .semibold : .regular)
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

private final class CornerSurface: NSVisualEffectView {
    var onHover: ((Bool) -> Void)?
    var highlighted = false { didSet { updateBorder() } }
    private var tracking: NSTrackingArea?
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
    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = (highlighted ? NSColor.controlAccentColor.withAlphaComponent(0.6) : .separatorColor).cgColor
        }
    }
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
    var placementObstacles: (() -> [NSRect])?
    var onHighlight: ((Bool) -> Void)?

    private(set) var panel: QuestionPanel!
    private let composer = CornerComposer()
    private let answer = NSTextView()
    private let composerScroll = NSScrollView()
    private let answerScroll = NSScrollView()
    private let placeholder = NSTextField(labelWithString: "提问…")
    private let primary = NSButton()
    private let copy = NSButton()
    private let privacy = NSTextField(labelWithString: "发送时会附上这张截图")
    private let surface = CornerSurface()
    private static let submittedKey = "ScreenAsk.HasSubmittedScreenshot"
    private var answerTrailing: NSLayoutConstraint!
    private var composerBottom: NSLayoutConstraint!
    private var hovering = false
    private var highlighted = false
    private var queued = false
    private var markdown = CornerMarkdown()
    private var shownLength = -1
    private var shownNote: String?
    private var side: QuestionSide?
    private var previousSize: NSSize?
    private var previousMinimum: CGFloat?
    private var previousAnchor: NSRect?
    private var previousVisible: NSRect?
    private let more = NSButton()
    private var composerTop: NSLayoutConstraint!
    private var answerBottom: NSLayoutConstraint!
    private var buttonsTop: NSLayoutConstraint!
    private var active: FloatingQuestionState
    private var ready = false
    private var busy = false
    private var blocked = false
    private var statusMessage = ""
    private var anchor = NSRect.zero
    private var visible = NSRect.zero
    private var hasImage = false
    var isVisible: Bool { panel.isVisible }
    var hasPersistentAnswer: Bool { !active.latestAnswer.isEmpty || !active.errorMessage.isEmpty }
    private var composingFollowUp: Bool { !active.showsAnswer && hasPersistentAnswer }
    private var stopping = false

    init(state: FloatingQuestionState = .init()) {
        active = state
        super.init()
        panel = QuestionPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 46),
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.title = "截图提问"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.dismiss = { [weak self] in self?.dismiss() }

        panel.keyChanged = { [weak self] in self?.refreshHighlight() }
        surface.onHover = { [weak self] inside in
            self?.hovering = inside
            self?.refreshHighlight()
        }
        surface.material = .popover
        surface.state = .active
        surface.blendingMode = .behindWindow
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 11
        surface.layer?.masksToBounds = true
        surface.layer?.borderWidth = 0.65
        surface.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.contentView = surface

        configure(text: composer, scroll: composerScroll)
        configure(text: answer, scroll: answerScroll)
        composer.isRichText = false
        composer.allowsUndo = false
        composer.delegate = self
        composer.setAccessibilityLabel("截图旁的问题输入框")
        composer.setAccessibilityPlaceholderValue("提问…")
        composer.toolTip = "回车发送，Shift + 回车换行。发送时，截图会提交给当前 Codex 账号的模型。"
        composer.setAccessibilityHelp(composer.toolTip)
        composer.send = { [weak self] in self?.submit() }
        composer.dismiss = { [weak self] in self?.dismiss() }
        answer.isEditable = false
        answer.isSelectable = true
        answer.setAccessibilityLabel("截图回答")
        placeholder.font = .systemFont(ofSize: 14)
        placeholder.textColor = .placeholderTextColor
        placeholder.setAccessibilityElement(false)
        // Draw the hint behind the transparent editor so a click lands in the editor.
        privacy.font = .systemFont(ofSize: 11)
        privacy.textColor = .secondaryLabelColor
        for view: NSView in [placeholder, privacy, composerScroll, answerScroll, primary, more, copy] {
            view.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(view)
        }
        for button in [primary, more, copy] {
            button.bezelStyle = .inline
            button.isBordered = false
            button.refusesFirstResponder = true
            button.target = self
        }
        copy.action = #selector(copyAnswer)
        setIcon(copy, symbol: "doc.on.doc", label: "复制回答")
        copy.contentTintColor = .secondaryLabelColor
        copy.toolTip = "复制回答"
        primary.action = #selector(primaryAction)
        more.action = #selector(showMenu)
        setIcon(more, symbol: "ellipsis", label: "更多操作")
        more.contentTintColor = .secondaryLabelColor
        more.toolTip = "更多操作"
        buttonsTop = more.topAnchor.constraint(equalTo: surface.topAnchor, constant: 9)
        composerTop = composerScroll.topAnchor.constraint(equalTo: surface.topAnchor, constant: 12)
        answerBottom = answerScroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -9)
        answerTrailing = answerScroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -80)
        composerBottom = composerScroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -9)
        NSLayoutConstraint.activate([
            buttonsTop, composerTop, answerBottom, answerTrailing, composerBottom,
            privacy.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 13),
            privacy.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -6),
            copy.trailingAnchor.constraint(equalTo: primary.leadingAnchor, constant: -1),
            copy.widthAnchor.constraint(equalToConstant: 25),
            copy.heightAnchor.constraint(equalToConstant: 27),
            copy.centerYAnchor.constraint(equalTo: more.centerYAnchor),
            more.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -7),
            more.widthAnchor.constraint(equalToConstant: 27),
            more.heightAnchor.constraint(equalToConstant: 27),
            primary.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -2),
            primary.centerYAnchor.constraint(equalTo: more.centerYAnchor),
            primary.widthAnchor.constraint(equalToConstant: 36),
            primary.heightAnchor.constraint(equalToConstant: 27),
            placeholder.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 13),
            placeholder.topAnchor.constraint(equalTo: composerScroll.topAnchor, constant: 2),
            composerScroll.trailingAnchor.constraint(equalTo: primary.leadingAnchor, constant: -4),
            composerScroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 10),
            answerScroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 10),
            answerScroll.topAnchor.constraint(equalTo: surface.topAnchor, constant: 12)
        ])
        render()
    }

    private func configure(text: NSTextView, scroll: NSScrollView) {
        text.font = .systemFont(ofSize: 14)
        text.textColor = .labelColor
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 2, height: 1)
        text.textContainer?.lineFragmentPadding = 1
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

    private func setIcon(_ button: NSButton, symbol: String, label: String) {
        button.title = label
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = button.image == nil ? .noImage : .imageOnly
        button.setAccessibilityLabel(label)
    }

    func show(rect: NSRect, visibleFrame: NSRect) {
        hasImage = true
        anchor = rect
        visible = visibleFrame
        resize()
        panel.makeKeyAndOrderFront(nil)
        focus()
    }

    func updateAnchor(rect: NSRect, visibleFrame: NSRect) {
        anchor = rect
        visible = visibleFrame
        if isVisible { resize() }
    }

    func hide() {
        previousSize = nil
        hovering = false
        panel.orderOut(nil)
        refreshHighlight()
    }

    private func refreshHighlight() {
        let value = isVisible && (hovering || panel.isKeyWindow)
        if highlighted != value {
            highlighted = value
            surface.highlighted = value
            onHighlight?(value)
        }
        copy.isHidden = !value || !active.showsAnswer || active.latestAnswer.isEmpty
    }

    private func focus() {
        guard isVisible else { return }
        panel.makeFirstResponder(active.showsAnswer ? answer : composer)
    }

    func setState(ready: Bool, busy: Bool, message: String, blocked: Bool = false, stopping: Bool = false) {
        let controlsChanged = self.ready != ready || self.busy != busy || self.blocked != blocked ||
            self.stopping != stopping || statusMessage != message
        self.stopping = stopping
        self.ready = ready
        self.busy = busy
        self.blocked = blocked
        statusMessage = message
        if controlsChanged {
            if active.showsAnswer && active.latestAnswer.isEmpty { updateAnswerText() }
            let hadHint = !privacy.isHidden
            updateControls()
            if hadHint == privacy.isHidden && isVisible { resize() }
        }
    }

    func setQueued(_ queued: Bool) {
        guard self.queued != queued else { return }
        self.queued = queued
        if active.showsAnswer { updateAnswerText() }
        updateControls()
    }

    func beginQuestion(_ text: String, queued: Bool = false) {
        guard hasImage else { return }
        self.queued = queued
        stopping = false
        UserDefaults.standard.set(true, forKey: Self.submittedKey)
        active = FloatingQuestionState(latestQuestion: text, showsAnswer: true)
        composer.string = ""
        busy = true
        render()
        if isVisible { resize() }
        if panel.isKeyWindow { panel.makeFirstResponder(answer) }
    }

    func appendAnswer(_ text: String) {
        guard hasImage, active.showsAnswer, !active.latestQuestion.isEmpty, !text.isEmpty else { return }
        guard let storage = answer.textStorage else { return }
        let reading = readingPosition()
        if active.latestAnswer.isEmpty {
            markdown = CornerMarkdown()
            storage.setAttributedString(NSAttributedString())
        }
        active.latestAnswer += text
        markdown.append(text, to: storage)
        shownLength = (active.latestAnswer as NSString).length
        shownNote = ""
        refreshHighlight()
        if isVisible { resize(); restore(reading) }
    }

    func finish(cancelled: Bool = false) {
        guard hasImage else { return }
        let restoredDraft = cancelled && active.latestAnswer.isEmpty
        if restoredDraft {
            composer.string = active.latestQuestion
            active.showsAnswer = false
        }
        let reading = readingPosition()
        queued = false
        stopping = false
        busy = false
        render()
        if isVisible {
            resize()
            restore(reading)
            if restoredDraft && panel.isKeyWindow { focus() }
        }
    }

    func showError(_ text: String) {
        guard hasImage else { return }
        let reading = readingPosition()
        busy = false
        queued = false
        stopping = false
        active.errorMessage = text
        active.showsAnswer = true
        render()
        if isVisible { resize(); restore(reading) }
    }

    private func render() {
        composerScroll.isHidden = active.showsAnswer
        answerScroll.isHidden = !active.showsAnswer && !composingFollowUp
        if !answerScroll.isHidden { updateAnswerText() }
        updateControls()
    }

    private func updateAnswerText() {
        guard let storage = answer.textStorage else { return }
        let note: String
        if !active.errorMessage.isEmpty { note = active.errorMessage }
        else if active.latestAnswer.isEmpty { note = queued ? "等待上一条回答…" : stopping ? "正在停止…" : busy ? "正在回答…" : "未收到回答。" }
        else { note = "" }
        let count = (active.latestAnswer as NSString).length
        guard shownLength != count || shownNote != note else { return }
        let selection = answer.selectedRange()
        storage.setAttributedString(NSAttributedString())
        markdown = CornerMarkdown()
        if !active.latestAnswer.isEmpty { markdown.append(active.latestAnswer, to: storage) }
        if !note.isEmpty {
            let separator = storage.length == 0 ? "" : "\n\n"
            storage.append(NSAttributedString(string: separator + note, attributes: [
                .font: NSFont.systemFont(ofSize: 14),
                .foregroundColor: active.errorMessage.isEmpty ? NSColor.secondaryLabelColor : NSColor.labelColor
            ]))
        }
        if selection.length > 0, NSMaxRange(selection) <= storage.length { answer.setSelectedRange(selection) }
        shownLength = (active.latestAnswer as NSString).length
        shownNote = note
    }

    // The clip view is flipped by its NSTextView. Keep its document coordinate when someone reads up.
    private func readingPosition() -> (origin: NSPoint, follow: Bool) {
        let bounds = answerScroll.contentView.bounds
        let bottom = answer.frame.maxY - bounds.maxY
        return (bounds.origin, bottom <= 8 && answer.selectedRange().length == 0)
    }

    private func restore(_ reading: (origin: NSPoint, follow: Bool)) {
        guard !answerScroll.isHidden else { return }
        surface.layoutSubtreeIfNeeded()
        if let container = answer.textContainer { answer.layoutManager?.ensureLayout(for: container) }
        let clip = answerScroll.contentView
        let maxY = max(0, answer.frame.maxY - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: reading.follow ? maxY : min(maxY, reading.origin.y)))
        answerScroll.reflectScrolledClipView(clip)
    }

    private func resize() {
        guard visible.width > 0, visible.height > 0 else { return }
        // Full-width text and a separate action row give longer answers enough space to read.
        let answerText = answer.attributedString()
        let long = !answerScroll.isHidden && (answerText.length > 140 || (answer.string.prefix(140).filter { $0 == "\n" }.count >= 3))
        let width = min(long ? 400 : 320, max(1, visible.width - 12))
        let hasCopy = active.showsAnswer && !active.latestAnswer.isEmpty
        let footer = long && !composingFollowUp
        answerTrailing.constant = (long || composingFollowUp) ? -11 : (hasCopy ? -100 : -75)
        let widthForAnswer = max(12, width + answerTrailing.constant - 19)
        let widthForEditor = max(12, width - 94)
        func height(_ attributed: NSAttributedString, width: CGFloat, limit: CGFloat) -> CGFloat {
            let rect = attributed.boundingRect(with: NSSize(width: width, height: limit),
                                                options: [.usesLineFragmentOrigin, .usesFontLeading])
            return max(24, min(limit, ceil(rect.height) + 5))
        }
        let composerHeight = composerScroll.isHidden ? 0 : height(composer.attributedString(), width: widthForEditor, limit: 78)
        let answerHeight = answerScroll.isHidden ? 0 : height(answerText, width: widthForAnswer, limit: long ? 248 : 150)
        let disclosure: CGFloat = privacy.isHidden ? 0 : 17
        let gap: CGFloat = composingFollowUp ? 10 : 0
        let controlsHeight: CGFloat = footer ? 28 : 0
        let size = NSSize(width: width, height: composerHeight + answerHeight + gap + 22 + controlsHeight + disclosure)
        let minimum: CGFloat = composingFollowUp ? 80 : (footer ? 74 : 46) + disclosure
        let frame: NSRect
        if previousSize == size, previousMinimum == minimum, previousAnchor == anchor, previousVisible == visible {
            frame = panel.frame
        } else {
            let placement = questionPanelPlacement(selection: anchor, visible: visible, size: size, minimumHeight: minimum,
                                                  obstacles: placementObstacles?() ?? [], preferred: side)
            side = placement.side
            frame = placement.rect
            previousSize = size
            previousMinimum = minimum
            previousAnchor = anchor
            previousVisible = visible
        }
        let editorFooter = composingFollowUp ? min(composerHeight, max(24, frame.height - 56)) : 0
        composerTop.constant = composingFollowUp ? frame.height - 9 - editorFooter : 12
        composerBottom.constant = -9 - disclosure
        buttonsTop.constant = composingFollowUp ? composerTop.constant - 3 : footer ? frame.height - 33 : 9
        answerBottom.constant = -9 - editorFooter - controlsHeight - gap
        if panel.frame != frame { panel.setFrame(frame, display: isVisible) }
    }

    private func updateControls() {
        let offline = !ready && !statusMessage.isEmpty
        let hasSubmitted = UserDefaults.standard.bool(forKey: Self.submittedKey)
        privacy.isHidden = active.showsAnswer || composingFollowUp || (hasSubmitted && !offline)
        privacy.stringValue = offline ? (statusMessage.hasPrefix("正在连接") ? "正在连接 Codex…" : "连接未就绪，点「…」重新连接") : "发送时会附上这张截图"
        privacy.toolTip = offline ? statusMessage : "发送时，截图会提交给当前 Codex 账号的模型。"
        placeholder.stringValue = !ready ? "连接未就绪，可先输入…" : composingFollowUp ? "追问…" : "提问…"
        composer.setAccessibilityPlaceholderValue(placeholder.stringValue)
        placeholder.isHidden = active.showsAnswer || !composer.string.isEmpty
        refreshHighlight()
        if !active.showsAnswer {
            setIcon(primary, symbol: "arrow.up.circle.fill", label: "发送")
            primary.contentTintColor = .controlAccentColor
            primary.isEnabled = ready && !busy && !blocked && !composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            primary.toolTip = ready ? "发送问题和截图给当前 Codex 账号的模型（回车）" : statusMessage
        } else if busy {
            let action = queued ? "取消等待" : stopping ? "正在停止…" : "停止回答"
            setIcon(primary, symbol: "stop.circle", label: action)
            primary.contentTintColor = .secondaryLabelColor
            primary.isEnabled = !stopping
            primary.toolTip = action
        } else {
            primary.image = nil
            primary.imagePosition = .noImage
            primary.title = active.errorMessage.isEmpty ? "追问" : "重试"
            primary.font = .systemFont(ofSize: 12, weight: .medium)
            primary.setAccessibilityLabel(primary.title)
            primary.contentTintColor = .secondaryLabelColor
            primary.isEnabled = !blocked
            primary.toolTip = active.errorMessage.isEmpty ? "继续提问" : "编辑原问题并重试"
        }
    }

    func textDidChange(_ notification: Notification) {
        placeholder.isHidden = active.showsAnswer || !composer.string.isEmpty
        updateControls()
        if isVisible { resize() }
    }

    @objc private func primaryAction() {
        if !active.showsAnswer { submit() }
        else if busy { onCancel?() }
        else if !active.errorMessage.isEmpty { retry() }
        else { followUp() }
    }

    private func submit() {
        let question = composer.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready, !busy, !blocked, !active.showsAnswer, !question.isEmpty,
              canInteract?() != false else { return }
        onSubmit?(question)
    }

    @objc private func followUp() {
        guard !busy, !blocked, canInteract?() != false else { return }
        beginComposing()
    }

    private func beginComposing() {
        active.showsAnswer = false
        render()
        resize()
        focus()
    }

    @objc private func retry() {
        guard !busy, !blocked, canInteract?() != false else { return }
        if !active.latestQuestion.isEmpty, composer.string.isEmpty {
            composer.string = active.latestQuestion
        }
        if !ready { onReconnect?() }
        beginComposing()
    }

    @objc private func showAnswer() {
        guard !active.latestAnswer.isEmpty || !active.errorMessage.isEmpty else { return }
        active.showsAnswer = true
        render()
        resize()
        focus()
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
        if active.showsAnswer {
            add("继续提问", #selector(followUp), enabled: !busy && !blocked, to: menu)
        } else if composingFollowUp {
            add("收起追问输入框", #selector(showAnswer), to: menu)
        }
        add("复制回答", #selector(copyAnswer), enabled: !active.latestAnswer.isEmpty, to: menu)
        if busy && active.showsAnswer { add(queued ? "取消等待" : "停止回答", #selector(stopAnswer), enabled: !stopping, to: menu) }
        if !ready { add("重新连接", #selector(reconnect), enabled: !busy && !blocked, to: menu) }
        menu.addItem(.separator())
        add("再贴一份", #selector(pinImage), enabled: !blocked, to: menu)
        add("重新截图", #selector(capture), enabled: !blocked, to: menu)
        add(active.latestQuestion.isEmpty && !hasPersistentAnswer ? "打开主窗口" : "查看此图完整对话", #selector(showMain), enabled: !blocked, to: menu)
        add("收起问答", #selector(dismiss), to: menu)
        menu.addItem(.separator())
        if !statusMessage.isEmpty { add(statusMessage, nil, enabled: false, to: menu) }
        add("发送时，截图会提交给当前 Codex 账号的模型。", nil, enabled: false, to: menu)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.minY - 3), in: more)
    }

    @objc private func stopAnswer() { onCancel?() }
    @objc private func reconnect() { onReconnect?() }
    @objc private func capture() { onCapture?() }
    @objc private func pinImage() { onPin?() }
    @objc private func showMain() { onMainWindow?() }
    @objc private func dismiss() { hide(); onDismiss?() }
    @objc private func copyAnswer() {
        guard !active.latestAnswer.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(active.latestAnswer, forType: .string)
    }
}
