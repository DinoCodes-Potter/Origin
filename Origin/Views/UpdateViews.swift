import AppKit
import SwiftUI

/// Watches for new versions and asks before installing one.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    @Published var every = UpdateFrequency(rawValue: UserDefaults.standard.object(forKey: "updateEvery") as? Int ?? 86400) ?? .daily {
        didSet { UserDefaults.standard.set(every.rawValue, forKey: "updateEvery") }
    }
    @Published private(set) var available: Release?
    @Published private(set) var status: String?
    @Published private(set) var busy = false

    let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    private var timer: Timer?
    private var window: NSWindow?

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            Task { @MainActor in Updater.shared.tick() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self.tick() }
    }

    private func tick() {
        guard every != .never, Onboarding.completed, !busy,
              Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: "updateChecked") >= Double(every.rawValue)
        else { return }
        check(asked: false)
    }

    /// `asked` means the person pressed the button, so they always hear the answer.
    func check(asked: Bool) {
        guard !busy else { return }
        busy = true
        if asked { status = "Checking…" }
        Task {
            defer { busy = false }
            do {
                let release = try await Update.fetch(since: current)
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "updateChecked")
                guard Update.isNewer(release.version, than: current) else {
                    available = nil
                    status = "You have the latest version."
                    if asked { show() }
                    return
                }
                available = release
                status = "Origin \(release.version) is available."
                // Closing the window means "not now": don't bring it back for a day.
                let put = UserDefaults.standard.double(forKey: "updatePutOff")
                if asked || UserDefaults.standard.string(forKey: "updateSeen") != release.version
                    || Date().timeIntervalSince1970 - put > 86400 {
                    UserDefaults.standard.set(release.version, forKey: "updateSeen")
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "updatePutOff")
                    show()
                }
            } catch {
                if asked {
                    status = (error as? Update.Failure)?.message ?? error.localizedDescription
                    show()
                }
            }
        }
    }

    func install() {
        guard !busy, let release = available else { return }
        let app = Bundle.main.bundleURL
        // Run from the disk image, or from a place that can't be written: hand over to the download page.
        guard !app.path.contains("/AppTranslocation/"), !app.path.hasPrefix("/Volumes/"),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path),
              let source = release.files[Update.imageName], let sums = release.files["SHA256SUMS.txt"] else {
            status = "Origin can't update itself from here. Opening the download page."
            NSWorkspace.shared.open(release.page)
            return
        }
        busy = true
        status = "Downloading Origin \(release.version)…"
        let identifier = Bundle.main.bundleIdentifier ?? ""
        let key = Bundle.main.object(forInfoDictionaryKey: "OriginUpdateKey") as? String
        Task {
            do {
                let (file, response) = try await URLSession.shared.download(from: source)
                defer { try? FileManager.default.removeItem(at: file) }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Update.Failure(message: "The download was refused.") }
                let (list, _) = try await URLSession.shared.data(from: sums)
                var signature: Data?
                if let url = release.files["SHA256SUMS.txt.sig"] { signature = try await URLSession.shared.data(from: url).0 }
                status = "Installing…"
                let signed = signature
                try await Task.detached {
                    let image = file.appendingPathExtension("dmg")
                    try FileManager.default.moveItem(at: file, to: image)
                    defer { try? FileManager.default.removeItem(at: image) }
                    try Update.verify(image: Data(contentsOf: image, options: .mappedIfSafe), name: Update.imageName,
                                      sums: list, signature: signed, key: key)
                    try Update.install(image: image, over: app, identifier: identifier, version: release.version)
                }.value
                relaunch(app)
            } catch {
                busy = false
                status = (error as? Update.Failure)?.message ?? error.localizedDescription
            }
        }
    }

    private func relaunch(_ app: URL) {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"",
                            "sh", "\(ProcessInfo.processInfo.processIdentifier)", app.path]
        try? waiter.run()
        NSApp.terminate(nil)
    }

    func show() {
        if window == nil {
            let new = NSWindow(contentViewController: NSHostingController(rootView: UpdateView().themedWindow()))
            new.title = "Software Update"
            new.styleMask = [.titled, .closable]
            new.isReleasedWhenClosed = false
            new.center()
            window = new
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func later() { window?.close() }
}

private struct UpdateView: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let release = updater.available {
                Text("Update available: Origin \(release.version)").font(.headline)
                Text("You have \(updater.current).").foregroundStyle(.secondary)
                ScrollView {
                    Text(release.notes).font(.callout).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 160)
                if updater.busy {
                    HStack { ProgressView().controlSize(.small); Text(updater.status ?? "") }
                } else {
                    if let status = updater.status { Text(status).font(.caption).foregroundStyle(.secondary) }
                    HStack {
                        Link("Download Page", destination: release.page).font(.caption)
                        Spacer()
                        Button("Later") { updater.later() }
                        Button("Update Now") { updater.install() }.keyboardShortcut(.defaultAction)
                    }
                }
            } else {
                Text(updater.status ?? "").font(.headline)
                HStack { Spacer(); Button("Close") { updater.later() } }
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}

/// The part of Settings about new versions.
struct UpdateSettings: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Section("Updates") {
            Picker("Check for updates", selection: $updater.every) {
                ForEach(UpdateFrequency.allCases) { Text($0.title).tag($0) }
            }
            HStack {
                Text(updater.status ?? "Version \(updater.current)").foregroundStyle(.secondary)
                Spacer()
                if updater.available != nil {
                    Button("Update Now…") { updater.show() }
                }
                Button("Check Now") { updater.check(asked: true) }.disabled(updater.busy)
            }
            Text("Checking contacts GitHub. Nothing about you or your files is sent, and nothing installs unless you choose Update Now.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
