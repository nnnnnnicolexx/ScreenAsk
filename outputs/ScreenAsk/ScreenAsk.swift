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
        if !hasMarkedText(), event.modifierFlags.contains(.command), (event.keyCode == 36 || event.keyCode == 76) {
            submit?()
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate {
    var window: NSWindow!
    var workbench: WorkbenchView?
    let preview = PreviewView(frame: .zero)
    let imageLabel = NSTextField(wrappingLabelWithString: "尚未选择截图")
    let status = NSTextField(labelWithString: "正在连接 Codex…")
    let transcript = NSTextView()
    let input = Composer()
    let sendButton = NSButton(title: "发送", target: nil, action: nil)
    let stopButton = NSButton(title: "停止", target: nil, action: nil)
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
    private var completedTurns: [FloatingQuestionState] = []
    private struct ModelRequest {
        enum Content {
            case question(String, translationContext: String?)
            case translation(UUID, TranslationLanguage)
        }
        let id = UUID().uuidString
        let file: URL
        let content: Content
        var cancelling = false
        var receivedAnswer = false
        var historyRecordID: UUID?
        var historyAnswer = ""

        var question: String? {
            if case .question(let text, _) = content { return text }
            return nil
        }
    }
    // The backend handles one request at a time. Selection and capture never own that request.
    private var runningRequest: ModelRequest?
    private var waitingRequests: [ModelRequest] = []
    var busy: Bool { runningRequest != nil }
    var currentID: String { runningRequest?.id ?? "" }
    var shuttingDown = false
    private var connectionError: String?
    private var recoveringAccount = false
    private var recoveryAttempts = 0
    private var recoveryTask: Task<Void, Never>?
    let captureController = CaptureController()
    let captureHotKey = CaptureHotKey()
    let togglePinsHotKey = CaptureHotKey(.togglePins)
    let undoPinHotKey = CaptureHotKey(.undoClose)
    private let pinUndo = PinUndoToast()
    private let statusPopover = NSPopover()
    private let statusPins = StatusPinsPopover()
    private var historyStore: HistoryStore?
    private var historyWindow: HistoryWindowController?
    private var historyRecordIDs: [URL: UUID] = [:]
    private var historyWarning: String?
    private(set) var captureHotKeyAvailable = false
    private var pinsHidden = false
    private enum PinPanel { case question, translation }
    private var pinPanels: [UUID: PinPanel] = [:]
    private var hiddenPanels: [UUID: PinPanel] = [:]
    var applicationBeforeHotKey: NSRunningApplication?
    let pinnedImages = PinnedImageController()
    var pinQuestions: [UUID: FloatingQuestionController] = [:]
    private var pinTranslations: [UUID: FloatingTranslationController] = [:]
    private var translationFollowUps: Set<UUID> = []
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
        var completedTurns: [FloatingQuestionState]
    }
    var activePin: UUID?
    var savedChats: [UUID: PinChat] = [:]
    var statusItem: NSStatusItem?
    var captureActive = false
    private var captureTranslation: TranslationLanguage?
    private var translationModeDeadline: ContinuousClock.Instant?
    private var captureModeExpiration: Task<Void, Never>?
    private var usesTranslationMode: Bool {
        translationModeDeadline.map { ContinuousClock.now < $0 } ?? false
    }
    var restoreMainAfterCapture = false
    var restoreFloatingAfterCapture = false
    private var restoreHistoryAfterCapture = false
    private static let imagePreparedMessage = "截图已准备好。输入问题后点击发送。"
    private static let answerCopy = NSAttributedString.Key("ScreenAskAnswerCopy")
    private static let translationConsentKey = "ScreenAsk.HasConfirmedScreenshotTranslation"
    private static let translationLanguageKey = "ScreenAsk.DefaultTranslationLanguage"
    private var translationLanguage: TranslationLanguage {
        UserDefaults.standard.string(forKey: Self.translationLanguageKey)
            .flatMap(TranslationLanguage.init(rawValue:)) ?? .simplifiedChinese
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureHistory()
        buildMenu()
        buildWindow()
        configureCapture()
        startBackend()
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
        let captureItem = captureSubmenu.addItem(withTitle: "按当前模式截图", action: #selector(startCapture), keyEquivalent: "2")
        captureItem.keyEquivalentModifierMask = [.command, .shift]
        captureItem.target = self
        let questionItem = captureSubmenu.addItem(withTitle: "截图提问", action: #selector(startQuestionCapture), keyEquivalent: "")
        questionItem.target = self
        let translateItem = captureSubmenu.addItem(withTitle: "截图翻译", action: #selector(startTranslationCapture), keyEquivalent: "")
        translateItem.target = self
        let pinItem = captureSubmenu.addItem(withTitle: "贴图置顶", action: #selector(pinSelectedImage), keyEquivalent: "")
        pinItem.target = self
        let reset = captureSubmenu.addItem(withTitle: "新建问答", action: #selector(resetChat), keyEquivalent: "")
        reset.target = self
        let open = captureSubmenu.addItem(withTitle: "打开主窗口", action: #selector(showMainWindow), keyEquivalent: "0")
        open.target = self
        let history = captureSubmenu.addItem(withTitle: "每日记录", action: #selector(showHistoryWindow), keyEquivalent: "")
        history.target = self
        let toggle = captureSubmenu.addItem(withTitle: "隐藏或显示全部贴图", action: #selector(toggleAllPins), keyEquivalent: "h")
        toggle.keyEquivalentModifierMask = [.command, .option]
        toggle.target = self
        captureMenu.submenu = captureSubmenu
        main.addItem(captureMenu)
        let edit = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        let copy = editMenu.addItem(withTitle: "复制最新回答", action: #selector(copyAnswer), keyEquivalent: "")
        copy.target = self
        edit.submenu = editMenu
        main.addItem(edit)
        NSApp.mainMenu = main
    }
    func buildWindow() { buildWorkbench() }
    func showWelcome() {
        transcript.string = "按 F2 框选屏幕，或从左侧导入图片。\n\n在贴图旁直接提问。打开主窗口后，可以查看同一张图的完整对话。"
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
        style.lineSpacing = 5.5
        style.paragraphSpacing = 5
        return NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14.5, weight: bold ? .semibold : .regular), .foregroundColor: color, .paragraphStyle: style])
    }
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard textView === transcript, let storage = transcript.textStorage, charIndex < storage.length,
              let answer = storage.attribute(Self.answerCopy, at: charIndex, effectiveRange: nil) as? String else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(answer, forType: .string)
        status.stringValue = "回答已复制"
        return true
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
            // Let stdout deliver a final account event before using the generic exit message.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                guard let self = self, self.backend === process, !self.shuttingDown else { return }
                if self.recoveringAccount {
                    self.recoverAccountConnection(self.connectionError ?? "暂时无法连接 Codex，将自动重试。")
                } else if self.connectionError == nil {
                    self.failConnection("连接已关闭，请点击「重新连接」。")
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
                let recovered = recoveringAccount
                recoveringAccount = false
                recoveryAttempts = 0
                recoveryTask?.cancel()
                recoveryTask = nil
                ready = true
                connectionError = nil
                status.stringValue = recovered ? "已连接当前 Codex 账号，可以重试" :
                    selectedURL == nil ? "已连接当前 Codex 账号" : "截图已准备好，可以提问"
                retryButton.isHidden = true
                startNextRequest()
            case "connection":
                recoverAccountConnection(object["message"] as? String ?? "Codex 登录状态有变，正在重新连接。")
            case "delta":
                guard let request = runningRequest, object["id"] as? String == currentID,
                      !request.cancelling, let delta = object["text"] as? String else { continue }
                receiveAnswer(delta, for: request)
            case "done":
                guard let request = runningRequest, object["id"] as? String == currentID else { continue }
                let cancelled = object["cancelled"] as? Bool == true
                let finalText = object["text"] as? String
                if request.question != nil, !request.cancelling, !cancelled, !request.receivedAnswer, let text = finalText {
                    receiveAnswer(text, for: request)
                }
                finishRequest(request, cancelled: cancelled || request.cancelling, reloadImage: cancelled, finalText: finalText)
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
            if !shuttingDown {
                if recoveringAccount { recoverAccountConnection("暂时无法连接 Codex，将自动重试。") }
                else { failConnection("连接中断，请点击「重新连接」。") }
            }
        }
    }
    private func recoverAccountConnection(_ message: String) {
        guard !shuttingDown else { return }
        recoveringAccount = true
        translationFollowUps.removeAll()
        // Pending photos and prompts stay on their pins until the user retries with the current login.
        failConnection(message)
        stopBackend()
        requireImagesOnReconnect()
        guard recoveryTask == nil else { return }
        let delays = [1, 3, 10, 30, 60]
        let delay = delays[recoveryAttempts]
        recoveryAttempts = min(recoveryAttempts + 1, delays.count - 1)
        recoveryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            guard let self, !self.shuttingDown, self.recoveringAccount else { return }
            self.recoveryTask = nil
            self.startBackend()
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
        let request = request(for: selectedURL)
        let isGenerating = request != nil && request?.id == runningRequest?.id
        sendButton.isEnabled = ready && request == nil && !captureActive && selectedURL != nil &&
            !input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        imageButtons.forEach { $0.isEnabled = !captureActive }
        stopButton.isHidden = request == nil
        stopButton.title = isGenerating ? (request?.question != nil ? "停止回答" : "停止翻译") : "取消等待"
        stopButton.isEnabled = !isGenerating || runningRequest?.cancelling != true
        if request != nil || (!ready && connectionError == nil) { spinner.startAnimation(nil) }
        else { spinner.stopAnimation(nil) }
        for (id, question) in pinQuestions {
            let selected = id == activePin
            let file = selected ? selectedURL : savedChats[id]?.file
            let message = ready ? (selected ? status.stringValue : (savedChats[id]?.message ?? "")) :
                (connectionError ?? "正在连接 Codex…")
            let stopping = file != nil && runningRequest?.file == file && runningRequest?.cancelling == true
            let request = self.request(for: file)
            question.setState(ready: ready && file != nil, busy: request?.question != nil,
                              message: message, blocked: captureActive || (request != nil && request?.question == nil), stopping: stopping)
        }
        for translation in pinTranslations.values { translation.setConnectionError(connectionError) }
        updatePinLists()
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
        completedTurns.removeAll()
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
            status.stringValue = "剪贴板里没有图片。按 ⌃⇧⌘4 截图后，可在此按 ⌘V 粘贴。"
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
        append("ScreenAsk\n", bold: true)
        lastAnswer = ""
        input.string = ""
        let queued = runningRequest != nil
        status.stringValue = queued ? "等待上一条回答…" : "正在回答…"
        floatingQuestion?.beginQuestion(question, queued: queued)
        let context = activePin.flatMap { translationFollowUps.contains($0) ? pinTranslations[$0]?.translatedText : nil }
        var request = ModelRequest(file: file, content: .question(question, translationContext: context))
        beginHistory(for: &request)
        waitingRequests.append(request)
        startNextRequest()
        updateControls()
    }
    private func hasRequest(for file: URL?) -> Bool {
        request(for: file) != nil
    }
    private func request(for file: URL?) -> ModelRequest? {
        guard let file else { return nil }
        if runningRequest?.file == file { return runningRequest }
        return waitingRequests.first { $0.file == file }
    }
    private func startNextRequest() {
        guard ready, !shuttingDown, !busy else { return }
        while let index = waitingRequests.firstIndex(where: { request in
            guard let id = pinID(for: request.file) else { return true }
            return !pinUndo.contains(id)
        }) {
            let request = waitingRequests.remove(at: index)
            guard let chat = chat(for: request.file) else {
                finishHistory(for: request, cancelled: true, error: nil, finalText: nil)
                continue
            }
            runningRequest = request
            switch request.content {
            case .question(let question, let translationContext):
                updateChat(for: request.file) { $0.message = "正在回答…" }
                questionPanel(for: request.file)?.setQueued(false)
                var fields = ["id": request.id, "action": "ask", "text": question,
                              "session": request.file.lastPathComponent]
                if chat.pendingImage {
                    fields["imagePath"] = request.file.path
                    if let context = historyContext(for: request) { fields["historyContext"] = context }
                }
                if let translationContext, !translationContext.isEmpty { fields["translationContext"] = translationContext }
                command(fields)
            case .translation(let id, let language):
                pinTranslations[id]?.setQueued(false)
                command(["id": request.id, "action": "translate", "imagePath": request.file.path,
                         "language": language.rawValue])
            }
            return
        }
    }
    private func receiveAnswer(_ delta: String, for request: ModelRequest) {
        guard !delta.isEmpty else { return }
        runningRequest?.historyAnswer += delta
        if case .translation(let id, _) = request.content {
            pinTranslations[id]?.append(delta)
            return
        }
        runningRequest?.receivedAnswer = true
        updateChat(for: request.file, scroll: true) { chat in
            chat.latestAnswer += delta
            chat.transcript.append(transcriptText(delta))
        }
        questionPanel(for: request.file)?.appendAnswer(delta)
    }
    private func finishRequest(_ request: ModelRequest, cancelled: Bool = false, error: String? = nil,
                               reloadImage: Bool = false, finalText: String? = nil) {
        let wasRunning = runningRequest?.id == request.id
        let archivedRequest = wasRunning ? runningRequest ?? request : request
        finishHistory(for: archivedRequest, cancelled: cancelled, error: error, finalText: finalText)
        if wasRunning { runningRequest = nil }
        if case .translation(let id, _) = request.content {
            pinTranslations[id]?.finish(cancelled: cancelled, error: error, finalText: finalText)
            if wasRunning && chat(for: request.file) == nil { discardFile(request.file) }
        } else if let question = request.question, chat(for: request.file) != nil {
            let result = error ?? (cancelled ? (wasRunning ? "已停止回答" : "已取消等待") : "已完成，可以继续追问")
            updateChat(for: request.file, scroll: true) { chat in
                if reloadImage || (wasRunning && !cancelled) { chat.pendingImage = reloadImage }
                if (cancelled || error != nil) && chat.mainDraft.isEmpty { chat.mainDraft = question }
                chat.message = result
                let length = chat.latestAnswer.utf16.count
                if length > 0, length <= chat.transcript.length {
                    if !recoveringAccount {
                        chat.completedTurns.append(FloatingQuestionState(latestQuestion: question,
                                                                        latestAnswer: chat.latestAnswer, showsAnswer: true))
                    }
                    chat.transcript.replaceCharacters(in: NSRange(location: chat.transcript.length - length, length: length),
                                                      with: renderAnswerMarkdown(chat.latestAnswer, bodySize: 14.5))
                    let copyStyle = NSMutableParagraphStyle()
                    copyStyle.alignment = .right
                    let copy = NSAttributedString(string: "复制回答", attributes: [
                        .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                        .link: "screenask:copy-answer", Self.answerCopy: chat.latestAnswer, .paragraphStyle: copyStyle
                    ])
                    chat.transcript.append(transcriptText("\n"))
                    chat.transcript.append(copy)
                }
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
            switch request.content {
            case .question:
                updateChat(for: file) { $0.message = "正在停止…" }
                command(["id": request.id, "action": "cancel", "session": request.file.lastPathComponent])
            case .translation(let id, _):
                pinTranslations[id]?.setStopping()
                command(["id": request.id, "action": "cancel"])
            }
        }
        updateControls()
    }
    @objc func copyAnswer() {
        guard !lastAnswer.isEmpty else { return }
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
        completedTurns.removeAll()
        input.string = ""
        showWelcome()
        status.stringValue = ready ? "已连接当前 Codex 账号" : (connectionError ?? "正在连接 Codex…")
        updateControls()
    }
    @objc func reconnect() {
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveryAttempts = 0
        if busy || !waitingRequests.isEmpty {
            failConnection("连接已重启，请重新发送。")
        }
        stopBackend()
        requireImagesOnReconnect()
        startBackend()
    }
    private func stopBackend() {
        let old = backend
        backend = nil
        try? backendInput?.close()
        backendInput = nil
        buffer = Data()
        if let old {
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
                if old.isRunning { old.terminate() }
            }
        }
    }
    private func requireImagesOnReconnect() {
        pendingImage = selectedURL != nil
        for id in Array(savedChats.keys) { savedChats[id]?.pendingImage = true }
    }
    private func discardFile(_ url: URL?) {
        guard let url else { return }
        historyRecordIDs.removeValue(forKey: url)
        if ready, !shuttingDown, backend?.isRunning == true {
            command(["id": UUID().uuidString, "action": "forget", "session": url.lastPathComponent])
        }
        try? FileManager.default.removeItem(at: url)
    }
    private func currentChat(transcript: NSMutableAttributedString) -> PinChat {
        PinChat(file: selectedURL, imageLabel: imageLabel.stringValue, mainDraft: input.string, transcript: transcript,
                pendingImage: pendingImage, message: status.stringValue, latestAnswer: lastAnswer, completedTurns: completedTurns)
    }
    private func savedPin(for file: URL) -> UUID? {
        savedChats.first(where: { $0.value.file == file })?.key
    }
    private func pinID(for file: URL) -> UUID? {
        selectedURL == file ? activePin : savedPin(for: file)
    }
    private func chat(for file: URL) -> PinChat? {
        if selectedURL == file, let storage = transcript.textStorage { return currentChat(transcript: storage) }
        return savedPin(for: file).flatMap { savedChats[$0] }
    }
    private func questionPanel(for file: URL) -> FloatingQuestionController? {
        pinID(for: file).flatMap { pinQuestions[$0] }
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
            completedTurns = chat.completedTurns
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
        pinnedImages.setQuestionVisible(pinTranslations[id]?.isVisible == true, for: id)
    }

    private func hidePinTranslation(_ id: UUID) {
        guard let translation = pinTranslations[id] else { return }
        translation.panel.parent?.removeChildWindow(translation.panel)
        translation.hide()
        pinnedImages.setQuestionVisible(pinQuestions[id]?.isVisible == true, for: id)
    }

    private func placementObstacles(for id: UUID) -> [NSRect] {
        let answers = pinQuestions.compactMap { key, answer in
            key != id && answer.isVisible ? answer.panel.frame : nil
        }
        let translations = pinTranslations.compactMap { key, translation in
            key != id && translation.isVisible ? translation.panel.frame : nil
        }
        return pinnedImages.visibleFrames(excluding: id) + answers + translations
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
    private func showPinQuestion(_ id: UUID, image: NSImage) {
        guard let position = pinnedImages.geometry(for: id),
              let parent = pinnedImages.window(for: id) else { return }
        hidePinTranslation(id)
        let question: FloatingQuestionController
        var initialRequest: ModelRequest?
        if let existing = pinQuestions[id] {
            question = existing
        } else {
            // A fresh pin opens before its image file is ready. Only restore history owned by its file.
            let file = file(for: id)
            let turns = file.flatMap { chat(for: $0)?.completedTurns } ?? []
            question = FloatingQuestionController(state: turns.last ?? .init(), history: Array(turns.dropLast()))
            initialRequest = request(for: file)
            pinQuestions[id] = question
            question.placementObstacles = { [weak self] in self?.placementObstacles(for: id) ?? [] }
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
            question.onTranslate = { [weak self] in self?.openPinTranslation(id, image: image) }
            question.hasTranslationPanel = { [weak self] in self?.pinTranslations[id] != nil }
        }
        let panel = question.panel!
        if panel.parent !== parent {
            parent.addChildWindow(panel, ordered: .above)
        }
        question.show(rect: position.rect, visibleFrame: position.visibleFrame)
        if let initialRequest, let text = initialRequest.question {
            let queued = initialRequest.id != runningRequest?.id
            question.beginQuestion(text, queued: queued)
            if !queued, let answer = chat(for: initialRequest.file)?.latestAnswer { question.appendAnswer(answer) }
        }
        pinPanels[id] = .question
        pinnedImages.setQuestionVisible(true, for: id)
    }
    private func selectPin(_ id: UUID, image: NSImage, showQuestion: Bool = true) {
        guard !captureActive else { return }
        if activePin == id {
            if showQuestion { showPinQuestion(id, image: image) }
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
            completedTurns = chat.completedTurns
            pendingImage = chat.pendingImage
            status.stringValue = chat.message
            if showQuestion { showPinQuestion(id, image: image) }
        } else {
            // Pin first: even a crop too large for the model remains usable on the desktop.
            if showQuestion { showPinQuestion(id, image: image) }
            prepareImage(image, name: "置顶截图")
        }
        updateControls()
    }

    private func openPinTranslation(_ id: UUID, image: NSImage, language: TranslationLanguage? = nil,
                                    restoredText: String? = nil) {
        guard !captureActive, let position = pinnedImages.geometry(for: id),
              let parent = pinnedImages.window(for: id) else { return }
        // A pin already owns an image and any earlier questions, even when selected elsewhere.
        if activePin != id && savedChats[id] == nil { selectPin(id, image: image, showQuestion: false) }
        hidePinQuestion(id)
        let previous = pinTranslations[id]
        let target = language ?? translationLanguage
        let translation = previous ?? FloatingTranslationController(language: target)
        if previous == nil {
            pinTranslations[id] = translation
            if let restoredText { translation.restore(language: target, text: restoredText) }
            translation.placementObstacles = { [weak self] in self?.placementObstacles(for: id) ?? [] }
            translation.onHighlight = { [weak self] in self?.pinnedImages.setHighlighted($0, for: id) }
            translation.onStart = { [weak self] in self?.submitTranslation(for: id, language: $0) }
            translation.onCancel = { [weak self] in
                guard let self, let file = self.file(for: id),
                      let request = self.request(for: file), request.question == nil else { return }
                self.cancelRequest(for: file)
            }
            translation.onDismiss = { [weak self] in self?.hidePinTranslation(id) }
            translation.onReturnToQuestion = { [weak self] in
                self?.translationFollowUps.remove(id)
                self?.selectPin(id, image: image)
            }
            translation.onFollowUp = { [weak self] in
                guard let self, !self.captureActive else { return }
                self.selectPin(id, image: image)
                self.translationFollowUps.insert(id)
                self.pinQuestions[id]?.composeFollowUp()
            }
            translation.onReconnect = { [weak self] in
                if self?.connectionError != nil { self?.reconnect() }
            }
            translation.onMainWindow = { [weak self] in
                guard let self, !self.captureActive else { return }
                self.selectPin(id, image: image, showQuestion: false)
                self.showMainWindow()
            }
        }
        if translation.panel.parent !== parent { parent.addChildWindow(translation.panel, ordered: .above) }
        translation.show(rect: position.rect, visibleFrame: position.visibleFrame)
        pinPanels[id] = .translation
        pinnedImages.setQuestionVisible(true, for: id)
        if previous == nil && restoredText == nil {
            if file(for: id) == nil {
                translation.finish(error: "无法准备这张截图，请缩小范围后重新框选。")
            } else if UserDefaults.standard.bool(forKey: Self.translationConsentKey) {
                submitTranslation(for: id, language: target)
            }
        }
    }

    private func file(for id: UUID) -> URL? {
        id == activePin ? selectedURL : savedChats[id]?.file
    }

    private func activePins() -> [PinSnapshot] {
        pinnedImages.snapshots.filter { !pinUndo.contains($0.id) }
    }

    private func updatePinLists(includeStatus: Bool = false) {
        let pins = activePins()
        let queued = waitingRequests.filter { request in
            pinID(for: request.file).map { !pinUndo.contains($0) } ?? true
        }
        let rows = pins.map { pin -> PinListItem in
            let question = pinQuestions[pin.id]
            let translation = pinTranslations[pin.id]
            let file = file(for: pin.id)
            let task = request(for: file)
            let turns = pin.id == activePin ? completedTurns : savedChats[pin.id]?.completedTurns ?? []
            let title = task?.question ?? question?.latestQuestion ?? turns.last?.latestQuestion ?? ""
            let canReopen = !turns.isEmpty || translation?.hasTranslation == true
            let condition: String
            if let task {
                if task.id == runningRequest?.id { condition = task.question == nil ? "翻译中…" : "生成中…" }
                else { condition = "排队中" }
            } else if pinPanels[pin.id] == .translation, translation?.hasTranslation == true {
                condition = "已翻译"
            } else if !turns.isEmpty {
                condition = "已回答 · \(turns.count)轮"
            } else if pinPanels[pin.id] == .translation, translation?.hasError == true {
                condition = "翻译未完成"
            } else if question?.hasError == true {
                condition = "回答未完成"
            } else {
                condition = canReopen ? "已回答" : "仅贴图"
            }
            if let question {
                if question.pinNumber != pin.number {
                    question.pinNumber = pin.number
                    question.pinAccent = PinAccent.color(for: pin.number)
                }
                question.showsPinNumber = pinnedImages.showsNumber(for: pin.id)
                if let index = queued.firstIndex(where: { $0.file == file }) {
                    question.setQueueAhead(index + (runningRequest == nil ? 0 : 1))
                }
            }
            translation?.pinNumber = pin.number
            translation?.showsPinNumber = pinnedImages.showsNumber(for: pin.id)
            pinnedImages.setContentState(condition, canReopen: canReopen, for: pin.id)
            return PinListItem(id: pin.id, number: pin.number, image: pin.image,
                               title: title.isEmpty ? (translation == nil ? "仅贴图" : "截图翻译") : title,
                               status: condition)
        }
        workbench?.updatePins(rows, selected: activePin)
        workbench?.refresh(ready: ready, disconnected: connectionError != nil, hasPin: activePin != nil)
        if includeStatus || statusPopover.isShown { refreshStatusPopover(rows: rows) }
    }

    private func refreshStatusPopover(rows: [PinListItem]) {
        let screen = statusItem?.button?.window?.screen ?? NSScreen.screens.first
        let current = rows.filter { pinnedImages.window(for: $0.id)?.screen == screen }
        statusPins.refresh(items: current, totalCount: rows.count, ready: ready, disconnected: connectionError != nil,
                           hidden: pinsHidden, hotKeyAvailable: captureHotKeyAvailable, target: translationLanguage,
                           translationMode: usesTranslationMode)
        statusPopover.contentSize = statusPins.preferredContentSize
    }

    func selectWorkbenchPin(_ id: UUID) {
        guard let pin = activePins().first(where: { $0.id == id }) else { return }
        selectPin(id, image: pin.image, showQuestion: false)
        updateControls()
    }

    private func reopenPinPanel(_ id: UUID) {
        guard let pin = activePins().first(where: { $0.id == id }) else { return }
        if pinPanels[id] == .translation {
            openPinTranslation(id, image: pin.image)
        } else {
            selectPin(id, image: pin.image)
        }
    }

    private func setPinDisplayed(_ displayed: Bool, id: UUID) {
        if displayed {
            pinnedImages.setDisplayed(true, for: id)
            if let position = pinnedImages.geometry(for: id), let previous = hiddenPanels.removeValue(forKey: id) {
                switch previous {
                case .question: pinQuestions[id]?.show(rect: position.rect, visibleFrame: position.visibleFrame, focus: false)
                case .translation: pinTranslations[id]?.show(rect: position.rect, visibleFrame: position.visibleFrame)
                }
            }
        } else {
            if pinQuestions[id]?.isVisible == true {
                hiddenPanels[id] = .question
                pinQuestions[id]?.hide()
            } else if pinTranslations[id]?.isVisible == true {
                hiddenPanels[id] = .translation
                pinTranslations[id]?.hide()
            }
            pinnedImages.setDisplayed(false, for: id)
        }
    }

    @objc private func toggleAllPins() {
        guard !captureActive, !activePins().isEmpty else { return }
        setAllPinsHidden(!pinsHidden)
    }

    private func setAllPinsHidden(_ hidden: Bool) {
        guard hidden != pinsHidden else { return }
        pinsHidden = hidden
        for pin in activePins() { setPinDisplayed(!hidden, id: pin.id) }
        updateControls()
    }

    private func requestClosePin(_ id: UUID) {
        guard let pin = activePins().first(where: { $0.id == id }) else { return }
        let turns = id == activePin ? completedTurns : savedChats[id]?.completedTurns ?? []
        let shouldOfferUndo = !turns.isEmpty || hasRequest(for: file(for: id)) || pinQuestions[id]?.hasPersistentAnswer == true ||
            pinTranslations[id]?.hasTranslation == true
        guard shouldOfferUndo else { pinnedImages.close(id); return }
        setPinDisplayed(false, id: id)
        pinUndo.show(for: id, number: pin.number)
        updateControls()
    }

    private func configurePinUndo() {
        pinUndo.onUndo = { [weak self] id in
            guard let self else { return }
            if !self.pinsHidden { self.setPinDisplayed(true, id: id) }
            self.startNextRequest()
            self.updateControls()
        }
        pinUndo.onExpire = { [weak self] ids in
            guard let self else { return }
            for id in ids { self.pinnedImages.close(id) }
            self.startNextRequest()
            self.updateControls()
        }
        pinUndo.onAvailabilityChange = { [weak self] available in
            guard let self else { return }
            if available { _ = self.undoPinHotKey.register() }
            else { self.undoPinHotKey.unregister() }
        }
        undoPinHotKey.onPress = { [weak self] in self?.pinUndo.undoLatest() }
    }

    private func configureStatusPopover() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "ScreenAsk 截图与贴图")
        item.button?.toolTip = "ScreenAsk · 截图与贴图"
        item.button?.target = self
        item.button?.action = #selector(toggleStatusPopover)
        statusItem = item
        statusPopover.behavior = .transient
        statusPopover.contentViewController = statusPins
        statusPins.onCapture = { [weak self] in self?.startQuestionCapture() }
        statusPins.onTranslate = { [weak self] in self?.startTranslationCapture() }
        statusPins.onReconnect = { [weak self] in self?.reconnect() }
        statusPins.onRetryHotKey = { [weak self] in self?.enableCaptureHotKey() }
        statusPins.onLanguage = { [weak self] target in
            UserDefaults.standard.set(target.rawValue, forKey: Self.translationLanguageKey)
            self?.updatePinLists()
        }
        statusPins.onLocate = { [weak self] id in
            self?.statusPopover.close()
            self?.setAllPinsHidden(false)
            self?.pinnedImages.locate(id)
        }
        statusPins.onClosePin = { [weak self] id in self?.requestClosePin(id) }
        statusPins.onTogglePins = { [weak self] in self?.toggleAllPins() }
        statusPins.onCloseAll = { [weak self] in self?.closePins() }
        statusPins.onMainWindow = { [weak self] in self?.showMainWindow() }
        statusPins.onHistory = { [weak self] in self?.showHistoryWindow() }
        statusPins.onQuit = { NSApp.terminate(nil) }
    }

    @objc private func toggleStatusPopover() {
        if statusPopover.isShown { statusPopover.close() }
        else if let button = statusItem?.button {
            updatePinLists(includeStatus: true)
            statusPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func submitTranslation(for id: UUID, language: TranslationLanguage) {
        guard !captureActive, !shuttingDown, let translation = pinTranslations[id], let file = file(for: id) else { return }
        if let request = request(for: file) {
            if request.question != nil { translation.finish(error: "请等这张图的回答结束后再翻译。") }
            return
        }
        UserDefaults.standard.set(true, forKey: Self.translationConsentKey)
        if recoveringAccount {
            translation.finish(error: connectionError ?? "正在重新连接 Codex。连接后请点「重试」。")
            return
        }
        if !ready && connectionError != nil { reconnect() }
        if let connectionError, !ready {
            translation.finish(error: connectionError)
            return
        }
        translation.begin(language: language, queued: busy || !ready)
        if !ready { translation.setWaitingForConnection() }
        var request = ModelRequest(file: file, content: .translation(id, language))
        beginHistory(for: &request)
        waitingRequests.append(request)
        startNextRequest()
        updateControls()
    }
    func configureCapture() {
        captureController.onComplete = { [weak self] selection in
            guard let self = self else { return }
            self.captureActive = false
            self.restoreHistoryAfterCapture = false
            let translation = self.captureTranslation
            self.captureTranslation = nil
            if translation != nil { self.rememberTranslationMode(true) }
            let previous = self.applicationBeforeHotKey
            self.applicationBeforeHotKey = nil
            self.setAllPinsHidden(false)
            let id = self.pinnedImages.pin(image: selection.image, rect: selection.rect, visibleFrame: selection.visibleFrame)
            if selection.pinOnly {
                if let previous, !previous.isTerminated { previous.activate() }
            } else if let translation {
                self.openPinTranslation(id, image: selection.image, language: translation)
                if let previous, !previous.isTerminated { previous.activate() }
            } else {
                self.selectPin(id, image: selection.image)
            }
            self.updateControls()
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
        pinnedImages.onTranslate = { [weak self] id, image in self?.openPinTranslation(id, image: image) }
        pinnedImages.onReopen = { [weak self] id in self?.reopenPinPanel(id) }
        pinnedImages.onCloseRequested = { [weak self] id in self?.requestClosePin(id) }
        pinnedImages.onHighlightRequest = { [weak self] id, highlighted in
            self?.pinQuestions[id]?.setPinHighlighted(highlighted)
            self?.pinTranslations[id]?.setPinHighlighted(highlighted)
        }
        pinnedImages.onGeometryChange = { [weak self] id, rect, visible in
            self?.pinQuestions[id]?.updateAnchor(rect: rect, visibleFrame: visible)
            self?.pinTranslations[id]?.updateAnchor(rect: rect, visibleFrame: visible)
            self?.updatePinLists()
        }
        pinnedImages.onClose = { [weak self] id in
            guard let self = self else { return }
            self.hidePinQuestion(id)
            self.hidePinTranslation(id)
            self.pinQuestions.removeValue(forKey: id)
            self.pinTranslations.removeValue(forKey: id)
            self.translationFollowUps.remove(id)
            self.pinPanels.removeValue(forKey: id)
            self.hiddenPanels.removeValue(forKey: id)
            if id == self.activePin {
                self.activePin = nil // Its current conversation is still available in the main window.
                if let file = self.selectedURL, !self.shuttingDown { self.cancelRequest(for: file) }
            } else if let file = self.savedChats.removeValue(forKey: id)?.file {
                if !self.shuttingDown { self.cancelRequest(for: file) }
                if self.runningRequest?.file != file || self.shuttingDown { self.discardFile(file) }
            }
            if self.activePins().isEmpty { self.pinsHidden = false }
            if !self.shuttingDown { self.updateControls() }
        }
        configureStatusPopover()
        configurePinUndo()
        togglePinsHotKey.onPress = { [weak self] in self?.toggleAllPins() }
        _ = togglePinsHotKey.register()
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
        captureHotKeyAvailable = captureHotKey.register() == 0
        updatePinLists()
    }
    @objc func startCapture() {
        beginCapture(translation: usesTranslationMode ? translationLanguage : nil)
    }
    @objc func startQuestionCapture() {
        beginCapture(translation: nil)
    }
    @objc func startTranslationCapture() {
        beginCapture(translation: translationLanguage)
    }
    private func rememberTranslationMode(_ enabled: Bool) {
        captureModeExpiration?.cancel()
        captureModeExpiration = nil
        translationModeDeadline = nil
        guard enabled else { return }
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        translationModeDeadline = deadline
        captureModeExpiration = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) }
            catch { return }
            guard let self, self.translationModeDeadline == deadline else { return }
            self.translationModeDeadline = nil
            self.captureModeExpiration = nil
            self.updatePinLists()
        }
    }

    // History belongs to the screenshot file's conversation, independent of visible pins.
    private func configureHistory() {
        do {
            let store = try HistoryStore()
            historyStore = store
            historyWarning = nil
            store.onChange = { [weak self] in self?.historyWindow?.refresh() }
        } catch {
            reportHistoryError(error)
        }
    }

    private func reportHistoryError(_ error: Error) {
        historyWarning = "部分历史记录未能保存：\(error.localizedDescription)"
        historyWindow?.storageWarning = historyWarning
        historyWindow?.refresh()
    }

    private func beginHistory(for request: inout ModelRequest) {
        guard let historyStore else { return }
        let id = historyRecordIDs[request.file] ?? UUID()
        let turn: HistoryTurn
        switch request.content {
        case .question(let question, _):
            turn = HistoryTurn(id: request.id, kind: .question, question: question, language: nil,
                               date: Date(), answer: "", status: .pending, error: nil)
        case .translation(_, let language):
            turn = HistoryTurn(id: request.id, kind: .translation, question: "翻译成\(language.title)",
                               language: language.rawValue, date: Date(), answer: "", status: .pending, error: nil)
        }
        historyRecordIDs[request.file] = id
        do {
            try historyStore.begin(recordID: id, imageFile: request.file,
                                   imageName: chat(for: request.file)?.imageLabel ?? "截图", turn: turn)
            request.historyRecordID = id
        } catch {
            reportHistoryError(error)
        }
    }

    private func finishHistory(for request: ModelRequest, cancelled: Bool, error: String?, finalText: String?) {
        guard let historyStore, let id = request.historyRecordID else { return }
        let answer = finalText.flatMap { $0.isEmpty ? nil : $0 } ?? request.historyAnswer
        let missingAnswer = !cancelled && error == nil && answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let failure = error ?? (missingAnswer ? "未收到回答内容" : nil)
        let state: HistoryTurnStatus = cancelled ? .cancelled : (failure == nil ? .completed : .failed)
        do {
            try historyStore.finish(recordID: id, turnID: request.id, answer: answer, status: state, error: failure)
        } catch {
            reportHistoryError(error)
        }
    }

    private func historyContext(for request: ModelRequest) -> String? {
        guard let id = request.historyRecordID, let record = historyStore?.record(id) else { return nil }
        var remaining = 10_000
        var context: [String] = []
        for turn in record.turns.reversed() where turn.id != request.id && turn.status == .completed && !turn.answer.isEmpty {
            let entry = "用户：\(turn.question.prefix(2000))\n回答：\(turn.answer.prefix(3500))"
            guard remaining > 0 else { break }
            context.append(String(entry.prefix(remaining)))
            remaining -= entry.count
        }
        return context.isEmpty ? nil : context.reversed().joined(separator: "\n\n")
    }

    @objc private func showHistoryWindow() {
        guard !captureActive, !shuttingDown else { return }
        statusPopover.close()
        if historyStore == nil { configureHistory() }
        guard let historyStore else {
            let alert = NSAlert()
            alert.messageText = "无法打开每日记录"
            alert.informativeText = historyWarning ?? "无法读取本机历史记录。"
            alert.runModal()
            return
        }
        if historyWindow == nil {
            let controller = HistoryWindowController(store: historyStore)
            controller.storageWarning = historyWarning
            controller.onRepin = { [weak self] id in self?.repinHistory(id) }
            controller.onClose = { [weak self] in
                guard let self, !self.window.isVisible else { return }
                NSApp.setActivationPolicy(.accessory)
            }
            historyWindow = controller
        }
        NSApp.setActivationPolicy(.regular)
        historyWindow?.showHistory()
    }

    private func repinHistory(_ recordID: UUID) {
        guard !captureActive, let historyStore, let record = historyStore.record(recordID) else { return }
        if let file = historyRecordIDs.first(where: { $0.value == recordID && chat(for: $0.key) != nil })?.key {
            if let id = pinID(for: file) {
                if pinUndo.contains(id) { pinUndo.undo(id) }
                setAllPinsHidden(false)
                reopenPinPanel(id)
                pinnedImages.locate(id)
            } else if selectedURL == file {
                pinSelectedImage()
            }
            return
        }
        guard let image = historyStore.image(for: recordID),
              let visible = historyWindow?.window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        setAllPinsHidden(false)
        let scale = min(1, min(visible.width * 0.6 / max(image.size.width, 1), visible.height * 0.6 / max(image.size.height, 1)))
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let origin: NSPoint
        if let position = activePin.flatMap({ pinnedImages.geometry(for: $0) }), position.visibleFrame == visible {
            origin = NSPoint(x: position.rect.minX + 24, y: position.rect.minY - 24)
        } else {
            origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        }
        let rect = NSRect(origin: origin, size: size)
        let id = pinnedImages.pin(image: image, rect: rect, visibleFrame: visible)
        selectPin(id, image: image, showQuestion: false)
        guard let file = selectedURL else { return }
        historyRecordIDs[file] = recordID
        restoreHistoryConversation(record)
        if let turn = record.turns.last, turn.kind == .translation, turn.status == .completed,
           !turn.answer.isEmpty, let language = turn.language.flatMap(TranslationLanguage.init(rawValue:)) {
            openPinTranslation(id, image: image, language: language, restoredText: turn.answer)
        } else {
            showPinQuestion(id, image: image)
        }
        updateControls()
    }

    private func restoreHistoryConversation(_ record: HistoryRecord) {
        imageLabel.stringValue = record.imageName
        transcript.string = ""
        completedTurns = []
        for turn in record.turns {
            append(turn.kind == .translation ? "翻译\n" : "你\n", bold: true)
            append(turn.question + "\n\n")
            if !turn.answer.isEmpty {
                append("ScreenAsk\n", bold: true)
                transcript.textStorage?.append(renderAnswerMarkdown(turn.answer, bodySize: 14.5))
                append("\n\n")
                completedTurns.append(FloatingQuestionState(latestQuestion: turn.question, latestAnswer: turn.answer,
                                                             showsAnswer: true))
            }
            if turn.status != .completed {
                append((turn.error ?? turn.status.title) + "\n\n", color: .secondaryLabelColor)
            }
        }
        lastAnswer = completedTurns.last?.latestAnswer ?? ""
        status.stringValue = ready ? "已恢复历史记录，可以继续追问" : (connectionError ?? "正在连接 Codex…")
        pendingImage = true
    }

    private func beginCapture(translation: TranslationLanguage?) {
        guard !captureActive, !shuttingDown, NSApp.modalWindow == nil,
              !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
        rememberTranslationMode(translation != nil)
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier { applicationBeforeHotKey = front }
        restoreMainAfterCapture = window.isVisible
        restoreFloatingAfterCapture = floatingQuestion?.isVisible == true
        restoreHistoryAfterCapture = historyWindow?.window?.isVisible == true
        historyWindow?.window?.orderOut(nil)
        statusPopover.close()
        captureTranslation = translation
        captureActive = true
        window.orderOut(nil)
        // ScreenCaptureKit excludes our windows. Visible answers can stay with their pins.
        updateControls()
        // Let the menu and app windows disappear before freezing the displays.
        let instruction = translation.map { "截图翻译 · 译成\($0.title)" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.captureActive, !self.shuttingDown else { return }
            self.captureController.start(instruction: instruction)
        }
    }
    func restoreAfterCapture() {
        captureActive = false
        captureTranslation = nil
        let previous = applicationBeforeHotKey
        applicationBeforeHotKey = nil
        if restoreMainAfterCapture {
            if restoreFloatingAfterCapture { window.orderFront(nil) } else { showMainWindow() }
        }
        if restoreFloatingAfterCapture, let id = activePin, let image = preview.image {
            showPinQuestion(id, image: image)
        }
        if restoreHistoryAfterCapture { historyWindow?.showHistory() }
        restoreHistoryAfterCapture = false
        if let previous, !previous.isTerminated { previous.activate() }
        updateControls()
    }
    @objc func showMainWindow() {
        statusPopover.close()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        workbench?.refreshCodeBlocks()
    }
    @objc func pinSelectedImage() {
        guard let image = preview.image else { return }
        setAllPinsHidden(false)
        let position = activePin.flatMap { pinnedImages.geometry(for: $0) }
        guard let visible = position?.visibleFrame ?? window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let scale = min(1, min(visible.width * 0.6 / max(image.size.width, 1), visible.height * 0.6 / max(image.size.height, 1)))
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = position?.rect.offsetBy(dx: 20, dy: -20) ?? NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        let id = pinnedImages.pin(image: image, rect: rect, visibleFrame: visible)
        if activePin == nil {
            // An imported image already has an active model session. Adopt it without resetting its history.
            activePin = id
            showPinQuestion(id, image: image)
        }
        updateControls()
    }
    @objc func closePins() {
        pinUndo.clear()
        pinnedImages.closeAll()
        updateControls()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === window {
            window.orderOut(nil)
            if historyWindow?.window?.isVisible != true { NSApp.setActivationPolicy(.accessory) }
            return false
        }
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        shuttingDown = true
        captureModeExpiration?.cancel()
        recoveryTask?.cancel()
        captureHotKey.unregister()
        togglePinsHotKey.unregister()
        undoPinHotKey.unregister()
        pinUndo.clear()
        captureController.cancel()
        if let historyStore {
            for request in [runningRequest].compactMap({ $0 }) + waitingRequests {
                guard let id = request.historyRecordID else { continue }
                try? historyStore.finish(recordID: id, turnID: request.id, answer: request.historyAnswer,
                                         status: .interrupted, error: nil)
            }
        }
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
