import CryptoKit
import Foundation
import OpenHootContracts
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
final class SkydiveChatGPTLoginTests: XCTestCase {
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
            credential: try .init(tokens(scopes)),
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
        plan.loadIfNeeded()
        plan.loadIfNeeded()
        await plan.restored()
        XCTAssertTrue(plan.isConnected)
        XCTAssertTrue(plan.supports(.init(model: model.slug, effort: .none)))
        XCTAssertTrue(plan.supports(.init(model: model.slug, effort: .high)))
        XCTAssertFalse(plan.supports(.init(model: "missing")))
        let atLaunch = await server.requests
        XCTAssertTrue(atLaunch.isEmpty)
        async let one = plan.session(model: model.slug)
        async let two = plan.session(model: model.slug)
        let sessions = try await [one, two]
        XCTAssertEqual(sessions.map(\.token), ["new", "new"])
        XCTAssertEqual(saved.active?.credential?.refresh, "after")
        XCTAssertTrue(plan.isCurrent(sessions[0]))
        let next = try await plan.session(model: ChatGPTModel.terra)
        XCTAssertEqual(next.model.slug, ChatGPTModel.terra)
        XCTAssertEqual(reads.withLock { $0 }, 1)
        plan.refresh()
        await settle(plan)
        XCTAssertFalse(plan.isCurrent(next))
        do {
            _ = try await plan.session(model: ChatGPTModel.terra)
            XCTFail("A different catalog model cannot silently replace Terra.")
        } catch { XCTAssertEqual(error as? VoiceServiceError, .models) }
        let active = try await plan.session(model: "example-model")
        XCTAssertTrue(plan.isCurrent(active))
        plan.signOut()
        await settle(plan)
        let urls = await server.requests
        XCTAssertEqual(urls, ["/api/accounts/oauth/token", "/v1/models", "/api/accounts/oauth/revoke"])
        XCTAssertFalse(plan.isConnected)
        XCTAssertTrue(plan.modelOptions.isEmpty)
        XCTAssertFalse(plan.isCurrent(active))
        XCTAssertNil(saved.active?.credential)
        XCTAssertEqual(saved.active?.client, "example")
    }

    func testDeclinedScopeCannotOpenModelSessionOrReplaceExistingRegistration() async throws {
        let store = VoiceProfiles()
        var records = store
        let plan = ChatGPTPlan(
            load: { store }, save: { records = $0 },
            browser: { login in
                XCTAssertEqual(login.host, store.host)
                return .init(code: "mock", client: "registered", redirect: ChatGPTLogin.callback(42223))
            },
            fetch: { request in
                XCTAssertEqual(request.url?.path, "/api/accounts/oauth/token")
                throw VoiceServiceError.scope
            })
        plan.signIn()
        await settle(plan)
        XCTAssertFalse(plan.isConnected)
        XCTAssertEqual(records.profiles.first?.client, "registered")
        XCTAssertNil(records.profiles.first?.credential)
        XCTAssertEqual(plan.errorMessage, VoiceServiceError.scope.localizedDescription)
        do {
            _ = try await plan.session(model: "sample")
            XCTFail("An unauthorized user should not get access.")
        } catch { XCTAssertEqual(error as? VoiceServiceError, .signIn) }
    }

    func testCatalogFiltersDuplicatesAndTextOnlyModels() throws {
        let models = try ChatGPTPlan.catalog(
            Data(
                """
                {"models":[
                   {"slug":"vision","display_name":"Example","visibility":"list","input_modalities":["text","image"]},
                   {"slug":"vision","display_name":"Example duplicate","visibility":"list"},
                   {"slug":"other","display_name":"Text","visibility":"list","input_modalities":["text"]},
                   {"slug":"hidden","display_name":"Hidden","visibility":"hide"},
                   {"slug":"malformed"}
                ]}
                """.utf8))
        XCTAssertEqual(models.map(\.displayName), ["Example"])
    }

    func testCatalogHonorsExplicitTiersAndReasoningWhilePreservingServerOrder() throws {
        let models = try ChatGPTPlan.catalog(
            Data(
                """
                {"models":[
                    {"slug":"gpt-6.1-terra","display_name":"Terra","visibility":"list",
                     "supported_reasoning_levels":[{"effort":"low"}],"service_tiers":[{"id":"priority"}]},
                    {"slug":"normal","display_name":"Normal","visibility":"list",
                     "supported_reasoning_levels":["high"],"service_tiers":["default"]},
                    {"slug":"no-tiers","display_name":"No tiers","visibility":"list","additional_speed_tiers":[]},
                    {"slug":"unspecified","display_name":"Unspecified","visibility":"list"},
                    {"slug":"unsupported","display_name":"Unsupported","visibility":"list",
                     "supported_reasoning_levels":["unrecognized"]}
                ]}
                """.utf8))
        let options = models.compactMap(\.option)
        XCTAssertEqual(options.map(\.id), ["gpt-6.1-terra", "normal", "no-tiers", "unspecified"])
        XCTAssertEqual(options.map(\.supportsFast), [true, false, false, true])
        XCTAssertEqual(
            options.map(SkydiveReasoningEffort.available),
            [[.none, .low], [.high], SkydiveReasoningEffort.allCases, SkydiveReasoningEffort.allCases])
        let restored = try JSONDecoder().decode([ChatGPTModel].self, from: JSONEncoder().encode(models))
        XCTAssertEqual(restored.compactMap(\.option), options)
    }

    private func settle(_ plan: ChatGPTPlan) async {
        let deadline = ContinuousClock.now + .milliseconds(500)
        while plan.busy && .now < deadline { await Task.yield() }
        XCTAssertFalse(plan.busy)
    }
}
