import Foundation

/// How long a spoken summary should be.
enum SummaryLength: String, CaseIterable, Identifiable, Codable {
    case brief, standard, detailed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .brief:    return "Brief (~1 min)"
        case .standard: return "Standard (~2–3 min)"
        case .detailed: return "Detailed (~5 min)"
        }
    }

    /// Target length in words (~150 spoken words per minute).
    var targetWords: Int {
        switch self {
        case .brief:    return 150
        case .standard: return 380
        case .detailed: return 750
        }
    }
}

/// Condenses long text into a script meant to be *heard*: flowing prose, no
/// lists or markdown. Very long inputs are summarized section by section
/// first, then those notes are condensed (map → reduce).
struct Summarizer {
    let apiKey: String
    let length: SummaryLength
    /// Write the summary in this language (translate-before-narrate target);
    /// nil keeps the source language.
    var language: TranslationLanguage?
    var model = "gpt-4o-mini"

    /// Characters sent in a single request before switching to map → reduce.
    static let singlePassLimit = 90_000

    static func systemPrompt(targetWords: Int, languageName: String?) -> String {
        let lang = languageName.map { "Write the summary in \($0)." }
            ?? "Write the summary in the same language as the source text."
        return """
        You write spoken summaries that will be read aloud by a text-to-speech voice. \
        Summarize the user's text in about \(targetWords) words. Use plain, flowing \
        sentences: no bullet points, numbered lists, headings, markdown, emoji, or \
        URLs. Lead with the main point, then the most important supporting details, \
        findings, numbers, and conclusions. Do not open with phrases like "This text" \
        or "The article". Keep names and key terms exact. \(lang) Output only the summary.
        """
    }

    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    static let notesPrompt = """
    Condense this section of a longer document into dense notes of at most 300 words \
    that keep every key claim, result, number, and name. Plain sentences, no markdown. \
    Output only the notes.
    """

    func summarize(_ text: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }
        // Already shorter than the summary would be: a "summary" would only
        // pad it out. (Still call the model when it must translate.)
        if language == nil, Self.wordCount(trimmed) <= length.targetWords { return trimmed }
        let chat = OpenAIChat(apiKey: apiKey, model: model, temperature: 0.3)

        var source = trimmed
        if source.count > Self.singlePassLimit {
            var notes: [String] = []
            for section in TextChunker.chunk(source, maxLength: 40_000) {
                try Task.checkCancellation()
                notes.append(try await chat.complete(system: Self.notesPrompt, user: section))
            }
            source = notes.joined(separator: "\n\n")
        }
        try Task.checkCancellation()
        let system = Self.systemPrompt(targetWords: length.targetWords,
                                       languageName: language?.englishName)
        return try await chat.complete(system: system, user: source,
                                       maxTokens: length.targetWords * 3)
    }
}
