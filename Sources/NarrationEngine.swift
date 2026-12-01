import Foundation
import AppKit
import AVFoundation
import CryptoKit

/// Everything that determines how one voice sounds — enough to build a client,
/// label the recording, and fingerprint it for the synthesis cache.
struct VoiceConfig: Hashable {
    var provider: TTSProviderKind
    /// Apple voice id / ElevenLabs voice id / OpenAI voice / Kokoro voice /
    /// Chatterbox language code.
    var voice: String
    var model: String
    var speed: Double = 1
    var stability: Double = 0
    var similarity: Double = 0
    var exaggeration: Double = 0
    var cfgWeight: Double = 0
    /// Chatterbox voice-cloning reference clip.
    var clonePath: String?
    var cloneName: String?

    var fileExtension: String { provider.isCloud ? "mp3" : "wav" }

    /// Only the fields that affect this engine's output.
    var signature: String {
        let f = { (d: Double) in String(format: "%.3f", d) }
        switch provider {
        case .appleTTS, .kokoro:
            return [provider.rawValue, voice, f(speed)].joined(separator: "|")
        case .openAI:
            return [provider.rawValue, voice, model, f(speed)].joined(separator: "|")
        case .elevenLabs:
            return [provider.rawValue, voice, model, f(speed), f(stability), f(similarity)].joined(separator: "|")
        case .chatterbox:
            return [provider.rawValue, voice, f(exaggeration), f(cfgWeight), clonePath ?? ""].joined(separator: "|")
        }
    }
}

/// Options for one narration request.
struct NarrateOptions {
    var title: String?
    /// Chapter titles from the source document (EPUB/PDF outline/HTML).
    var headings: [String] = []
    /// Speak a summary instead of the full text.
    var summarize: SummaryLength?
    /// Skip the replay-from-cache shortcut.
    var bypassCache = false
}

/// A fully resolved narration: cleaned text plus the voice and stages to apply.
struct NarrationPlan {
    var source: String
    var title: String?
    var headings: [String]
    var config: VoiceConfig
    var translateTo: TranslationLanguage?
    var summarize: SummaryLength?
    var multiVoice: MultiVoiceMode
    var castSignature: String
    var cacheKey = ""

    /// Stable fingerprint of everything that changes the audio.
    static func cacheKey(source: String, config: VoiceConfig, translateTo: TranslationLanguage?,
                         summarize: SummaryLength?, multiVoice: MultiVoiceMode, castSignature: String) -> String {
        let parts = ["v1", config.signature, translateTo?.rawValue ?? "-", summarize?.rawValue ?? "-",
                     multiVoice.rawValue, castSignature, source]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

enum NarrationError: LocalizedError {
    case empty
    var errorDescription: String? { "There was no speakable text." }
}

/// Up-front cost estimates for cloud engines (used by the confirmation prompt
/// and the stored per-recording estimate).
enum CostEstimator {
    /// ~150 spoken words per minute × ~6 characters per word.
    static let charactersPerMinute = 900.0

    static func cost(provider: TTSProviderKind, model: String, characters: Int,
                     seconds: Double? = nil, pricePerThousand: Double) -> Double {
        switch provider {
        case .elevenLabs:
            return Pricing.cost(credits: Pricing.credits(characters: characters, modelId: model),
                                pricePerThousand: pricePerThousand)
        case .openAI:
            if model == "gpt-4o-mini-tts" {
                let minutes = (seconds.map { $0 / 60 }) ?? Double(characters) / charactersPerMinute
                return minutes * OpenAIClient.pricePerMinute
            }
            return Double(characters) / 1000.0 * OpenAIClient.pricePerThousand(model: model)
        default:
            return 0
        }
    }
}

/// Duration of synthesized audio bytes.
enum AudioDuration {
    static func seconds(of data: Data) -> Double {
        let d = (try? AVAudioPlayer(data: data))?.duration ?? 0
        return d.isFinite ? d : 0
    }
}

// MARK: - Pipeline

extension AppState {

    /// The voice configuration for an engine, from the current settings.
    func voiceConfig(for kind: TTSProviderKind) -> VoiceConfig {
        switch kind {
        case .appleTTS:
            return VoiceConfig(provider: kind, voice: appleVoice.isEmpty ? AppleTTSClient.defaultVoiceIdentifier() : appleVoice,
                               model: "apple-tts", speed: speed)
        case .elevenLabs:
            return VoiceConfig(provider: kind, voice: voiceId, model: modelId, speed: speed,
                               stability: stability, similarity: similarityBoost)
        case .openAI:
            return VoiceConfig(provider: kind, voice: openAIVoice, model: openAIModel, speed: speed)
        case .kokoro:
            return VoiceConfig(provider: kind, voice: kokoroVoice, model: "kokoro", speed: speed)
        case .chatterbox:
            let clone = voiceClones.clone(id: chatterboxClone)
            return VoiceConfig(provider: kind, voice: chatterboxLanguage, model: "chatterbox-multilingual",
                               exaggeration: chatterboxExaggeration, cfgWeight: chatterboxCfgWeight,
                               clonePath: clone.map { voiceClones.url(for: $0).path }, cloneName: clone?.name)
        }
    }

    func makeClient(_ c: VoiceConfig) -> TTSProvider {
        switch c.provider {
        case .appleTTS:
            return AppleTTSClient(voiceIdentifier: c.voice, speed: c.speed)
        case .elevenLabs:
            return ElevenLabsClient(apiKey: apiKey, voiceId: c.voice, modelId: c.model,
                                    settings: .init(stability: c.stability, similarityBoost: c.similarity,
                                                    speed: c.speed))
        case .openAI:
            return OpenAIClient(apiKey: openAIKey, voice: c.voice, model: c.model, speed: c.speed)
        case .kokoro:
            return KokoroClient(baseURL: kokoro.baseURL, voice: c.voice, speed: c.speed)
        case .chatterbox:
            return ChatterboxClient(baseURL: chatterbox.baseURL, language: c.voice,
                                    exaggeration: c.exaggeration, cfgWeight: c.cfgWeight,
                                    audioPrompt: c.clonePath)
        }
    }

    func voiceLabel(_ c: VoiceConfig) -> String {
        switch c.provider {
        case .appleTTS:   return AppleTTSClient.displayName(for: c.voice)
        case .elevenLabs: return voices.first { $0.voiceId == c.voice }?.name ?? c.voice
        case .openAI, .kokoro: return c.voice
        case .chatterbox:
            let lang = ChatterboxClient.languageName(c.voice)
            return c.cloneName.map { "\($0) (cloned) · \(lang)" } ?? lang
        }
    }

    /// Why an engine can't narrate right now, or nil when it's ready.
    func readinessError(_ kind: TTSProviderKind) -> String? {
        switch kind {
        case .kokoro where kokoro.status != .running:
            return "Start the Kokoro server in Settings → Models."
        case .chatterbox where chatterbox.status != .running:
            return "Start the Chatterbox server in Settings → Models."
        default:
            return nil
        }
    }

    // MARK: Multi-voice casting

    /// Other voices of the same engine, in preference order (the user's chosen
    /// second voice first), used for dialogue and extra speakers.
    func alternateVoices(for primary: VoiceConfig) -> [VoiceConfig] {
        var candidates: [VoiceConfig] = []
        let second = secondVoices[primary.provider.rawValue] ?? ""
        func with(_ voice: String) -> VoiceConfig { var c = primary; c.voice = voice; return c }

        switch primary.provider {
        case .appleTTS:
            let installed = AppleTTSClient.installedVoices()
            let lang = installed.first { $0.id == primary.voice }?.language.prefix(2).lowercased() ?? "en"
            if installed.contains(where: { $0.id == second }) { candidates.append(with(second)) }
            let sameLanguage = installed.filter { $0.language.lowercased().hasPrefix(lang) }
            candidates += (sameLanguage.filter(\.premium) + sameLanguage.filter { !$0.premium }).map { with($0.id) }
        case .elevenLabs:
            if !second.isEmpty { candidates.append(with(second)) }
            candidates += voices.map { with($0.voiceId) }
        case .openAI:
            if !second.isEmpty { candidates.append(with(second)) }
            candidates += OpenAIClient.voices.map(with)
        case .kokoro:
            if !second.isEmpty { candidates.append(with(second)) }
            let prefix = primary.voice.prefix(1)
            candidates += kokoroVoices.filter { $0.hasPrefix(prefix) }.map(with)
        case .chatterbox:
            // Chatterbox voices differ by reference clip, not by name.
            func clone(_ id: String) -> VoiceConfig {
                var c = primary
                let found = voiceClones.clone(id: id)
                c.clonePath = found.map { voiceClones.url(for: $0).path }
                c.cloneName = found?.name
                return c
            }
            candidates.append(clone(second))
            candidates += ([""] + voiceClones.clones.map { $0.id.uuidString }).map(clone)
        }
        var seen: Set<String> = [primary.signature]
        return candidates.filter { seen.insert($0.signature).inserted }
    }

    /// Voice per role: narration and the first speaker use the main voice;
    /// dialogue and the second speaker use the second voice; further speakers
    /// cycle through the remaining voices.
    func castConfigs(for segments: [VoiceSegment], primary: VoiceConfig) -> [VoiceRole: VoiceConfig] {
        let roles = Set(segments.map(\.role))
        guard roles.count > 1 else { return [:] }
        let alternates = alternateVoices(for: primary)
        func alternate(_ n: Int) -> VoiceConfig {
            alternates.isEmpty ? primary : alternates[n % alternates.count]
        }
        var out: [VoiceRole: VoiceConfig] = [:]
        for role in roles {
            switch role {
            case .narrator:          out[role] = primary
            case .dialogue:          out[role] = alternate(0)
            case .speaker(0):        out[role] = primary
            case .speaker(let n):    out[role] = alternate(n - 1)
            }
        }
        return out
    }

    // MARK: Planning

    func makePlan(_ text: String, options: NarrateOptions, provider kind: TTSProviderKind? = nil) -> NarrationPlan? {
        let pre = textPreprocessor
        let spoken = pre.process(text)
        guard spoken.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
        let headings = options.headings.map { pre.process($0) }.filter { !$0.isEmpty }
        let config = voiceConfig(for: kind ?? provider)
        let translate = translateEnabled ? translateLanguage : nil
        let castSignature = multiVoiceMode == .off ? ""
            : alternateVoices(for: config).prefix(4).map(\.signature).joined(separator: ";")
        var plan = NarrationPlan(source: spoken, title: options.title, headings: headings, config: config,
                                 translateTo: translate, summarize: options.summarize,
                                 multiVoice: multiVoiceMode, castSignature: castSignature)
        plan.cacheKey = NarrationPlan.cacheKey(source: spoken, config: config, translateTo: translate,
                                               summarize: options.summarize, multiVoice: multiVoiceMode,
                                               castSignature: castSignature)
        return plan
    }

    // MARK: Cost confirmation

    enum CostDecision: Equatable { case proceed, cancel, switchTo(TTSProviderKind) }

    /// Asks before an expensive cloud narration (or one that would break the
    /// monthly budget), offering a free engine instead.
    func confirmCost(_ plan: NarrationPlan) -> CostDecision {
        guard plan.config.provider.isCloud else { return .proceed }
        let characters = plan.summarize.map { min($0.targetWords * 6, plan.source.count) } ?? plan.source.count
        let estimate = CostEstimator.cost(provider: plan.config.provider, model: plan.config.model,
                                          characters: characters, pricePerThousand: pricePerThousand)
        let month = Usage.compute(history.records).month
        let overBudget = monthlyBudget > 0 && month + estimate > monthlyBudget
        let overThreshold = costConfirmThreshold > 0 && estimate >= costConfirmThreshold
        guard overBudget || overThreshold else { return .proceed }

        let alert = NSAlert()
        alert.alertStyle = overBudget ? .warning : .informational
        alert.messageText = "Narrate with \(plan.config.provider.engineName)?"
        var info = "About \(characters.formatted()) characters · estimated \(Usage.money(estimate))."
        if overBudget {
            info += "\n\nThis would take you over your monthly budget "
                + "(\(Usage.money(month)) of \(Usage.money(monthlyBudget)) used)."
        }
        alert.informativeText = info
        alert.addButton(withTitle: "Narrate")
        alert.addButton(withTitle: "Cancel")
        var alternatives: [TTSProviderKind] = []
        if kokoro.status == .running { alternatives.append(.kokoro) }
        if chatterbox.status == .running { alternatives.append(.chatterbox) }
        alternatives.append(.appleTTS)
        for alt in alternatives { alert.addButton(withTitle: "Use \(alt.engineName) (free)") }
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:  return .proceed
        case .alertSecondButtonReturn: return .cancel
        default:
            let index = response.rawValue - NSApplication.ModalResponse.alertThirdButtonReturn.rawValue
            return alternatives.indices.contains(index) ? .switchTo(alternatives[index]) : .cancel
        }
    }

    // MARK: Rendering

    /// Synthesize one chunk with timing, retrying once on transient network errors.
    func synthesizeTimed(_ client: TTSProvider, text: String, retries: Int = 1) async throws -> SynthesisResult {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await client.synthesizeTimed(text: text)
            } catch {
                attempt += 1
                guard attempt <= retries, Self.isTransient(error) else { throw error }
                try await Task.sleep(nanoseconds: UInt64(0.8 * Double(attempt) * 1_000_000_000))
            }
        }
    }

    /// Whether an error is a transient network condition worth retrying.
    static func isTransient(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet,
             .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost:
            return true
        default:
            return false
        }
    }

    /// Runs a plan end to end — summarize/translate, cast voices, synthesize
    /// every chunk with timing, join, and save to History — and returns the
    /// saved record. With `live`, it also reports status and (when streaming is
    /// on) starts playback as chunks arrive; without, it's a silent background
    /// render (inbox preparation, Shortcuts "make audio file").
    func render(_ plan: NarrationPlan, live: Bool) async throws -> (record: NarrationRecord, streamed: Bool) {
        func report(_ s: String) { if live { status = s } }

        var text = plan.source
        if let length = plan.summarize {
            report("Summarizing…")
            text = try await Summarizer(apiKey: openAIKey, length: length, language: plan.translateTo)
                .summarize(text)
        } else if let lang = plan.translateTo {
            report("Translating…")
            text = try await Translator(apiKey: openAIKey, target: lang).translate(text)
        }
        try Task.checkCancellation()

        // Match the voice to the text's language for this narration only.
        var primary = plan.config
        let base = plan.translateTo?.rawValue
            ?? (autoDetectLanguage ? LanguageDetector.detectBaseCode(text) : nil)
        if primary.provider == .appleTTS, let v = appleVoiceMatching(base, current: primary.voice) {
            primary.voice = v
        }
        if primary.provider == .chatterbox, let l = chatterboxLanguageMatching(base) {
            primary.voice = l
        }

        let segments = VoiceCasting.segments(text, mode: plan.multiVoice)
        let cast = castConfigs(for: segments, primary: primary)
        let wantsStreaming = live && streamPlayback
        var units: [(text: String, config: VoiceConfig)] = []
        for segment in segments where segment.text.rangeOfCharacter(from: .alphanumerics) != nil {
            let config = cast[segment.role] ?? primary
            let chunks = config.provider == .kokoro && wantsStreaming && segments.count == 1
                ? BufferedTextChunker.chunk(segment.text)
                : TextChunker.chunk(segment.text)
            units += chunks.map { ($0, config) }
        }
        guard !units.isEmpty else { throw NarrationError.empty }

        // Document headings only describe the untransformed text, and are only
        // used when they're actually found in it (PDF outline labels often
        // differ from the page text); otherwise detect headings from the text.
        let documentHeadings = plan.summarize == nil && plan.translateTo == nil ? plan.headings : []
        let headings = HeadingDetector.countLocated(documentHeadings, in: text) >= 2
            ? documentHeadings : HeadingDetector.headings(in: text)
        var builder = TimelineBuilder(headings: headings)
        let streaming = wantsStreaming && units.count > 1
        let ext = primary.fileExtension
        let displayTitle = plan.title ?? String(text.prefix(80))
        var parts: [Data] = []
        var streamDir: URL?

        if streaming {
            let dir = streamingTempDir()
            streamDirectory = dir
            streamDir = dir
            audio.beginStreaming(minimumBuffer: primary.provider == .kokoro ? 18 : 0)
            isSynthesizing = false
            status = "Streaming…"
            startNowPlaying(displayTitle)
        }

        for (i, unit) in units.enumerated() {
            if live, !streaming, units.count > 1 { status = "Synthesizing… \(i + 1)/\(units.count)" }
            let result = try await synthesizeTimed(makeClient(unit.config), text: unit.text)
            try Task.checkCancellation()
            parts.append(result.audio)
            builder.append(unit.text, duration: AudioDuration.seconds(of: result.audio), anchors: result.anchors)
            if streaming, let dir = streamDir {
                let url = dir.appendingPathComponent("chunk-\(i).\(ext)")
                try result.audio.write(to: url)
                audio.enqueueStreaming(url: url)
                currentTimeline = builder.build()   // sentence/chapter skips while streaming
            }
        }
        if streaming { status = "Playing" }

        let timeline = builder.build()
        let combined = AudioJoiner.join(parts, fileExtension: ext)
        let duration = AudioDuration.seconds(of: combined)
        let cost = CostEstimator.cost(provider: primary.provider, model: primary.model,
                                      characters: text.count, seconds: duration,
                                      pricePerThousand: pricePerThousand)
        let credits = primary.provider == .elevenLabs
            ? Pricing.credits(characters: text.count, modelId: primary.model) : 0

        // Optionally shrink uncompressed WAV output to AAC m4a for storage.
        var audioData = combined
        var storedExtension = ext
        if compressAudio, ext == "wav", let compressed = await AudioCompressor.aacM4A(from: combined) {
            audioData = compressed
            storedExtension = "m4a"
        }
        try Task.checkCancellation()

        var voiceName = voiceLabel(primary)
        if Set(cast.values).count > 1 { voiceName += " + \(Set(cast.values).count - 1) more" }
        let record = try history.save(audio: audioData, text: text, engine: primary.provider.engineName,
                                      voiceId: primary.voice, voiceName: voiceName, modelId: primary.model,
                                      credits: credits, estimatedCost: cost, fileExtension: storedExtension,
                                      title: plan.title, cacheKey: plan.cacheKey, timeline: timeline)
        history.prune(maxItems: historyLimit)
        return (record, streaming)
    }

    /// Best installed Apple voice for the language `base` ("de"), or nil to keep
    /// `current` (already matching, unsupported, or no language).
    func appleVoiceMatching(_ base: String?, current: String) -> String? {
        guard let base else { return nil }
        let voices = AppleTTSClient.installedVoices()
        if let cur = voices.first(where: { $0.id == current }),
           cur.language.lowercased().hasPrefix(base.lowercased()) {
            return nil
        }
        let matches = voices.filter { $0.language.lowercased().hasPrefix(base.lowercased()) }
        return (matches.first { $0.premium } ?? matches.first)?.id
    }

    /// Chatterbox language code for `base`, or nil to keep the current one.
    func chatterboxLanguageMatching(_ base: String?) -> String? {
        guard let base else { return nil }
        return ChatterboxClient.defaultVoices.contains(base) ? base : nil
    }

    /// Scratch directory for streamed chunk files.
    func streamingTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Narrateify-Stream", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
