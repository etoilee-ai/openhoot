import Foundation
import Observation
import OpenHootInterface

/// Only this desktop adapter owns network credentials. The view gets labels and model IDs.
@MainActor @Observable
package final class ChatGPTPlan {
    package static let shared = ChatGPTPlan()
    package struct Option: Identifiable, Equatable, Sendable {
        package let id: String
        package let title: String
    }

    struct Session: Sendable {
        let client: String
        let token: String
        let model: ChatGPTModel
    }

    @ObservationIgnored private var profiles = VoiceProfiles()
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private let load: () throws -> VoiceProfiles
    @ObservationIgnored private let save: (VoiceProfiles) throws -> Void
    @ObservationIgnored private let browser: (ChatGPTLogin) async throws -> ChatGPTLogin.Grant
    @ObservationIgnored private let fetch: @Sendable (URLRequest) async throws -> Data
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var renewal: Task<VoiceRegistration.Credential, Error>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored package var onDisconnect: (() -> Void)?
    package private(set) var busy = false
    package private(set) var authorizing = false
    package private(set) var accounts: [Option] = []
    package private(set) var selectedAccount: String?
    package private(set) var models: [Option] = []
    package private(set) var selectedModel: String?
    package private(set) var notice: String?
    package private(set) var connected = false
    package private(set) var confirmedModel: String?
    package var welcome = false
    package var ready: Bool { connected && selectedModel != nil }
    package var currentName: String? { models.first { $0.id == selectedModel }?.title }
    package var accountName: String? { accounts.first { $0.id == selectedAccount }?.title }

    init(
        load: @escaping () throws -> VoiceProfiles = { try VoiceKeychain().load() },
        save: @escaping (VoiceProfiles) throws -> Void = { try VoiceKeychain().save($0) },
        browser: @escaping (ChatGPTLogin) async throws -> ChatGPTLogin.Grant = {
            try await ChatGPTBrowser(login: $0).signIn()
        },
        fetch: @escaping @Sendable (URLRequest) async throws -> Data = VoiceHTTP.fetch
    ) {
        self.load = load
        self.save = save
        self.browser = browser
        self.fetch = fetch
    }

    package func restore() {
        guard !loaded else { return }
        do {
            profiles = try load()
            loaded = true
            publish()
        } catch { notice = VoiceServiceError.storage.localizedDescription }
    }

    private func persist(_ value: VoiceProfiles) throws {
        do { try save(value) } catch { throw VoiceServiceError.storage }
        profiles = value
        publish()
    }

    private func publish() {
        accounts = profiles.profiles.enumerated().map { index, item in
            Option(id: item.client, title: "\(item.account?.email ?? "ChatGPT") · \(index + 1)")
        }
        selectedAccount = profiles.selected
        let active = profiles.active
        connected =
            active?.account != nil && active?.credential?.scopes.contains(ChatGPTLogin.permission) == true
            && active?.credential?.scopes.contains("resource.invoke") == true
        if !connected || active?.selected != selectedModel { confirmedModel = nil }
        models = connected ? (active?.models ?? []).map { Option(id: $0.slug, title: $0.displayName) } : []
        selectedModel = connected ? active?.selected : nil
    }

    private func perform(signIn: Bool = false, _ body: @escaping @MainActor () async throws -> Void) {
        restore()
        guard loaded, !busy else { return }
        busy = true
        authorizing = signIn
        notice = nil
        operation = Task { [self] in
            defer {
                busy = false
                authorizing = false
                operation = nil
            }
            do { try await body() } catch {
                notice =
                    (Task.isCancelled ? VoiceServiceError.cancelled : (error as? VoiceServiceError ?? .network))
                    .localizedDescription
            }
        }
    }

    package func cancelSignIn() { if authorizing { operation?.cancel() } }

    package func signIn(account client: String? = nil) {
        perform(signIn: true) { [self] in
            try persist(profiles)
            let prior = profiles.profiles.first(where: { $0.client == client })
            guard client == nil || prior != nil else { throw VoiceServiceError.identity }
            let transaction = ChatGPTLogin(registered: client, host: profiles.host)
            let grant = try await browser(transaction)
            try Task.checkCancellation()
            guard client == nil || client == grant.client else { throw VoiceServiceError.identity }
            let existing = profiles.profiles.first { $0.client == grant.client }
            var item = existing ?? VoiceRegistration(client: grant.client)
            if existing == nil {
                // Preserve the issued registration even if the single-use code expires.
                var next = profiles
                next.update(item)
                try persist(next)
            }
            let tokens = try await exchange(transaction.exchange(grant))
            guard let jwt = tokens.idToken else { throw VoiceServiceError.identity }
            let keys = try await fetch(VoiceHTTP.request(URL(string: ChatGPTLogin.issuer + "/.well-known/jwks.json")!))
            let verified = try ChatGPTIdentity.verify(jwt, keys: keys, client: item.client, nonce: transaction.nonce)
            guard item.account == nil || verified.subject == item.account?.subject else {
                throw VoiceServiceError.identity
            }
            let credential = try VoiceRegistration.Credential(tokens)
            try Task.checkCancellation()
            invalidateSession()
            item.account = verified
            item.credential = credential
            var next = profiles
            next.update(item)
            next.selected = item.client
            let first = !next.welcomed
            next.welcomed = true
            try persist(next)
            welcome = first
            authorizing = false
            try await discover()
        }
    }

    package func select(_ client: String) {
        guard !busy, client != selectedAccount,
            let item = profiles.profiles.first(where: { $0.client == client })
        else { return }
        guard item.credential != nil else { return signIn(account: client) }
        perform { [self] in
            invalidateSession()
            var next = profiles
            next.selected = item.client
            try persist(next)
            try await discover()
        }
    }

    package func choose(_ model: String) {
        guard !busy, var item = profiles.active, item.selected != model,
            item.models.contains(where: { $0.slug == model })
        else { return }
        invalidateSession()
        item.selected = model
        var next = profiles
        next.update(item)
        do { try persist(next) } catch { notice = VoiceServiceError.storage.localizedDescription }
    }

    package func refresh() { perform { [self] in try await discover() } }

    private func discover() async throws {
        let token = try await access()
        let data = try await fetch(VoiceHTTP.request(URL(string: ChatGPTLogin.resource + "/models")!, token: token))
        try Task.checkCancellation()
        guard var item = profiles.active, token == item.credential?.access else { throw VoiceServiceError.expired }
        item.models = try Self.catalog(data)
        if !item.models.contains(where: { $0.slug == item.selected }) {
            if item.selected != nil { invalidateSession() }
            item.selected = item.models.first?.slug
        }
        var next = profiles
        next.update(item)
        try persist(next)
        guard item.selected != nil else { throw VoiceServiceError.models }
    }

    nonisolated static func catalog(_ data: Data) throws -> [ChatGPTModel] {
        struct Entry: Decodable {
            let model: ChatGPTModel?
            init(from decoder: Decoder) { model = try? ChatGPTModel(from: decoder) }
        }
        struct Catalog: Decodable { let models: [Entry] }
        guard let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { throw VoiceServiceError.models }
        var slugs: Set<String> = []
        return catalog.models.compactMap(\.model).filter {
            $0.visibility == "list" && !$0.slug.isEmpty && !$0.displayName.isEmpty
                && $0.inputModalities?.contains("image") != false && slugs.insert($0.slug).inserted
        }
    }

    /// A user-initiated capability check uses the same model and declarations. It cannot access
    /// a session, any window, the microphone or the tool dispatcher, and never sends a tool result.
    package func checkToolSupport() {
        guard ready else { return }
        perform { [self] in
            confirmedModel = nil
            let version = generation
            try await VoiceModelRequest.checkToolSupport(using: self)
            guard version == generation else { throw VoiceServiceError.expired }
            confirmedModel = selectedModel
        }
    }

    private func exchange(_ fields: [String: String]) async throws -> VoiceRegistration.Tokens {
        let url = URL(string: ChatGPTLogin.issuer + "/api/accounts/oauth/token")!
        let data = try await fetch(VoiceHTTP.request(url, form: fields))
        guard let result = try? JSONDecoder().decode(VoiceRegistration.Tokens.self, from: data) else {
            throw VoiceServiceError.identity
        }
        return result
    }

    /// One refresh per profile. A superseded model stream does not cancel token rotation.
    private func access() async throws -> String {
        guard let item = profiles.active, let credential = item.credential, connected else {
            throw VoiceServiceError.signIn
        }
        if credential.expires.timeIntervalSinceNow > 90 { return credential.access }
        if let renewal { return try await renewal.value.access }
        let version = generation
        let refreshing = Task { [self] in
            let renewed = try await exchange([
                "client_id": item.client, "grant_type": "refresh_token",
                "refresh_token": credential.refresh, "resource": ChatGPTLogin.resource,
            ])
            guard version == generation, profiles.selected == item.client, var active = profiles.active else {
                throw VoiceServiceError.expired
            }
            let updated = try VoiceRegistration.Credential(renewed, previous: credential)
            active.credential = updated
            var next = profiles
            next.update(active)
            try persist(next)
            return updated
        }
        renewal = refreshing
        defer { if version == generation { renewal = nil } }
        do { return try await refreshing.value.access } catch VoiceServiceError.expired {
            if version == generation { expired(item.client) }
            throw VoiceServiceError.expired
        }
    }

    func session() async throws -> Session {
        let version = generation
        let token = try await access()
        try Task.checkCancellation()
        guard version == generation, let active = profiles.active, active.credential?.access == token,
            let model = active.models.first(where: { $0.slug == active.selected })
        else { throw VoiceServiceError.models }
        return Session(client: active.client, token: token, model: model)
    }

    func expired(_ client: String) {
        guard var active = profiles.active, active.client == client else { return }
        active.credential = nil
        var next = profiles
        next.update(active)
        profiles = next
        publish()
        do {
            try persist(next)
            notice = VoiceServiceError.expired.localizedDescription
        } catch { notice = VoiceServiceError.storage.localizedDescription }
    }

    private func invalidateSession() {
        confirmedModel = nil
        generation = UUID()
        renewal?.cancel()
        renewal = nil
        onDisconnect?()
    }

    package func signOut() {
        perform { [self] in
            guard let account = profiles.active else { return }
            onDisconnect?()
            if let renewal { _ = try? await renewal.value }
            guard var active = profiles.active, active.client == account.client else { return }
            invalidateSession()
            let token = active.credential?.refresh
            active.credential = nil
            var next = profiles
            next.update(active)
            profiles = next
            publish()
            var revoked = false
            if let token {
                let url = URL(string: ChatGPTLogin.issuer + "/api/accounts/oauth/revoke")!
                let request = VoiceHTTP.request(
                    url,
                    form: [
                        "token": token, "token_type_hint": "refresh_token", "client_id": active.client,
                    ])
                for attempt in 0..<2 {
                    do {
                        _ = try await fetch(request)
                        revoked = true
                        break
                    } catch {
                        if attempt == 0 { try? await Task.sleep(for: .milliseconds(350)) }
                    }
                }
            }
            try persist(next)
            if token != nil && !revoked { throw VoiceServiceError.revoke }
        }
    }

    package func manageUsage() {
        Task {
            do { try await ChatGPTBrowser.openURL(URL(string: "https://chatgpt.com/settings/usage")!) } catch {
                notice = VoiceServiceError.callback.localizedDescription
            }
        }
    }
}
