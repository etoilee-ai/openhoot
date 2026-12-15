import Foundation
import OpenHootContracts
import OpenHootInterface

/// A bounded view of the current app session. No transcript, capture ID or timestamp is retained.
package struct DictationStatistics {
    package typealias Outcome = UsageEvent.DictationOutcome

    package struct Timing {
        package let count: Int
        package let median: Int
        package let p95: Int

        init?(_ durations: [Int]) {
            let values = durations.filter { $0 >= 0 }.sorted()
            guard !values.isEmpty else { return nil }
            count = values.count
            let lower = values[(count - 1) / 2]
            let upper = values[count / 2]
            median = upper - (upper - lower) / 2
            p95 = values[(values.count * 95 - 1) / 100]
        }
    }

    private struct Sample {
        let outcome: Outcome
        let recognitionMS: Int?
        let polishMS: Int?
        let polishFailed: Bool
    }

    package static let limit = 100
    private var samples: [Sample] = []

    package var count: Int { samples.count }
    package func count(_ outcome: Outcome) -> Int { samples.filter { $0.outcome == outcome }.count }
    package var delivered: Int { count(.inserted) + count(.copied) }
    package var attempts: Int { count - count(.cancelled) }
    package var failures: Int {
        count(.copyFailed) + count(.recognitionFailed) + count(.captureFailed) + count(.timeout)
    }
    package var polishFailures: Int { samples.filter(\.polishFailed).count }
    package var recognition: Timing? { Timing(samples.compactMap(\.recognitionMS)) }
    package var polish: Timing? { Timing(samples.compactMap(\.polishMS)) }

    mutating func append(_ outcome: Outcome, transcript: DictationTranscript?) {
        if samples.count == Self.limit { samples.removeFirst() }
        samples.append(
            Sample(
                outcome: outcome, recognitionMS: transcript?.recognitionMS, polishMS: transcript?.polishMS,
                polishFailed: transcript?.polishFailed == true))
    }
}
