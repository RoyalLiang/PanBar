import SwiftUI

/// Mounted only when the user explicitly selects remote analysis.
struct RemoteModelSettings: View {
    @Binding var selection: RemoteProfile?
    var preferredID: UUID? = nil
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var profiles: [RemoteProfile] = []
    @State private var editing: ProfileDraft?
    @State private var confirmDelete = false
    @State private var problem: String?
    @State private var loaded = false
    @State private var tested = false
    @State private var test: Task<Void, Never>?

    var body: some View {
        Section(L("remote.config")) {
            if loaded {
                if let profile = selection {
                    Picker(L("remote.profile"), selection: currentID) {
                        ForEach(profiles) { item in
                            Text(verbatim: item.label).tag(item.id as UUID?)
                        }
                    }
                    Text(verbatim: profile.api.title + " · " + profile.endpoint.absoluteString)
                        .font(.caption).textSelection(.enabled).foregroundColor(.secondary)
                    HStack {
                        Button(L("action.add")) { editing = ProfileDraft() }
                        Button(L("action.edit")) { editing = ProfileDraft(profile) }
                        Button(L("action.delete"), role: .destructive) { confirmDelete = true }
                        Spacer()
                        if test != nil {
                            ProgressView().controlSize(.small)
                            Button(L("action.cancel")) { cancelTest() }
                        } else {
                            Button(L("remote.test")) { check(profile) }
                        }
                    }
                    if tested {
                        Label(L("remote.connected"), systemImage: "checkmark.circle").foregroundColor(.green)
                    }
                    Text(L("remote.testHint")).font(.caption).foregroundColor(.secondary)
                } else {
                    Button(L("remote.add")) { editing = ProfileDraft() }
                }
            } else if problem != nil {
                Button(L("remote.reload")) { load() }
            }
            if let problem { Text(problem).foregroundColor(.red).font(.caption) }
            Text(L("remote.disclosure")).font(.caption)
        }
        .onAppear { load() }
        .onDisappear { cancelTest() }
        .onChange(of: editing?.id) { _ in cancelTest() }
        .sheet(item: $editing) { draft in
            RemoteProfileEditor(draft: draft) { profile in
                var next = profiles.filter { $0.id != profile.id }
                next.append(profile)
                try persist(next, selecting: profile)
                editing = nil
            }
        }
        .alert(L("remote.delete"), isPresented: $confirmDelete) {
            Button(L("action.cancel"), role: .cancel) {}
            Button(L("action.delete"), role: .destructive) {
                let next = profiles.filter { $0.id != selection?.id }
                do { try persist(next, selecting: next.first) }
                catch { problem = RemoteFailure.keychain.localizedDescription }
            }
        }
    }

    private var currentID: Binding<UUID?> {
        Binding(get: { selection?.id }, set: { id in
            cancelTest()
            problem = nil
            selection = profiles.first { $0.id == id }
        })
    }

    private func load() {
        do {
            let saved = try CredentialStore.read(.analysis)
            profiles = try saved.map(RemoteProfile.decodeProfiles) ?? []
            selection = profiles.first { $0.id == (selection?.id ?? preferredID) } ?? profiles.first
            loaded = true
            problem = nil
        } catch {
            loaded = false
            selection = nil
            problem = RemoteFailure.keychain.localizedDescription
        }
    }

    private func persist(_ next: [RemoteProfile], selecting profile: RemoteProfile?) throws {
        cancelTest()
        let document = next.isEmpty ? "" : String(decoding: try JSONEncoder().encode(next), as: UTF8.self)
        do { try CredentialStore.save(document, for: .analysis) }
        catch { throw RemoteFailure.keychain }
        refresher.watchAssistant.remote.validateProfiles(next)
        profiles = next
        selection = profile
        problem = nil
    }

    private func cancelTest() {
        test?.cancel()
        test = nil
        tested = false
    }

    private func check(_ profile: RemoteProfile) {
        cancelTest()
        problem = nil
        test = Task { @MainActor in
            defer { if !Task.isCancelled { test = nil } }
            do {
                try await RemoteAnalysisClient().check(profile)
                if !Task.isCancelled { tested = true }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}

private struct ProfileDraft: Identifiable {
    let id = UUID()
    let original: RemoteProfile?
    var api: RemoteAPI
    var address: String
    var model: String
    var key = ""

    init(_ profile: RemoteProfile? = nil) {
        original = profile
        api = profile?.api ?? .chat
        address = profile?.endpoint.absoluteString ?? ""
        model = profile?.model ?? ""
    }

    var destination: URL? { try? api.endpoint(address) }
    var reusable: Bool {
        guard let original else { return false }
        return api == original.api && destination == original.endpoint
    }
}

private struct RemoteProfileEditor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State var draft: ProfileDraft
    let save: (RemoteProfile) throws -> Void
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("remote.config")).font(.title3.bold())
            Form {
                Menu(L("remote.presets")) {
                    Button(RemoteAPI.responses.title) { preset(.responses, "https://api.openai.com/v1") }
                    Button(RemoteAPI.chat.title) { preset(.chat, "https://api.openai.com/v1") }
                    Button("DeepSeek") { preset(.chat, "https://api.deepseek.com/v1") }
                    Button(L("remote.qwen")) { preset(.chat, "https://dashscope.aliyuncs.com/compatible-mode/v1") }
                    Button("Anthropic") { preset(.messages, "https://api.anthropic.com/v1") }
                }
                Picker(L("remote.api"), selection: $draft.api) {
                    ForEach(RemoteAPI.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                TextField(L("remote.address"), text: $draft.address, prompt: Text("https://example.com/v1"))
                TextField(L("remote.model"), text: $draft.model)
                SecureField(L("remote.key"), text: $draft.key,
                            prompt: Text(draft.reusable ? L("remote.keepKey") : L("remote.newKey")))
            }
            if let destination = draft.destination {
                Text(verbatim: destination.absoluteString).font(.caption.monospaced()).textSelection(.enabled)
            }
            if draft.api == .responses {
                Text(L("remote.store")).font(.caption).foregroundColor(.secondary)
            }
            Text(L("remote.keyHint")).font(.caption).foregroundColor(.secondary)
            if let problem { Text(problem).font(.caption).foregroundColor(.red) }
            HStack {
                Spacer()
                Button(L("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("action.save")) { commit() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 480)
        .onChange(of: draft.address) { _ in draft.key = ""; problem = nil }
        .onChange(of: draft.api) { _ in draft.key = ""; problem = nil }
        .onChange(of: refresher.privacyHidden) { hidden in if hidden { dismiss() } }
    }

    private func preset(_ api: RemoteAPI, _ address: String) {
        draft.api = api
        draft.address = address
        draft.model = ""
        draft.key = ""
    }

    private func commit() {
        guard !refresher.privacyHidden else { return }
        do {
            let profile = try RemoteProfile(api: draft.api, address: draft.address, model: draft.model,
                                            key: draft.key, editing: draft.original)
            try save(profile)
        } catch {
            problem = ((error as? RemoteFailure) ?? .keychain).localizedDescription
        }
    }
}
