import AppKit
import ApplicationServices

/// Reads text from other apps through the Accessibility API — no synthetic ⌘C,
/// no clipboard clobbering. Used for the selection hotkey (falling back to the
/// copy trick when an app doesn't expose its selection) and for "Read From
/// Here".
enum AXText {
    /// Per-call messaging timeout so a hung app can't stall the hotkey.
    private static let timeout: Float = 0.35

    /// The focused element of the frontmost app.
    static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        guard let element = element(copy(system, kAXFocusedUIElementAttribute)) else { return nil }
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    /// The selected text in the focused element, if the app exposes it.
    static func selectedText() -> String? {
        guard AXIsProcessTrusted(), let element = focusedElement(),
              let text = copy(element, kAXSelectedTextAttribute) as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : text
    }

    // MARK: Read from here

    /// Text from the insertion point (or the selection start) in the focused
    /// text control to the end; otherwise from the element under the mouse
    /// pointer to the end of that document (web pages, PDFs, Mail, …).
    static func textFromHere(usePointer: Bool = true, maxCharacters: Int = 120_000) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        if let text = fromCaret(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(text.prefix(maxCharacters))
        }
        return usePointer ? fromPointer(maxCharacters: maxCharacters) : nil
    }

    private static func fromCaret() -> String? {
        guard let element = focusedElement(),
              let value = copy(element, kAXValueAttribute) as? String, !value.isEmpty,
              let rangeRef = copy(element, kAXSelectedTextRangeAttribute) else { return nil }
        var range = CFRange()
        guard CFGetTypeID(rangeRef) == AXValueGetTypeID(),
              AXValueGetValue(rangeRef as! AXValue, .cfRange, &range) else { return nil }
        return suffix(of: value, fromUTF16: range.location)
    }

    /// Substring from a UTF-16 offset, snapped back to the start of the word.
    static func suffix(of value: String, fromUTF16 location: Int) -> String? {
        let ns = value as NSString
        guard location >= 0, location < ns.length else { return nil }
        var start = location
        while start > 0, let scalar = Unicode.Scalar(ns.character(at: start - 1)),
              CharacterSet.alphanumerics.contains(scalar) {
            start -= 1
        }
        return ns.substring(from: start)
    }

    private static func fromPointer(maxCharacters: Int) -> String? {
        // AX uses top-left-origin global coordinates; AppKit is bottom-left.
        let mouse = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var hitRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(mouse.x), Float(primaryHeight - mouse.y),
                                               &hitRef) == .success, let hit = hitRef else { return nil }

        // Walk up to the document container (web area / text area / scroll area).
        var root = hit
        var node: AXUIElement? = hit
        for _ in 0..<25 {
            guard let current = node else { break }
            let role = copy(current, kAXRoleAttribute) as? String ?? ""
            if role == "AXWebArea" || role == kAXTextAreaRole as String { root = current; break }
            if role == kAXWindowRole as String || role == kAXApplicationRole as String { break }
            root = current
            node = parent(of: current)
        }

        // A text area with a value: read from the hit point's line onward.
        let rootRole = copy(root, kAXRoleAttribute) as? String ?? ""
        if rootRole == kAXTextAreaRole as String, let value = copy(root, kAXValueAttribute) as? String {
            return String(value.prefix(maxCharacters))
        }

        var collector = Collector(target: hit, maxCharacters: maxCharacters)
        collector.walk(root, depth: 0)
        let text = collector.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Depth-first walk that starts collecting text once it reaches the
    /// element under the pointer, then keeps going to the end of the document.
    private struct Collector {
        let target: AXUIElement
        let maxCharacters: Int
        var started = false
        var text = ""
        var characters = 0      // tracked separately: String.count is O(n)
        var visited = 0
        let deadline = Date().addingTimeInterval(2.5)

        mutating func walk(_ element: AXUIElement, depth: Int) {
            guard visited < 40_000, characters < maxCharacters, depth < 60, Date() < deadline else { return }
            visited += 1
            let isTarget = CFEqual(element, target)
            if isTarget { started = true }

            let role = AXText.copy(element, kAXRoleAttribute) as? String ?? ""
            let children = ((AXText.copy(element, kAXChildrenAttribute) as? [AnyObject]) ?? [])
                .compactMap { AXText.element($0) }
            if started, role == kAXStaticTextRole as String || (children.isEmpty && role == kAXTextFieldRole as String) {
                if let value = AXText.copy(element, kAXValueAttribute) as? String {
                    append(value)
                }
            }
            if role == "AXHeading" || role == kAXGroupRole as String, started, !text.isEmpty,
               !text.hasSuffix("\n") {
                text += "\n\n"
                characters += 2
            }
            for child in children { walk(child, depth: depth + 1) }
        }

        mutating func append(_ piece: String) {
            guard !piece.isEmpty else { return }
            if let last = text.last, let first = piece.first,
               !last.isWhitespace, !first.isWhitespace, !".,;:!?)]}’”".contains(first) {
                text += " "
                characters += 1
            }
            text += piece
            characters += piece.count
        }
    }

    // MARK: Helpers

    static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func parent(of element: AXUIElement) -> AXUIElement? {
        self.element(copy(element, kAXParentAttribute))
    }

    /// Checked conversion — a misbehaving app could return another CF type.
    static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
