import AppKit
import SwiftUI

// No @State, so it still builds with only Apple's Command Line Tools.

/// Choosing how precise the model is, and downloading it. Shared by the intro, Settings and the Ask window.
struct AssistantSetup: View {
    @ObservedObject private var assistant = Assistant.shared
    @ObservedObject private var embedder = Embedder.shared
    @ObservedObject private var own = LocalAI.shared
    let tint: Color

    init(tint: Color = .accentColor) { self.tint = tint }

    private var installedMemory: String {
        ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory)
    }

    var body: some View {
        VStack(spacing: 10) {
            if own.answerModel.isEmpty { builtIn }
            OwnModelPicker(label: "Or answer with your own model", chosen: $own.answerModel)
        }
    }

    @ViewBuilder private var builtIn: some View {
        if !Assistant.supported {
            Text("Origin's own model needs a Mac with Apple silicon.").font(.callout).foregroundStyle(.secondary)
        } else {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    ForEach(Precision.allCases) { card($0) }
                }
                Text("Higher precision is more accurate and uses more RAM. It also stays loaded longer, so follow-up questions start faster, though each answer is written a little more slowly. This Mac has \(installedMemory).")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                action
                if let problem = assistant.problem {
                    Text(problem).font(.caption).foregroundStyle(.red)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func card(_ p: Precision) -> some View {
        let on = assistant.precision == p
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button { assistant.precision = p } label: {
            VStack(spacing: 3) {
                Text(p.title).font(.system(size: 13, weight: .semibold))
                Text("about \(p.memory) RAM").font(.system(size: 12))
                Text(assistant.installed.contains(p) ? "Downloaded" : "\(p.download) download")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Text(p.note).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.vertical, 9).frame(maxWidth: .infinity)
            .background(on ? tint.opacity(0.15) : Color.primary.opacity(0.05), in: shape)
            .overlay(shape.strokeBorder(on ? tint : Color.primary.opacity(0.1), lineWidth: on ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        // One download at a time.
        .disabled(assistant.downloading != nil)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var action: some View {
        if let wanted = assistant.downloading {
            HStack(spacing: 10) {
                ProgressView(value: assistant.progress ?? 0) {
                    Text("Downloading \(wanted.title)… it carries on if you close this window.").font(.caption)
                }
                Button("Cancel") { assistant.cancel() }
            }
        } else if assistant.ready {
            HStack(spacing: 10) {
                Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("Delete This Download") { assistant.remove() }
            }
        } else {
            Button("Download \(assistant.precision.title) (\(assistant.precision.download))") { assistant.install() }
                .buttonStyle(.borderedProminent)
                .disabled(embedder.progress != nil)
        }
    }
}

/// Picking a model the person already runs. An empty name means none.
struct OwnModelPicker: View {
    @ObservedObject private var own = LocalAI.shared
    let label: String
    @Binding var chosen: String

    var body: some View {
        DisclosureGroup(label + (chosen.isEmpty ? "" : ": \(chosen)")) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("Server address", text: $own.server).textFieldStyle(.roundedBorder)
                    Button("Find Models") { own.refresh() }
                }
                Picker("Model", selection: $chosen) {
                    Text("None").tag("")
                    if !chosen.isEmpty, !own.found.contains(chosen) { Text(chosen).tag(chosen) }
                    ForEach(own.found, id: \.self) { Text($0).tag($0) }
                }
                if let note = own.note { Text(note).foregroundStyle(.secondary) }
                if !chosen.isEmpty, chosen == LocalAI.embedder, let problem = own.searchProblem {
                    Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text("Works with Ollama (port 11434), LM Studio (1234) and other servers on this Mac. Your files stay on it.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 4)
        }
        .font(.caption)
    }
}

/// Choosing and downloading a search model. Shared by the intro and Settings.
struct EmbedderSetup: View {
    @ObservedObject private var embedder = Embedder.shared
    @ObservedObject private var assistant = Assistant.shared
    let tint: Color

    init(tint: Color = .accentColor) { self.tint = tint }

    var body: some View {
        VStack(spacing: 6) {
            if !Assistant.supported {
                Text("Needs a Mac with Apple silicon. Search keeps using Apple's built-in models.")
            } else {
                ForEach(EmbeddingModel.allCases) { row($0) }
                action
                Text("Ranked from fastest to most accurate. Bigger models use more RAM.")
                    .foregroundStyle(.secondary)
            }
            OwnModelPicker(label: "Or search with your own embedding model", chosen: Binding(
                get: { embedder.choice == .custom ? LocalAI.embedder ?? "" : "" },
                set: { embedder.useOwn($0) }))
            Text("Changing or deleting a model does not re-index your files. Only the meaning data is redone, from text already stored.")
                .foregroundStyle(.secondary)
            if let updating = embedder.updating { Text(updating).foregroundStyle(.secondary) }
            if let problem = embedder.problem { Text(problem).foregroundStyle(.red) }
        }
        .font(.caption)
    }

    private func row(_ model: EmbeddingModel) -> some View {
        let on = embedder.choice == model
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button { embedder.choice = model } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? tint : Color.secondary)
                Text(model.title).fontWeight(.semibold)
                Text(model.note).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Text(embedder.installed.contains(model) ? "Downloaded" : model.size).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).frame(height: 28)
            .background(on ? tint.opacity(0.14) : Color.primary.opacity(0.05), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(embedder.downloading != nil)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var action: some View {
        if let wanted = embedder.downloading {
            HStack(spacing: 10) {
                ProgressView(value: embedder.progress ?? 0) { Text("Downloading \(wanted.title)… it carries on if you move on.") }
                Button("Cancel") { embedder.cancel() }
            }
        } else if embedder.choice == .custom {
            Toggle("Use for AI search", isOn: $embedder.on).toggleStyle(.switch).controlSize(.mini)
        } else if embedder.installed.contains(embedder.choice) {
            HStack(spacing: 10) {
                Toggle("Use for AI search", isOn: $embedder.on)
                    .toggleStyle(.switch).controlSize(.mini)
                    .help("Off: search goes back to Apple's built-in models. The download is kept.")
                if embedder.choice == .gemma && !embedder.media {
                    Button("Add Pictures and Sound (555 MB)") { embedder.install() }
                        .disabled(assistant.downloading != nil)
                }
                Button("Delete This Download") { embedder.remove() }
            }
        } else {
            Button("Download \(embedder.choice.title) (\(embedder.choice.size))") { embedder.install() }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.downloading != nil)
        }
    }
}

enum AskWindow {
    private static var window: NSWindow?

    static func skip() {
        window?.close()
        AppController.shared.showSearch()
    }

    static func show(_ question: String = "") {
        let assistant = Assistant.shared
        if !question.isEmpty { assistant.question = question }
        if window == nil {
            let host = NSHostingController(rootView: AskView().themedWindow())
            host.sizingOptions = []
            let new = NSWindow(contentViewController: host)
            new.title = "Ask Your Files"
            new.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            new.isReleasedWhenClosed = false
            new.setContentSize(NSSize(width: 560, height: 520))
            new.center()
            window = new
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct AskView: View {
    @ObservedObject private var assistant = Assistant.shared
    @ObservedObject private var own = LocalAI.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !assistant.ready {
                Spacer()
                Text("A written answer needs the Qwen model or one of your own. It's optional: skip it and search still finds your files.")
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                AssistantSetup()
                Button("Skip for Now") { AskWindow.skip() }
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                conversation
            }
        }
        .padding(18)
        .frame(minWidth: 460, maxWidth: .infinity, minHeight: 380, maxHeight: .infinity)
    }

    @ViewBuilder private var conversation: some View {
        HStack {
            TextField("Ask a question about your files", text: $assistant.question)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10).frame(height: 28)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .onSubmit { assistant.ask() }
            if assistant.working != nil {
                Button("Stop") { assistant.stop() }
            } else {
                Button("Ask") { assistant.ask() }.disabled(assistant.question.isEmpty)
            }
        }
        if let working = assistant.working {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(working).font(.caption).foregroundStyle(.secondary)
            }
        }
        if let problem = assistant.problem {
            Text(problem).font(.callout).foregroundStyle(.red)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(assistant.answer).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !assistant.cited.isEmpty {
                    Text("Read from").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(assistant.cited) { source in
                        Button { NSWorkspace.shared.open(URL(fileURLWithPath: source.path)) } label: {
                            Text("[\(source.number)] \((source.path as NSString).lastPathComponent) · \(source.place)")
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .buttonStyle(.link)
                        .help(source.path)
                        .contextMenu {
                            Button("Show in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: source.path)])
                            }
                        }
                    }
                }
            }
        }
        HStack {
            Text(own.answerModel.isEmpty ? "\(assistant.precision.title) precision. A small model can be wrong: check the sources."
                 : "\(own.answerModel). A model can be wrong: check the sources.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            if assistant.loaded {
                Button("Free Memory Now") { assistant.stop() }
            }
        }
    }
}
