import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

@MainActor
struct SubscriptionPolishTests {
    @Test func selectionUsesConnectedFastFamiliesAndWithdrawsThemOnSignOut() async {
        var snapshot = ExecutorsSnapshot(
            preferred: .codex,
            executors: [
                .init(id: .codex, state: .unchecked, saved: true, verifiedAt: 12),
                .init(id: .claude, state: .ready),
            ])
        var lookups = [PolishProvider]()
        let catalog = SubscriptionPolishCatalog { source in
            lookups.append(source)
            return source.title
        }
        var visible = [PolishProvider: String]()
        var selected: PolishProvider?
        catalog.changed = {
            visible = $0
            selected = $1
        }
        catalog.update(snapshot, preferred: nil)
        await catalog.waitUntilSettled()
        #expect(visible == [.codex: "Codex", .claude: "Claude"])
        #expect(selected == .codex)
        catalog.update(snapshot, preferred: .claude)
        #expect(selected == .claude)
        #expect(lookups.count == 2)
        snapshot.executors[1].state = .signedOut
        catalog.update(snapshot, preferred: .claude)
        #expect(visible[.claude] == nil)
        await catalog.waitUntilSettled()
        #expect(selected == .codex)
        snapshot.executors[0].verifiedAt = nil
        catalog.update(snapshot, preferred: .codex)
        #expect(visible.isEmpty && selected == nil)
    }

    @Test func unknownFastFamilyAndCancelledLookupDoNotInventAChoice() async {
        let snapshot = ExecutorsSnapshot(preferred: .codex, executors: [.init(id: .codex, state: .ready)])
        var attempts = 0
        let catalog = SubscriptionPolishCatalog { _ in
            attempts += 1
            return attempts == 1 ? nil : "Fast"
        }
        var empty = false
        catalog.changed = { models, preference in empty = models.isEmpty && preference == nil }
        catalog.update(snapshot, preferred: .codex)
        await catalog.waitUntilSettled()
        #expect(empty)
        catalog.update(snapshot, preferred: .codex, force: true)
        catalog.update(nil, preferred: nil)
        await Task.yield()
        #expect(empty)
    }

    @Test func subscriptionNeverOptsInAnIneligibleCaptureOrEnablesAudioByItself() throws {
        #expect(
            SubscriptionPolishRoute(provider: nil, ordinaryMicrophone: true, audioReview: true, parallel: true) == nil)
        for provider in PolishProvider.allCases {
            #expect(
                SubscriptionPolishRoute(
                    provider: provider, ordinaryMicrophone: false, audioReview: true, parallel: true) == nil)
            for review in [true, false] {
                let route = try #require(
                    SubscriptionPolishRoute(
                        provider: provider, ordinaryMicrophone: true, audioReview: review, parallel: true))
                #expect(route.proofreading == review)
                #expect(route.parallel == (review && provider == .codex))
            }
        }
    }

    @Test func paragraphBoundaryAndInternalBreaksAreDistinctFromDraftText() throws {
        let result = try AstraWordReviewExchange.parsePolish(#"{"text":"\n\n第二项。\n下一行。","review":true}"#)
        #expect(result.text == "第二项。\n下一行。")
        #expect(result.separator == "\n\n")
    }
}
