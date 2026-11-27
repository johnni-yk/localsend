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

private struct QuickSendShortcut: Equatable {
    static let `default` = Self(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey), key: "S")
    private static let modifierKeys: [(flag: NSEvent.ModifierFlags, carbon: UInt32, symbol: String)] = [
        (.control, UInt32(controlKey), "⌃"),
        (.option, UInt32(optionKey), "⌥"),
        (.shift, UInt32(shiftKey), "⇧"),
        (.command, UInt32(cmdKey), "⌘"),
    ]

    let keyCode: UInt32
    let modifiers: UInt32
    let key: String

    private init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    init?(event: NSEvent) {
        let modifiers = Self.modifierKeys.reduce(UInt32(0)) {
            event.modifierFlags.contains($1.flag) ? $0 | $1.carbon : $0
        }
        let keyCode = UInt32(event.keyCode)
        guard let characters = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers,
              let key = Self.keyLabel(characters),
              Self.isValid(keyCode: keyCode, modifiers: modifiers, key: key) else { return nil }
        self.init(keyCode: keyCode, modifiers: modifiers, key: key)
    }

    init?(stored: [String: Any]?) {
        guard let keyCode = stored?["keyCode"] as? UInt32,
              let modifiers = stored?["modifiers"] as? UInt32,
              let key = stored?["key"] as? String,
              Self.isValid(keyCode: keyCode, modifiers: modifiers, key: key) else { return nil }
        self.init(keyCode: keyCode, modifiers: modifiers, key: key)
    }

    private static func isValid(keyCode: UInt32, modifiers: UInt32, key: String) -> Bool {
        guard keyCode < 128, !key.isEmpty,
              modifiers & UInt32(controlKey | optionKey | cmdKey) != 0,
              modifiers & ~UInt32(controlKey | optionKey | shiftKey | cmdKey) == 0 else { return false }
        // Keep the quick-send panel's Paste and Close shortcuts available.
        return modifiers != UInt32(cmdKey) || (key != "V" && key != "W")
    }

    var stored: [String: Any] { ["keyCode": keyCode, "modifiers": modifiers, "key": key] }

    var label: String {
        Self.modifierKeys.filter { modifiers & $0.carbon != 0 }.map(\.symbol).joined() + key
    }

    private static func keyLabel(_ characters: String) -> String? {
        guard let scalar = characters.unicodeScalars.first else { return nil }
        switch Int(scalar.value) {
        case NSF1FunctionKey...NSF20FunctionKey: return "F\(Int(scalar.value) - NSF1FunctionKey + 1)"
        case NSUpArrowFunctionKey: return "↑"
        case NSDownArrowFunctionKey: return "↓"
        case NSLeftArrowFunctionKey: return "←"
        case NSRightArrowFunctionKey: return "→"
        case NSDeleteFunctionKey: return "⌦"
        case 0x03, 0x0D: return "↩"
        case 0x09: return "⇥"
        case 0x1B: return "⎋"
        case 0x20: return "␣"
        case 0x08, 0x7F: return "⌫"
        default:
            guard !CharacterSet.controlCharacters.contains(scalar),
                  scalar.properties.generalCategory != .privateUse else { return nil }
            return characters.uppercased()
        }
    }
}

@MainActor
final class QuickSendDesktop {
    private static let shortcutPreference = "quickSendShortcut"
    private static let shortcutSignature: OSType = 0x4C535153

    var channel: FlutterMethodChannel?
    var shortcutDidChange: (() -> Void)?

    private let model = QuickSendModel()
    private let historyModel = TransferHistoryModel()
    private var quickPanel: DesktopPanel?
    private var historyPanel: DesktopPanel?
    private var dropView: QuickSendDropView?
    private var historyTimer: Timer?
    private var screenChanges: NSObjectProtocol?
    private var shortcut: (reference: EventHotKeyRef, id: UInt32, combination: QuickSendShortcut)?
    private var shortcutHandler: EventHandlerRef?
    private var shortcutEditorOpen = false
    private var ready = false
    private var busy = false
    private var restoreAfterPin = false

    deinit {
        if let screenChanges { NotificationCenter.default.removeObserver(screenChanges) }
    }

    private var savedShortcut: QuickSendShortcut {
        QuickSendShortcut(stored: UserDefaults.standard.dictionary(forKey: Self.shortcutPreference)) ?? .default
    }

    var shortcutStatus: (label: String, registered: Bool) {
        ((shortcut?.combination ?? savedShortcut).label, shortcut != nil)
    }

    var shortcutValue: [String: Any] {
        ["label": shortcutStatus.label, "registered": shortcutStatus.registered]
    }

    func startShortcut() {
        let status = registerShortcut(savedShortcut)
        if status != noErr {
            NSLog("LocalSend could not register the quick-send shortcut: %d", status)
        }
        shortcutDidChange?()
    }

    private func installShortcutHandler() -> OSStatus {
        guard shortcutHandler == nil else { return noErr }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                      id.signature == QuickSendDesktop.shortcutSignature else { return OSStatus(eventNotHandledErr) }
                let desktop = Unmanaged<QuickSendDesktop>.fromOpaque(context).takeUnretainedValue()
                Task { @MainActor [id = id.id] in
                    if desktop.shortcut?.id == id && !desktop.shortcutEditorOpen { desktop.showQuickSend() }
                }
                return noErr
            },
            1,
            &event,
            Unmanaged.passUnretained(self).toOpaque(),
            &shortcutHandler
        )
    }

    private func registerShortcut(_ combination: QuickSendShortcut) -> OSStatus {
        if let current = shortcut?.combination,
           current.keyCode == combination.keyCode, current.modifiers == combination.modifiers { return noErr }
        let handlerStatus = installShortcutHandler()
        guard handlerStatus == noErr else { return handlerStatus }

        // Keep the working shortcut registered until the replacement is accepted.
        let id = EventHotKeyID(signature: Self.shortcutSignature, id: shortcut?.id == 1 ? 2 : 1)
        var replacement: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combination.keyCode, combination.modifiers, id, GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &replacement
        )
        guard status == noErr, let replacement else { return status == noErr ? OSStatus(eventInternalErr) : status }
        if let shortcut {
            let removeStatus = UnregisterEventHotKey(shortcut.reference)
            guard removeStatus == noErr else {
                UnregisterEventHotKey(replacement)
                return removeStatus
            }
        }
        shortcut = (replacement, id.id, combination)
        return noErr
    }

    private func updateShortcut(_ combination: QuickSendShortcut) -> OSStatus {
        let status = registerShortcut(combination)
        guard status == noErr else { return status }
        if combination == .default {
            UserDefaults.standard.removeObject(forKey: Self.shortcutPreference)
        } else {
            UserDefaults.standard.set(combination.stored, forKey: Self.shortcutPreference)
        }
        return noErr
    }

    func editShortcut(in window: NSWindow, completion: @escaping () -> Void) {
        guard !shortcutEditorOpen, window.attachedSheet == nil else {
            completion()
            return
        }
        shortcutEditorOpen = true
        var candidate = savedShortcut
        let alert = NSAlert()
        alert.messageText = copy("Quick-send shortcut", "快捷发送快捷键")
        alert.informativeText = copy("Press a key combination using Control, Option, or Command.", "请按下包含 Control、Option 或 Command 的组合键。")
        alert.addButton(withTitle: copy("Save", "保存"))
        alert.addButton(withTitle: copy("Cancel", "取消")).keyEquivalent = "\u{1B}"
        alert.addButton(withTitle: copy("Restore Default", "恢复默认"))
        let preview = NSTextField(labelWithString: candidate.label)
        preview.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        preview.font = .monospacedSystemFont(ofSize: 15, weight: .medium)
        alert.accessoryView = preview

        let sheet = alert.window
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === sheet else { return event }
            if event.modifierFlags.intersection(keyModifiers).isEmpty,
               [kVK_Escape, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Space].contains(Int(event.keyCode)) {
                return event
            }
            if !event.isARepeat {
                if let combination = QuickSendShortcut(event: event) {
                    candidate = combination
                    preview.stringValue = combination.label
                } else {
                    NSSound.beep()
                }
            }
            return nil
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            if let monitor { NSEvent.removeMonitor(monitor) }
            defer { completion() }
            guard let self else { return }
            shortcutEditorOpen = false
            guard response == .alertFirstButtonReturn || response == .alertThirdButtonReturn else { return }
            let status = updateShortcut(response == .alertThirdButtonReturn ? .default : candidate)
            guard status != noErr else {
                shortcutDidChange?()
                return
            }
            NSLog("LocalSend could not change the quick-send shortcut: %d", status)
            let error = NSAlert()
            error.messageText = copy("Could not set the shortcut", "无法设置快捷键")
            error.informativeText = copy("This combination may be in use. Try a different one.", "此组合键可能已被占用，请尝试其他组合。")
            error.beginSheetModal(for: window)
        }
    }

    func stopShortcut() {
        if let shortcut { UnregisterEventHotKey(shortcut.reference) }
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
            let panel = DesktopPanel(width: 258, height: 278, dragHeaderHeight: 38)
            panel.identifier = NSUserInterfaceItemIdentifier("LocalSendQuickSend")
            if !panel.setFrameUsingName("LocalSendQuickSend") { panel.center() }
            panel.setFrameAutosaveName("LocalSendQuickSend")
            let view = QuickSendDropView(
                model: model, sendFiles: { [weak self] urls in self?.send(urls) }, sendText: { [weak self] text in self?.send(text) }
            )
            panel.contentView = view
            panel.onDismiss = { [weak view] in view?.setDragHighlight(false) }
            quickPanel = panel
            dropView = view
            screenChanges = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    if let panel = self?.quickPanel, panel.isVisible { self?.keepQuickSendOnScreen(panel) }
                }
            }
        }
        guard let panel = quickPanel else { return }
        if !panel.isVisible && !busy { model.message = nil }
        if !panel.isVisible { keepQuickSendOnScreen(panel) }
        present(panel)
        panel.makeFirstResponder(dropView)
        if ready { channel?.invokeMethod("quickSendOpened", arguments: nil) }
    }

    private func keepQuickSendOnScreen(_ panel: DesktopPanel) {
        let frame = panel.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
        if let screen {
            let origin = QuickSendHistoryAnchor.clamp(frame.origin, panel: frame.size, to: screen.visibleFrame)
            if origin != frame.origin { panel.setFrameOrigin(origin) }
        }
    }

    func showHistory(anchor: QuickSendHistoryAnchor?) {
        guard ready else { return }
        if historyPanel == nil {
            let panel = DesktopPanel(width: 378, height: 356, dragHeaderHeight: 43, dragHeaderTrailingInset: 40)
            panel.identifier = NSUserInterfaceItemIdentifier("LocalSendTransferHistory")
            panel.contentView = NSHostingView(rootView: TransferHistoryView(model: historyModel) { [weak panel] in panel?.close() })
            panel.onDismiss = { [weak self] in
                self?.historyTimer?.invalidate()
                self?.historyTimer = nil
            }
            historyPanel = panel
        }
        guard let panel = historyPanel else { return }
        if !panel.isVisible {
            historyModel.actionError = nil
            if let anchor, let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor.click) }) {
                panel.setFrameOrigin(anchor.origin(panel: panel.frame.size, visibleFrame: screen.visibleFrame))
            } else {
                panel.center()
            }
        }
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
        saveWidgetSnapshot(QuickSendWidgetSnapshot(status: status, checkedAt: checkedAt, alias: alias))
    }

    func updateProgress(_ values: [String: Any]) {
        model.message = copy("Sending…", "正在发送…")
        model.progress = (values["progress"] as? NSNumber)?.doubleValue
    }

    func clearWidgetStatus() {
        let alias = sharedDefaults.data(forKey: QuickSendWidgetSnapshot.key).flatMap {
            try? JSONDecoder().decode(QuickSendWidgetSnapshot.self, from: $0)
        }?.alias
        saveWidgetSnapshot(QuickSendWidgetSnapshot(status: .unknown, checkedAt: nil, alias: alias))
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
        guard ready, channel != nil else {
            model.message = copy("LocalSend is starting…", "LocalSend 正在启动…")
            return
        }
        guard !urls.isEmpty else {
            model.message = copy("Paste or drop files or text.", "请粘贴或拖入文件或文字。")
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

        submit("sendQuickFiles", arguments: paths) {
            scopes.forEach { $0.stopAccessingSecurityScopedResource() }
        }
    }

    private func send(_ text: String) {
        guard !busy else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.message = copy("No text to send.", "没有可发送的文字。")
            return
        }
        submit("sendQuickText", arguments: text)
    }

    private func submit(_ method: String, arguments: Any, cleanup: @escaping () -> Void = {}) {
        guard ready, let channel else {
            cleanup()
            model.message = copy("LocalSend is starting…", "LocalSend 正在启动…")
            return
        }
        busy = true
        model.message = copy("Waiting for the receiver…", "等待对方接收…")
        model.progress = nil
        channel.invokeMethod(method, arguments: arguments) { [weak self] result in
            cleanup()
            guard let self else { return }
            busy = false
            model.progress = nil
            model.message = (result as? [String: Any])?["message"] as? String ?? copy("Transfer failed.", "发送失败。")
        }
    }
}

private final class DesktopPanel: NSPanel {
    var onDismiss: (() -> Void)?
    private let dragHeaderHeight: CGFloat
    private let dragHeaderTrailingInset: CGFloat

    init(width: CGFloat, height: CGFloat, dragHeaderHeight: CGFloat, dragHeaderTrailingInset: CGFloat = 0) {
        self.dragHeaderHeight = dragHeaderHeight
        self.dragHeaderTrailingInset = dragHeaderTrailingInset
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            let point = event.locationInWindow
            if point.y >= frame.height - dragHeaderHeight, point.x < frame.width - dragHeaderTrailingInset {
                performDrag(with: event)
                return
            }
        }
        super.sendEvent(event)
    }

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
    private let sendFiles: ([URL]) -> Void
    private let sendText: (String) -> Void

    init(model: QuickSendModel, sendFiles: @escaping ([URL]) -> Void, sendText: @escaping (String) -> Void) {
        self.model = model
        self.sendFiles = sendFiles
        self.sendText = sendText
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
            submit(.general)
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
        return submit(sender.draggingPasteboard)
    }

    func setDragHighlight(_ highlighted: Bool) { model.dragging = highlighted }

    @discardableResult private func submit(_ pasteboard: NSPasteboard) -> Bool {
        let urls = fileURLs(from: pasteboard)
        if !urls.isEmpty {
            sendFiles(urls)
        } else if let text = pasteboard.string(forType: .string) {
            sendText(text)
        } else {
            sendFiles([])
            return false
        }
        return true
    }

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
        return copy("Drop files or text to send", "拖入文件或文字发送")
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
                    Text(copy("or press ⌘V to paste", "或按 ⌘V 粘贴"))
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
    let location: TransferHistoryFileLocation?
    let canOpenFile: Bool
    let canOpenFolder: Bool

    init?(_ values: [String: Any]) {
        guard let id = values["id"] as? String, let name = values["name"] as? String,
              let time = values["timeLabel"] as? String, let sent = values["sent"] as? Bool else { return nil }
        self.id = "\(sent):\(id)"
        self.name = name
        self.time = time
        self.sent = sent
        let location = (values["path"] as? String).flatMap { path in
            TransferHistoryFileLocation(path: path, encodedBookmark: values["bookmark"] as? String)
        }
        self.location = location
        (canOpenFile, canOpenFolder) = location?.withURL { url in
            let file = TransferHistoryFileLocation.isReadableFile(url)
            return (file, file || TransferHistoryFileLocation.isReadableFolder(url.deletingLastPathComponent()))
        } ?? (false, false)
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

private struct TransferHistoryFileLocation {
    private let original: URL
    private let bookmark: Data?

    init?(path: String, encodedBookmark: String?) {
        guard path.hasPrefix("/") else { return nil }
        original = URL(fileURLWithPath: path)
        bookmark = encodedBookmark.flatMap { Data(base64Encoded: $0) }
    }

    func withURL<T>(_ action: (URL) -> T) -> T {
        var stale = false
        if let bookmark,
           let url = try? URL(
               resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
               relativeTo: nil, bookmarkDataIsStale: &stale
           ), url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            return action(url)
        }
        return action(original)
    }

    static func isReadableFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            && FileManager.default.isReadableFile(atPath: url.path)
    }

    static func isReadableFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            && FileManager.default.isReadableFile(atPath: url.path)
    }

    func openFile() -> Bool {
        withURL { url in Self.isReadableFile(url) && NSWorkspace.shared.open(url) }
    }

    func openFolder() -> Bool {
        withURL { url in
            let folder = url.deletingLastPathComponent()
            if Self.isReadableFile(url), NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: folder.path) {
                return true
            }
            return Self.isReadableFolder(folder) && NSWorkspace.shared.open(folder)
        }
    }
}

private final class TransferHistoryModel: ObservableObject {
    @Published var rows: [TransferHistoryRow] = []
    @Published var message = copy("Loading…", "正在加载…")
    @Published var actionError: String?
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
                                Image(systemName: row.sent ? "arrow.up.right" : "arrow.down.left")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(row.sent ? accent : .blue)
                                    .frame(width: 21, height: 20)
                                    .background((row.sent ? accent : .blue).opacity(0.10)).cornerRadius(5)
                                    .accessibilityLabel(Text(row.sent ? copy("Sent", "已发送") : copy("Received", "已接收")))
                                Image(systemName: row.icon).foregroundColor(row.color)
                                    .frame(width: 25, height: 24)
                                    .background(row.color.opacity(0.10)).cornerRadius(6).accessibilityHidden(true)
                                Text(row.name).font(.system(size: 12, weight: .medium)).lineLimit(1).help(row.name)
                                Spacer(minLength: 2)
                                Text(row.time).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
                                actionButton("folder", label: copy("Open containing folder", "打开所在目录"), enabled: row.canOpenFolder) {
                                    model.actionError = row.location?.openFolder() == true ? nil : copy("Could not open the folder.", "无法打开所在目录。")
                                }
                                actionButton("doc", label: copy("Open file", "打开文件"), enabled: row.canOpenFile) {
                                    model.actionError = row.location?.openFile() == true ? nil : copy("Could not open the file.", "无法打开文件。")
                                }
                            }
                            .frame(height: 35)
                            .padding(.horizontal, 4)
                        }
                    }
                }
            }
            if let error = model.actionError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func actionButton(_ icon: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .help(label)
        .accessibilityLabel(Text(label))
    }
}
