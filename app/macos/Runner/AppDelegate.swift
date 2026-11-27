import Cocoa
import FlutterMacOS
import Defaults
import DockProgress
import LaunchAtLogin

enum DockIcon: CaseIterable {
    case regular
    case error
    case success
}

@main
class AppDelegate: FlutterAppDelegate {
    private var statusItem: NSStatusItem?
    private var quickSendMenuItem: NSMenuItem?
    private var quickSendMenuTitle = ""
    private var shortcutUnavailableTitle = ""
    private var channel: FlutterMethodChannel?
    @MainActor private lazy var quickSend = QuickSendDesktop()
    private var widgetRoutes = QuickSendWidgetRoutes()
    private var historyAnchor: QuickSendHistoryAnchor?
    private var pendingFilesObservation: Defaults.Observation?
    private var pendingStringsObservation: Defaults.Observation?
    private var isLaunchedAsLoginItem: Bool?
    private var pendingLoginItemResults: [FlutterResult] = []
    
    override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return true
    }
    
    override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // LocalSend handles the close event manually
        return false
    }
    
    @MainActor func registerMethodChannel(binaryMessenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "main-delegate-channel", binaryMessenger: binaryMessenger)
        channel?.setMethodCallHandler { [weak self] call, result in
            DispatchQueue.main.async {
                guard let self else {
                    result(FlutterMethodNotImplemented)
                    return
                }
                self.handleFlutterCall(call, result: result)
            }
        }
        quickSend.channel = channel
        quickSend.shortcutDidChange = { [weak self] in self?.updateQuickSendMenuItem() }
    }

    override func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.servicesProvider = self
        
        let localsendBrandColor = NSColor(red: 0, green: 0.392, blue: 0.353, alpha: 0.8) // #00645a
        DockProgress.style = .squircle(color: localsendBrandColor)
        
        isLaunchedAsLoginItem = LaunchAtLogin.wasLaunchedAtLogin
        for result in pendingLoginItemResults {
            result(isLaunchedAsLoginItem)
        }
        pendingLoginItemResults.removeAll()
        
        restoreDestinationFolderAccess()
        quickSend.startShortcut()
    }

    override func applicationWillTerminate(_ notification: Notification) {
        quickSend.stopShortcut()
        quickSend.clearWidgetStatus()
    }
    
    override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showLocalSendFromMenuBar()
        return false
    }
    
    private func setupPendingItemsObservation() {
        self.pendingFilesObservation = Defaults.observe(.pendingFiles) { change in
            guard !Defaults[.pendingFiles].isEmpty else { return }
            self.sendPendingItemsToFlutter()
        }
        
        self.pendingStringsObservation = Defaults.observe(.pendingStrings) { change in
            guard !Defaults[.pendingStrings].isEmpty else { return }
            self.sendPendingItemsToFlutter()
        }
    }
    
    private func setDockIcon(icon: DockIcon) {
        switch icon {
        case .regular:
            NSApplication.shared.applicationIconImage = NSImage(named: NSImage.applicationIconName)
        case .error:
            NSApplication.shared.applicationIconImage = NSImage(named: "AppIconWithErrorMark")!
        case .success:
            NSApplication.shared.applicationIconImage = NSImage(named: "AppIconWithSuccessMark")!
        }
    }
    
    @MainActor private func setupStatusBarItem(i18n: [String: String]) {
        quickSendMenuTitle = i18n["quickSend"] ?? "Quick Send"
        shortcutUnavailableTitle = i18n["shortcutUnavailable"] ?? "Unavailable"
        updateQuickSendMenuItem()
        guard statusItem == nil else { return }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem?.button {
            let image = NSImage(named: "StatusBarItemIcon")
            image!.size = NSSize(width: 18, height: 18)
            image!.isTemplate = true
            button.image = image
            
            let menu = NSMenu()
            
            let openString = i18n["open"]!
            let openItem = NSMenuItem(title: openString, action: #selector(showLocalSendFromMenuBar), keyEquivalent: "o")
            menu.addItem(openItem)

            let quickSendItem = NSMenuItem(title: quickSendMenuTitle, action: #selector(showQuickSendFromMenuBar), keyEquivalent: "")
            quickSendItem.target = self
            menu.addItem(quickSendItem)
            quickSendMenuItem = quickSendItem
            updateQuickSendMenuItem()
            
            let quitString = i18n["quit"]!
            let quitItem = NSMenuItem(title: quitString, action: #selector(quitApp), keyEquivalent: "q")
            menu.addItem(quitItem)
            
            statusItem?.menu = menu
            
            let dragView = ContentDropView(frame: button.bounds)
            button.addSubview(dragView)
            
            dragView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dragView.topAnchor.constraint(equalTo: button.topAnchor),
                dragView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                dragView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                dragView.bottomAnchor.constraint(equalTo: button.bottomAnchor)
            ])
        }
    }
    
    @objc func showLocalSendFromMenuBar() {
        channel?.invokeMethod("showLocalSendFromMenuBar", arguments: nil)
    }

    @MainActor private func updateQuickSendMenuItem() {
        let shortcut = quickSend.shortcutStatus
        let unavailable = shortcut.registered ? "" : " · \(shortcutUnavailableTitle)"
        quickSendMenuItem?.title = "\(quickSendMenuTitle)    \(shortcut.label)\(unavailable)"
    }

    @MainActor @objc private func showQuickSendFromMenuBar() {
        quickSend.showQuickSend()
    }
    
    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
    
    func sendPendingItemsToFlutter() {
        let pendingFileBookmarks = Defaults[.pendingFiles]
        let pendingStrings = Defaults[.pendingStrings]
        var filePaths: [String] = []
        
        for bookmark in pendingFileBookmarks {
            if let url = SecurityScopedResourceManager.shared.startAccessing(bookmark: bookmark) {
                filePaths.append(url.path)
            }
        }
        
        if !filePaths.isEmpty {
            channel?.invokeMethod("onPendingFiles", arguments: filePaths)
        }
        if !pendingStrings.isEmpty {
            channel?.invokeMethod("onPendingStrings", arguments: pendingStrings)
        }
        
        Defaults[.pendingFiles] = []
        Defaults[.pendingStrings] = []
        
        self.showLocalSendFromMenuBar()
    }
    
    // START: handle opened files
    @MainActor private func handleFlutterCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "methodChannelInitialized":
            /// Any call to the channel is dropped until methodChannelInitialized is called from Flutter
            setupPendingItemsObservation()
            result(nil)
            quickSend.markReady()
            if let route = widgetRoutes.markReady() { openWidgetRoute(route) }
        case "setupStatusBar":
            guard let arguments = call.arguments as? [String: Any],
                  let open = arguments["open"] as? String, let quit = arguments["quit"] as? String,
                  let visible = arguments["visible"] as? Bool else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected status bar options", details: nil))
                return
            }
            setupStatusBarItem(i18n: [
                "open": open, "quit": quit,
                "quickSend": arguments["quickSend"] as? String ?? "Quick Send",
                "shortcutUnavailable": arguments["shortcutUnavailable"] as? String ?? "Unavailable",
            ])
            statusItem?.isVisible = visible
            result(nil)
        case "setStatusBarVisible":
            guard let visible = call.arguments as? Bool else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected status bar visibility", details: nil))
                return
            }
            statusItem?.isVisible = visible
            result(nil)
        case "showQuickSend":
            quickSend.showQuickSend()
            result(nil)
        case "editQuickSendShortcut":
            if let window = mainFlutterWindow {
                quickSend.editShortcut(in: window) { [weak self] in result(self?.quickSend.shortcutValue) }
            } else {
                result(quickSend.shortcutValue)
            }
        case "getQuickSendShortcut":
            result(quickSend.shortcutValue)
        case "createQuickSendHistoryBookmark":
            let bookmark = (call.arguments as? String).flatMap { path in
                try? URL(fileURLWithPath: path).bookmarkData(
                    options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                    includingResourceValuesForKeys: nil, relativeTo: nil
                )
            }
            result(bookmark?.base64EncodedString())
        case "updateQuickSendTarget":
            if let arguments = call.arguments as? [String: Any] { quickSend.updateTarget(arguments) }
            result(nil)
        case "updateQuickSendProgress":
            if let arguments = call.arguments as? [String: Any] { quickSend.updateProgress(arguments) }
            result(nil)
        case "setQuickSendPinVisible":
            if let visible = call.arguments as? Bool { quickSend.setPinVisible(visible) }
            result(nil)
        case "restoreWindowFrame":
            guard let window = mainFlutterWindow else {
                result(FlutterError(code: "WINDOW_UNAVAILABLE", message: "Main window is unavailable", details: nil))
                return
            }
            result(window.setFrameUsingName("LocalSendMainWindow"))
        case "configureWindowFrameAutosave":
            let windowFrameStorageName = "LocalSendMainWindow"
            guard let arguments = call.arguments as? [String: Any],
                  let enabled = arguments["enabled"] as? Bool else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected window frame autosave options", details: nil))
                return
            }
            guard let window = mainFlutterWindow else {
                result(FlutterError(code: "WINDOW_UNAVAILABLE", message: "Main window is unavailable", details: nil))
                return
            }
            if enabled {
                // AppKit reloads the saved frame when enabling autosave. Keep the current placement.
                window.saveFrame(usingName: windowFrameStorageName)
                guard window.setFrameAutosaveName(windowFrameStorageName) else {
                    result(FlutterError(code: "AUTOSAVE_UNAVAILABLE", message: "Window frame autosave name is unavailable", details: nil))
                    return
                }
            } else {
                guard window.setFrameAutosaveName("") else {
                    result(FlutterError(code: "AUTOSAVE_UNAVAILABLE", message: "Could not disable window frame autosave", details: nil))
                    return
                }
                NSWindow.removeFrame(usingName: windowFrameStorageName)
            }
            result(nil)
        case "removeDestinationFolderAccess":
            removeExistingDestinationAccess()
            result(nil)
        case "persistDestinationFolderAccess":
            let folderPath = call.arguments as! String
            do {
                try saveDestinationFolderAccess(folderPath)
                result(nil)
            } catch {
                result(FlutterError(code: "REQUEST_FOLDER_ACCESS_FAILED", message: "An error occurred while requesting folder access", details: nil))
            }
        case "updateDockProgress":
            let progress = call.arguments as! Double
            DockProgress.progress = progress
            result(nil)
        case "setDockIcon":
            let newIconIndex = call.arguments as! Int
            let newIcon = DockIcon.allCases[newIconIndex]
            setDockIcon(icon: newIcon)
            result(nil)
        case "getLaunchAtLogin":
            result(LaunchAtLogin.isEnabled)
        case "setLaunchAtLogin":
            if let launchAtLogin = call.arguments as? Bool {
                LaunchAtLogin.isEnabled = launchAtLogin
                result(nil)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected a boolean value", details: nil))
            }
        case "getLaunchAtLoginMinimized":
            result(UserDefaults.standard.bool(forKey: "launchAtLoginMinimized"))
        case "setLaunchAtLoginMinimized":
            if let launchAtLoginMinimized = call.arguments as? Bool {
                UserDefaults.standard.set(launchAtLoginMinimized, forKey: "launchAtLoginMinimized")
                result(nil)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected a boolean value", details: nil))
            }
        case "isLaunchedAsLoginItem":
            if let isLaunchedAsLoginItem = isLaunchedAsLoginItem {
                result(isLaunchedAsLoginItem)
            } else {
                // The launch Apple event is only available in `applicationDidFinishLaunching`.
                pendingLoginItemResults.append(result)
            }
        case "hasPendingHistoryWidgetRoute":
            result(widgetRoutes.hasPendingHistory)
        case "isReduceMotionEnabled":
            result(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        case "openFirewallSettings":
            openFirewallSettings()
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }
    
    private func saveDestinationFolderAccess(_ folderPath: String) throws {
        let folderURL = URL(fileURLWithPath: folderPath)
        let bookmarkData = try folderURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        Defaults[.destinationFolderBookmark] = bookmarkData
    }
    
    private func removeExistingDestinationAccess() {
        guard let existingBookmarkData = Defaults[.destinationFolderBookmark] else { return }
        if let url = SecurityScopedResourceManager.shared.startAccessing(bookmark: existingBookmarkData) {
            SecurityScopedResourceManager.shared.stopAccessing(url: url)
            Defaults[.destinationFolderBookmark] = nil
        }
    }
    
    private func restoreDestinationFolderAccess() {
        guard let bookmarkData = Defaults[.destinationFolderBookmark] else { return }
        do {
            var isStale = false
            let url = try URL(resolvingBookmarkData: bookmarkData, options: .withSecurityScope, bookmarkDataIsStale: &isStale)
            if !isStale {
                let _ = url.startAccessingSecurityScopedResource()
            }
        } catch {
            print("Failed to restore folder access: \(error)")
        }
    }
    
    override func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        /**
         Although file URLs shared via the dock icon or the "open with" file menu item already contain access permission, we pass this through the bookmark mechanism for uniformity and readability of the code with URLs shared from the share extension.
         - SeeAlso: [Enabling App Sandbox#Enabling User-Selected File Access](https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/EnablingAppSandbox.html#//apple_ref/doc/uid/TP40011195-CH4-SW6)
         - SeeAlso: [``Shared/createBookmarkForFile(at:)``](x-source-tag://create-bookmark-func)
         */
        if let fileBookmark = createBookmarkForFile(at: URL(fileURLWithPath: filename)) {
            Defaults[.pendingFiles].append(fileBookmark)
        }
        return true
    }
    
    override func application(_ sender: NSApplication, openFiles filenames: [String]) {
        for filename in filenames {
            if let fileBookmark = createBookmarkForFile(at: URL(fileURLWithPath: filename)) {
                Defaults[.pendingFiles].append(fileBookmark)
            }
        }
    }

    override func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme == QuickSendWidgetRoute.scheme {
                let width = QuickSendWidgetRoute.historyWidgetWidth(in: url)
                if width != nil || url == QuickSendWidgetRoute.history.url {
                    historyAnchor = QuickSendHistoryAnchor(click: NSEvent.mouseLocation, widgetWidth: width ?? 155)
                }
                if let route = widgetRoutes.accept(url) { openWidgetRoute(route) }
            } else if url.isFileURL {
                if let fileBookmark = createBookmarkForFile(at: url) {
                    Defaults[.pendingFiles].append(fileBookmark)
                }
            } else {
                Defaults[.pendingStrings].append(url.absoluteString)
            }
        }
    }

    @MainActor private func openWidgetRoute(_ route: QuickSendWidgetRoute) {
        switch route {
        case .main: showLocalSendFromMenuBar()
        case .history:
            quickSend.showHistory(anchor: historyAnchor)
            historyAnchor = nil
        case .send: quickSend.showQuickSend()
        }
    }
    // END: handle opened files

    /// Also handles text dropped on the Dock icon
    @objc func handleSendTextService(_ pasteboard: NSPasteboard, userData: String, error: NSErrorPointer) {
        guard let string = pasteboard.string(forType: .string) else { return }
        Defaults[.pendingStrings].append(string)
    }
}
