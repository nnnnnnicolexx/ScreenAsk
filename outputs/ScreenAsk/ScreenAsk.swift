import AppKit
import Foundation
import UniformTypeIdentifiers

final class PreviewView: NSImageView {
    var onDrop: ((URL) -> Void)?
    let placeholder = NSTextField(wrappingLabelWithString: "拖入截图\n或点击上方「选择截图」")
    override var image: NSImage? { didSet { placeholder.isHidden = image != nil } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        imageScaling = .scaleProportionallyUpOrDown
        imageAlignment = .alignCenter
        imageFrameStyle = .grayBezel
        wantsLayer = true
        layer?.masksToBounds = true
        registerForDraggedTypes([.fileURL])
        setAccessibilityLabel("待提问的截图预览，可拖入图片")
        placeholder.alignment = .center
        placeholder.font = .systemFont(ofSize: 14)
        placeholder.textColor = .secondaryLabelColor
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholder)
        NSLayoutConstraint.activate([placeholder.centerYAnchor.constraint(equalTo: centerYAnchor), placeholder.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), placeholder.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL], let url = urls.first else { return false }
        onDrop?(url)
        return true
    }
}

final class Composer: NSTextView {
    var submit: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.keyCode == 36 { submit?(); return }
        super.keyDown(with: event)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate {
    var window: NSWindow!
    let preview = PreviewView(frame: .zero)
    let imageLabel = NSTextField(wrappingLabelWithString: "尚未选择截图")
    let status = NSTextField(labelWithString: "正在连接 Codex…")
    let transcript = NSTextView()
    let input = Composer()
    let sendButton = NSButton(title: "发送", target: nil, action: nil)
    let stopButton = NSButton(title: "停止", target: nil, action: nil)
    let copyButton = NSButton(title: "复制回答", target: nil, action: nil)
    let retryButton = NSButton(title: "重新连接", target: nil, action: nil)
    let spinner = NSProgressIndicator()
    var imageButtons: [NSButton] = []
    var backend: Process?
    var backendInput: FileHandle?
    var buffer = Data()
    var ready = false
    var selectedURL: URL?
    var pendingImage = false
    var lastAnswer = ""
    private struct QuestionRequest {
        let id = UUID().uuidString
        let file: URL
        let text: String
        var cancelling = false
    }
    // The backend handles one request at a time. Selection and capture never own that request.
    private var runningRequest: QuestionRequest?
    private var waitingRequests: [QuestionRequest] = []
    var busy: Bool { runningRequest != nil }
    var currentID: String { runningRequest?.id ?? "" }
    var shuttingDown = false
    private var connectionError: String?
    let captureController = CaptureController()
    let captureHotKey = CaptureHotKey()
    let captureHint = NSTextField(wrappingLabelWithString: "")
    let retryHotKeyItem = NSMenuItem(title: "重新启用 F2", action: nil, keyEquivalent: "")
    var applicationBeforeHotKey: NSRunningApplication?
    let pinnedImages = PinnedImageController()
    var pinQuestions: [UUID: FloatingQuestionController] = [:]
    var floatingQuestion: FloatingQuestionController? { activePin.flatMap { pinQuestions[$0] } }
    // The main window edits one conversation. Each pin keeps its own floating panel.
    struct PinChat {
        var file: URL?
        var imageLabel: String
        var mainDraft: String
        var transcript: NSMutableAttributedString
        var pendingImage: Bool
        var message: String
        var latestAnswer: String
    }
    var activePin: UUID?
    var savedChats: [UUID: PinChat] = [:]
    var statusItem: NSStatusItem?
    var captureActive = false
    var restoreMainAfterCapture = false
    var restoreFloatingAfterCapture = false
    var pinButton: NSButton!
    private static let imagePreparedMessage = "截图已准备好。输入问题后点击发送。"

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        configureCapture()
        startBackend()
    }
    func label(_ text: String, size: CGFloat = 13, color: NSColor = .labelColor) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: size)
        l.textColor = color
        return l
    }
    func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }
    func buildMenu() {
        let main = NSMenu()
        let application = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 ScreenAsk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        application.submenu = appMenu
        main.addItem(application)
        let captureMenu = NSMenuItem()
        let captureSubmenu = NSMenu(title: "截图")
        let captureItem = captureSubmenu.addItem(withTitle: "截图提问", action: #selector(startCapture), keyEquivalent: "2")
        captureItem.keyEquivalentModifierMask = [.command, .shift]
        captureItem.target = self
        let pinItem = captureSubmenu.addItem(withTitle: "贴图置顶", action: #selector(pinSelectedImage), keyEquivalent: "")
        pinItem.target = self
        captureMenu.submenu = captureSubmenu
        main.addItem(captureMenu)
        let edit = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.submenu = editMenu
        main.addItem(edit)
        NSApp.mainMenu = main
    }
    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "ScreenAsk · 本机试用"
        window.isRestorable = false
        window.minSize = NSSize(width: 800, height: 610)
        window.center()
        window.delegate = self
        let content = window.contentView!
        let root = NSStackView()
        root.orientation = .vertical
        root.distribution = .fill
        root.alignment = .leading
        root.spacing = 16
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22), root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22), root.topAnchor.constraint(equalTo: content.topAnchor, constant: 20), root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18)])
        let capture = button("截图", #selector(startCapture))
        let choose = button("选择截图…", #selector(chooseImage))
        let paste = button("粘贴截图", #selector(pasteImage))
        let example = button("使用示例图", #selector(useExample))
        let reset = button("新建问答", #selector(resetChat))
        pinButton = button("贴图置顶", #selector(pinSelectedImage))
        imageButtons = [capture, choose, paste, example, reset]
        let toolbar = NSStackView(views: [capture, choose, paste, pinButton, example, reset, NSView()])
        toolbar.orientation = .horizontal
        toolbar.spacing = 8
        root.addArrangedSubview(toolbar)
        toolbar.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        let body = NSStackView()
        body.orientation = .horizontal
        body.distribution = .fill
        body.alignment = .top
        body.spacing = 20
        body.setContentHuggingPriority(.defaultLow, for: .vertical)
        root.addArrangedSubview(body)
        body.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        let sidebar = NSStackView()
        sidebar.orientation = .vertical
        sidebar.distribution = .fill
        sidebar.alignment = .leading
        sidebar.spacing = 12
        sidebar.widthAnchor.constraint(equalToConstant: 250).isActive = true
        let imageTitle = label("本次截图", size: 15)
        imageTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        sidebar.addArrangedSubview(imageTitle)
        sidebar.addArrangedSubview(preview)
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.setContentHuggingPriority(.defaultLow, for: .horizontal)
        preview.setContentHuggingPriority(.defaultLow, for: .vertical)
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        preview.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        preview.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true
        preview.heightAnchor.constraint(equalToConstant: 238).isActive = true
        preview.onDrop = { [weak self] url in self?.loadImage(url) }
        imageLabel.font = .systemFont(ofSize: 12)
        imageLabel.textColor = .secondaryLabelColor
        sidebar.addArrangedSubview(imageLabel)
        imageLabel.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true
        captureHint.font = .systemFont(ofSize: 13)
        captureHint.textColor = .secondaryLabelColor
        sidebar.addArrangedSubview(captureHint)
        captureHint.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true
        let privacy = label("点击发送后，所选图片会提交给当前 Codex 账号的模型。试用版不保存聊天历史。", size: 12, color: .secondaryLabelColor)
        sidebar.addArrangedSubview(privacy)
        privacy.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true
        body.addArrangedSubview(sidebar)

        let conversation = NSStackView()
        conversation.orientation = .vertical
        conversation.distribution = .fill
        conversation.alignment = .leading
        conversation.spacing = 10
        let conversationTitle = label("问答", size: 15)
        conversationTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        conversation.addArrangedSubview(conversationTitle)
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        transcript.isEditable = false
        transcript.isSelectable = true
        transcript.isRichText = true
        transcript.font = .systemFont(ofSize: 15)
        transcript.textColor = .labelColor
        transcript.backgroundColor = .textBackgroundColor
        transcript.textContainerInset = NSSize(width: 16, height: 16)
        transcript.isVerticallyResizable = true
        transcript.isHorizontallyResizable = false
        transcript.autoresizingMask = [.width]
        transcript.textContainer?.widthTracksTextView = true
        transcript.setAccessibilityLabel("问答记录")
        scroll.documentView = transcript
        conversation.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: conversation.widthAnchor).isActive = true
        let copyRow = NSStackView()
        copyRow.orientation = .horizontal
        copyRow.spacing = 8
        copyButton.target = self
        copyButton.action = #selector(copyAnswer)
        copyButton.bezelStyle = .rounded
        copyButton.isEnabled = false
        copyRow.addArrangedSubview(copyButton)
        copyRow.addArrangedSubview(label("可继续追问，无需重新截图", size: 12, color: .secondaryLabelColor))
        conversation.addArrangedSubview(copyRow)
        body.addArrangedSubview(conversation)
        conversation.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -270).isActive = true
        conversation.heightAnchor.constraint(equalTo: body.heightAnchor).isActive = true

        let inputTitle = label("你的问题", size: 14)
        inputTitle.font = .systemFont(ofSize: 14, weight: .medium)
        root.addArrangedSubview(inputTitle)
        let composerScroll = NSScrollView()
        composerScroll.borderType = .bezelBorder
        composerScroll.hasVerticalScroller = true
        input.font = .systemFont(ofSize: 15)
        input.textContainerInset = NSSize(width: 10, height: 10)
        input.isRichText = false
        input.allowsUndo = true
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.delegate = self
        input.setAccessibilityLabel("输入你的问题")
        input.submit = { [weak self] in self?.ask() }
        composerScroll.documentView = input
        root.addArrangedSubview(composerScroll)
        composerScroll.heightAnchor.constraint(equalToConstant: 76).isActive = true
        composerScroll.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.spacing = 8
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.startAnimation(nil)
        footer.addArrangedSubview(spinner)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        footer.addArrangedSubview(status)
        footer.addArrangedSubview(NSView())
        retryButton.target = self
        retryButton.action = #selector(reconnect)
        retryButton.bezelStyle = .rounded
        retryButton.isHidden = true
        footer.addArrangedSubview(retryButton)
        stopButton.target = self
        stopButton.action = #selector(cancel)
        stopButton.bezelStyle = .rounded
        stopButton.isHidden = true
        footer.addArrangedSubview(stopButton)
        footer.addArrangedSubview(label("⌘↵ 发送", size: 12, color: .secondaryLabelColor))
        sendButton.target = self
        sendButton.action = #selector(ask)
        sendButton.bezelStyle = .rounded
        sendButton.controlSize = .large
        footer.addArrangedSubview(sendButton)
        root.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        showWelcome()
        updateControls()
    }
    func showWelcome() {
        transcript.string = "按 F2 框选，松开后截图会自动置顶。\n\n在贴图右下角输入问题，可以翻译、提取文字或拟一段回复。\n\n想先看看效果？点击「使用示例图」。"
    }
    func append(_ text: String, bold: Bool = false, color: NSColor = .labelColor) {
        let atEnd = transcript.enclosingScrollView.map {
            transcript.bounds.maxY - $0.documentVisibleRect.maxY < 24
        } ?? true
        transcript.textStorage?.append(transcriptText(text, bold: bold, color: color))
        if atEnd { transcript.scrollToEndOfDocument(nil) }
    }
    private func transcriptText(_ text: String, bold: Bool = false, color: NSColor = .labelColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        return NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: bold ? .semibold : .regular), .foregroundColor: color, .paragraphStyle: style])
    }
    func startBackend() {
        ready = false
        connectionError = nil
        status.stringValue = "正在连接 Codex…"
        retryButton.isHidden = true
        spinner.startAnimation(nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        guard let backendURL = Bundle.main.url(forResource: "backend", withExtension: "py") else {
            failConnection("缺少模型连接程序，请重新构建试用版。")
            return
        }
        process.arguments = ["-u", backendURL.path]
        process.currentDirectoryURL = Bundle.main.resourceURL
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "CODEX_THREAD_ID")
        environment.removeValue(forKey: "CODEX_INTERNAL_ORIGINATOR_OVERRIDE")
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        backendInput = stdin.fileHandleForWriting
        buffer = Data()
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async {
                guard let self, self.backend === process else { return }
                self.consume(data)
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self, self.backend === process, !self.shuttingDown else { return }
                self.ready = false
                if self.connectionError == nil {
                    self.failConnection("连接已关闭。请确认 Codex 已登录，再点击「重新连接」。")
                }
            }
        }
        backend = process
        do { try process.run() } catch { failConnection("无法启动连接程序：\(error.localizedDescription)") }
        updateControls()
    }
    func consume(_ data: Data) {
        buffer.append(data)
        while let index = buffer.firstIndex(of: 10) {
            let line = buffer.prefix(upTo: index)
            buffer.removeSubrange(...index)
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let type = object["type"] as? String else { continue }
            switch type {
            case "ready":
                ready = true
                connectionError = nil
                status.stringValue = selectedURL == nil ? "已连接当前 Codex 账号" : "截图已准备好，可以提问"
                retryButton.isHidden = true
            case "delta":
                guard let request = runningRequest, object["id"] as? String == currentID,
                      !request.cancelling, let delta = object["text"] as? String else { continue }
                receiveAnswer(delta, for: request)
            case "done":
                guard let request = runningRequest, object["id"] as? String == currentID else { continue }
                let cancelled = object["cancelled"] as? Bool == true
                if !request.cancelling, let text = object["text"] as? String,
                   let chat = chat(for: request.file), chat.latestAnswer.isEmpty {
                    receiveAnswer(text, for: request)
                }
                finishRequest(request, cancelled: cancelled || request.cancelling, reloadImage: cancelled)
            case "error":
                let message = object["message"] as? String ?? "请求失败，请重试。"
                if let id = object["id"] as? String {
                    guard let request = runningRequest, id == request.id else { continue }
                    finishRequest(request, cancelled: request.cancelling, error: request.cancelling ? nil : message, reloadImage: true)
                } else {
                    failConnection(message)
                }
            default: break
            }
            updateControls()
        }
    }
    func command(_ value: [String: Any]) {
        guard let handle = backendInput, let data = try? JSONSerialization.data(withJSONObject: value) else { return }
        do { try handle.write(contentsOf: data + Data([10])) } catch {
            if !shuttingDown { failConnection("连接中断，请点击「重新连接」。") }
        }
    }
    private func failConnection(_ message: String) {
        ready = false
        connectionError = message
        let running = runningRequest
        let waiting = waitingRequests
        waitingRequests.removeAll()
        if let running { finishRequest(running, cancelled: running.cancelling, error: running.cancelling ? nil : message, reloadImage: true) }
        for request in waiting { finishRequest(request, error: message, reloadImage: true) }
        if selectedURL == nil || (running?.file != selectedURL && !waiting.contains(where: { $0.file == selectedURL })) {
            status.stringValue = message
        }
        retryButton.isHidden = false
        updateControls()
    }
    private func fail(_ message: String) {
        status.stringValue = message
        append("\n\(message)\n\n", color: .systemRed)
        floatingQuestion?.showError(message)
        updateControls()
    }
    func updateControls() {
        let hasRequest = hasRequest(for: selectedURL)
        let isGenerating = selectedURL != nil && runningRequest?.file == selectedURL
        sendButton.isEnabled = ready && !hasRequest && !captureActive && selectedURL != nil &&
            !input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        imageButtons.forEach { $0.isEnabled = !captureActive }
        stopButton.isHidden = !hasRequest
        stopButton.title = isGenerating ? "停止回答" : "取消等待"
        stopButton.isEnabled = !isGenerating || runningRequest?.cancelling != true
        copyButton.isEnabled = !lastAnswer.isEmpty
        pinButton?.isEnabled = preview.image != nil
        if hasRequest || (!ready && connectionError == nil) { spinner.startAnimation(nil) }
        else { spinner.stopAnimation(nil) }
        for (id, question) in pinQuestions {
            let selected = id == activePin
            let file = selected ? selectedURL : savedChats[id]?.file
            let message = ready ? (selected ? status.stringValue : (savedChats[id]?.message ?? "")) :
                (connectionError ?? "正在连接 Codex…")
            let stopping = file != nil && runningRequest?.file == file && runningRequest?.cancelling == true
            question.setState(ready: ready && file != nil, busy: self.hasRequest(for: file),
                              message: message, blocked: captureActive, stopping: stopping)
        }
    }
    func textDidChange(_ notification: Notification) { updateControls() }
    @objc func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .gif, .bmp]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "使用截图"
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.loadImage(url) }
        }
    }
    func loadImage(_ url: URL) {
        guard !captureActive else { return }
        guard let image = NSImage(contentsOf: url) else {
            status.stringValue = "无法读取这张图片，请选择 PNG 或 JPG 截图。"
            return
        }
        importImage(image, name: url.lastPathComponent)
    }
    func importImage(_ image: NSImage, name: String) {
        guard !captureActive else { return }
        leaveCurrentImage(preservePending: true)
        prepareImage(image, name: name)
        if selectedURL != nil {
            input.string = "请解释这张截图的内容。"
            updateControls()
            window.makeFirstResponder(input)
        }
    }
    func prepareImage(_ image: NSImage, name: String) {
        preview.image = image
        imageLabel.stringValue = name
        selectedURL = nil
        pendingImage = true
        lastAnswer = ""
        input.string = ""
        transcript.string = ""
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let data = bitmap.representation(using: .png, properties: [:]) else {
            fail("无法准备这张图片，请重新截图。"); return
        }
        imageLabel.stringValue = "\(name)\n\(bitmap.pixelsWide) × \(bitmap.pixelsHigh)"
        guard data.count <= 20 * 1024 * 1024 else { fail("图片超过 20 MB，请缩小截图范围后提问。"); return }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("screenask-\(UUID().uuidString).png")
        do { try data.write(to: copy, options: .atomic) } catch { fail("无法准备图片，请重新选择。"); return }
        selectedURL = copy
        append(Self.imagePreparedMessage, color: .secondaryLabelColor)
        status.stringValue = ready ? "截图已准备好，尚未发送" : (connectionError ?? "正在连接 Codex…")
        updateControls()
    }
    @objc func pasteImage() {
        guard let image = NSImage(pasteboard: .general) else {
            status.stringValue = "剪贴板里没有图片。按 ⌃⇧⌘4 框选截图，然后点击「粘贴截图」。"
            return
        }
        importImage(image, name: "剪贴板图片")
    }
    @objc func useExample() {
        guard let url = Bundle.main.url(forResource: "example", withExtension: "png") else { return }
        loadImage(url)
        input.string = "请提取报价单中的商品、数量和单价，计算总价，并把备注翻译成中文。"
        updateControls()
    }
    @objc func ask() {
        submitQuestion(input.string)
    }
    func submitQuestion(_ text: String) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready, !captureActive, !question.isEmpty, let file = selectedURL,
              !hasRequest(for: file) else { return }
        if transcript.string == Self.imagePreparedMessage { transcript.string = "" }
        append("你\n", bold: true)
        append(question + "\n\n")
        append("回答\n", bold: true)
        lastAnswer = ""
        input.string = ""
        let queued = runningRequest != nil
        status.stringValue = queued ? "等待上一条回答…" : "正在回答…"
        floatingQuestion?.beginQuestion(question, queued: queued)
        waitingRequests.append(QuestionRequest(file: file, text: question))
        startNextRequest()
        updateControls()
    }
    private func hasRequest(for file: URL?) -> Bool {
        guard let file else { return false }
        return runningRequest?.file == file || waitingRequests.contains(where: { $0.file == file })
    }
    private func startNextRequest() {
        guard ready, !shuttingDown, !busy else { return }
        while !waitingRequests.isEmpty {
            let request = waitingRequests.removeFirst()
            guard let chat = chat(for: request.file) else { continue }
            runningRequest = request
            updateChat(for: request.file) { $0.message = "正在回答…" }
            questionPanel(for: request.file)?.setQueued(false)
            var commandFields = ["id": request.id, "action": "ask", "text": request.text,
                                 "session": request.file.lastPathComponent]
            if chat.pendingImage { commandFields["imagePath"] = request.file.path }
            command(commandFields)
            return
        }
    }
    private func receiveAnswer(_ delta: String, for request: QuestionRequest) {
        updateChat(for: request.file, scroll: true) { chat in
            chat.latestAnswer += delta
            chat.transcript.append(transcriptText(delta))
        }
        questionPanel(for: request.file)?.appendAnswer(delta)
    }
    private func finishRequest(_ request: QuestionRequest, cancelled: Bool = false, error: String? = nil, reloadImage: Bool = false) {
        let wasRunning = runningRequest?.id == request.id
        if wasRunning { runningRequest = nil }
        if chat(for: request.file) != nil {
            let result = error ?? (cancelled ? (wasRunning ? "已停止回答" : "已取消等待") : "已完成，可以继续追问")
            updateChat(for: request.file, scroll: true) { chat in
                if reloadImage || (wasRunning && !cancelled) { chat.pendingImage = reloadImage }
                if (cancelled || error != nil) && chat.mainDraft.isEmpty { chat.mainDraft = request.text }
                chat.message = result
                if cancelled || error != nil {
                    chat.transcript.append(transcriptText("\n\(result)", color: error == nil ? .secondaryLabelColor : .systemRed))
                }
                chat.transcript.append(transcriptText("\n\n"))
            }
            if let error { questionPanel(for: request.file)?.showError(error) }
            else { questionPanel(for: request.file)?.finish(cancelled: cancelled) }
        } else if wasRunning {
            discardFile(request.file)
        }
        if wasRunning { startNextRequest() }
    }
    @objc func cancel() {
        if let selectedURL { cancelRequest(for: selectedURL) }
    }
    private func cancelRequest(for file: URL) {
        if let index = waitingRequests.firstIndex(where: { $0.file == file }) {
            finishRequest(waitingRequests.remove(at: index), cancelled: true)
        } else if let request = runningRequest, request.file == file, !request.cancelling {
            runningRequest?.cancelling = true
            updateChat(for: file) { $0.message = "正在停止…" }
            command(["id": request.id, "action": "cancel", "session": request.file.lastPathComponent])
        }
        updateControls()
    }
    @objc func copyAnswer() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastAnswer, forType: .string)
        status.stringValue = "回答已复制"
    }
    @objc func resetChat() {
        guard !captureActive else { return }
        leaveCurrentImage()
        preview.image = nil
        imageLabel.stringValue = "尚未选择截图"
        pendingImage = false
        lastAnswer = ""
        input.string = ""
        showWelcome()
        status.stringValue = ready ? "已连接当前 Codex 账号" : (connectionError ?? "正在连接 Codex…")
        updateControls()
    }
    @objc func reconnect() {
        let old = backend
        if busy || !waitingRequests.isEmpty {
            failConnection("连接已重启，请重新发送。")
        }
        command(["id": UUID().uuidString, "action": "shutdown"])
        try? backendInput?.close()
        backend = nil
        DispatchQueue.global().asyncAfter(deadline: .now() + 6) {
            if let process = old, process.isRunning { process.terminate() }
        }
        pendingImage = selectedURL != nil
        for id in Array(savedChats.keys) { savedChats[id]?.pendingImage = true }
        startBackend()
    }
    private func discardFile(_ url: URL?) {
        guard let url else { return }
        if ready, !shuttingDown, backend?.isRunning == true {
            command(["id": UUID().uuidString, "action": "forget", "session": url.lastPathComponent])
        }
        try? FileManager.default.removeItem(at: url)
    }
    private func currentChat(transcript: NSMutableAttributedString) -> PinChat {
        PinChat(file: selectedURL, imageLabel: imageLabel.stringValue, mainDraft: input.string, transcript: transcript,
                pendingImage: pendingImage, message: status.stringValue, latestAnswer: lastAnswer)
    }
    private func savedPin(for file: URL) -> UUID? {
        savedChats.first(where: { $0.value.file == file })?.key
    }
    private func chat(for file: URL) -> PinChat? {
        if selectedURL == file, let storage = transcript.textStorage { return currentChat(transcript: storage) }
        return savedPin(for: file).flatMap { savedChats[$0] }
    }
    private func questionPanel(for file: URL) -> FloatingQuestionController? {
        let pin = selectedURL == file ? activePin : savedPin(for: file)
        return pin.flatMap { pinQuestions[$0] }
    }
    private func updateChat(for file: URL, scroll: Bool = false, _ update: (inout PinChat) -> Void) {
        if selectedURL == file, let storage = transcript.textStorage {
            var chat = currentChat(transcript: storage)
            let atEnd = transcript.enclosingScrollView.map {
                transcript.bounds.maxY - $0.documentVisibleRect.maxY < 24
            } ?? true
            update(&chat)
            pendingImage = chat.pendingImage
            status.stringValue = chat.message
            lastAnswer = chat.latestAnswer
            if input.string != chat.mainDraft { input.string = chat.mainDraft }
            if scroll && atEnd { transcript.scrollToEndOfDocument(nil) }
        } else if let id = savedPin(for: file), var chat = savedChats[id] {
            update(&chat)
            savedChats[id] = chat
        }
    }
    private func hidePinQuestion(_ id: UUID) {
        guard let question = pinQuestions[id] else { return }
        let panel = question.panel!
        panel.parent?.removeChildWindow(panel)
        question.hide()
        pinnedImages.setQuestionVisible(false, for: id)
    }
    private func leaveCurrentImage(preservePending: Bool = false) {
        if preservePending && activePin == nil && hasRequest(for: selectedURL) {
            pinSelectedImage()
        }
        if let id = activePin {
            savedChats[id] = currentChat(transcript: NSMutableAttributedString(attributedString: transcript.attributedString()))
            if !hasRequest(for: selectedURL) && floatingQuestion?.hasPersistentAnswer != true { hidePinQuestion(id) }
        } else if let file = selectedURL {
            selectedURL = nil
            cancelRequest(for: file)
            if runningRequest?.file != file { discardFile(file) }
        }
        activePin = nil
        selectedURL = nil
    }
    private func showPinQuestion(_ id: UUID, image: NSImage, state: FloatingQuestionState = .init()) {
        guard let position = pinnedImages.geometry(for: id),
              let parent = pinnedImages.window(for: id) else { return }
        let question: FloatingQuestionController
        if let existing = pinQuestions[id] {
            question = existing
        } else {
            question = FloatingQuestionController(state: state)
            pinQuestions[id] = question
            question.placementObstacles = { [weak self] in
                guard let self else { return [] }
                let answers = self.pinQuestions.compactMap { key, panel in
                    key != id && panel.isVisible ? panel.panel.frame : nil
                }
                return self.pinnedImages.visibleFrames(excluding: id) + answers
            }
            question.onHighlight = { [weak self] in self?.pinnedImages.setHighlighted($0, for: id) }
            let select: () -> Bool = { [weak self] in
                guard let self, !self.captureActive else { return false }
                if self.activePin == id { return true }
                guard self.pinnedImages.window(for: id) != nil else { return false }
                self.selectPin(id, image: image)
                return self.activePin == id
            }
            question.canInteract = select
            question.onSubmit = { [weak self] text in self?.submitQuestion(text) }
            question.onCancel = { [weak self] in
                guard let self, let file = self.activePin == id ? self.selectedURL : self.savedChats[id]?.file else { return }
                self.cancelRequest(for: file)
            }
            question.onCapture = { [weak self] in self?.startCapture() }
            question.onPin = { [weak self] in if select() { self?.pinSelectedImage() } }
            question.onMainWindow = { [weak self] in if select() { self?.showMainWindow() } }
            question.onReconnect = { [weak self] in if select(), self?.ready == false { self?.reconnect() } }
            question.onDismiss = { [weak self] in self?.hidePinQuestion(id) }
        }
        let panel = question.panel!
        if panel.parent !== parent {
            parent.addChildWindow(panel, ordered: .above)
        }
        question.show(rect: position.rect, visibleFrame: position.visibleFrame)
        pinnedImages.setQuestionVisible(true, for: id)
    }
    private func selectPin(_ id: UUID, image: NSImage) {
        guard !captureActive else { return }
        if activePin == id {
            showPinQuestion(id, image: image)
            return
        }
        leaveCurrentImage(preservePending: true)
        activePin = id
        if let chat = savedChats.removeValue(forKey: id) {
            preview.image = image
            selectedURL = chat.file
            imageLabel.stringValue = chat.imageLabel
            input.string = chat.mainDraft
            transcript.textStorage?.setAttributedString(chat.transcript)
            transcript.scrollToEndOfDocument(nil)
            lastAnswer = chat.latestAnswer
            pendingImage = chat.pendingImage
            status.stringValue = chat.message
            showPinQuestion(id, image: image)
        } else {
            // Pin first: even a crop too large for the model remains usable on the desktop.
            showPinQuestion(id, image: image)
            prepareImage(image, name: "置顶截图")
        }
        updateControls()
    }
    func configureCapture() {
        captureController.onComplete = { [weak self] selection in
            guard let self = self else { return }
            self.captureActive = false
            self.applicationBeforeHotKey = nil
            let id = self.pinnedImages.pin(image: selection.image, rect: selection.rect, visibleFrame: selection.visibleFrame)
            self.selectPin(id, image: selection.image)
        }
        captureController.onCancel = { [weak self] in self?.restoreAfterCapture() }
        captureController.onError = { [weak self] failure in
            guard let self = self else { return }
            self.restoreAfterCapture()
            let alert = NSAlert()
            alert.messageText = "暂时无法截图"
            alert.informativeText = failure.message
            if failure.requiresPermissionSettings {
                alert.informativeText += "\n\n需要退出应用时，可先复制回答和保存贴图。"
                alert.addButton(withTitle: "打开录屏设置")
                alert.addButton(withTitle: "稍后")
            } else {
                alert.addButton(withTitle: "知道了")
            }
            let dismiss: (NSApplication.ModalResponse) -> Void = { response in
                guard failure.requiresPermissionSettings, response == .alertFirstButtonReturn,
                      let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture") else { return }
                NSWorkspace.shared.open(url)
            }
            if self.window.isVisible {
                alert.beginSheetModal(for: self.window, completionHandler: dismiss)
            } else {
                NSApp.activate(ignoringOtherApps: true)
                dismiss(alert.runModal())
            }
        }
        pinnedImages.onAsk = { [weak self] id, image, _, _ in self?.selectPin(id, image: image) }
        pinnedImages.onGeometryChange = { [weak self] id, rect, visible in
            self?.pinQuestions[id]?.updateAnchor(rect: rect, visibleFrame: visible)
        }
        pinnedImages.onClose = { [weak self] id in
            guard let self = self else { return }
            self.hidePinQuestion(id)
            self.pinQuestions.removeValue(forKey: id)
            if id == self.activePin {
                self.activePin = nil // Its current conversation is still available in the main window.
                if let file = self.selectedURL, !self.shuttingDown { self.cancelRequest(for: file) }
            } else if let file = self.savedChats.removeValue(forKey: id)?.file {
                if !self.shuttingDown { self.cancelRequest(for: file) }
                if self.runningRequest?.file != file || self.shuttingDown { self.discardFile(file) }
            }
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "ScreenAsk 截图与贴图")
        item.button?.toolTip = "ScreenAsk · 截图与贴图"
        let menu = NSMenu()
        for (title, action) in [("截图提问", #selector(startCapture)), ("打开主窗口", #selector(showMainWindow)), ("关闭全部贴图", #selector(closePins))] {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
        }
        menu.addItem(.separator())
        retryHotKeyItem.target = self
        retryHotKeyItem.action = #selector(enableCaptureHotKey)
        menu.addItem(retryHotKeyItem)
        menu.addItem(withTitle: "退出 ScreenAsk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        item.menu = menu
        statusItem = item
        captureHotKey.onPress = { [weak self] in
            guard let self, !self.captureActive, !self.shuttingDown,
                  NSApp.modalWindow == nil, !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
            let front = NSWorkspace.shared.frontmostApplication
            if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                self.applicationBeforeHotKey = front
            }
            self.startCapture()
        }
        enableCaptureHotKey()
    }
    @objc func enableCaptureHotKey() {
        let result = captureHotKey.register()
        let enabled = result == 0
        retryHotKeyItem.isHidden = enabled
        statusItem?.menu?.items.first?.title = enabled ? "截图提问（F2）" : "截图提问（F2 暂不可用）"
        captureHint.stringValue = enabled
            ? "按 F2 框选，截图会自动置顶。在贴图右下角输入问题，按回车发送。"
            : "F2 暂不可用。可点击「截图」，或在释放 F2 后从菜单栏重新启用。"
    }
    @objc func startCapture() {
        guard !captureActive, !shuttingDown, NSApp.modalWindow == nil,
              !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
        restoreMainAfterCapture = window.isVisible
        restoreFloatingAfterCapture = floatingQuestion?.isVisible == true
        captureActive = true
        window.orderOut(nil)
        // ScreenCaptureKit excludes our windows. Visible answers can stay with their pins.
        updateControls()
        // Let the menu and app windows disappear before freezing the displays.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.captureController.start() }
    }
    func restoreAfterCapture() {
        captureActive = false
        let previous = applicationBeforeHotKey
        applicationBeforeHotKey = nil
        if restoreMainAfterCapture {
            if restoreFloatingAfterCapture { window.orderFront(nil) } else { showMainWindow() }
        }
        if restoreFloatingAfterCapture, let id = activePin, let image = preview.image {
            showPinQuestion(id, image: image)
        }
        if let previous, !previous.isTerminated { previous.activate() }
        updateControls()
    }
    @objc func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
    @objc func pinSelectedImage() {
        guard let image = preview.image else { return }
        let position = activePin.flatMap { pinnedImages.geometry(for: $0) }
        guard let visible = position?.visibleFrame ?? window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let scale = min(1, min(visible.width * 0.6 / max(image.size.width, 1), visible.height * 0.6 / max(image.size.height, 1)))
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = position?.rect.offsetBy(dx: 20, dy: -20) ?? NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        let id = pinnedImages.pin(image: image, rect: rect, visibleFrame: visible)
        if activePin == nil {
            // An imported image already has an active model session. Adopt it without resetting its history.
            activePin = id
            let state = FloatingQuestionState(latestAnswer: lastAnswer, showsAnswer: !lastAnswer.isEmpty)
            showPinQuestion(id, image: image, state: state)
            if let request = runningRequest, request.file == selectedURL {
                floatingQuestion?.beginQuestion(request.text)
                floatingQuestion?.appendAnswer(lastAnswer)
            } else if let request = waitingRequests.first(where: { $0.file == selectedURL }) {
                floatingQuestion?.beginQuestion(request.text, queued: true)
            }
            updateControls()
        }
    }
    @objc func closePins() { pinnedImages.closeAll() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === window {
            window.orderOut(nil)
            NSApp.setActivationPolicy(.accessory)
            return false
        }
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        shuttingDown = true
        captureHotKey.unregister()
        captureController.cancel()
        let files = Set([selectedURL, runningRequest?.file].compactMap { $0 } +
                        waitingRequests.map(\.file) + savedChats.values.compactMap(\.file))
        pinnedImages.closeAll()
        command(["id": UUID().uuidString, "action": "shutdown"])
        try? backendInput?.close()
        for file in files { discardFile(file) }
    }
}

@main
enum ScreenAskApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
