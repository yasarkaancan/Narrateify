import Foundation

/// Minimal ElevenLabs Text-to-Speech client.
/// POST https://api.elevenlabs.io/v1/text-to-speech/{voice_id}  ->  MP3 bytes
struct ElevenLabsClient {
    let apiKey: String
    let voiceId: String
    let modelId: String
    var settings: VoiceSettings = .init()

    /// Tunable synthesis parameters sent as `voice_settings`.
    struct VoiceSettings {
        var stability: Double = 0.5
        var similarityBoost: Double = 0.75
        var speed: Double = 1.0   // ElevenLabs accepts 0.7…1.2 (1.0 = normal)
    }

    /// A voice as returned by `GET /v1/voices`.
    struct Voice: Codable, Identifiable, Hashable {
        let voiceId: String
        let name: String
        let category: String?
        /// A short hosted sample of the voice (used for free in-app previews).
        let previewURL: URL?

        var id: String { voiceId }

        enum CodingKeys: String, CodingKey {
            case voiceId = "voice_id"
            case name
            case category
            case previewURL = "preview_url"
        }
    }

    enum ClientError: LocalizedError {
        case missingConfig
        case http(Int, String)
        case empty

        var errorDescription: String? {
            switch self {
            case .missingConfig: return "Set your API key and voice ID in Settings."
            case .http(let code, let body):
                let detail = body.isEmpty ? "" : " – \(body.prefix(160))"
                return "ElevenLabs error \(code)\(detail)"
            case .empty: return "No audio was returned."
            }
        }
    }

    func synthesize(text: String) async throws -> Data {
        guard !apiKey.isEmpty, !voiceId.isEmpty else { throw ClientError.missingConfig }

        let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceId)")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")

        let body: [String: Any] = [
            "text": text,
            "model_id": modelId,
            "voice_settings": [
                "stability": settings.stability,
                "similarity_boost": settings.similarityBoost,
                "speed": settings.speed
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.empty }
        guard (200..<300).contains(http.statusCode) else {
            throw ClientError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        guard !data.isEmpty else { throw ClientError.empty }
        return data
    }

    /// Same synthesis via the `/with-timestamps` endpoint, which returns the
    /// MP3 plus per-character alignment at no extra cost. The request has
    /// already been billed, so a response we can't decode is an error — never
    /// a second (paid) request to the plain endpoint.
    func synthesizeTimed(text: String) async throws -> SynthesisResult {
        guard !apiKey.isEmpty, !voiceId.isEmpty else { throw ClientError.missingConfig }
        let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceId)/with-timestamps")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let body: [String: Any] = [
            "text": text,
            "model_id": modelId,
            "voice_settings": [
                "stability": settings.stability,
                "similarity_boost": settings.similarityBoost,
                "speed": settings.speed
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.empty }
        guard (200..<300).contains(http.statusCode) else {
            throw ClientError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        struct Timed: Decodable {
            struct Alignment: Decodable {
                let characters: [String]
                let character_start_times_seconds: [Double]
            }
            let audio_base64: String
            let alignment: Alignment?
        }
        guard let timed = try? JSONDecoder().decode(Timed.self, from: data),
              let audio = Data(base64Encoded: timed.audio_base64), !audio.isEmpty else {
            throw ClientError.empty
        }
        var anchors: [TimeAnchor] = []
        if let a = timed.alignment {
            anchors = Self.wordAnchors(characters: a.characters,
                                       startTimes: a.character_start_times_seconds)
        }
        return SynthesisResult(audio: audio, anchors: anchors.isEmpty ? nil : anchors)
    }

    /// One anchor per word: the start time of each character that follows
    /// whitespace. Characters map 1:1 onto the request text, so UTF-16 offsets
    /// accumulate from each character's own length.
    static func wordAnchors(characters: [String], startTimes: [Double]) -> [TimeAnchor] {
        var out: [TimeAnchor] = []
        var offset = 0
        var previousWasSpace = true
        for (i, ch) in characters.enumerated() where i < startTimes.count {
            let isSpace = ch.allSatisfy { $0.isWhitespace }
            if !isSpace && previousWasSpace { out.append(TimeAnchor(offset: offset, time: startTimes[i])) }
            previousWasSpace = isSpace
            offset += (ch as NSString).length
        }
        return out
    }

    /// Fetches the account's available voices so the user can pick one in Settings.
    static func fetchVoices(apiKey: String) async throws -> [Voice] {
        guard !apiKey.isEmpty else { throw ClientError.missingConfig }

        let url = URL(string: "https://api.elevenlabs.io/v1/voices")!
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.empty }
        guard (200..<300).contains(http.statusCode) else {
            throw ClientError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        struct VoicesResponse: Codable { let voices: [Voice] }
        return try JSONDecoder().decode(VoicesResponse.self, from: data).voices
    }
}

/// Splits long text into request-sized chunks at sentence boundaries.
/// ElevenLabs caps a single request at 5,000 characters; we stay well under.
///
/// Chunks preserve the original characters exactly (including line breaks),
/// so `chunks.joined()` equals the trimmed input. The narration timeline relies
/// on this to map transcript positions and headings onto audio time.
enum TextChunker {
    static func chunk(_ text: String, maxLength: Int = 2500) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard trimmed.count > maxLength else { return [trimmed] }

        var chunks: [String] = []
        var current = ""

        for piece in sentencePieces(trimmed) {
            if current.count + piece.count > maxLength {
                if !current.isEmpty {
                    chunks.append(current)
                    current = ""
                }
                if piece.count > maxLength {
                    // A single sentence longer than the limit: hard-split it.
                    chunks.append(contentsOf: hardSplit(piece, maxLength: maxLength))
                } else {
                    current = piece
                }
            } else {
                current += piece
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// Sentences with their trailing whitespace attached, split after
    /// `.`, `!`, `?` or `…` (plus any closing quote/bracket) followed by space.
    static func sentencePieces(_ text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: "[.!?…]+[\"'”’)\\]]*\\s+") else { return [text] }
        let ns = text as NSString
        var pieces: [String] = []
        var start = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let end = m.range.location + m.range.length
            pieces.append(ns.substring(with: NSRange(location: start, length: end - start)))
            start = end
        }
        if start < ns.length { pieces.append(ns.substring(from: start)) }
        return pieces
    }

    private static func hardSplit(_ s: String, maxLength: Int) -> [String] {
        var result: [String] = []
        var start = s.startIndex
        while start < s.endIndex {
            let end = s.index(start, offsetBy: maxLength, limitedBy: s.endIndex) ?? s.endIndex
            result.append(String(s[start..<end]))
            start = end
        }
        return result
    }
}
