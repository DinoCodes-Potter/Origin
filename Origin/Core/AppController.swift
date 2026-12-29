import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Owns the long-lived objects and the two windows.
final class AppController: ObservableObject {
    static let shared = AppController()

    let index = SourceIndex()
    let searchModel: SearchModel

    private var started = false
    private var hotKey: HotKey?
    private var quickHotKey: HotKey?
    private var quickPanel: QuickPanel?
    private lazy var quickModel: SearchModel = {
        let model = SearchModel(index: index)
        model.isQuick = true
        return model
    }()
    private var browsing = false
    private var keyMonitor: Any?
    private var searchWindow: NSWindow?
    private var settingsWindow: NSWindow?

    private let firstRunKey = "hasLaunchedBefore"

    private init() {
        searchModel = SearchModel(index: index)
    }

    func start() {
        guard !started else { return }
        started = true

        CrashLog.install()
        Memory.watch()
        SmoothCaret.shared.start()
        Activity.shared.start()
        watchWindows()
        index.start()
        Clipboard.shared.start()
        AutoFile.watch(index)
        Indexer.shared.start()
        Theme.migrate()
        Theme.apply()

        registerKeys()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if ShortcutRecorder.Recorder.active { return event }
            // A held arrow can repeat faster than the list redraws. Drop the stale repeats,
            // so the selection stops the moment the key is released.
            if event.isARepeat, [kVK_UpArrow, kVK_DownArrow].contains(Int(event.keyCode)),
               ProcessInfo.processInfo.systemUptime - event.timestamp > 0.08 {
                return nil
            }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "," {
                self?.showSettings()
                return nil
            }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "w",
               let key = NSApp.keyWindow {
                if let quick = key as? QuickPanel { quick.dismiss() } else { key.performClose(nil) }
                return nil
            }
            // While an input method is composing, Return, Escape, Space and the arrows are its own.
            if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
            if let self, let panel = self.quickPanel, NSApp.keyWindow === panel {
                let state = QuickState.shared
                let shell = Shell.shared
                let query = self.quickModel.query
                let terminal = Shell.enabled && (shell.showing(query) || shell.typed(query) == "")
                switch Int(event.keyCode) {
                case kVK_Escape:
                    if shell.running { shell.stop() }
                    else if terminal && !shell.command.isEmpty { shell.clear() }
                    else { panel.dismiss() }
                case kVK_DownArrow, kVK_UpArrow:
                    let step = Int(event.keyCode) == kVK_UpArrow ? -1 : 1
                    if !terminal { state.move(step) }
                    else if let old = shell.recall(step) { self.quickModel.query = "> " + old }
                case kVK_Return where event.modifierFlags.contains(.command):
                    if let record = state.current?.record { Usage.note(record.path); self.openAtMatch(record, model: self.quickModel); panel.dismiss() }
                case kVK_Return:
                    // With an empty field, Return confirms the command that is waiting.
                    if terminal && query.isEmpty { if !shell.confirming.isEmpty { shell.run(shell.confirming) } }
                    else if let item = state.current {
                        if !item.stays { panel.dismiss() }
                        let busy = shell.running
                        state.perform(item)
                        // Only commands empty the field. A description must stay, or its results vanish.
                        if item.id.hasPrefix("shell ") && !busy { self.quickModel.query = "" }
                    }
                case kVK_ANSI_R where event.modifierFlags.contains(.command):
                    if let record = state.current?.record { FileActions.reveal([record]); panel.dismiss() }
                default: return event
                }
                return nil
            }
            // While Quick Look is open it is the key window: arrows step through the results, as in Finder.
            if let self, self.searchModel.preview != nil, self.quickPanel == nil || NSApp.keyWindow !== self.quickPanel,
               [kVK_UpArrow, kVK_DownArrow].contains(Int(event.keyCode)),
               event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                self.searchModel.move(Int(event.keyCode) == kVK_UpArrow ? -1 : 1)
                self.searchModel.preview = self.searchModel.selectedRecords.first?.url
                self.browsing = true
                return nil
            }
            guard let self, let window = self.searchWindow, NSApp.keyWindow === window else { return event }
            // After arrowing to a file, space previews it, as in Finder. While typing, it is a space.
            let arrowed = self.browsing
            self.browsing = false
            // "/" jumps to the search box. While typing there, it is an ordinary slash.
            if event.charactersIgnoringModifiers == "/", event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
               arrowed || !(window.firstResponder is NSTextView) {
                NotificationCenter.default.post(name: .originFocusSearch, object: nil)
                // If the box already has the cursor, select its text so typing starts a new search.
                (window.firstResponder as? NSTextView)?.selectAll(nil)
                return nil
            }
            switch Int(event.keyCode) {
            case kVK_Space where (arrowed || self.searchModel.query.isEmpty || !(window.firstResponder is NSTextView))
                && !self.searchModel.selectedRecords.isEmpty
                && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty:
                self.browsing = arrowed
                self.searchModel.preview = self.searchModel.preview == nil ? self.searchModel.selectedRecords.first?.url : nil
            case kVK_Return where event.modifierFlags.contains(.command):
                if let record = self.searchModel.selectedRecords.first { self.openAtMatch(record, model: self.searchModel) }
            // Escape clears the search first, then closes the window.
            case kVK_Escape:
                if self.searchModel.query.isEmpty { window.close() } else { self.searchModel.query = "" }
            case kVK_ANSI_D where event.modifierFlags.contains(.command):
                Shelf.shared.add(self.searchModel.selectedRecords.map(\.url))
            case kVK_ANSI_Y where event.modifierFlags.contains(.command):
                self.searchModel.preview = self.searchModel.preview == nil ? self.searchModel.selectedRecords.first?.url : nil
            // Only with an empty search box, where ⌘⌫ has no text to delete.
            case kVK_Delete where event.modifierFlags.contains(.command) && self.searchModel.query.isEmpty:
                let records = self.searchModel.selectedRecords
                DispatchQueue.main.async {
                    Bulk.trash(records, title: records.count == 1 ? records[0].name : "\(records.count) files")
                }
            // Works even when the preview, which holds the ⌘R button, is hidden.
            case kVK_ANSI_R where event.modifierFlags.contains(.command):
                FileActions.reveal(self.searchModel.selectedRecords)
            // Finder's shortcuts. ⌘C keeps copying text whenever some is selected.
            case kVK_DownArrow where event.modifierFlags.contains(.command):
                FileActions.open(self.searchModel.selectedRecords)
            case kVK_ANSI_C where event.modifierFlags.contains([.command, .option]) && !self.searchModel.selectedRecords.isEmpty:
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(self.searchModel.selectedRecords.map(\.path).joined(separator: "\n"), forType: .string)
            case kVK_ANSI_C where event.modifierFlags.contains(.command) && !self.searchModel.selectedRecords.isEmpty
                && ((window.firstResponder as? NSTextView)?.selectedRange().length ?? 0) == 0:
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects(self.searchModel.selectedRecords.map { $0.url as NSURL })
            case kVK_PageDown: self.searchModel.move(10); self.browsing = true
            case kVK_PageUp: self.searchModel.move(-10); self.browsing = true
            case kVK_DownArrow where window.firstResponder is NSTextView: self.searchModel.move(1); self.browsing = true
            case kVK_UpArrow where window.firstResponder is NSTextView: self.searchModel.move(-1); self.browsing = true
            default: return event
            }
            return nil
        }

        Task { @MainActor in Updater.shared.start() }
        // Catches up anything indexed while the person's own model server was not running.
        if LocalAI.embedder != nil {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) { Library.shared.upgradeVectors() }
        }

        // Open the window on every launch, so starting the app always shows something. The only
        // exception is the silent start at login, once the welcome has been seen.
        UserDefaults.standard.set(true, forKey: firstRunKey)
        let silent = Self.launchedAtLogin && UserDefaults.standard.bool(forKey: "seenWelcome3")
        if !silent {
            // Not inside applicationDidFinishLaunching itself: a window ordered front that early can
            // end up behind other apps, which looks like "it only opened in the menu bar".
            DispatchQueue.main.async { [weak self] in self?.showSearch() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                if !Onboarding.completed { self?.showSearch() }
                else if let window = self?.searchWindow, !window.isVisible || !window.isKeyWindow { self?.showSearch() }
            }
        }
    }

    func releaseKeys() {
        hotKey = nil
        quickHotKey = nil
    }

    /// Registers both chosen shortcuts. False if macOS refused one.
    @discardableResult
    func registerKeys() -> Bool {
        releaseKeys()
        let open = Shortcut.open, quick = Shortcut.quick
        hotKey = HotKey(keyCode: open.code, modifiers: open.mods) { [weak self] in
            self?.showSearch()
            NotificationCenter.default.post(name: .originHotKey, object: nil)
        }
        quickHotKey = HotKey(keyCode: quick.code, modifiers: quick.mods, id: 2) { [weak self] in
            self?.toggleQuickSearch()
        }
        return hotKey?.ok == true && quickHotKey?.ok == true
    }

    func openAtMatch(_ record: FileRecord, model: SearchModel) {
        MatchViewer.show(record.url, hit: model.moments[record.path], words: Finder.tokens(model.query))
    }

    /// True when macOS started the app as a login item ('prdt' = 'lgit' in the launch event).
    private static var launchedAtLogin: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let code = event?.paramDescriptor(forKeyword: AEKeyword(0x70726474))?.enumCodeValue
        return code == OSType(0x6C676974)
    }

    // MARK: Windows

    func showSearch() {
        index.rescan(minInterval: 60)
        NameIndex.shared.refresh()
        if Onboarding.completed { Indexer.shared.checkIfStale() }
        // First run has its own window; the app opens once it is finished or skipped.
        if !Onboarding.completed {
            searchWindow?.close()
            settingsWindow?.close()
            Onboarding.show()
            return
        }
        Embedder.shared.prewarm()
        prepareSearchWindow()
        NSApp.activate(ignoringOtherApps: true)
        if let window = searchWindow { open(window) }
        NotificationCenter.default.post(name: .originFocusSearch, object: nil)
    }

    /// A short rise and fade when the window was closed. It takes the keyboard at once, so typing
    /// never waits for the animation. Only position and opacity change, so nothing is laid out again.
    private func open(_ window: NSWindow) {
        let animate = Motion.on && !window.isVisible && !window.isMiniaturized
            && !window.styleMask.contains(.fullScreen)
        let end = window.frame
        if animate {
            window.alphaValue = 0
            window.setFrameOrigin(NSPoint(x: end.minX, y: end.minY - 10))
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        insetButtons(window)
        guard animate else { window.alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1)
            window.animator().alphaValue = 1
            window.animator().setFrame(end, display: true)
        }
    }

    /// Builds the main window without showing it, so the intro knows where to grow to.
    @discardableResult
    func prepareSearchWindow() -> NSWindow {
        if let searchWindow { return searchWindow }
        let root = SearchView(model: searchModel, index: index)
        let window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.title = Config.appName
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none  // open(_:) animates it; the system's zoom would play on top.
        window.contentMinSize = NSSize(width: 660, height: 440)
        window.setContentSize(NSSize(width: 1180, height: 720))
        window.center()
        window.setFrameAutosaveName("OriginSearchWindow")
        // A frame saved on a monitor that is gone would open the window off screen.
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) { window.center() }
        searchWindow = window
        keepButtonsInset(window)
        return window
    }

    private var placingButtons = false

    /// Moves close, minimise and zoom in from the corner. With the sidebar hidden they line up with the
    /// middle of the search bar, which then sits beside them.
    private func insetButtons(_ window: NSWindow) {
        guard !placingButtons, !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let bar = close.superview, let container = bar.superview else { return }
        placingButtons = true
        defer { placingButtons = false }
        let collapsed = window === searchWindow
            && !(UserDefaults.standard.object(forKey: "showSidebar") as? Bool ?? true)
        // The search bar is 48 points tall, one gap below the top edge.
        let centre: CGFloat = collapsed ? Metric.gap + 24 : 22
        // The title bar has to be tall enough to hold them, or the lower half can't be clicked.
        let height = (centre + close.frame.height / 2 + 2).rounded(.up)
        var frame = container.frame
        frame.size.height = height
        frame.origin.y = window.frame.height - height
        if container.frame != frame { container.frame = frame }
        if bar.frame != container.bounds { bar.frame = container.bounds }
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (i, type) in types.enumerated() {
            guard let button = window.standardWindowButton(type) else { continue }
            let origin = NSPoint(x: 15 + CGFloat(i) * 23, y: height - centre - button.frame.height / 2)
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }

    /// AppKit puts the buttons back whenever it lays out the title bar, so move them again.
    private func keepButtonsInset(_ window: NSWindow) {
        func watch(_ name: Notification.Name, _ object: Any?) {
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self, weak window] _ in
                if let window { self?.insetButtons(window) }
            }
        }
        for name in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didExitFullScreenNotification, NSWindow.didDeminiaturizeNotification] {
            watch(name, window)
        }
        if let close = window.standardWindowButton(.closeButton) {
            close.postsFrameChangedNotifications = true
            watch(NSView.frameDidChangeNotification, close)
        }
        // Showing or hiding the sidebar is stored here.
        watch(UserDefaults.didChangeNotification, nil)
    }

    func toggleQuickSearch() {
        if let panel = quickPanel, panel.isVisible, !panel.closing { panel.dismiss(); return }
        // The intro comes first.
        guard Onboarding.completed else {
            showSearch()
            return
        }
        Jump.capture()
        Tabs.load()
        index.rescan(minInterval: 60)
        NameIndex.shared.refresh()
        if quickPanel == nil {
            let panel = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 680, height: 480),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            let host = NSHostingController(rootView: QuickSearchView(model: quickModel) { [weak panel] in
                panel?.dismiss()
            })
            host.sizingOptions = []  // The window decides the size, not SwiftUI.
            panel.contentViewController = host
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .floating
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.setContentSize(NSSize(width: 680, height: 480))
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel,
                                                   queue: .main) { [weak panel] _ in panel?.dismiss() }
            NotificationCenter.default.addObserver(forName: .originQuickExpand, object: nil, queue: .main) { [weak panel] note in
                guard let panel else { return }
                var frame = panel.frame
                let height: CGFloat = (note.object as? Bool) == true ? 620 : 480
                frame.origin.y += frame.height - height  // The top edge stays put.
                frame.size.height = height
                // animate: true blocks typing while it runs; the animator does not.
                if Motion.on { NSAnimationContext.runAnimationGroup { $0.duration = 0.16; panel.animator().setFrame(frame, display: true) } }
                else { panel.setFrame(frame, display: true) }
            }
            quickPanel = panel
        }
        quickModel.reset()
        quickPanel?.present()
        NotificationCenter.default.post(name: .originFocusQuick, object: nil)
    }

    func showSettings() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView())
            host.sizingOptions = []
            let window = NSWindow(contentViewController: host)
            window.title = "Settings"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
            window.isMovableByWindowBackground = true
            window.setContentSize(NSSize(width: 700, height: 500))
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
            keepButtonsInset(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        if let window = settingsWindow { insetButtons(window) }
    }
}

/// A borderless panel refuses the keyboard unless told otherwise.
final class QuickPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    private(set) var closing = false

    /// Fades in while rising a few points.
    func present() {
        closing = false
        center()
        let end = frame
        if Motion.on { setFrame(end.offsetBy(dx: 0, dy: -12), display: false); alphaValue = 0 }
        makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.on ? 0.12 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(end, display: true)
            animator().alphaValue = 1
        }
    }

    func dismiss() {
        guard isVisible, !closing else { return }
        closing = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Motion.on ? 0.08 : 0
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.closing else { return }
            self.orderOut(nil)
            self.closing = false
        })
    }
}

extension Notification.Name {
    static let originFound = Notification.Name("originFound")
    static let originFocusQuick = Notification.Name("originFocusQuick")
    static let originQuickExpand = Notification.Name("originQuickExpand")
    static let originHotKey = Notification.Name("originHotKey")
    static let originFocusSearch = Notification.Name("originFocusSearch")
}

/// Writes the reason for a crash to ~/Library/Application Support/Origin/crash.log, so it can be fixed
/// from the real stack instead of guessed at. Best effort: it runs while the app is already dying.
enum CrashLog {
    static let path: String = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Origin")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("crash.log").path
    }()

    static func install() {
        _ = path
        NSSetUncaughtExceptionHandler { exception in
            CrashLog.write("Uncaught exception \(exception.name.rawValue): \(exception.reason ?? "no reason")",
                           exception.callStackSymbols)
        }
        for code in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] {
            signal(code) { received in
                alarm(3)  // If writing the log ever hangs, still die instead of freezing.
                CrashLog.write("Signal \(received)", Thread.callStackSymbols)
                signal(received, SIG_DFL)
                raise(received)
            }
        }
    }

    static func write(_ title: String, _ stack: [String]) {
        let text = "\n=== \(Date()) ===\n\(title)\n" + stack.joined(separator: "\n") + "\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? text.write(toFile: path, atomically: false, encoding: .utf8)
        }
    }
}

// MARK: - Menu bar

/// Origin lives in the menu bar. While one of its windows is open it also gets menus and a Dock icon,
/// because macOS shows menus only for a regular app.
extension AppController {
    fileprivate func watchWindows() {
        let center = NotificationCenter.default
        func counts(_ window: NSWindow) -> Bool { window.styleMask.contains(.titled) && !(window is NSPanel) }
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow, counts(window) else { return }
            let appearing = NSApp.activationPolicy() != .regular
            if appearing { NSApp.setActivationPolicy(.regular) }
            // SwiftUI may replace the menu, so put ours back whenever a window comes forward.
            DispatchQueue.main.async {
                MainMenu.shared.install()
                if appearing { NSApp.activate(ignoringOtherApps: true) }
            }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let closing = note.object as? NSWindow, counts(closing) else { return }
            DispatchQueue.main.async {
                if !NSApp.windows.contains(where: { $0 !== closing && counts($0) && ($0.isVisible || $0.isMiniaturized) }) {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }

    fileprivate var menuSelection: [FileRecord] { searchModel.selectedRecords }
}

private final class MainMenu: NSObject {
    static let shared = MainMenu()
    private var menu: NSMenu?

    func install() {
        if let menu { if NSApp.mainMenu !== menu { NSApp.mainMenu = menu }; return }
        let bar = NSMenu()
        @discardableResult
        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let sub = NSMenu(title: title)
            items.forEach { sub.addItem($0) }
            let top = NSMenuItem()
            top.submenu = sub
            bar.addItem(top)
            return sub
        }
        func item(_ title: String, _ action: Selector, _ key: String = "",
                  _ flags: NSEvent.ModifierFlags = .command, own: Bool = false) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            if own { item.target = self }
            return item
        }
        add("Origin", [
            item("About Origin", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            item("Check for Updates…", #selector(checkUpdates), own: true),
            .separator(),
            item("Settings…", #selector(settings), ",", own: true),
            .separator(),
            item("Hide Origin", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Quit Origin", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add("File", [
            item("Find a File…", #selector(find), "f", own: true),
            item("Open", #selector(openFiles), "o", own: true),
            item("Show in Finder", #selector(reveal), "r", own: true),
            item("Quick Look", #selector(quickLook), "y", own: true),
            item("Add to Shelf", #selector(shelve), "d", own: true),
            item("Copy File Path", #selector(copyPath), "c", [.command, .option], own: true),
            .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        add("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        add("Tools", [
            item("Open at Match", #selector(openMatch), "\r", own: true),
            .separator(),
            item("Organize a Folder…", #selector(organize), own: true),
            item("Duplicate Cleaner…", #selector(cleaner), own: true),
            item("Private Vault…", #selector(vault), "l", [.command, .shift], own: true),
        ])
        add("View", [
            item("Show or Hide Sources", #selector(sources), "1", own: true),
            item("Show or Hide Preview", #selector(previewPane), "2", own: true),
        ])
        NSApp.windowsMenu = add("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.helpMenu = add("Help", [item("Origin Help", #selector(openHelp), "?", own: true)])
        menu = bar
        NSApp.mainMenu = bar
    }

    @objc private func openMatch() {
        let app = AppController.shared
        if let record = app.menuSelection.first { app.openAtMatch(record, model: app.searchModel) }
    }
    @objc private func organize() { VaultActions.showOrganizer() }
    @objc private func cleaner() { VaultActions.showCleaner() }
    @objc private func vault() { VaultActions.showVault() }
    @objc private func openHelp() { HelpWindow.show() }
    @objc private func checkUpdates() { Task { @MainActor in Updater.shared.check(asked: true) } }
    @objc private func settings() { AppController.shared.showSettings() }
    @objc private func find() { AppController.shared.showSearch() }
    @objc private func openFiles() { FileActions.open(AppController.shared.menuSelection) }
    @objc private func reveal() { FileActions.reveal(AppController.shared.menuSelection) }
    @objc private func shelve() { Shelf.shared.add(AppController.shared.menuSelection.map(\.url)) }
    @objc private func quickLook() { AppController.shared.toggleQuickLook() }
    @objc private func copyPath() {
        let paths = AppController.shared.menuSelection.map(\.path)
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }
    @objc private func sources() { toggle("showSidebar") }
    @objc private func previewPane() { toggle("showPreview") }
    private func toggle(_ key: String) {
        UserDefaults.standard.set(!(UserDefaults.standard.object(forKey: key) as? Bool ?? true), forKey: key)
    }
}

extension AppController {
    fileprivate func toggleQuickLook() {
        searchModel.preview = searchModel.preview == nil ? menuSelection.first?.url : nil
    }
}
