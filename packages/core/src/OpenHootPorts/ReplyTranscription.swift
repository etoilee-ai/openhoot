import Foundation
import OpenHootDomain

/// Hears one spoken reply to a card while it is spoken, so the card can show its words as they
/// come (owner 2026-12-04). Each push returns the words found so far; `finish` returns the rest,
/// and its final tokens are the reply.
@MainActor
package struct ReplyTranscription {
    package let push: (Data) async throws -> [SpeechToken]
    package let finish: () async throws -> [SpeechToken]
    package let cancel: () async -> Void

    package init(
        push: @escaping @MainActor (Data) async throws -> [SpeechToken],
        finish: @escaping @MainActor () async throws -> [SpeechToken],
        cancel: @escaping @MainActor () async -> Void
    ) {
        self.push = push
        self.finish = finish
        self.cancel = cancel
    }
}
