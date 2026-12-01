import Foundation

/// How a narration may be split across several voices.
enum MultiVoiceMode: String, CaseIterable, Identifiable, Codable {
    case off
    /// Quoted dialogue in a second voice, narration in the main one.
    case dialogue
    /// "Name: line" transcripts/chats — each speaker gets their own voice.
    case speakers

    var id: String { rawValue }
    var label: String {
        switch self {
        case .off:      return "Off"
        case .dialogue: return "Quoted dialogue"
        case .speakers: return "Speaker labels"
        }
    }
}

/// Which voice a segment is spoken in.
enum VoiceRole: Hashable {
    case narrator
    case dialogue
    case speaker(Int)        // order of first appearance (0 = first speaker)
}

struct VoiceSegment: Equatable {
    var text: String
    var role: VoiceRole
}

/// Splits text into voice segments. Pure and unit-tested; returns a single
/// narrator segment when the text doesn't clearly have the structure, so the
/// feature never makes ordinary prose worse.
enum VoiceCasting {
    static func segments(_ text: String, mode: MultiVoiceMode) -> [VoiceSegment] {
        switch mode {
        case .off:      return [VoiceSegment(text: text, role: .narrator)]
        case .dialogue: return dialogueSegments(text)
        case .speakers: return speakerSegments(text)
        }
    }

    // MARK: Dialogue

    private static let quotePairs: [Character: Character] = [
        "“": "”", "\"": "\"", "«": "»", "„": "“", "»": "«", "「": "」"
    ]

    static func dialogueSegments(_ text: String) -> [VoiceSegment] {
        var out: [VoiceSegment] = []
        var narration = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if let close = quotePairs[c], let end = closingIndex(of: close, in: chars, from: i + 1) {
                let inner = String(chars[(i + 1)..<end])
                if inner.contains(where: { $0.isLetter }) {
                    if !narration.isEmpty { append(&out, narration, .narrator); narration = "" }
                    // Keep a little breathing room between voices.
                    append(&out, inner + " ", .dialogue)
                    i = end + 1
                    continue
                }
            }
            narration.append(c)
            i += 1
        }
        if !narration.isEmpty { append(&out, narration, .narrator) }
        let hasDialogue = out.contains { $0.role == .dialogue }
        return hasDialogue ? out : [VoiceSegment(text: text, role: .narrator)]
    }

    /// Closing quote within the same paragraph and a sane distance.
    private static func closingIndex(of close: Character, in chars: [Character], from start: Int) -> Int? {
        var j = start
        while j < chars.count, j - start < 1500 {
            if chars[j] == close { return j }
            if chars[j] == "\n", j + 1 < chars.count, chars[j + 1] == "\n" { return nil }
            j += 1
        }
        return nil
    }

    // MARK: Speaker labels

    /// `Alice: Hello` / `DR. SMITH: …` / `[Bob] …` at the start of a line.
    private static let labelPattern = #"^\s*(?:\[([^\]\n]{1,32})\]|([A-Z][\w.'’ -]{0,30}?))\s*:\s+(.*)$"#
    private static let bracketPattern = #"^\s*\[([^\]\n]{1,32})\]\s+(.*)$"#

    static func speakerSegments(_ text: String) -> [VoiceSegment] {
        guard let labelRe = try? NSRegularExpression(pattern: labelPattern),
              let bracketRe = try? NSRegularExpression(pattern: bracketPattern) else {
            return [VoiceSegment(text: text, role: .narrator)]
        }
        var order: [String] = []
        var out: [VoiceSegment] = []
        var currentRole: VoiceRole = .narrator
        var labeledLines = 0

        for line in text.components(separatedBy: "\n") {
            let ns = line as NSString
            let full = NSRange(location: 0, length: ns.length)
            var name: String?
            var body = line
            if let m = labelRe.firstMatch(in: line, range: full) {
                let r1 = m.range(at: 1), r2 = m.range(at: 2)
                let raw = r1.location != NSNotFound ? ns.substring(with: r1) : ns.substring(with: r2)
                let words = raw.split(separator: " ")
                let firstWord = words.first.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""
                // Avoid prose labels: "Note: …", "Step 1: …", "Chapter 2: …".
                if words.count <= 4, !proseLabels.contains(firstWord),
                   !raw.contains(where: { $0.isNumber }) {
                    name = raw
                    body = ns.substring(with: m.range(at: 3))
                }
            } else if let m = bracketRe.firstMatch(in: line, range: full) {
                name = ns.substring(with: m.range(at: 1))
                body = ns.substring(with: m.range(at: 2))
            }
            if let name {
                let key = name.trimmingCharacters(in: .whitespaces).lowercased()
                if !order.contains(key) { order.append(key) }
                currentRole = .speaker(order.firstIndex(of: key)!)
                labeledLines += 1
            }
            append(&out, body + "\n", currentRole)
        }
        guard labeledLines >= 2, order.count >= 2 else {
            return [VoiceSegment(text: text, role: .narrator)]
        }
        return out
    }

    private static let proseLabels: Set<String> = [
        "note", "warning", "tip", "example", "important", "update", "edit", "source",
        "summary", "question", "answer", "q", "a", "step", "result", "conclusion", "abstract",
        "chapter", "section", "part", "figure", "table", "date", "time", "subject", "re", "ps",
        "caution", "hint", "fact", "definition", "theorem", "proof", "lemma", "remark"
    ]

    private static func append(_ out: inout [VoiceSegment], _ text: String, _ role: VoiceRole) {
        if let last = out.last, last.role == role {
            out[out.count - 1].text += text
        } else {
            out.append(VoiceSegment(text: text, role: role))
        }
    }
}
