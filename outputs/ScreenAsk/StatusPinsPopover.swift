import AppKit

struct PinListItem: Equatable {
    let id: UUID
    let number: Int
    let image: NSImage
    let title: String
    let status: String
}

@MainActor
final class StatusPinsPopover: NSViewController {
    var onCapture: (() -> Void)?
    var onTranslate: (() -> Void)?
    var onReconnect: (() -> Void)?
    var onRetryHotKey: (() -> Void)?
    var onLanguage: ((TranslationLanguage) -> Void)?
    var onLocate: ((UUID) -> Void)?
    var onClosePin: ((UUID) -> Void)?
    var onTogglePins: (() -> Void)?
    var onCloseAll: (() -> Void)?
    var onMainWindow: (() -> Void)?
    var onHistory: (() -> Void)?
    var onQuit: (() -> Void)?

    private let connection = NSTextField(labelWithString: "连接中…")
    private let connectionDot = NSView()
    private let reconnect = NSButton()
    private let capture = NSButton()
    private let translate = NSButton()
    private let retryHotKey = NSButton()
    private let language = NSPopUpButton()
    private let rows = NSStackView()
    private let scroll = NSScrollView()
    private let togglePins = NSButton()
    private let closeAll = NSButton()
    private var listHeight: NSLayoutConstraint!
    private var previousItems: [PinListItem]?
    private var hadPins = false

    override func loadView() {
        let surface = NSVisualEffectView()
        surface.material = .popover
        surface.blendingMode = .withinWindow
        surface.state = .active
        view = surface

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .width
        root.spacing = 7
        root.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(root)
        NSLayoutConstraint.activate([
            surface.widthAnchor.constraint(equalToConstant: 280),
            root.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 12),
            root.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            root.topAnchor.constraint(equalTo: surface.topAnchor, constant: 11),
            root.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -10)
        ])

        connectionDot.wantsLayer = true
        connectionDot.layer?.cornerRadius = 3.5
        connectionDot.widthAnchor.constraint(equalToConstant: 7).isActive = true
        connectionDot.heightAnchor.constraint(equalToConstant: 7).isActive = true
        connection.font = .systemFont(ofSize: 11, weight: .medium)
        connection.lineBreakMode = .byTruncatingTail
        setup(reconnect, title: "重连", action: #selector(reconnectModel))
        setup(capture, title: "截图提问", action: #selector(startCapture))
        capture.bezelStyle = .rounded
        capture.isBordered = true
        capture.bezelColor = .controlAccentColor
        capture.setContentCompressionResistancePriority(.required, for: .horizontal)
        let header = NSStackView(views: [connectionDot, connection, reconnect, NSView(), capture])
        header.spacing = 5
        header.heightAnchor.constraint(equalToConstant: 48).isActive = true
        root.addArrangedSubview(header)

        setup(retryHotKey, title: "重新启用 F2", action: #selector(registerAgain))
        root.addArrangedSubview(retryHotKey)
        setup(translate, title: "截图翻译", action: #selector(startTranslation), symbol: "character.bubble")
        translate.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        language.addItems(withTitles: TranslationLanguage.allCases.map(\.title))
        language.controlSize = .small
        language.target = self
        language.action = #selector(changeLanguage)
        language.toolTip = "默认翻译语言"
        language.setAccessibilityLabel("默认翻译语言")
        root.addArrangedSubview(NSStackView(views: [translate, NSView(), language]))
        root.addArrangedSubview(separator())

        rows.orientation = .vertical
        rows.alignment = .width
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let document = NSView()
        document.addSubview(rows)
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            rows.widthAnchor.constraint(equalTo: document.widthAnchor),
            rows.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            rows.topAnchor.constraint(equalTo: document.topAnchor),
            rows.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        listHeight = scroll.heightAnchor.constraint(equalToConstant: 44)
        listHeight.isActive = true
        root.addArrangedSubview(scroll)
        root.addArrangedSubview(separator())

        setup(togglePins, title: "隐藏全部贴图", action: #selector(toggleVisiblePins))
        root.addArrangedSubview(commandRow(togglePins, shortcut: "⌥⌘H"))
        let open = NSButton()
        setup(open, title: "打开主窗口", action: #selector(openMain))
        root.addArrangedSubview(commandRow(open, shortcut: "⌘0"))
        let history = NSButton()
        setup(history, title: "每日记录", action: #selector(openHistory), symbol: "clock.arrow.circlepath")
        root.addArrangedSubview(commandRow(history))
        setup(closeAll, title: "关闭全部贴图", action: #selector(closePins))
        root.addArrangedSubview(commandRow(closeAll))
        let quit = NSButton()
        setup(quit, title: "退出 ScreenAsk", action: #selector(quitApp))
        root.addArrangedSubview(commandRow(quit, shortcut: "⌘Q"))
    }

    private func setup(_ button: NSButton, title: String, action: Selector, symbol: String? = nil) {
        button.title = title
        button.target = self
        button.action = action
        button.bezelStyle = .inline
        button.isBordered = false
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.setAccessibilityLabel(title)
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            button.image = image
            button.imagePosition = .imageLeading
        }
    }

    private func separator() -> NSBox {
        let separator = NSBox()
        separator.boxType = .separator
        return separator
    }

    private func commandRow(_ button: NSButton, shortcut: String? = nil) -> NSStackView {
        let row = NSStackView(views: [button, NSView()])
        row.heightAnchor.constraint(equalToConstant: 22).isActive = true
        if let shortcut {
            let key = NSTextField(labelWithString: shortcut)
            key.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            key.textColor = .secondaryLabelColor
            row.addArrangedSubview(key)
        }
        return row
    }

    func refresh(items: [PinListItem], totalCount: Int, ready: Bool, disconnected: Bool,
                 hidden: Bool, hotKeyAvailable: Bool, target: TranslationLanguage, translationMode: Bool = false) {
        _ = view
        connection.stringValue = ready ? "Codex 已连接" : disconnected ? "已断开" : "连接中…"
        connectionDot.layer?.backgroundColor = (ready ? NSColor.systemGreen : disconnected ? .systemRed : .systemYellow).cgColor
        reconnect.isHidden = !disconnected
        capture.title = hotKeyAvailable && !translationMode ? "截图提问  F2" : "截图提问"
        translate.title = hotKeyAvailable && translationMode ? "截图翻译  F2" : "截图翻译"
        capture.setAccessibilityLabel(capture.title)
        translate.setAccessibilityLabel(translate.title)
        retryHotKey.isHidden = hotKeyAvailable
        togglePins.title = hidden ? "显示全部贴图" : "隐藏全部贴图"
        togglePins.setAccessibilityLabel(togglePins.title)
        togglePins.isEnabled = totalCount > 0
        closeAll.isEnabled = totalCount > 0
        language.selectItem(withTitle: target.title)
        if items != previousItems || hadPins != (totalCount > 0) {
            let origin = scroll.contentView.bounds.origin
            previousItems = items
            hadPins = totalCount > 0
            for row in rows.arrangedSubviews {
                rows.removeArrangedSubview(row)
                row.removeFromSuperview()
            }
            if items.isEmpty {
                let empty = NSTextField(wrappingLabelWithString: totalCount == 0 ? "框选屏幕即可贴图" : "当前屏幕没有贴图")
                empty.font = .systemFont(ofSize: 12)
                empty.textColor = .secondaryLabelColor
                empty.alignment = .center
                rows.addArrangedSubview(empty)
            } else {
                for item in items {
                    let row = StatusPinRow(item: item)
                    row.onLocate = { [weak self] in self?.onLocate?(item.id) }
                    row.onClose = { [weak self] in self?.onClosePin?(item.id) }
                    rows.addArrangedSubview(row)
                }
            }
            listHeight.constant = min(220, CGFloat(max(1, items.count)) * 44)
            view.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        preferredContentSize = NSSize(width: 280, height: view.fittingSize.height)
    }

    @objc private func startCapture() { onCapture?() }
    @objc private func startTranslation() { onTranslate?() }
    @objc private func reconnectModel() { onReconnect?() }
    @objc private func registerAgain() { onRetryHotKey?() }
    @objc private func changeLanguage() {
        let options = TranslationLanguage.allCases
        if options.indices.contains(language.indexOfSelectedItem) { onLanguage?(options[language.indexOfSelectedItem]) }
    }
    @objc private func toggleVisiblePins() { onTogglePins?() }
    @objc private func closePins() { onCloseAll?() }
    @objc private func openMain() { onMainWindow?() }
    @objc private func openHistory() { onHistory?() }
    @objc private func quitApp() { onQuit?() }
}

private final class StatusPinRow: NSView {
    var onLocate: (() -> Void)?
    var onClose: (() -> Void)?
    private let locate = NSButton()
    private let close = NSButton()
    private var tracking: NSTrackingArea?

    init(item: PinListItem) {
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 44).isActive = true
        let image = NSImageView(image: item.image)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.cornerRadius = 4
        image.layer?.masksToBounds = true
        image.widthAnchor.constraint(equalToConstant: 36).isActive = true
        image.heightAnchor.constraint(equalToConstant: 26).isActive = true
        let number = NSTextField(labelWithString: String(item.number))
        number.alignment = .center
        number.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        number.textColor = PinAccent.color(for: item.number)
        number.setContentHuggingPriority(.required, for: .horizontal)
        let title = NSTextField(labelWithString: item.title)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let status = NSTextField(labelWithString: item.status)
        status.font = .systemFont(ofSize: 10)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = NSStackView(views: [title, status])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        for (button, systemName, label, action) in [
            (locate, "scope", "定位贴图 \(item.number)", #selector(locatePin)),
            (close, "xmark", "关闭贴图 \(item.number)", #selector(closePin))
        ] {
            button.image = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.target = self
            button.action = action
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.contentTintColor = .secondaryLabelColor
            button.widthAnchor.constraint(equalToConstant: 19).isActive = true
            button.alphaValue = 0.36
        }
        let row = NSStackView(views: [image, number, text, locate, close])
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            row.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self)
        addTrackingArea(next)
        tracking = next
    }
    override func mouseEntered(with event: NSEvent) { locate.alphaValue = 1; close.alphaValue = 1 }
    override func mouseExited(with event: NSEvent) { locate.alphaValue = 0.36; close.alphaValue = 0.36 }
    @objc private func locatePin() { onLocate?() }
    @objc private func closePin() { onClose?() }
}
