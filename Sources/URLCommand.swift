import Foundation

/// `narrateify://` links, for automation (Shortcuts, Raycast/Alfred, scripts,
/// bookmarklets). Examples:
///
///     narrateify://narrate?text=Hello%20world
///     narrateify://narrate?url=https://example.com/article
///     narrateify://summarize?url=https://example.com/article
///     narrateify://queue?text=…&title=…
///     narrateify://later?url=https://example.com/article
///     narrateify://play-pause · stop · continue
///     narrateify://next-sentence · previous-sentence · next-chapter · previous-chapter
///
/// Cloud engines still go through the cost confirmation, so a link can't spend
/// money silently.
enum URLCommand: Equatable {
    case narrate(text: String, title: String?)
    case narrateURL(URL)
    case summarize(text: String)
    case summarizeURL(URL)
    case queue(text: String, title: String?)
    case later(text: String, title: String?)
    case laterURL(URL)
    case playPause, stop, resume
    case nextSentence, previousSentence, nextChapter, previousChapter

    static let scheme = "narrateify"
    /// Upper bound on text passed in a link.
    static let maxTextLength = 500_000

    static func parse(_ url: URL) -> URLCommand? {
        guard url.scheme?.lowercased() == scheme,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // Accept both narrateify://narrate and narrateify:narrate / narrateify:///narrate.
        let command = (comps.host ?? comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            .lowercased()
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            if let v = item.value { query[item.name.lowercased()] = v }
        }
        let text = query["text"].map { String($0.prefix(maxTextLength)) }
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let title = query["title"]
        let link = query["url"].flatMap(URL.init(string:)).flatMap { u -> URL? in
            guard let s = u.scheme?.lowercased(), s == "http" || s == "https", u.host != nil else { return nil }
            return u
        }

        switch command {
        case "narrate", "read", "speak":
            if let link { return .narrateURL(link) }
            return text.map { .narrate(text: $0, title: title) }
        case "summarize", "summary", "tldr":
            if let link { return .summarizeURL(link) }
            return text.map { .summarize(text: $0) }
        case "queue", "enqueue":
            return text.map { .queue(text: $0, title: title) }
        case "later", "inbox", "read-later":
            if let link { return .laterURL(link) }
            return text.map { .later(text: $0, title: title) }
        case "play-pause", "toggle", "playpause": return .playPause
        case "stop": return .stop
        case "continue", "resume": return .resume
        case "next-sentence": return .nextSentence
        case "previous-sentence", "prev-sentence": return .previousSentence
        case "next-chapter", "next-section": return .nextChapter
        case "previous-chapter", "prev-chapter", "previous-section": return .previousChapter
        default: return nil
        }
    }
}

extension AppState {
    func handle(_ command: URLCommand) {
        switch command {
        case .narrate(let text, let title):
            narrate(text, options: NarrateOptions(title: title))
        case .narrateURL(let url):        narrateURL(url)
        case .summarize(let text):        summarizeAndNarrate(text)
        case .summarizeURL(let url):
            status = "Fetching \(url.host ?? "page")…"
            Task {
                do {
                    let article = try await ArticleExtractor.fetch(url)
                    self.summarizeAndNarrate(article.text, title: article.title)
                } catch { self.status = error.localizedDescription }
            }
        case .queue(let text, let title): enqueue(text, title: title)
        case .later(let text, let title): addToInbox(text, title: title)
        case .laterURL(let url):          addToInbox(url: url)
        case .playPause:                  audio.togglePlayPause()
        case .stop:                       stop()
        case .resume:                     continueListening()
        case .nextSentence:               skipSentence(1)
        case .previousSentence:           skipSentence(-1)
        case .nextChapter:                skipChapter(1)
        case .previousChapter:            skipChapter(-1)
        }
    }
}
