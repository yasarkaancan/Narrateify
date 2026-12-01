import XCTest
import AppKit
import AVFoundation
@testable import Narrateify

/// Tests for the long-form listening, input, voice, and cost features.
final class FeatureTests: XCTestCase {

    // MARK: TextChunker preserves characters

    func testChunkerPreservesEveryCharacterIncludingNewlines() {
        let para = "First sentence here. Second one!\nA new line? Yes.\n\n"
        let text = String(repeating: para, count: 120).trimmingCharacters(in: .whitespacesAndNewlines)
        let chunks = TextChunker.chunk(text, maxLength: 500)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertEqual(chunks.joined(), text)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 500 })
        XCTAssertTrue(chunks.joined().contains("\n\n"))
    }

    func testSentencePiecesSplitAfterTerminators() {
        XCTAssertEqual(TextChunker.sentencePieces("One. Two! Three? Four"),
                       ["One. ", "Two! ", "Three? ", "Four"])
        XCTAssertEqual(TextChunker.sentencePieces("He said “hi.” Then left."),
                       ["He said “hi.” ", "Then left."])
    }

    // MARK: Timeline

    func testTimelineEstimatesWordsAcrossChunks() {
        var b = TimelineBuilder()
        b.append("Hello world.", duration: 2.0)
        b.append("Second chunk here.", duration: 3.0)
        let tl = b.build()
        XCTAssertEqual(tl.text, "Hello world. Second chunk here.")
        XCTAssertEqual(tl.duration, 5.0, accuracy: 0.001)
        XCTAssertEqual(tl.wordStarts.count, 5)
        XCTAssertEqual(tl.wordStarts[0], 0, accuracy: 0.001)
        XCTAssertEqual(tl.wordStarts[2], 2.0, accuracy: 0.001)     // first word of chunk 2
        XCTAssertFalse(tl.exactTiming)
        XCTAssertEqual(tl.sentenceStarts.count, 2)
        XCTAssertEqual(tl.sentenceStarts[1], 2.0, accuracy: 0.001)
        // Word ranges point at the right text.
        let ns = tl.text as NSString
        XCTAssertEqual(ns.substring(with: tl.wordRange(3)), "chunk")
    }

    func testTimelineUsesEngineAnchors() {
        var b = TimelineBuilder()
        // "alpha beta gamma": anchors say "beta" starts at 1.5 s, "gamma" at 1.8 s.
        b.append("alpha beta gamma", duration: 2.0,
                 anchors: [TimeAnchor(offset: 6, time: 1.5), TimeAnchor(offset: 11, time: 1.8)])
        let tl = b.build()
        XCTAssertTrue(tl.exactTiming)
        XCTAssertEqual(tl.wordStarts[1], 1.5, accuracy: 0.001)
        XCTAssertEqual(tl.wordStarts[2], 1.8, accuracy: 0.001)
        XCTAssertEqual(tl.wordIndex(at: 1.6), 1)
        XCTAssertEqual(tl.wordIndex(atLocation: 13), 2)
    }

    func testTimelineChaptersFromHeadings() {
        var b = TimelineBuilder(headings: ["Introduction", "Methods"])
        b.append("Introduction\n\nWe study things. ", duration: 4)
        b.append("Methods\n\nWe did stuff.", duration: 4)
        let tl = b.build()
        XCTAssertEqual(tl.chapters.map(\.title), ["Introduction", "Methods"])
        XCTAssertEqual(tl.chapters[0].start, 0, accuracy: 0.001)
        XCTAssertEqual(tl.chapters[1].start, 4, accuracy: 0.001)
        XCTAssertEqual(tl.chapterIndex(at: 5), 1)
    }

    func testTimelineSentenceStartsAreStrictlyIncreasing() {
        var b = TimelineBuilder(headings: ["Introduction", "Methods"])
        b.append("Introduction\n\nFirst sentence here. Second one.\n\nMethods\n\nThird sentence.", duration: 8)
        let starts = b.build().sentenceStarts
        XCTAssertFalse(starts.isEmpty)
        XCTAssertEqual(starts, starts.sorted())
        XCTAssertEqual(Set(starts).count, starts.count)
    }

    func testTimelineRoundTripsThroughJSON() throws {
        var b = TimelineBuilder(headings: ["Intro"])
        b.append("Intro\n\nSome words here.", duration: 3)
        let tl = b.build()
        let decoded = try JSONDecoder().decode(NarrationTimeline.self, from: JSONEncoder().encode(tl))
        XCTAssertEqual(decoded, tl)
    }

    func testSentenceSkipTargets() {
        let starts = [0.0, 4.0, 9.0, 15.0]
        // Forward from inside sentence 2 → sentence 3.
        XCTAssertEqual(NarrationTimeline.sentenceSkipTarget(starts: starts, current: 5, delta: 1), 9)
        // Back well into a sentence → its own start.
        XCTAssertEqual(NarrationTimeline.sentenceSkipTarget(starts: starts, current: 7, delta: -1), 4)
        // Back right after a sentence began → previous sentence.
        XCTAssertEqual(NarrationTimeline.sentenceSkipTarget(starts: starts, current: 4.5, delta: -1), 0)
        // Clamped at both ends.
        XCTAssertEqual(NarrationTimeline.sentenceSkipTarget(starts: starts, current: 16, delta: 1), 15)
        XCTAssertEqual(NarrationTimeline.sentenceSkipTarget(starts: starts, current: 0.2, delta: -1), 0)
        XCTAssertNil(NarrationTimeline.sentenceSkipTarget(starts: [], current: 0, delta: 1))
    }

    // MARK: Headings

    func testHeadingDetectorFindsSectionTitles() {
        let body = String(repeating: "This is a sentence of body text that goes on. ", count: 3)
        let text = "Introduction\n\n\(body)\n\n2 Related Work\n\n\(body)\n\nNot a heading.\n\n\(body)"
        XCTAssertEqual(HeadingDetector.headings(in: text), ["Introduction", "2 Related Work"])
    }

    func testHeadingDetectorIgnoresShortListsAndPlainProse() {
        XCTAssertEqual(HeadingDetector.headings(in: "Just one paragraph of prose with a full stop."), [])
        let list = "Apples\n\nPears\n\nPlums\n\nCherries\n\nGrapes"
        XCTAssertEqual(HeadingDetector.headings(in: list), [])
    }

    func testHeadingLocationPrefersLineStart() {
        let text = "We start with the Introduction of terms.\nIntroduction\nBody."
        let r = HeadingDetector.locate("Introduction", in: text, from: 0)
        XCTAssertEqual(r?.location, (text as NSString).range(of: "\nIntroduction").location + 1)
        XCTAssertEqual(HeadingDetector.locate("Body.", in: "x Body.", from: 0)?.location, 2) // fallback
        XCTAssertEqual(HeadingDetector.countLocated(["Introduction", "Missing", "Body."], in: text), 2)
    }

    // MARK: Spoken formatting

    func testLatexIsSpoken() {
        XCTAssertEqual(SpokenFormatter.speakLatex("\\frac{a}{b}"), "a over b")
        XCTAssertEqual(SpokenFormatter.speakLatex("x^2 + y^2 = z^2"),
                       "x squared plus y squared equals z squared")
        XCTAssertEqual(SpokenFormatter.speakLatex("\\sqrt{x}"), "the square root of x")
        XCTAssertEqual(SpokenFormatter.speakLatex("\\alpha_i"), "alpha sub i")
        XCTAssertEqual(SpokenFormatter.speakLatex("\\sum_{i=1}^{n} x_i"),
                       "the sum from i equals 1 to n of x sub i")
        XCTAssertEqual(SpokenFormatter.speakLatex("A^{-1}"), "A inverse")
    }

    func testInlineMathVersusCurrency() {
        XCTAssertEqual(SpokenFormatter.replaceMath(in: "where $x^2$ grows"), "where x squared grows")
        XCTAssertEqual(SpokenFormatter.replaceMath(in: "It costs $5 and $10 today."),
                       "It costs $5 and $10 today.")
        XCTAssertTrue(SpokenFormatter.replaceMath(in: "$$E = mc^2$$").contains("E equals m c squared"))
    }

    func testCodeBlocksAreSummarized() {
        let text = "Before.\n```swift\nlet a = 1\nlet b = 2\n```\nAfter."
        let out = SpokenFormatter.replaceCodeBlocks(in: text)
        XCTAssertTrue(out.contains("Code block in Swift, 2 lines, skipped."))
        XCTAssertFalse(out.contains("let a"))
        XCTAssertTrue(out.hasPrefix("Before.") && out.hasSuffix("After."))
    }

    func testTablesAreReadRowByRow() {
        let table = "| Name | Age |\n|------|-----|\n| Ada | 36 |\n| Alan | 41 |"
        let out = SpokenFormatter.replaceTables(in: "Intro\n" + table + "\nOutro")
        XCTAssertTrue(out.contains("Table with 2 rows and 2 columns."))
        XCTAssertTrue(out.contains("Row 1: Name: Ada, Age: 36."))
        XCTAssertTrue(out.contains("Row 2: Name: Alan, Age: 41."))
        XCTAssertFalse(out.contains("|"))
    }

    func testMathSymbols() {
        XCTAssertEqual(SpokenFormatter.replaceMathSymbols(in: "a≤b")
            .split(separator: " ").joined(separator: " "), "a less than or equal to b")
    }

    func testPreprocessorAppliesStructuresOnlyWhenEnabled() {
        let text = "Value $x^2$ here."
        XCTAssertEqual(TextPreprocessor(speakStructures: true).process(text), "Value x squared here.")
        XCTAssertTrue(TextPreprocessor(stripMarkdown: false, speakStructures: false).process(text).contains("$x^2$"))
    }

    func testShortTextIsNotPaddedIntoASummary() async throws {
        // No API key needed: short text returns before any request is made.
        let s = Summarizer(apiKey: "", length: .brief)
        let out = try await s.summarize("A short note of a few words.")
        XCTAssertEqual(out, "A short note of a few words.")
    }

    // MARK: Voice casting

    func testDialogueSegments() {
        let segs = VoiceCasting.segments("She said, “Hello there.” Then she left.", mode: .dialogue)
        XCTAssertEqual(segs.map(\.role), [.narrator, .dialogue, .narrator])
        XCTAssertEqual(segs[1].text.trimmingCharacters(in: .whitespaces), "Hello there.")
        XCTAssertFalse(segs.map(\.text).joined().contains("“"))
    }

    func testDialogueWithoutQuotesStaysSingleVoice() {
        let text = "No dialogue in this one."
        XCTAssertEqual(VoiceCasting.segments(text, mode: .dialogue), [VoiceSegment(text: text, role: .narrator)])
    }

    func testSpeakerSegmentsStripLabelsAndNumberSpeakers() {
        let text = "Alice: Hi Bob.\nBob: Hi Alice.\nAlice: How are you?\nstill Alice here"
        let segs = VoiceCasting.segments(text, mode: .speakers)
        XCTAssertEqual(segs.map(\.role), [.speaker(0), .speaker(1), .speaker(0)])
        XCTAssertTrue(segs[0].text.hasPrefix("Hi Bob."))
        XCTAssertTrue(segs[2].text.contains("still Alice here"))
        XCTAssertFalse(segs.map(\.text).joined().contains("Alice:"))
    }

    func testProseLabelsAreNotSpeakers() {
        let text = "Note: this is important.\nWarning: be careful."
        XCTAssertEqual(VoiceCasting.segments(text, mode: .speakers).count, 1)
        let steps = "Step 1: mix.\nStep 2: bake.\nChapter 3: eat."
        XCTAssertEqual(VoiceCasting.segments(steps, mode: .speakers), [VoiceSegment(text: steps, role: .narrator)])
    }

    func testStrayLatexBraceIsNotSpoken() {
        XCTAssertEqual(SpokenFormatter.speakLatex("x}"), "x")
    }

    // MARK: URL scheme

    func testURLCommandParsing() {
        func parse(_ s: String) -> URLCommand? { URLCommand.parse(URL(string: s)!) }
        XCTAssertEqual(parse("narrateify://narrate?text=Hello%20world"), .narrate(text: "Hello world", title: nil))
        XCTAssertEqual(parse("narrateify://narrate?url=https%3A%2F%2Fexample.com%2Fa"),
                       .narrateURL(URL(string: "https://example.com/a")!))
        XCTAssertEqual(parse("narrateify://later?text=Read%20me&title=T"), .later(text: "Read me", title: "T"))
        XCTAssertEqual(parse("narrateify://summarize?text=abc"), .summarize(text: "abc"))
        XCTAssertEqual(parse("narrateify://play-pause"), .playPause)
        XCTAssertEqual(parse("narrateify://next-chapter"), .nextChapter)
        XCTAssertNil(parse("narrateify://narrate"))                         // no text
        XCTAssertNil(parse("narrateify://narrate?url=file:///etc/passwd"))  // not http(s)
        XCTAssertNil(parse("other://narrate?text=x"))
        XCTAssertNil(parse("narrateify://explode"))
    }

    // MARK: Engine timing anchors

    func testElevenLabsWordAnchors() {
        let chars = ["H", "i", " ", "y", "o", "u"]
        let times = [0.0, 0.1, 0.2, 0.3, 0.4, 0.5]
        XCTAssertEqual(ElevenLabsClient.wordAnchors(characters: chars, startTimes: times),
                       [TimeAnchor(offset: 0, time: 0), TimeAnchor(offset: 3, time: 0.3)])
    }

    func testKokoroTokenAnchors() {
        let anchors = KokoroClient.anchors(for: [("Hello", 0.0), (",", 0.4), ("world", 0.5)],
                                           in: "Hello, world")
        XCTAssertEqual(anchors, [TimeAnchor(offset: 0, time: 0), TimeAnchor(offset: 7, time: 0.5)])
    }

    // MARK: Cost & cache

    func testCloudUsageCountsCharactersAndCredits() {
        func record(_ engine: String, _ chars: Int, credits: Double = 0, daysAgo: Double = 0) -> NarrationRecord {
            var r = NarrationRecord(id: UUID(), date: Date().addingTimeInterval(-daysAgo * 86_400),
                                    text: "", characterCount: chars, credits: credits, estimatedCost: 0,
                                    duration: 1, fileName: "x", voiceId: "v", voiceName: "V", modelId: "m")
            r.engine = engine
            return r
        }
        let stats = Usage.compute([
            record("ElevenLabs", 1_000, credits: 500),
            record("OpenAI", 2_000),
            record("Kokoro (local)", 9_999),            // local: not counted
            record("Apple (built-in)", 9_999),          // local: not counted
            record("OpenAI", 4_000, daysAgo: 400)       // last year: all-time only
        ])
        XCTAssertEqual(stats.todayCharacters, 3_000)
        XCTAssertEqual(stats.monthCharacters, 3_000)
        XCTAssertEqual(stats.allTimeCharacters, 7_000)
        XCTAssertEqual(stats.monthCredits, 500)
        XCTAssertEqual(stats.byEngine, [.init(engine: "OpenAI", characters: 2_000),
                                        .init(engine: "ElevenLabs", characters: 1_000)])
    }

    func testCreditsNote() {
        XCTAssertEqual(Usage.creditsNote(provider: .elevenLabs, model: "eleven_flash_v2_5", characters: 42_000),
                       "≈ \(21_000.formatted()) credits")
        XCTAssertNil(Usage.creditsNote(provider: .openAI, model: "tts-1", characters: 42_000))
    }

    func testCacheKeyIsStableAndSensitive() {
        let config = VoiceConfig(provider: .kokoro, voice: "af_heart", model: "kokoro", speed: 1)
        func key(_ text: String, _ c: VoiceConfig = config, summarize: SummaryLength? = nil) -> String {
            NarrationPlan.cacheKey(source: text, config: c, translateTo: nil, summarize: summarize,
                                   multiVoice: .off, castSignature: "")
        }
        XCTAssertEqual(key("Hello"), key("Hello"))
        XCTAssertNotEqual(key("Hello"), key("Hello!"))
        var other = config; other.voice = "am_adam"
        XCTAssertNotEqual(key("Hello"), key("Hello", other))
        var faster = config; faster.speed = 1.1
        XCTAssertNotEqual(key("Hello"), key("Hello", faster))
        XCTAssertNotEqual(key("Hello"), key("Hello", summarize: .brief))
        // Settings that don't affect this engine don't change the key.
        var irrelevant = config; irrelevant.stability = 0.9
        XCTAssertEqual(key("Hello"), key("Hello", irrelevant))
    }

    // MARK: Audiobook chapters

    func testChapterListAcrossParts() {
        let list = AudiobookExporter.chapterList(parts: [
            (title: "Book", duration: 100, chapters: [NarrationChapter(title: "One", start: 0, location: 0),
                                                      NarrationChapter(title: "Two", start: 40, location: 9)]),
            (title: "Notes", duration: 50, chapters: [])
        ])
        XCTAssertEqual(list.map(\.title), ["Book — One", "Book — Two", "Notes"])
        XCTAssertEqual(list.map(\.start), [0, 40, 100])
    }

    func testNeroChapterBytes() {
        let d = [UInt8](MP4ChapterWriter.neroChapters([.init(title: "A", start: 1.5)]))
        XCTAssertEqual(Array(d[0..<4]), [1, 0, 0, 0])               // version 1
        XCTAssertEqual(d[8], 1)                                     // one chapter
        XCTAssertEqual(MP4ChapterWriter.be64(d, 9), 15_000_000)    // 1.5 s in 100 ns
        XCTAssertEqual(d[17], 1)
        XCTAssertEqual(d[18], UInt8(ascii: "A"))
    }

    func testUTF8PrefixNeverSplitsCharacters() {
        let s = "aé日本"                                         // 1 + 2 + 3 + 3 bytes
        XCTAssertEqual(MP4ChapterWriter.utf8Prefix(s, limit: 4), Array("aé".utf8))
        XCTAssertEqual(MP4ChapterWriter.utf8Prefix(s, limit: 6), Array("aé日".utf8))
        XCTAssertNotNil(String(bytes: MP4ChapterWriter.utf8Prefix(String(repeating: "日", count: 400), limit: 1000),
                               encoding: .utf8))
    }

    func testChapterTrackSupportsVeryLongBooks() {
        // 40 hours at a 44.1 kHz movie timescale overflows 32 bits.
        let trak = MP4ChapterWriter.chapterTrack(id: 2, chapters: [.init(title: "A", start: 0),
                                                                   .init(title: "B", start: 100_000)],
                                                 sampleSizes: [3, 3], dataOffset: 100,
                                                 duration: 144_000, movieTimescale: 44_100)
        let tkhd = [UInt8](trak.child("tkhd")!.payload)
        XCTAssertEqual(tkhd[0], 1)                                       // version 1
        XCTAssertEqual(MP4ChapterWriter.be64(tkhd, 28), UInt64(144_000) * 44_100)   // v1: flags 4 + times 16 + id 4 + reserved 4
        XCTAssertEqual(MP4ChapterWriter.trackID(of: trak), 2)
    }

    func testAudiobookExportWritesReadableChapters() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NarrateifyTests-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.wav"), b = dir.appendingPathComponent("b.wav")
        try writeTone(to: a, seconds: 4)
        try writeTone(to: b, seconds: 3)
        let out = dir.appendingPathComponent("book.m4b")

        try await AudiobookExporter.export(parts: [
            .init(audioURL: a, title: "Part A", chapters: [NarrationChapter(title: "Intro", start: 0, location: 0),
                                                           NarrationChapter(title: "Middle", start: 2, location: 5)]),
            .init(audioURL: b, title: "Part B")
        ], title: "Test Book", to: out)

        let asset = AVURLAsset(url: out)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 7, accuracy: 0.2)
        let locales = try await asset.load(.availableChapterLocales)
        let locale = try XCTUnwrap(locales.first)
        let groups = try await asset.loadChapterMetadataGroups(withTitleLocale: locale,
                                                               containingItemsWithCommonKeys: [])
        var titles: [String] = []
        for g in groups { titles.append(try await g.items.first?.load(.stringValue) ?? "") }
        XCTAssertEqual(titles, ["Part A — Intro", "Part A — Middle", "Part B"])
        XCTAssertEqual(groups.map { $0.timeRange.start.seconds }, [0, 2, 4], accuracy: 0.05)
    }

    private func writeTone(to url: URL, seconds: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        let frames = AVAudioFrameCount(24_000 * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = sinf(Float(i) * 0.05) * 0.2 }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    // MARK: Documents

    @MainActor
    func testEPUBExtractionFollowsSpineAndFindsChapters() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("NarrateifyEPUB-\(UUID())")
        let book = root.appendingPathComponent("book")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: book.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try fm.createDirectory(at: book.appendingPathComponent("OEBPS"), withIntermediateDirectories: true)
        try "application/epub+zip".write(to: book.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)
        try """
        <?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """.write(to: book.appendingPathComponent("META-INF/container.xml"), atomically: true, encoding: .utf8)
        try """
        <package><metadata><dc:title>My Book</dc:title></metadata>
        <manifest><item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
        <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
        <item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/></manifest>
        <spine><itemref idref="nav"/><itemref idref="c1"/><itemref idref="c2"/></spine></package>
        """.write(to: book.appendingPathComponent("OEBPS/content.opf"), atomically: true, encoding: .utf8)
        for (n, title) in [(1, "The Beginning"), (2, "The End")] {
            try "<html><body><h1>\(title)</h1><p>Body text of chapter \(n), long enough to count as content.</p></body></html>"
                .write(to: book.appendingPathComponent("OEBPS/ch\(n).xhtml"), atomically: true, encoding: .utf8)
        }
        try "<html><body><nav>Contents</nav></body></html>"
            .write(to: book.appendingPathComponent("OEBPS/nav.xhtml"), atomically: true, encoding: .utf8)

        let epub = root.appendingPathComponent("book.epub")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = book
        zip.arguments = ["-qr", epub.path, "."]
        try zip.run(); zip.waitUntilExit()

        let doc = try XCTUnwrap(FileTextExtractor.document(from: epub))
        XCTAssertEqual(doc.title, "My Book")
        XCTAssertEqual(doc.headings, ["The Beginning", "The End"])
        let first = try XCTUnwrap(doc.text.range(of: "chapter 1"))
        let second = try XCTUnwrap(doc.text.range(of: "chapter 2"))
        XCTAssertLessThan(first.lowerBound, second.lowerBound)   // spine order, not manifest order
        XCTAssertFalse(doc.text.contains("Contents"))           // nav doc skipped
    }

    func testAttributedHeadingsFromFontSizes() {
        let doc = NSMutableAttributedString()
        doc.append(NSAttributedString(string: "Big Title\n", attributes: [.font: NSFont.systemFont(ofSize: 24)]))
        doc.append(NSAttributedString(string: String(repeating: "Body text sentence. ", count: 10) + "\n",
                                      attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        let out = AttributedTextExtractor.extract(doc)
        XCTAssertEqual(out.headings, ["Big Title"])
        XCTAssertTrue(out.text.hasPrefix("Big Title\n\nBody text"))
    }

    // MARK: Capture helpers

    func testReadFromHereSuffixSnapsToWordStart() {
        XCTAssertEqual(AXText.suffix(of: "Hello wonderful world", fromUTF16: 9), "wonderful world")
        XCTAssertEqual(AXText.suffix(of: "Hello", fromUTF16: 0), "Hello")
        XCTAssertNil(AXText.suffix(of: "Hello", fromUTF16: 5))
    }

    func testClipboardSnapshotRestoresAllTypes() {
        let pb = NSPasteboard(name: NSPasteboard.Name("NarrateifyTest-\(UUID())"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString("original", forType: .string)
        item.setData(Data([1, 2, 3]), forType: NSPasteboard.PasteboardType("com.example.custom"))
        pb.writeObjects([item])

        let snapshot = TextCapture.snapshot(pb)
        pb.clearContents()
        pb.setString("copied selection", forType: .string)
        TextCapture.restore(snapshot, to: pb)

        XCTAssertEqual(pb.string(forType: .string), "original")
        XCTAssertEqual(pb.data(forType: NSPasteboard.PasteboardType("com.example.custom")), Data([1, 2, 3]))
    }

    // MARK: History compatibility

    func testOldHistoryRecordsStillDecode() throws {
        let json = """
        [{"id":"\(UUID().uuidString)","date":0,"text":"Hi","characterCount":2,"credits":0,
          "estimatedCost":0,"duration":10,"fileName":"x.wav","voiceId":"v","voiceName":"V","modelId":"m"}]
        """
        let records = try JSONDecoder().decode([NarrationRecord].self, from: Data(json.utf8))
        XCTAssertNil(records[0].position)
        XCTAssertNil(records[0].cacheKey)
        XCTAssertEqual(records[0].displayTitle, "Hi")
        XCTAssertNil(records[0].progress)
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double,
                            file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
