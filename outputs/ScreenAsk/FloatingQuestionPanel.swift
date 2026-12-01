import AppKit

/// AppKit screen coordinates have their origin at the bottom left.
func questionPanelFrame(selection: NSRect, visible: NSRect, size: NSSize, minimumHeight: CGFloat = 46) -> NSRect {
    let gap: CGFloat = 6
    let usable = visible.insetBy(dx: min(gap, visible.width / 4),
                                 dy: min(gap, visible.height / 4))
    let width = min(size.width, usable.width)
    var height = min(size.height, usable.height)
    var x = selection.maxX + gap
    var y = selection.minY
    if x + width > usable.maxX {
        // Keep the right edges aligned when placing the control under the pin.
        x = selection.maxX - width
        let spaceBelow = selection.minY - gap - usable.minY
        if spaceBelow >= min(minimumHeight, height) {
            // Keep the top of the answer where the input started and scroll if necessary.
            height = min(height, spaceBelow)
            y = selection.minY - gap - height
        } else {
            // A pin filling the display still leaves its question box reachable.
            x -= gap
            y = selection.minY + gap
        }
    }
    x = max(usable.minX, min(x, usable.maxX - width))
    y = max(usable.minY, min(y, usable.maxY - height))
    return NSRect(x: x, y: y, width: width, height: height)
}

struct FloatingQuestionState {
    var latestQuestion = ""
    var latestAnswer = ""
    var errorMessage = ""
    var showsAnswer = false
}

final class QuestionPanel: NSPanel {
    var dismiss: (() -> Void)?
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
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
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

    private(set) var panel: QuestionPanel!
    private let composer = CornerComposer()
    private let answer = NSTextView()
    private let composerScroll = NSScrollView()
    private let answerScroll = NSScrollView()
    private let placeholder = NSTextField(labelWithString: "提问…")
    private let primary = NSButton()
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

        let surface = CornerSurface()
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
        for view: NSView in [placeholder, composerScroll, answerScroll, primary, more] {
            view.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(view)
        }
        for button in [primary, more] {
            button.bezelStyle = .inline
            button.isBordered = false
            button.refusesFirstResponder = true
            button.target = self
        }
        primary.action = #selector(primaryAction)
        more.action = #selector(showMenu)
        setIcon(more, symbol: "ellipsis", label: "更多操作")
        more.contentTintColor = .secondaryLabelColor
        more.toolTip = "更多操作"
        buttonsTop = more.topAnchor.constraint(equalTo: surface.topAnchor, constant: 9)
        composerTop = composerScroll.topAnchor.constraint(equalTo: surface.topAnchor, constant: 12)
        answerBottom = answerScroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -9)
        NSLayoutConstraint.activate([
            buttonsTop, composerTop, answerBottom,
            more.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -7),
            more.widthAnchor.constraint(equalToConstant: 27),
            more.heightAnchor.constraint(equalToConstant: 27),
            primary.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -2),
            primary.centerYAnchor.constraint(equalTo: more.centerYAnchor),
            primary.widthAnchor.constraint(equalToConstant: 36),
            primary.heightAnchor.constraint(equalToConstant: 27),
            placeholder.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 13),
            placeholder.topAnchor.constraint(equalTo: composerScroll.topAnchor, constant: 2),
            composerScroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -9),
            answerScroll.topAnchor.constraint(equalTo: surface.topAnchor, constant: 12)
        ])
        for scroll in [composerScroll, answerScroll] {
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 10),
                scroll.trailingAnchor.constraint(equalTo: primary.leadingAnchor, constant: -4)
            ])
        }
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

    func hide() { panel.orderOut(nil) }

    private func focus() {
        guard isVisible else { return }
        panel.makeFirstResponder(active.showsAnswer ? answer : composer)
    }

    func setState(ready: Bool, busy: Bool, message: String, blocked: Bool = false) {
        let controlsChanged = self.ready != ready || self.busy != busy || self.blocked != blocked || statusMessage != message
        self.ready = ready
        self.busy = busy
        self.blocked = blocked
        statusMessage = message
        if controlsChanged {
            if active.showsAnswer && active.latestAnswer.isEmpty { updateAnswerText() }
            updateControls()
        }
    }

    func beginQuestion(_ text: String) {
        guard hasImage else { return }
        active = FloatingQuestionState(latestQuestion: text, showsAnswer: true)
        composer.string = ""
        busy = true
        render()
        if isVisible { resize() }
        if panel.isKeyWindow { panel.makeFirstResponder(answer) }
    }

    func appendAnswer(_ text: String) {
        guard hasImage, active.showsAnswer, !active.latestQuestion.isEmpty, !text.isEmpty else { return }
        let first = active.latestAnswer.isEmpty
        active.latestAnswer += text
        if first {
            updateAnswerText()
        } else {
            answer.textStorage?.append(NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor
            ]))
        }
        if isVisible {
            resize()
            answer.scrollToEndOfDocument(nil)
        }
    }

    func finish() {
        guard hasImage else { return }
        busy = false
        render()
        if isVisible { resize() }
    }

    func showError(_ text: String) {
        guard hasImage else { return }
        busy = false
        active.errorMessage = text
        active.showsAnswer = true
        render()
        if isVisible { resize() }
    }

    private func render() {
        composerScroll.isHidden = active.showsAnswer
        answerScroll.isHidden = !active.showsAnswer && !composingFollowUp
        placeholder.stringValue = composingFollowUp ? "追问…" : "提问…"
        composer.setAccessibilityPlaceholderValue(placeholder.stringValue)
        placeholder.isHidden = active.showsAnswer || !composer.string.isEmpty
        if !answerScroll.isHidden { updateAnswerText() }
        updateControls()
    }

    private func updateAnswerText() {
        if !active.errorMessage.isEmpty {
            answer.string = [active.latestAnswer, active.errorMessage].filter { !$0.isEmpty }.joined(separator: "\n\n")
            answer.textColor = .labelColor
        } else if active.latestAnswer.isEmpty {
            answer.string = busy ? "正在回答…" : "未收到回答。"
            answer.textColor = .secondaryLabelColor
        } else {
            answer.string = active.latestAnswer
            answer.textColor = .labelColor
        }
        answer.font = .systemFont(ofSize: 14)
    }

    private func resize() {
        guard visible.width > 0, visible.height > 0 else { return }
        let width = min(320, max(1, visible.width - 12))
        let bodyWidth = max(12, width - 94)
        // Each text area can scroll independently when the edge of the screen limits its height.
        func textHeight(_ text: String, limit: CGFloat) -> CGFloat {
            let measure = (text as NSString).boundingRect(
                with: NSSize(width: bodyWidth, height: limit),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: NSFont.systemFont(ofSize: 14)], context: nil)
            return max(24, min(limit, ceil(measure.height) + 5))
        }
        let composerHeight = composerScroll.isHidden ? 0 : textHeight(composer.string, limit: 78)
        let answerHeight = answerScroll.isHidden ? 0 : textHeight(answer.string, limit: 185)
        let gap: CGFloat = composingFollowUp ? 10 : 0
        let size = NSSize(width: width, height: composerHeight + answerHeight + gap + 22)
        let frame = questionPanelFrame(selection: anchor, visible: visible, size: size,
                                       minimumHeight: composingFollowUp ? 80 : 46)
        let footerHeight = composingFollowUp ? min(composerHeight, max(24, frame.height - 56)) : 0
        composerTop.constant = composingFollowUp ? frame.height - 9 - footerHeight : 12
        buttonsTop.constant = composingFollowUp ? composerTop.constant - 3 : 9
        answerBottom.constant = -9 - footerHeight - gap
        if panel.frame != frame { panel.setFrame(frame, display: isVisible) }
    }

    private func updateControls() {
        if !active.showsAnswer {
            setIcon(primary, symbol: "arrow.up.circle.fill", label: "发送")
            primary.contentTintColor = .controlAccentColor
            primary.isEnabled = ready && !busy && !blocked && !composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            primary.toolTip = ready ? "发送问题和截图给当前 Codex 账号的模型（回车）" : statusMessage
        } else if busy {
            setIcon(primary, symbol: "stop.circle", label: "停止回答")
            primary.contentTintColor = .secondaryLabelColor
            primary.isEnabled = true
            primary.toolTip = "停止回答"
        } else {
            primary.image = nil
            primary.imagePosition = .noImage
            primary.title = active.errorMessage.isEmpty ? "追问" : "重试"
            primary.font = .systemFont(ofSize: 12, weight: .medium)
            primary.setAccessibilityLabel(primary.title)
            primary.contentTintColor = .secondaryLabelColor
            primary.isEnabled = !blocked
            primary.toolTip = active.errorMessage.isEmpty ? "继续提问" : "重新输入或连接"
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
        if busy && active.showsAnswer { add("停止回答", #selector(stopAnswer), to: menu) }
        if !ready { add("重新连接", #selector(reconnect), enabled: !busy && !blocked, to: menu) }
        menu.addItem(.separator())
        add("再贴一份", #selector(pinImage), enabled: !blocked, to: menu)
        add("重新截图", #selector(capture), enabled: !busy && !blocked, to: menu)
        add("打开主窗口", #selector(showMain), enabled: !blocked, to: menu)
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
