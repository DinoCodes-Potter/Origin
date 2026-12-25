import AppKit
import ServiceManagement
import SwiftUI
import Speech
import ApplicationServices

enum SettingsTab: String, CaseIterable {
    case general = "General", appearance = "Appearance", results = "Results", library = "Library", answers = "Answers"
    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .appearance: return "paintpalette.fill"
        case .results: return "list.bullet"
        case .library: return "books.vertical.fill"
        case .answers: return "sparkles"
        }
    }
    var color: Color {
        switch self {
        case .general: return .gray
        case .appearance: return .blue
        case .results: return .orange
        case .library: return .purple
        case .answers: return .pink
        }
    }
}

/// A sidebar and a grouped form, laid out like System Settings.
struct SettingsView: View {
    @ObservedObject var license: LicenseManager
    @StateObject private var state = SettingsState()
    @Namespace private var highlight

    @AppStorage("theme") private var theme = "system"
    @AppStorage("accent") private var accent = "theme"
    @AppStorage("accentHex") private var accentHex = "3B82F6"
    @AppStorage("bgHex") private var bgHex = ""
    @AppStorage("textScale") private var textScale = 1.0
    @AppStorage("animations") private var animations = true
    @AppStorage("smoothCaret") private var smoothCaret = false
    @AppStorage("terminalInBar") private var terminalInBar = false
    @AppStorage("terminalKey") private var terminalKey = ">"
    @AppStorage("showSidebar") private var showSidebar = true
    @AppStorage("showPreview") private var showPreview = true
    @AppStorage("previewWidth") private var previewWidth = 320.0
    @AppStorage("density") private var density = "comfortable"
    @AppStorage("showIcons") private var showIcons = true
    @AppStorage("showDetails") private var showDetails = true
    @AppStorage("showDates") private var showDates = true
    @AppStorage("seenSplash") private var seenSplash = false
    @AppStorage("seenWelcome3") private var seenWelcome3 = false
    @AppStorage("menuSearch") private var menuSearch = true

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 2) {
                ForEach(SettingsTab.allCases, id: \.self) { row($0) }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.top, 56)
            .frame(width: 190)
            .background(.regularMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(state.tab.rawValue).font(.title2.weight(.bold))
                    .padding(.horizontal, 20).padding(.top, 14)
                ZStack {
                    Group {
                        switch state.tab {
                        case .general: general
                        case .appearance: appearance
                        case .results: layout
                        case .library: LibrarySettings()
                        case .answers: answers
                        }
                    }
                    .id(state.tab)
                    .transition(.asymmetric(insertion: .offset(y: 8).combined(with: .opacity),
                                            removal: .opacity.animation(.linear(duration: 0.01))))
                }
                .animation(Motion.fade, value: state.tab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
            .background(Theme.canvas)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .tint(Theme.accent)
    }

    private func row(_ tab: SettingsTab) -> some View {
        let on = state.tab == tab
        return Button { state.tab = tab } label: {
            HStack(spacing: 8) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(tab.color.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                Text(tab.rawValue)
                Spacer()
            }
            .padding(.horizontal, 6).frame(height: 32)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.1))
                        .matchedGeometryEffect(id: "tab", in: highlight)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(Motion.select, value: state.tab)
    }

    // MARK: Appearance

    private var customColor: Binding<Color> {
        Binding(get: { Color(hex: accentHex) ?? .blue },
                set: { accentHex = $0.hex; accent = "custom" })
    }

    private var customBackground: Binding<Color> {
        Binding(get: { Color(hex: bgHex) ?? Theme.canvas },
                set: { bgHex = $0.hex; Theme.apply() })
    }

    private func swatch(_ look: Theme.Look) -> some View {
        Button { Theme.choose(look) } label: {
            ThemePreview(look: look, selected: theme == look.id, ring: Theme.accent)
        }
        .buttonStyle(.plain)
    }

    private var appearance: some View {
        Form {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                    ForEach(Theme.all, id: \.id) { swatch($0) }
                }
                LabeledContent("Accent color") {
                    HStack(spacing: 4) {
                        ForEach(Theme.accents, id: \.0) { item in
                            Button { accent = item.0 } label: {
                                Circle().fill(item.1).frame(width: 16, height: 16)
                                    .overlay(Circle().fill(.white).frame(width: 6, height: 6)
                                        .scaleEffect(accent == item.0 ? 1 : 0.01)
                                        .opacity(accent == item.0 ? 1 : 0))
                                    .padding(2)
                                    .animation(Motion.select, value: accent)
                            }
                            .buttonStyle(.plain)
                            .help(item.0 == "system" ? "Same as macOS" : item.0.capitalized)
                        }
                    }
                }
                ColorPicker("Custom accent color", selection: customColor, supportsOpacity: false)
                LabeledContent("Background color") {
                    HStack {
                        if !bgHex.isEmpty {
                            Button("Use Theme's") { bgHex = ""; Theme.apply() }
                        }
                        ColorPicker("Background color", selection: customBackground, supportsOpacity: false).labelsHidden()
                    }
                }
                Picker("Text size", selection: $textScale) {
                    Text("Small").tag(0.92)
                    Text("Normal").tag(1.0)
                    Text("Large").tag(1.15)
                }
            }
            Section {
                Toggle("Animations", isOn: $animations)
                Toggle("Smooth caret movement", isOn: $smoothCaret)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: Layout

    private var layout: some View {
        Form {
            Section("Panels") {
                Toggle("Sources sidebar", isOn: $showSidebar)
                Toggle("Preview", isOn: $showPreview)
                Text("Drag the gap beside a panel to resize it. A very narrow window hides the preview.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Result rows") {
                Picker("Density", selection: $density) {
                    Text("Compact").tag("compact")
                    Text("Comfortable").tag("comfortable")
                    Text("Roomy").tag("roomy")
                }
                .pickerStyle(.segmented)
                Toggle("File icons and thumbnails", isOn: $showIcons)
                Toggle("Source and size line", isOn: $showDetails)
                Toggle("Dates", isOn: $showDates)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: Answers

    private var answers: some View {
        Form {
            Section("Smart search") {
                EmbedderSetup(tint: Theme.accent)
                Text("Finds files by meaning. Switching models updates the index in the background.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Local model") {
                AssistantSetup(tint: Theme.accent)
                Text("Qwen3.5 2B, run by llama.cpp. It uses memory only while answering and for a short time after, then quits. The RAM figures are estimates.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Ask Your Files…") { AskWindow.show() }
                Text("Answers use the text already in your Library index. Nothing is re-indexed, and your questions never leave this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: General

    @AppStorage("rememberActivity") private var remember = false
    @AppStorage("contextKeyword") private var contextKeyword = "recall"
    @AppStorage("mediaSearch") private var mediaSearch = false
    // Read here so the captions below redraw as soon as a shortcut is changed.
    @AppStorage("quickShortcut") private var quickStored = ""
    private var quickLabel: String { _ = quickStored; return Shortcut.quick.label }
    private var general: some View {
        Form {
            Section("Pictures, video and sound") {
                Toggle("Search inside images, videos and audio", isOn: $mediaSearch)
                    .onChange(of: mediaSearch) { _ in
                        let read = { DispatchQueue.main.async {
                            let index = AppController.shared.index
                            index.readScreenshots(index.records.filter(Media.wanted))
                        } }
                        if mediaSearch { SFSpeechRecognizer.requestAuthorization { _ in read() } } else { read() }
                    }
                Text(mediaSearch ? "On: reading images, video and audio on this Mac, in the background. Uses more memory and power while it works." : "Off: images, video and audio are not searched inside.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Startup") {
                Toggle("Open Origin when I log in", isOn: $state.launchAtLogin)
                    .onChange(of: state.launchAtLogin) { enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            state.launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                ShortcutRecorder(title: "Open Origin", quick: false)
                ShortcutRecorder(title: "Quick search", quick: true)
                Button("Replay the intro") {
                    seenSplash = false
                    seenWelcome3 = false
                    AppController.shared.showSearch()
                }
            }

            Section("Menus and System Settings") {
                Toggle("Search app menus", isOn: $menuSearch)
                LabeledContent("Accessibility permission", value: state.trusted ? "Allowed" : "Not allowed yet")
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        state.trusted = AXIsProcessTrusted()
                    }
                if !state.trusted {
                    Button("Allow Accessibility…") {
                        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                    }
                }
                Button("Open Accessibility Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Text(menuSearch ? "In any app, press \(quickLabel) and type a menu item or settings pane. This works in the quick search bar, not the main window." : "Off: \(quickLabel) does not list app menus.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Context") {
                TextField("Context search keyword", text: $contextKeyword)
                Text("Start a search with “\(contextKeyword.isEmpty ? "recall" : contextKeyword)” to search by description, for example “\(contextKeyword.isEmpty ? "recall" : contextKeyword) the diagram from my Zoom call”. Without it, search works as usual.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Remember what I was doing", isOn: $remember)
                Text(remember ? "On: recording the app and window in front, so “\(contextKeyword.isEmpty ? "recall" : contextKeyword)” can find a screenshot from your Zoom call. Stays on this Mac for 90 days. Window titles need the Accessibility permission above." : "Off: nothing is recorded, so “\(contextKeyword.isEmpty ? "recall" : contextKeyword)” cannot use calls or open windows.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Delete Recorded Activity") { Activity.shared.forget() }
                Text("Open browser tabs appear in the quick search bar (\(quickLabel)). macOS asks once per browser.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Command bar") {
                Toggle("Run terminal commands", isOn: $terminalInBar)
                TextField("Start key", text: $terminalKey)
                Text(!terminalInBar ? "Off: the quick search bar does not run commands." : "Type \(terminalKey.trimmingCharacters(in: .whitespaces).isEmpty ? Shell.prefix : terminalKey.trimmingCharacters(in: .whitespaces)) before a command. Commands run with your full permissions and can change files or use the internet.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("License") {
                switch license.state {
                case .development:
                    Text("Development build. Licensing is switched off.")
                        .foregroundStyle(.secondary)
                case .unlocked(let email):
                    LabeledContent("Licensed to", value: email)
                    Button("Remove License") { license.deactivate() }
                case .trial(let days):
                    Text("Free trial: \(days) day\(days == 1 ? "" : "s") left.")
                    activation
                case .expired:
                    Text("Your free trial has ended.")
                    activation
                }
            }

            Section("Privacy") {
                Text("Origin indexes file names and searches contents on this Mac. It also reads the text in screenshots, on this Mac, and keeps it in Application Support. It connects to the internet only if you download the optional local model, from GitHub and Hugging Face.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private var activation: some View {
        Button("Buy Origin") { NSWorkspace.shared.open(Config.purchaseURL) }
        HStack {
            TextField("License key", text: $state.key)
            Button("Activate") { state.message = license.activate(state.key) ?? "" }
        }
        if !state.message.isEmpty {
            Text(state.message).font(.caption).foregroundStyle(.red)
        }
    }
}

/// Plain observable state. The newest SwiftUI SDK turns `@State` into a macro that needs full Xcode,
/// so this app avoids `@State` to build with just the Command Line Tools.
final class SettingsState: ObservableObject {
    @Published var trusted = AXIsProcessTrusted()
    @Published var tab = SettingsTab.general
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var key = ""
    @Published var message = ""
}

// MARK: - Library

private final class LibraryState: ObservableObject {
    @Published var folders = Indexer.folders
    @Published var files = 0
    @Published var bytes: Int64 = 0

    func refresh() {
        DispatchQueue.global(qos: .utility).async {
            let stats = Library.shared.stats()
            DispatchQueue.main.async { self.files = stats.files; self.bytes = stats.bytes }
        }
    }

    var wholeMac: Bool { folders.contains("/") }

    func setWholeMac(_ whole: Bool) {
        if whole {
            let alert = NSAlert()
            alert.messageText = "Read every file on this Mac?"
            alert.informativeText = "The first pass can take many hours, and the index can grow to several GB. Text from hidden settings files, which may include passwords or API keys, is stored in the index on this Mac without encryption."
            alert.addButton(withTitle: "Read Everything")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let drives = folders.filter { $0.hasPrefix("/Volumes/") }
        let home = NSHomeDirectory()
        set((whole ? ["/"] : ["Desktop", "Documents", "Downloads", "Pictures", "Movies"].map { home + "/" + $0 }) + drives)
        NameIndex.shared.refresh(force: true)
    }

    var wholeHome: Bool { folders.contains(NSHomeDirectory()) }

    /// Drives and folders outside home stay as they are.
    func setWholeHome(_ whole: Bool) {
        let home = NSHomeDirectory()
        let outside = folders.filter { $0 != home && !$0.hasPrefix(home + "/") }
        let inside = whole ? [home] : ["Desktop", "Documents", "Downloads", "Pictures", "Movies"].map { home + "/" + $0 }
        set(inside + outside)
    }

    func set(_ new: [String]) {
        folders = new
        Indexer.folders = new
        Indexer.shared.restart()
    }
}

private struct LibrarySettings: View {
    @StateObject private var state = LibraryState()
    @ObservedObject private var indexer = Indexer.shared
    @AppStorage("libraryOn") private var on = true
    @AppStorage("librarySee") private var see = true
    @AppStorage("librarySight") private var sight = true
    @AppStorage("mediaSearch") private var listen = false
    @AppStorage("excludedFolders") private var excluded = ""

    private func setExcluded(_ paths: [String]) {
        excluded = paths.joined(separator: "\n")
        Indexer.shared.restart()
        AppController.shared.index.rescan(force: true)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Search by contents and meaning", isOn: $on)
                    .onChange(of: on) { _ in Indexer.shared.restart() }
                Toggle("Read scans, photos and video frames", isOn: $see)
                    .onChange(of: see) { _ in Indexer.shared.restart() }
                Toggle("Find pictures by what’s in them (on-device AI)", isOn: $sight)
                    .onChange(of: sight) { _ in Indexer.shared.restart() }
                    .disabled(!see || !Sight.bundled)
                Toggle("Transcribe speech in audio and video", isOn: $listen)
                    .onChange(of: listen) { wanted in
                        if wanted {
                            SFSpeechRecognizer.requestAuthorization { _ in DispatchQueue.main.async { Indexer.shared.restart() } }
                        } else {
                            Indexer.shared.restart()
                        }
                    }
                Text("Everything runs on this Mac. These features download and upload nothing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Folders") {
                Toggle("Search inside my whole home folder", isOn: Binding(get: { state.wholeHome },
                                                                           set: { state.setWholeHome($0) }))
                    .disabled(state.wholeMac)
                Toggle("Search inside every readable file on this Mac", isOn: Binding(get: { state.wholeMac },
                                                                                     set: { state.setWholeMac($0) }))
                Text("The whole Mac includes system, app and hidden files. Keys, keychains, the Trash and temporary files are left out.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("With only the home folder, Library, hidden folders, node_modules and build folders are still skipped. If files are missing, give Origin Full Disk Access.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Full Disk Access…") { FullDiskAccess.openSettings() }
                ForEach(state.folders, id: \.self) { path in
                    HStack {
                        Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Remove") { state.set(state.folders.filter { $0 != path }) }
                    }
                }
                Button("Add a Folder or Drive…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = true
                    guard panel.runModal() == .OK else { return }
                    state.set(Array(Set(state.folders + panel.urls.map(\.path))).sorted())
                }
            }
            Section("Excluded files and folders") {
                ForEach(excluded.split(separator: "\n").map(String.init), id: \.self) { path in
                    HStack {
                        Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Remove") { setExcluded(SourceIndex.excluded.filter { $0 != path }) }
                    }
                }
                Button("Exclude Files or Folders…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = true
                    panel.allowsMultipleSelection = true
                    panel.showsHiddenFiles = true
                    guard panel.runModal() == .OK else { return }
                    setExcluded(Array(Set(SourceIndex.excluded + panel.urls.map(\.path))).sorted())
                }
                Text("These are left out of the index and hidden from results. Nothing on disk changes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Storage") {
                LabeledContent("Index location") {
                    Text((Library.indexPath as NSString).abbreviatingWithTildeInPath)
                        .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Library.indexPath)])
                }
                LabeledContent("Files indexed", value: state.files.formatted())
                LabeledContent("Index size", value: ByteCountFormatter.string(fromByteCount: state.bytes, countStyle: .file))
                if indexer.held {
                    Text("Indexing is paused. New and changed files aren't read until you resume.").foregroundStyle(.secondary)
                } else if let paused = indexer.paused {
                    Text(paused).foregroundStyle(.secondary)
                } else if indexer.running {
                    ProgressView(value: Double(indexer.done), total: Double(max(indexer.total, 1))) {
                        Text("\(indexer.done) of \(indexer.total)  \(indexer.current)").font(.caption).lineLimit(1).truncationMode(.middle)
                    }
                }
                if let result = indexer.checked, !indexer.running {
                    Text(result).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(indexer.held ? "Resume Indexing" : "Pause Indexing") { indexer.setPaused(!indexer.held) }
                        .disabled(!on)
                    Button("Check for New Files") {
                        indexer.checkForNew()
                        NameIndex.shared.refresh(force: true)
                    }
                    .disabled(!on || indexer.running || indexer.held)
                }
                HStack {
                    Button("Rebuild Index") { Indexer.shared.rebuild() }
                    Button("Delete Index and Turn Off") {
                        on = false
                        Indexer.shared.stop()
                        DispatchQueue.global().async {
                            Library.shared.erase()
                            state.refresh()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear { state.refresh() }
        .onChange(of: indexer.done) { done in if done % 25 == 0 { state.refresh() } }
        .onChange(of: indexer.running) { _ in state.refresh() }
    }
}

// MARK: - Help

enum HelpWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let new = NSWindow(contentViewController: NSHostingController(rootView: HelpView().themedWindow()))
            new.title = "Origin Help"
            new.styleMask = [.titled, .closable, .resizable]
            new.isReleasedWhenClosed = false
            new.setContentSize(NSSize(width: 520, height: 600))
            new.center()
            window = new
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section("Find a file", [
                    "Type part of a name, website or sender.",
                    "Add a date or size: “screenshot on 12 July”, “pdfs from last week”, “files larger than 100mb”.",
                    "Describe it, starting with “\(Recall.keyword)”: “\(Recall.keyword) the python script about the 33M model”.",
                ])
                section("Can’t find a file?", [
                    "Use fewer words, and set the filters to All and Any time.",
                    "Turn on Full Disk Access so Origin can see every folder.",
                    "Check that its folder isn’t excluded in Settings.",
                    "New screenshots take a moment before the text in them is searchable.",
                ])
                section("Calls, menus and tabs", [
                    "Calls: turn on “Remember what I was doing” in Settings. Only calls after that are known.",
                    "Menus: press \(Shortcut.quick.label) in any app. This needs Accessibility access.",
                    "Browser tabs: press \(Shortcut.quick.label) and type part of the title. Allow Origin to control the browser when macOS asks.",
                ])
                section("Keyboard", [
                    "\(Shortcut.open.label)  open Origin     \(Shortcut.quick.label)  quick search",
                    "↑ ↓  choose a file     Space or ⌘Y  preview",
                    "⌘↓  open     ⌘R  show in Finder     ⌘D  add to Shelf",
                    "⌘C  copy file     ⌥⌘C  copy path",
                    "⌘⌫  move to Trash (when the search box is empty)",
                    "⌘1  sources     ⌘2  preview pane     Esc  clear, then close",
                    "⌘↩  open at the matching page, second or line     ⇧⌘L  Private Vault",
                ])
                section("Ask your files", [
                    "Download the local model in Settings > Answers, then ask from the sparkles button or the menu bar.",
                    "It answers from what Library has indexed and lists the files it read.",
                ])
                section("Inside files", [
                    "Describe what is in a page, photo, recording or video, not only its name.",
                    "A result marked ≈ matched by meaning rather than by your exact words.",
                    "Choose folders in Settings > Library. Turn on speech there to search what was said.",
                ])
                HStack {
                    Button("Full Disk Access…") { FullDiskAccess.openSettings() }
                    Button("Accessibility…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                    Button("Origin Settings…") { AppController.shared.showSettings() }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 420, minHeight: 360)
    }

    private func section(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(lines, id: \.self) { line in
                Text(line).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
