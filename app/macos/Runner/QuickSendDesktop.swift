import AppKit
import Carbon
import FlutterMacOS
import SwiftUI
import WidgetKit

private let accent = Color(red: 0, green: 0.392, blue: 0.353)
private let keyModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

private func copy(_ english: String, _ chinese: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? chinese : english
}

@MainActor
final class QuickSendDesktop {
    var channel: FlutterMethodChannel?

    private let model = QuickSendModel()
    private let historyModel = TransferHistoryModel()
    private var quickPanel: DesktopPanel?
    private var historyPanel: DesktopPanel?
    private var dropView: QuickSendDropView?
    private var historyTimer: Timer?
    private var shortcut: EventHotKeyRef?
    private var shortcutHandler: EventHandlerRef?
    private var ready = false
    private var busy = false
    private var restoreAfterPin = false

    func startShortcut() {
        guard shortcutHandler == nil else { return }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                let desktop = Unmanaged<QuickSendDesktop>.fromOpaque(context).takeUnretainedValue()
                Task { @MainActor in desktop.showQuickSend() }
                return noErr
            },
            1,
            &event,
            Unmanaged.passUnretained(self).toOpaque(),
            &shortcutHandler
        )
        guard handlerStatus == noErr else {
            NSLog("LocalSend could not install the quick-send shortcut handler: %d", handlerStatus)
            return
        }
        let id = EventHotKeyID(signature: 0x4C535153, id: 1)
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_S), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &shortcut
        )
        if status != noErr {
            NSLog("LocalSend could not register the quick-send shortcut: %d", status)
            stopShortcut()
        }
    }

    func stopShortcut() {
        if let shortcut { UnregisterEventHotKey(shortcut) }
        if let shortcutHandler { RemoveEventHandler(shortcutHandler) }
        shortcut = nil
        shortcutHandler = nil
    }

    func markReady() {
        ready = true
        if quickPanel?.isVisible == true { channel?.invokeMethod("quickSendOpened", arguments: nil) }
    }

    func showQuickSend() {
        if quickPanel == nil {
            let panel = DesktopPanel(width: 258, height: 278)
            panel.identifier = NSUserInterfaceItemIdentifier("LocalSendQuickSend")
            let view = QuickSendDropView(model: model) { [weak self] urls in self?.send(urls) }
            panel.contentView = view
            panel.onDismiss = { [weak view] in view?.setDragHighlight(false) }
            quickPanel = panel
            dropView = view
        }
        guard let panel = quickPanel else { return }
        if !panel.isVisible && !busy { model.message = nil }
        present(panel)
        panel.makeFirstResponder(dropView)
        if ready { channel?.invokeMethod("quickSendOpened", arguments: nil) }
    }

    func showHistory() {
        guard ready else { return }
        if historyPanel == nil {
            let panel = DesktopPanel(width: 350, height: 356)
            panel.identifier = NSUserInterfaceItemIdentifier("LocalSendTransferHistory")
            panel.contentView = NSHostingView(rootView: TransferHistoryView(model: historyModel) { [weak panel] in panel?.close() })
            panel.onDismiss = { [weak self] in
                self?.historyTimer?.invalidate()
                self?.historyTimer = nil
            }
            historyPanel = panel
        }
        guard let panel = historyPanel else { return }
        refreshHistory()
        present(panel)
        if historyTimer == nil {
            historyTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshHistory() }
            }
        }
    }

    private func refreshHistory() {
        channel?.invokeMethod("getTransferHistory", arguments: nil) { [weak self] response in
            guard let self else { return }
            guard let rows = response as? [[String: Any]] else {
                historyModel.message = copy("Could not load file history.", "无法读取文件历史。")
                return
            }
            historyModel.rows = rows.compactMap(TransferHistoryRow.init)
            historyModel.message = copy("No transferred files yet.", "暂无文件记录。")
        }
    }

    private func present(_ panel: DesktopPanel) {
        if !panel.isVisible { panel.center() }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func setPinVisible(_ visible: Bool) {
        if visible {
            restoreAfterPin = quickPanel?.isVisible == true
            quickPanel?.orderOut(nil)
        } else if restoreAfterPin {
            restoreAfterPin = false
            showQuickSend()
        }
    }

    func updateTarget(_ values: [String: Any]) {
        let alias = values["alias"] as? String
        if !busy && model.alias != alias { model.message = nil }
        model.alias = alias
        let status = (values["status"] as? String).flatMap(QuickSendPhoneStatus.init(rawValue:)) ?? .unknown
        model.phoneStatus = status
        let checkedAt = (values["checkedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        saveWidgetSnapshot(QuickSendWidgetSnapshot(status: status, checkedAt: checkedAt))
    }

    func updateProgress(_ values: [String: Any]) {
        model.message = copy("Sending…", "正在发送…")
        model.progress = (values["progress"] as? NSNumber)?.doubleValue
    }

    func clearWidgetStatus() {
        saveWidgetSnapshot(QuickSendWidgetSnapshot(status: .unknown, checkedAt: nil))
    }

    private func saveWidgetSnapshot(_ snapshot: QuickSendWidgetSnapshot) {
        let previous = sharedDefaults.data(forKey: QuickSendWidgetSnapshot.key)
        guard let data = try? JSONEncoder().encode(snapshot), data != previous else { return }
        sharedDefaults.set(data, forKey: QuickSendWidgetSnapshot.key)
        if #available(macOS 14.0, *) {
            WidgetCenter.shared.reloadTimelines(ofKind: QuickSendWidgetSnapshot.widgetKind)
        }
    }

    private func send(_ urls: [URL]) {
        guard !busy else { return }
        guard ready, let channel else {
            model.message = copy("LocalSend is starting…", "LocalSend 正在启动…")
            return
        }
        guard !urls.isEmpty else {
            model.message = copy("Copy or drop files from Finder.", "请从 Finder 复制或拖入文件。")
            return
        }

        var scopes: [URL] = []
        var paths: [String] = []
        for original in urls {
            let bookmark = createBookmarkForFile(at: original)
            var stale = false
            let url = bookmark.flatMap {
                try? URL(resolvingBookmarkData: $0, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
            } ?? original
            if url.startAccessingSecurityScopedResource() { scopes.append(url) }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  FileManager.default.isReadableFile(atPath: url.path) else {
                scopes.forEach { $0.stopAccessingSecurityScopedResource() }
                model.message = copy("Only readable files can be sent.", "请选择可读取的普通文件。")
                return
            }
            if !paths.contains(url.path) { paths.append(url.path) }
        }

        busy = true
        model.message = copy("Waiting for the receiver…", "等待对方接收…")
        model.progress = nil
        channel.invokeMethod("sendQuickFiles", arguments: paths) { [weak self] result in
            scopes.forEach { $0.stopAccessingSecurityScopedResource() }
            guard let self else { return }
            busy = false
            model.progress = nil
            model.message = (result as? [String: Any])?["message"] as? String ?? copy("Transfer failed.", "发送失败。")
        }
    }
}

private final class DesktopPanel: NSPanel {
    var onDismiss: (() -> Void)?

    init(width: CGFloat, height: CGFloat) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }

    override func close() {
        onDismiss?()
        orderOut(nil)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {
            close()
        } else {
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(keyModifiers) == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class QuickSendDropView: NSView {
    private let model: QuickSendModel
    private let submit: ([URL]) -> Void

    init(model: QuickSendModel, submit: @escaping ([URL]) -> Void) {
        self.model = model
        self.submit = submit
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL, .string])
        let hosting = NSHostingView(rootView: QuickSendView(model: model))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        model.focused = true
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        model.focused = false
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self,
           event.modifierFlags.intersection(keyModifiers) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "v" {
            submit(fileURLs(from: .general))
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        setDragHighlight(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { setDragHighlight(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setDragHighlight(false)
        submit(fileURLs(from: sender.draggingPasteboard))
        return true
    }

    func setDragHighlight(_ highlighted: Bool) { model.dragging = highlighted }

    private func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

private final class QuickSendModel: ObservableObject {
    @Published var alias: String?
    @Published var phoneStatus = QuickSendPhoneStatus.unknown
    @Published var message: String?
    @Published var progress: Double?
    @Published var dragging = false
    @Published var focused = false
}

private struct QuickSendView: View {
    @ObservedObject var model: QuickSendModel

    private var prompt: String {
        if let message = model.message { return message }
        if model.alias == nil { return copy("Choose a favorite in Settings.", "请在设置中选择收藏设备。") }
        if model.phoneStatus == .offline { return copy("Device unreachable", "设备不可达") }
        return copy("Drop files to send", "拖入文件发送")
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(model.alias ?? copy("Quick Send", "快捷发送"))
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .frame(height: 38)
            VStack(spacing: 8) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundColor(accent)
                    .frame(width: 42, height: 42)
                    .background(accent.opacity(0.09))
                    .cornerRadius(12)
                    .accessibilityHidden(true)
                Text(prompt).font(.system(size: 14, weight: .semibold)).multilineTextAlignment(.center)
                if let progress = model.progress {
                    ProgressView(value: progress).frame(width: 136)
                } else {
                    Text(copy("or press ⌘V", "或按 ⌘V 粘贴文件"))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .padding(10)
            .frame(width: 220, height: 220)
            .background(accent.opacity(model.dragging ? 0.14 : 0.05))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(accent.opacity(model.focused || model.dragging ? 0.75 : 0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
        }
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 17))
    }
}

private struct TransferHistoryRow: Identifiable {
    let id: String
    let name: String
    let time: String
    let icon: String
    let color: Color
    let sent: Bool

    init?(_ values: [String: Any]) {
        guard let id = values["id"] as? String, let name = values["name"] as? String,
              let time = values["timeLabel"] as? String, let sent = values["sent"] as? Bool else { return nil }
        self.id = "\(sent):\(id)"
        self.name = name
        self.time = time
        self.sent = sent
        switch values["kind"] as? String {
        case "image": (icon, color) = ("photo", accent)
        case "video": (icon, color) = ("play.rectangle", .purple)
        case "pdf": (icon, color) = ("doc.richtext", .red)
        case "apk": (icon, color) = ("shippingbox", .orange)
        default:
            let archived = ["zip", "gz", "rar", "7z", "tar"].contains((name as NSString).pathExtension.lowercased())
            (icon, color) = archived ? ("archivebox", .orange) : ("doc.text", .secondary)
        }
    }
}

private final class TransferHistoryModel: ObservableObject {
    @Published var rows: [TransferHistoryRow] = []
    @Published var message = copy("Loading…", "正在加载…")
}

private struct TransferHistoryView: View {
    @ObservedObject var model: TransferHistoryModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(copy("File History", "文件历史")).font(.system(size: 15, weight: .semibold))
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(copy("Close file history", "关闭文件历史")))
            }
            .frame(height: 43)
            .padding(.horizontal, 4)

            if model.rows.isEmpty {
                Text(model.message).foregroundColor(.secondary).frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.rows) { row in
                            Divider()
                            HStack(spacing: 8) {
                                Image(systemName: row.icon).foregroundColor(row.color)
                                    .frame(width: 25, height: 24)
                                    .background(row.color.opacity(0.10)).cornerRadius(6).accessibilityHidden(true)
                                Text(row.name).font(.system(size: 12, weight: .medium)).lineLimit(1).help(row.name)
                                Spacer(minLength: 2)
                                Text(row.time).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
                                Image(systemName: row.sent ? "arrow.up.right" : "arrow.down.left")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(row.sent ? accent : .blue)
                                    .frame(width: 21, height: 20)
                                    .background((row.sent ? accent : .blue).opacity(0.10)).cornerRadius(5)
                                    .accessibilityLabel(Text(row.sent ? copy("Sent", "已发送") : copy("Received", "已接收")))
                            }
                            .frame(height: 35)
                            .padding(.horizontal, 4)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}
