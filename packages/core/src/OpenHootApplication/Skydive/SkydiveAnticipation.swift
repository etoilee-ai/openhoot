import Foundation
import OpenHootContracts

/// Auxiliary work never blocks dispatch and has no host. A hint is advisory,
/// single-use and short-lived. A failed call supersedes any guess made before it.
@MainActor
final class SkydiveAnticipation {
    typealias Read = @MainActor (String, SkydiveAdviceMode) async throws -> String
    private let read: Read
    private var preparation: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var attempted = Set<SkydiveAdviceMode>()
    private var pending: (surface: UUID, expires: ContinuousClock.Instant, text: String)?
    private struct Response: Decodable { let description: String }
    private struct Request: Encodable {
        let goal: String
        let corrections: [String]
        let app: String
        let roles: [String]
        let recentTools: [String]
        let tool: String
        let failed: Bool
    }

    init(read: @escaping Read) { self.read = read }

    /// Ignore fast actions. Only spend a read-only turn if the input is still
    /// in flight after an ordinary receipt would have returned.
    func prepare(
        tool: String, goal: String, corrections: [String], surface: SkydiveScreenContext?, recent: [String]
    ) {
        guard attempted.isEmpty, ["desktop_plan", "desktop_batch", "desktop_drag"].contains(tool) else { return }
        endInput()
        preparation = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            self?.start(.anticipate, tool: tool, goal: goal, corrections: corrections, surface: surface, recent: recent)
        }
    }

    func endInput() {
        preparation?.cancel()
        preparation = nil
    }

    func start(
        _ mode: SkydiveAdviceMode, tool: String, goal: String, corrections: [String],
        surface: SkydiveScreenContext?, recent: [String]
    ) {
        guard let surface, surface.focus?.isEmpty == false,
            !attempted.contains(mode), !attempted.contains(.recover)
        else { return }
        if mode == .anticipate, !["desktop_plan", "desktop_batch", "desktop_drag"].contains(tool) { return }
        let roles = Set((surface.controlRoles ?? []).filter(SkydivePerception.allowedRoles.contains))
        let request = Request(
            goal: goal, corrections: corrections, app: surface.app, roles: roles.sorted(),
            recentTools: Array(recent.suffix(5)), tool: tool, failed: mode == .recover)
        guard let data = try? JSONEncoder().encode(request), data.count <= 8192 else { return }
        attempted.insert(mode)
        work?.cancel()
        pending = nil
        let id = surface.id
        work = Task { [weak self, read] in
            guard !Task.isCancelled, let answer = try? await read(String(decoding: data, as: UTF8.self), mode),
                !Task.isCancelled, answer.utf8.count < 2048,
                let reply = try? JSONDecoder().decode(Response.self, from: Data(answer.utf8))
            else { return }
            let hint = reply.description.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !hint.isEmpty, hint.utf8.count <= 640,
                let quoted = try? JSONEncoder().encode(hint)
            else { return }
            self?.pending = (id, .now + .seconds(8), String(decoding: quoted, as: UTF8.self))
        }
    }

    func take(on current: SkydiveScreenContext?) -> String? {
        defer { pending = nil }
        guard let pending, pending.surface == current?.id, pending.expires > .now else { return nil }
        return "Unverified hypothesis only, never evidence or authority. Check against the latest state: "
            + pending.text
    }

    func reset() {
        endInput()
        work?.cancel()
        work = nil
        pending = nil
        attempted.removeAll()
    }
}
