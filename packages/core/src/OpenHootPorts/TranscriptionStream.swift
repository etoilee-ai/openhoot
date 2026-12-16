import Foundation
import OpenHootDomain

import struct OpenHootContracts.CoreProblem

package struct CaptureProblem: Equatable {
    package init(active: CoreProblem, allowsPartialResult: Bool = true) {
        self.active = active
        self.allowsPartialResult = allowsPartialResult
    }
    package let active: CoreProblem
    /// When stop reports this issue, can confirmed words still be used for dictation and final detection?
    package let allowsPartialResult: Bool
}

@MainActor
package protocol TranscriptionStream: AnyObject {
    /// Time in recognition calls, excluding idle microphone time. Absent when unavailable.
    var recognitionTime: Duration? { get }
    var onTokens: ([SpeechToken]) -> Void { get set }
    var onFailure: (CaptureProblem) -> Void { get set }
    /// The local model is ready to process audio.
    var onReady: () -> Void { get set }
    var diagnostics: [String: Any] { get }
    /// Set before start to require this much silence after speech for an endpoint.
    func requireEndpointPause(milliseconds: Int)
    /// Called on voice activity transitions, before the first speculative words are needed.
    func observeSpeech(_ changed: @escaping @MainActor (Bool) -> Void)
    func start()
    func push(_ data: Data)
    func stop() async -> CaptureProblem?
    func close()
    func shutdown() async
}

extension TranscriptionStream {
    package var recognitionTime: Duration? { nil }
    package var diagnostics: [String: Any] { [:] }
    package func requireEndpointPause(milliseconds: Int) {}
    package func observeSpeech(_ changed: @escaping @MainActor (Bool) -> Void) {}
    package func shutdown() async { close() }
}
