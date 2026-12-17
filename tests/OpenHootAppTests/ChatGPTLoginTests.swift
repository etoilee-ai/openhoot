import CryptoKit
import Foundation
import Security
import Synchronization
import XCTest

@testable import OpenHootDesktop

private actor VoiceAuthTransport {
    var requests: [String] = []
    func send(_ request: URLRequest) throws -> Data {
        let url = try XCTUnwrap(request.url)
        requests.append(url.path)
        if url.path == "/api/accounts/oauth/token" {
            XCTAssertEqual(url.host, "auth.openai.com")
            XCTAssertEqual(request.httpMethod, "POST")
            let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            XCTAssertTrue(form.contains("grant_type=refresh_token"))
            XCTAssertTrue(form.contains("client_id=example"))
            XCTAssertTrue(form.contains("refresh_token=before"))
            return Data(#"{"access_token":"new","refresh_token":"after","token_type":"Bearer","expires_in":3600}"#.utf8)
        }
        if url.path == "/v1/models" {
            XCTAssertEqual(url.host, "api.openai.com")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer new")
            return Data(#"{"models":[{"slug":"example-model","display_name":"Example","visibility":"list"}]}"#.utf8)
        }
        guard url.path == "/api/accounts/oauth/revoke" else {
            XCTFail("Unexpected network operation")
            throw VoiceServiceError.network
        }
        XCTAssertEqual(url.host, "auth.openai.com")
        XCTAssertEqual(request.httpMethod, "POST")
        let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(form.contains("token=after"))
        return Data()
    }
}

@MainActor
final class ChatGPTLoginTests: XCTestCase {
    func testSignInPinsRegistrationAndUsesFreshPKCEWithOneLoopbackRedirect() throws {
        let login = ChatGPTLogin(registered: nil, host: "urn:uuid:" + UUID().uuidString)
        func query(_ transaction: ChatGPTLogin) throws -> [String: String] {
            let url = try transaction.authorize(port: 50101)
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "auth.openai.com")
            XCTAssertEqual(url.path, "/api/accounts/authorize")
            return Dictionary(
                uniqueKeysWithValues: try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                    .map { ($0.name, $0.value ?? "") })
        }
        let fields = try query(login)
        XCTAssertEqual(fields["client_id"], "dynamic_agent_client")
        XCTAssertEqual(fields["agent_name_hint"], "OpenHoot")
        XCTAssertEqual(fields["redirect_uri"], "http://127.0.0.1:50101/auth/callback")
        XCTAssertEqual(fields["resource"], "https://api.openai.com/v1")
        XCTAssertEqual(fields["code_challenge_method"], "S256")
        XCTAssertEqual(fields["code_challenge"], Data(SHA256.hash(data: Data(login.verifier.utf8))).voiceBase64URL)
        XCTAssertNil(fields["code_verifier"])
        XCTAssertNil(fields["client_secret"])
        XCTAssertTrue(fields["scope"]?.contains(ChatGPTLogin.permission) == true)
        func callback(_ state: String, _ details: String, _ host: String = "127.0.0.1:50101") -> String {
            "GET /auth/callback?state=\(state)&\(details) HTTP/1.1\r\nHost: \(host)\r\n"
        }
        let grant = try XCTUnwrap(try login.receive(callback(login.state, "code=abc&client_id=example"), port: 50101))
        let form = login.exchange(grant)
        XCTAssertEqual(form["code_verifier"], login.verifier)
        XCTAssertEqual(form["client_id"], "example")
        XCTAssertEqual(form["redirect_uri"], fields["redirect_uri"])
        XCTAssertNil(try login.receive(callback("wrong", "code=abc&client_id=example"), port: 50101))
        XCTAssertNil(
            try login.receive(callback(login.state, "code=abc&client_id=example", "localhost:50101"), port: 50101))
        XCTAssertNil(try login.receive(callback(login.state, "code=abc&code=def&client_id=example"), port: 50101))
        XCTAssertThrowsError(try login.receive(callback(login.state, "error=access_denied"), port: 50101))
        XCTAssertThrowsError(try login.receive(callback(login.state, "code=abc"), port: 50101))
        let again = ChatGPTLogin(registered: grant.client, host: login.host)
        XCTAssertNotEqual(again.state, login.state)
        XCTAssertNotEqual(again.nonce, login.nonce)
        XCTAssertNotEqual(again.verifier, login.verifier)
        let reauthorize = try query(again)
        XCTAssertNil(reauthorize["agent_name_hint"])
        XCTAssertEqual(reauthorize["client_id"], "example")
        XCTAssertThrowsError(try again.receive(callback(again.state, "code=abc&client_id=other"), port: 50101))
        XCTAssertEqual(try again.receive(callback(again.state, "code=abc"), port: 50101)?.client, "example")
    }

    func testLoopbackAcceptsAValidBrowserRedirectWithoutOpeningABrowser() async throws {
        let login = ChatGPTLogin(registered: nil, host: "urn:uuid:" + UUID().uuidString)
        let browser = ChatGPTBrowser(login: login) { url in
            let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let base = try XCTUnwrap(fields.first(where: { $0.name == "redirect_uri" })?.value)
            let callback = try XCTUnwrap(URL(string: base + "?code=sample&client_id=example&state=" + login.state))
            XCTAssertEqual(callback.host, "127.0.0.1")
            var request = URLRequest(url: callback)
            request.timeoutInterval = 0.5
            _ = try await URLSession(configuration: .ephemeral).data(for: request)
        }
        let grant = try await browser.signIn()
        XCTAssertEqual(grant.client, "example")
        XCTAssertEqual(grant.code, "sample")
        XCTAssertTrue(grant.redirect.hasPrefix("http://127.0.0.1:"))
    }

    func testVerifiesEphemeralSignatureIssuerNonceAudienceAndTime() throws {
        let attrs =
            [
                kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048,
                kSecAttrIsPermanent: false,
            ] as CFDictionary
        let key = try XCTUnwrap(SecKeyCreateRandomKey(attrs, nil))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(key))
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data
        // A generated 2048-bit RSA public key has an unsigned 256-byte modulus and exponent 65537.
        XCTAssertEqual(der.count, 270)
        let jwks = try JSONSerialization.data(withJSONObject: [
            "keys": [
                [
                    "kid": "sample", "kty": "RSA", "alg": "RS256", "n": der.subdata(in: 9..<265).voiceBase64URL,
                    "e": "AQAB",
                ]
            ]
        ])
        let header = Data(#"{"kid":"sample","alg":"RS256"}"#.utf8).voiceBase64URL
        func token(issuer: String = ChatGPTLogin.issuer) throws -> String {
            let payload = try JSONSerialization.data(withJSONObject: [
                "iss": issuer, "aud": "example", "sub": "person", "nonce": "sample",
                "exp": 1010, "email": "demo@example.invalid",
            ]).voiceBase64URL
            let signed = header + "." + payload
            let signature =
                try XCTUnwrap(
                    SecKeyCreateSignature(
                        key, .rsaSignatureMessagePKCS1v15SHA256, Data(signed.utf8) as CFData, nil)) as Data
            return signed + "." + signature.voiceBase64URL
        }
        let jwt = try token()
        func verify(_ value: String, _ client: String = "example", _ nonce: String = "sample", _ time: Double = 1000)
            throws -> ChatGPTIdentity.Account
        {
            try ChatGPTIdentity.verify(
                value, keys: jwks, client: client, nonce: nonce, now: Date(timeIntervalSince1970: time))
        }
        XCTAssertEqual(try verify(jwt).subject, "person")
        XCTAssertThrowsError(try verify(jwt + "xxx"))
        XCTAssertThrowsError(try verify(token(issuer: "https://example.invalid")))
        XCTAssertThrowsError(try verify(jwt, "wrong"))
        XCTAssertThrowsError(try verify(jwt, "example", "wrong"))
        XCTAssertThrowsError(try verify(jwt, "example", "sample", 1010))
    }

    func testRestoringAnAccountIsOfflineThenConcurrentRequestsRotateOnlyOnce() async throws {
        typealias Registration = VoiceRegistration
        let scopes = "openid resource.invoke " + ChatGPTLogin.permission
        func tokens(_ granted: String?) -> Registration.Tokens {
            .init(
                accessToken: "sample", refreshToken: "before", tokenType: "Bearer",
                expiresIn: 10, scope: granted, idToken: nil)
        }
        XCTAssertThrowsError(try Registration.Credential(tokens(nil)))
        XCTAssertThrowsError(try Registration.Credential(tokens("openid resource.invoke")))
        let model = ChatGPTModel(
            slug: "sample", displayName: "Sample", visibility: "list", supportedReasoningLevels: nil,
            inputModalities: nil)
        let registration = Registration(
            client: "example", account: .init(subject: "example", email: nil),
            credential: try .init(tokens(scopes)), selected: model.slug,
            models: [
                model,
                .init(
                    slug: ChatGPTModel.terra, displayName: "Terra", visibility: "list", supportedReasoningLevels: nil,
                    inputModalities: ["image", "text"]),
            ])
        let initial = VoiceProfiles(profiles: [registration], selected: registration.client)
        var saved = initial
        let server = VoiceAuthTransport()
        let reads = Mutex(0)
        let plan = ChatGPTPlan(
            load: {
                reads.withLock { $0 += 1 }
                return initial
            }, save: { saved = $0 },
            browser: { _ in
                XCTFail("Unexpected browser")
                throw VoiceServiceError.callback
            }, fetch: { try await server.send($0) })
        plan.prepareAtLaunch()
        XCTAssertTrue(plan.busy)
        plan.restore()
        XCTAssertFalse(plan.ready)
        let startup = ContinuousClock.now + .milliseconds(350)
        while plan.busy && ContinuousClock.now < startup { await Task.yield() }
        XCTAssertTrue(plan.ready)
        let atLaunch = await server.requests
        XCTAssertTrue(atLaunch.isEmpty)
        plan.prepareForVoice()
        let deadline = ContinuousClock.now + .milliseconds(350)
        while await server.requests.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        let prepared = await server.requests
        XCTAssertEqual(prepared, ["/api/accounts/oauth/token"])
        async let one = plan.session()
        async let two = plan.session()
        let sessions = try await [one, two]
        XCTAssertEqual(sessions.map(\.token), ["new", "new"])
        XCTAssertEqual(saved.active?.credential?.refresh, "after")
        // Starting another conversation in the same app should reuse the
        // refreshed session without asking the Keychain for the original item.
        plan.closeVoice()
        plan.restore()
        let next = try await plan.session()
        XCTAssertEqual(next.token, "new")
        let voice = try await plan.session(forVoice: true)
        XCTAssertEqual(voice.model.slug, ChatGPTModel.terra)
        XCTAssertEqual(next.model.slug, model.slug)
        XCTAssertEqual(saved.active?.selected, model.slug)
        XCTAssertEqual(reads.withLock { $0 }, 1)
        plan.prepareForVoice()
        plan.refresh()
        while plan.busy { await Task.yield() }
        XCTAssertEqual(plan.currentName, "Example")
        do {
            _ = try await plan.session(forVoice: true)
            XCTFail("A different catalog model cannot silently replace Terra.")
        } catch { XCTAssertEqual(error as? VoiceServiceError, .terraUnavailable) }
        plan.signOut()
        while plan.busy { await Task.yield() }
        let urls = await server.requests
        XCTAssertEqual(urls, ["/api/accounts/oauth/token", "/v1/models", "/api/accounts/oauth/revoke"])
        XCTAssertFalse(plan.ready)
        XCTAssertNil(saved.active?.credential)
        XCTAssertEqual(saved.active?.client, "example")
    }
}
