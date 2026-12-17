import Foundation
import OpenHootConnectorContracts

extension VoiceModelRequest {
    /// A released speech capture or the last native result may bind input.
    /// Tool text, assistant messages and earlier views cannot nominate a window.
    var surface: LocalToolPicture? {
        guard draft == nil, judge == nil else { return nil }
        if case .screen(_, let images) = input.last, let speechFrame, images.last == speechFrame.data {
            return speechFrame
        }
        guard case .result(_, _, let pictures) = input.last,
            pictures.count == 1, let picture = pictures.first,
            picture.view != nil, !picture.data.isEmpty
        else { return nil }
        return picture
    }
}

/// Keep directional observations compact. The current frame determines which
/// moves are effective, never how long the task may run.
struct VoiceSteering {
    /// Each step is a fresh choice. No command is retained for local playback.
    struct Step: Sendable {
        static let directions = ["L", "R", "U", "D"]
        let last: String
        let excluded: Set<String>
        var region: SteeringRegion? = nil
        var needsOverview = false
        var available: [String] { Self.directions.filter { !excluded.contains($0) } }
    }

    private(set) var next: Step?
    private var ineffective: Set<String> = []
    private var groupSizes: [Int] = []
    private var end: Int?
    private var area: SteeringRegion?
    private var observations = 0

    mutating func record(
        direction: String, from previous: LocalToolPicture?, result: LocalToolOutput,
        input: inout [VoiceItem], groupSize: Int, region: SteeringRegion? = nil
    ) {
        // Retain whole call/receipt pairs, never orphaning a result on a reconnect.
        // A question, correction or any other tool separates two runs.
        let start = input.count - groupSize
        next = nil
        if end != start || region != nil {
            area = region
            observations = 0
            groupSizes.removeAll()
            ineffective.removeAll()
        }
        if groupSizes.count == 4 {
            let first = start - groupSizes.reduce(0, +)
            input.removeSubrange(first..<(first + groupSizes.removeFirst()))
        }
        groupSizes.append(groupSize)
        end = input.count

        if result.outcome == .refreshed { ineffective.removeAll() }
        guard let previous, let prior = previous.view, result.outcome == .returned,
            result.pictures.count == 1, let next = result.pictures.first, !next.data.isEmpty,
            let current = next.view, current.app == prior.app, current.window == prior.window, current.id != prior.id
        else { return }
        let changed = current.changed ?? (next.data != previous.data)
        if changed { ineffective.removeAll() } else { ineffective.insert(direction) }
        observations += 1
        self.next = Step(
            last: direction, excluded: ineffective, region: area,
            needsOverview: !changed || observations.isMultiple(of: 8))
    }
}
