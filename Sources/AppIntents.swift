import AppIntents
import Foundation
import UniformTypeIdentifiers

// Shortcuts / Siri / Spotlight actions. They run inside the menu-bar app
// (no window opens) and reuse the same pipeline as the hotkeys, so cleaning,
// caching, and the cloud-cost confirmation all apply.

struct NarrateTextIntent: AppIntent {
    static var title: LocalizedStringResource = "Narrate Text"
    static var description = IntentDescription("Reads text aloud with your current Narrateify voice. If something is already playing, the text is queued.")
    static var openAppWhenRun = false

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @Parameter(title: "Summarize first", default: false)
    var summarize: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Narrate \(\.$text)") { \.$summarize }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let state = AppState.shared
        if summarize { state.summarizeAndNarrate(text) } else { state.enqueue(text) }
        return .result()
    }
}

struct NarrateWebPageIntent: AppIntent {
    static var title: LocalizedStringResource = "Narrate Web Page"
    static var description = IntentDescription("Fetches an article and reads it aloud.")
    static var openAppWhenRun = false

    @Parameter(title: "URL")
    var url: URL

    @Parameter(title: "Summarize first", default: false)
    var summarize: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Narrate \(\.$url)") { \.$summarize }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppState.shared.handle(summarize ? .summarizeURL(url) : .narrateURL(url))
        return .result()
    }
}

struct NarrateFileIntent: AppIntent {
    static var title: LocalizedStringResource = "Narrate Document"
    static var description = IntentDescription("Reads a PDF, EPUB, Word, RTF, HTML, Markdown, or text file aloud.")
    static var openAppWhenRun = false

    @Parameter(title: "Document")
    var file: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Narrateify-Intent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(file.filename)
        try file.data.write(to: url)
        guard AppState.shared.narrateDocument(at: url) else {
            throw IntentError.message("Couldn't read any text from \(file.filename).")
        }
        return .result()
    }
}

struct AddToInboxIntent: AppIntent {
    static var title: LocalizedStringResource = "Add to Narrateify Inbox"
    static var description = IntentDescription("Saves text or a web page to listen to later. Inbox items are prepared in the background with free voices.")
    static var openAppWhenRun = false

    @Parameter(title: "Text or URL", inputOptions: String.IntentInputOptions(multiline: true))
    var content: String

    @Parameter(title: "Title")
    var itemTitle: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        AppState.shared.addToInbox(content, title: itemTitle)
        return .result()
    }
}

struct MakeNarrationFileIntent: AppIntent {
    static var title: LocalizedStringResource = "Make Narration Audio File"
    static var description = IntentDescription("Synthesizes text with your current voice and returns the audio file, without playing it. Also saved to History.")
    static var openAppWhenRun = false

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @Parameter(title: "Title")
    var fileTitle: String?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let state = AppState.shared
        guard var plan = state.makePlan(text, options: NarrateOptions(title: fileTitle)) else {
            throw IntentError.message("There was no speakable text.")
        }
        if let error = state.readinessError(plan.config.provider) { throw IntentError.message(error) }
        switch state.confirmCost(plan) {
        case .proceed: break
        case .cancel: throw IntentError.message("Cancelled.")
        case .switchTo(let kind):
            guard let alt = state.makePlan(text, options: NarrateOptions(title: fileTitle), provider: kind) else {
                throw IntentError.message("There was no speakable text.")
            }
            plan = alt
        }
        let record: NarrationRecord
        if state.reuseCachedAudio, let hit = state.history.record(forCacheKey: plan.cacheKey) {
            record = hit
        } else {
            record = try await state.render(plan, live: false).record
        }
        let url = state.history.exportURL(for: record)
        let type = UTType(filenameExtension: url.pathExtension) ?? .audio
        return .result(value: IntentFile(fileURL: url, filename: url.lastPathComponent, type: type))
    }
}

struct TogglePlaybackIntent: AppIntent {
    static var title: LocalizedStringResource = "Play or Pause Narration"
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppState.shared.audio.togglePlayPause()
        return .result()
    }
}

struct StopNarrationIntent: AppIntent {
    static var title: LocalizedStringResource = "Stop Narration"
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppState.shared.stop()
        return .result()
    }
}

struct ContinueListeningIntent: AppIntent {
    static var title: LocalizedStringResource = "Continue Listening"
    static var description = IntentDescription("Resumes the most recent narration you didn't finish, where you left off.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        guard AppState.shared.history.continueListening != nil else {
            throw IntentError.message("Nothing to continue.")
        }
        AppState.shared.continueListening()
        return .result()
    }
}

enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case message(String)
    var localizedStringResource: LocalizedStringResource {
        switch self { case .message(let m): return "\(m)" }
    }
}

struct NarrateifyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueListeningIntent(),
                    phrases: ["Continue listening in \(.applicationName)",
                              "Resume \(.applicationName)"],
                    shortTitle: "Continue Listening", systemImageName: "play.circle")
        AppShortcut(intent: TogglePlaybackIntent(),
                    phrases: ["Pause \(.applicationName)", "Play or pause \(.applicationName)"],
                    shortTitle: "Play / Pause", systemImageName: "playpause")
        AppShortcut(intent: StopNarrationIntent(),
                    phrases: ["Stop \(.applicationName)"],
                    shortTitle: "Stop", systemImageName: "stop.fill")
        AppShortcut(intent: NarrateTextIntent(),
                    phrases: ["Narrate text with \(.applicationName)"],
                    shortTitle: "Narrate Text", systemImageName: "waveform")
    }
}
