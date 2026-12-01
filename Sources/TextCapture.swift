import AppKit
import Carbon.HIToolbox

/// Captures the user's current text selection from *any* application.
///
/// First asks the Accessibility API for the focused element's selected text —
/// instant, and it leaves the clipboard alone. Apps that don't expose their
/// selection that way (many web views, Electron apps, terminals) fall back to
/// synthesizing ⌘C and reading the pasteboard, after which the user's previous
/// clipboard contents are put back.
///
/// Both paths require Accessibility permission.
enum TextCapture {

    static func selectedText(preferAccessibility: Bool = true,
                             restoreClipboard: Bool = true,
                             completion: @escaping (String?) -> Void) {
        guard AXIsProcessTrusted() else {
            completion(nil)
            return
        }

        if preferAccessibility, let text = AXText.selectedText() {
            completion(text)
            return
        }

        let pasteboard = NSPasteboard.general
        let previousChangeCount = pasteboard.changeCount
        let saved = restoreClipboard ? snapshot(pasteboard) : nil

        // Small delay lets the physically-held hotkey modifiers (⌃⌥) release
        // before we post the synthetic ⌘C, avoiding modifier interference.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            simulateCommandC()

            // Give the frontmost app a moment to write to the pasteboard.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard pasteboard.changeCount != previousChangeCount else {
                    completion(nil) // nothing was copied (no selection)
                    return
                }
                let text = pasteboard.string(forType: .string)
                if let saved { restore(saved, to: pasteboard) }
                completion(text)
            }
        }
    }

    /// Every item and type on the pasteboard, so it can be restored exactly.
    typealias Snapshot = [[NSPasteboard.PasteboardType: Data]]

    static func snapshot(_ pasteboard: NSPasteboard) -> Snapshot {
        (pasteboard.pasteboardItems ?? []).map { item in
            var types: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { types[type] = data }
            }
            return types
        }
    }

    static func restore(_ snapshot: Snapshot, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !snapshot.isEmpty else { return }
        let items: [NSPasteboardItem] = snapshot.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        }
        pasteboard.writeObjects(items)
    }

    private static func simulateCommandC() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let cKey = CGKeyCode(kVK_ANSI_C)

        let down = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: false)
        up?.flags = .maskCommand

        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
