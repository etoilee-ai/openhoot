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

    @MainActor static func main() async {
        let args = CommandLine.arguments
        guard args.count == 3 || args.count == 4 && args[3] == "--perturb",
            let rounds = Int(args[1]), let seed = UInt64(args[2])
        else {
            print("Usage: Driver rounds seed [--perturb]")
            exit(2)
        }
        let bench = NativeBench()
        do {
            defer { bench.close() }
            _ = try await bench.begin(rounds: rounds, seed: seed)
            if args.count == 4 {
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
