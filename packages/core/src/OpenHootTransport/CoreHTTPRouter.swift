import Foundation
import OpenHootApplication
import OpenHootConfiguration
import OpenHootContracts
import OpenHootSupport

/// HTTP routing and resource delivery stay outside application workflows.
@MainActor
package struct CoreHTTPRouter {
    private let engine: CoreEngine
    package init(engine: CoreEngine) { self.engine = engine }
    package func request(method: String, path: String, body: Data) async -> (Int, Data, String) {
        let json = "application/json; charset=utf-8"
        let intentModels = "/api/models/intent/"
        if method == "GET", path.hasPrefix(intentModels) {
            let components = path.dropFirst(intentModels.count).split(separator: "/")
            guard let provider = components.first, let agent = ExecutorsSnapshot.ID(rawValue: String(provider)) else {
                return error(404, "Unknown intent model provider.")
            }
            if components.count == 2, let request = UUID(uuidString: String(components[1])) {
                guard let update = engine.intentModelCatalogUpdate else {
                    return error(503, "Local agent catalogs are unavailable.")
                }
                do {
                    let result = try await update(agent, request)
                    return (200, try JSONEncoder().encode(result), json)
                } catch { return self.error(503, error.localizedDescription) }
            }
            guard components.count == 1 else { return error(404, "Unknown model catalog request.") }
            guard let list = engine.listIntentModels else { return error(503, "Local agent catalogs are unavailable.") }
            do {
                let choices = try await list(agent)
                return (200, try JSONEncoder().encode(choices), json)
            } catch { return self.error(503, error.localizedDescription) }
        }
        if method == "GET", path.hasPrefix("/api/diagnostics/live") {
            guard let url = URLComponents(string: path),
                url.path == "/api/diagnostics/live"
            else { return error(400, "Invalid live diagnostics route") }
            let items = url.queryItems ?? []
            guard items.count <= 1,
                items.allSatisfy({
                    $0.name == "after" && $0.value?.isEmpty == false
                        && ($0.value?.utf8.count ?? 0) <= 160
                        && $0.value!.utf8.allSatisfy {
                            (48...57).contains($0) || (97...122).contains($0) || $0 == 45
                                || $0 == 46
                        }
                })
            else { return error(400, "Invalid live diagnostics cursor") }
            do {
                let cursor = items.first?.value
                return (200, try await engine.traceUpdate(after: cursor), json)
            } catch { return self.error(503, "Live diagnostics interrupted") }
        }
        if method == "GET", path.hasPrefix("/api/diagnostics/runs") {
            guard let url = URLComponents(string: path),
                url.path == "/api/diagnostics/runs" || url.path.hasPrefix("/api/diagnostics/runs/")
            else { return error(400, "Invalid diagnostics route") }
            let items = url.queryItems ?? []
            guard Set(items.map(\.name)).count == items.count, items.allSatisfy({ $0.value != nil })
            else {
                return error(400, "Invalid diagnostics query")
            }
            let parts = url.path.dropFirst("/api/diagnostics/runs".count).split(separator: "/").map(
                String.init)
            let (status, data) = await RequestJournal.shared.response(
                home: engine.requestJournalHome, components: parts,
                query: Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value!) }))
            return (status, data, json)
        }
        if method == "GET", path.hasPrefix("/api/tasks/") {
            let parts = path.dropFirst("/api/tasks/".count).split(
                separator: "/", omittingEmptySubsequences: false
            ).map(String.init)
            guard parts.count >= 2, !parts[0].isEmpty,
                parts[0].utf8.count <= 64,
                parts[0].utf8.allSatisfy({
                    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                        || $0 == 45 || $0 == 95
                })
            else { return error(400, "Invalid task identifier") }
            if parts[1] == "calls" {
                guard parts.count == 2 || (parts.count == 3 && UUID(uuidString: parts[2]) != nil)
                else { return error(400, "Invalid task call identifier") }
                do {
                    let callID = parts.count == 3 ? parts[2].lowercased() : nil
                    guard let data = try engine.taskCalls(id: parts[0], callID: callID) else {
                        return error(404, "Task call not found")
                    }
                    return (200, data, json)
                } catch { return self.error(500, "Task calls unreadable") }
            }
            guard parts.count == 3, parts[1] == "revisions",
                let revision = Int(parts[2]), revision > 0, String(revision) == parts[2]
            else { return error(400, "Invalid task revision route") }
            do {
                guard let data = try engine.taskRevision(id: parts[0], revision: revision) else {
                    return error(404, "Task revision not found")
                }
                return (200, data, json)
            } catch {
                return self.error(500, "Task revision unreadable")
            }
        }
        switch (method, path) {
        case ("GET", "/health"): return (200, engine.healthSnapshot(), json)
        case ("GET", "/api/trace"): return (200, engine.traceSnapshot(), json)
        case ("GET", "/debug"):
            return debugResource("debug", extension: "html", type: "text/html; charset=utf-8", label: "page")
        case ("GET", "/debug/icon.svg"):
            return debugResource("icon", extension: "svg", type: "image/svg+xml", label: "icon")
        case ("GET", "/debug/mark.svg"):
            return debugResource("mark", extension: "svg", type: "image/svg+xml", label: "mark")
        default: return error(404, "Not found")
        }
    }
    private func debugResource(_ name: String, extension ext: String, type: String, label: String) -> (
        Int, Data, String
    ) {
        guard let file = CoreResources.url(forResource: name, withExtension: ext),
            let data = try? Data(contentsOf: file)
        else {
            return error(500, "Native debug \(label) resource is missing or unreadable")
        }
        return (200, data, type)
    }
    private func error(_ status: Int, _ message: String) -> (Int, Data, String) {
        (status, (try? jsonData(["error": message])) ?? Data(), "application/json; charset=utf-8")
    }
}
