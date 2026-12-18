import ApplicationServices

extension AXUIElement {
    /// Missing attributes come back as individual error values in the result.
    func attributeValues(_ names: [String], timeout: Float = AppElements.messagingTimeout) -> [AnyObject]? {
        var values: CFArray?
        guard AXUIElementSetMessagingTimeout(self, timeout) == .success,
            AXUIElementCopyMultipleAttributeValues(self, names as CFArray, [], &values) == .success,
            let values = values as? [AnyObject], values.count == names.count
        else { return nil }
        return values
    }

    /// Whether the focused application currently accepts writes to this accessibility attribute.
    func isAttributeSettable(_ name: String) -> Bool {
        var writable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(self, name as CFString, &writable) == .success
            && writable.boolValue
    }
}
