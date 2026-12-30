import Foundation

package enum MeetingLink {
    private static let prefix: String = {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let schemes = types?.first?["CFBundleURLSchemes"] as? [String]
        return "\(schemes?.first ?? "openhoot")://meeting/"
    }()

    package static func url(for id: UUID) -> URL {
        URL(string: prefix + id.uuidString)!
    }

    /// Match the entire link before interpreting it. No query, fragment, credentials or extra path.
    package static func noteID(from url: URL) -> UUID? {
        guard let id = UUID(uuidString: url.lastPathComponent),
            url.absoluteString.lowercased() == Self.url(for: id).absoluteString.lowercased()
        else { return nil }
        return id
    }
}
