import Foundation
import OpenHootContracts

/// Measure the work itself. A prepared result can be consumed later without
/// counting the time spent waiting for the next utterance as inference.
@MainActor
final class SkydiveWorkTrace {
    typealias Report = @MainActor (SkydiveWorkActivity) -> Void
    private let id = UUID()
    private let kind: SkydiveWorkActivity.Kind
    private let report: Report
    private let start = ContinuousClock.now
    private var state: SkydiveWorkActivity.State = .started
    private var elapsed: Int?

    init(_ kind: SkydiveWorkActivity.Kind, detail: String? = nil, report: @escaping Report) {
        self.kind = kind
        self.report = report
        report(.init(id: id, kind: kind, state: .started, detail: detail.map { String($0.prefix(128)) }))
    }

    func update(_ next: SkydiveWorkActivity.State, detail: String? = nil) {
        guard state == .started || state == .ready, state != next, next != .started else { return }
        if elapsed == nil { elapsed = Int((ContinuousClock.now - start) / .milliseconds(1)) }
        state = next
        report(
            .init(id: id, kind: kind, state: next, detail: detail.map { String($0.prefix(128)) }, milliseconds: elapsed)
        )
    }
}
