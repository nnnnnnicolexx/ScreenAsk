import AppKit

@MainActor
final class PinUndoToast: NSObject {
    var onUndo: ((UUID) -> Void)?
    var onExpire: (([UUID]) -> Void)?
    var onAvailabilityChange: ((Bool) -> Void)?

    private struct Entry {
        let id: UUID
        let number: Int
        var deadline: TimeInterval?
        var remaining: TimeInterval = 3.5
    }

    private var entries: [Entry] = []
    private var timer: Timer?
    private var hovered = false
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 44),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let caption = NSTextField(labelWithString: "")
    private let surface = CornerSurface()

    override init() {
        super.init()
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        surface.material = .hudWindow
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 12
        surface.layer?.masksToBounds = true
        surface.onHover = { [weak self] inside in self?.setHovered(inside) }
        panel.contentView = surface

        caption.font = .systemFont(ofSize: 13, weight: .medium)
        caption.textColor = .labelColor
        let button = NSButton(title: "撤销 ⌘Z", target: self, action: #selector(undoLatest))
        button.bezelStyle = .rounded
        button.setAccessibilityLabel("撤销关闭贴图")
        let row = NSStackView(views: [caption, NSView(), button])
        row.spacing = 9
        row.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
        ])
    }

    var available: Bool { !entries.isEmpty }
    func contains(_ id: UUID) -> Bool { entries.contains { $0.id == id } }

    func show(for id: UUID, number: Int) {
        guard !contains(id) else { return }
        let wasAvailable = available
        let now = ProcessInfo.processInfo.systemUptime
        resumePaused(at: now)
        entries.append(Entry(id: id, number: number, deadline: hovered ? nil : now + 3.5))
        refresh()
        if !wasAvailable { onAvailabilityChange?(true) }
    }

    @objc func undoLatest() {
        guard let id = entries.last?.id else { return }
        undo(id)
    }

    func undo(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries.remove(at: index)
        refresh()
        if !available { onAvailabilityChange?(false) }
        onUndo?(id)
    }

    func clear() {
        let wasAvailable = available
        entries.removeAll()
        refresh()
        if wasAvailable { onAvailabilityChange?(false) }
    }

    private func setHovered(_ inside: Bool) {
        guard inside != hovered, !entries.isEmpty else { return }
        hovered = inside
        refresh()
    }

    private func resumePaused(at now: TimeInterval) {
        for index in entries.indices where entries[index].deadline == nil {
            entries[index].deadline = now + entries[index].remaining
        }
    }

    private func refresh() {
        timer?.invalidate()
        timer = nil
        guard let last = entries.last else {
            panel.orderOut(nil)
            hovered = false
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if hovered, let deadline = last.deadline {
            entries[entries.count - 1].remaining = max(0, deadline - now)
            entries[entries.count - 1].deadline = nil
        } else if !hovered {
            resumePaused(at: now)
        }
        if let deadline = entries.compactMap(\.deadline).min() {
            let timer = Timer(timeInterval: max(0.01, deadline - now), target: self,
                              selector: #selector(expireElapsed), userInfo: nil, repeats: false)
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        caption.stringValue = "已关闭贴图 #\(last.number) 及其回答"
        if let screen = NSScreen.screens.first ?? NSScreen.main, !panel.isVisible {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 48))
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
    }

    @objc private func expireElapsed() {
        let now = ProcessInfo.processInfo.systemUptime
        let expired = entries.filter { $0.deadline.map { $0 <= now } ?? false }
        entries.removeAll { $0.deadline.map { $0 <= now } ?? false }
        refresh()
        if !available { onAvailabilityChange?(false) }
        if !expired.isEmpty { onExpire?(expired.map(\.id)) }
    }
}
