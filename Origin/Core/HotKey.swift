import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A system-wide keyboard shortcut. Needs no permissions.
final class HotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    fileprivate let action: () -> Void
    fileprivate let id: UInt32
    /// False when macOS refused the combination, usually because another app holds it.
    private(set) var ok = false

    init(keyCode: UInt32, modifiers: UInt32, id: UInt32 = 1, action: @escaping () -> Void) {
        self.action = action
        self.id = id

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let userData = userData else { return noErr }
                let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
                var pressed = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                // Every HotKey has a handler, so pass on presses that belong to another one.
                guard pressed.id == hotKey.id else { return OSStatus(eventNotHandledErr) }
                DispatchQueue.main.async { hotKey.action() }
                return noErr
            },
            1,
            &spec,
            selfPointer,
            &handlerRef
        )

        let identifier = EventHotKeyID(signature: OSType(0x53485348), id: id)
        ok = noErr == RegisterEventHotKey(keyCode, modifiers, identifier, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    deinit {
        if let ref = hotKeyRef { UnregisterEventHotKey(ref) }
        if let ref = handlerRef { RemoveEventHandler(ref) }
    }
}

/// A shortcut the person chose, stored as "keyCode,carbonModifiers,keyName".
struct Shortcut: Equatable {
    let code, mods: UInt32
    let key: String

    static var open: Shortcut {
        saved("openShortcut") ?? Shortcut(code: UInt32(kVK_ANSI_O), mods: UInt32(controlKey | optionKey), key: "O")
    }
    static var quick: Shortcut {
        // Honours the choice made with the old two-option picker.
        let old = UserDefaults.standard.string(forKey: "quickKey") == "shiftCommand"
        return saved("quickShortcut") ?? Shortcut(code: UInt32(kVK_Space), mods: UInt32(old ? shiftKey | cmdKey : controlKey | optionKey), key: "Space")
    }
    private static func saved(_ name: String) -> Shortcut? {
        let p = (UserDefaults.standard.string(forKey: name) ?? "").split(separator: ",", maxSplits: 2).map(String.init)
        guard p.count == 3, let code = UInt32(p[0]), let mods = UInt32(p[1]) else { return nil }
        return Shortcut(code: code, mods: mods, key: p[2])
    }
    var stored: String { "\(code),\(mods),\(key)" }

    private static let table: [(Int, NSEvent.ModifierFlags, String, String)] = [
        (controlKey, .control, "⌃", "control"), (optionKey, .option, "⌥", "option"),
        (shiftKey, .shift, "⇧", "shift"), (cmdKey, .command, "⌘", "command")]
    private var held: [(Int, NSEvent.ModifierFlags, String, String)] { Self.table.filter { mods & UInt32($0.0) != 0 } }
    var label: String { held.map { $0.2 }.joined() + key }
    /// Key caps for the intro: glyph, name, and the modifier that lights it.
    var caps: [(String, String, NSEvent.ModifierFlags?)] {
        held.map { ($0.2, $0.3, Optional($0.1)) } + [(key, "key", nil)]
    }

    init(code: UInt32, mods: UInt32, key: String) { self.code = code; self.mods = mods; self.key = key }

    /// Nil unless the press holds ⌃, ⌥ or ⌘, or is a function key, so plain typing is never taken.
    init?(event: NSEvent) {
        let special: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        let functions = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                         kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19]
        let number = Int(event.keyCode)
        let f = functions.firstIndex(of: number)
        let flags = event.modifierFlags
        guard f != nil || !flags.intersection([.command, .option, .control]).isEmpty else { return nil }
        let name = f.map { "F\($0 + 1)" } ?? special[number] ?? (event.characters(byApplyingModifiers: []) ?? "").uppercased()
        guard !name.isEmpty else { return nil }
        self.init(code: UInt32(number), mods: UInt32(Self.table.filter { flags.contains($0.1) }.reduce(0) { $0 | $1.0 }), key: name)
    }
}

/// Click, then press the new combination. Esc cancels.
struct ShortcutRecorder: View {
    let title: String
    let quick: Bool

    final class Recorder: ObservableObject {
        static var active = false
        @Published var recording = false
        @Published var problem = ""
        var monitor: Any?

        func start(quick: Bool) {
            guard !Self.active else { return }
            Self.active = true
            recording = true
            problem = ""
            AppController.shared.releaseKeys()  // Otherwise the current shortcuts fire instead of being recorded.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if Int(event.keyCode) == kVK_Escape, event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                    self.stop()
                } else if let new = Shortcut(event: event) {
                    let other = quick ? Shortcut.open : Shortcut.quick
                    if new.code == other.code && new.mods == other.mods { self.problem = "Already used by the other shortcut" }
                    else {
                        let name = quick ? "quickShortcut" : "openShortcut"
                        let before = UserDefaults.standard.string(forKey: name)
                        UserDefaults.standard.set(new.stored, forKey: name)
                        self.stop()
                        if !AppController.shared.registerKeys() {
                            UserDefaults.standard.set(before, forKey: name)
                            AppController.shared.registerKeys()
                            self.problem = "\(new.label) is taken by another app"
                        }
                    }
                } else { self.problem = "Include ⌃, ⌥ or ⌘" }
                return nil
            }
        }

        func stop() {
            guard recording else { return }
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            recording = false
            Self.active = false
            AppController.shared.registerKeys()
        }
    }

    @StateObject private var state = Recorder()
    @AppStorage("openShortcut") private var openStored = ""
    @AppStorage("quickShortcut") private var quickStored = ""

    var body: some View {
        LabeledContent(title) {
            HStack {
                Text(state.problem).font(.caption).foregroundStyle(.secondary)
                Button(state.recording ? "Press keys…" : (quick ? Shortcut.quick : Shortcut.open).label) {
                    state.recording ? state.stop() : state.start(quick: quick)
                }
            }
        }
        .onDisappear { state.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in state.stop() }
    }
}
