import AppKit
import Quartz
import QuickLookThumbnailing
import SwiftUI
import QuickLook
import Combine
import CryptoKit
import Vision
import UniformTypeIdentifiers

struct SearchView: View {
    @ObservedObject var model: SearchModel
    @ObservedObject var index: SourceIndex
    @AppStorage("theme") private var theme = "system"
    @AppStorage("accent") private var accent = "theme"
    @AppStorage("accentHex") private var accentHex = "3B82F6"
    @AppStorage("bgHex") private var bgHex = ""

    var body: some View {
        MainLayout(model: model, index: index)
        // Rebuilt when the colours change.
        .id(theme + accent + accentHex + bgHex)
        .tint(Theme.accent)
        .onAppear { Theme.apply() }
        .onChange(of: theme) { _ in Theme.apply() }
        .onChange(of: bgHex) { _ in Theme.apply() }
        .frame(minWidth: 660, maxWidth: .infinity, minHeight: 440, maxHeight: .infinity)
        .background(VibrancyView())
        .ignoresSafeArea()
    }
}

// Not called "Glass": macOS 26 has a SwiftUI type with that name.
private struct VibrancyView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

// MARK: - Theme

enum Theme {
    struct Look {
        let id, name: String
        /// nil follows macOS.
        var dark: Bool? = nil
        var canvas = (light: 0xF2F2F4, dark: 0x1C1C21)
        var card = (light: 0xFFFFFF, dark: 0x26262C)
        /// The theme's own colour, in light and in dark appearance.
        let accent: (light: String, dark: String)
        /// Two more colours from the palette, shown in the theme's preview.
        let more: (String, String)
        /// True when the theme brings its own backgrounds.
        var tinted: Bool { canvas.light != 0xF2F2F4 || canvas.dark != 0x1C1C21 }
    }

    /// System follows macOS. The rest use the palettes of well-known editor themes.
    static let all: [Look] = [
        Look(id: "system", name: "System", accent: ("007AFF", "0A84FF"), more: ("AF52DE", "34C759")),
        Look(id: "latte", name: "Catppuccin Latte", dark: false, canvas: (0xE6E9EF, 0), card: (0xEFF1F5, 0),
             accent: ("8839EF", "8839EF"), more: ("EA76CB", "40A02B")),
        Look(id: "mocha", name: "Catppuccin Mocha", dark: true, canvas: (0, 0x181825), card: (0, 0x1E1E2E),
             accent: ("CBA6F7", "CBA6F7"), more: ("F38BA8", "A6E3A1")),
        Look(id: "tokyonight", name: "Tokyo Night", dark: true, canvas: (0, 0x16161E), card: (0, 0x1A1B26),
             accent: ("7AA2F7", "7AA2F7"), more: ("BB9AF7", "9ECE6A")),
        Look(id: "dracula", name: "Dracula", dark: true, canvas: (0, 0x21222C), card: (0, 0x282A36),
             accent: ("FF79C6", "FF79C6"), more: ("BD93F9", "50FA7B")),
        Look(id: "nord", name: "Nord", dark: true, canvas: (0, 0x2E3440), card: (0, 0x3B4252),
             accent: ("88C0D0", "88C0D0"), more: ("81A1C1", "A3BE8C")),
        Look(id: "gruvbox", name: "Gruvbox", dark: true, canvas: (0, 0x1D2021), card: (0, 0x282828),
             accent: ("FABD2F", "FABD2F"), more: ("FB4934", "B8BB26")),
        Look(id: "onedark", name: "One Dark", dark: true, canvas: (0, 0x21252B), card: (0, 0x282C34),
             accent: ("E06C75", "E06C75"), more: ("61AFEF", "98C379")),
        Look(id: "rosepine", name: "Rosé Pine", dark: true, canvas: (0, 0x191724), card: (0, 0x1F1D2E),
             accent: ("EBBCBA", "EBBCBA"), more: ("C4A7E7", "9CCFD8")),
        Look(id: "everforest", name: "Everforest", dark: true, canvas: (0, 0x232A2E), card: (0, 0x2D353B),
             accent: ("A7C080", "A7C080"), more: ("DBBC7F", "E67E80")),
        Look(id: "solarized", name: "Solarized Light", dark: false, canvas: (0xEEE8D5, 0), card: (0xFDF6E3, 0),
             accent: ("2AA198", "2AA198"), more: ("268BD2", "B58900")),
        Look(id: "github", name: "GitHub Light", dark: false, canvas: (0xF6F8FA, 0), card: (0xFFFFFF, 0),
             accent: ("0969DA", "0969DA"), more: ("8250DF", "1A7F37")),
    ]

    static var current: Look {
        let id = UserDefaults.standard.string(forKey: "theme") ?? "system"
        var look = all.first { $0.id == id } ?? all[0]
        // A background picked by hand replaces the theme's. Its brightness decides light or dark text.
        if let value = UserDefaults.standard.string(forKey: "bgHex"), !value.isEmpty, let v = Int(value.replacingOccurrences(of: "#", with: ""), radix: 16) {
            let parts = [v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF]
            let dark = luminance(NSColor(srgbRed: CGFloat(parts[0]) / 255, green: CGFloat(parts[1]) / 255, blue: CGFloat(parts[2]) / 255, alpha: 1)) < 0.18
            // Panels sit a little lighter than the background.
            let lift = dark ? 0.06 : 0.5
            let card = parts.reduce(0) { $0 << 8 | ($1 + Int(Double(255 - $1) * lift)) }
            look.dark = dark
            look.canvas = (v, v)
            look.card = (card, card)
        }
        return look
    }

    /// A theme's colour, for drawing its button.
    static func color(of look: Look) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let dark = look.dark ?? (appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
            return NSColor(hex(dark ? look.accent.dark : look.accent.light))
        })
    }

    /// The swatches. "theme" is the current theme's own colour.
    static var accents: [(String, Color)] {
        [("theme", color(of: current)), ("origin", hex("FF7441")), ("indigo", hex("5E6AD2")), ("blue", hex("2F7CF6")),
         ("purple", hex("8B5CF6")), ("pink", hex("DB4C8B")), ("red", hex("D9534F")), ("orange", hex("D9730D")),
         ("green", hex("2E9B62")), ("mint", hex("14918A")), ("graphite", hex("6E7079")),
         ("system", Color(nsColor: .controlAccentColor))]
    }

    static var canvas: Color { return dynamic(light: current.canvas.light, dark: current.canvas.dark) }
    static var card: Color { return dynamic(light: current.card.light, dark: current.card.dark) }

    private static func hex(_ value: String) -> Color { Color(hex: value) ?? .blue }

    private static func dynamic(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: NSColor.Name("surface-\(light)-\(dark)")) { look in
            let v = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255,
                           blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        })
    }

    private static func chosenAccent(dark: Bool) -> NSColor {
        let name = UserDefaults.standard.string(forKey: "accent") ?? "theme"
        if name == "custom", let value = UserDefaults.standard.string(forKey: "accentHex"), let color = Color(hex: value) {
            return NSColor(color)
        }
        if name != "theme", let match = accents.first(where: { $0.0 == name }) { return NSColor(match.1) }
        return NSColor(hex(dark ? current.accent.dark : current.accent.light))
    }

    private static func luminance(_ color: NSColor) -> CGFloat {
        guard let c = color.usingColorSpace(.sRGB) else { return 0.2 }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : CGFloat(pow(Double((v + 0.055) / 1.055), 2.4)) }
        return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
    }

    /// The chosen accent, lightened or darkened until it stands out from the card behind it.
    private static func readableAccent(_ look: NSAppearance) -> NSColor {
        let dark = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let v = dark ? current.card.dark : current.card.light
        let back = luminance(NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255,
                                     blue: CGFloat(v & 0xFF) / 255, alpha: 1))
        let base = chosenAccent(dark: dark).usingColorSpace(.sRGB) ?? .systemBlue
        var color = base
        for step in 1...20 {
            let l = luminance(color)
            if (max(l, back) + 0.05) / (min(l, back) + 0.05) >= 3 { break }
            color = base.blended(withFraction: CGFloat(step) * 0.05, of: dark ? .white : .black) ?? base
        }
        return color
    }

    /// Changes with every theme and accent, so SwiftUI never mistakes a new colour for the old one.
    private static var stamp: String {
        let defaults = UserDefaults.standard
        return ["theme", "accent", "accentHex", "bgHex"].map { defaults.string(forKey: $0) ?? "" }.joined(separator: "-")
    }

    static var accent: Color { Color(nsColor: NSColor(name: NSColor.Name("accent-" + stamp)) { readableAccent($0) }) }

    /// The current colours as plain values. They change the moment the theme does.
    static func resolved(dark: Bool) -> (canvas: Color, card: Color, accent: Color, onAccent: Color) {
        func plain(_ v: Int) -> Color { hex(String(format: "%06X", v)) }
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSApp.effectiveAppearance
        let accent = readableAccent(appearance)
        return (plain(dark ? current.canvas.dark : current.canvas.light),
                plain(dark ? current.card.dark : current.card.light),
                Color(nsColor: accent),
                1.05 / (luminance(accent) + 0.05) >= 3 ? .white : .black)
    }

    /// Text and symbols drawn on top of the accent: white where it reads, otherwise black.
    static var onAccent: Color {
        Color(nsColor: NSColor(name: nil) { look in
            1.05 / (luminance(readableAccent(look)) + 0.05) >= 3 ? .white : .black
        })
    }

    static func apply() {
        NSApp.appearance = current.dark.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) }
    }

    /// A different theme brings its own colour. A colour you pick afterwards stays until you change theme again.
    static func choose(_ look: Look) {
        let defaults = UserDefaults.standard
        if look.id != current.id { defaults.set("theme", forKey: "accent") }
        defaults.removeObject(forKey: "bgHex")  // Choosing a theme brings its own background.
        defaults.set(look.id, forKey: "theme")
        apply()
    }

    /// Earlier versions saved an accent by themselves, which would hide the theme colours. Forget those once.
    static func migrate() {
        let defaults = UserDefaults.standard
        // Themes that were replaced move to the closest new one.
        let renamed = ["light": "github", "dark": "onedark", "midnight": "tokyonight", "forest": "everforest",
                       "dusk": "rosepine", "paper": "solarized", "sky": "latte"]
        if let old = defaults.string(forKey: "theme"), let new = renamed[old] { defaults.set(new, forKey: "theme") }
        guard !defaults.bool(forKey: "themeAccents") else { return }
        defaults.set(true, forKey: "themeAccents")
        let accent = defaults.string(forKey: "accent")
        let oldThemeColors = ["7C83FF", "5E81AC", "3A9D6E", "C0589B", "8A5A2B", "1D6FC4"]
        if accent == "indigo" || accent == "origin"
            || (accent == "custom" && oldThemeColors.contains(defaults.string(forKey: "accentHex") ?? "")) {
            defaults.removeObject(forKey: "accent")
        }
    }
}

/// A small picture of a theme: its background, its panel and three of its colours.
struct ThemePreview: View {
    let look: Theme.Look
    let selected: Bool
    let ring: Color

    private func rgb(_ value: Int) -> Color { Color(hex: String(format: "%06X", value)) ?? .gray }
    private var back: AnyShapeStyle {
        if let dark = look.dark { return AnyShapeStyle(rgb(dark ? look.canvas.dark : look.canvas.light)) }
        // System: half light, half dark.
        return AnyShapeStyle(LinearGradient(stops: [.init(color: rgb(look.canvas.light), location: 0.5),
                                                    .init(color: rgb(look.canvas.dark), location: 0.5)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                ForEach([look.dark == true ? look.accent.dark : look.accent.light, look.more.0, look.more.1], id: \.self) { value in
                    Circle().fill(Color(hex: value) ?? .gray).frame(width: 10, height: 10)
                }
            }
            .frame(width: 62, height: 24)
            .background(rgb(look.dark == false ? look.card.light : look.card.dark),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(back, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(selected ? ring : Color.primary.opacity(0.15), lineWidth: selected ? 2 : 1))
            Text(look.name)
                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
        }
        .contentShape(Rectangle())
    }
}

extension Color {
    init?(hex: String) {
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 255) / 255,
                  green: Double((value >> 8) & 255) / 255,
                  blue: Double(value & 255) / 255)
    }

    var hex: String {
        guard let color = NSColor(self).usingColorSpace(.sRGB) else { return "3B82F6" }
        return String(format: "%02X%02X%02X",
                      Int((color.redComponent * 255).rounded()),
                      Int((color.greenComponent * 255).rounded()),
                      Int((color.blueComponent * 255).rounded()))
    }
}

// MARK: - Layout

/// Every animation goes through here, so the Animations setting and Reduce Motion switch them all off.
enum Motion {
    static var on: Bool {
        (UserDefaults.standard.object(forKey: "animations") as? Bool ?? true)
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    static var panel: Animation? { on ? .spring(response: 0.24, dampingFraction: 0.9) : nil }
    static var select: Animation? { on ? .spring(response: 0.18, dampingFraction: 0.9) : nil }
    static var fade: Animation? { on ? .easeOut(duration: 0.12) : nil }
}

private final class Hover: ObservableObject {
    @Published var on = false
}

private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Pressable(configuration: configuration)
    }

    private struct Pressable: View {
        let configuration: Configuration
        @StateObject private var hover = Hover()

        var body: some View {
            configuration.label
                .background(Color.primary.opacity(hover.on ? 0.07 : 0), in: Capsule())
                .scaleEffect(configuration.isPressed && Motion.on ? 0.96 : 1)
                .opacity(configuration.isPressed ? 0.7 : 1)
                .animation(Motion.select, value: configuration.isPressed)
                .animation(Motion.fade, value: hover.on)
                .onHover { hover.on = $0 }
        }
    }
}

struct Secondary: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .padding(.horizontal, 12).frame(height: 26)
            .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

/// The filled button, with a label that stays readable on any accent.
struct Prominent: ButtonStyle {
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, size == .large ? 18 : 12)
            .frame(height: size == .large ? 32 : size == .small ? 20 : 26)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: - Other windows

/// Gives a tool window the theme's background, title bar, buttons and checkboxes.
private struct Themed: ViewModifier {
    @AppStorage("theme") private var theme = "system"
    @AppStorage("accent") private var accent = "theme"
    @AppStorage("accentHex") private var accentHex = "3B82F6"
    @AppStorage("bgHex") private var bgHex = ""

    func body(content: Content) -> some View {
        content
            .buttonStyle(Secondary())
            .toggleStyle(ThemedCheck())
            .tint(Theme.accent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
            .background(WindowPaint(color: NSColor(Theme.canvas)))
            // Rebuilt when the colours change.
            .id(theme + accent + accentHex + bgHex)
    }
}

private struct WindowPaint: NSViewRepresentable {
    let color: NSColor

    final class Probe: NSView {
        var color = NSColor.windowBackgroundColor
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); paint() }
        func paint() {
            window?.titlebarAppearsTransparent = true
            window?.backgroundColor = color
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.color = color; view.paint() }
}

private struct ThemedCheck: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15))
                    .foregroundStyle(configuration.isOn ? Theme.accent : Color.secondary)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "Ticked" : "Not ticked")
    }
}

extension View {
    func themedWindow() -> some View { modifier(Themed()) }

    /// A list or scrolling area on the theme's card.
    func themedCard() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: Metric.radius, style: .continuous))
    }
}

/// One spacing and one corner radius, so nested corners follow the window's.
enum Metric {
    static let gap: CGFloat = 8
    static let radius: CGFloat = 10
}

private struct MainLayout: View {
    @ObservedObject var model: SearchModel
    @ObservedObject var index: SourceIndex
    @AppStorage("showSidebar") private var showSidebar = true
    @AppStorage("showPreview") private var showPreview = true
    @AppStorage("sidebarWidth") private var sidebarWidth = 220.0
    @AppStorage("previewWidth") private var previewWidth = 320.0

    var body: some View {
        HStack(spacing: 0) {
            if showSidebar {
                Sidebar(model: model).frame(width: sidebarWidth)
                    .background(Theme.current.tinted ? Theme.canvas.opacity(0.8) : Color.clear)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            HStack(spacing: 0) {
                ResizeHandle(width: $sidebarWidth, shown: $showSidebar, range: 180...340, direction: 1)
                    .frame(width: Metric.gap)
                GeometryReader { geo in
                    // The list always keeps 300 points. A very narrow window drops the preview.
                    let room = Double(geo.size.width) - 300 - Double(Metric.gap)
                    let preview = showPreview && room >= 260
                    HStack(spacing: 0) {
                        VStack(spacing: Metric.gap) {
                            SearchBar(model: model)
                                // With the sidebar hidden, step aside for the window buttons instead of moving down.
                                .padding(.leading, showSidebar ? 0 : 72)
                            ResultsPane(model: model, index: index)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .modifier(Card())
                        }
                        ResizeHandle(width: $previewWidth, shown: $showPreview, range: 260...520, direction: -1, limit: max(room, 260))
                            .frame(width: Metric.gap)
                        if preview {
                            PreviewPane(model: model, index: index)
                                .frame(width: min(previewWidth, room))
                                .frame(maxHeight: .infinity)
                                .modifier(Card())
                                .padding(.trailing, Metric.gap)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .animation(Motion.panel, value: preview)
                    .clipped()
                }
                .padding(.vertical, Metric.gap)
            }
            .background(Theme.canvas)
        }
        // @AppStorage drops the withAnimation transaction, so the animation is tied to the value here.
        .animation(Motion.panel, value: showSidebar)
        .clipped()
    }
}

/// The draggable gap beside a sidebar. Drag to resize, drag to the edge to close, drag out to reopen.
/// AppKit, because a SwiftUI drag here would move the window instead.
private struct ResizeHandle: NSViewRepresentable {
    @Binding var width: Double
    @Binding var shown: Bool
    let range: ClosedRange<Double>
    let direction: Double
    var limit = Double.infinity

    final class Handle: NSView {
        var parent: ResizeHandle?
        private var startX: CGFloat = 0
        private var startWidth = 0.0

        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

        override func mouseDown(with event: NSEvent) {
            startX = event.locationInWindow.x
            startWidth = parent.map { $0.shown ? min($0.width, $0.limit) : 0 } ?? 0
        }

        override func mouseDragged(with event: NSEvent) {
            guard let parent else { return }
            let wanted = startWidth + Double(event.locationInWindow.x - startX) * parent.direction
            let open = wanted > parent.range.lowerBound - 80
            if parent.shown != open { parent.shown = open }
            if open { parent.width = max(min(wanted, parent.range.upperBound, parent.limit), parent.range.lowerBound) }
        }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { view.parent = self }
}

private struct SearchBar: View {
    @ObservedObject var model: SearchModel
    @FocusState private var focused: Bool
    @AppStorage("showSidebar") private var showSidebar = true
    @AppStorage("showPreview") private var showPreview = true
    @AppStorage("textScale") private var textScale = 1.0

    var body: some View {
        HStack(spacing: Metric.gap) {
            Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.accent)
            TextField("Search by name, website or sender", text: $model.query)
                .onChange(of: model.query) { text in
                    if !text.isEmpty && text.allSatisfy(\.isWhitespace) { model.query = "" }
                }
                .textFieldStyle(.plain)
                .font(.system(size: 17 * textScale))
                .focused($focused)
                .onSubmit { FileActions.open(model.selectedRecords) }
            if !model.query.isEmpty {
                icon("xmark.circle.fill", help: "Clear (Esc)") { model.query = "" }
                    .transition(.scale.combined(with: .opacity))
            }
            icon("sparkles", help: "Ask your files") { AskWindow.show(model.query) }
            icon("sidebar.left", help: "Show or hide sources (⌘1)") { showSidebar.toggle() }
                .keyboardShortcut("1")
            icon("sidebar.right", help: "Show or hide preview (⌘2)") { showPreview.toggle() }
                .keyboardShortcut("2")
            icon("gearshape", help: "Settings (⌘,)") { AppController.shared.showSettings() }
        }
        .animation(Motion.select, value: model.query.isEmpty)
        .padding(.leading, 16).padding(.trailing, Metric.gap)
        .frame(height: 48)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Metric.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Metric.radius, style: .continuous)
            .strokeBorder(focused ? Theme.accent.opacity(0.6) : Color.primary.opacity(0.08))
            .animation(Motion.fade, value: focused).allowsHitTesting(false))
        .overlay(alignment: .bottom) {
            // Full width and cut by the bar's own shape, so both ends melt into its corners.
            if model.scanning {
                SearchSweep().frame(maxHeight: .infinity, alignment: .bottom)
                    .clipShape(RoundedRectangle(cornerRadius: Metric.radius, style: .continuous))
                    .allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(Motion.fade, value: model.scanning)
        .onAppear { focused = true }
        .onReceive(NotificationCenter.default.publisher(for: .originFocusSearch)) { _ in focused = true }
    }

    private func icon(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(help)
    }
}

private struct Card: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: Metric.radius, style: .continuous))
    }
}

private struct Chip: View {
    let title: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).lineLimit(1)
                .padding(.horizontal, 10).frame(height: 28)
                .foregroundStyle(on ? Theme.onAccent : Color.primary)
                .background(on ? Theme.accent : Color.primary.opacity(0.07), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .animation(Motion.select, value: on)
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @ObservedObject var model: SearchModel
    @StateObject private var access = AccessStatus()
    @Namespace private var highlight
    private let radius: CGFloat = 8
    @AppStorage("allSources") private var allSources = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sources")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 8)
            ScrollView {
                LazyVStack(spacing: 1) {
                    row("Everywhere", nil, count: model.sites.reduce(0) { $0 + $1.count })
                    ForEach(model.sites.prefix(allSources ? model.sites.count : 40)) { row($0.site, $0.site, count: $0.count) }
                    if model.sites.count > 40 {
                        Button(allSources ? "Show fewer" : "Show all \(model.sites.count) sources") { allSources.toggle() }
                            .buttonStyle(.link).font(.caption).padding(6)
                    }
                }
                .animation(Motion.select, value: model.site)
                // Room for the scroll bar, so it never sits on the counts.
                .padding(.trailing, 14)
            }
            SavedList(model: model)
            if !access.granted {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Full Disk Access is off, so only some files can be found.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Allow Full Disk Access…") { FullDiskAccess.openSettings() }
                        .buttonStyle(Prominent()).controlSize(.small)
                    Button("Already on? Reopen Origin") { AccessStatus.relaunch() }
                        .buttonStyle(.link).font(.caption)
                }
                .padding(10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            }
            Divider().padding(.vertical, 4)
            footerButton("tray", "Shelf") { Shelf.shared.show() }
            footerButton("externaldrive", "Large Old Files…") {
                let cutoff = Date().addingTimeInterval(-90 * 86400)
                Review.show("Over 50 MB, added more than 90 days ago", AppController.shared.index.records
                    .filter { $0.size > 50_000_000 && $0.added < cutoff }.sorted { $0.size > $1.size }, checked: false)
            }
            footerButton("doc.on.doc", "Find Duplicates…") { VaultActions.showCleaner() }
            footerButton("gearshape", "Settings") { AppController.shared.showSettings() }
        }
        .padding(.horizontal, 10)
        .padding(.top, 50)
        .padding(.bottom, 10)
    }

    private func footerButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 20)
                Text(title)
                Spacer()
            }
            .padding(.horizontal, 6).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    private func symbol(_ site: String?) -> String {
        guard let site else { return "tray.full" }
        if site == "Screenshots" { return "camera.viewfinder" }
        if site == "Mail" || site.contains("@") { return "envelope" }
        if site.hasPrefix("~") || site.hasPrefix("/") { return "folder" }
        if site == "Other" { return "doc" }
        return "globe"
    }

    private func row(_ title: String, _ site: String?, count: Int) -> some View {
        let on = model.site == site
        return Button { model.site = site } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol(site)).foregroundStyle(Theme.accent).frame(width: 20)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.accent.opacity(0.22))
                        .matchedGeometryEffect(id: "source", in: highlight)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .contextMenu {
            if let site {
                Button("Always Move New Files to a Folder…") { AutoFile.choose(site) }
                if AutoFile.rules[site] != nil {
                    Button("Stop Auto-Filing") { AutoFile.rules[site] = nil }
                }
                Divider()
                Button("Copy All Into Folder…") { Bulk.gather(site) }
                Button("Move All to Trash…") { Bulk.trash(AppController.shared.index.records.filter { $0.source.site == site },
                                                         title: "everything from \(site)") }
            }
        }
    }
}

// MARK: - Results

/// The query's parsed forms, kept until the text changes. Parsing runs many regular expressions.
private final class QueryMemo {
    private var query: String?
    private var saved: (recall: Bool, applied: String?, suggested: String?, words: [String]) = (false, nil, nil, [])

    func read(_ text: String) -> (recall: Bool, applied: String?, suggested: String?, words: [String]) {
        if text != query {
            query = text
            saved = (Recall.parse(text) != nil, Plain.applied(text), Plain.translate(text),
                     Finder.tokens(Query.parse(text).text))
        }
        return saved
    }
}

private struct ResultsPane: View {
    @ObservedObject var model: SearchModel
    @ObservedObject var index: SourceIndex
    @AppStorage("density") private var density = "comfortable"
    @AppStorage("textScale") private var textScale = 1.0
    @AppStorage("showIcons") private var showIcons = true
    @AppStorage("showDetails") private var showDetails = true
    @AppStorage("showDates") private var showDates = true
    @AppStorage("gallery") private var gallery = false

    private var style: RowStyle {
        RowStyle(padding: density == "compact" ? 0 : density == "roomy" ? 9 : 4,
                 icon: density == "compact" ? 24 : density == "roomy" ? 46 : 36,
                 scale: textScale, icons: showIcons, details: showDetails, dates: showDates)
    }

    private static let memo = QueryMemo()
    private static let table = TableRef()

    var body: some View {
        let parsed = Self.memo.read(model.query)
        return VStack(spacing: 0) {
            filters
            // Always the same height, so applying or removing a filter never moves the list.
            status(parsed)
                .frame(height: 24)
                .padding(.horizontal, Metric.gap).padding(.bottom, 6)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            footer
        }
    }

    @ViewBuilder
    private func rowMenu(_ records: [FileRecord]) -> some View {
        if !records.isEmpty {
Group {
                        Button("Open") { FileActions.open(records) }
                        if records.count == 1 {
                            Button(model.moments[records[0].path].map { "Open at \($0.place) (⌘↩)" } ?? "Open in Viewer (⌘↩)") {
                                AppController.shared.openAtMatch(records[0], model: model)
                            }
                        }
                        Button("Show in Finder") { FileActions.reveal(records) }
                        Button(records.count == 1 ? "Copy File" : "Copy \(records.count) Files") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects(records.map { $0.url as NSURL })
                        }
                        Button("Quick Look (⌘Y)") { model.preview = records[0].url }
                        if records.count == 1 {
                            Menu("Open With") {
                                ForEach(NSWorkspace.shared.urlsForApplications(toOpen: records[0].url), id: \.self) { app in
                                    Button(app.deletingPathExtension().lastPathComponent) {
                                        NSWorkspace.shared.open([records[0].url], withApplicationAt: app, configuration: .init())
                                    }
                                }
                            }
                            Button("Rename…") { FileActions.rename(records[0]) }
                        }
                        Button("Move To…") { FileActions.move(records) }
                        Button("Move to Trash…") { Bulk.trash(records, title: records.count == 1 ? records[0].name : "\(records.count) files") }
}
Group {
                        Button("Add to Shelf (⌘D)") { Shelf.shared.add(records.map(\.url)) }
                        if records.count == 1, ["png", "jpg", "jpeg", "heic", "tiff"].contains(records[0].ext.lowercased()) {
                            Button("Copy Text in Image") { TextGrab.copy(records[0].url) }
                            Button("Copy Table in Image") { TextGrab.copyTable(records[0].url) }
                        }
                        if records.count == 1, let record = records.first {
                            Divider()
                            if record.source.openableURL != nil {
                                Button("Open Source Page") { FileActions.openSource(record) }
                            }
                            Button("Copy Source Link") { FileActions.copySource(record) }
                            Button("Copy File Path") { FileActions.copyPath(record) }
                        }
                        Divider()
                        Button("Lock in Private Vault…") { VaultActions.lock(records.map(\.url)) }
                        Button("Remove Origin…") { FileActions.confirmAndRemoveOrigin(records) }
}
        }
    }

    private func title(_ kind: Category) -> String {
        kind == .media ? "Media" : kind == .archives ? "Archives" : kind.rawValue
    }

    /// One line saying what is being shown, in words, from everything typed or set.
    private func status(_ parsed: (recall: Bool, applied: String?, suggested: String?, words: [String])) -> some View {
        let manual = model.manual.sorted().map { "." + $0 }.joined(separator: ", ")
        let auto = !parsed.recall && manual.isEmpty && !model.literal ? parsed.applied : nil
        var parts: [String] = []
        if model.nearMiss { parts.append("No exact path. Closest files") }
        if let note = model.recallNote {
            parts.append(note.replacingOccurrences(of: "\n", with: " · "))
        } else if auto == nil {
            let typed = model.query.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty { parts.append("“\(typed)”") }
        }
        if model.category != .all { parts.append(title(model.category)) }
        if model.range != .any { parts.append(model.range.rawValue) }
        if model.minSize > 0 { parts.append("over " + ByteCountFormatter.string(fromByteCount: model.minSize, countStyle: .file)) }
        if let site = model.site { parts.append("from " + site) }
        let text = parts.isEmpty ? (manual.isEmpty && auto == nil ? "Showing everything" : "") : parts.joined(separator: " · ")
        return HStack(spacing: 8) {
            if !manual.isEmpty {
                removable("Only " + manual) { model.manual = [] }
            } else if let auto {
                removable(Self.plain(auto)) { model.literal = true }
            }
            Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(text)
            Spacer(minLength: 0)
            // A screenshot has no website recorded, but it may name one.
            if let site = model.site, let name = siteName(site) {
                Button("Also files mentioning “\(name)”") { model.site = nil; model.query = name }
                    .buttonStyle(.link).font(.caption).lineLimit(1)
                    .help("Searches all your files, including screenshots, for this name")
            }
            if !parsed.recall, manual.isEmpty, auto == nil, let filter = parsed.suggested {
                Button("Use This Filter") { model.query = filter }.buttonStyle(Prominent()).controlSize(.small)
                    .help(Self.plain(filter))
            }
        }
    }

    /// "ext:pdf modified:<7d" as a person would say it.
    private static func plain(_ filter: String) -> String {
        filter.split(separator: " ").map { part -> String in
            let pieces = part.split(separator: ":", maxSplits: 1).map(String.init)
            guard pieces.count == 2 else { return "“" + part.replacingOccurrences(of: "\"", with: "") + "”" }
            let value = pieces[1].replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "")
            switch pieces[0] {
            case "ext": return value.split(separator: ",").map { "." + $0 }.joined(separator: ", ") + " files"
            case "is": return value + "s"
            case "modified": return (pieces[1].hasPrefix(">") ? "changed over " : "changed within ") + value + (pieces[1].hasPrefix(">") ? " ago" : "")
            case "size": return (pieces[1].hasPrefix("<") ? "under " : "over ") + value.uppercased()
            case "on": return "dated " + value
            case "during": return "during " + value.capitalized
            default: return String(part)
            }
        }.joined(separator: " · ")
    }

    private func removable(_ text: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(text).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.tail).help(text)
            Button(action: remove) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).help("Remove this filter").accessibilityLabel("Remove this filter")
        }
        .foregroundStyle(Theme.onAccent)
        .padding(.horizontal, 10).frame(height: 22)
        .background(Theme.accent, in: Capsule())
    }

    @StateObject private var types = TypePickerState()

    private var filters: some View {
        HStack(spacing: 6) {
            // Chips when all of them fit, otherwise one menu. A chip is never cut in half.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    ForEach(Category.allCases) { kind in
                        Chip(title: title(kind), on: model.category == kind) { model.category = kind }
                    }
                }
                .fixedSize()
                Picker("Kind", selection: $model.category) {
                    ForEach(Category.allCases) { Text(title($0)).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Chip(title: model.manual.isEmpty ? "Types…" : "Types (\(model.manual.count))", on: !model.manual.isEmpty) { types.open.toggle() }
                .frame(width: 92)
                .popover(isPresented: $types.open, arrowEdge: .bottom) { TypePicker(model: model, index: index, state: types) }
            Picker("When", selection: $model.range) {
                ForEach(TimeRange.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
            Button { gallery.toggle() } label: { Image(systemName: gallery ? "list.bullet" : "square.grid.2x2") }
                .buttonStyle(.borderless)
                .help(gallery ? "Show as a list" : "Show as a gallery")
                .accessibilityLabel(gallery ? "Show as a list" : "Show as a gallery")
            Menu {
                Picker("Sort By", selection: $model.sort) {
                    ForEach(ResultSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Size", selection: $model.minSize) {
                    Text("Any Size").tag(Int64(0))
                    Text("Over 10 MB").tag(Int64(10_000_000))
                    Text("Over 100 MB").tag(Int64(100_000_000))
                    Text("Over 1 GB").tag(Int64(1_000_000_000))
                }
                .pickerStyle(.inline)
                Divider()
                Toggle("Search Inside Files (slower)", isOn: $model.inside)
            } label: {
                // Filled while a size filter is on, so it is never hidden.
                Image(systemName: model.minSize > 0 ? "line.3.horizontal.decrease.circle.fill" : "slider.horizontal.3")
            }
            .menuIndicator(.hidden).fixedSize()
            .help("Sort and search options")
            .accessibilityLabel("Sort and search options")
        }
        .padding(.horizontal, Metric.gap)
        .frame(height: 28 + 2 * Metric.gap)
    }

    @ObservedObject var indexing = IndexStatus.shared
    @ObservedObject var indexer = Indexer.shared
    @AppStorage("libraryOn") var libraryOn = true

    private var footer: some View {
        HStack {
            Text(countLabel)
                .monospacedDigit()
            if model.scanning {
                Spinner(size: 11).transition(.opacity)
                if !model.results.isEmpty {
                    Button("Stop") { model.settle() }.buttonStyle(.link)
                        .help("Found it? Stop searching and keep this list")
                }
            }
            if indexing.building {
                if !model.scanning { Spinner(size: 11) }
                Text("Listing file names (results may be incomplete) \(indexing.current)").lineLimit(1).truncationMode(.middle)
            } else if indexer.running, !indexer.held, !indexer.current.isEmpty {
                if !model.scanning { Spinner(size: 11) }
                Text("Reading \(indexer.current)").lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if !libraryOn {
                Button("Content search is off. Turn On") { indexer.turnOn() }.buttonStyle(.link).lineLimit(1)
            } else if indexer.held || indexer.running {
                Button(indexer.held ? "Resume Indexing" : "Pause Indexing") { indexer.setPaused(!indexer.held) }
                    .buttonStyle(.link).lineLimit(1)
                    .help(indexer.held ? "Indexing is paused" : "Stop reading files in the background for now")
            }
            if !model.results.isEmpty {
                Button("Export…") { FileActions.export(model.results) }
                    .buttonStyle(.link).help("Save the listed files and their sources as CSV")
            }
            key("↩", "Open")
            key("⌘R", "Reveal")
            key("↑↓", "Move")
        }
        .font(.caption).foregroundStyle(.secondary)
        .frame(height: 20)
        .animation(Motion.fade, value: model.scanning)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func key(_ cap: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(cap)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label)
        }
    }

    private var countLabel: String {
        let n = model.total
        if n == 0 { return model.scanning ? "Searching…" : "" }
        let number = n.formatted() + (model.capped ? "+" : "")
        // With nothing typed, the list is the files whose website or sender is recorded, not every file.
        if model.query.isEmpty && model.site == nil { return "\(number) files with a known source" }
        return n == 1 ? "1 result" : "\(number) results"
    }

    private func snippet(_ record: FileRecord, words: [String]) -> String? {
        if let line = model.snippets[record.id] { return line }
        guard let text = model.texts[record.id] else { return nil }
        for word in words {
            if let hit = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) {
                let from = text.index(hit.lowerBound, offsetBy: -25, limitedBy: text.startIndex) ?? text.startIndex
                return "…" + String(text[from...].prefix(80))
            }
        }
        return nil
    }

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                    ForEach(model.results) { record in cell(record).id(record.id) }
                }
                .padding(10)
            }
            .quickLookPreview($model.preview)
            // onChange, not onReceive: a @Published publisher sends its value again each time the view
            // resubscribes, which dragged the list back to the selection while you were scrolling.
            .onChange(of: model.selection) { ids in
                if ids.count == 1, let id = ids.first { DispatchQueue.main.async { proxy.scrollTo(id) } }
            }
        }
    }

    private func cell(_ record: FileRecord) -> some View {
        let on = model.selection.contains(record.id)
        return VStack(spacing: 4) {
            Thumbnail(record: record, size: 112).frame(width: 112, height: 112)
            Text(record.name).font(.caption).lineLimit(2).multilineTextAlignment(.center)
            if let match = model.moments[record.path] {
                Text(match.place).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 160, alignment: .top)
        .padding(6)
        .background(on ? Theme.accent.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onDrag { NotificationCenter.default.post(name: .originFound, object: nil); return NSItemProvider(object: record.url as NSURL) }
        // The double click is listed first, or the single click would swallow it.
        .onTapGesture(count: 2) { FileActions.open([record]) }
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) { model.selection.formSymmetricDifference([record.id]) }
            else { model.selection = [record.id] }
        }
        .contextMenu { rowMenu(on ? model.selectedRecords : [record]) }
    }

    @ViewBuilder
    private var content: some View {
        if index.records.isEmpty && model.results.isEmpty {
            if index.isGathering {
                VStack(spacing: 10) {
                    Spinner(size: 28)
                    Text("Looking through your Downloads, Desktop and Documents…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyNotice(
                    symbol: "tray",
                    title: "No files with a recorded source yet",
                    message: "Origin looks in Downloads, Desktop and Documents. If you clicked Don’t Allow when macOS asked, turn those folders on for Origin in System Settings > Privacy & Security > Files & Folders, then reopen Origin."
                )
            }
        } else if model.results.isEmpty && model.scanning {
            VStack(spacing: 10) {
                Spinner()
                Text("Searching…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.results.isEmpty {
            EmptyNotice(
                symbol: "magnifyingglass",
                title: "Nothing matches",
                message: "Try fewer words, or search for part of the website name, like “amazon” or “irs”."
            )
            .overlay(alignment: .bottom) {
                if model.site != nil || !model.manual.isEmpty || model.category != .all || model.range != .any || model.minSize > 0 {
                    Button("Clear filters") { model.site = nil; model.manual = []; model.category = .all; model.range = .any; model.minSize = 0 }
                        .buttonStyle(Secondary()).padding(.bottom, 16)
                }
            }
        } else if gallery {
            grid
        } else {
            let words = Self.memo.read(model.query).words
            ScrollViewReader { proxy in
                List(model.results, selection: $model.selection) { record in
                    ResultRow(record: record, snippet: snippet(record, words: words), words: words, style: style,
                              selected: model.selection.contains(record.id))
                        .equatable()
                        .tag(record.id)
                        .listRowBackground(RowHighlight(on: model.selection.contains(record.id), table: Self.table))
                        .listRowSeparator(.hidden)
                        .onDrag { NotificationCenter.default.post(name: .originFound, object: nil); return NSItemProvider(object: record.url as NSURL) }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                // A new table for new filters, so rows are never swapped under one that is being set up.
                .id("\(model.site ?? "")|\(model.category)|\(model.range)|\(model.sort)|\(model.minSize)")
                .contextMenu(forSelectionType: String.self) { ids in
                    rowMenu(model.results.filter { ids.contains($0.id) })
                } primaryAction: { ids in
                    FileActions.open(model.results.filter { ids.contains($0.id) })
                }
                .quickLookPreview($model.preview)
                .onChange(of: model.selection) { ids in
                    guard ids.count == 1, let id = ids.first else { return }
                    // This can run before the table has the new rows. Scrolling right then can
                    // ask for a row that does not exist, so wait a turn and check it is still there.
                    DispatchQueue.main.async {
                        guard let row = model.results.firstIndex(where: { $0.id == id }) else { return }
                        // Asking the table directly is far quicker than scrollTo on a long list.
                        if let view = Self.table.view, row < view.numberOfRows { view.scrollRowToVisible(row) }
                        else { proxy.scrollTo(id) }
                    }
                }
            }
        }
    }
}

private final class TableRef {
    weak var view: NSTableView?
}

/// The selected row in the chosen accent. The table's own highlight always uses the macOS colour, so it is off.
private struct RowHighlight: View {
    let on: Bool
    let table: TableRef

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(on ? Theme.accent : Color.clear)
            .padding(.horizontal, 10)
            .background(TableFinder(table: table))
    }
}

private struct TableFinder: NSViewRepresentable {
    let table: TableRef

    final class Probe: NSView {
        var table: TableRef?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); find() }
        func find() {
            var node = superview
            while let view = node, !(view is NSTableView) { node = view.superview }
            guard let found = node as? NSTableView else { return }
            table?.view = found
            if found.selectionHighlightStyle != .none { found.selectionHighlightStyle = .none }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.table = table
        view.find()
    }
}

private struct RowStyle: Equatable {
    let padding: CGFloat
    let icon: CGFloat
    let scale: Double
    let icons: Bool
    let details: Bool
    let dates: Bool
}

private struct ResultRow: View, Equatable {
    let record: FileRecord
    let snippet: String?
    let words: [String]
    let style: RowStyle
    let selected: Bool

    static func == (a: ResultRow, b: ResultRow) -> Bool {
        a.record == b.record && a.snippet == b.snippet && a.words == b.words && a.style == b.style && a.selected == b.selected
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    private func marked(_ text: String, _ bold: Font) -> AttributedString {
        var out = AttributedString(text)
        for word in words {
            if let range = out.range(of: word, options: .caseInsensitive) {
                if selected { out[range].underlineStyle = .single }
                else { out[range].foregroundColor = Theme.accent }
                out[range].font = bold
            }
        }
        return out
    }

    private var subtitle: String {
        record.source.site + "  ·  " + ByteCountFormatter.string(fromByteCount: record.size, countStyle: .file)
    }

    var body: some View {
        let nameSize = 13.5 * style.scale
        let detailSize = 11.5 * style.scale
        HStack(spacing: 12) {
            if style.icons {
                Thumbnail(record: record, size: style.icon).frame(width: style.icon, height: style.icon)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(marked(record.name, .system(size: nameSize, weight: .bold)))
                    .font(.system(size: nameSize, weight: .medium)).lineLimit(1).truncationMode(.middle)
                // A matching line from inside the file is always worth showing.
                if style.details || snippet != nil {
                    Text(marked(snippet ?? subtitle, .system(size: detailSize, weight: .bold)))
                        .font(.system(size: detailSize)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if style.dates && record.added != .distantPast {
                Text(Self.relative.localizedString(for: record.added, relativeTo: Date()))
                    .font(.system(size: detailSize)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .foregroundStyle(selected ? Theme.onAccent : Color.primary)
        .padding(.vertical, style.padding)
        .listRowSeparator(.hidden)
    }
}

// Not @State: that is a macro whose plugin the Command Line Tools may not include.
@MainActor
private final class ThumbnailLoader: ObservableObject {
    @Published var image: NSImage?

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    static func cached(_ path: String) -> NSImage? { cache.object(forKey: path as NSString) }

    private static let icons = NSCache<NSString, NSImage>()
    static func icon(_ ext: String) -> NSImage {
        if let hit = icons.object(forKey: ext as NSString) { return hit }
        let made = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        icons.setObject(made, forKey: ext as NSString)
        return made
    }

    func load(_ record: FileRecord) async {
        let key = record.path as NSString
        if let hit = Self.cache.object(forKey: key) { image = hit; return }
        image = nil
        let request = QLThumbnailGenerator.Request(fileAt: record.url, size: CGSize(width: 52, height: 40),
                                                   scale: 2, representationTypes: .thumbnail)
        if let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage {
            Self.cache.setObject(made, forKey: key)
            if !Task.isCancelled { image = made }
        }
    }
}

private struct Thumbnail: View {
    let record: FileRecord
    let size: CGFloat
    @StateObject private var loader = ThumbnailLoader()

    var body: some View {
        Group {
            if Category.images.matches(record.ext), let image = ThumbnailLoader.cached(record.path) ?? loader.image {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size / 4, style: .continuous))
            } else {
                Image(nsImage: record.source.searchText == "folder" ? NSWorkspace.shared.icon(for: .folder) : ThumbnailLoader.icon(record.ext))
                    .resizable().scaledToFit()
            }
        }
        .task(id: record.path) { if Category.images.matches(record.ext) { await loader.load(record) } }
    }
}

// MARK: - Preview

/// A still image of the file. A live QLPreviewView was swapped for a different file every time the
/// results changed, which is a known way to crash; an image has no such lifecycle.
@MainActor
private final class PreviewLoader: ObservableObject {
    @Published var image: NSImage?

    private var shown: URL?

    func load(_ url: URL) async {
        // The task restarts when the window reappears; don't blank a preview that is already right.
        if shown != url { image = nil }
        shown = url
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 300, height: 400),
                                                   scale: 2, representationTypes: .all)
        if let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage {
            if !Task.isCancelled { image = made }
        } else if !Task.isCancelled {
            image = NSWorkspace.shared.icon(forFile: url.path)
        }
    }
}

private struct PreviewImage: View {
    let url: URL
    @StateObject private var loader = PreviewLoader()

    var body: some View {
        Group {
            if let image = loader.image {
                Image(nsImage: image).resizable().scaledToFit().padding(8)
            } else {
                Spinner()
            }
        }
        .task(id: url) { await loader.load(url) }
    }
}

private final class Settled: ObservableObject { @Published var url: URL? }

private struct PreviewPane: View {
    @ObservedObject var model: SearchModel
    @ObservedObject var index: SourceIndex
    private let radius: CGFloat = 8
    @StateObject private var settled = Settled()

    var body: some View {
        let count = min(model.selectedRecords.count, 2)
        ZStack { state.transition(.opacity) }
            .animation(Motion.fade, value: count)
    }

    @ViewBuilder private var state: some View {
        let selected = model.selectedRecords
        if selected.count == 1, let record = selected.first {
            single(record)
        } else if selected.count > 1 {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "doc.on.doc").font(.system(size: 40, weight: .light)).foregroundStyle(.tertiary)
                Text("\(selected.count) files selected").font(.headline)
                HStack {
                    Button("Open") { FileActions.open(selected) }.buttonStyle(Prominent())
                    Button("Show in Finder") { FileActions.reveal(selected) }
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "eye").font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
                Text("Select a file to preview it").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func single(_ record: FileRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                // Only show a preview that belongs to the selected file; otherwise a placeholder.
                if let url = settled.url, url == record.url, record.size < 300_000_000 {
                    PreviewImage(url: url).transition(.opacity)
                } else {
                    Image(systemName: "doc").font(.system(size: 40, weight: .light)).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 100, maxHeight: 260)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .animation(Motion.fade, value: settled.url)
            .task(id: record.path) {
                try? await Task.sleep(nanoseconds: 80_000_000)
                if !Task.isCancelled { settled.url = record.url }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(record.name).font(.headline).lineLimit(2).truncationMode(.middle)
                Text(details(record)).font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("From").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(record.source.site).font(.callout.weight(.medium)).lineLimit(1)
                if let link = record.source.openableURL {
                    Text(link.absoluteString).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
            }

            if let match = model.moments[record.path] {
                VStack(alignment: .leading, spacing: 4) {
                    Text((match.semantic ? "Similar in meaning · " : "Match · ") + match.place)
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(match.text).font(.callout).lineLimit(5).textSelection(.enabled)
                    Button("Open at Match") { AppController.shared.openAtMatch(record, model: model) }.buttonStyle(Secondary())
                }
            }

            Related(record: record, all: index.records)

            Spacer(minLength: 0)

            HStack {
                Button("Open") { FileActions.open([record]) }.buttonStyle(Prominent())
                Button("Show in Finder") { FileActions.reveal([record]) }.buttonStyle(Secondary()).keyboardShortcut("r")
                Spacer(minLength: 0)
                Menu {
                    if record.source.openableURL != nil {
                        Button("Open Source Page") { FileActions.openSource(record) }
                        Button("Copy Source Link") { FileActions.copySource(record) }
                    }
                    Group {
                        Button("Open in Viewer") { AppController.shared.openAtMatch(record, model: model) }
                        Button("Lock in Private Vault…") { VaultActions.lock([record.url]) }
                        Button("Add to Shelf") { Shelf.shared.add([record.url]) }
                    }
                    Button("Copy File Path") { FileActions.copyPath(record) }
                    Button("Copy File") { FileActions.copyFiles([record]) }
                    Button("AirDrop…") { FileActions.airDrop([record]) }
                    Button("Compress") { FileActions.compress(record) }
                    Button("Move to Trash") { FileActions.trash([record]) }
                    Divider()
                    if record.source.kind != .screenshot && record.source.kind != .local {
                        Button("Remove Origin…") { FileActions.confirmAndRemoveOrigin([record]) }
                    }
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
        .padding(16)
    }

    private func details(_ record: FileRecord) -> String {
        var parts = [record.ext.isEmpty ? "File" : record.ext.uppercased(),
                     ByteCountFormatter.string(fromByteCount: record.size, countStyle: .file)]
        if record.added != .distantPast { parts.append(record.added.formatted(date: .abbreviated, time: .omitted)) }
        return parts.joined(separator: "  ·  ")
    }
}

private struct EmptyNotice: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Search animation and smooth caret

/// Drawn in SwiftUI. ProgressView wraps an AppKit spinner, which scale and move transitions can blow up and blur.
private struct Spinner: View {
    var size: CGFloat = 16

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { time in
            Circle().trim(from: 0, to: 0.72)
                .stroke(Color.secondary, style: StrokeStyle(lineWidth: max(1.5, size / 9), lineCap: .round))
                .rotationEffect(.degrees(time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.8) * 450))
        }
        .frame(width: size, height: size)
        .transaction { $0.animation = nil }
        .accessibilityLabel("Loading")
    }
}

private final class LateReveal: ObservableObject {
    @Published var on = false
}

/// A thin line that runs along the bottom of the search bar. Quick searches finish before it shows.
private struct SearchSweep: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("animations") private var animations = true
    @StateObject private var reveal = LateReveal()

    var body: some View {
        let still = reduceMotion || !animations
        return GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { time in
                let t = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
                let width = geo.size.width * (still ? 1 : 0.3)
                Rectangle()
                    .fill(LinearGradient(colors: [.clear, Theme.accent, .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: width)
                    .offset(x: still ? 0 : (geo.size.width + width) * t - width)
            }
            // The position comes from the clock. An animation from outside would make it lurch.
            .transaction { $0.animation = nil }
        }
        .frame(height: 2)
        .clipped()
        .opacity(reveal.on ? 1 : 0)
        .task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { reveal.on = true }
        }
        .allowsHitTesting(false)
        .accessibilityLabel("Searching")
    }
}

/// Hides the system caret and draws one that glides between positions. Off unless the setting is on.
final class SmoothCaret {
    static let shared = SmoothCaret()

    private final class CaretView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }  // never steal clicks from the text
    }

    private let caret: CaretView = {
        let view = CaretView(frame: .zero)
        view.wantsLayer = true
        view.layer?.cornerRadius = 1
        return view
    }()
    private weak var field: NSTextView?
    private var observers: [NSObjectProtocol] = []

    func start() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSTextView.didChangeSelectionNotification,
                                            object: nil, queue: .main) { [weak self] note in
            guard let view = note.object as? NSTextView, view.isFieldEditor else { return }
            view.selectedTextAttributes = [.backgroundColor: NSColor(Theme.accent).withAlphaComponent(0.35)]
            self?.schedule(view)
        })
        // Without these the drawn caret stays behind after you click away.
        observers.append(center.addObserver(forName: NSText.didEndEditingNotification,
                                            object: nil, queue: .main) { [weak self] note in
            if let view = note.object as? NSTextView, view === self?.field { self?.detach() }
        })
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification,
                                            object: nil, queue: .main) { [weak self] _ in self?.detach() })
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                            object: nil, queue: .main) { [weak self] note in
            if let window = note.object as? NSWindow, let view = window.firstResponder as? NSTextView, view.isFieldEditor {
                self?.schedule(view)
            }
        })
    }

    private func schedule(_ view: NSTextView) {
        // Wait a turn so the text has been laid out and the position is final.
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view else { return }
            self.move(in: view)
        }
    }

    private func move(in view: NSTextView) {
        guard UserDefaults.standard.bool(forKey: "smoothCaret"),
              let window = view.window, window.isKeyWindow, window.title == Config.appName,
              window.firstResponder === view else {
            detach()
            return
        }
        if field !== view { detach(); field = view }

        view.insertionPointColor = .clear
        Self.setSystemCaret(hidden: true, in: view)

        let range = view.selectedRange()
        let rect = caretRect(in: view, at: range.location)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let fresh = caret.superview !== view
        if fresh {
            caret.removeFromSuperview()
            caret.frame = rect
            view.addSubview(caret)
        }
        caret.layer?.backgroundColor = NSColor(Theme.accent).cgColor
        caret.isHidden = range.length > 0

        if fresh || reduceMotion {
            caret.frame = rect
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.09
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                caret.animator().frame = rect
            }
        }

        // Solid while typing, blinking after a short pause.
        guard let layer = caret.layer else { return }
        layer.removeAnimation(forKey: "blink")
        layer.opacity = 1
        guard !reduceMotion else { return }
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 1, 0, 0]
        blink.keyTimes = [0, 0.55, 0.55, 1]
        blink.calculationMode = .discrete
        blink.duration = 1.1
        blink.repeatCount = .infinity
        layer.add(blink, forKey: "blink")
    }

    /// Where the caret goes, in the text view's own coordinates (so scrolling can't leave it behind).
    private func caretRect(in view: NSTextView, at location: Int) -> NSRect {
        let probe = NSRange(location: location, length: 0)
        let screen = view.firstRect(forCharacterRange: probe, actualRange: nil)
        var rect = NSRect.zero
        if let window = view.window, screen.height > 1 {
            rect = view.convert(window.convertFromScreen(screen), from: nil)
        } else {
            // An empty field can report no rectangle at all.
            let font = view.font ?? NSFont.systemFont(ofSize: 13)
            let origin = view.textContainerOrigin
            rect = NSRect(x: origin.x + (view.textContainer?.lineFragmentPadding ?? 0), y: origin.y,
                          width: 0, height: ceil(font.ascender - font.descender + font.leading))
        }
        return NSRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height)
    }

    private func detach() {
        caret.layer?.removeAllAnimations()
        caret.removeFromSuperview()
        if let view = field {
            view.insertionPointColor = .controlTextColor
            Self.setSystemCaret(hidden: false, in: view)
        }
        field = nil
    }

    /// macOS 14 draws the system caret in its own view that `insertionPointColor` does not touch.
    private static func setSystemCaret(hidden: Bool, in view: NSView) {
        func walk(_ node: NSView, _ depth: Int) {
            if String(describing: type(of: node)).contains("InsertionIndicator") { node.isHidden = hidden }
            guard depth < 3 else { return }
            for child in node.subviews { walk(child, depth + 1) }
        }
        walk(view, 0)
        if let parent = view.superview { walk(parent, 1) }
    }
}

// MARK: - Terminal

/// Runs one shell command at a time and keeps its output. It is not a full terminal: programs that need a keyboard go to Terminal.
final class Shell: ObservableObject {
    static let shared = Shell()
    @Published var command = ""
    @Published var output = ""
    @Published var styled = AttributedString()
    private(set) var programs: [String] = []
    var recent: [String] { history.reversed() }
    @Published var running = false
    @Published var status = ""
    @Published var confirming = ""
    @Published var created: [URL] = []
    private(set) var folder = FileManager.default.homeDirectoryForCurrentUser
    private var history: [String] = []
    private var cursor = 0
    private var process: Process?
    private var data = Data()
    private var pending = false

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in self?.stop() }
        // The PATH from the user's own shell setup, read off the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process(), pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: "/bin/zsh")
            task.arguments = ["-ilc", "print -r -- $PATH"]
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            guard (try? task.run()) != nil else { return }
            let path = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .split(separator: "\n").last.map(String.init) ?? ""
            let found = Set(path.split(separator: ":").flatMap { (try? FileManager.default.contentsOfDirectory(atPath: String($0))) ?? [] })
            DispatchQueue.main.async { self.programs = found.union(["cd", "echo", "export", "alias", "which", "type"]).sorted() }
        }
    }

    static var prefix: String {
        let key = (UserDefaults.standard.string(forKey: "terminalKey") ?? "").trimmingCharacters(in: .whitespaces)
        return key.isEmpty ? ">" : key
    }
    func typed(_ query: String) -> String? {
        query.hasPrefix(Self.prefix) ? query.dropFirst(Self.prefix.count).trimmingCharacters(in: .whitespaces) : nil
    }
    /// True while the output of the last command is on screen.
    func showing(_ query: String) -> Bool {
        !command.isEmpty && (query.isEmpty || typed(query) == "" || typed(query) == command)
    }
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "terminalInBar") }

    func recall(_ step: Int) -> String? {
        guard !history.isEmpty else { return nil }
        cursor = min(max(cursor + step, 0), history.count)
        return cursor < history.count ? history[cursor] : ""
    }

    private func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    func run(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard !running else { status = "Still running. Press Esc to stop it first."; return }
        if matches(text, "^(vim?|nvim|nano|emacs|top|htop|less|more|man|ssh|sudo|su|ftp|telnet|tmux|screen)\\b|^(python3?|node|irb|zsh|bash)$") {
            openInTerminal(text); return
        }
        if confirming != text, matches(text, "\\b(rm|rmdir|dd|mkfs|shred|killall|pkill|shutdown|reboot|diskutil +(erase|partition)\\w*|git +(reset +--hard|clean|push +(-f|--force)))\\b|(^|[^>2&])>[^>&]|-delete\\b") {
            command = text; output = ""; styled = AttributedString(); created = []; confirming = text
            status = "This can delete or overwrite things. Press Return again to run it."
            return
        }
        confirming = ""; command = text; output = ""; styled = AttributedString(); created = []; status = "Running…"; data = Data()
        if history.last != text { history.append(text) }
        cursor = history.count
        if !FileManager.default.fileExists(atPath: folder.path) { folder = FileManager.default.homeDirectoryForCurrentUser }
        let before = names()
        let note = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // The trap records where a `cd` ended up, so the next command starts there.
        // .zshrc brings in aliases and PATH; eval then sees them.
        task.arguments = ["-lc", "source ~/.zshrc >/dev/null 2>&1\ntrap 'pwd > \"\(note.path)\"' EXIT\neval \"$1\"", "zsh", text]
        task.environment = ProcessInfo.processInfo.environment.merging(["CLICOLOR": "1", "CLICOLOR_FORCE": "1", "TERM": "xterm-256color"]) { _, new in new }
        task.currentDirectoryURL = folder
        task.standardInput = FileHandle.nullDevice  // Prompts get end-of-file instead of hanging.
        task.standardOutput = pipe
        task.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(chunk) }
        }
        task.terminationHandler = { [weak self] done in
            // Give the last output a moment. A background job could hold the pipe open forever.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                pipe.fileHandleForReading.readabilityHandler = nil
                guard let self else { return }
                if let path = try? String(contentsOf: note, encoding: .utf8).trimmingCharacters(in: .newlines) {
                    self.folder = URL(fileURLWithPath: path)
                    try? FileManager.default.removeItem(at: note)
                }
                self.running = false
                self.process = nil
                self.render()
                self.status = done.terminationReason == .uncaughtSignal ? "Stopped" : done.terminationStatus == 0 ? "Done" : "Failed with exit code \(done.terminationStatus)"
                if self.folder.path == task.currentDirectoryURL?.path { self.created = self.names().subtracting(before).sorted().prefix(5).map { self.folder.appendingPathComponent($0) } }
            }
        }
        do { try task.run(); process = task; running = true }
        catch { status = "Couldn’t start: \(error.localizedDescription)" }
    }

    private func names() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }

    private func receive(_ chunk: Data) {
        data.append(chunk)
        if data.count > 200_000 { data = Data(data.suffix(100_000)) }
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.pending = false; self.render() }
    }

    /// Strips colour codes and keeps only the last state of progress-bar lines.
    private func render() {
        let text = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-ln-~]|\u{1B}[()][A-Z0-9]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0.split(separator: "\r").last ?? "") }.suffix(1000).joined(separator: "\n")
        let colors: [Color] = [.gray, .red, .green, .orange, .blue, .purple, .teal, .primary]
        var all = AttributedString(), color = Color.primary
        for (n, piece) in lines.components(separatedBy: "\u{1B}[").enumerated() {
            var body = Substring(piece)
            if n > 0, let m = body.firstIndex(of: "m") {
                for code in body[..<m].split(separator: ";", omittingEmptySubsequences: false).map({ Int($0) ?? 0 }) {
                    if code == 0 || code == 39 { color = .primary }
                    if (30...37).contains(code) || (90...97).contains(code) { color = colors[code % 10] }
                }
                body = body[body.index(after: m)...]
            }
            var run = AttributedString(String(body)); run.foregroundColor = color; all += run
        }
        styled = all
        output = String(all.characters)
    }

    func stop() {
        guard let process, process.isRunning else { return }
        let pid = process.processIdentifier
        Self.signalTree(pid, SIGTERM)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if process.isRunning { Self.signalTree(pid, SIGKILL) } }
    }

    private static func signalTree(_ pid: pid_t, _ signal: Int32) {
        let find = Process(), pipe = Pipe()
        find.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        find.arguments = ["-P", String(pid)]
        find.standardOutput = pipe
        if (try? find.run()) != nil {
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            text.split(separator: "\n").compactMap { pid_t($0) }.forEach { signalTree($0, signal) }
        }
        kill(pid, signal)
    }

    func clear() { command = ""; output = ""; styled = AttributedString(); status = ""; confirming = ""; created = [] }

    func openInTerminal(_ text: String) {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("origin-\(UUID().uuidString).command")
        let dir = folder.path.replacingOccurrences(of: "'", with: "'\\''")
        try? "#!/bin/zsh -l\nrm -- \"$0\"\ncd '\(dir)'\n\(text)\n".write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        NSWorkspace.shared.open(script)
    }

    /// True when the first word is a program on the usual paths.
    static func looksLikeCommand(_ text: String) -> Bool {
        let parts = text.split(separator: " ")
        if parts.count == 1 { return ["ls", "pwd", "date", "whoami", "df", "uptime", "env", "ifconfig"].contains(text) }
        guard !parts.isEmpty else { return false }
        return shared.programs.contains(String(parts[0])) || ["/bin", "/usr/bin", "/usr/local/bin", "/opt/homebrew/bin"].contains {
            FileManager.default.isExecutableFile(atPath: "\($0)/\(parts[0])")
        } || parts[0] == "cd"
    }
}

private struct TerminalView: View {
    @ObservedObject var shell: Shell

    var body: some View {
        VStack(alignment: .leading, spacing: Metric.gap) {
            HStack {
                (Text((shell.folder.path as NSString).abbreviatingWithTildeInPath).foregroundColor(Theme.accent) + Text("  ❯ ").foregroundColor(.green) + Text(shell.command).bold())
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                if shell.running { Spinner(); Button("Stop") { shell.stop() } }
                else { Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(shell.output, forType: .string) } }
                Button("Open in Terminal") { shell.openInTerminal(shell.command) }.disabled(shell.running)
            }
            // The quick bar leaves Origin inactive, which would draw working buttons as if disabled.
            .buttonStyle(Secondary())
            .environment(\.controlActiveState, .key)
            ScrollViewReader { proxy in
                ScrollView {
                    Text(shell.output.isEmpty && !shell.running && shell.confirming.isEmpty ? AttributedString("No output") : shell.styled)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: shell.output) { _ in proxy.scrollTo("end") }
            }
            ForEach(shell.created, id: \.self) { url in
                Button("New: \(url.lastPathComponent)") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.link)
            }
            Text(shell.status).foregroundStyle(.secondary)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Metric.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Metric.radius, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
    }
}

// MARK: - Quick search

/// One row in the command bar: an app, a sum, a command, a clipping or a file.
struct QuickItem: Identifiable {
    let id: String
    let title: String
    let detail: String
    var symbol = "command"
    var path: String? = nil
    var record: FileRecord? = nil
    var stays = false
    let run: () -> Void
}

final class QuickState: ObservableObject {
    static let shared = QuickState()
    @Published var selected = 0
    private(set) var items: [QuickItem] = []
    private var awake: NSObjectProtocol?
    private let icons = NSCache<NSString, NSImage>()
    func icon(_ path: String) -> NSImage {
        if let hit = icons.object(forKey: path as NSString) { return hit }
        let image = NSWorkspace.shared.icon(forFile: path)
        icons.setObject(image, forKey: path as NSString)
        return image
    }

    private lazy var apps: [URL] = ["/Applications", "/System/Applications", "/System/Applications/Utilities"].flatMap {
        (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: $0), includingPropertiesForKeys: nil)) ?? []
    }.filter { $0.pathExtension == "app" }

    func move(_ step: Int) { selected = min(max(index + step, 0), max(items.count - 1, 0)) }

    /// `selected` kept inside the list, which can shrink while results arrive.
    var index: Int { min(selected, max(items.count - 1, 0)) }
    var current: QuickItem? { items.indices.contains(index) ? items[index] : nil }

    /// An app can also be a file result. Two rows with one id break the highlight.
    private func publish(_ list: [QuickItem]) -> [QuickItem] {
        var ids = Set<String>()
        items = list.filter { ids.insert($0.id).inserted }
        return items
    }

    func perform(_ item: QuickItem) {
        // Only apps, files and commands are remembered. Clipboard text never goes to disk.
        if item.path != nil || commands.contains(where: { $0.id == item.id }) { Usage.note(item.id) }
        item.run()
    }

    func build(query: String, files: [FileRecord]) -> [QuickItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var list: [QuickItem] = []
        if Shell.enabled, let text = Shell.shared.typed(q) {
            if !text.isEmpty { list = [terminalItem(text)] }
            var seen: Set<String> = [text]
            list += (Shell.shared.recent + Shell.shared.programs).filter { $0.hasPrefix(text) && seen.insert($0).inserted }.prefix(30).map(terminalItem)
            return publish(list)
        }
        if q.hasPrefix("?") {
            let text = String(q.dropFirst()).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty {
                let ask = Ask.shared, current = ask.asked == text
                list = [QuickItem(id: "ask", title: "Find: \(text)", detail: current ? ask.status : "Return to search by description", symbol: "sparkles", stays: true) { ask.run(text) }]
                list.append(QuickItem(id: "answer", title: "Answer: \(text)", detail: "Ask the local model about your files", symbol: "text.bubble") {
                    AskWindow.show(text)
                    Assistant.shared.ask()
                })
                if current { list += ask.results.map { r in QuickItem(id: r.path, title: r.name, detail: r.source.site, path: r.path, record: r) { FileActions.open([r]) } } }
            }
            return publish(list)
        }
        list += Jump.items(q)
        if let value = Calculator.value(q) {
            let text = String(format: "%.10g", value)
            list.append(QuickItem(id: "calc", title: text, detail: "Return copies the answer", symbol: "equal.circle") { Self.copy(text) })
        }
        if !q.isEmpty {
            list += apps.filter { $0.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveContains(q) }.sorted { Usage.score($0.path) > Usage.score($1.path) }.prefix(5).map { url in
                QuickItem(id: url.path, title: url.deletingPathExtension().lastPathComponent, detail: "Application", path: url.path) {
                    NSWorkspace.shared.open(url)
                }
            }
            list += commands.filter { $0.title.localizedCaseInsensitiveContains(q) }
            let all = q.lowercased() == "clip"
            list += Clipboard.shared.items.filter { all || $0.text.localizedCaseInsensitiveContains(q) }.prefix(all ? 30 : 4).map { clip in
                QuickItem(id: "clip " + clip.text, title: String(clip.text.prefix(90)).replacingOccurrences(of: "\n", with: " "),
                          detail: "Copied from \(clip.app)", symbol: "doc.on.clipboard") { Self.copy(clip.text) }
            }
        }
        var snippets = UserDefaults.standard.dictionary(forKey: "snippets") as? [String: String] ?? [:]
        let words = q.split(separator: " ", maxSplits: 1).map(String.init)
        if words.count == 2, words[0] == "snip", let eq = words[1].firstIndex(of: "=") {
            let name = words[1][..<eq].trimmingCharacters(in: .whitespaces)
            let body = words[1][words[1].index(after: eq)...].trimmingCharacters(in: .whitespaces)
            list.insert(QuickItem(id: "save snippet", title: body.isEmpty ? "Delete snippet “\(name)”" : "Save snippet “\(name)”", detail: body, symbol: "text.badge.plus") {
                snippets[name] = body.isEmpty ? nil : body
                UserDefaults.standard.set(snippets, forKey: "snippets")
            }, at: 0)
        } else if !q.isEmpty {
            list += snippets.filter { q == "snip" || $0.key.localizedCaseInsensitiveContains(q) }.sorted { $0.key < $1.key }.map { name, body in
                QuickItem(id: "snippet " + name, title: name, detail: body, symbol: "text.quote") { Self.copy(body) }
            }
        }
        let links = ["g": "https://www.google.com/search?q=", "yt": "https://www.youtube.com/results?search_query=", "gh": "https://github.com/search?q="]
        if words.count == 2, let base = links[words[0]], let term = words[1].addingPercentEncoding(withAllowedCharacters: .alphanumerics), let url = URL(string: base + term) {
            list.insert(QuickItem(id: "web", title: "Search the web for “\(words[1])”", detail: url.host ?? "", symbol: "globe") { NSWorkspace.shared.open(url) }, at: 0)
        }
        list += files.sorted { Usage.score($0.path) > Usage.score($1.path) }.prefix(40).map { record in
            QuickItem(id: record.path, title: record.name, detail: record.source.site, path: record.path, record: record) {
                FileActions.open([record])
            }
        }
        // Guessed commands go last, so a file search never runs something by surprise.
        if Shell.enabled, Shell.looksLikeCommand(q) { list.append(terminalItem(q)) }
        // A question in plain words gets an offer of a written answer, last, so Return still opens a file.
        let spoken = q.lowercased().split(separator: " ")
        let asking: Set<Substring> = ["what", "when", "where", "who", "why", "how", "which", "did", "does", "summarise", "summarize", "explain"]
        if Assistant.supported || LocalAI.llm != nil, spoken.count >= 4, asking.contains(spoken[0]) {
            list.append(QuickItem(id: "offer answer", title: "Get a written answer",
                                  detail: Assistant.shared.ready ? "Ask the local model about your files" : "Needs a local model. You can skip it.",
                                  symbol: "text.bubble") {
                AskWindow.show(q)
                Assistant.shared.ask()
            })
        }
        // What gets opened often moves up, as long as its name matches what was typed.
        let typed = q.split(separator: " ")
        let learned = list.filter { item in
            Usage.score(item.id) > 0 && typed.allSatisfy { item.title.localizedCaseInsensitiveContains($0) }
        }.sorted { Usage.score($0.id) > Usage.score($1.id) }
        if !learned.isEmpty {
            let ids = Set(learned.map(\.id))
            list.removeAll { ids.contains($0.id) }
            let lead = list.prefix { ["calc", "save snippet", "web"].contains($0.id) }.count
            list.insert(contentsOf: learned, at: lead)
        }
        return publish(list)
    }

    private func terminalItem(_ text: String) -> QuickItem {
        QuickItem(id: "shell " + text, title: text, detail: "Run in the command bar", symbol: "terminal", stays: true) { Shell.shared.run(text) }
    }

    private var commands: [QuickItem] {
        let history = UserDefaults.standard.bool(forKey: "clipboardHistory")
        return [
            QuickItem(id: "awake", title: awake == nil ? "Keep Awake" : "Stop Keeping Awake", detail: "Command", symbol: "cup.and.saucer") { [self] in
                if let token = awake { ProcessInfo.processInfo.endActivity(token); awake = nil }
                else { awake = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Keep Awake") }
            },
            QuickItem(id: "display", title: "Turn Display Off", detail: "Command", symbol: "display") { Self.tool("/usr/bin/pmset", ["displaysleepnow"]) },
            QuickItem(id: "shot", title: "Screenshot to Clipboard", detail: "Command", symbol: "camera.viewfinder") { Self.tool("/usr/sbin/screencapture", ["-ic"]) },
            QuickItem(id: "shelf", title: "Show Shelf", detail: "Command", symbol: "tray.full") { Shelf.shared.show() },
            QuickItem(id: "history", title: history ? "Turn Off Clipboard History" : "Turn On Clipboard History",
                      detail: "Kept in memory only. Type “clip” to browse.", symbol: "clipboard") {
                UserDefaults.standard.set(!history, forKey: "clipboardHistory")
                if history { Clipboard.shared.items = [] }
            },
        ]
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func tool(_ path: String, _ arguments: [String]) {
        // A short delay lets the panel disappear first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            _ = try? Process.run(URL(fileURLWithPath: path), arguments: arguments)
        }
    }
}

/// Text clippings and the app each came from. Never written to disk.
final class Clipboard {
    static let shared = Clipboard()
    var items: [(text: String, app: String)] = []
    private var count = NSPasteboard.general.changeCount
    private var timer: Timer?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in self?.check() }
    }

    private func check() {
        let board = NSPasteboard.general
        guard board.changeCount != count else { return }
        count = board.changeCount
        // Password managers mark secrets with these types.
        let secret = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]
        guard UserDefaults.standard.bool(forKey: "clipboardHistory"),
              !(board.types ?? []).contains(where: { secret.contains($0.rawValue) }),
              let text = board.string(forType: .string), !text.isEmpty, text.count < 20_000 else { return }
        items.removeAll { $0.text == text }
        items.insert((text, NSWorkspace.shared.frontmostApplication?.localizedName ?? "an app"), at: 0)
        items = Array(items.prefix(50))
    }
}

/// A small parser for + - * / ^ and brackets. NSExpression would crash on half-typed input.
struct Calculator {
    private let chars: [Character]
    private var i = 0

    static func value(_ input: String) -> Double? {
        let chars = input.filter { $0 != " " && $0 != "," }.map { $0 }
        guard chars.contains(where: { "+-*/^".contains($0) }) else { return nil }
        var parser = Calculator(chars: chars)
        guard let result = parser.sum(), parser.i == chars.count, result.isFinite else { return nil }
        return result
    }

    private init(chars: [Character]) { self.chars = chars }

    private mutating func take(_ c: Character) -> Bool {
            guard i < chars.count, chars[i] == c else { return false }
            i += 1; return true
        }
    private mutating func sum() -> Double? {
            guard var a = product() else { return nil }
            while true {
                if take("+") { guard let b = product() else { return nil }; a += b }
                else if take("-") { guard let b = product() else { return nil }; a -= b }
                else { return a }
            }
        }
    private mutating func product() -> Double? {
            guard var a = power() else { return nil }
            while true {
                if take("*") { guard let b = power() else { return nil }; a *= b }
                else if take("/") { guard let b = power() else { return nil }; a /= b }
                else { return a }
            }
        }
    private mutating func power() -> Double? {
            if take("-") { return power().map { -$0 } }
            guard let a = atom() else { return nil }
            if take("^") { return power().map { pow(a, $0) } }
            return a
        }
    private mutating func atom() -> Double? {
            if take("(") { let v = sum(); return take(")") ? v : nil }
            let start = i
            while i < chars.count, chars[i].isNumber || chars[i] == "." { i += 1 }
            return Double(String(chars[start..<i]))
        }
}

struct QuickSearchView: View {
    @ObservedObject var model: SearchModel
    let close: () -> Void
    @ObservedObject private var state = QuickState.shared
    @ObservedObject private var shell = Shell.shared
    @ObservedObject private var ask = Ask.shared
    @FocusState private var focused: Bool
    @AppStorage("theme") private var theme = "system"
    @AppStorage("accent") private var accent = "theme"
    @AppStorage("accentHex") private var accentHex = "3B82F6"
    @AppStorage("bgHex") private var bgHex = ""

    var body: some View {
        let items = state.build(query: model.query, files: model.results)
        let terminal = shell.showing(model.query)
        return VStack(spacing: Metric.gap) {
            HStack(spacing: 14) {
                Image(systemName: "magnifyingglass").font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.accent)
                TextField(Shell.enabled ? "Search, ? to describe a file, \(Shell.prefix) for a command" : "Search files and apps, calculate", text: $model.query)
                    .textFieldStyle(.plain).font(.system(size: 22)).focused($focused)
            }
            .padding(.horizontal, 20).frame(height: 64)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Metric.radius, style: .continuous))

            if terminal {
                TerminalView(shell: shell).transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { item in
                            QuickRow(item: item, on: item.id == state.current?.id) { state.perform(item); if !item.stays { close() } }
                                .id(item.id)
                        }
                    }
                }
                .onChange(of: state.selected) { _ in
                    if let id = state.current?.id { proxy.scrollTo(id) }
                }
                // A new search starts at the top, even if the list was scrolled down.
                .onChange(of: model.query) { _ in
                    DispatchQueue.main.async { if let id = state.items.first?.id { proxy.scrollTo(id, anchor: .top) } }
                }
            }
            .transition(.opacity)
            }
            Text("↩ Run  ·  ⌘R Reveal  ·  ↑↓ Move  ·  Esc Close").font(.caption).foregroundStyle(.secondary)
        }
        .padding(Metric.radius)
        .animation(Motion.panel, value: terminal)
        .frame(width: 680)
        .frame(maxHeight: .infinity)
        .onChange(of: terminal) { NotificationCenter.default.post(name: .originQuickExpand, object: $0) }
        .background(Theme.canvas.opacity(Theme.current.tinted ? 0.88 : 0.45))
        .background(VibrancyView())
        .onChange(of: shell.command) { if !$0.isEmpty, model.query.hasPrefix(Shell.prefix) { model.query = Shell.prefix + " " + $0 } }
        .clipShape(RoundedRectangle(cornerRadius: 2 * Metric.radius, style: .continuous))
        .ignoresSafeArea()
        .tint(Theme.accent)
        .onChange(of: model.query) { _ in state.selected = 0 }
        // Jump from the "Find:" row to the best match once it arrives.
        .onChange(of: ask.results) { if !$0.isEmpty, model.query.hasPrefix("?") { state.selected = 2 } }
        .id(theme + accent + accentHex + bgHex)
        .onReceive(NotificationCenter.default.publisher(for: .originFocusQuick)) { _ in
            state.selected = 0
            DispatchQueue.main.async { focused = true }
        }
    }
}

/// Its own view with `on` passed in, so a reused row always redraws its highlight.
private struct QuickRow: View {
    let item: QuickItem
    let on: Bool
    let tap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let path = item.path {
                    Image(nsImage: QuickState.shared.icon(path)).resizable()
                } else {
                    Image(systemName: item.symbol).font(.system(size: 18)).foregroundStyle(Theme.accent)
                }
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(on ? Theme.accent.opacity(0.22) : Color.clear,
                    in: RoundedRectangle(cornerRadius: Metric.radius, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
    }
}

// MARK: - Versions, companions and bulk actions

/// Other versions of this file, and whatever else arrived alongside it.
private final class RelatedFiles: ObservableObject {
    @Published var id = ""
    @Published var versions: [FileRecord] = []
    @Published var together: [FileRecord] = []
    private var wanted = ""

    /// "Report-v3 (2).pdf" and "report.pdf" share the key "report".
    private static func stem(_ name: String) -> String {
        (name as NSString).deletingPathExtension.lowercased().replacingOccurrences(
            of: "([ _-]*(\\(\\d+\\)|v\\d+(\\.\\d+)*|copy( \\d+)?|final|fixed))+$", with: "", options: .regularExpression)
    }

    /// A pass over every record, so it never runs on the main thread.
    func find(_ record: FileRecord, in all: [FileRecord]) {
        wanted = record.id
        DispatchQueue.global(qos: .userInitiated).async {
            let key = Self.stem(record.name)
            let versions = all.filter {
                $0.id != record.id && $0.ext == record.ext && $0.source.site == record.source.site && Self.stem($0.name) == key
            }.sorted { $0.added > $1.added }
            let together = record.added == .distantPast ? [] : all.filter {
                $0.id != record.id && abs($0.added.timeIntervalSince(record.added)) < 600
            }
            DispatchQueue.main.async {
                guard self.wanted == record.id else { return }
                self.versions = versions
                self.together = together
                self.id = record.id
            }
        }
    }
}

private struct Related: View {
    let record: FileRecord
    let all: [FileRecord]
    @StateObject private var found = RelatedFiles()

    var body: some View {
        // Never show the previous file's relatives.
        let versions = found.id == record.id ? found.versions : []
        let together = found.id == record.id ? found.together : []
        let older = versions.filter { $0.added < record.added }
        VStack(alignment: .leading, spacing: 4) {
            if !versions.isEmpty {
                header("Other versions (\(versions.count))")
                ForEach(versions.prefix(3)) { link($0) }
                if versions.count > 3 {
                    Text("and \(versions.count - 3) more").font(.caption).foregroundStyle(.secondary)
                }
                if !older.isEmpty {
                    Button("Trash \(older.count) Older…") { Bulk.trash(older, title: "older versions of \(record.name)") }
                        .buttonStyle(Secondary()).padding(.top, 2)
                }
            }
            if !together.isEmpty {
                header("Arrived within 10 minutes (\(together.count))")
                ForEach(together.prefix(3)) { link($0) }
            }
        }
        .task(id: "\(record.id)|\(all.count)") {
            // Holding an arrow key skips the files passed over.
            try? await Task.sleep(nanoseconds: 80_000_000)
            if !Task.isCancelled { found.find(record, in: all) }
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
    }

    private func link(_ other: FileRecord) -> some View {
        Button { FileActions.reveal([other]) } label: {
            Text(other.name).font(.caption).lineLimit(1).truncationMode(.middle)
        }
        .buttonStyle(.plain).help("Show in Finder")
    }
}

enum Bulk {
    static func trash(_ records: [FileRecord], title: String) {
        guard !records.isEmpty else { return }
        let size = ByteCountFormatter.string(fromByteCount: records.reduce(0) { $0 + $1.size }, countStyle: .file)
        let alert = NSAlert()
        alert.messageText = "Move \(title) to the Trash?"
        alert.informativeText = "Files: \(records.count), \(size). You can put them back from the Trash."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { FileActions.trash(records) }
    }

    /// Copies, never moves, so the originals stay put.
    static func gather(_ site: String) {
        let records = AppController.shared.index.records.filter { $0.source.site == site }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Copy \(records.count) Here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        var failed = 0
        for record in records {
            do { try FileManager.default.copyItem(at: record.url, to: folder.appendingPathComponent(record.name)) }
            catch { failed += 1 }
        }
        if failed > 0 {
            let alert = NSAlert()
            alert.messageText = "Some files weren’t copied"
            alert.informativeText = "Not copied: \(failed). A file with the same name may already be there."
            alert.runModal()
        }
        NSWorkspace.shared.open(folder)
    }
}

// MARK: - Auto-filing

/// "New files from this source go to that folder." Only files that arrive after the rule is made.
enum AutoFile {
    private static var watcher: AnyCancellable?

    /// Source name to [folder path, time the rule was made].
    static var rules: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: "fileRules") as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "fileRules") }
    }

    static func watch(_ index: SourceIndex) {
        watcher = index.$records.receive(on: DispatchQueue.main).sink { apply($0) }
    }

    static func choose(_ site: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "New files from \(site) will be moved here while Origin is running."
        panel.prompt = "Use Folder"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        rules[site] = [folder.path, String(Date().timeIntervalSince1970)]
    }

    private static func apply(_ records: [FileRecord]) {
        let rules = self.rules
        guard !rules.isEmpty else { return }
        var moved = false
        for record in records {
            guard let rule = rules[record.source.site], rule.count == 2, let since = Double(rule[1]),
                  record.added.timeIntervalSince1970 > since,
                  !["download", "crdownload", "part"].contains(record.ext.lowercased()) else { continue }
            let folder = URL(fileURLWithPath: rule[0])
            guard record.url.deletingLastPathComponent().path != folder.path else { continue }
            // Fails rather than overwrites if the name is taken, which leaves the file where it was.
            if (try? FileManager.default.moveItem(at: record.url, to: folder.appendingPathComponent(record.name))) != nil { moved = true }
        }
        if moved { AppController.shared.index.rescan(force: true) }
    }
}

// MARK: - Review before trashing

private final class ReviewState: ObservableObject {
    @Published var picked: Set<String>
    init(_ picked: Set<String>) { self.picked = picked }
}

private struct ReviewView: View {
    let title: String
    let records: [FileRecord]
    @ObservedObject var state: ReviewState
    let close: () -> Void

    var body: some View {
        let chosen = records.filter { state.picked.contains($0.id) }
        VStack(alignment: .leading, spacing: Metric.gap) {
            Text(title).font(.headline)
            List(records) { record in
                Toggle(isOn: Binding(get: { state.picked.contains(record.id) },
                                     set: { if $0 { state.picked.insert(record.id) } else { state.picked.remove(record.id) } })) {
                    VStack(alignment: .leading) {
                        Text(record.name).lineLimit(1)
                        Text("\(ByteCountFormatter.string(fromByteCount: record.size, countStyle: .file))  ·  \(record.path)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .contextMenu { Button("Show in Finder") { FileActions.reveal([record]) } }
                .padding(.vertical, 3)
                .listRowSeparatorTint(Color.primary.opacity(0.08))
            }
            .listStyle(.inset)
            .themedCard()
            HStack {
                Text(records.isEmpty ? "Nothing to review." : "\(chosen.count) selected")
                Spacer()
                Button("Cancel", action: close)
                Button("Move to Trash") { FileActions.trash(chosen); close() }
                    .buttonStyle(Prominent()).disabled(chosen.isEmpty)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private enum Review {
    private static var window: NSWindow?

    static func show(_ title: String, _ records: [FileRecord], checked: Bool) {
        window?.close()
        let made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 440),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        made.isReleasedWhenClosed = false
        made.title = "Review"
        let state = ReviewState(checked ? Set(records.map(\.id)) : [])
        made.contentView = NSHostingView(rootView: ReviewView(title: title, records: records, state: state) { [weak made] in
            made?.close()
        }.themedWindow())
        made.center()
        made.makeKeyAndOrderFront(nil)
        window = made
    }
}

// MARK: - Shelf

/// A floating tray: collect files from different searches, then drag them all out at once.
final class Shelf: ObservableObject {
    static let shared = Shelf()
    @Published var files: [URL] = []
    private var panel: NSPanel?

    func add(_ urls: [URL]) {
        files += urls.filter { !files.contains($0) }
        show()
    }

    private func prune() {
        files.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
    }

    func show() {
        prune()
        if panel == nil {
            let made = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 340),
                               styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                               backing: .buffered, defer: false)
            made.title = "Shelf"
            made.level = .floating
            made.hidesOnDeactivate = false
            made.isReleasedWhenClosed = false
            made.contentView = NSHostingView(rootView: ShelfView(shelf: self).themedWindow())
            made.center()
            panel = made
        }
        panel?.orderFrontRegardless()
    }

    func zip() {
        prune()
        guard !files.isEmpty else { return }
        let manager = FileManager.default
        let temp = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Shelf")
        try? manager.createDirectory(at: temp, withIntermediateDirectories: true)
        for (i, url) in files.enumerated() {
            let plain = temp.appendingPathComponent(url.lastPathComponent)
            let target = manager.fileExists(atPath: plain.path) ? temp.appendingPathComponent("\(i) \(url.lastPathComponent)") : plain
            try? manager.copyItem(at: url, to: target)
        }
        let out = manager.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shelf \(Int(Date().timeIntervalSince1970)).zip")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        task.arguments = ["-c", "-k", "--keepParent", temp.path, out.path]
        task.terminationHandler = { done in
            try? manager.removeItem(at: temp.deletingLastPathComponent())
            DispatchQueue.main.async {
                if done.terminationStatus == 0 { NSWorkspace.shared.activateFileViewerSelecting([out]) }
                else { ToolWindow.alert("The zip wasn't made", "Check that the disk has room.") }
            }
        }
        try? task.run()
    }
}

private struct ShelfView: View {
    @ObservedObject var shelf: Shelf

    var body: some View {
        VStack(spacing: Metric.gap) {
            List(shelf.files, id: \.self) { url in
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 24, height: 24)
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { shelf.files.removeAll { $0 == url } } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                }
            }
            .themedCard()
            Text(shelf.files.isEmpty ? "Drop files here" : "Drag all \(shelf.files.count) from here")
                .frame(maxWidth: .infinity).frame(height: 44)
                .background(Theme.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: Metric.radius, style: .continuous))
                .overlay(DragAll(urls: shelf.files))
            HStack {
                Button("Zip to Downloads") { shelf.zip() }
                Button("Clear") { shelf.files = [] }
            }
            .disabled(shelf.files.isEmpty)
        }
        .padding(Metric.gap)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { shelf.add([url]) } }
                }
            }
            return true
        }
    }
}

/// SwiftUI can drag only one item at a time, so this is AppKit.
private struct DragAll: NSViewRepresentable {
    let urls: [URL]

    final class Source: NSView, NSDraggingSource {
        var urls: [URL] = []
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {}
        override func mouseDragged(with event: NSEvent) {
            guard !urls.isEmpty else { return }
            let point = convert(event.locationInWindow, from: nil)
            let items = urls.map { url -> NSDraggingItem in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                item.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32),
                                      contents: NSWorkspace.shared.icon(forFile: url.path))
                return item
            }
            beginDraggingSession(with: items, event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }

    func makeNSView(context: Context) -> Source { Source() }
    func updateNSView(_ view: Source, context: Context) { view.urls = urls }
}

// MARK: - Text from images

private enum TextGrab {
    /// Rows and columns are rebuilt from where each piece of text sits, ready to paste into a spreadsheet.
    static func copyTable(_ url: URL) {
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(url: url).perform([request])
            let cells: [(text: String, box: CGRect)] = (request.results ?? []).compactMap { item in
                item.topCandidates(1).first.map { ($0.string, item.boundingBox) }
            }
            var rows: [[(text: String, box: CGRect)]] = []
            for cell in cells.sorted(by: { $0.box.midY > $1.box.midY }) {
                if let first = rows.last?.first, abs(first.box.midY - cell.box.midY) < max(first.box.height, cell.box.height) * 0.6 {
                    rows[rows.count - 1].append(cell)
                } else {
                    rows.append([cell])
                }
            }
            // Columns are the left edges that line up, so an empty cell keeps its place.
            var columns: [CGFloat] = []
            for x in cells.map({ $0.box.minX }).sorted() where columns.last.map({ x - $0 > 0.04 }) ?? true { columns.append(x) }
            let text = rows.map { row -> String in
                var line = [String](repeating: "", count: columns.count)
                for cell in row.sorted(by: { $0.box.minX < $1.box.minX }) {
                    let column = columns.lastIndex { $0 <= cell.box.minX + 0.01 } ?? 0
                    line[column] += (line[column].isEmpty ? "" : " ") + cell.text
                }
                return line.joined(separator: "\t")
            }.joined(separator: "\n")
            DispatchQueue.main.async {
                if !text.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                ToolWindow.alert(text.isEmpty ? "No text found" : "Table copied", text.isEmpty ? "" : "Paste it into a spreadsheet.")
            }
        }
    }

    static func copy(_ url: URL) {
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            try? VNImageRequestHandler(url: url).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            DispatchQueue.main.async {
                if !text.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                let alert = NSAlert()
                alert.messageText = text.isEmpty ? "No text found" : "Text copied"
                alert.runModal()
            }
        }
    }
}

// MARK: - Saved searches

private final class Saved: ObservableObject {
    static let shared = Saved()
    @Published var list = UserDefaults.standard.array(forKey: "savedSearches") as? [[String: String]] ?? [] {
        didSet { UserDefaults.standard.set(list, forKey: "savedSearches") }
    }
}

private struct SavedList: View {
    @ObservedObject var model: SearchModel
    @ObservedObject private var saved = Saved.shared

    private func name(_ item: [String: String]) -> String {
        [item["query"], item["site"], item["category"], item["range"]].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(saved.list, id: \.self) { item in
                Button {
                    model.site = item["site"].flatMap { $0.isEmpty ? nil : $0 }
                    model.category = Category(rawValue: item["category"] ?? "") ?? .all
                    model.range = TimeRange(rawValue: item["range"] ?? "") ?? .any
                    model.inside = item["inside"] == "1"
                    model.query = item["query"] ?? ""
                } label: {
                    Label(name(item), systemImage: "bookmark").lineLimit(1).padding(.horizontal, 8).frame(height: 24)
                }
                .buttonStyle(.plain)
                .contextMenu { Button("Remove") { saved.list.removeAll { $0 == item } } }
            }
            Button {
                let item = ["query": model.query, "site": model.site ?? "", "category": model.category.rawValue,
                            "range": model.range.rawValue, "inside": model.inside ? "1" : ""]
                if !saved.list.contains(item) { saved.list.append(item) }
            } label: {
                Label("Save This Search", systemImage: "plus").font(.caption)
                    .foregroundStyle(.secondary).padding(.horizontal, 8).frame(height: 24)
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Manual type filter

private final class TypePickerState: ObservableObject {
    @Published var open = false
    @Published var search = ""
}

private enum FileTypes {
    static let groups: [(String, [String])] = [
        ("Documents", "pdf doc docx docm dot dotx odt rtf rtfd txt md markdown tex bib pages wpd wps log readme djvu xps oxps eml msg mbox ics vcf"),
        ("Sheets & Slides", "xls xlsx xlsm xlsb xlt xltx ods numbers csv tsv ppt pptx pptm pps ppsx pot potx odp key"),
        ("Books", "epub mobi azw azw3 fb2 cbz cbr ibooks lit"),
        ("Images", "png jpg jpeg gif heic heif webp avif jxl tif tiff bmp ico icns svg svgz tga exr hdr pbm pgm ppm jp2 dds"),
        ("Camera Raw", "raw dng cr2 cr3 crw nef nrw arw srf sr2 orf rw2 raf pef srw x3f 3fr erf kdc mrw"),
        ("Design & 3D", "psd psb ai eps indd idml sketch fig xd afdesign afphoto afpub xcf kra procreate obj fbx stl ply gltf glb dae 3ds blend max c4d usd usda usdc usdz step stp iges igs dwg dxf skp"),
        ("Audio", "mp3 m4a m4b m4r wav aac flac alac aif aiff aifc caf ogg oga opus wma amr ape mid midi mka dsf au ra"),
        ("Video", "mp4 mov m4v mkv avi webm wmv flv f4v mpg mpeg m2v ts mts m2ts 3gp 3g2 vob ogv rm rmvb asf mxf srt vtt ass sub"),
        ("Archives", "zip rar 7z tar gz tgz bz2 tbz xz txz zst lz lz4 lzma z cab arj lzh sit sitx cpio"),
        ("Apps & Disks", "app dmg pkg mpkg iso img toast vmdk vdi qcow2 exe msi apk aab ipa deb rpm appimage jar war xip"),
        ("Code", "swift m mm h hpp hh c cc cpp cxx rs go java kt kts scala clj cljs cs fs vb py pyw ipynb rb php pl pm lua r jl dart ex exs erl hs ml mli nim zig cr d f f90 pas asm s wat sol groovy gradle"),
        ("Web", "html htm xhtml css scss sass less js mjs cjs jsx tsx vue svelte astro wasm map php asp aspx jsp ejs hbs"),
        ("Scripts & Config", "sh bash zsh fish ps1 bat cmd command applescript scpt awk sed mk cmake dockerfile env ini cfg conf toml yaml yml json jsonc json5 xml plist properties lock entitlements pbxproj"),
        ("Data & Science", "sqlite sqlite3 db mdb accdb sql parquet feather arrow avro orc h5 hdf5 npy npz mat pkl rds rdata sav dta geojson kml kmz gpx shp fits nc"),
        ("AI Models", "gguf ggml safetensors onnx pt pth ckpt h5 pb tflite mlmodel mlpackage bin"),
        ("Fonts & System", "ttf otf ttc woff woff2 eot dylib so dll a o lib kext framework bundle crash ips torrent webloc url alias tmp bak part crdownload download cer crt pem p12 pfx der gpg asc"),
    ].map { ($0.0, $0.1.split(separator: " ").map(String.init)) }
}

private struct TypePicker: View {
    @ObservedObject var model: SearchModel
    @ObservedObject var index: SourceIndex
    @ObservedObject var state: TypePickerState

    var body: some View {
        let term = state.search.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let known = Set(FileTypes.groups.flatMap { $0.1 })
        // Types on this Mac that the list above does not name.
        let others = Set(index.records.map(\.ext)).subtracting(known).subtracting([""]).sorted()
        let groups = (FileTypes.groups + [("Also in Your Files", others)])
            .map { ($0.0, term.isEmpty ? $0.1 : $0.1.filter { $0.contains(term) }) }.filter { !$0.1.isEmpty }
        return VStack(spacing: Metric.gap) {
            HStack {
                TextField("Find or type any extension", text: $state.search)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if !term.isEmpty { model.manual.insert(term); state.search = "" } }
                Button("Remove Filter") { model.manual = [] }.buttonStyle(Secondary()).disabled(model.manual.isEmpty)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !term.isEmpty {
                        Button("Add .\(term)") { model.manual.insert(term); state.search = "" }.buttonStyle(Secondary())
                    }
                    ForEach(groups, id: \.0) { name, exts in
                        HStack {
                            Text(name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Button(model.manual.isSuperset(of: exts) ? "None" : "All") {
                                if model.manual.isSuperset(of: exts) { model.manual.subtract(exts) } else { model.manual.formUnion(exts) }
                            }.buttonStyle(.link)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 4)], spacing: 4) {
                            ForEach(exts, id: \.self) { ext in
                                Chip(title: "." + ext, on: model.manual.contains(ext)) { model.manual.formSymmetricDifference([ext]) }
                            }
                        }
                    }
                }
            }
        }
        .padding(12).frame(width: 440, height: 420)
        .background(Theme.canvas).tint(Theme.accent)
    }
}
