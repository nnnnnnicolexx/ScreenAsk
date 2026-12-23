import AppKit

enum TranslationLanguage: String, CaseIterable {
    case simplifiedChinese, traditionalChinese, english, japanese, korean, french, german, spanish

    var title: String {
        switch self {
        case .simplifiedChinese: "简体中文"
        case .traditionalChinese: "繁體中文"
        case .english: "英语"
        case .japanese: "日语"
        case .korean: "韩语"
        case .french: "法语"
        case .german: "德语"
        case .spanish: "西班牙语"
        }
    }
}

final class FloatingTranslationController: NSObject {
    var onStart: ((TranslationLanguage) -> Void)?
    var onCancel: (() -> Void)?
    var onFollowUp: (() -> Void)?
    var onReturnToQuestion: (() -> Void)?
    var onMainWindow: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onReconnect: (() -> Void)?
    var placementObstacles: (() -> [NSRect])?
    var onHighlight: ((Bool) -> Void)?
    var pinNumber = 0 { didSet { if oldValue != pinNumber { updatePinAppearance() } } }
    var showsPinNumber = false { didSet { if oldValue != showsPinNumber { updatePinAppearance() } } }

    let panel: QuestionPanel
    var isVisible: Bool { panel.isVisible }
    var hasTranslation: Bool { !translatedText.isEmpty }
    var hasError: Bool {
        if case .failed = state { return true }
        return false
    }
    private(set) var translatedText = ""

    private enum State {
        case confirm, queued, connecting, translating, stopping, finished, cancelled, failed(String)

        var inProgress: Bool {
            switch self {
            case .queued, .connecting, .translating, .stopping: true
            default: false
            }
        }
    }

    private let surface = CornerSurface()
    private let pinLabel = NSTextField(labelWithString: "")
    private let languageButton = NSButton()
    private let body = NSTextView()
    private let scroll = NSScrollView()
    private let note = NSTextField(labelWithString: "")
    private let copy = NSButton()
    private let followUp = NSButton()
    private let action = NSButton()
    private let more = NSButton()
    private let bodyFont = NSFont.systemFont(ofSize: 14)
    private var bodyBottom: NSLayoutConstraint!
    private var state: State = .confirm
    private var language: TranslationLanguage
    private var resultLanguage: TranslationLanguage?
    private var incoming = ""
    private var connectionError: String?
    private var anchor = NSRect.zero
    private var visible = NSRect.zero
    private var side: QuestionSide?
    private var hovering = false
    private var pinHighlighted = false
    private var reportedHighlight = false

    init(language: TranslationLanguage) {
        self.language = language
        panel = QuestionPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 96),
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        super.init()
        panel.title = "截图译文"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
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

        surface.applyQuestionAppearance()
        surface.onHover = { [weak self] inside in
            self?.hovering = inside
            self?.refreshHighlight()
        }
        panel.contentView = surface

        configure(text: body, scroll: scroll)
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.alignment = .left
        note.lineBreakMode = .byTruncatingTail

        configure(languageButton, title: "", selector: #selector(showLanguages), symbol: "chevron.down")
        languageButton.imagePosition = .imageTrailing
        languageButton.toolTip = "选择译文语言"
        configure(copy, title: "复制译文", selector: #selector(copyTranslation), symbol: "doc.on.doc")
        configure(followUp, title: "追问", selector: #selector(askFollowUp), symbol: "bubble")
        configure(action, title: "", selector: #selector(performAction))
        configure(more, title: "更多操作", selector: #selector(showMenu), symbol: "ellipsis")
        if more.image != nil { more.imagePosition = .imageOnly }
        more.toolTip = "更多操作"

        pinLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        pinLabel.isHidden = true
        let header = NSStackView(views: [pinLabel, languageButton])
        header.spacing = 5
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [copy, followUp, spacer, action, more])
        footer.spacing = 6
        footer.detachesHiddenViews = true
        for view in [header, scroll, note, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(view)
        }
        bodyBottom = scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -3)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 9),
            header.topAnchor.constraint(equalTo: surface.topAnchor, constant: 6),
            header.heightAnchor.constraint(equalToConstant: 24),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            bodyBottom,
            note.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 1),
            note.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            note.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -3),
            note.heightAnchor.constraint(equalToConstant: 14),
            footer.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 8),
            footer.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -7),
            footer.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -6),
            footer.heightAnchor.constraint(equalToConstant: 25),
            more.widthAnchor.constraint(equalToConstant: 27)
        ])
        render()
    }

    private func configure(_ button: NSButton, title: String, selector: Selector, symbol: String? = nil) {
        button.title = title
        button.target = self
        button.action = selector
        button.bezelStyle = .inline
        button.isBordered = false
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.setAccessibilityLabel(title)
        button.contentTintColor = .secondaryLabelColor
        if let symbol {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
            button.imagePosition = .imageLeading
        }
    }

    private func configure(text: NSTextView, scroll: NSScrollView) {
        text.font = bodyFont
        text.textColor = .labelColor
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.textContainerInset = NSSize(width: 0, height: 2)
        text.textContainer?.lineFragmentPadding = 1
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.setAccessibilityLabel("译文")
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = text
    }

    func show(rect: NSRect, visibleFrame: NSRect) {
        anchor = rect
        visible = visibleFrame
        resize()
        panel.orderFrontRegardless()
    }

    func updateAnchor(rect: NSRect, visibleFrame: NSRect) {
        anchor = rect
        visible = visibleFrame
        if isVisible { resize() }
    }

    func hide() {
        hovering = false
        panel.orderOut(nil)
        refreshHighlight()
    }

    private func refreshHighlight() {
        let local = isVisible && (hovering || panel.isKeyWindow)
        let combined = local || (isVisible && pinHighlighted)
        if surface.highlighted != combined { surface.highlighted = combined }
        if reportedHighlight != local {
            reportedHighlight = local
            onHighlight?(local)
        }
    }

    func setPinHighlighted(_ highlighted: Bool) {
        pinHighlighted = highlighted
        refreshHighlight()
    }

    private func updatePinAppearance() {
        let color = PinAccent.color(for: pinNumber)
        surface.accent = color
        pinLabel.textColor = color
        pinLabel.stringValue = String(pinNumber)
        pinLabel.setAccessibilityLabel("贴图 \(pinNumber)")
        pinLabel.isHidden = !showsPinNumber || pinNumber == 0
    }

    func begin(language: TranslationLanguage, queued: Bool) {
        self.language = language
        incoming = ""
        state = queued ? .queued : .translating
        render()
    }

    func restore(language: TranslationLanguage, text: String) {
        self.language = language
        resultLanguage = language
        translatedText = text
        incoming = ""
        state = .finished
        render()
    }

    func setQueued(_ queued: Bool) {
        switch state {
        case .queued, .connecting, .translating:
            state = queued ? .queued : .translating
            render()
        default:
            break
        }
    }

    func setWaitingForConnection() {
        state = .connecting
        render()
    }

    func setStopping() {
        guard state.inProgress else { return }
        state = .stopping
        render()
    }

    func setConnectionError(_ error: String?) {
        connectionError = error
    }

    func append(_ text: String) {
        guard case .translating = state else { return }
        incoming += text
        if !hasTranslation { render() }
    }

    func finish(cancelled: Bool = false, error: String? = nil, finalText: String? = nil) {
        if cancelled {
            state = .cancelled
        } else if let error {
            state = .failed(error)
        } else {
            guard state.inProgress else { return }
            let result = (finalText ?? incoming).trimmingCharacters(in: .whitespacesAndNewlines)
            if result.isEmpty {
                state = .failed("这张图里没有识别到文字")
            } else {
                translatedText = result
                resultLanguage = language
                state = .finished
            }
        }
        incoming = ""
        render()
    }

    private func render() {
        let displayText = hasTranslation ? translatedText : incoming
        let status: String
        let actionTitle: String
        switch state {
        case .confirm:
            status = "所选截图将发送给翻译模型"
            actionTitle = "开始翻译"
        case .queued:
            status = hasTranslation ? "等待译成\(language.title)" : "等待翻译"
            actionTitle = "取消等待"
        case .connecting:
            status = "正在连接 Codex…"
            actionTitle = "取消等待"
        case .translating:
            status = hasTranslation ? "正在译成\(language.title)…" : "正在翻译…"
            actionTitle = "停止"
        case .stopping:
            status = "正在停止…"
            actionTitle = "停止"
        case .finished:
            status = resultLanguage == language ? "" : "重新翻译为\(language.title)"
            actionTitle = resultLanguage == language ? "" : "重新翻译"
        case .cancelled:
            status = "已取消翻译"
            actionTitle = "重试"
        case .failed(let error):
            status = error
            actionTitle = "重试"
        }

        let previous = scroll.contentView.bounds
        let wasAtEnd = body.frame.height - previous.maxY <= 3
        let text = displayText.isEmpty ? status : displayText
        if body.string != text { body.string = text }
        body.textColor = .labelColor
        body.setAccessibilityLabel(displayText.isEmpty ? "翻译状态" : "译文")
        note.stringValue = status
        note.toolTip = status
        note.isHidden = displayText.isEmpty || status.isEmpty
        bodyBottom.constant = note.isHidden ? -3 : -20
        let displayedLanguage = resultLanguage ?? language
        languageButton.title = "译文 · \(displayedLanguage.title)"
        languageButton.setAccessibilityLabel("译文语言，\(displayedLanguage.title)")
        languageButton.isEnabled = !state.inProgress
        copy.isHidden = !hasTranslation
        followUp.isHidden = !hasTranslation
        followUp.isEnabled = !state.inProgress
        action.title = actionTitle
        action.setAccessibilityLabel(actionTitle)
        action.isHidden = actionTitle.isEmpty
        if case .stopping = state {
            action.isEnabled = false
        } else {
            action.isEnabled = true
        }
        action.contentTintColor = state.inProgress ? .secondaryLabelColor : .labelColor
        if note.isHidden && displayText.isEmpty { body.toolTip = status } else { body.toolTip = nil }
        guard isVisible else { return }
        resize()
        surface.layoutSubtreeIfNeeded()
        if let container = body.textContainer { body.layoutManager?.ensureLayout(for: container) }
        let clip = scroll.contentView
        let maxY = max(0, body.frame.height - clip.bounds.height)
        let followStream = !hasTranslation && !incoming.isEmpty && wasAtEnd
        clip.scroll(to: NSPoint(x: 0, y: followStream ? maxY : min(maxY, previous.minY)))
        scroll.reflectScrolledClipView(clip)
    }

    private func resize() {
        guard visible.width > 12, visible.height > 12 else { return }
        let width = min(330, visible.width - 12)
        let bounds = (body.string as NSString).boundingRect(
            with: NSSize(width: max(20, width - 31), height: 236),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: bodyFont])
        let bodyHeight = max(24, min(236, ceil(bounds.height) + 6))
        let chrome: CGFloat = 66 + (note.isHidden ? 0 : 17)
        let placement = questionPanelPlacement(selection: anchor, visible: visible,
            size: NSSize(width: width, height: bodyHeight + chrome), minimumHeight: chrome + 24,
            obstacles: placementObstacles?() ?? [], preferred: side)
        side = placement.side
        if panel.frame != placement.rect { panel.setFrame(placement.rect, display: isVisible) }
    }

    @objc private func showLanguages() {
        let menu = NSMenu(title: "译文语言")
        for option in TranslationLanguage.allCases {
            let item = menu.addItem(withTitle: option.title, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = option == language ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: languageButton)
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard !state.inProgress, let raw = sender.representedObject as? String,
              let option = TranslationLanguage(rawValue: raw) else { return }
        language = option
        if hasTranslation { state = .finished }
        render()
    }

    @objc private func performAction() {
        if state.inProgress { onCancel?() }
        else { onStart?(language) }
    }

    @objc private func copyTranslation() {
        guard hasTranslation else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(translatedText, forType: .string)
    }

    @objc private func askFollowUp() { onFollowUp?() }
    @objc private func returnToQuestion() { onReturnToQuestion?() }
    @objc private func showMain() { onMainWindow?() }
    @objc private func reconnect() { onReconnect?() }
    @objc private func dismiss() { hide(); onDismiss?() }

    @objc private func showMenu() {
        let menu = NSMenu(title: "译文操作")
        func add(_ title: String, _ selector: Selector) {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.target = self
        }
        add("返回提问", #selector(returnToQuestion))
        add("查看此图完整对话", #selector(showMain))
        if connectionError != nil, onReconnect != nil { add("重新连接", #selector(reconnect)) }
        menu.addItem(.separator())
        add("收起译文", #selector(dismiss))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: more)
    }
}
