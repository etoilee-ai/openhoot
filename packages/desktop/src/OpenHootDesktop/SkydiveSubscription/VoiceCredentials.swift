import CryptoKit
import Foundation
import OpenHootContracts

/// A connection belongs to the client ID issued to this installation and the verified subject.
/// An account with the same email can still belong to a different workspace.
struct VoiceRegistration: Codable, Sendable {
    let client: String
    var account: ChatGPTIdentity.Account?
    var credential: Credential?
    var models: [ChatGPTModel] = []

    struct Credential: Codable, Sendable {
        let access: String
        let refresh: String
        let scopes: [String]
        let expires: Date
        let idToken: String?

        init(_ token: Tokens, previous: Self? = nil, now: Date = Date()) throws {
            guard token.tokenType.caseInsensitiveCompare("bearer") == .orderedSame,
                token.expiresIn.isFinite, token.expiresIn > 0, !token.accessToken.isEmpty,
                token.accessToken.utf8.allSatisfy({ (33...126).contains($0) }),
                let renewable = token.refreshToken ?? previous?.refresh, !renewable.isEmpty
            else { throw VoiceServiceError.identity }
            let permissions = token.scope?.split(separator: " ").map(String.init) ?? previous?.scopes ?? []
            guard permissions.contains(ChatGPTLogin.permission), permissions.contains("resource.invoke") else {
                throw VoiceServiceError.scope
            }
            idToken = previous?.idToken ?? token.idToken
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
    static let terra = SkydiveCodexSelection.defaultModel

    private enum CodingKeys: String, CodingKey {
        case slug, visibility
        case displayName = "display_name"
        case supportedReasoningLevels = "supported_reasoning_levels"
        case inputModalities = "input_modalities"
        case serviceTiers = "service_tiers"
        case additionalSpeedTiers = "additional_speed_tiers"
        case supportsFast = "supports_fast"
    }

    let slug: String
    let displayName: String
    let visibility: String
    let supportedReasoningLevels: [Reasoning]?
    let inputModalities: [String]?
    var serviceTiers: [Tier]?
    var additionalSpeedTiers: [String]?
    var supportsFast: Bool?

    /// Missing capability fields are common. Keep explicit choices available
    /// until the subscription advertises a narrower set.
    var option: IntentModelOption? {
        guard visibility == "list", !slug.isEmpty, slug != "default", !displayName.isEmpty,
            inputModalities?.contains("image") != false
        else { return nil }
        let levels = supportedReasoningLevels?.map(\.effort) ?? []
        let tiers = serviceTiers?.map(\.id) ?? additionalSpeedTiers
        let fast = supportsFast ?? tiers?.contains { $0 == "priority" || $0 == "fast" } ?? true
        let option = IntentModelOption(
            id: slug, name: displayName,
            efforts: levels.isEmpty ? SkydiveReasoningEffort.allCases.map(\.rawValue) : levels,
            supportsFast: fast, supportsImages: inputModalities?.contains("image"))
        return SkydiveReasoningEffort.available(for: option).isEmpty ? nil : option
    }

    struct Tier: Codable, Sendable {
        let id: String

        init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer().decode(String.self) {
                id = single
            } else {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                id = try fields.decode(String.self, forKey: .id)
            }
        }
    }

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

    var active: VoiceRegistration? { profiles.first { $0.client == selected } }

    mutating func update(_ item: VoiceRegistration) {
        if let index = profiles.firstIndex(where: { $0.client == item.client }) {
            profiles[index] = item
        } else {
            profiles.append(item)
        }
    }
}

/// The desktop keeps a single atomic sign-in record per installation. Use a
/// stable path across resigning, and isolate different development checkouts.
struct VoiceProfileStore: Sendable {
    let files: SkydivePrivateFiles
    let name: String
    private static let limit = 4 * 1024 * 1024

    init(bundle: Bundle = .main, support: URL? = nil) {
        let home = support ?? URL.applicationSupportDirectory.appending(path: "OpenHoot")
        files = SkydivePrivateFiles(home: home, area: .credentials)
        let identifier = bundle.bundleIdentifier ?? "ai.adastralab.openhoot.dev"
        let location = identifier.hasSuffix(".dev") ? bundle.bundleURL.resolvingSymlinksInPath().path : ""
        let scope = Data(SHA256.hash(data: Data((identifier + "\n" + location).utf8))).voiceBase64URL
        name = "chatgpt-" + scope + ".json"
    }

    func load() throws -> VoiceProfiles {
        guard let directory = try files.directory(create: false) else { return VoiceProfiles() }
        defer { close(directory) }
        guard let data = try files.read(name, at: directory, limit: Self.limit) else { return VoiceProfiles() }
        return try JSONDecoder().decode(VoiceProfiles.self, from: data)
    }

    func save(_ profiles: VoiceProfiles) throws {
        let bytes = try JSONEncoder().encode(profiles)
        guard bytes.count <= Self.limit else { throw VoiceServiceError.storage }
        try files.write(bytes, name: name)
    }
}

private final class VoiceConnection: NSObject, URLSessionTaskDelegate {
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
        let (data, raw) = try await session.data(for: request)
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
