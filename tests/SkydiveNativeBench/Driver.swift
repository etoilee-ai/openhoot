import Foundation
import OpenHootContracts

/// Measures just the desktop floor. There is no model or cloud call in this driver.
@main
enum Driver {
    @MainActor
    static func targets(on bench: NativeBench) async throws -> [String] {
        let request = SkydiveAction(target: "desktop_snapshot", arguments: Data(#"{"include_bounds":true}"#.utf8))
        guard case .verified(let text) = await bench.perform(request) else {
            throw NativeBench.Failure.unavailable
        }
        return text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ")
            guard fields.count >= 3, fields[1] == "button", fields[2] == "Target" else { return nil }
            return String(fields[0])
        }
    }

    /// Observe and act through the same window-bound protocol as a desktop plan.
    /// No scoring timestamps or readiness events drive the next action.
    @MainActor
    static func runDynamic(_ bench: NativeBench, rounds: Int) async throws {
        let lease = UUID()
        var focus = bench.context?.id
        bench.onContext = { focus = $0?.id }
        defer { bench.onContext = nil }
        var read = SkydiveAction(
            target: "desktop_snapshot", arguments: Data(#"{"include_bounds":true,"timeout_ms":450}"#.utf8))
        read.planID = lease
        for _ in 1...rounds {
            let text: String
            switch await bench.perform(read) {
            case .verified(let result), .inputObserved(let result): text = result
            default: throw NativeBench.Failure.unavailable
            }
            let page = try JSONDecoder().decode(SkydivePlanPage.self, from: Data(text.utf8))
            guard let current = focus, page.focusID == current else { throw NativeBench.Failure.lostWindow }
            let matches = page.controls.filter { $0.role == "button" && $0.label == "Target" }
            guard matches.count == 1, !matches[0].states.contains("ambiguous") else {
                throw NativeBench.Failure.unavailable
            }
            var click = SkydiveAction(
                target: "desktop_click", arguments: try JSONEncoder().encode(["ref_id": matches[0].ref]))
            click.planID = lease
            switch await bench.perform(click) {
            case .verified, .delivered: break
            default: throw NativeBench.Failure.missedClick
            }
            read.planWait = .init(role: "button", label: "Target", state: nil, timeoutMilliseconds: 900)
        }
        try await bench.awaitSummary()
        guard bench.intervals.count == bench.times.count - 1 else { throw NativeBench.Failure.missingEvent }
        for (index, ms) in bench.times.enumerated() {
            print(
                "Round", index + 1, "ready_to_hit_ms", ms, "interval_ms",
                index == 0 ? "n/a" : String(bench.intervals[index - 1]))
        }
        guard bench.wrong == 0 && bench.missed == 0 else { throw NativeBench.Failure.missedClick }
    }

    @MainActor static func main() async {
        let args = CommandLine.arguments
        guard args.count == 3 || args.count == 4 && ["--perturb", "--dynamic"].contains(args[3]),
            let rounds = Int(args[1]), let seed = UInt64(args[2])
        else {
            print("Usage: Driver rounds seed [--perturb | --dynamic]")
            exit(2)
        }
        let bench = NativeBench()
        do {
            defer { bench.close() }
            let dynamic = args.last == "--dynamic"
            _ = try await bench.begin(rounds: rounds, seed: seed, dynamic: dynamic)
            if dynamic {
                try await runDynamic(bench, rounds: rounds)
                print(bench.summary)
                return
            }
            if args.last == "--perturb" {
                guard try await targets(on: bench).count == 1 else { throw NativeBench.Failure.unavailable }
                try await bench.hold()
                guard try await targets(on: bench).isEmpty else { throw NativeBench.Failure.unavailable }
                try await bench.replace()
            }
            for round in 1...rounds {
                let matches = try await targets(on: bench)
                guard matches.count == 1 else { throw NativeBench.Failure.unavailable }
                let arguments = try JSONEncoder().encode(["ref_id": matches[0]])
                _ = await bench.perform(.init(target: "desktop_click", arguments: arguments))
                try await bench.awaitHit(round)
                print("Round", round, "ms", bench.times[round - 1])
            }
            try await bench.awaitSummary()
            print(bench.summary)
        } catch {
            print(error, bench.summary)
            exit(1)
        }
    }
}
