#if DEBUG
    import Foundation
    import Testing

    @testable import OpenHootContracts
    @testable import OpenHootDesktop
    @testable import OpenHootInterface
    @testable import OpenHootPresentation

    private final class RouterProtocol: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let key = request.value(forHTTPHeaderField: "Authorization") ?? ""
            let status: Int
            let text: String
            if request.url?.lastPathComponent == "key" {
                status = key.hasSuffix("invalid") ? 401 : 200
                text = #"{"data":{"limit_remaining":0.25}}"#
            } else if key.hasSuffix("normal") {
                status = 200
                text = "data: " + #"{"type":"response.completed","response":{"id":"ok","output":[]}}"# + "\n\n"
            } else if key.hasSuffix("stream") {
                status = 200
                text = "data: " + #"{"type":"response.failed","response":{"error":{"code":"429"}}}"# + "\n\n"
            } else {
                status = 402
                text = ""
            }
            client?.urlProtocol(
                self,
                didReceive: HTTPURLResponse(
                    url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    @MainActor
    struct SkydiveProviderTests {
        private let payload = Data(#"{"type":"response.create","input":[{"role":"user","content":"test"}]}"#.utf8)

        private func router(_ name: String = "normal") -> SkydiveRouterAccount {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [RouterProtocol.self]
            return SkydiveRouterAccount(
                contents: "OPENROUTER_API_KEY=local-test-credential-\(name)",
                session: URLSession(configuration: config))
        }

        @Test func providerLimitIsNotConsumedByCancelledStreams() async throws {
            let account = router()
            defer { account.session.invalidateAndCancel() }
            try await account.prepare()
            let lane = SkydiveRouterLane(.control, account: account)
            for _ in 0..<64 {
                let id = try await lane.prepare(model: SkydiveCodexSelection.defaultModel)
                try await lane.send(payload, connection: id)
                lane.close(connection: id)
            }
            let id = try await lane.prepare(model: SkydiveCodexSelection.defaultModel)
            defer { lane.close(connection: id) }
            try await lane.send(payload, connection: id)
            let data = try await lane.receive(connection: id)
            #expect(String(decoding: data, as: UTF8.self).contains("response.completed"))
        }

        @Test func changingKeysRequiresFreshAuthentication() async throws {
            let account = router()
            defer { account.session.invalidateAndCancel() }
            try await account.prepare()
            account.entry = "local-test-credential-invalid"
            #expect(throws: SkydiveCodexIssue.routerKey) { _ = try account.request(Data()) }
            await #expect(throws: SkydiveCodexIssue.routerKey) { try await account.prepare() }
        }

        @Test func lanePropagatesHTTPAndStreamErrorsWithoutForwardingTheBody() async throws {
            let cases: [(String, SkydiveCodexIssue)] = [("http", .routerCredits), ("stream", .routerRateLimit)]
            for (name, issue) in cases {
                let account = router(name)
                defer { account.session.invalidateAndCancel() }
                try await account.prepare()
                let lane = SkydiveRouterLane(.control, account: account)
                let id = try await lane.prepare(model: SkydiveCodexSelection.defaultModel)
                defer { lane.close(connection: id) }
                try await lane.send(payload, connection: id)
                await #expect(throws: issue) { _ = try await lane.receive(connection: id) }
            }
            #expect(SkydiveRouterAccount.issue(status: 429) == .routerRateLimit)
            #expect(SkydiveRouterAccount.issue(status: 401) == .routerKey)
            #expect(SkydiveRouterLane.issue(event: ["error": ["code": 402]]) == .routerCredits)
        }

        @Test func devDefaultsToTheLocalKeyAndEditsStayInMemory() {
            let sample = String(repeating: "x", count: 24)
            let contents = """
                # OPENROUTER_API_KEY=ignored
                export OPENROUTER_API_KEY = "\(sample)" # local
                """
            let account = SkydiveRouterAccount(contents: contents)
            #expect(account.entry == sample)
            #expect(account.configured)
            account.entry = ""
            #expect(!account.configured)
            #expect(!SkydiveRouterAccount(available: false, contents: contents).configured)
            let manual = SkydiveRouterAccount()
            #expect(!manual.configured)
            manual.entry = sample
            #expect(manual.configured)
            #expect(!SkydiveRouterAccount().configured)
        }

        @Test func providerSwitchPreservesCodexAndCannotRedirectAnActiveSession() throws {
            let name = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            defaults.set("high", forKey: AppPreferences.skydiveCodexEffortKey)
            let state = SkydivePresentation()
            state.load(from: defaults, openRouter: true)
            #expect(state.usesOpenRouter && state.reasoningEffort == .none)
            state.setReasoningEffort(.medium)
            state.setFast(false)
            state.codexIssue = .usageLimit
            #expect(state.codexProblem.english.contains("OpenRouter"))
            for notice in [
                SkydiveNotice.usageLimit, .codexUnavailable, .routerRateLimit, .routerCredits,
                .routerKey,
            ] {
                let text = state.failureText(notice.rawValue)
                #expect(text.english.contains("OpenRouter") && text.chinese.contains("OpenRouter"))
                #expect(!text.english.contains("ChatGPT") && !text.chinese.contains("ChatGPT"))
            }
            state.setOpenRouter(false)
            #expect(state.failureText(SkydiveNotice.usageLimit.rawValue).english.contains("ChatGPT"))
            #expect(state.codexIssue == nil)
            #expect(!state.usesOpenRouter && state.reasoningEffort == .high)
            #expect(defaults.object(forKey: AppPreferences.skydiveCodexFastKey) == nil)
            state.setOpenRouter(true)
            #expect(!state.codexSelection.fast && state.reasoningEffort == .medium)
            state.phase = .codex
            #expect(state.phaseTitle.contains("OpenRouter"))
            state.phase = .listening
            state.setOpenRouter(false)
            #expect(state.usesOpenRouter)
            let reopened = SkydivePresentation()
            reopened.load(from: defaults)
            #expect(!reopened.usesOpenRouter && reopened.reasoningEffort == .high)
        }
    }
#endif
