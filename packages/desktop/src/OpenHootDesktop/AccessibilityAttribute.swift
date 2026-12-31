import ApplicationServices

extension AXUIElement {
    static func frame(position: AnyObject, size: AnyObject) -> CGRect? {
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
        else { return nil }
        return CGRect(origin: origin, size: extent)
    }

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

    func selectedTextRange() -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
    }

    /// Read only the requested interval, with no fallback to the document value.
    func string(in range: CFRange) -> String? {
        var bounded = range
        guard let parameter = AXValueCreate(.cfRange, &bounded) else { return nil }
        var text: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                self, kAXStringForRangeParameterizedAttribute as CFString, parameter, &text)
                == .success,
            let text = text as? String, !text.isEmpty
        else { return nil }
        return text
    }
}
