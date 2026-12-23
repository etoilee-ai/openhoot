import Foundation
import OpenHootDomain

import struct OpenHootContracts.CoreProblem
import struct OpenHootContracts.DictationRisk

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
    func requestWordRisk()
    func wordReviewRisk(for text: String) -> DictationRisk?
    var onTokens: ([SpeechToken]) -> Void { get set }
    var onFailure: (CaptureProblem) -> Void { get set }
    /// The local model is ready to process audio.
    var onReady: () -> Void { get set }
    var diagnostics: [String: Any] { get }
    /// Set before start to require this much silence after speech for an endpoint.
    func requireEndpointPause(milliseconds: Int)
    func start()
    func push(_ data: Data)
    func stop() async -> CaptureProblem?
    func close()
    func shutdown() async
}

extension TranscriptionStream {
    package var recognitionTime: Duration? { nil }
    package func requestWordRisk() {}
    package func wordReviewRisk(for text: String) -> DictationRisk? { nil }
    package var diagnostics: [String: Any] { [:] }
    package func requireEndpointPause(milliseconds: Int) {}
    package func shutdown() async { close() }
}
