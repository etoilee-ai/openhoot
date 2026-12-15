import ApplicationServices

extension AXUIElement {
    /// Whether the focused application currently accepts writes to this accessibility attribute.
    func isAttributeSettable(_ name: String) -> Bool {
        var writable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(self, name as CFString, &writable) == .success
            && writable.boolValue
    }
}
