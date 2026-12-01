import Foundation
import NaturalLanguage

/// A point where we know (or estimate) when a character offset is spoken:
/// `offset` is a UTF-16 offset into one synthesized chunk's text, `time` is
/// seconds from that chunk's start.
struct TimeAnchor: Equatable {
    var offset: Int
    var time: Double
}

/// A detected section heading and where it starts in the narration.
struct NarrationChapter: Codable, Equatable, Identifiable {
    var title: String
    var start: Double      // seconds into the narration
    var location: Int      // UTF-16 offset into `NarrationTimeline.text`
    var id: Int { location }
}

/// Word, sentence, and chapter timing for one narration. It drives sentence
/// skipping, chapter navigation, the follow-along transcript, and audiobook
/// chapter markers. Stored next to each recording as `<id>.timeline.json`.
///
/// Locations/lengths are UTF-16 offsets (NSString semantics) into `text`, so
/// they map directly onto `NSRange` for highlighting. Arrays are stored in a
/// columnar layout to keep the sidecar compact for long documents.
struct NarrationTimeline: Codable, Equatable {
    var text: String
    var wordStarts: [Double] = []
    var wordLocations: [Int] = []
    var wordLengths: [Int] = []
    var sentenceStarts: [Double] = []
    var sentenceLocations: [Int] = []
    var sentenceLengths: [Int] = []
    var chapters: [NarrationChapter] = []
    /// True when at least part of the word timing came from the engine
    /// (ElevenLabs alignment / Kokoro tokens) rather than estimation.
    var exactTiming = false
    var duration: Double = 0

    var isEmpty: Bool { wordStarts.isEmpty && sentenceStarts.isEmpty }

    func wordRange(_ i: Int) -> NSRange { NSRange(location: wordLocations[i], length: wordLengths[i]) }
    func sentenceRange(_ i: Int) -> NSRange { NSRange(location: sentenceLocations[i], length: sentenceLengths[i]) }

    /// Index of the word being spoken at `time` (the last word starting at or before it).
    func wordIndex(at time: Double) -> Int? { Self.lastIndex(in: wordStarts, atOrBefore: time) }
    func sentenceIndex(at time: Double) -> Int? { Self.lastIndex(in: sentenceStarts, atOrBefore: time) }
    func chapterIndex(at time: Double) -> Int? {
        Self.lastIndex(in: chapters.map(\.start), atOrBefore: time)
    }

    /// The word whose range contains (or most closely precedes) a text location.
    func wordIndex(atLocation loc: Int) -> Int? { Self.lastIndex(in: wordLocations, atOrBefore: loc) }

    /// Binary search: last index whose value is <= `x` (values ascending).
    static func lastIndex<T: Comparable>(in values: [T], atOrBefore x: T) -> Int? {
        guard let first = values.first, first <= x else { return nil }
        var lo = 0, hi = values.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if values[mid] <= x { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Where a sentence-skip should land. Going back within the first 1.5 s of
    /// a sentence jumps to the previous one (like a music player's ⏮).
    static func sentenceSkipTarget(starts: [Double], current: Double, delta: Int) -> Double? {
        guard !starts.isEmpty else { return nil }
        let i = lastIndex(in: starts, atOrBefore: current) ?? -1
        var target: Int
        if delta < 0 {
            let base = max(i, 0)
            target = (i >= 0 && current - starts[base] > 1.5) ? base + delta + 1 : base + delta
        } else {
            target = i + delta
        }
        target = min(max(target, 0), starts.count - 1)
        return starts[target]
    }
}

/// Incrementally builds a `NarrationTimeline` as chunks are synthesized. Each
/// chunk contributes its text and audio duration; word times inside a chunk
/// are interpolated between known anchors (the chunk's start and end, plus any
/// engine-provided word timings), weighted by character position.
struct TimelineBuilder {
    /// Heading lines detected in the source (see `HeadingDetector`), located in
    /// the assembled text when the timeline is built.
    var headings: [String] = []

    private(set) var text = ""
    private var length = 0          // UTF-16 length of `text`
    private var elapsed = 0.0
    private var wordStarts: [Double] = []
    private var wordLocations: [Int] = []
    private var wordLengths: [Int] = []
    private var exact = false

    init(headings: [String] = []) { self.headings = headings }

    var duration: Double { elapsed }

    /// Adds one synthesized chunk. `anchors` (optional) are engine word timings
    /// relative to the chunk; without them timing is estimated.
    mutating func append(_ chunk: String, duration: Double, anchors: [TimeAnchor]? = nil) {
        // Keep words from separate chunks apart (some chunkers drop whitespace).
        if let last = text.last, !last.isWhitespace, let first = chunk.first, !first.isWhitespace {
            text += " "
            length += 1
        }
        let base = length
        let ns = chunk as NSString
        let chunkLength = ns.length
        let dur = duration.isFinite && duration > 0 ? duration : 0

        var points = [TimeAnchor(offset: 0, time: 0)]
        if let anchors, !anchors.isEmpty {
            exact = true
            points += anchors
                .filter { $0.offset >= 0 && $0.offset <= chunkLength && $0.time >= 0 && $0.time <= dur + 0.5 }
                .sorted { $0.offset < $1.offset }
        }
        points.append(TimeAnchor(offset: chunkLength, time: dur))
        // Enforce monotonic time so interpolation never runs backwards.
        for i in 1..<points.count where points[i].time < points[i - 1].time {
            points[i].time = points[i - 1].time
        }

        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = chunk
        tokenizer.enumerateTokens(in: chunk.startIndex..<chunk.endIndex) { range, _ in
            let r = NSRange(range, in: chunk)
            let t = Self.interpolate(points, at: r.location)
            wordStarts.append(elapsed + t)
            wordLocations.append(base + r.location)
            wordLengths.append(r.length)
            return true
        }

        text += chunk
        length += chunkLength
        elapsed += dur
    }

    /// Piecewise-linear time for a UTF-16 offset between anchor points.
    static func interpolate(_ points: [TimeAnchor], at offset: Int) -> Double {
        guard let first = points.first else { return 0 }
        if offset <= first.offset { return first.time }
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            if offset <= b.offset {
                let span = b.offset - a.offset
                guard span > 0 else { return b.time }
                return a.time + (b.time - a.time) * Double(offset - a.offset) / Double(span)
            }
        }
        return points.last?.time ?? 0
    }

    func build() -> NarrationTimeline {
        var tl = NarrationTimeline(text: text)
        tl.wordStarts = wordStarts
        tl.wordLocations = wordLocations
        tl.wordLengths = wordLengths
        tl.exactTiming = exact
        tl.duration = elapsed

        // Sentences start when their first word does.
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            // Skip whitespace-only "sentences" (paragraph breaks after headings)
            // and anything starting at the same instant as the previous one, so
            // every sentence skip actually moves.
            guard text[range].rangeOfCharacter(from: .alphanumerics) != nil else { return true }
            let r = NSRange(range, in: text)
            let start = startTime(forLocation: r.location)
            if let last = tl.sentenceStarts.last, start - last < 0.05 {
                tl.sentenceLengths[tl.sentenceLengths.count - 1] = NSMaxRange(r) - tl.sentenceLocations.last!
                return true
            }
            tl.sentenceLocations.append(r.location)
            tl.sentenceLengths.append(r.length)
            tl.sentenceStarts.append(start)
            return true
        }

        // Locate each heading in order and start a chapter there.
        var cursor = 0
        for title in headings {
            guard let found = HeadingDetector.locate(title, in: text, from: cursor) else { continue }
            tl.chapters.append(NarrationChapter(title: title,
                                                start: startTime(forLocation: found.location),
                                                location: found.location))
            cursor = found.location + found.length
        }
        return tl
    }

    /// Time of the first word at or after `location`.
    private func startTime(forLocation location: Int) -> Double {
        // wordLocations is ascending; find the first >= location.
        var lo = 0, hi = wordLocations.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if wordLocations[mid] < location { lo = mid + 1 } else { hi = mid }
        }
        return lo < wordStarts.count ? wordStarts[lo] : elapsed
    }
}

/// Finds section headings in plain text: short standalone lines (no closing
/// punctuation) that open a paragraph of body text — e.g. "Introduction",
/// "2 Related Work", an EPUB chapter title, or a markdown "# Heading" after the
/// markdown stripper removed the hashes.
enum HeadingDetector {
    static func headings(in text: String) -> [String] {
        let lines = text.components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        var result: [String] = []
        for (i, line) in lines.enumerated() where isCandidate(line) {
            // Must start a block: first line or preceded by a blank line.
            guard i == 0 || lines[i - 1].isEmpty else { continue }
            // Must be followed by body text (the next non-blank block).
            var j = i + 1
            while j < lines.count, lines[j].isEmpty { j += 1 }
            guard j < lines.count else { continue }
            var body = 0
            var k = j
            while k < lines.count, !lines[k].isEmpty { body += lines[k].count; k += 1 }
            guard body >= 60 else { continue }
            result.append(line)
        }
        // A wall of "headings" is a list, not structure.
        let paragraphs = lines.filter { !$0.isEmpty }.count
        if result.count > 3, Double(result.count) > Double(paragraphs) * 0.6 { return [] }
        return result
    }

    /// Where a heading occurs at or after `cursor` (UTF-16). Prefers an
    /// occurrence that starts a line — the heading itself — over the same words
    /// mentioned earlier in body text.
    static func locate(_ title: String, in text: String, from cursor: Int) -> NSRange? {
        let ns = text as NSString
        guard !title.isEmpty, cursor <= ns.length else { return nil }
        var search = NSRange(location: cursor, length: ns.length - cursor)
        var first: NSRange?
        while true {
            let r = ns.range(of: title, options: [], range: search)
            guard r.location != NSNotFound else { break }
            if first == nil { first = r }
            if r.location == 0 || ns.character(at: r.location - 1) == 10 /* \n */ { return r }
            let next = r.location + 1
            search = NSRange(location: next, length: ns.length - next)
        }
        return first
    }

    /// How many of `titles` can be found in `text`, in order.
    static func countLocated(_ titles: [String], in text: String) -> Int {
        var cursor = 0, n = 0
        for t in titles {
            guard let r = locate(t, in: text, from: cursor) else { continue }
            n += 1
            cursor = r.location + r.length
        }
        return n
    }

    static func isCandidate(_ line: String) -> Bool {
        let count = line.count
        guard (2...80).contains(count), line.contains(where: { $0.isLetter }) else { return false }
        if let last = line.last, ".,;:!?…\"”'’-–—(".contains(last) { return false }
        if line.hasPrefix("-") || line.hasPrefix("•") || line.hasPrefix("*") { return false }
        let words = line.split(whereSeparator: { $0.isWhitespace })
        return words.count <= 12
    }
}
