import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

/// Only this desktop adapter owns network credentials. The view gets labels and model IDs.
@MainActor @Observable
package final class ChatGPTPlan: Sendable {
    package static let shared = ChatGPTPlan()
    struct Session: Sendable {
        let client: String
        let token: String
        let model: ChatGPTModel
        private(set) var generation = UUID()
    }

    @ObservationIgnored private var profiles = VoiceProfiles()
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private let load: @Sendable () throws -> VoiceProfiles
    @ObservationIgnored private let save: (VoiceProfiles) throws -> Void
    @ObservationIgnored private let browser: (ChatGPTLogin) async throws -> ChatGPTLogin.Grant
    @ObservationIgnored private let fetch: @Sendable (URLRequest) async throws -> Data
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var renewal: Task<VoiceRegistration.Credential, Error>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored package var onDisconnect: (() -> Void)?
    package private(set) var busy = false
    package private(set) var authorizing = false
    package private(set) var errorMessage: String?
    package private(set) var isConnected = false
    package private(set) var modelOptions: [IntentModelOption] = []
    package var models: Set<String> { Set(modelOptions.map(\.id)) }
    package private(set) var accountLabel: String?

    init(
        load: @escaping @Sendable () throws -> VoiceProfiles = { try VoiceProfileStore().load() },
        save: @escaping (VoiceProfiles) throws -> Void = { try VoiceProfileStore().save($0) },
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

    /// Restore on disk without blocking shortcuts or offline dictation.
    package func loadIfNeeded() {
        if !loaded { perform {} }
    }

    /// Startup reads the saved profile without opening a browser.
    package func restored() async {
        guard !loaded, !authorizing else { return }
        loadIfNeeded()
        await operation?.value
    }

    package func supports(_ selection: SkydiveCodexSelection) -> Bool {
        guard let option = modelOptions.first(where: { $0.id == selection.model }) else { return false }
        return SkydiveReasoningEffort.available(for: option).contains(selection.effort)
            && (!selection.fast || option.supportsFast != false)
    }

    private func persist(_ value: VoiceProfiles) throws {
        do { try save(value) } catch { throw VoiceServiceError.storage }
        profiles = value
        publish()
    }

    private func publish() {
        let active = profiles.active
        isConnected =
            active?.account != nil && active?.credential?.scopes.contains(ChatGPTLogin.permission) == true
            && active?.credential?.scopes.contains("resource.invoke") == true
        modelOptions = isConnected ? active?.models.compactMap(\.option) ?? [] : []
        accountLabel = isConnected ? active?.account?.email : nil
    }

    private func perform(signIn: Bool = false, _ body: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        authorizing = signIn
        errorMessage = nil
        operation = Task { [self] in
            defer {
                busy = false
                authorizing = false
                operation = nil
            }
            if !loaded {
                let read = load
                do {
                    profiles = try await Task.detached(priority: .userInitiated) { try read() }.value
                    loaded = true
                    publish()
                } catch {
                    errorMessage = VoiceServiceError.storage.localizedDescription
                    return
                }
            }
            guard loaded, !Task.isCancelled else { return }
            do { try await body() } catch {
                errorMessage =
                    (Task.isCancelled ? VoiceServiceError.cancelled : VoiceServiceError.failure(error))
                    .localizedDescription
            }
        }
    }

    package func cancelSignIn() { if authorizing { operation?.cancel() } }

    /// Only an explicit provider selection can start browser authorization.
    /// A slow profile read must not open a browser after switching away.
    package func connectIfNeeded(while selected: () -> Bool) async {
        await restored()
        guard selected(), loaded, !busy, !isConnected else { return }
        signIn()
    }

    package func signIn() {
        perform(signIn: true) { [self] in
            try persist(profiles)
            let prior = profiles.active ?? profiles.profiles.last
            let client = prior?.client
            let transaction = ChatGPTLogin(
                registered: client, host: profiles.host, idTokenHint: prior?.credential?.idToken)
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
            try persist(next)
            authorizing = false
            try await discover()
        }
    }

    package func refresh() { perform { [self] in try await discover() } }

    private func discover() async throws {
        let token = try await access()
        let data: Data
        do {
            data = try await fetch(VoiceHTTP.request(URL(string: ChatGPTLogin.resource + "/models")!, token: token))
        } catch VoiceServiceError.expired {
            if let active = profiles.active, active.credential?.access == token { expired(active.client) }
            throw VoiceServiceError.expired
        }
        try Task.checkCancellation()
        guard var item = profiles.active, token == item.credential?.access else { throw VoiceServiceError.expired }
        item.models = try Self.catalog(data)
        var next = profiles
        next.update(item)
        try persist(next)
        guard !item.models.isEmpty else { throw VoiceServiceError.models }
    }

    nonisolated static func catalog(_ data: Data) throws -> [ChatGPTModel] {
        struct Entry: Decodable {
            let model: ChatGPTModel?
            init(from decoder: Decoder) { model = try? ChatGPTModel(from: decoder) }
        }
        struct Catalog: Decodable { let models: [Entry] }
        guard let catalog = try? JSONDecoder().decode(Catalog.self, from: data),
            catalog.models.isEmpty || catalog.models.contains(where: { $0.model != nil })
        else { throw VoiceServiceError.models }
        var slugs: Set<String> = []
        return catalog.models.compactMap(\.model).filter {
            $0.option != nil && slugs.insert($0.slug).inserted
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
        guard let item = profiles.active, let credential = item.credential, isConnected else {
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

    /// Use the requested model or fail explicitly. Never silently change providers.
    func session(model slug: String) async throws -> Session {
        await restored()
        try Task.checkCancellation()
        guard loaded else { throw VoiceServiceError.storage }
        guard !busy else { throw VoiceServiceError.unavailable }
        let version = generation
        let token = try await access()
        try Task.checkCancellation()
        guard !busy, version == generation, let active = profiles.active, active.credential?.access == token
        else { throw VoiceServiceError.expired }
        guard let model = active.models.first(where: { $0.slug == slug && $0.option != nil }) else {
            throw VoiceServiceError.models
        }
        return Session(client: active.client, token: token, model: model, generation: version)
    }

    func isCurrent(_ session: Session) -> Bool {
        guard !busy, isConnected, let active = profiles.active else { return false }
        // A parallel lane can renew the token while this socket is streaming.
        // Only a change of authorization invalidates all established sockets.
        return generation == session.generation && active.client == session.client
            && modelOptions.contains { $0.id == session.model.slug }
    }

    func expired(_ client: String) {
        guard var active = profiles.active, active.client == client else { return }
        invalidateSession()
        active.credential = nil
        profiles.update(active)
        publish()
        do {
            try save(profiles)
            errorMessage = VoiceServiceError.expired.localizedDescription
        } catch { errorMessage = VoiceServiceError.storage.localizedDescription }
    }

    private func invalidateSession() {
        generation = UUID()
        renewal?.cancel()
        renewal = nil
        onDisconnect?()
    }

    package func signOut() {
        perform { [self] in
            guard let account = profiles.active else { return }
            if let renewal { _ = try? await renewal.value }
            guard var active = profiles.active, active.client == account.client else { return }
            invalidateSession()
            let token = active.credential?.refresh
            active.credential = nil
            profiles.update(active)
            publish()
            // Remove local authority immediately. Try remote revocation even if the local write failed.
            let removed = Result { try save(profiles) }
            if let token {
                let url = URL(string: ChatGPTLogin.issuer + "/api/accounts/oauth/revoke")!
                let request = VoiceHTTP.request(
                    url,
                    form: [
                        "token": token, "token_type_hint": "refresh_token", "client_id": active.client,
                    ])
                do { _ = try await fetch(request) } catch {
                    if case .failure = removed { throw VoiceServiceError.storage }
                    throw VoiceServiceError.revoke
                }
            }
            if case .failure = removed { throw VoiceServiceError.storage }
        }
    }

    package func manageUsage() {
        Task {
            do { try await ChatGPTBrowser.openURL(URL(string: "https://chatgpt.com/settings/usage")!) } catch {
                errorMessage = VoiceServiceError.callback.localizedDescription
            }
        }
    }
}
