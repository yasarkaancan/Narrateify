import Foundation

// ─────────────────────────────────────────────────────────────────────────────
//  The Quick Guide's lessons. This is the only file to edit when teaching a
//  new feature:
//
//   1. Append a `GuideModule` to `GuideModules.all` (order = reading order).
//   2. Set `since` to the app version that ships the feature. After updating,
//      users see the guide open on the lessons newer than the version they
//      last viewed, marked "New".
//   3. Keep it short: one-line summary, at most 3 steps, one optional
//      "Try it" action (add a case to `GuideAction` if none fits).
//
//  Steps support inline markdown (**bold**, `code`).
// ─────────────────────────────────────────────────────────────────────────────

/// One bite-sized lesson about a feature.
struct GuideModule: Identifiable, Equatable {
    let id: String
    /// App version that introduced the feature (drives "New" badges).
    let since: String
    let symbol: String
    let title: String
    let summary: String
    let steps: [String]
    var tryIt: GuideAction? = nil
}

/// A button that lets the reader try the lesson right away.
enum GuideAction: Equatable {
    case quickNarrate
    case openSettings
    case openGeneralSettings
    case openHistory
    case narrateFile
    case addClipboardToInbox
    case summarizeClipboard
    case openShortcutsApp
    case openMenuSettings

    var label: String {
        switch self {
        case .quickNarrate:        return "Open Quick Narrate"
        case .openSettings:        return "Open Settings"
        case .openGeneralSettings: return "Open Settings"
        case .openHistory:         return "Open History"
        case .narrateFile:         return "Narrate a File…"
        case .addClipboardToInbox: return "Add Clipboard to Inbox"
        case .summarizeClipboard:  return "Summarize Clipboard"
        case .openShortcutsApp:    return "Open Shortcuts"
        case .openMenuSettings:    return "Customize Menu"
        }
    }
}

enum GuideModules {
    static let all: [GuideModule] = [
        GuideModule(
            id: "basics", since: "1.0.0", symbol: "waveform",
            title: "Narrate anything",
            summary: "Narrateify lives in your menu bar and reads text from any app.",
            steps: [
                "Select text anywhere and press **⌃⌥R**. **⌃⌥S** reads a screen region, **⌃⌥V** the clipboard.",
                "**⌃⌥Space** plays or pauses, **⌃⌥X** stops.",
                "Or type and paste text in **Quick Narrate** (**⌃⌥N**)."
            ],
            tryIt: .quickNarrate),

        GuideModule(
            id: "voices", since: "1.0.0", symbol: "person.wave.2",
            title: "Pick a voice",
            summary: "Choose an engine and voice in Settings → Models.",
            steps: [
                "**Apple** voices are free and work instantly.",
                "**ElevenLabs** and **OpenAI** sound premium (bring your own API key).",
                "**Kokoro** and **Chatterbox** run on your Mac for free after a one-time install."
            ],
            tryIt: .openSettings),

        GuideModule(
            id: "history", since: "1.1.0", symbol: "clock",
            title: "History",
            summary: "Every narration is saved so you can replay or share it.",
            steps: [
                "Open **Settings → History** to replay, search, group, or share recordings.",
                "Export a recording or a whole group as an **audiobook (.m4b)** with chapters."
            ],
            tryIt: .openHistory),

        GuideModule(
            id: "long-reads", since: "1.2.0", symbol: "book",
            title: "Long reads",
            summary: "Listen to papers, books, and articles comfortably.",
            steps: [
                "**Narrate File…** reads PDF, EPUB, Word, HTML, and text files.",
                "Playback resumes where you left off: **⌃⌥C** continues the last one.",
                "Skip sentences with **⌃⌥[** / **⌃⌥]**, or follow along in the **Transcript**."
            ],
            tryIt: .narrateFile),

        GuideModule(
            id: "inbox", since: "1.2.0", symbol: "tray.full",
            title: "Listen later",
            summary: "Save text and links to your Inbox and play them when you're ready.",
            steps: [
                "Press **⌃⌥L** on a selection, or right-click → Services → **Add to Narrateify Inbox**.",
                "While your Mac is idle and plugged in, items are prepared ahead of time so they play instantly."
            ],
            tryIt: .addClipboardToInbox),

        GuideModule(
            id: "smart-reading", since: "1.2.0", symbol: "sparkles",
            title: "Summaries & smart reading",
            summary: "Hear the gist, and let math, code, and dialogue sound right.",
            steps: [
                "**⌃⌥T** speaks a short summary of the selection (uses your OpenAI key).",
                "Math, code blocks, and tables are read naturally.",
                "Turn on **Multiple voices** in Settings → Models for dialogue and transcripts."
            ],
            tryIt: .summarizeClipboard),

        GuideModule(
            id: "automation", since: "1.2.0", symbol: "bolt",
            title: "Automate",
            summary: "Drive Narrateify from Shortcuts, scripts, and links.",
            steps: [
                "Find Narrateify's actions in the **Shortcuts** app.",
                "Links like `narrateify://narrate?url=…` work from anywhere (see Settings → General → Automation)."
            ],
            tryIt: .openShortcutsApp),

        GuideModule(
            id: "cloud-usage", since: "1.2.1", symbol: "gauge.with.dots.needle.33percent",
            title: "Cloud usage",
            summary: "See exactly how many characters you send to ElevenLabs and OpenAI.",
            steps: [
                "Settings → General → **Cloud usage** shows characters (and ElevenLabs credits) per day and month.",
                "Set a **monthly limit** to match your plan. Large requests ask first and offer a free voice."
            ],
            tryIt: .openGeneralSettings),

        GuideModule(
            id: "custom-menu", since: "1.2.1", symbol: "menubar.rectangle",
            title: "Make the menu yours",
            summary: "Show only what you use in the menu-bar panel.",
            steps: [
                "Open **Settings → Menu** to remove, reorder, or add items (like *Add Clipboard to Inbox*).",
                "Don't need this guide? Turn it off in **Settings → General → Quick Guide**."
            ],
            tryIt: .openMenuSettings),
    ]
}
