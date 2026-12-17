import CryptoKit
import Foundation
import OpenHootInterface
import Security

enum VoiceServiceError: Error, Equatable, LocalizedError {
    case signIn, cancelled, callback, identity, storage, scope, models, limit, network, stream, rejected, expired
    case secureConnection, timeout, requestFailed, terraUnavailable
    case disconnected, incomplete, uncertain, noAction, contextTooLong, unsupported, revoke
    case format, invalidCall, unavailable, ineligible, capability, truncated, declined

    var errorDescription: String? {
        switch self {
        case .signIn: L10n.text("请在 AI 订阅中连接 ChatGPT。", "Connect ChatGPT in AI subscription.")
        case .cancelled: L10n.text("登录已取消。", "Sign-in cancelled.")
        case .callback: L10n.text("无法完成浏览器登录，请重新连接。", "Browser sign-in failed. Reconnect to ChatGPT.")
        case .identity: L10n.text("无法验证 ChatGPT 账户。请重新登录。", "Could not verify the ChatGPT account. Sign in again.")
        case .storage: L10n.text("无法访问本机的 OpenHoot 钥匙串项目。", "Cannot access the OpenHoot Keychain item on this Mac.")
        case .scope: L10n.text("请在 ChatGPT 登录时允许使用订阅额度。", "Allow ChatGPT plan usage during sign-in.")
        case .terraUnavailable:
            L10n.text("当前订阅未提供 GPT-6.1 Terra，请在 AI 订阅中刷新。", "GPT-6.1 Terra is unavailable. Refresh AI Subscription.")
        case .models:
            L10n.text("未找到可用模型，请在 AI 订阅中重试。", "No models available. Try again in AI subscription.")
        case .limit: L10n.text("已达用量限制。请在 ChatGPT 用量设置中查看。", "Usage limit reached. Check ChatGPT usage settings.")
        case .secureConnection:
            L10n.text(
                "无法与 ChatGPT 建立安全连接，请检查网络或代理。",
                "Cannot establish a secure connection to ChatGPT. Check your network or proxy.")
        case .timeout:
            L10n.text("等待 ChatGPT 响应超时。", "ChatGPT took too long to respond.")
        case .requestFailed:
            L10n.text("语音任务未能完成，请检查当前进度。", "Voice task could not finish. Check the current progress.")
        case .network: L10n.text("无法连接 ChatGPT，请检查网络。", "Cannot connect to ChatGPT. Check your connection.")
        case .stream: L10n.text("连接在模型回复结束前断开，请检查操作结果。", "The stream ended early. Check the last action.")
        case .format: L10n.text("未收到有效的模型回复，请检查网络或代理。", "No valid model response. Check your network or proxy.")
        case .invalidCall: L10n.text("模型返回了无效的操作指令。", "The model returned an invalid action.")
        case .unavailable: L10n.text("ChatGPT 服务暂时不可用，请稍后再试。", "ChatGPT is temporarily unavailable. Try again later.")
        case .ineligible:
            L10n.text("当前 ChatGPT 账户或工作区不支持此订阅用法。", "This ChatGPT account or workspace cannot use the plan here.")
        case .capability:
            L10n.text("当前 ChatGPT 订阅不支持请求中的部分功能。", "Your ChatGPT plan does not support part of this request.")
        case .truncated: L10n.text("模型返回的指令不完整。", "The model returned an incomplete instruction.")
        case .declined: L10n.text("已取消这一步。", "This step was cancelled.")
        case .rejected:
            L10n.text("模型未接受此请求，请检查订阅权限。", "The model rejected this request. Check your plan access.")
        case .expired: L10n.text("登录已过期，请在 AI 订阅中重新登录。", "Sign-in expired. Reconnect in AI subscription.")
        case .disconnected: L10n.text("电脑操作已断开，请重新开启语音任务。", "Computer Use disconnected. Start a new voice session.")
        case .incomplete: L10n.text("操作没有全部完成，请检查当前窗口。", "Some actions did not finish. Check the current window.")
        case .uncertain: L10n.text("操作结果不确定，请先检查窗口，避免重复操作。", "Outcome uncertain. Check the window before retrying.")
        case .noAction: L10n.text("没有收到电脑操作结果，请检查目标窗口。", "No Mac action was confirmed. Check the target window.")
        case .contextTooLong: L10n.text("当前输入超出了模型的上下文容量。", "The current input exceeds the model context window.")
        case .unsupported: L10n.text("模型返回了不支持的操作。", "The model returned an unsupported action.")
        case .revoke:
            L10n.text("已在本机退出。请在 ChatGPT 设置里确认应用已断开。", "Signed out locally. Check app access in ChatGPT settings.")
        }
    }

    /// Never present raw transport details or attribute an arbitrary local failure to the network.
    static func failure(_ error: Error, receiving: Bool = false) -> Self {
        if let known = error as? Self { return known }
        guard let url = error as? URLError else { return .requestFailed }
        if receiving { return .stream }
        switch url.code {
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
            .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
            .clientCertificateRequired:
            return .secureConnection
        case .timedOut: return .timeout
        case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost,
            .cannotConnectToHost, .dataNotAllowed:
            return .network
        case .badServerResponse, .cannotDecodeContentData, .cannotParseResponse: return .format
        default: return .requestFailed
        }
    }

    static func status(_ status: Int) -> Self {
        switch status {
        case 401: .expired
        case 403: .scope
        case 429: .limit
        case 408, 504: .timeout
        case 500...599: .unavailable
        default: .rejected
        }
    }
}

extension Data {
    var voiceBase64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(voiceBase64URL text: String) {
        guard !text.isEmpty,
            text.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            })
        else { return nil }
        let converted = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: converted + String(repeating: "=", count: (4 - converted.count % 4) % 4))
    }
}

/// Sign in with ChatGPT for open-source clients. Every value is local to a single attempt.
struct ChatGPTLogin {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let dynamic = "dynamic_agent_client"
    static let permission = "chatgpt.tokens.use.direct"
    static let callbackPath = "/auth/callback"
    let registered: String?
    let host: String
    let state = random()
    let nonce = random()
    let verifier = random()

    private static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }).voiceBase64URL
    }

    static func callback(_ port: UInt16) -> String {
        "http://127.0.0.1:\(port)" + callbackPath
    }

    func authorize(port: UInt16) throws -> URL {
        var fields = [
            "response_type": "code", "client_id": registered ?? Self.dynamic,
            "redirect_uri": Self.callback(port), "resource": Self.resource,
            "scope": "openid profile email offline_access resource.invoke " + Self.permission,
            "ext_agent_host_id": host, "nonce": nonce, "state": state, "code_challenge_method": "S256",
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).voiceBase64URL,
        ]
        if registered == nil { fields["agent_name_hint"] = "OpenHoot" }
        guard let url = URL(string: Self.issuer + "/api/accounts/authorize?" + Self.form(fields)) else {
            throw VoiceServiceError.callback
        }
        return url
    }

    static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
    }

    struct Grant: Sendable {
        let code: String
        let client: String
        let redirect: String
    }

    /// Ignore unrelated browser traffic. Never consume an authorization with the wrong state.
    func receive(_ header: String, port: UInt16) throws -> Grant? {
        let lines = header.components(separatedBy: "\r\n")
        guard let words = lines.first?.split(separator: " "), words.count == 3, words[0] == "GET",
            words[2] == "HTTP/1.1", words[1].hasPrefix(Self.callbackPath + "?"),
            lines.filter({ $0.lowercased().hasPrefix("host:") }).map({ $0.lowercased() }) == [
                "host: 127.0.0.1:\(port)"
            ],
            let parts = URLComponents(string: String(words[1])), parts.fragment == nil,
            parts.path == Self.callbackPath, let items = parts.queryItems
        else { return nil }
        var fields: [String: String] = [:]
        for item in items {
            guard fields[item.name] == nil else { return nil }
            fields[item.name] = item.value ?? ""
        }
        guard fields["state"] == state else { return nil }
        if let error = fields["error"] { throw error == "access_denied" ? VoiceServiceError.cancelled : .callback }
        guard let code = fields["code"], !code.isEmpty, code.utf8.count <= 8192,
            let client = fields["client_id"] ?? registered, (1...512).contains(client.utf8.count),
            client != Self.dynamic, registered == nil || registered == client,
            !client.contains(where: { $0.isWhitespace || $0.isNewline })
        else { throw VoiceServiceError.callback }
        return .init(code: code, client: client, redirect: Self.callback(port))
    }

    func exchange(_ grant: Grant) -> [String: String] {
        [
            "grant_type": "authorization_code", "client_id": grant.client, "code": grant.code,
            "code_verifier": verifier, "redirect_uri": grant.redirect, "resource": Self.resource,
        ]
    }
}
