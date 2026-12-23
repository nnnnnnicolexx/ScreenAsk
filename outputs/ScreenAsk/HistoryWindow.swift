import AppKit

@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
                                     NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSSplitViewDelegate {
    var onRepin: ((UUID) -> Void)?
    var onClose: (() -> Void)?
    var storageWarning: String? { didSet { updateFooter() } }

    private enum Tab { case daily, favorites }
    private enum Row { case section(String), record(HistoryRecord) }

    private let store: HistoryStore
    private var tab = Tab.daily
    private var rows: [Row] = []
    private var selectedID: UUID?
    private var refreshing = false
    private var previewPopover: NSPopover?
    private var undoStarID: UUID?
    private var message = ""
    private var messageTimer: Timer?

    private let tabs = NSSegmentedControl(labels: ["每日记录", "收藏"], trackingMode: .selectOne, target: nil, action: nil)
    private let search = NSSearchField()
    private let typeFilter = NSSegmentedControl(labels: ["全部", "提问", "翻译"], trackingMode: .selectOne, target: nil, action: nil)
    private let favoritesSort = NSSegmentedControl(labels: ["最近收藏", "按类型"], trackingMode: .selectOne, target: nil, action: nil)
    private let favoritesCount = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let listEmpty = NSTextField(wrappingLabelWithString: "")
    private let emptyDetail = NSTextField(wrappingLabelWithString: "从左侧选择一条记录")
    private let detail = NSView()
    private let titleField = NSTextField(wrappingLabelWithString: "")
    private let metaField = NSTextField(labelWithString: "")
    private let starButton = NSButton()
    private let pinButton = NSButton()
    private let copyButton = NSButton()
    private let imageButton = NSButton()
    private let zoomButton = NSButton()
    private let imageUnavailable = NSTextField(labelWithString: "无法读取原始截图")
    private let transcript = NSTextView()
    private let statusField = NSTextField(labelWithString: "")
    private let undoButton = NSButton()
    private var transcriptScroll: NSScrollView!
    private var listScroll: NSScrollView!
    private var favoritesHeader: NSView!

    init(store: HistoryStore) {
        self.store = store
        let historyWindow = HistoryNativeWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: historyWindow)
        historyWindow.title = "ScreenAsk · 每日记录"
        historyWindow.titleVisibility = .hidden
        historyWindow.toolbarStyle = .unifiedCompact
        historyWindow.minSize = NSSize(width: 800, height: 510)
        historyWindow.isReleasedWhenClosed = false
        historyWindow.isRestorable = false
        historyWindow.delegate = self
        historyWindow.onShortcut = { [weak self] event in self?.handleShortcut(event) ?? false }
        configureToolbar()
        buildContent()
        historyWindow.center()
        historyWindow.setFrameAutosaveName("ScreenAsk.HistoryWindow")
    }

    required init?(coder: NSCoder) { fatalError() }

    func showHistory() {
        refresh()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(table)
    }

    func windowWillClose(_ notification: Notification) {
        previewPopover?.close()
        onClose?()
    }

    private func configureToolbar() {
        tabs.selectedSegment = 0
        tabs.segmentStyle = .rounded
        tabs.target = self
        tabs.action = #selector(changeTab)
        tabs.setAccessibilityLabel("每日记录与收藏")
        tabs.setWidth(104, forSegment: 0)
        tabs.setWidth(84, forSegment: 1)

        search.placeholderString = "搜索问题、回答或截图…"
        search.sendsSearchStringImmediately = true
        search.sendsWholeSearchString = false
        search.delegate = self
        search.setAccessibilityLabel("搜索历史记录")
        search.frame.size.width = 216
        search.widthAnchor.constraint(equalToConstant: 216).isActive = true

        typeFilter.selectedSegment = 0
        typeFilter.segmentStyle = .rounded
        typeFilter.target = self
        typeFilter.action = #selector(changeFilter)
        typeFilter.setAccessibilityLabel("记录类型筛选")
        for segment in 0..<3 { typeFilter.setWidth(43, forSegment: segment) }
        [tabs, search, typeFilter].forEach { $0.sizeToFit() }

        let toolbar = NSToolbar(identifier: "ScreenAsk.History")
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.delegate = self
        window?.toolbar = toolbar
    }

    private static let tabsItem = NSToolbarItem.Identifier("ScreenAsk.History.Tabs")
    private static let searchItem = NSToolbarItem.Identifier("ScreenAsk.History.Search")
    private static let filterItem = NSToolbarItem.Identifier("ScreenAsk.History.Filter")

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.tabsItem, .flexibleSpace, Self.searchItem, Self.filterItem]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case Self.tabsItem: item.view = tabs; item.label = "记录与收藏"
        case Self.searchItem: item.view = search; item.label = "搜索"
        case Self.filterItem: item.view = typeFilter; item.label = "筛选"
        default: return nil
        }
        item.autovalidates = false
        return item
    }

    private func buildContent() {
        let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 980, height: 620))
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self

        let sidebar = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 374, height: 620))
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow
        sidebar.state = .followsWindowActiveState
        let reader = HistoryReadingSurface(frame: NSRect(x: 375, y: 0, width: 605, height: 620))
        split.addArrangedSubview(sidebar)
        split.addArrangedSubview(reader)
        split.setHoldingPriority(.required, forSubviewAt: 0)
        buildList(in: sidebar)
        buildDetail(in: reader)
        window?.contentView = split
        split.setPosition(374, ofDividerAt: 0)
    }

    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(max(285, proposedPosition), max(285, splitView.bounds.width - 425))
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        guard splitView.arrangedSubviews.count == 2 else { return }
        let sidebar = splitView.arrangedSubviews[0]
        let reader = splitView.arrangedSubviews[1]
        let width = self.splitView(splitView, constrainSplitPosition: sidebar.frame.width, ofSubviewAt: 0)
        sidebar.frame = NSRect(x: 0, y: 0, width: width, height: splitView.bounds.height)
        let x = width + splitView.dividerThickness
        reader.frame = NSRect(x: x, y: 0, width: max(0, splitView.bounds.width - x), height: splitView.bounds.height)
    }

    private func buildList(in sidebar: NSView) {
        favoritesCount.font = .systemFont(ofSize: 11.5, weight: .medium)
        favoritesCount.textColor = .secondaryLabelColor
        favoritesSort.controlSize = .small
        favoritesSort.selectedSegment = 0
        favoritesSort.segmentStyle = .rounded
        favoritesSort.target = self
        favoritesSort.action = #selector(changeSort)
        favoritesSort.setAccessibilityLabel("收藏排序方式")
        let header = historyStack([favoritesCount, historySpacer(), favoritesSort], .horizontal, spacing: 8)
        let headerSurface = NSView()
        historyFill(header, in: headerSurface, x: 10, y: 7)
        favoritesHeader = headerSurface
        favoritesHeader.isHidden = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .fullWidth
        table.rowHeight = 62
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("历史记录列表")
        listScroll = historyScroll(document: table)
        listScroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        let listContainer = NSView()
        historyFill(listScroll, in: listContainer)
        listEmpty.font = .systemFont(ofSize: 13)
        listEmpty.textColor = .secondaryLabelColor
        listEmpty.alignment = .center
        listEmpty.translatesAutoresizingMaskIntoConstraints = false
        listContainer.addSubview(listEmpty)
        NSLayoutConstraint.activate([
            listEmpty.centerXAnchor.constraint(equalTo: listContainer.centerXAnchor),
            listEmpty.centerYAnchor.constraint(equalTo: listContainer.centerYAnchor),
            listEmpty.widthAnchor.constraint(equalTo: listContainer.widthAnchor, constant: -40)
        ])
        let list = historyStack([favoritesHeader, listContainer], .vertical, spacing: 0)
        historyMatchWidth([favoritesHeader, listContainer], to: list)
        historyFill(list, in: sidebar)
    }

    private func buildDetail(in reader: NSView) {
        titleField.font = .systemFont(ofSize: 17, weight: .semibold)
        titleField.maximumNumberOfLines = 2
        titleField.lineBreakMode = .byTruncatingTail
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaField.font = .systemFont(ofSize: 11.5, weight: .medium)
        metaField.textColor = .secondaryLabelColor
        metaField.lineBreakMode = .byTruncatingTail
        metaField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let titleStack = historyStack([titleField, metaField], .vertical, spacing: 4)
        historyMatchWidth([titleField, metaField], to: titleStack)
        titleStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configure(starButton, title: "收藏", symbol: "star", action: #selector(toggleSelectedStar))
        configure(pinButton, title: "贴图", symbol: "pin", action: #selector(repin))
        configure(copyButton, title: "复制", symbol: "doc.on.doc", action: #selector(copyAnswers))
        copyButton.bezelColor = .controlAccentColor
        copyButton.toolTip = "复制此记录的全部回答"
        copyButton.setAccessibilityLabel("复制全部回答")
        let actions = historyStack([starButton, pinButton, copyButton], .horizontal, spacing: 4)
        let header = historyStack([titleStack, actions], .horizontal, spacing: 8)
        header.alignment = .top

        let imageBox = NSBox()
        imageBox.boxType = .custom
        imageBox.cornerRadius = 7
        imageBox.borderWidth = 1
        imageBox.borderColor = .separatorColor
        imageBox.fillColor = .windowBackgroundColor
        imageBox.contentViewMargins = .zero
        imageBox.heightAnchor.constraint(equalToConstant: 154).isActive = true
        imageButton.isBordered = false
        imageButton.imagePosition = .imageOnly
        imageButton.imageScaling = .scaleProportionallyUpOrDown
        imageButton.target = self
        imageButton.action = #selector(showOriginal)
        imageButton.setAccessibilityLabel("原始截图，点击放大")
        imageButton.toolTip = "放大原图"
        historyFill(imageButton, in: imageBox.contentView!, x: 5, y: 5)
        imageUnavailable.font = .systemFont(ofSize: 12)
        imageUnavailable.textColor = .secondaryLabelColor
        imageUnavailable.translatesAutoresizingMaskIntoConstraints = false
        imageBox.contentView!.addSubview(imageUnavailable)
        NSLayoutConstraint.activate([
            imageUnavailable.centerXAnchor.constraint(equalTo: imageBox.contentView!.centerXAnchor),
            imageUnavailable.centerYAnchor.constraint(equalTo: imageBox.contentView!.centerYAnchor)
        ])
        configure(zoomButton, title: "放大原图", symbol: "plus.magnifyingglass", action: #selector(showOriginal))
        zoomButton.controlSize = .small
        zoomButton.translatesAutoresizingMaskIntoConstraints = false
        imageBox.contentView!.addSubview(zoomButton)
        NSLayoutConstraint.activate([
            zoomButton.trailingAnchor.constraint(equalTo: imageBox.contentView!.trailingAnchor, constant: -6),
            zoomButton.bottomAnchor.constraint(equalTo: imageBox.contentView!.bottomAnchor, constant: -6)
        ])

        transcript.isEditable = false
        transcript.isSelectable = true
        transcript.isRichText = true
        transcript.drawsBackground = false
        transcript.isVerticallyResizable = true
        transcript.isHorizontallyResizable = false
        transcript.autoresizingMask = [.width]
        transcript.textContainer?.widthTracksTextView = true
        transcript.textContainerInset = NSSize(width: 0, height: 3)
        transcript.setAccessibilityLabel("完整问答记录")
        transcriptScroll = historyScroll(document: transcript)
        transcriptScroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        let detailStack = historyStack([header, imageBox, historyDivider(), transcriptScroll], .vertical, spacing: 12)
        historyMatchWidth(detailStack.arrangedSubviews, to: detailStack)
        historyFill(detailStack, in: detail, x: 18, y: 14)
        let detailContainer = NSView()
        historyFill(detail, in: detailContainer)
        emptyDetail.font = .systemFont(ofSize: 13)
        emptyDetail.textColor = .secondaryLabelColor
        emptyDetail.alignment = .center
        emptyDetail.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(emptyDetail)
        NSLayoutConstraint.activate([
            emptyDetail.centerXAnchor.constraint(equalTo: detailContainer.centerXAnchor),
            emptyDetail.centerYAnchor.constraint(equalTo: detailContainer.centerYAnchor),
            emptyDetail.widthAnchor.constraint(equalTo: detailContainer.widthAnchor, constant: -40)
        ])

        statusField.font = .systemFont(ofSize: 11.5)
        statusField.textColor = .secondaryLabelColor
        statusField.lineBreakMode = .byTruncatingTail
        statusField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configure(undoButton, title: "撤销", symbol: nil, action: #selector(undoUnstar))
        undoButton.controlSize = .small
        undoButton.isHidden = true
        statusField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = historyStack([statusField, undoButton], .horizontal, spacing: 8)
        let footerSurface = NSView()
        historyFill(footer, in: footerSurface, x: 18, y: 7)
        footerSurface.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true

        let content = historyStack([detailContainer, historyDivider(), footerSurface], .vertical, spacing: 0)
        historyMatchWidth(content.arrangedSubviews, to: content)
        historyFill(content, in: reader)
        updateFooter()
    }

    func refresh() {
        let oldSelection = selectedID
        let previousIndex = table.selectedRow
        let listOrigin = listScroll.contentView.bounds.origin
        let records = store.records
        var shown = records.filter(matchesFilters)
        favoritesHeader.isHidden = tab != .favorites
        tabs.setLabel("每日记录", forSegment: 0)
        tabs.setLabel("收藏 ★\(records.filter { $0.starredAt != nil }.count)", forSegment: 1)
        search.placeholderString = tab == .daily ? "搜索问题、回答或截图…" : "搜索已收藏…"
        rows.removeAll(keepingCapacity: true)

        if tab == .daily {
            shown.sort { $0.createdAt > $1.createdAt }
            let groups = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.createdAt) }
            for day in groups.keys.sorted(by: >) {
                guard let group = groups[day] else { continue }
                rows.append(.section("\(dayTitle(day))  ·  \(group.count)"))
                rows.append(contentsOf: group.map(Row.record))
            }
        } else {
            shown.sort { ($0.starredAt ?? .distantPast) > ($1.starredAt ?? .distantPast) }
            favoritesCount.stringValue = "共 \(shown.count) 条收藏"
            if favoritesSort.selectedSegment == 1 {
                for kind in HistoryKind.allCases {
                    let group = shown.filter { $0.kind == kind }
                    guard !group.isEmpty else { continue }
                    rows.append(.section("\(kind.title)收藏  ·  \(group.count)"))
                    rows.append(contentsOf: group.map(Row.record))
                }
            } else {
                rows = shown.map(Row.record)
            }
        }

        let hasFilters = !search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || typeFilter.selectedSegment != 0
        if shown.isEmpty {
            listEmpty.stringValue = hasFilters ? "未找到匹配的记录" : tab == .daily ? "截图提问或翻译后，记录会自动保存于此。" : "点击记录旁的星标，将它加入收藏。"
        }
        listEmpty.isHidden = !shown.isEmpty
        listScroll.isHidden = shown.isEmpty
        emptyDetail.stringValue = shown.isEmpty ? "暂无可查看的记录" : "从左侧选择一条记录"

        refreshing = true
        table.reloadData()
        let availableRows = rows.indices.filter { record(at: $0) != nil }
        let selection = availableRows.first { record(at: $0)?.id == oldSelection }
            ?? availableRows.first { $0 >= previousIndex }
            ?? availableRows.last
        if let selection {
            selectedID = record(at: selection)?.id
            table.selectRowIndexes(IndexSet(integer: selection), byExtendingSelection: false)
        } else {
            selectedID = nil
            table.deselectAll(nil)
        }
        refreshing = false
        if oldSelection == selectedID {
            listScroll.contentView.scroll(to: listOrigin)
            listScroll.reflectScrolledClipView(listScroll.contentView)
        } else if let selection {
            table.scrollRowToVisible(selection)
        }
        renderDetail(preserveScroll: oldSelection == selectedID)
    }

    private func matchesFilters(_ record: HistoryRecord) -> Bool {
        if tab == .favorites && record.starredAt == nil { return false }
        if typeFilter.selectedSegment == 1, !record.turns.contains(where: { $0.kind == .question }) { return false }
        if typeFilter.selectedSegment == 2, !record.turns.contains(where: { $0.kind == .translation }) { return false }
        let terms = search.stringValue.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        let turnText = record.turns.flatMap { [$0.question, $0.answer, $0.language ?? "", $0.kind.title] }
        let dateText = "\(dayTitle(record.createdAt)) \(dateString(record.createdAt, pattern: "yyyy-MM-dd")) \(dateString(record.createdAt, pattern: "M/d"))"
        let searchable = ([record.title, record.ocrText, record.imageName, dateText] + turnText).joined(separator: "\n")
        return terms.allSatisfy { searchable.localizedStandardContains(String($0)) }
    }

    private func record(at row: Int) -> HistoryRecord? {
        guard rows.indices.contains(row), case .record(let record) = rows[row] else { return nil }
        return record
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        record(at: row) == nil ? 27 : 62
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { record(at: row) == nil }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { record(at: row) != nil }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .section(let text):
            let surface = NSView()
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 11.5, weight: .semibold)
            label.textColor = .secondaryLabelColor
            historyFill(label, in: surface, x: 12, y: 5)
            return surface
        case .record(let record):
            let time = tab == .daily ? dateString(record.createdAt, pattern: "HH:mm") : dateString(record.createdAt, pattern: "M/d")
            return HistoryListCell(record: record, thumbnail: store.thumbnail(for: record.id), time: time) { [weak self] in
                self?.toggleStar(record.id)
            }
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        record(at: row) == nil ? nil : HistorySelectedRow()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !refreshing else { return }
        let newID = record(at: table.selectedRow)?.id
        guard selectedID != newID else { return }
        selectedID = newID
        previewPopover?.close()
        renderDetail(preserveScroll: false)
    }

    private func renderDetail(preserveScroll: Bool) {
        guard let selectedID, let record = store.record(selectedID) else {
            detail.isHidden = true
            emptyDetail.isHidden = false
            imageButton.image = nil
            updateFooter()
            return
        }
        detail.isHidden = false
        emptyDetail.isHidden = true
        titleField.stringValue = record.title
        metaField.stringValue = "\(dayTitle(record.createdAt)) \(dateString(record.createdAt, pattern: "HH:mm")) · \(record.kind.title)"
        updateStarButton(starButton, starred: record.starredAt != nil, compact: false)

        imageButton.image = store.image(for: record.id)
        let hasImage = imageButton.image != nil
        imageUnavailable.isHidden = hasImage
        imageButton.isEnabled = hasImage
        zoomButton.isEnabled = hasImage
        pinButton.isEnabled = hasImage
        copyButton.isEnabled = record.turns.contains { !$0.answer.isEmpty }

        let previousOrigin = transcriptScroll.contentView.bounds.origin
        let text = NSMutableAttributedString(string: "")
        for turn in record.turns {
            let time = dateString(turn.date, pattern: "M月d日 HH:mm")
            text.append(plainText(turn.kind == .question ? "你 · \(time)\n" : "截图翻译 · \(time)\n", size: 12.5, weight: .semibold))
            if !turn.question.isEmpty { text.append(plainText(turn.question + "\n\n")) }
            if !turn.answer.isEmpty {
                text.append(plainText(turn.kind == .translation ? "译文\n" : "ScreenAsk\n", size: 12.5, weight: .semibold))
                text.append(renderAnswerMarkdown(turn.answer, bodySize: 14))
                text.append(plainText("\n"))
            }
            if turn.status != .completed {
                text.append(plainText(turn.error ?? turn.status.title, size: 12, color: .secondaryLabelColor))
                text.append(plainText("\n"))
            }
            text.append(plainText("\n"))
        }
        transcript.textStorage?.setAttributedString(text)
        transcriptScroll.contentView.scroll(to: preserveScroll ? previousOrigin : .zero)
        transcriptScroll.reflectScrolledClipView(transcriptScroll.contentView)
        updateFooter()
    }

    private func updateFooter() {
        if let storageWarning, !storageWarning.isEmpty {
            statusField.stringValue = storageWarning
            statusField.textColor = .systemOrange
        } else if !message.isEmpty {
            statusField.stringValue = message
            statusField.textColor = .secondaryLabelColor
        } else if let selectedID, let record = store.record(selectedID) {
            statusField.stringValue = "已保存到本机 · \(record.turns.count) 轮记录" + (record.starredAt == nil ? "" : " · 已收藏")
            statusField.textColor = .secondaryLabelColor
        } else {
            statusField.stringValue = "记录保存在本机"
            statusField.textColor = .secondaryLabelColor
        }
        statusField.toolTip = statusField.stringValue
        undoButton.isHidden = undoStarID == nil
    }

    private func configure(_ button: NSButton, title: String, symbol: String?, action: Selector) {
        button.title = title
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.setAccessibilityLabel(title)
        button.toolTip = title
        if let symbol {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
        }
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private func showMessage(_ text: String, undo: UUID? = nil) {
        messageTimer?.invalidate()
        message = text
        undoStarID = undo
        messageTimer = Timer.scheduledTimer(timeInterval: undo == nil ? 2 : 5, target: self,
                                            selector: #selector(clearMessage), userInfo: nil, repeats: false)
        updateFooter()
    }

    @objc private func clearMessage() {
        messageTimer?.invalidate()
        messageTimer = nil
        message = ""
        undoStarID = nil
        updateFooter()
    }

    private func toggleStar(_ id: UUID) {
        guard let record = store.record(id) else { return }
        let wasStarred = record.starredAt != nil
        do {
            try store.setStarred(id, starred: !wasStarred)
            refresh()
            showMessage(wasStarred ? "已取消收藏" : "已加入收藏", undo: wasStarred ? id : nil)
        } catch {
            showMessage("收藏状态保存失败：\(error.localizedDescription)")
        }
    }

    @objc private func undoUnstar() {
        guard let id = undoStarID else { return }
        do {
            try store.setStarred(id, starred: true)
            selectedID = id
            refresh()
            showMessage("已恢复收藏")
        } catch {
            showMessage("无法恢复收藏：\(error.localizedDescription)", undo: id)
        }
    }

    @objc private func toggleSelectedStar() { if let selectedID { toggleStar(selectedID) } }

    @objc private func repin() {
        guard let selectedID, pinButton.isEnabled else { return }
        previewPopover?.close()
        onRepin?(selectedID)
    }

    @objc private func copyAnswers() {
        guard let selectedID, let record = store.record(selectedID) else { return }
        let text = record.turns.map(\.answer).filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showMessage("已复制回答")
    }

    @objc private func showOriginal() {
        guard let selectedID, let image = store.image(for: selectedID) else { return }
        previewPopover?.close()
        let available = window?.screen?.visibleFrame.size ?? NSSize(width: 1000, height: 700)
        let scale = min(1, available.width * 0.78 / max(1, image.size.width),
                        available.height * 0.72 / max(1, image.size.height))
        let size = NSSize(width: max(220, image.size.width * scale + 16),
                          height: max(140, image.size.height * scale + 16))
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(origin: .zero, size: size))
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.setAccessibilityLabel("放大的原始截图")
        historyFill(view, in: controller.view, x: 8, y: 8)
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = size
        popover.behavior = .transient
        previewPopover = popover
        popover.show(relativeTo: imageButton.bounds, of: imageButton, preferredEdge: .maxY)
    }

    @objc private func changeTab() {
        tab = tabs.selectedSegment == 0 ? .daily : .favorites
        previewPopover?.close()
        refresh()
    }

    @objc private func changeFilter() { refresh() }
    @objc private func changeSort() { refresh() }
    func controlTextDidChange(_ notification: Notification) { refresh() }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        if event.keyCode == 53, previewPopover?.isShown == true {
            previewPopover?.close()
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if modifiers == .command && key == "f" {
            window?.makeFirstResponder(search)
            search.selectText(nil)
            return true
        }
        if let editor = window?.firstResponder as? NSTextView, editor.isEditable { return false }
        if modifiers == .command && key == "z", undoStarID != nil {
            undoUnstar()
            return true
        }
        guard modifiers.isEmpty else { return false }
        if key == "/" {
            window?.makeFirstResponder(search)
            search.selectText(nil)
            return true
        }
        if key == "s", selectedID != nil {
            toggleSelectedStar()
            return true
        }
        guard event.keyCode == 125 || event.keyCode == 126 else { return false }
        let selectable = rows.indices.filter { record(at: $0) != nil }
        let index = selectable.firstIndex(of: table.selectedRow) ?? 0
        let next = event.keyCode == 125 ? min(selectable.count - 1, index + 1) : max(0, index - 1)
        guard selectable.indices.contains(next) else { return false }
        table.selectRowIndexes(IndexSet(integer: selectable[next]), byExtendingSelection: false)
        table.scrollRowToVisible(selectable[next])
        return true
    }

    private func dayTitle(_ date: Date) -> String {
        let calendar = Calendar.current
        let pattern = calendar.isDate(date, equalTo: Date(), toGranularity: .year) ? "M月d日" : "yyyy年M月d日"
        let title = dateString(date, pattern: pattern)
        if calendar.isDateInToday(date) { return "今天 · \(title)" }
        if calendar.isDateInYesterday(date) { return "昨天 · \(title)" }
        return title
    }

    private func dateString(_ date: Date, pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    private func plainText(_ text: String, size: CGFloat = 14, weight: NSFont.Weight = .regular,
                           color: NSColor = .labelColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        style.paragraphSpacing = 3
        return NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color, .paragraphStyle: style])
    }
}

private final class HistoryNativeWindow: NSWindow {
    var onShortcut: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onShortcut?(event) == true { return }
        super.sendEvent(event)
    }
}

private final class HistoryReadingSurface: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

private final class HistorySelectedRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6)
        NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
        shape.fill()
    }
}

private final class HistoryListCell: NSTableCellView {
    private var onStar: (() -> Void)?

    init(record: HistoryRecord, thumbnail: NSImage?, time: String, onStar: @escaping () -> Void) {
        self.onStar = onStar
        super.init(frame: .zero)
        let thumbnailBox = NSBox()
        thumbnailBox.boxType = .custom
        thumbnailBox.borderColor = .separatorColor
        thumbnailBox.borderWidth = 1
        thumbnailBox.fillColor = .controlBackgroundColor
        thumbnailBox.cornerRadius = 5
        thumbnailBox.contentViewMargins = .zero
        thumbnailBox.widthAnchor.constraint(equalToConstant: 70).isActive = true
        thumbnailBox.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let image = NSImageView()
        image.image = thumbnail
        image.imageScaling = .scaleProportionallyUpOrDown
        historyFill(image, in: thumbnailBox.contentView!, x: 2, y: 2)

        let metadata = NSTextField(labelWithString: "\(time) · \(record.kind.title)")
        metadata.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        metadata.textColor = record.kind == .question ? .systemBlue : .systemTeal
        let title = NSTextField(labelWithString: record.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let summary = NSTextField(labelWithString: record.shortAnswer.isEmpty ? (record.turns.last?.status.title ?? "") : record.shortAnswer)
        summary.font = .systemFont(ofSize: 11.5)
        summary.textColor = .secondaryLabelColor
        [metadata, title, summary].forEach {
            $0.lineBreakMode = .byTruncatingTail
            $0.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let text = historyStack([metadata, title, summary], .vertical, spacing: 2)
        historyMatchWidth([metadata, title, summary], to: text)

        let star = NSButton()
        star.bezelStyle = .inline
        star.isBordered = false
        star.target = self
        star.action = #selector(toggleStar)
        updateStarButton(star, starred: record.starredAt != nil, compact: true)
        star.widthAnchor.constraint(equalToConstant: 27).isActive = true
        star.heightAnchor.constraint(equalToConstant: 25).isActive = true
        let row = historyStack([thumbnailBox, text, star], .horizontal, spacing: 8)
        historyFill(row, in: self, x: 10, y: 4)
        setAccessibilityLabel("\(time)，\(record.kind.title)，\(record.title)，\(summary.stringValue)")
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func toggleStar() { onStar?() }
}

private func updateStarButton(_ button: NSButton, starred: Bool, compact: Bool) {
    let title = starred ? "取消收藏" : "收藏"
    button.image = NSImage(systemSymbolName: starred ? "star.fill" : "star", accessibilityDescription: nil)
    button.contentTintColor = starred ? .systemOrange : .secondaryLabelColor
    button.title = compact ? "" : starred ? "已收藏" : "收藏"
    button.imagePosition = compact ? .imageOnly : .imageLeading
    button.setAccessibilityLabel(title)
    button.toolTip = title
}

private func historyStack(_ views: [NSView], _ orientation: NSUserInterfaceLayoutOrientation, spacing: CGFloat) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = orientation
    stack.alignment = orientation == .vertical ? .leading : .centerY
    stack.distribution = .fill
    stack.spacing = spacing
    stack.detachesHiddenViews = true
    return stack
}

private func historyMatchWidth(_ views: [NSView], to parent: NSView) {
    NSLayoutConstraint.activate(views.map { $0.widthAnchor.constraint(equalTo: parent.widthAnchor) })
}

private func historyFill(_ view: NSView, in parent: NSView, x: CGFloat = 0, y: CGFloat = 0) {
    view.translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(view)
    NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: x),
        view.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -x),
        view.topAnchor.constraint(equalTo: parent.topAnchor, constant: y),
        view.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -y)
    ])
}

private func historySpacer() -> NSView {
    let view = NSView()
    view.setContentHuggingPriority(.defaultLow, for: .horizontal)
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return view
}

private func historyScroll(document: NSView) -> NSScrollView {
    let view = NSScrollView()
    view.borderType = .noBorder
    view.drawsBackground = false
    view.hasVerticalScroller = true
    view.autohidesScrollers = true
    view.scrollerStyle = .overlay
    view.documentView = document
    return view
}

private func historyDivider() -> NSBox {
    let box = NSBox()
    box.boxType = .separator
    box.heightAnchor.constraint(equalToConstant: 1).isActive = true
    return box
}
