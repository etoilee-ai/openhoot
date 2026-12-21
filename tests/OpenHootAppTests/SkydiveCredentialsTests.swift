import Foundation
import Testing

@testable import OpenHootDesktop

struct SkydiveCredentialsTests {
    private let support = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var store: VoiceProfileStore { VoiceProfileStore(support: support) }
    private var directory: URL { store.files.home.appending(path: "skydive/credentials") }
    private var file: URL { directory.appending(path: store.name) }

    private func permissions(_ item: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: item.path)
        return try #require(attributes[.posixPermissions] as? NSNumber).intValue
    }

    private func expiringRegistration() throws -> VoiceRegistration {
        VoiceRegistration(
            client: "sample", account: .init(subject: "sample", email: nil),
            credential: try .init(
                .init(
                    accessToken: "old", refreshToken: "original", tokenType: "Bearer", expiresIn: 5,
                    scope: "resource.invoke " + ChatGPTLogin.permission, idToken: nil)),
            models: [
                .init(
                    slug: "example", displayName: "Example", visibility: "list",
                    supportedReasoningLevels: nil, inputModalities: ["image"])
            ])
    }

    @MainActor
    @Test func selectingCodexRestoresAnExistingGrantAndOnlyStartsOAuthWhileSelected() async throws {
        let registration = try expiringRegistration()
        let profiles = VoiceProfiles(profiles: [registration], selected: registration.client)
        var attempts = 0
        func plan(_ saved: VoiceProfiles) -> ChatGPTPlan {
            ChatGPTPlan(
                load: { saved }, save: { _ in },
                browser: { _ in
                    attempts += 1
                    throw VoiceServiceError.cancelled
                })
        }
        let connected = plan(profiles)
        await connected.connectIfNeeded { true }
        #expect(connected.isConnected && !connected.authorizing)
        let empty = plan(VoiceProfiles())
        await empty.connectIfNeeded { false }
        #expect(!empty.isConnected && !empty.authorizing && attempts == 0)
        await empty.connectIfNeeded { true }
        while empty.busy { await Task.yield() }
        #expect(attempts == 1 && !empty.isConnected)
    }

    @MainActor
    @Test func renewingAnotherLanePreservesTheCurrentGrantOnly() async throws {
        let registration = try expiringRegistration()
        let profiles = VoiceProfiles(profiles: [registration], selected: registration.client)
        func makePlan() -> ChatGPTPlan {
            ChatGPTPlan(
                load: { profiles }, save: { _ in },
                fetch: { request in
                    #expect(request.url?.path == "/api/accounts/oauth/token")
                    let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                    if form.contains("refresh_token=original") {
                        return Data(
                            #"{"access_token":"first","refresh_token":"updated","token_type":"Bearer","expires_in":60}"#
                                .utf8)
                    }
                    #expect(form.contains("refresh_token=updated"))
                    return Data(#"{"access_token":"second","token_type":"Bearer","expires_in":3600}"#.utf8)
                })
        }

        let plan = makePlan()
        let main = try await plan.session(model: "example")
        let observer = try await plan.session(model: "example")
        #expect(main.token != observer.token)
        #expect(plan.isCurrent(main))
        #expect(plan.isCurrent(observer))
        let independent = try await makePlan().session(model: "example")
        #expect(main.token == independent.token)
        #expect(!plan.isCurrent(independent))
        plan.expired(registration.client)
        #expect(!plan.isCurrent(main))
        #expect(!plan.isCurrent(observer))
    }

    @MainActor
    @Test func restartsUseOnlyTheLatestGrantAndSignOutRemovesIt() async throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: support) }
        var profiles = try store.load()
        #expect(profiles.active == nil && profiles.profiles.isEmpty)
        #expect(!files.fileExists(atPath: file.path))
        let registration = try expiringRegistration()
        profiles.update(registration)
        profiles.selected = registration.client
        try store.save(profiles)
        #expect(try permissions(directory) == 0o700)
        #expect(try permissions(file) == 0o600)

        func reopen() -> ChatGPTPlan {
            let instance = VoiceProfileStore(support: support)
            return ChatGPTPlan(
                load: { try instance.load() }, save: { try instance.save($0) },
                browser: { _ in
                    Issue.record("Restoring a profile must not open a browser")
                    throw VoiceServiceError.callback
                },
                fetch: { request in
                    let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                    switch request.url?.path {
                    case "/api/accounts/oauth/token":
                        #expect(form.contains("refresh_token=original"))
                        return Data(
                            #"{"access_token":"new","refresh_token":"rotated","token_type":"Bearer","expires_in":3600}"#
                                .utf8)
                    case "/api/accounts/oauth/revoke":
                        #expect(form.contains("token=rotated"))
                        #expect(try instance.load().active?.credential == nil)
                        return Data()
                    default:
                        Issue.record("Unexpected request during credential restoration")
                        throw VoiceServiceError.network
                    }
                })
        }

        let first = reopen()
        let renewed = try await first.session(model: "example")
        #expect(renewed.token == "new")
        #expect(try store.load().active?.credential?.refresh == "rotated")
        #expect(try permissions(file) == 0o600)
        let second = reopen()
        let restored = try await second.session(model: "example")
        #expect(restored.token == "new")
        second.signOut()
        let deadline = ContinuousClock.now + .milliseconds(500)
        while second.busy && .now < deadline { await Task.yield() }
        #expect(!second.busy && !second.isConnected && second.errorMessage == nil)
        #expect(!second.isCurrent(restored))
        let signedOut = try store.load()
        #expect(signedOut.host == profiles.host)
        #expect(signedOut.active?.credential == nil)
        #expect(try files.contentsOfDirectory(atPath: directory.path) == [store.name])
        let third = reopen()
        await third.restored()
        #expect(!third.isConnected && third.models.isEmpty)
    }

    @Test func corruptCredentialsAreNeverTreatedAsFirstRun() throws {
        defer { try? FileManager.default.removeItem(at: support) }
        try store.save(VoiceProfiles())
        let broken = Data("{".utf8)
        try broken.write(to: file)
        #expect(throws: (any Error).self) { _ = try store.load() }
        #expect(try Data(contentsOf: file) == broken)
    }

    @Test(arguments: ["file", "directory", "hardLink", "publicFile", "writableDirectory"])
    func unsafePathsCannotExposeOrReplaceAProfile(_ replacement: String) throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: support) }
        try store.save(VoiceProfiles())
        let original = try Data(contentsOf: file)
        let target = support.appending(path: "untouched")
        switch replacement {
        case "publicFile": try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        case "writableDirectory": try files.setAttributes([.posixPermissions: 0o777], ofItemAtPath: directory.path)
        case "hardLink": try files.linkItem(at: file, to: target)
        default:
            let item = replacement == "directory" ? directory : file
            try files.moveItem(at: item, to: target)
            try files.createSymbolicLink(at: item, withDestinationURL: target)
        }
        #expect(throws: (any Error).self) { _ = try store.load() }
        #expect(throws: (any Error).self) { try store.save(VoiceProfiles()) }
        #expect(try Data(contentsOf: file) == original)
    }
}
