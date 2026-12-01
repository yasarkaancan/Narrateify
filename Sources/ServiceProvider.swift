import AppKit

/// Exposes a macOS *Service* so "Narrate with Narrateify" appears in the
/// right-click → Services submenu (and the app menu's Services) whenever text
/// is selected in any app. This is the system-supported way to add a narrate
/// action to other apps' context menus — macOS doesn't allow injecting a
/// top-level item into another app's right-click menu.
///
/// The `@objc` method name is referenced by `NSMessage` in Info.plist.
final class ServiceProvider: NSObject {
    @objc func narrateSelection(_ pboard: NSPasteboard,
                                userData: String?,
                                error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let text = pboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            error?.pointee = "No text was provided to narrate." as NSString
            return
        }
        Task { @MainActor in AppState.shared.narrate(text) }
    }

    /// "Add to Narrateify Inbox" — save the selection to listen to later.
    @objc func addToInbox(_ pboard: NSPasteboard,
                          userData: String?,
                          error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        guard let text = Self.text(from: pboard, error: error) else { return }
        Task { @MainActor in AppState.shared.addToInbox(text) }
    }

    /// "Summarize with Narrateify" — hear a short spoken summary.
    @objc func summarizeSelection(_ pboard: NSPasteboard,
                                  userData: String?,
                                  error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        guard let text = Self.text(from: pboard, error: error) else { return }
        Task { @MainActor in AppState.shared.summarizeAndNarrate(text) }
    }

    private static func text(from pboard: NSPasteboard,
                             error: AutoreleasingUnsafeMutablePointer<NSString>?) -> String? {
        let text = pboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            error?.pointee = "No text was provided." as NSString
            return nil
        }
        return text
    }
}
