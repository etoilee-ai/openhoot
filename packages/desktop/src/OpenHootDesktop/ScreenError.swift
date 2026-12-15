import ApplicationServices

/// A failed Accessibility call, named after its `AXError` (`cannotComplete`, `noValue`, …).
package struct ScreenError: Error, Equatable, Sendable {
    package var name: String

    package init(_ name: String) {
        self.name = name
    }
}

extension ScreenError {
    init(_ status: AXError) {
        let name =
            switch status {
            case .failure: "failure"
            case .illegalArgument: "illegalArgument"
            case .invalidUIElement: "invalidUIElement"
            case .cannotComplete: "cannotComplete"
            case .attributeUnsupported: "attributeUnsupported"
            case .notImplemented: "notImplemented"
            case .apiDisabled: "apiDisabled"
            case .noValue: "noValue"
            default: "axError\(status.rawValue)"
            }
        self.init(name)
    }
}
