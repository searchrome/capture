import SwiftUI

@MainActor
struct CreditsSettingsView: View {
    @ObservedObject var settings: AppSettings
    @State private var connected = false
    @State private var status = ""
    @State private var openingBrowser = false
    @State private var work: Task<Void, Never>?
    @State private var manualToken = ""
    @State private var manualExpanded = false

    private let topUp = URL(string: "https://cookthisapp.com/settings/llm-credits")!

    var body: some View {
        Group { card }
            .task(id: settings.useOpenRouter) { if !settings.useOpenRouter { await refresh() } }
            .onDisappear { work?.cancel() }
    }

    @ViewBuilder
    private var card: some View {
        if settings.useOpenRouter {
            Text("OpenRouter is active. Switch it off under Developer to use AI Credits.")
        } else {
            if let balance = settings.creditsBalance, let amount = Double(balance), amount.isFinite {
                Text(amount <= 0 ? "You’re out of credits." : "Connected · \(amount.formatted(.currency(code: "USD"))) left")
            } else {
                Text(connected ? "Connected with CookThisApp" : "Sign in with CookThisApp to use AI without an API key.")
            }
            Text("AI actions send selected images or text and chat messages through CookThisApp.")
                .font(.caption).foregroundStyle(.secondary)
            if let work {
                Text(openingBrowser ? "Waiting for you to finish in the browser…" : "Connecting…")
                Button("Cancel") { work.cancel() }
            } else {
                HStack {
                    Button(connected ? "Reconnect with CookThisApp" : "Connect with CookThisApp", action: connect)
                    if connected {
                        Link("Buy more", destination: topUp)
                        Button("Refresh balance") { Task { await refresh() } }
                        Button("Disconnect", action: disconnect)
                    }
                }
                DisclosureGroup("Use a CookThisApp token", isExpanded: $manualExpanded) {
                    SecureField("Buyer token", text: $manualToken)
                    Button("Connect") {
                        let token = manualToken.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { await store(token) }
                    }
                    .disabled(manualToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
        }
    }

    private func connect() {
        let slug = settings.creditsSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !slug.isEmpty else {
            status = "Enter the CookThisApp listing slug under Developer to enable browser sign-in."
            return
        }
        status = ""
        openingBrowser = true
        work = Task {
            defer { work = nil; openingBrowser = false }
            do {
                let token = try await CreditsAuthorization().connect(slug: slug)
                try Task.checkCancellation()
                openingBrowser = false
                await store(token)
            } catch is CancellationError {
                status = "Connection cancelled."
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func store(_ token: String) async {
        do {
            try Keychain.save(token, account: .cookCredits)
            manualToken = ""
            settings.apiKeyRequired = false
            connected = true
            await refresh()
        } catch { status = error.localizedDescription }
    }

    private func refresh() async {
        do {
            guard let token = try Keychain.read(.cookCredits), !token.isEmpty else {
                connected = false
                return
            }
            connected = true
            settings.creditsBalance = try await LLMClient(credits: true).balance()
            status = ""
        } catch { status = error.localizedDescription }
    }

    private func disconnect() {
        do {
            try Keychain.delete(.cookCredits)
            settings.creditsBalance = nil
            connected = false
            status = ""
        } catch { status = error.localizedDescription }
    }
}
