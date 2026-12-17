import Foundation

/// A short, untrusted description of one foreground surface. It never grants control authority.
package struct SkydiveScreenContext: Codable, Sendable, Equatable {
    package let id: UUID
    package let app: String
    package let bundle: String?
    package let appVersion: String?
    package let title: String?
    package let focus: String?
    package let controls: [String]
    /// Optional on older peers. Each role corresponds to one nearby label.
    package let controlRoles: [String]?

    package init(
        id: UUID, app: String, bundle: String? = nil, title: String? = nil, focus: String? = nil,
        controls: [String] = [], controlRoles: [String]? = nil, appVersion: String? = nil
    ) {
        self.id = id
        self.app = String(app.prefix(72))
        self.bundle = bundle.map { String($0.prefix(128)) }
        self.appVersion = appVersion.flatMap { (1...64).contains($0.utf8.count) ? $0 : nil }
        self.title = title.map { String($0.prefix(96)) }
        self.focus = focus.map { String($0.prefix(96)) }
        self.controls = controls.prefix(10).map { String($0.prefix(48)) }
        self.controlRoles = controlRoles.flatMap { roles in
            roles.count == controls.count ? Array(roles.prefix(10)) : nil
        }
    }
}
