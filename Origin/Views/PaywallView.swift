import AppKit
import SwiftUI

struct PaywallView: View {
    @ObservedObject var license: LicenseManager
    @StateObject private var form = PaywallForm()

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)

            Text("Your free trial has ended")
                .font(.title2.weight(.semibold))

            Text("Your files are untouched. Unlock Origin to find them by the site they came from again.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            Button("Buy Origin") {
                NSWorkspace.shared.open(Config.purchaseURL)
            }
            .buttonStyle(Prominent())
            .controlSize(.large)

            Divider().frame(width: 260).padding(.vertical, 4)

            Text("Already bought it? Paste your license key:")
                .font(.callout)

            HStack {
                TextField("License key", text: $form.key)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 320)
                Button("Activate") {
                    form.message = license.activate(form.key) ?? ""
                }
            }

            if !form.message.isEmpty {
                Text(form.message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(32)
        .buttonStyle(Secondary())
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

final class PaywallForm: ObservableObject {
    @Published var key = ""
    @Published var message = ""
}
