import AppKit

@MainActor
extension AppDelegate {
    func buildWorkbench() {
        let workbenchWindow = WorkbenchWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        workbenchWindow.title = "ScreenAsk"
        workbenchWindow.minSize = NSSize(width: 800, height: 580)
        workbenchWindow.isRestorable = false
        workbenchWindow.toolbarStyle = .unified
        workbenchWindow.titlebarAppearsTransparent = false
        workbenchWindow.delegate = self
        workbenchWindow.onPasteImage = { [weak self] in self?.pasteImage() }
        window = workbenchWindow

        let view = WorkbenchView(app: self)
        workbench = view
        workbenchWindow.contentView = view
        workbenchWindow.toolbar = view.makeToolbar()
        workbenchWindow.setFrame(NSRect(origin: workbenchWindow.frame.origin, size: NSSize(width: 980, height: 680)), display: false)
        view.setPosition(220, ofDividerAt: 0)
        workbenchWindow.center()
        showWelcome()
        updateControls()
    }
}

private final class WorkbenchWindow: NSWindow {
    var onPasteImage: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "v" else { return super.performKeyEquivalent(with: event) }
        let pasteboard = NSPasteboard.general
        if let editor = firstResponder as? NSTextView, editor.isEditable, pasteboard.types?.contains(.string) == true {
            return super.performKeyEquivalent(with: event)
        }
        guard pasteboard.canReadObject(forClasses: [NSImage.self], options: nil),
              let onPasteImage else { return super.performKeyEquivalent(with: event) }
        onPasteImage()
        return true
    }
}

final class WorkbenchView: NSSplitView, NSSplitViewDelegate, NSTableViewDataSource, NSTableViewDelegate, NSToolbarDelegate {
    private static let captureItem = NSToolbarItem.Identifier("ScreenAsk.Capture")
    private static let pinItem = NSToolbarItem.Identifier("ScreenAsk.Pin")
    private weak var app: AppDelegate?
    private let sidebar = NSVisualEffectView()
    private let workspace = WorkbenchCanvas()
    private let pinTitle = NSTextField(labelWithString: "当前贴图 (0)")
    private let emptyPins = NSTextField(wrappingLabelWithString: "框选后的贴图会显示在这里。")
    private let table = NSTableView()
    private var items: [PinListItem] = []
    private var refreshingSelection = false
    private let captureButton = NSButton()
    private let pinButton = NSButton()
    private let thumbnail = NSImageView()
    private let previewSection = NSView()
    private let previewButton = NSButton()
    private let magnifyButton = NSButton()
    private let previewPinButton = NSButton()
    private var previewHeight: NSLayoutConstraint!
    private var expanded = false
    private var imagePopover: NSPopover?
    private var inputHeight: NSLayoutConstraint!
    private let editorPlaceholder = NSTextField(labelWithString: "继续追问… (⌘↵ 发送)")
    private let connection = NSTextField(labelWithString: "连接中…")
    private let connectionDot = NSView()
    private let codeOverlays = MarkdownCodeOverlays()

    init(app: AppDelegate) {
        self.app = app
        super.init(frame: NSRect(x: 0, y: 0, width: 980, height: 680))
        isVertical = true
        dividerStyle = .thin
        delegate = self
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow
        sidebar.state = .followsWindowActiveState
        sidebar.frame = NSRect(x: 0, y: 0, width: 220, height: bounds.height)
        workspace.frame = NSRect(x: 220 + dividerThickness, y: 0,
                                 width: bounds.width - 220 - dividerThickness, height: bounds.height)
        addArrangedSubview(sidebar)
        addArrangedSubview(workspace)
        setHoldingPriority(.required, forSubviewAt: 0)

        configureToolbar(app)
        buildSidebar(app)
        buildWorkspace(app)
    }

    required init?(coder: NSCoder) { fatalError() }

    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat { 220 }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        let width = min(bounds.width, 220)
        sidebar.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        let x = width + dividerThickness
        workspace.frame = NSRect(x: x, y: 0, width: max(0, bounds.width - x), height: bounds.height)
    }

    private func configureToolbar(_ app: AppDelegate) {
        configure(captureButton, title: "截图  F2", target: app, action: #selector(AppDelegate.startCapture))
        captureButton.bezelColor = .controlAccentColor
        configure(pinButton, title: "置顶当前", target: app, action: #selector(AppDelegate.pinSelectedImage))
        pinButton.isEnabled = false
    }

    func makeToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: "ScreenAsk.Workbench")
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.delegate = self
        return toolbar
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.captureItem, Self.pinItem]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.captureItem, Self.pinItem]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let button: NSButton
        switch id {
        case Self.captureItem: button = captureButton
        case Self.pinItem: button = pinButton
        default: return nil
        }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = button.title
        item.paletteLabel = button.title
        item.autovalidates = false
        button.sizeToFit()
        item.view = button
        return item
    }

    private func buildSidebar(_ app: AppDelegate) {
        pinTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        emptyPins.font = .systemFont(ofSize: 12)
        emptyPins.textColor = .secondaryLabelColor

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pin"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .fullWidth
        table.rowHeight = 44
        table.intercellSpacing = NSSize(width: 0, height: 4)
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("当前贴图列表")
        let list = makeScrollView(document: table)
        list.setContentHuggingPriority(.defaultLow, for: .vertical)

        let importArea = WorkbenchDropView()
        importArea.onChoose = { [weak app] in app?.chooseImage() }
        importArea.onFile = { [weak app] url in app?.loadImage(url) }
        importArea.onImage = { [weak app] image in app?.importImage(image, name: "拖入的图片") }
        let example = NSButton(title: "载入示例图", target: app, action: #selector(AppDelegate.useExample))
        example.bezelStyle = .inline
        example.isBordered = false
        example.font = .systemFont(ofSize: 11, weight: .medium)
        example.contentTintColor = .secondaryLabelColor
        let importStack = stack([importArea, example], orientation: .vertical, spacing: 3)
        importStack.alignment = .centerX
        importArea.heightAnchor.constraint(equalToConstant: 63).isActive = true
        importArea.widthAnchor.constraint(equalTo: importStack.widthAnchor).isActive = true

        let root = stack([pinTitle, emptyPins, list, importStack], orientation: .vertical, spacing: 10)
        matchWidth([emptyPins, list, importStack], to: root)
        fill(root, in: sidebar, inset: 12)
        app.imageButtons = [captureButton, example]
    }

    private func buildWorkspace(_ app: AppDelegate) {
        workspace.wantsLayer = true
        app.preview.imageFrameStyle = .none
        app.preview.onDrop = { [weak app] url in app?.loadImage(url) }
        app.imageLabel.font = .systemFont(ofSize: 12, weight: .medium)
        app.imageLabel.maximumNumberOfLines = 2
        app.imageLabel.lineBreakMode = .byTruncatingMiddle
        app.imageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = 4
        thumbnail.layer?.masksToBounds = true
        configure(previewButton, title: "展开截图预览", symbol: "chevron.down", target: self, action: #selector(togglePreview))
        configure(magnifyButton, title: "放大查看", symbol: "arrow.up.left.and.arrow.down.right", target: self, action: #selector(showFullPreview))
        configure(previewPinButton, title: "置顶到屏幕", symbol: "pin", target: app, action: #selector(AppDelegate.pinSelectedImage))
        let summary = stack([thumbnail, app.imageLabel, spacer(), previewButton, magnifyButton, previewPinButton],
                            orientation: .horizontal, spacing: 8)
        summary.heightAnchor.constraint(equalToConstant: 64).isActive = true
        thumbnail.widthAnchor.constraint(equalToConstant: 64).isActive = true
        thumbnail.heightAnchor.constraint(equalToConstant: 42).isActive = true
        let previewStack = stack([summary, app.preview], orientation: .vertical, spacing: 0)
        matchWidth([summary, app.preview], to: previewStack)
        app.preview.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        app.preview.setContentHuggingPriority(.defaultLow, for: .vertical)
        fill(previewStack, in: previewSection, inset: 0)
        previewHeight = previewSection.heightAnchor.constraint(equalToConstant: 64)
        previewHeight.isActive = true
        updatePreview()

        configureText(app.transcript, size: 14.5, inset: NSSize(width: 2, height: 10))
        app.transcript.isEditable = false
        app.transcript.isSelectable = true
        app.transcript.isRichText = true
        app.transcript.delegate = app
        app.transcript.setAccessibilityLabel("问答记录")
        let conversation = makeScrollView(document: app.transcript)
        conversation.setContentHuggingPriority(.defaultLow, for: .vertical)
        conversation.verticalScrollElasticity = .allowed

        configureText(app.input, size: 14, inset: NSSize(width: 10, height: 9))
        app.input.isRichText = false
        app.input.allowsUndo = true
        app.input.delegate = app
        app.input.setAccessibilityLabel("继续追问")
        app.input.setAccessibilityPlaceholderValue("继续追问… (⌘↵ 发送)")
        app.input.submit = { [weak app] in app?.ask() }
        let editor = NSView()
        let editorScroll = makeScrollView(document: app.input)
        fill(editorScroll, in: editor, inset: 0)
        editorPlaceholder.font = .systemFont(ofSize: 13)
        editorPlaceholder.textColor = .placeholderTextColor
        editorPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        editorPlaceholder.setAccessibilityElement(false)
        editor.addSubview(editorPlaceholder, positioned: .below, relativeTo: editorScroll)
        NSLayoutConstraint.activate([
            editorPlaceholder.leadingAnchor.constraint(equalTo: editor.leadingAnchor, constant: 15),
            editorPlaceholder.topAnchor.constraint(equalTo: editor.topAnchor, constant: 10)
        ])
        inputHeight = editor.heightAnchor.constraint(equalToConstant: 48)
        inputHeight.isActive = true
        configure(app.sendButton, title: "发送", target: app, action: #selector(AppDelegate.ask))
        app.sendButton.bezelColor = .controlAccentColor
        configure(app.stopButton, title: "停止", target: app, action: #selector(AppDelegate.cancel))
        app.stopButton.bezelColor = .controlAccentColor
        app.stopButton.isHidden = true
        let composer = stack([editor, app.stopButton, app.sendButton], orientation: .horizontal, spacing: 8)
        let composerBackground = WorkbenchComposerSurface()
        fill(composer, in: composerBackground, x: 8, y: 0)

        app.status.font = .systemFont(ofSize: 11.5)
        app.status.textColor = .secondaryLabelColor
        app.status.lineBreakMode = .byTruncatingTail
        app.status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        connection.font = .systemFont(ofSize: 11.5, weight: .medium)
        connection.textColor = .secondaryLabelColor
        connectionDot.wantsLayer = true
        connectionDot.layer?.cornerRadius = 3
        connectionDot.widthAnchor.constraint(equalToConstant: 6).isActive = true
        connectionDot.heightAnchor.constraint(equalToConstant: 6).isActive = true
        configure(app.retryButton, title: "重连", target: app, action: #selector(AppDelegate.reconnect))
        app.retryButton.isHidden = true
        app.spinner.style = .spinning
        app.spinner.controlSize = .small
        app.spinner.isDisplayedWhenStopped = false
        app.spinner.widthAnchor.constraint(equalToConstant: 12).isActive = true
        app.spinner.heightAnchor.constraint(equalToConstant: 12).isActive = true
        let privacy = NSTextField(labelWithString: "提交时附上所选截图 · 历史记录保存在本机")
        privacy.font = .systemFont(ofSize: 11.5)
        privacy.textColor = .secondaryLabelColor
        privacy.setContentCompressionResistancePriority(.required, for: .horizontal)
        let footer = stack([connectionDot, connection, app.retryButton, app.spinner, app.status, spacer(), privacy],
                           orientation: .horizontal, spacing: 7)
        let root = stack([previewSection, divider(), conversation, composerBackground, footer],
                         orientation: .vertical, spacing: 8)
        matchWidth(root.arrangedSubviews, to: root)
        fill(root, in: workspace, x: 18, y: 11)
    }

    func updatePins(_ items: [PinListItem], selected: UUID?) {
        let changed = self.items.count != items.count || zip(self.items, items).contains { old, new in
            old.id != new.id || old.title != new.title || old.status != new.status || old.image !== new.image
        }
        refreshingSelection = true
        if changed {
            self.items = items
            pinTitle.stringValue = "当前贴图 (\(items.count))"
            emptyPins.isHidden = !items.isEmpty
            table.reloadData()
        }
        let row = items.firstIndex { $0.id == selected }
        if let row, table.selectedRow != row { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        if row == nil, table.selectedRow >= 0 { table.deselectAll(nil) }
        refreshingSelection = false
    }

    func refresh(ready: Bool, disconnected: Bool, hasPin: Bool) {
        connection.stringValue = ready ? "Codex 已就绪" : disconnected ? "Codex 已断开" : "连接中…"
        effectiveAppearance.performAsCurrentDrawingAppearance {
            connectionDot.layer?.backgroundColor = (ready ? NSColor.systemGreen : disconnected ? .systemRed : .systemYellow).cgColor
        }
        guard let app else { return }
        captureButton.title = app.captureHotKeyAvailable ? "截图  F2" : "截图"
        if thumbnail.image !== app.preview.image {
            imagePopover?.close()
            updatePreview()
        }
        let canPin = app.preview.image != nil && !hasPin && !app.captureActive
        pinButton.isEnabled = canPin
        previewPinButton.isEnabled = canPin
        app.sendButton.isHidden = !app.stopButton.isHidden
        editorPlaceholder.isHidden = !app.input.string.isEmpty
        resizeComposer()
        refreshCodeBlocks()
    }

    override func layout() {
        super.layout()
        resizeComposer()
        refreshCodeBlocks()
    }

    func refreshCodeBlocks() {
        guard let app, app.window.isVisible, let scroll = app.transcript.enclosingScrollView else { return }
        codeOverlays.update(in: app.transcript, scroll: scroll)
    }

    private func resizeComposer() {
        guard let app, inputHeight != nil else { return }
        let width = max(200, app.input.bounds.width - 24)
        let text = app.input.string + " "
        let height = (text as NSString).boundingRect(with: NSSize(width: width, height: 94),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: app.input.font ?? .systemFont(ofSize: 14)]).height
        let preferred = min(110, max(48, ceil(height) + 23))
        if inputHeight.constant != preferred { inputHeight.constant = preferred }
    }

    private func updatePreview() {
        guard let app else { return }
        thumbnail.image = app.preview.image
        let hasImage = app.preview.image != nil
        thumbnail.isHidden = !hasImage
        previewButton.isHidden = !hasImage
        magnifyButton.isHidden = !hasImage
        previewPinButton.isHidden = !hasImage
        if !hasImage { expanded = false }
        app.preview.isHidden = !expanded
        previewHeight.constant = expanded ? 220 : 64
        let title = expanded ? "收起截图预览" : "展开截图预览"
        previewButton.setAccessibilityLabel(title)
        previewButton.toolTip = title
        previewButton.image = NSImage(systemSymbolName: expanded ? "chevron.up" : "chevron.down", accessibilityDescription: nil)
    }

    @objc private func togglePreview() {
        expanded.toggle()
        updatePreview()
    }

    @objc private func showFullPreview() {
        guard let image = app?.preview.image else { return }
        let availableSize = window?.screen?.visibleFrame.size ?? NSSize(width: 1000, height: 700)
        let scale = min(1, availableSize.width * 0.72 / max(image.size.width, 1),
                        availableSize.height * 0.70 / max(image.size.height, 1))
        let size = NSSize(width: max(220, image.size.width * scale + 16), height: max(140, image.size.height * scale + 16))
        let imageView = NSImageView(image: image)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.setAccessibilityLabel("放大的截图")
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(origin: .zero, size: size))
        fill(imageView, in: controller.view, inset: 8)
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = size
        popover.behavior = .transient
        imagePopover?.close()
        imagePopover = popover
        popover.show(relativeTo: magnifyButton.bounds, of: magnifyButton, preferredEdge: .maxY)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        WorkbenchPinCell(item: items[row])
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { WorkbenchPinRow() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !refreshingSelection, items.indices.contains(table.selectedRow) else { return }
        app?.selectWorkbenchPin(items[table.selectedRow].id)
    }

    private func configure(_ button: NSButton, title: String, symbol: String? = nil, target: AnyObject, action: Selector) {
        button.title = title
        button.target = target
        button.action = action
        button.bezelStyle = .rounded
        button.setAccessibilityLabel(title)
        button.toolTip = title
        if let symbol {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.contentTintColor = .secondaryLabelColor
            button.widthAnchor.constraint(equalToConstant: 25).isActive = true
        }
    }

    private func configureText(_ text: NSTextView, size: CGFloat, inset: NSSize) {
        text.font = .systemFont(ofSize: size)
        text.drawsBackground = false
        text.textColor = .labelColor
        text.textContainerInset = inset
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
    }
}

private final class WorkbenchCanvas: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

private final class WorkbenchComposerSurface: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        NSColor.separatorColor.setStroke()
        border.stroke()
    }
}

private final class WorkbenchPinRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1.5), xRadius: 7, yRadius: 7)
        NSColor.controlAccentColor.withAlphaComponent(0.13).setFill()
        NSColor.controlAccentColor.withAlphaComponent(0.35).setStroke()
        shape.lineWidth = 1
        shape.fill()
        shape.stroke()
    }
}

private final class WorkbenchPinCell: NSTableCellView {
    init(item: PinListItem) {
        super.init(frame: .zero)
        let image = NSImageView(image: item.image)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.cornerRadius = 4
        image.layer?.masksToBounds = true
        image.widthAnchor.constraint(equalToConstant: 38).isActive = true
        image.heightAnchor.constraint(equalToConstant: 29).isActive = true
        let badge = WorkbenchPinBadge(number: item.number)
        badge.widthAnchor.constraint(equalToConstant: 17).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 17).isActive = true
        let title = NSTextField(labelWithString: item.title)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let status = NSTextField(labelWithString: item.status)
        status.font = .systemFont(ofSize: 10.5)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = stack([title, status], orientation: .vertical, spacing: 2)
        matchWidth([title, status], to: text)
        let row = stack([image, badge, text], orientation: .horizontal, spacing: 6)
        fill(row, in: self, x: 7, y: 3)
        setAccessibilityLabel("贴图 \(item.number)，\(item.title)，\(item.status)")
    }

    required init?(coder: NSCoder) { fatalError() }
}

private final class WorkbenchPinBadge: NSView {
    private let number: Int

    init(number: Int) {
        self.number = number
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let color = PinAccent.color(for: number)
        color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let rgb = color.usingColorSpace(.deviceRGB)
        let luminance = rgb.map { 0.2126 * $0.redComponent + 0.7152 * $0.greenComponent + 0.0722 * $0.blueComponent } ?? 0
        let digits = String(number) as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: digits.length > 2 ? 8 : 10, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: luminance > 0.62 ? NSColor.black : NSColor.white]
        let size = digits.size(withAttributes: attributes)
        digits.draw(at: NSPoint(x: round(bounds.midX - size.width / 2), y: round(bounds.midY - size.height / 2)),
                    withAttributes: attributes)
    }
}

private final class WorkbenchDropView: NSView {
    var onChoose: (() -> Void)?
    var onFile: ((URL) -> Void)?
    var onImage: ((NSImage) -> Void)?
    private let outline = CAShapeLayer()
    private var dragging = false { didSet { updateColors() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        outline.lineWidth = 1
        outline.lineDashPattern = [3, 3]
        layer?.addSublayer(outline)
        registerForDraggedTypes([.fileURL, .png, .tiff])
        let title = NSButton(title: "导入或粘贴图片", target: self, action: #selector(choose))
        title.bezelStyle = .inline
        title.isBordered = false
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        title.imagePosition = .imageLeading
        title.setAccessibilityLabel("导入图片")
        title.toolTip = "点击选取文件，或按 ⌘V 粘贴图片"
        let hint = NSTextField(labelWithString: "拖拽至此")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        let content = stack([title, hint], orientation: .vertical, spacing: 4)
        content.alignment = .centerX
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        outline.frame = bounds
        outline.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 8, cornerHeight: 8, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func mouseDown(with event: NSEvent) { onChoose?() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pasteboard = sender.draggingPasteboard
        let accepts = pasteboard.canReadObject(forClasses: [NSURL.self, NSImage.self], options: nil)
        dragging = accepts
        return accepts ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { dragging = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dragging = false
        let pasteboard = sender.draggingPasteboard
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           let file = urls.first(where: \.isFileURL) {
            onFile?(file)
            return true
        }
        guard let image = NSImage(pasteboard: pasteboard) else { return false }
        onImage?(image)
        return true
    }

    @objc private func choose() { onChoose?() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            outline.strokeColor = (dragging ? NSColor.controlAccentColor : .secondaryLabelColor.withAlphaComponent(0.44)).cgColor
            outline.fillColor = (dragging ? NSColor.controlAccentColor.withAlphaComponent(0.09) : .clear).cgColor
        }
    }
}

private func stack(_ views: [NSView], orientation: NSUserInterfaceLayoutOrientation, spacing: CGFloat) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = orientation
    stack.alignment = orientation == .vertical ? .leading : .centerY
    stack.distribution = .fill
    stack.spacing = spacing
    stack.detachesHiddenViews = true
    return stack
}

private func matchWidth(_ views: [NSView], to parent: NSView) {
    NSLayoutConstraint.activate(views.map { $0.widthAnchor.constraint(equalTo: parent.widthAnchor) })
}

private func spacer() -> NSView {
    let view = NSView()
    view.setContentHuggingPriority(.defaultLow, for: .horizontal)
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return view
}

private func fill(_ view: NSView, in parent: NSView, inset: CGFloat) { fill(view, in: parent, x: inset, y: inset) }

private func fill(_ view: NSView, in parent: NSView, x: CGFloat, y: CGFloat) {
    view.translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(view)
    NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: x),
        view.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -x),
        view.topAnchor.constraint(equalTo: parent.topAnchor, constant: y),
        view.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -y)
    ])
}

private func divider() -> NSBox {
    let view = NSBox()
    view.boxType = .separator
    view.heightAnchor.constraint(equalToConstant: 1).isActive = true
    return view
}

private func makeScrollView(document: NSView) -> NSScrollView {
    let view = NSScrollView()
    view.borderType = .noBorder
    view.drawsBackground = false
    view.hasVerticalScroller = true
    view.autohidesScrollers = true
    view.scrollerStyle = .overlay
    view.documentView = document
    return view
}
