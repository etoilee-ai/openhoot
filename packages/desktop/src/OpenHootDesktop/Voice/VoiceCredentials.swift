import CryptoKit
import Foundation
import Security
import Synchronization

/// A connection belongs to the client ID issued to this installation and the verified subject.
/// An account with the same email can still belong to a different workspace.
struct VoiceRegistration: Codable, Sendable {
    let client: String
    var account: ChatGPTIdentity.Account?
    var credential: Credential?
    var selected: String?
    var models: [ChatGPTModel] = []

    struct Credential: Codable, Sendable {
        let access: String
        let refresh: String
        let scopes: [String]
        let expires: Date

        init(_ token: Tokens, previous: Self? = nil, now: Date = Date()) throws {
            guard token.tokenType.caseInsensitiveCompare("bearer") == .orderedSame,
                token.expiresIn > 0, !token.accessToken.isEmpty, !token.accessToken.contains(where: \.isWhitespace),
                let renewable = token.refreshToken ?? previous?.refresh, !renewable.isEmpty
            else { throw VoiceServiceError.identity }
            let permissions = token.scope?.split(separator: " ").map(String.init) ?? previous?.scopes ?? []
            guard permissions.contains(ChatGPTLogin.permission), permissions.contains("resource.invoke") else {
                throw VoiceServiceError.scope
            }
            access = token.accessToken
            refresh = renewable
            scopes = permissions
            expires = now.addingTimeInterval(token.expiresIn)
        }
    }

    struct Tokens: Decodable, Sendable {
        private enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case tokenType = "token_type"
            case expiresIn = "expires_in"
            case scope
            case idToken = "id_token"
        }

        let accessToken: String
        let refreshToken: String?
        let tokenType: String
        let expiresIn: Double
        let scope: String?
        let idToken: String?
    }
}

struct ChatGPTModel: Codable, Sendable {
    static let terra = "gpt-6.1-terra"
    var isTerra: Bool { slug == Self.terra }

    private enum CodingKeys: String, CodingKey {
        case slug, visibility
        case displayName = "display_name"
        case supportedReasoningLevels = "supported_reasoning_levels"
        case inputModalities = "input_modalities"
    }

    let slug: String
    let displayName: String
    let visibility: String
    let supportedReasoningLevels: [Reasoning]?
    let inputModalities: [String]?

    struct Reasoning: Codable, Sendable {
        let effort: String

        init(effort: String) { self.effort = effort }

        init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer().decode(String.self) {
                effort = single
            } else {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                effort = try fields.decode(String.self, forKey: .effort)
            }
        }
    }
}

struct VoiceProfiles: Codable, Sendable {
    var host = "urn:uuid:" + UUID().uuidString.lowercased()
    var profiles: [VoiceRegistration] = []
    var selected: String?
    var welcomed = false

    var active: VoiceRegistration? { profiles.first { $0.client == selected } }

    mutating func update(_ item: VoiceRegistration) {
        if let index = profiles.firstIndex(where: { $0.client == item.client }) {
            profiles[index] = item
        } else {
            profiles.append(item)
        }
    }
}

/// The helper, child environment, preferences, trace files and workspaces never receive credentials.
/// Distinct checkout paths have separate development sessions and cannot race token rotation.
struct VoiceKeychain: Sendable {
    let service: String
    let account: String

    init(bundle: Bundle = .main) {
        service = (bundle.bundleIdentifier ?? "ai.adastralab.openhoot.dev") + ".voice.chatgpt"
        let path = bundle.bundleURL.resolvingSymlinksInPath().path
        account =
            service.hasSuffix(".dev.voice.chatgpt")
            ? Data(SHA256.hash(data: Data(path.utf8))).voiceBase64URL : "local"
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
        ]
    }

    func load() throws -> VoiceProfiles {
        var options = query
        options[kSecReturnData as String] = true
        options[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(options as CFDictionary, &result)
        if status == errSecItemNotFound { return VoiceProfiles() }
        guard status == errSecSuccess, let data = result as? Data,
            let value = try? JSONDecoder().decode(VoiceProfiles.self, from: data)
        else { throw VoiceServiceError.storage }
        return value
    }

    func save(_ profiles: VoiceProfiles) throws {
        let fields = [kSecValueData as String: try JSONEncoder().encode(profiles)]
        let result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            var entry = query.merging(fields) { _, value in value }
            entry[kSecAttrLabel as String] = "OpenHoot · ChatGPT"
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else { throw VoiceServiceError.storage }
        } else if result != errSecSuccess {
            throw VoiceServiceError.storage
        }
    }
}

/// One delegate per attempt. Do not retry a POST merely because there was no response.
/// Missing transaction metrics, any HTTP send or a redirect all rule out another attempt.
final class VoiceConnection: NSObject, URLSessionTaskDelegate {
    private let unsent = Mutex(false)

    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        let transactions = metrics.transactionMetrics
        let untouched =
            metrics.redirectCount == 0 && !transactions.isEmpty && task.countOfBytesSent == 0
            && transactions.allSatisfy {
                $0.requestStartDate == nil && $0.countOfRequestHeaderBytesSent == 0
                    && $0.countOfRequestBodyBytesSent == 0 && $0.responseStartDate == nil && $0.response == nil
            }
        unsent.withLock { $0 = untouched }
    }

    static func canReconnect(_ error: URLError, unsent: Bool) -> Bool {
        guard unsent else { return false }
        switch error.code {
        case .secureConnectionFailed, .networkConnectionLost, .cannotConnectToHost: return true
        default: return false
        }
    }

    /// Retry the connection once with the same URLSession, proxy and trust policy.
    /// Stream consumption and native tool dispatch are outside this function.
    static func connect<T>(_ start: (VoiceConnection) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let first = VoiceConnection()
        do {
            return try await start(first)
        } catch let error as URLError {
            try Task.checkCancellation()
            guard canReconnect(error, unsent: first.unsent.withLock({ $0 })) else {
                throw VoiceServiceError.failure(error)
            }
            try await Task.sleep(for: .milliseconds(120))
            try Task.checkCancellation()
            do { return try await start(VoiceConnection()) } catch {
                try Task.checkCancellation()
                throw VoiceServiceError.failure(error)
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }
}

enum VoiceHTTP {
    static let session: URLSession = {
        let options = URLSessionConfiguration.ephemeral
        options.httpCookieStorage = nil
        options.urlCredentialStorage = nil
        options.urlCache = nil
        options.requestCachePolicy = .reloadIgnoringLocalCacheData
        options.timeoutIntervalForRequest = 40
        options.timeoutIntervalForResource = 150
        return URLSession(configuration: options, delegate: VoiceConnection(), delegateQueue: nil)
    }()

    static func request(_ url: URL, token: String? = nil, form: [String: String]? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let form {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(ChatGPTLogin.form(form).utf8)
        }
        return request
    }

    static func fetch(_ request: URLRequest) async throws -> Data {
        let (data, raw) = try await VoiceConnection.connect { delegate in
            try await session.data(for: request, delegate: delegate)
        }
        try Task.checkCancellation()
        guard let reply = raw as? HTTPURLResponse, data.count <= 4 * 1024 * 1024 else {
            throw VoiceServiceError.format
        }
        guard (200..<300).contains(reply.statusCode) else {
            if reply.statusCode == 400,
                (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
                    == "invalid_grant"
            {
                throw VoiceServiceError.expired
            }
            throw VoiceServiceError.status(reply.statusCode)
        }
        return data
    }
}
