import AppKit
import ApplicationServices
import ServiceManagement
import Speech
import SwiftUI

// First-run onboarding: its own borderless window with six pages.
// No @State or #Preview, so it still builds with only Apple's Command Line Tools.

// MARK: - Window

/// So a button works on the first click, even while another app is active.
private final class FirstClickView: NSHostingView<OnboardingView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class IntroWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    // Escape or ⌘W puts it away; it comes back the next time Origin is opened.
    override func cancelOperation(_ sender: Any?) { if !Onboarding.leaving { orderOut(nil) } }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "w" {
            if !Onboarding.leaving { orderOut(nil) }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

enum Onboarding {
    private static var window: NSWindow?
    private(set) static var leaving = false
    static let size = CGSize(width: 680, height: 440)

    static var completed: Bool {
        UserDefaults.standard.bool(forKey: "seenSplash") && UserDefaults.standard.bool(forKey: "seenWelcome3")
    }

    static func show() {
        guard !leaving else { return }
        if window == nil {
            let new = IntroWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            let view = FirstClickView(rootView: OnboardingView(finish: complete))
            view.sizingOptions = []  // The window decides the size, so it can grow into the app.
            new.contentView = view
            new.setContentSize(size)
            new.isOpaque = false
            new.backgroundColor = .clear
            new.hasShadow = true
            // Also over full-screen apps, on whichever Space you are on.
            new.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            new.isMovableByWindowBackground = true
            new.isReleasedWhenClosed = false
            new.center()
            window = new
        }
        guard let window else { return }
        comeForward()
        let arriving = !window.isVisible
        // A display may have been unplugged, or the window dragged mostly out of reach.
        let reachable = NSScreen.screens.contains {
            let seen = $0.visibleFrame.intersection(window.frame)
            return seen.width >= size.width / 2 && seen.height >= size.height / 2
        }
        if arriving || !reachable { centre(window) }
        let end = window.frame
        if arriving && Motion.on {
            // Fades in while rising, so it never just pops up.
            window.alphaValue = 0
            window.setFrame(end.offsetBy(dx: 0, dy: -18), display: true)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        if arriving && Motion.on {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.45
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1)
                window.animator().alphaValue = 1
                window.animator().setFrame(end, display: true)
            }, completionHandler: { window.invalidateShadow() })
        }
    }

    /// On the screen you are using, which is the one with the pointer.
    private static func centre(_ window: NSWindow) {
        let pointer = NSEvent.mouseLocation
        guard let area = (NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main)?.visibleFrame else { return }
        window.setFrameOrigin(NSPoint(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded()))
    }

    /// Above every other app's windows.
    static func comeForward() { window?.level = .floating }

    /// Lets System Settings and permission prompts sit on top, until you move to another page.
    static func stepAside() { window?.level = .normal }

    /// The intro grows into the app's window, then dissolves to reveal it.
    private static func complete() {
        guard !leaving, let intro = window else { return }
        leaving = true
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "seenSplash")
        defaults.set(true, forKey: "seenWelcome3")
        defaults.removeObject(forKey: "introPage")
        // Scanning starts now that the intro is done.
        AppController.shared.index.rescan(force: true)
        Indexer.shared.restart()
        NameIndex.shared.refresh()

        let done = {
            intro.orderOut(nil)
            window = nil
            leaving = false
        }
        guard Motion.on else {
            done()
            AppController.shared.showSearch()
            return
        }
        comeForward()
        let main = AppController.shared.prepareSearchWindow()
        // A moment for the page to clear before the window starts to grow.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.55
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.7, 0, 0.2, 1)
                intro.animator().setFrame(main.frame, display: true)
            }, completionHandler: {
                intro.invalidateShadow()
                AppController.shared.showSearch()  // Opens underneath the floating intro.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    NSAnimationContext.runAnimationGroup({ context in
                        context.duration = 0.4
                        intro.animator().alphaValue = 0
                    }, completionHandler: done)
                }
            })
        }
    }
}

// MARK: - State

private final class OnboardingModel: ObservableObject {
    static let pageCount = 6

    // Remembered, so reopening Origin to apply a permission returns to the same page.
    @Published var page = min(max(UserDefaults.standard.integer(forKey: "introPage"), 0), OnboardingModel.pageCount - 1) {
        didSet { UserDefaults.standard.set(page, forKey: "introPage") }
    }
    @Published var forward = true
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var diskAccess = FullDiskAccess.granted
    @Published var accessibility = AXIsProcessTrusted()
    @Published var speech = SFSpeechRecognizer.authorizationStatus()
    @Published var mods: NSEvent.ModifierFlags = []
    @Published var fired = false
    @Published var asked = false
    @Published var arrived = false
    @Published var leaving = false
    @Published var wantsAnswers = false

    var monitor: Any?
    private var timer: Timer?

    deinit { stop() }

    func start() {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.mods = event.modifierFlags
            return event
        }
        // macOS sends no notice when a permission changes, so look once a second.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        timer?.invalidate()
    }

    private func refresh() {
        guard page == 3 else { return }
        let disk = FullDiskAccess.granted, menus = AXIsProcessTrusted()
        let voice = SFSpeechRecognizer.authorizationStatus()
        if disk != diskAccess { diskAccess = disk }
        if menus != accessibility { accessibility = menus }
        if voice != speech { speech = voice }
    }

    /// Raises the macOS prompts for Desktop, Documents and Downloads, then for speech if media search is on.
    func requestAccess() {
        guard page == 3 else { return }  // The person may have moved on already.
        Onboarding.stepAside()
        DispatchQueue.global(qos: .userInitiated).async {
            // Listing a folder is what makes macOS ask. Each call waits for the answer.
            for folder in SourceIndex.roots { _ = try? FileManager.default.contentsOfDirectory(atPath: folder.path) }
            DispatchQueue.main.async {
                guard UserDefaults.standard.bool(forKey: "mediaSearch"),
                      SFSpeechRecognizer.authorizationStatus() == .notDetermined else { return }
                SFSpeechRecognizer.requestAuthorization { _ in }
            }
        }
    }

    // Every Allow button opens its System Settings page: macOS shows its own prompt only once.
    func allowDisk() {
        ask()
        _ = FullDiskAccess.granted  // Trying to read adds Origin to the list.
        FullDiskAccess.openSettings()
    }

    func allowAccessibility() {
        ask()
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        openPrivacy("Privacy_Accessibility")
    }

    func allowSpeech() {
        ask()
        guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else {
            openPrivacy("Privacy_SpeechRecognition")
            return
        }
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async { self?.speech = status }
        }
    }

    private func ask() {
        Onboarding.stepAside()
        asked = true
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
            NSWorkspace.shared.open(url)
        }
    }

    func go(to target: Int) {
        forward = target > page
        Onboarding.comeForward()
        withAnimation(Motion.on ? .spring(response: 0.4, dampingFraction: 0.86) : nil) { page = target }
    }
}

// MARK: - Colours

/// Everything the intro paints with, as plain values so a new theme shows at once.
struct Skin {
    let dark: Bool
    let tinted: Bool
    let canvas: Color
    let card: Color
    let accent: Color
    let onAccent: Color
    let themeColor: Color
    let extra: (Color, Color)

    init(theme: String, accent name: String, hex: String, scheme: ColorScheme) {
        let look = Theme.current
        dark = look.dark ?? (scheme == .dark)
        tinted = look.tinted
        let colors = Theme.resolved(dark: dark)
        canvas = colors.canvas
        card = colors.card
        accent = colors.accent
        onAccent = colors.onAccent
        themeColor = Color(hex: dark ? look.accent.dark : look.accent.light) ?? colors.accent
        extra = (Color(hex: look.more.0) ?? .purple, Color(hex: look.more.1) ?? .green)
    }

    /// The same hue at full strength, for the intro's large shapes. Greys stay grey.
    func vivid(_ color: Color, turn: CGFloat = 0) -> Color {
        guard let c = NSColor(color).usingColorSpace(.sRGB), c.saturationComponent > 0.12 else { return color }
        let hue = (c.hueComponent + turn + 1).truncatingRemainder(dividingBy: 1)
        return Color(hue: Double(hue), saturation: Double(min(max(c.saturationComponent * 1.5, 0.72), 0.92)),
                     brightness: Double(min(max(c.brightnessComponent * 1.1, 0.85), 1)))
    }
}

// MARK: - Root

struct OnboardingView: View {
    let finish: () -> Void

    @StateObject private var model = OnboardingModel()
    @AppStorage("theme") private var theme = "system"
    @AppStorage("accent") private var accent = "theme"
    @AppStorage("accentHex") private var accentHex = "3B82F6"
    @AppStorage("bgHex") private var bgHex = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let _ = bgHex  // Redraws the intro if the background changes.
        let skin = Skin(theme: theme, accent: accent, hex: accentHex, scheme: scheme)
        ZStack {
            VStack(spacing: 0) {
                ZStack {
                    page(skin)
                        .id(model.page)
                        .transition(.asymmetric(
                            insertion: .modifier(active: PageShift(x: model.forward ? 44 : -44, amount: 1),
                                                 identity: PageShift(x: 0, amount: 0)),
                            removal: .opacity.animation(.linear(duration: 0.08))))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Footer(model: model, skin: skin, finish: leave)
            }
            .frame(width: Onboarding.size.width, height: Onboarding.size.height)
            .opacity(model.leaving ? 0 : 1)
            .scaleEffect(model.leaving ? 0.96 : 1)

            // Carries the eye across while the window grows into the app.
            AppIcon(side: 128)
                .scaleEffect(model.leaving ? 1 : 0.7)
                .opacity(model.leaving ? 1 : 0)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack(alignment: .top) {
                Backdrop(dark: skin.dark)
                LinearGradient(colors: [skin.card, skin.canvas], startPoint: .top, endPoint: .bottom)
                    .opacity(skin.tinted ? 0.97 : 0.78)
                Waves(skin: skin, page: model.page, arrived: model.arrived, leaving: model.leaving)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(skin.dark ? Color.white.opacity(0.15) : Color.black.opacity(0.1), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .environment(\.colorScheme, skin.dark ? .dark : .light)
        .tint(skin.accent)
        .onAppear { Theme.apply(); model.start(); model.arrived = true }
        .onDisappear { model.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            model.mods = []
        }
        .onReceive(NotificationCenter.default.publisher(for: .originHotKey)) { _ in
            if model.page == OnboardingModel.pageCount - 1 { withAnimation(Motion.select) { model.fired = true } }
        }
    }

    private func leave() {
        guard !model.leaving else { return }
        withAnimation(Motion.on ? .spring(response: 0.45, dampingFraction: 0.85) : nil) { model.leaving = true }
        finish()
    }

    @ViewBuilder private func page(_ skin: Skin) -> some View {
        switch model.page {
        case 0: WelcomePage(skin: skin)
        case 1: AppearancePage(skin: skin)
        case 2: PreferencesPage(model: model, skin: skin)
        case 3: PermissionsPage(model: model, skin: skin)
        case 4: AssistantPage(model: model, skin: skin)
        default: ReadyPage(model: model, skin: skin)
        }
    }
}

/// Behind-window blur with rounded corners. The mask also shapes the window's shadow.
private struct Backdrop: NSViewRepresentable {
    let dark: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        let radius: CGFloat = 16
        let mask = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        view.maskImage = mask
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = dark ? .hudWindow : .underWindowBackground
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    }
}

/// Layered paper waves in the theme's colours. They fill the top of the first page, then
/// settle along the bottom, where each page has room for them, and drift as you move on.
private struct Waves: View {
    let skin: Skin
    let page: Int
    let arrived: Bool
    let leaving: Bool

    /// -1 while hidden, otherwise the page. Every movement follows this.
    private var stage: Int { leaving || !arrived ? -1 : page }

    /// Height of the front wave at the left and right edges, for pages 2 to 5.
    private static let poses: [(CGFloat, CGFloat)] = [(58, 38), (36, 60), (62, 42), (42, 66)]

    var body: some View {
        ZStack {
            top(skin.extra.1, depth: 140, left: 0.86, right: 1.04, order: 0)
            top(skin.extra.0, depth: 112, left: 1.06, right: 0.78, order: 1)
            top(skin.accent, depth: 84, left: 0.8, right: 1.08, order: 2)
            bottom(skin.extra.1, raise: 18, shift: 0, travel: 1.3, order: 0)
            bottom(skin.extra.0, raise: 8, shift: 2.2, travel: 1.9, order: 1)
            bottom(skin.accent, raise: 0, shift: 4.1, travel: 2.5, order: 2)
        }
        .allowsHitTesting(false)
    }

    private func top(_ color: Color, depth: CGFloat, left: CGFloat, right: CGFloat, order: Int) -> some View {
        paper(Wave(left: left, right: right), color, strength: 0.92, shadow: 5)
            .frame(height: depth)
            .offset(y: stage == 0 ? 0 : -230)
            .frame(maxHeight: .infinity, alignment: .top)
            .animation(spring(order), value: stage)
    }

    // The layers travel at different speeds, which gives them depth.
    private func bottom(_ color: Color, raise: CGFloat, shift: CGFloat, travel: CGFloat, order: Int) -> some View {
        let pose = Self.poses[min(max(page - 1, 0), Self.poses.count - 1)]
        let swell = Swell(left: pose.0 + raise, right: pose.1 + raise, phase: shift + CGFloat(page) * travel)
        return paper(swell, color, strength: 0.55, shadow: -4)
            .offset(y: stage > 0 ? 0 : 200)
            .animation(spring(order), value: stage)
    }

    private func paper<S: Shape>(_ shape: S, _ color: Color, strength: Double, shadow: CGFloat) -> some View {
        ZStack {
            shape.fill(skin.card)
            shape.fill(LinearGradient(colors: [skin.vivid(color, turn: -0.07), skin.vivid(color, turn: 0.07)],
                                      startPoint: .leading, endPoint: .trailing))
                .opacity(strength)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(skin.dark ? 0.35 : 0.13), radius: 10, y: shadow)
    }

    private func spring(_ order: Int) -> Animation? {
        Motion.on ? .spring(response: 0.9, dampingFraction: 0.85).delay(Double(order) * 0.06) : nil
    }
}

private struct Wave: Shape {
    let left: CGFloat
    let right: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY - 40))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY - 40))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.height * right))
        path.addCurve(to: CGPoint(x: rect.minX, y: rect.height * left),
                      control1: CGPoint(x: rect.width * 0.68, y: rect.height * (right + 0.32)),
                      control2: CGPoint(x: rect.width * 0.34, y: rect.height * (left - 0.36)))
        path.closeSubpath()
        return path
    }
}

/// A wave along the bottom edge. Its heights and phase animate, so the crests roll between pages.
private struct Swell: Shape {
    var left: CGFloat
    var right: CGFloat
    var phase: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(phase, AnimatablePair(left, right)) }
        set {
            phase = newValue.first
            left = newValue.second.first
            right = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY + 40))
        for step in 0...80 {
            let t = CGFloat(step) / 80
            let height = left + (right - left) * t + 13 * sin(t * 2.4 * .pi + phase)
            path.addLine(to: CGPoint(x: rect.minX + rect.width * t, y: rect.maxY - height))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY + 40))
        path.closeSubpath()
        return path
    }
}

private struct AppIcon: View {
    let side: CGFloat

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable().interpolation(.high)
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.35), radius: 16, y: 10)
            .accessibilityHidden(true)
    }
}

/// The app icon rebuilt from vector shapes so that it can draw itself: the tile lands, the lens is
/// traced, the handle slides out and the dot drops in. Measurements are those of the 1024-point artwork.
private struct DrawnIcon: View {
    let side: CGFloat
    @StateObject private var drawn = Flag()

    var body: some View {
        let on = drawn.on || !Motion.on
        let u = side / 1024
        let metal = Color(white: 0.32)
        ZStack {
            RoundedRectangle(cornerRadius: 185 * u, style: .continuous)
                .fill(Color(red: 0.11, green: 0.11, blue: 0.133))
                .frame(width: 824 * u, height: 824 * u)
                .shadow(color: .black.opacity(0.35), radius: 16, y: 10)
                .scaleEffect(on ? 1 : 0.55)
                .opacity(on ? 1 : 0)
                .animation(.spring(response: 0.36, dampingFraction: 0.68).delay(0.12), value: drawn.on)

            Path { path in
                path.move(to: CGPoint(x: 630 * u, y: 630 * u))
                path.addLine(to: CGPoint(x: 750 * u, y: 750 * u))
            }
            .trim(from: 0, to: on ? 1 : 0)
            .stroke(metal, style: StrokeStyle(lineWidth: 118 * u, lineCap: .round))
            .opacity(on ? 1 : 0)
            .animation(.spring(response: 0.28, dampingFraction: 0.65).delay(0.72), value: drawn.on)

            // Traced clockwise from where the handle joins.
            Circle()
                .trim(from: 0, to: on ? 1 : 0)
                .stroke(metal, style: StrokeStyle(lineWidth: 101 * u))
                .frame(width: 443 * u, height: 443 * u)
                .rotationEffect(.degrees(45))
                .position(x: 466 * u, y: 466 * u)
                .animation(.timingCurve(0.6, 0, 0.2, 1, duration: 0.55).delay(0.24), value: drawn.on)

            // The light catching both edges of the lens.
            ZStack {
                rim(544 * u, [.white.opacity(0.9), .white.opacity(0.15), .white.opacity(0.4)], 7 * u)
                rim(342 * u, [.white.opacity(0.1), .white.opacity(0.2), .white.opacity(0.9)], 7 * u)
            }
            .position(x: 466 * u, y: 466 * u)
            .opacity(on ? 1 : 0)
            .animation(.easeOut(duration: 0.3).delay(0.72), value: drawn.on)

            Circle()
                .fill(Color(red: 1, green: 0.455, blue: 0.255))
                .frame(width: 224 * u, height: 224 * u)
                .scaleEffect(on ? 1 : 0.01)
                .opacity(on ? 1 : 0)
                .position(x: 466 * u, y: 466 * u)
                .animation(.spring(response: 0.3, dampingFraction: 0.55).delay(0.82), value: drawn.on)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
        .onAppear { drawn.on = true }
    }

    private func rim(_ diameter: CGFloat, _ colors: [Color], _ width: CGFloat) -> some View {
        Circle()
            .strokeBorder(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                          lineWidth: max(width, 0.75))
            .frame(width: diameter, height: diameter)
    }
}

// MARK: - Motion

private final class Flag: ObservableObject {
    @Published var on = false
}

/// Fades and slides a view up into place after a delay.
/// A new page slides in, coming into focus as it arrives.
private struct PageShift: ViewModifier {
    let x: CGFloat
    let amount: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(1 - 0.03 * amount)
            .blur(radius: Motion.on ? 6 * amount : 0)
            .offset(x: Motion.on ? x : 0)
            .opacity(1 - amount)
    }
}

private struct Entrance: ViewModifier {
    let delay: Double
    var scale: CGFloat = 1
    var rise: CGFloat = 10
    @StateObject private var shown = Flag()

    func body(content: Content) -> some View {
        let visible = shown.on || !Motion.on
        content
            .scaleEffect(visible ? 1 : scale)
            .offset(y: visible ? 0 : rise)
            .opacity(visible ? 1 : 0)
            .onAppear {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.75).delay(delay)) { shown.on = true }
            }
    }
}

private extension View {
    func entrance(_ delay: Double) -> some View { modifier(Entrance(delay: delay)) }
}

// MARK: - Shared pieces

private struct Header: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 26, weight: .bold, design: .rounded)).entrance(0.05)
            Text(subtitle).font(.system(size: 13)).foregroundStyle(Color.primary.opacity(0.7)).entrance(0.1)
        }
        .multilineTextAlignment(.center)
    }
}

private struct Badge: View {
    let symbol: String
    let color: Color
    var side: CGFloat = 32
    var filled = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.47, weight: .semibold))
            .foregroundStyle(filled ? Color.white : color)
            .shadow(color: .black.opacity(filled ? 0.35 : 0), radius: 1, y: 1)
            .frame(width: side, height: side)
            .background(color.opacity(filled ? 1 : 0.17), in: RoundedRectangle(cornerRadius: side * 0.28, style: .continuous))
    }
}

/// A raised tile with a soft shadow that deepens under the pointer.
private struct HoverCard: ViewModifier {
    let skin: Skin
    var lift = false
    @StateObject private var hover = Flag()

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .background {
                shape.fill(skin.card)
                    .shadow(color: .black.opacity(skin.dark ? (hover.on ? 0.45 : 0.3) : (hover.on ? 0.16 : 0.09)),
                            radius: hover.on ? 10 : 5, y: hover.on ? 5 : 2)
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(skin.dark ? 0.1 : 0.06), lineWidth: 1))
            .offset(y: lift && hover.on && Motion.on ? -2 : 0)
            .animation(Motion.fade, value: hover.on)
            .onHover { hover.on = $0 }
    }
}

// MARK: - Controls

/// A macOS push button: the default one is filled with the accent, the others are plain.
private struct PushButton: ButtonStyle {
    let skin: Skin
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, skin: skin, primary: primary)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let skin: Skin
        let primary: Bool
        @StateObject private var hover = Flag()

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            configuration.label
                .font(.system(size: 13, weight: primary ? .medium : .regular))
                .foregroundStyle(primary ? skin.onAccent : Color.primary)
                .padding(.horizontal, 14)
                .frame(minWidth: 68, minHeight: 28)
                .background {
                    ZStack {
                        shape.fill(primary ? skin.accent : skin.dark ? Color.white.opacity(0.13) : Color.white)
                        if primary {
                            shape.fill(LinearGradient(colors: [.white.opacity(0.17), .clear], startPoint: .top, endPoint: .bottom))
                        }
                    }
                    .compositingGroup()
                    .shadow(color: .black.opacity(skin.dark ? 0.35 : 0.2), radius: 1, y: 1)
                }
                .overlay(shape.strokeBorder(skin.dark ? Color.white.opacity(0.09) : Color.black.opacity(0.09), lineWidth: 0.5))
                .overlay(shape.fill(Color.black.opacity(configuration.isPressed ? 0.16 : 0)))
                .brightness(hover.on ? 0.035 : 0)
                .contentShape(shape)
                .onHover { hover.on = $0 }
        }
    }
}

/// A macOS switch that takes the theme's colour. The system one keeps the macOS accent.
private struct MacSwitch: ToggleStyle {
    let skin: Skin

    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(Motion.select) { configuration.isOn.toggle() }
        } label: {
            Capsule()
                .fill(configuration.isOn ? skin.accent : Color.primary.opacity(0.18))
                .overlay(Capsule().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                .frame(width: 34, height: 20)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).shadow(color: .black.opacity(0.3), radius: 1.5, y: 1).padding(2)
                }
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

// MARK: - Page 1: Welcome

private struct WelcomePage: View {
    let skin: Skin

    var body: some View {
        VStack(spacing: 0) {
            DrawnIcon(side: 80)
            Text("Welcome to Origin")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .padding(.top, 6)
                .entrance(0.33)
            Text("Find any file by where it came from.")
                .font(.system(size: 14))
                .foregroundStyle(Color.primary.opacity(0.75))
                .padding(.top, 6)
                .entrance(0.37)
            HStack(spacing: 10) {
                feature("link", "Know the source", "Search by website, sender or app.", 0, skin.vivid(skin.accent))
                feature("text.viewfinder", "Look inside", "Find text in documents and screenshots.", 1, skin.vivid(skin.extra.0))
                feature("bolt.fill", "Summon anywhere", "Press \(Shortcut.quick.label) in any app.", 2, skin.vivid(skin.extra.1))
            }
            .padding(.top, 18)
            .padding(.horizontal, 28)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 8) {
                extra("chart.line.uptrend.xyaxis", "Learns what you open")
                extra("line.3.horizontal.decrease.circle", "Filter by any file type")
                extra("keyboard", "Your own shortcuts")
                extra("sparkles", "Ask your files")
                extra("lock", "Private Vault")
                extra("square.on.square", "Duplicate Cleaner")
            }
            .padding(.top, 14)
            .padding(.horizontal, 32)
            .entrance(0.7)
        }
    }

    private func extra(_ symbol: String, _ title: String) -> some View {
        Label(title, systemImage: symbol).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
    }

    private func feature(_ symbol: String, _ title: String, _ detail: String, _ index: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Badge(symbol: symbol, color: color, filled: true)
            Text(title).font(.system(size: 13, weight: .semibold)).padding(.top, 2)
            Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
        .modifier(HoverCard(skin: skin, lift: true))
        .entrance(0.45 + Double(index) * 0.08)
    }
}

// MARK: - Page 2: Appearance

private struct AppearancePage: View {
    let skin: Skin
    @AppStorage("theme") private var theme = "system"
    @AppStorage("accent") private var accent = "theme"

    var body: some View {
        VStack(spacing: 18) {
            Header(title: "Make it yours", subtitle: "Changes apply as you pick them.")
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 8), count: 6), spacing: 8) {
                ForEach(Array(Theme.all.enumerated()), id: \.element.id) { i, look in
                    Button { Theme.choose(look) } label: {
                        ThemePreview(look: look, selected: theme == look.id, ring: skin.accent)
                    }
                    .buttonStyle(.plain)
                    .entrance(0.12 + Double(i) * 0.025)
                }
            }
            HStack(spacing: 8) {
                Text("Accent").font(.system(size: 12, weight: .semibold)).padding(.trailing, 4)
                ForEach(Theme.accents, id: \.0) { item in
                    let color = item.0 == "theme" ? skin.themeColor : item.1
                    Button { accent = item.0 } label: {
                        Circle().fill(color).frame(width: 18, height: 18)
                            .padding(3)
                            .overlay(Circle().strokeBorder(accent == item.0 ? color : .clear, lineWidth: 2))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(item.0 == "system" ? "Same as macOS" : item.0.capitalized)
                }
            }
            .entrance(0.32)
        }
    }
}

// MARK: - Page 3: Preferences

private struct PreferencesPage: View {
    @ObservedObject var model: OnboardingModel
    let skin: Skin

    @AppStorage("animations") private var animations = true
    @AppStorage("mediaSearch") private var mediaSearch = false
    @AppStorage("rememberActivity") private var remember = false
    @AppStorage("showSidebar") private var showSidebar = true
    @AppStorage("showPreview") private var showPreview = true
    @AppStorage("smoothCaret") private var smoothCaret = false
    @AppStorage("showIcons") private var showIcons = true

    private var login: Binding<Bool> {
        Binding(get: { model.launchAtLogin }, set: { enabled in
            do {
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                model.launchAtLogin = enabled
            } catch {
                model.launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        })
    }

    var body: some View {
        VStack(spacing: 16) {
            Header(title: "Choose your settings", subtitle: "You can change all of these later in Settings.")
            LazyVGrid(columns: [GridItem(.fixed(300), spacing: 10), GridItem(.fixed(300), spacing: 10)], spacing: 8) {
                row("power", "Open at login", "Ready whenever your Mac is", login, 0)
                row("sparkles", "Animations", "Smooth motion", $animations, 1)
                row("photo.on.rectangle", "Search media", "Inside images, audio, video", $mediaSearch, 2)
                row("clock.arrow.circlepath", "Remember activity", "Which app was in front", $remember, 3)
                row("sidebar.left", "Sources sidebar", "Filter by where files came from", $showSidebar, 4)
                row("sidebar.right", "Preview pane", "See a file before opening it", $showPreview, 5)
                row("character.cursor.ibeam", "Smooth caret", "The cursor glides as you type", $smoothCaret, 6)
                row("photo", "File icons", "Thumbnails in the results", $showIcons, 7)
            }
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String,
                     _ value: Binding<Bool>, _ index: Int) -> some View {
        HStack(spacing: 10) {
            Badge(symbol: symbol, color: skin.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: value).labelsHidden().toggleStyle(MacSwitch(skin: skin))
        }
        .padding(.horizontal, 10)
        .frame(height: 52)
        .modifier(HoverCard(skin: skin))
        .entrance(0.12 + Double(index) * 0.05)
    }
}

// MARK: - Page 4: Permissions

private struct PermissionsPage: View {
    @ObservedObject var model: OnboardingModel
    let skin: Skin

    var body: some View {
        VStack(spacing: 10) {
            Header(title: "Permissions", subtitle: "All optional. Your files stay on this Mac.")
            VStack(spacing: 8) {
                row("externaldrive.fill", "Full Disk Access", "Recommended. Search every folder.",
                    model.diskAccess, 0, allow: model.allowDisk)
                row("filemenu.and.selection", "Accessibility", "Search menus and read window titles.",
                    model.accessibility, 1, allow: model.allowAccessibility)
                row("waveform", "Speech Recognition", "Transcribe audio and video on this Mac.",
                    model.speech == .authorized, 2, allow: model.allowSpeech)
            }
            .frame(width: 540)
            VStack(spacing: 4) {
                if model.asked {
                    Text("Switch Origin on in System Settings. Already on? Remove it with −, add it again, then reopen.")
                        .foregroundStyle(Color.primary.opacity(0.85))
                    Button("Reopen Origin") { AccessStatus.relaunch() }
                        .buttonStyle(PushButton(skin: skin))
                } else {
                    Text("For browser tabs, macOS asks separately the first time, once per browser.")
                        .foregroundStyle(Color.primary.opacity(0.85))
                }
            }
            .font(.system(size: 11))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(skin.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .entrance(0.42)
            Label("Heads up: the first indexing takes a while and your Mac may get hot.", systemImage: "thermometer.medium")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.orange)
                .entrance(0.5)
        }
        // A moment for the page to appear before macOS puts its prompts over it.
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { model.requestAccess() } }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String,
                     _ granted: Bool, _ index: Int, allow: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Badge(symbol: symbol, color: skin.accent, side: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.green)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Button("Allow…", action: allow).buttonStyle(PushButton(skin: skin))
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 52)
        .modifier(HoverCard(skin: skin))
        .animation(Motion.select, value: granted)
        .entrance(0.16 + Double(index) * 0.08)
    }
}

// MARK: - Page 5: Local model

private struct AssistantPage: View {
    @ObservedObject var model: OnboardingModel
    let skin: Skin

    var body: some View {
        VStack(spacing: 10) {
            if model.wantsAnswers {
                Header(title: "Written answers", subtitle: "Optional. Skip it and Origin asks when you first need one.")
                AssistantSetup(tint: skin.accent)
                    .frame(width: 540)
                Button("Back to Smart Search") { model.wantsAnswers = false }
                    .buttonStyle(PushButton(skin: skin))
            } else {
                Header(title: "Smarter search", subtitle: "Optional. Describe a file in your own words. Press Continue to skip.")
                EmbedderSetup(tint: skin.accent)
                    .frame(width: 500)
                    .entrance(0.16)
                Button("Also Want Written Answers? Set Up Qwen…") { model.wantsAnswers = true }
                    .buttonStyle(PushButton(skin: skin))
            }
        }
    }
}

// MARK: - Page 6: Ready

private struct ReadyPage: View {
    @ObservedObject var model: OnboardingModel
    let skin: Skin

    var body: some View {
        VStack(spacing: 22) {
            Header(title: model.fired ? "That's it" : "Try your shortcut",
                   subtitle: model.fired ? "Origin is one shortcut away." : "Press \(Shortcut.open.label). You can change it in Settings.")
            HStack(spacing: 12) {
                ForEach(Shortcut.open.caps, id: \.0) { glyph, name, flag in
                    key(glyph, name, model.fired || flag.map { model.mods.contains($0) } == true)
                }
            }
            .entrance(0.18)
            HStack(spacing: 10) {
                Badge(symbol: "bolt.fill", color: skin.accent, side: 28)
                Text("Quick search from any app").font(.system(size: 12.5, weight: .medium))
                Text("\(Shortcut.quick.label)").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).frame(height: 44)
            .modifier(HoverCard(skin: skin))
            .entrance(0.28)
        }
    }

    private func key(_ glyph: String, _ name: String, _ down: Bool) -> some View {
        VStack(spacing: 4) {
            Text(glyph).font(.system(size: 30, weight: .medium, design: .rounded)).lineLimit(1).minimumScaleFactor(0.4)
            Text(name).font(.system(size: 11))
        }
        .foregroundStyle(down ? skin.onAccent : Color.primary)
        .frame(width: 86, height: 86)
        .background(down ? skin.accent : skin.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: down ? 1 : 4, y: down ? 1 : 4)
        .offset(y: down ? 3 : 0)
        .animation(Motion.select, value: down)
    }
}

// MARK: - Footer

private struct Footer: View {
    @ObservedObject var model: OnboardingModel
    let skin: Skin
    let finish: () -> Void

    private var last: Bool { model.page == OnboardingModel.pageCount - 1 }
    private var version: String {
        "v" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
    }

    var body: some View {
        ZStack {
            HStack(spacing: 6) {
                ForEach(0..<OnboardingModel.pageCount, id: \.self) { i in
                    Button { model.go(to: i) } label: {
                        Capsule().fill(i == model.page ? skin.accent : Color.primary.opacity(0.2))
                            .frame(width: i == model.page ? 18 : 6, height: 6)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Page \(i + 1)")
                }
            }
            HStack(spacing: 10) {
                if !last {
                    Button("Skip", action: finish).buttonStyle(.plain)
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Text(version).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if model.page > 0 {
                    Button("Back") { model.go(to: model.page - 1) }.buttonStyle(PushButton(skin: skin))
                }
                Button {
                    if last { finish() } else { model.go(to: model.page + 1) }
                } label: {
                    HStack(spacing: 8) {
                        Text(model.page == 0 ? "Get Started" : last ? "Start Searching" : "Continue")
                        Text("↩").opacity(0.65)
                    }
                }
                .buttonStyle(PushButton(skin: skin, primary: true))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 62)
        // A rule only on the first page; elsewhere the waves mark off the footer.
        .overlay(alignment: .top) { Color.primary.opacity(model.page == 0 ? 0.08 : 0).frame(height: 1) }
    }
}

// MARK: - Preview

struct OnboardingView_Previews: PreviewProvider {
    static var previews: some View {
        OnboardingView(finish: {}).preferredColorScheme(.dark).previewDisplayName("Dark")
        OnboardingView(finish: {}).preferredColorScheme(.light).previewDisplayName("Light")
    }
}
