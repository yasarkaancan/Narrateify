import Foundation
import SwiftUI
import Combine
import AppKit
import AVFoundation
import ServiceManagement

/// Single source of truth. Holds settings (persisted in UserDefaults) and
/// orchestrates: capture text -> synthesize -> play.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    // MARK: Settings (persisted)
    /// Which TTS engine is active.
    @Published var provider: TTSProviderKind {
        didSet { UserDefaults.standard.set(provider.rawValue, forKey: "ttsProvider") }
    }
    @Published var apiKey: String {
        didSet { Keychain.set(apiKey, account: "elevenLabsAPIKey") }
    }
    @Published var voiceId: String {
        didSet { UserDefaults.standard.set(voiceId, forKey: "elevenLabsVoiceId") }
    }
    @Published var modelId: String {
        didSet { UserDefaults.standard.set(modelId, forKey: "elevenLabsModelId") }
    }
    @Published var stability: Double {
        didSet { UserDefaults.standard.set(stability, forKey: "elevenLabsStability") }
    }
    @Published var similarityBoost: Double {
        didSet { UserDefaults.standard.set(similarityBoost, forKey: "elevenLabsSimilarity") }
    }
    @Published var speed: Double {
        didSet { UserDefaults.standard.set(speed, forKey: "elevenLabsSpeed") }
    }
    /// Master switch for the floating overlay. When off, nothing floats.
    @Published var overlayEnabled: Bool {
        didSet {
            UserDefaults.standard.set(overlayEnabled, forKey: "overlayEnabled")
            if !overlayEnabled { SynthesisOverlay.shared.hide() }
        }
    }
    /// Keep the overlay on screen as a media player after conversion finishes.
    @Published var keepPlayerVisible: Bool {
        didSet { UserDefaults.standard.set(keepPlayerVisible, forKey: "keepPlayerVisible") }
    }
    /// When the last narration used an installed local model, start its server
    /// automatically on the next app launch.
    @Published var autoStartLocalServer: Bool {
        didSet { UserDefaults.standard.set(autoStartLocalServer, forKey: "autoStartLocalServer") }
    }
    /// Whether Narrateify launches automatically at login (macOS login item).
    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != oldValue else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() }
                else             { try SMAppService.mainApp.unregister() }
            } catch {
                status = "Login item error: \(error.localizedDescription)"
            }
        }
    }
    /// The provider used by the most recent narration (drives auto-start).
    @Published var lastUsedProvider: TTSProviderKind? {
        didSet { UserDefaults.standard.set(lastUsedProvider?.rawValue, forKey: "lastUsedProvider") }
    }
    /// Selected Kokoro voice (local engine).
    @Published var kokoroVoice: String {
        didSet { UserDefaults.standard.set(kokoroVoice, forKey: "kokoroVoice") }
    }
    /// Selected Apple system-voice identifier (built-in, on-device engine).
    @Published var appleVoice: String {
        didSet { UserDefaults.standard.set(appleVoice, forKey: "appleVoice") }
    }
    /// When on, newly copied clipboard text is narrated automatically.
    @Published var clipboardWatch: Bool {
        didSet {
            UserDefaults.standard.set(clipboardWatch, forKey: "clipboardWatch")
            clipboardWatch ? startClipboardWatch() : stopClipboardWatch()
        }
    }
    /// Saved voice presets (engine + voice + model + sliders).
    @Published var presets: [VoicePreset] {
        didSet { persistPresets() }
    }
    /// Optional monthly cap on characters sent to cloud engines; 0 = none.
    @Published var monthlyCharacterLimit: Int {
        didSet { UserDefaults.standard.set(monthlyCharacterLimit, forKey: "monthlyCharacterLimit") }
    }
    /// Start playing the first chunk while later chunks still synthesize.
    @Published var streamPlayback: Bool {
        didSet { UserDefaults.standard.set(streamPlayback, forKey: "streamPlayback") }
    }
    /// Clean text before synthesis (strip markdown, expand abbreviations, tidy
    /// URLs) so voices stop reading literal `**` and raw links.
    @Published var cleanText: Bool {
        didSet { UserDefaults.standard.set(cleanText, forKey: "cleanText") }
    }
    /// User "say X as Y" pronunciation overrides, applied before synthesis.
    @Published var pronunciations: [PronunciationRule] {
        didSet {
            if let data = try? JSONEncoder().encode(pronunciations) {
                UserDefaults.standard.set(data, forKey: "pronunciations")
            }
        }
    }
    /// Auto-pick a voice that matches the text's detected language (Apple voices
    /// and Chatterbox languages). Off by default so an explicit voice choice is
    /// respected unless the user opts in.
    @Published var autoDetectLanguage: Bool {
        didSet { UserDefaults.standard.set(autoDetectLanguage, forKey: "autoDetectLanguage") }
    }
    /// How aggressively to strip scientific-paper citation noise ([65], author-
    /// year, reference lists) before synthesis.
    @Published var citationMode: CitationCleanupMode {
        didSet { UserDefaults.standard.set(citationMode.rawValue, forKey: "citationMode") }
    }
    /// Show the recognized text in an editable window before narrating a
    /// screenshot, so OCR mistakes can be fixed first.
    @Published var reviewScreenshotText: Bool {
        didSet { UserDefaults.standard.set(reviewScreenshotText, forKey: "reviewScreenshotText") }
    }
    /// Translate captured text into `translateLanguage` before synthesis (uses
    /// the OpenAI key). Off by default — narration stays in the source language.
    @Published var translateEnabled: Bool {
        didSet { UserDefaults.standard.set(translateEnabled, forKey: "translateEnabled") }
    }
    /// Target language for the translate-before-narrate stage.
    @Published var translateLanguage: TranslationLanguage {
        didSet { UserDefaults.standard.set(translateLanguage.rawValue, forKey: "translateLanguage") }
    }
    /// Maximum number of history recordings to keep (0 = unlimited). Older
    /// recordings beyond this are pruned automatically.
    @Published var historyLimit: Int {
        didSet {
            UserDefaults.standard.set(historyLimit, forKey: "historyLimit")
            history.prune(maxItems: historyLimit)
        }
    }
    /// Store WAV-engine output (Apple/Kokoro/Chatterbox) as compressed m4a.
    @Published var compressAudio: Bool {
        didSet { UserDefaults.standard.set(compressAudio, forKey: "compressAudio") }
    }
    // OpenAI (cloud) settings.
    @Published var openAIKey: String {
        didSet { Keychain.set(openAIKey, account: "openAIKey") }
    }
    @Published var openAIVoice: String {
        didSet { UserDefaults.standard.set(openAIVoice, forKey: "openAIVoice") }
    }
    @Published var openAIModel: String {
        didSet { UserDefaults.standard.set(openAIModel, forKey: "openAIModel") }
    }
    /// Selected Chatterbox language (local engine; "voice" == language_id).
    @Published var chatterboxLanguage: String {
        didSet { UserDefaults.standard.set(chatterboxLanguage, forKey: "chatterboxLanguage") }
    }
    /// Chatterbox expressiveness knobs.
    @Published var chatterboxExaggeration: Double {
        didSet { UserDefaults.standard.set(chatterboxExaggeration, forKey: "chatterboxExaggeration") }
    }
    @Published var chatterboxCfgWeight: Double {
        didSet { UserDefaults.standard.set(chatterboxCfgWeight, forKey: "chatterboxCfgWeight") }
    }

    // Selection capture.
    /// Read selected text via the Accessibility API first (no clipboard use).
    @Published var preferAXSelection: Bool {
        didSet { UserDefaults.standard.set(preferAXSelection, forKey: "preferAXSelection") }
    }
    /// Put the clipboard back after the ⌘C fallback.
    @Published var restoreClipboard: Bool {
        didSet { UserDefaults.standard.set(restoreClipboard, forKey: "restoreClipboard") }
    }
    // Long-form listening.
    /// Reopen recordings where they were left off.
    @Published var resumePlayback: Bool {
        didSet { UserDefaults.standard.set(resumePlayback, forKey: "resumePlayback") }
    }
    /// Pause while another app starts using the microphone (calls, meetings).
    @Published var pauseDuringCalls: Bool {
        didSet {
            UserDefaults.standard.set(pauseDuringCalls, forKey: "pauseDuringCalls")
            callMonitor.reconcile()
        }
    }
    /// Length of spoken summaries.
    @Published var summaryLength: SummaryLength {
        didSet { UserDefaults.standard.set(summaryLength.rawValue, forKey: "summaryLength") }
    }
    /// Speak math, summarize code blocks, and read tables row by row.
    @Published var speakStructures: Bool {
        didSet { UserDefaults.standard.set(speakStructures, forKey: "speakStructures") }
    }
    // Cost & cache.
    /// Replay an existing recording for an identical request instead of
    /// synthesizing (and paying) again.
    @Published var reuseCachedAudio: Bool {
        didSet { UserDefaults.standard.set(reuseCachedAudio, forKey: "reuseCachedAudio") }
    }
    /// Ask before sending at least this many characters to a cloud engine (0 = never).
    @Published var confirmCloudCharacters: Int {
        didSet { UserDefaults.standard.set(confirmCloudCharacters, forKey: "confirmCloudCharacters") }
    }
    /// Pre-synthesize Inbox items while idle on power (free engines only).
    @Published var inboxPrefetch: Bool {
        didSet {
            UserDefaults.standard.set(inboxPrefetch, forKey: "inboxPrefetch")
            inboxPrefetch ? startInboxPrefetch() : cancelInboxPrefetch()
        }
    }
    // Voices.
    /// Split narration across voices (quoted dialogue / speaker labels).
    @Published var multiVoiceMode: MultiVoiceMode {
        didSet { UserDefaults.standard.set(multiVoiceMode.rawValue, forKey: "multiVoiceMode") }
    }
    /// The second voice per engine (provider rawValue → voice id; for
    /// Chatterbox a voice-clone id, "" = default voice).
    @Published var secondVoices: [String: String] {
        didSet { UserDefaults.standard.set(secondVoices, forKey: "secondVoices") }
    }
    /// Selected Chatterbox voice clone id ("" = the model's default voice).
    @Published var chatterboxClone: String {
        didSet { UserDefaults.standard.set(chatterboxClone, forKey: "chatterboxClone") }
    }

    // Menu & guide.
    /// The menu-bar panel's items, in order (Settings → Menu).
    @Published var menuLayout: [MenuItemKind] {
        didSet {
            let d = UserDefaults.standard
            d.set(menuLayout.map(\.rawValue), forKey: "menuLayout")
            // Remember which items existed, so later versions can add new
            // default items to a customized menu.
            d.set(MenuItemKind.allCases.map(\.rawValue), forKey: "menuLayoutKnownItems")
        }
    }
    /// Show the Quick Guide (menu item, after onboarding, after updates).
    @Published var guideEnabled: Bool {
        didSet {
            UserDefaults.standard.set(guideEnabled, forKey: "guideEnabled")
            if !guideEnabled { GuideWindow.shared.close() }
        }
    }
    /// The selected Settings tab (so actions can open a specific tab).
    @Published var settingsTab = "models"

    // MARK: Runtime state
    @Published var status: String = "Ready"
    /// True while audio is being synthesized (drives the overlay's first phase).
    @Published var isSynthesizing = false
    /// True while a short voice preview is being fetched/synthesized.
    @Published private(set) var isPreviewing = false
    /// Whether the Settings window is currently on screen (drives the menu's
    /// "Settings (open)" affordance).
    @Published var settingsWindowOpen = false
    /// Pending reading-queue items (played back-to-back after the current one).
    @Published var queue: [QueueItem] = []
    /// When set, playback auto-pauses at this time (sleep timer).
    @Published private(set) var sleepTimerEnds: Date?
    /// Voices fetched from the ElevenLabs API (not persisted).
    @Published var voices: [ElevenLabsClient.Voice] = []
    @Published var voicesStatus: String = ""
    /// Available Kokoro voices (defaults built-in; refreshed from the server).
    @Published var kokoroVoices: [String] = KokoroClient.defaultVoices
    /// Available Chatterbox languages (defaults built-in; refreshed from server).
    @Published var chatterboxVoices: [String] = ChatterboxClient.defaultVoices
    /// The History recording that's loaded in the player (nil while streaming
    /// before it's saved, or for previews). Drives resume positions.
    @Published var nowPlayingRecordID: UUID?
    /// Word/sentence/chapter timing for what's playing (live while streaming).
    @Published var currentTimeline: NarrationTimeline?
    let audio = AudioController()
    let history = NarrationHistory()
    let kokoro = KokoroServer()
    let chatterbox = ChatterboxServer()
    let shortcutStore = ShortcutStore()
    let updateChecker = UpdateChecker()
    let voiceClones = VoiceCloneStore()
    let inbox = InboxStore()
    lazy var callMonitor = CallMonitor(state: self)

    private init() {
        let d = UserDefaults.standard
        // New installs default to Apple's built-in engine — it works instantly
        // with no API key or download. Existing users keep their stored choice.
        provider = TTSProviderKind(rawValue: d.string(forKey: "ttsProvider") ?? "") ?? .appleTTS
        // API keys live in the Keychain; transparently migrate any legacy
        // plaintext value stored in UserDefaults by older builds.
        apiKey  = Keychain.migratingValue(account: "elevenLabsAPIKey",
                                          legacyDefaultsKey: "elevenLabsAPIKey")
        voiceId = d.string(forKey: "elevenLabsVoiceId") ?? "21m00Tcm4TlvDq8ikWAM" // "Rachel" demo voice
        modelId = d.string(forKey: "elevenLabsModelId") ?? "eleven_multilingual_v2"
        stability       = d.object(forKey: "elevenLabsStability") as? Double ?? 0.5
        similarityBoost = d.object(forKey: "elevenLabsSimilarity") as? Double ?? 0.75
        speed           = d.object(forKey: "elevenLabsSpeed") as? Double ?? 1.0
        overlayEnabled    = d.object(forKey: "overlayEnabled") as? Bool ?? true
        keepPlayerVisible = d.object(forKey: "keepPlayerVisible") as? Bool ?? true
        autoStartLocalServer = d.object(forKey: "autoStartLocalServer") as? Bool ?? true
        // Reflect the real login-item state rather than a stored guess.
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        lastUsedProvider = (d.string(forKey: "lastUsedProvider"))
            .flatMap(TTSProviderKind.init(rawValue:))
        openAIKey   = Keychain.migratingValue(account: "openAIKey",
                                              legacyDefaultsKey: "openAIKey")
        openAIVoice = d.string(forKey: "openAIVoice") ?? "alloy"
        openAIModel = d.string(forKey: "openAIModel") ?? "gpt-4o-mini-tts"
        kokoroVoice = d.string(forKey: "kokoroVoice") ?? "af_heart"
        appleVoice  = d.string(forKey: "appleVoice")
            ?? AppleTTSClient.defaultVoiceIdentifier()
        clipboardWatch = d.object(forKey: "clipboardWatch") as? Bool ?? false
        presets = (d.data(forKey: "voicePresets"))
            .flatMap { try? JSONDecoder().decode([VoicePreset].self, from: $0) } ?? []
        monthlyCharacterLimit = d.object(forKey: "monthlyCharacterLimit") as? Int ?? 0
        streamPlayback = d.object(forKey: "streamPlayback") as? Bool ?? false
        cleanText = d.object(forKey: "cleanText") as? Bool ?? true
        pronunciations = (d.data(forKey: "pronunciations"))
            .flatMap { try? JSONDecoder().decode([PronunciationRule].self, from: $0) } ?? []
        autoDetectLanguage = d.object(forKey: "autoDetectLanguage") as? Bool ?? false
        citationMode = CitationCleanupMode(rawValue: d.string(forKey: "citationMode") ?? "") ?? .smart
        reviewScreenshotText = d.object(forKey: "reviewScreenshotText") as? Bool ?? true
        translateEnabled = d.object(forKey: "translateEnabled") as? Bool ?? false
        translateLanguage = TranslationLanguage(rawValue: d.string(forKey: "translateLanguage") ?? "")
            ?? .english
        historyLimit = d.object(forKey: "historyLimit") as? Int ?? 0
        compressAudio = d.object(forKey: "compressAudio") as? Bool ?? false
        chatterboxLanguage = d.string(forKey: "chatterboxLanguage") ?? "en"
        chatterboxExaggeration = d.object(forKey: "chatterboxExaggeration") as? Double ?? 0.5
        chatterboxCfgWeight    = d.object(forKey: "chatterboxCfgWeight") as? Double ?? 0.5
        preferAXSelection = d.object(forKey: "preferAXSelection") as? Bool ?? true
        restoreClipboard = d.object(forKey: "restoreClipboard") as? Bool ?? true
        resumePlayback = d.object(forKey: "resumePlayback") as? Bool ?? true
        pauseDuringCalls = d.object(forKey: "pauseDuringCalls") as? Bool ?? true
        summaryLength = SummaryLength(rawValue: d.string(forKey: "summaryLength") ?? "") ?? .brief
        speakStructures = d.object(forKey: "speakStructures") as? Bool ?? true
        reuseCachedAudio = d.object(forKey: "reuseCachedAudio") as? Bool ?? true
        confirmCloudCharacters = d.object(forKey: "confirmCloudCharacters") as? Int ?? 10_000
        inboxPrefetch = d.object(forKey: "inboxPrefetch") as? Bool ?? true
        multiVoiceMode = MultiVoiceMode(rawValue: d.string(forKey: "multiVoiceMode") ?? "") ?? .off
        secondVoices = d.dictionary(forKey: "secondVoices") as? [String: String] ?? [:]
        chatterboxClone = d.string(forKey: "chatterboxClone") ?? ""
        menuLayout = MenuLayout.sanitize(saved: d.stringArray(forKey: "menuLayout"),
                                         known: d.stringArray(forKey: "menuLayoutKnownItems"))
        guideEnabled = d.object(forKey: "guideEnabled") as? Bool ?? true

        // Re-publish AppState when the audio controller's published state changes,
        // so the menu bar icon/status stay in sync — and keep the system
        // Now Playing info (media keys / Control Center) current.
        audio.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                guard let self else { return }
                self.objectWillChange.send()
                self.refreshNowPlaying()
            }
            .store(in: &cancellables)
        // Likewise for history changes (so the Settings list updates live).
        history.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // …and the Kokoro server's install/run status + log.
        kokoro.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // …and the Chatterbox server's install/run status + log.
        chatterbox.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // …and the editable keyboard-shortcut bindings.
        shortcutStore.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // …and voice clones + the read-later inbox.
        voiceClones.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        inbox.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // Save the resume position whenever playback pauses or stops, and let
        // the call monitor know when it should be watching.
        audio.$isPlaying
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] playing in
                guard let self else { return }
                if !playing { self.savePlaybackPosition() }
                self.callMonitor.reconcile()
            }
            .store(in: &cancellables)
        // …and the GitHub update checker's result.
        updateChecker.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Begin watching the clipboard if the user left it enabled.
        if clipboardWatch { startClipboardWatch() }

        // Advance the reading queue (and clear Now Playing) when playback ends.
        audio.onFinished = { [weak self] in self?.handlePlaybackFinished() }

        // Hook the media keys / Control Center transport to playback.
        // Next/previous track jump between chapters (or sentences).
        NowPlayingController.shared.activate(
            play:   { [weak self] in self?.audio.play() },
            pause:  { [weak self] in self?.audio.pause() },
            toggle: { [weak self] in self?.audio.togglePlayPause() },
            skipBy: { [weak self] s in self?.audio.skip(by: s) },
            seekTo: { [weak self] t in self?.audio.seek(to: t) },
            next:     { [weak self] in self?.skipChapter(1) },
            previous: { [weak self] in self?.skipChapter(-1) }
        )

        // Periodically checkpoint the resume position while playing.
        let checkpoint = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.audio.isPlaying else { return }
                self.savePlaybackPosition()
            }
        }
        RunLoop.main.add(checkpoint, forMode: .common)

        if inboxPrefetch { startInboxPrefetch() }
    }

    /// Title shown in the system Now Playing panel for the current narration.
    func startNowPlaying(_ title: String) {
        NowPlayingController.shared.setTrack(title: title, duration: audio.duration)
    }

    private func refreshNowPlaying() {
        guard audio.hasAudio else { return }
        NowPlayingController.shared.updatePlayback(elapsed: audio.currentTime,
                                                   rate: audio.rate,
                                                   isPlaying: audio.isPlaying,
                                                   duration: audio.duration)
    }
    var synthesisTask: Task<Void, Never>?
    /// Inbox background preparation (see Inbox.swift).
    var prefetchTimer: Timer?
    var prefetchTask: Task<Void, Never>?
    var prefetchToken: UUID?
    var inboxKeyMemo: [UUID: (fingerprint: String, key: String)] = [:]
    var streamDirectory: URL?

    private func removeStreamFiles() {
        if let dir = streamDirectory { try? FileManager.default.removeItem(at: dir) }
        streamDirectory = nil
    }
    private var cancellables = Set<AnyCancellable>()

    var voiceSettings: ElevenLabsClient.VoiceSettings {
        .init(stability: stability, similarityBoost: similarityBoost, speed: speed)
    }

    /// Preprocessor built from the current settings. Pronunciation rules always
    /// apply; the markdown/abbreviation/URL stages follow the `cleanText` toggle.
    var textPreprocessor: TextPreprocessor {
        TextPreprocessor(stripMarkdown: cleanText,
                         expandAbbreviations: cleanText,
                         simplifyURLs: cleanText,
                         citationMode: citationMode,
                         pronunciations: pronunciations,
                         speakStructures: speakStructures)
    }

    // MARK: Triggers

    func narrateSelection() {
        status = "Reading selection…"
        // The selection grab copies (and restores) the clipboard; keep the
        // clipboard watcher from reacting to that.
        suppressClipboardWatch()
        TextCapture.selectedText(preferAccessibility: preferAXSelection,
                                 restoreClipboard: restoreClipboard) { [weak self] text in
            guard let self else { return }
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else {
                self.status = AXIsProcessTrusted()
                    ? "No text selected"
                    : "Grant Accessibility access in System Settings"
                return
            }
            self.narrate(trimmed)
        }
    }

    func narrateScreenshot() {
        status = "Select a region…"
        ScreenshotOCR.captureAndRecognize { [weak self] text in
            guard let self else { return }
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else {
                self.status = "No text found (or capture cancelled)"
                return
            }
            // OCR is imperfect on dense papers — let the user review/fix the
            // cleaned text before it's spoken (unless they've opted out).
            if self.reviewScreenshotText {
                let cleaned = self.textPreprocessor.process(trimmed)
                self.status = "Review the recognized text"
                TextReviewWindow.shared.show(text: cleaned, title: "Review Screenshot Text")
            } else {
                self.narrate(trimmed)
            }
        }
    }

    func narrateClipboard() {
        let text = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            status = "Clipboard has no text"
            return
        }
        narrate(text)
    }

    func stop() {
        savePlaybackPosition()
        // Nothing is loaded after a stop, so the recording becomes a
        // "Continue Listening" candidate again.
        nowPlayingRecordID = nil
        currentTimeline = nil
        synthesisTask?.cancel()
        synthesisTask = nil
        isSynthesizing = false
        SynthesisOverlay.shared.hide()
        audio.stop()
        removeStreamFiles()
        queue.removeAll()
        status = "Stopped"
        NowPlayingController.shared.clear()
    }

    /// Opens the Settings window on a tab ("models", "general", "menu",
    /// "history"). SwiftUI's Settings scene has no public open-from-code API
    /// outside views, so this triggers the app menu's own "Settings…" item.
    func openSettings(tab: String? = nil) {
        if let tab { settingsTab = tab }
        NSApp.activate(ignoringOtherApps: true)
        if let item = Self.settingsMenuItem(), let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }

    /// The "Settings…" item SwiftUI puts in the app menu. Matched by its
    /// action rather than ⌘, — keyboard layouts localize that key equivalent
    /// (e.g. ⌘ö on a Turkish layout) — and the title is localized too.
    static func settingsMenuItem() -> NSMenuItem? {
        let appMenu = NSApp.mainMenu?.items.first?.submenu?.items ?? []
        if let item = appMenu.first(where: { $0.action == Selector(("menuAction:")) }) { return item }
        return appMenu.first { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command }
    }

    /// Opens the Quick Narrate window (type/paste text → narrate).
    func showQuickNarrate() {
        QuickNarrateWindow.shared.show()
    }

    /// Fetch a web page's readable text and narrate it (queues if busy).
    func narrateURL(_ url: URL) {
        status = "Fetching \(url.host ?? "page")…"
        Task {
            do {
                let article = try await ArticleExtractor.fetch(url)
                self.enqueue(article.text, title: article.title, headings: article.headings)
            } catch {
                self.status = error.localizedDescription
            }
        }
    }

    /// A bare http(s) URL (no surrounding text), suitable for article fetching.
    nonisolated static func bareURL(in text: String) -> URL? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.contains(where: { $0 == " " || $0 == "\n" || $0 == "\t" }),
              s.lowercased().hasPrefix("http://") || s.lowercased().hasPrefix("https://"),
              let url = URL(string: s), url.host != nil else { return nil }
        return url
    }

    // MARK: Reading queue

    /// Narrate text now if idle, otherwise add it to the queue.
    func enqueue(_ text: String, title: String? = nil, headings: [String] = []) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // A finished narration stays loaded for replay, but isn't "busy" — only
        // queue behind audio that is still playing or paused mid-way. (Queuing
        // behind finished audio would strand the item: nothing advances it.)
        if isSynthesizing || (audio.hasAudio && !audio.finished) {
            queue.append(QueueItem(title: title ?? String(trimmed.prefix(50)), text: trimmed,
                                   headings: headings))
            status = "Queued — \(queue.count) waiting"
        } else {
            narrate(trimmed, options: NarrateOptions(title: title, headings: headings))
        }
    }

    func clearQueue() { queue.removeAll() }

    /// Remove a single queued item.
    func removeFromQueue(_ item: QueueItem) {
        queue.removeAll { $0.id == item.id }
    }

    /// Reorder queued items (driven by the menu's drag handles).
    func moveQueue(from offsets: IndexSet, to destination: Int) {
        queue.move(fromOffsets: offsets, toOffset: destination)
    }

    // MARK: Sleep timer

    private var sleepTimer: Timer?

    /// Auto-pause playback (and stop advancing the queue) after `minutes`.
    func startSleepTimer(minutes: Int) {
        cancelSleepTimer()
        guard minutes > 0 else { return }
        let ends = Date().addingTimeInterval(TimeInterval(minutes) * 60)
        sleepTimerEnds = ends
        let t = Timer(timeInterval: TimeInterval(minutes) * 60, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.fireSleepTimer() }
        }
        RunLoop.main.add(t, forMode: .common)
        sleepTimer = t
    }

    func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerEnds = nil
    }

    private func fireSleepTimer() {
        sleepTimer = nil
        sleepTimerEnds = nil
        queue.removeAll()      // don't roll into the next queued item
        audio.pause()
        status = "Paused by sleep timer"
    }

    private func playNextInQueue() {
        guard !queue.isEmpty else { return }
        let next = queue.removeFirst()
        narrate(next.text, options: NarrateOptions(title: next.title, headings: next.headings))
    }

    private func handlePlaybackFinished() {
        removeStreamFiles()
        if let id = nowPlayingRecordID { history.markFinished(id) }
        if queue.isEmpty {
            NowPlayingController.shared.clear()
        } else {
            playNextInQueue()
        }
    }

    /// Prompts for one or more documents (PDF/txt/rtf/md), extracts their text,
    /// and narrates / queues them.
    func narrateFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = FileTextExtractor.allowedTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }

        var added = 0
        var failed: [String] = []
        for url in panel.urls {
            if narrateDocument(at: url) { added += 1 } else { failed.append(url.lastPathComponent) }
        }
        if added == 0 && !failed.isEmpty {
            status = "Couldn't read text from \(failed.joined(separator: ", "))"
        } else if !failed.isEmpty {
            status = "Skipped \(failed.count) unreadable file(s)"
        }
    }

    /// Extracts a document's text (and chapters) and narrates / queues it.
    /// Returns false when no text could be read.
    @discardableResult
    func narrateDocument(at url: URL) -> Bool {
        guard let doc = FileTextExtractor.document(from: url),
              !doc.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        enqueue(doc.text, title: doc.title, headings: doc.headings)
        return true
    }

    /// Opens the live reader (word-by-word highlighting) for the given text,
    /// always using Apple's on-device engine since only it emits word ranges.
    func readAloudHighlighted(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { status = "No text to read"; return }
        let voice = appleVoice.isEmpty ? AppleTTSClient.defaultVoiceIdentifier() : appleVoice
        ReaderWindow.shared.show(text: trimmed, voiceIdentifier: voice, speed: speed)
    }

    /// Reads the current clipboard text in the live reader.
    func readClipboardHighlighted() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        readAloudHighlighted(text)
    }

    // MARK: Presets

    func saveCurrentAsPreset(named name: String) {
        presets.append(VoicePreset(
            name: name,
            provider: provider.rawValue,
            voiceId: voiceId,
            modelId: modelId,
            stability: stability,
            similarityBoost: similarityBoost,
            speed: speed,
            openAIVoice: openAIVoice,
            openAIModel: openAIModel,
            kokoroVoice: kokoroVoice,
            appleVoice: appleVoice,
            chatterboxLanguage: chatterboxLanguage,
            chatterboxExaggeration: chatterboxExaggeration,
            chatterboxCfgWeight: chatterboxCfgWeight,
            chatterboxClone: chatterboxClone))
    }

    func applyPreset(_ p: VoicePreset) {
        if let kind = TTSProviderKind(rawValue: p.provider) { provider = kind }
        voiceId = p.voiceId
        modelId = p.modelId
        stability = p.stability
        similarityBoost = p.similarityBoost
        speed = p.speed
        openAIVoice = p.openAIVoice
        openAIModel = p.openAIModel
        kokoroVoice = p.kokoroVoice
        appleVoice = p.appleVoice
        chatterboxLanguage = p.chatterboxLanguage
        chatterboxExaggeration = p.chatterboxExaggeration
        chatterboxCfgWeight = p.chatterboxCfgWeight
        chatterboxClone = p.chatterboxClone ?? ""
    }

    func deletePreset(_ p: VoicePreset) {
        presets.removeAll { $0.id == p.id }
    }

    private func persistPresets() {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        UserDefaults.standard.set(data, forKey: "voicePresets")
    }

    // MARK: Clipboard watch

    private var clipboardTimer: Timer?
    private var lastClipboardChange = NSPasteboard.general.changeCount
    private var lastClipboardText = ""
    /// Programmatic pasteboard use (e.g. the selection grab) sets this so the
    /// watcher ignores the resulting changes.
    private var suppressClipboardUntil = Date.distantPast

    func suppressClipboardWatch(for seconds: TimeInterval = 1.5) {
        suppressClipboardUntil = Date().addingTimeInterval(seconds)
    }

    private var powerObserver: NSObjectProtocol?

    private func startClipboardWatch() {
        // Suspend the poll loop in Low Power Mode to save battery; resume when it
        // turns off. (Observe the power-state change once.)
        if powerObserver == nil {
            powerObserver = NotificationCenter.default.addObserver(
                forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.reconcileClipboardWatch() }
            }
        }
        reconcileClipboardWatch()
    }

    private func stopClipboardWatch() {
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        if let powerObserver {
            NotificationCenter.default.removeObserver(powerObserver)
            self.powerObserver = nil
        }
    }

    /// Start/stop the poll loop to match the watch setting and power state.
    private func reconcileClipboardWatch() {
        guard clipboardWatch else {
            clipboardTimer?.invalidate(); clipboardTimer = nil
            return
        }
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            clipboardTimer?.invalidate(); clipboardTimer = nil
            status = "Clipboard watch paused (Low Power Mode)"
            return
        }
        guard clipboardTimer == nil else { return }
        lastClipboardChange = NSPasteboard.general.changeCount
        let t = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkClipboard() }
        }
        RunLoop.main.add(t, forMode: .common)
        clipboardTimer = t
        status = "Watching clipboard…"
    }

    private func checkClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastClipboardChange else { return }
        lastClipboardChange = pb.changeCount
        // Skip our own pipeline activity and the selection-copy round-trip.
        guard !isSynthesizing, Date() >= suppressClipboardUntil else { return }
        let text = pb.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty, text != lastClipboardText else { return }
        lastClipboardText = text
        narrate(text)
    }

    // MARK: Voices

    func refreshVoices() {
        let key = apiKey
        guard !key.isEmpty else {
            voicesStatus = "Enter your API key first."
            return
        }
        voicesStatus = "Loading voices…"
        Task {
            do {
                let fetched = try await ElevenLabsClient.fetchVoices(apiKey: key)
                self.voices = fetched.sorted { $0.name.lowercased() < $1.name.lowercased() }
                self.voicesStatus = "\(fetched.count) voices loaded"
            } catch {
                self.voicesStatus = error.localizedDescription
            }
        }
    }

    /// Pull the Kokoro voice list from the running local server.
    func refreshKokoroVoices() {
        let url = kokoro.baseURL
        Task {
            if let fetched = try? await KokoroClient.fetchVoices(baseURL: url), !fetched.isEmpty {
                self.kokoroVoices = fetched
            }
        }
    }

    /// Pull the Chatterbox language list from the running local server.
    func refreshChatterboxVoices() {
        let url = chatterbox.baseURL
        Task {
            if let fetched = try? await ChatterboxClient.fetchVoices(baseURL: url), !fetched.isEmpty {
                self.chatterboxVoices = fetched
            }
        }
    }

    // MARK: Voice preview

    /// Plays a short sample of the currently-selected voice so the user can
    /// audition it before narrating. Uses ElevenLabs' free hosted preview when
    /// available; otherwise synthesizes a brief sample with the active engine.
    /// Previews are NOT saved to history.
    /// The fixed sentence spoken by all voice previews.
    static let previewSample = "Hi! This is a quick preview of how this voice sounds."

    /// Audition a specific Apple system voice (by identifier) without changing
    /// the current selection. Not saved to history.
    func auditionApple(_ identifier: String) {
        guard !isPreviewing else { return }
        isPreviewing = true
        status = "Previewing \(AppleTTSClient.displayName(for: identifier))…"
        Task {
            do {
                let client = AppleTTSClient(voiceIdentifier: identifier, speed: speed)
                let data = try await client.synthesize(text: Self.previewSample)
                self.detachRecord()
                self.audio.load(data: data)
                self.status = "Voice preview"
                self.startNowPlaying("Voice preview")
            } catch {
                self.status = error.localizedDescription
            }
            self.isPreviewing = false
        }
    }

    /// Audition a specific ElevenLabs voice without changing the selection.
    /// Uses the free hosted preview when available; otherwise synthesizes.
    func auditionElevenLabs(_ voice: ElevenLabsClient.Voice) {
        guard !isPreviewing else { return }
        isPreviewing = true
        status = "Previewing \(voice.name)…"
        Task {
            do {
                let data: Data
                if let preview = voice.previewURL {
                    (data, _) = try await URLSession.shared.data(from: preview)
                } else {
                    let client = ElevenLabsClient(apiKey: apiKey, voiceId: voice.voiceId,
                                                  modelId: modelId, settings: voiceSettings)
                    data = try await client.synthesize(text: Self.previewSample)
                }
                self.detachRecord()
                self.audio.load(data: data)
                self.status = "Voice preview"
                self.startNowPlaying("Voice preview")
            } catch {
                self.status = error.localizedDescription
            }
            self.isPreviewing = false
        }
    }

    func previewVoice() {
        guard !isPreviewing else { return }
        let sample = Self.previewSample
        isPreviewing = true
        status = "Previewing voice…"

        Task {
            do {
                let data: Data
                switch provider {
                case .appleTTS:
                    let client = AppleTTSClient(voiceIdentifier: appleVoice, speed: speed)
                    data = try await client.synthesize(text: sample)
                case .elevenLabs:
                    if let v = voices.first(where: { $0.voiceId == voiceId }),
                       let preview = v.previewURL {
                        (data, _) = try await URLSession.shared.data(from: preview)
                    } else {
                        let client = ElevenLabsClient(apiKey: apiKey, voiceId: voiceId,
                                                      modelId: modelId, settings: voiceSettings)
                        data = try await client.synthesize(text: sample)
                    }
                case .openAI:
                    let client = OpenAIClient(apiKey: openAIKey, voice: openAIVoice,
                                              model: openAIModel, speed: speed)
                    data = try await client.synthesize(text: sample)
                case .kokoro:
                    guard kokoro.status == .running else {
                        status = "Start the Kokoro server to preview."
                        isPreviewing = false; return
                    }
                    let client = KokoroClient(baseURL: kokoro.baseURL, voice: kokoroVoice, speed: speed)
                    data = try await client.synthesize(text: sample)
                case .chatterbox:
                    guard chatterbox.status == .running else {
                        status = "Start the Chatterbox server to preview."
                        isPreviewing = false; return
                    }
                    let client = ChatterboxClient(baseURL: chatterbox.baseURL,
                                                  language: chatterboxLanguage,
                                                  exaggeration: chatterboxExaggeration,
                                                  cfgWeight: chatterboxCfgWeight)
                    data = try await client.synthesize(text: sample)
                }
                self.detachRecord()
                self.audio.load(data: data)
                self.status = "Voice preview"
                self.startNowPlaying("Voice preview")
            } catch {
                self.status = error.localizedDescription
            }
            self.isPreviewing = false
        }
    }

    // MARK: History playback

    /// Re-play a previously saved narration from history.
    /// Resumes from the saved position unless `resume` is false (or resume is
    /// turned off in Settings).
    func play(_ record: NarrationRecord, resume: Bool = true) {
        savePlaybackPosition()
        synthesisTask?.cancel()
        isSynthesizing = false
        audio.stop()
        removeStreamFiles()
        nowPlayingRecordID = nil
        audio.load(url: history.fileURL(for: record), autoplay: false)
        guard audio.hasAudio else {
            currentTimeline = nil
            status = "Couldn't play that recording — its audio file is missing or unreadable."
            return
        }
        nowPlayingRecordID = record.id
        currentTimeline = history.timeline(for: record)
        if resume, resumePlayback, let position = record.position, position > 5 {
            // Back up a moment so the listener regains context.
            audio.seek(to: max(0, position - 2))
            status = "Resumed at \(formatDuration(position))"
        } else {
            status = "Playing"
        }
        audio.play()
        startNowPlaying(record.displayTitle)
    }

    /// The most recent part-listened recording, picked up where it stopped.
    func continueListening() {
        guard let record = history.continueListening else { return }
        play(record)
    }

    /// Persist the current position of the loaded History recording.
    func savePlaybackPosition() {
        guard let id = nowPlayingRecordID, audio.hasAudio, !audio.finished else { return }
        history.setPosition(id, audio.currentTime)
    }

    /// Stop tracking the loaded recording (before playing a preview).
    func detachRecord() {
        savePlaybackPosition()
        nowPlayingRecordID = nil
        currentTimeline = nil
    }

    // MARK: Sentence & chapter navigation

    /// Jump by whole sentences (falls back to ±5 s without timing data).
    func skipSentence(_ delta: Int) {
        guard audio.hasAudio, delta != 0 else { return }
        guard let starts = currentTimeline?.sentenceStarts,
              let target = NarrationTimeline.sentenceSkipTarget(starts: starts, current: audio.currentTime,
                                                                delta: delta) else {
            audio.skip(by: Double(delta) * 5)
            return
        }
        audio.seek(to: target)
    }

    /// Jump by chapters/sections (falls back to sentences when there are none).
    func skipChapter(_ delta: Int) {
        guard let chapters = currentTimeline?.chapters, !chapters.isEmpty else {
            skipSentence(delta)
            return
        }
        guard let target = NarrationTimeline.sentenceSkipTarget(starts: chapters.map(\.start),
                                                                current: audio.currentTime,
                                                                delta: delta) else { return }
        audio.seek(to: target)
    }

    func jump(to chapter: NarrationChapter) {
        guard ensureRecordLoaded() else { return }
        audio.seek(to: chapter.start)
        if !audio.isPlaying { audio.play() }
    }

    /// Seek to the word at a transcript location (click-to-seek).
    func seek(toTextLocation location: Int) {
        guard let tl = currentTimeline, let i = tl.wordIndex(atLocation: location),
              ensureRecordLoaded() else { return }
        audio.seek(to: tl.wordStarts[i])
        if !audio.isPlaying { audio.play() }
    }

    /// A streamed narration unloads when it finishes; reload its saved
    /// recording so the transcript and chapter list can still seek into it.
    private func ensureRecordLoaded() -> Bool {
        if audio.hasAudio { return true }
        guard let id = nowPlayingRecordID, let record = history.record(id: id) else { return false }
        audio.load(url: history.fileURL(for: record), autoplay: false)
        if audio.hasAudio { startNowPlaying(record.displayTitle) }
        return audio.hasAudio
    }

    func delete(_ record: NarrationRecord) {
        history.delete(record)
    }

    // MARK: Overlay

    /// Dismiss the floating overlay (leaves any audio playing — reachable from
    /// the menu). Triggered by the overlay's close button.
    func closeOverlay() {
        SynthesisOverlay.shared.hide()
    }

    /// The overlay's "end" control: stop playback and dismiss the overlay.
    func endNarration() {
        stop()
        status = "Stopped"
        NowPlayingController.shared.clear()
        SynthesisOverlay.shared.hide()
    }

    func resetOverlayPosition() {
        SynthesisOverlay.shared.resetPosition()
    }

    // MARK: Startup / shutdown

    /// On launch: if the last narration used a local model that's installed,
    /// start its server so it's ready without the user opening Settings.
    func autoStartLastServerIfNeeded() {
        guard autoStartLocalServer else { return }
        switch lastUsedProvider {
        case .kokoro     where kokoro.isInstalled:     kokoro.start()
        case .chatterbox where chatterbox.isInstalled: chatterbox.start()
        default: break
        }
    }

    /// Terminate any running local servers — called on app quit so we never
    /// leave orphaned Python processes behind.
    func shutdownServers() {
        savePlaybackPosition()
        kokoro.stop()
        chatterbox.stop()
    }

    // MARK: Pipeline

    func narrate(_ text: String) {
        narrate(text, options: NarrateOptions())
    }

    /// Clean → (summarize / translate) → synthesize → save → play. Identical
    /// requests replay their saved recording; expensive cloud requests are
    /// confirmed first. The heavy lifting lives in `render` (NarrationEngine).
    func narrate(_ text: String, options: NarrateOptions) {
        // Remember the raw text so the clipboard watcher won't repeat it.
        lastClipboardText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var plan = makePlan(text, options: options) else {
            status = "Nothing to narrate"
            return
        }
        cancelInboxPrefetch()

        if replayFromCache(plan, options: options) { return }
        if let error = readinessError(plan.config.provider) { status = error; return }

        switch confirmCost(plan) {
        case .proceed:
            break
        case .cancel:
            status = "Cancelled"
            return
        case .switchTo(let kind):
            guard let alternative = makePlan(text, options: options, provider: kind) else { return }
            plan = alternative
            if replayFromCache(plan, options: options) { return }
            if let error = readinessError(kind) { status = error; return }
        }

        // Remember what we actually used, so we can auto-start it next launch.
        lastUsedProvider = plan.config.provider

        savePlaybackPosition()
        synthesisTask?.cancel()
        audio.stop()
        removeStreamFiles()
        nowPlayingRecordID = nil
        currentTimeline = nil
        status = "Synthesizing…"
        // Slick floating indicator — visible whether narration was triggered by
        // a global hotkey or from the menu. It morphs into a media player once
        // playback starts (unless the user has turned either behavior off).
        isSynthesizing = true
        if overlayEnabled { SynthesisOverlay.shared.show() }

        synthesisTask = Task {
            do {
                let (record, streamed) = try await self.render(plan, live: true)
                self.nowPlayingRecordID = record.id
                self.currentTimeline = self.history.timeline(for: record)
                if !streamed {
                    self.isSynthesizing = false
                    self.audio.load(url: self.history.fileURL(for: record))
                    self.status = "Playing"
                    self.startNowPlaying(record.displayTitle)
                }
                // Keep the overlay as a floating player, or dismiss it.
                if !(self.overlayEnabled && self.keepPlayerVisible) {
                    SynthesisOverlay.shared.hide()
                }
                // Sealing may synchronously advance the reading queue. Do this last.
                if streamed { self.audio.sealStreaming() }
            } catch {
                guard !Task.isCancelled else { return }
                self.audio.stop()
                self.removeStreamFiles()
                self.isSynthesizing = false
                self.status = error.localizedDescription
                SynthesisOverlay.shared.hide()
            }
        }
    }

    /// Plays a saved recording of an identical request, if allowed and present.
    private func replayFromCache(_ plan: NarrationPlan, options: NarrateOptions) -> Bool {
        guard reuseCachedAudio, !options.bypassCache,
              let hit = history.record(forCacheKey: plan.cacheKey) else { return false }
        play(hit, resume: false)
        if audio.hasAudio {
            status = "Replaying saved narration — no new synthesis"
            if overlayEnabled && keepPlayerVisible { SynthesisOverlay.shared.show() }
            return true
        }
        return false
    }

    /// Narrate a spoken summary of `text` (uses the OpenAI key).
    func summarizeAndNarrate(_ text: String, title: String? = nil) {
        guard !openAIKey.isEmpty else {
            status = "Add your OpenAI API key in Settings → Models to summarize."
            return
        }
        narrate(text, options: NarrateOptions(title: title.map { "Summary: \($0)" } ?? "Summary",
                                              summarize: summaryLength))
    }

    func summarizeSelection() {
        status = "Reading selection…"
        suppressClipboardWatch()
        TextCapture.selectedText(preferAccessibility: preferAXSelection,
                                 restoreClipboard: restoreClipboard) { [weak self] text in
            guard let self else { return }
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { self.status = "No text selected"; return }
            self.summarizeAndNarrate(trimmed)
        }
    }

    func summarizeClipboard() {
        let text = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { status = "Clipboard has no text"; return }
        if let url = Self.bareURL(in: text) {
            status = "Fetching \(url.host ?? "page")…"
            Task {
                do {
                    let article = try await ArticleExtractor.fetch(url)
                    self.summarizeAndNarrate(article.text, title: article.title)
                } catch { self.status = error.localizedDescription }
            }
        } else {
            summarizeAndNarrate(text)
        }
    }

    /// Reads from the caret (or, from the hotkey, the element under the
    /// pointer) to the end. From the menu the pointer is over our own panel,
    /// so only the caret of the previously active app is used.
    func readFromHere(usePointer: Bool = true) {
        guard AXIsProcessTrusted() else {
            status = "Grant Accessibility access in System Settings"
            return
        }
        status = "Finding text…"
        guard let text = AXText.textFromHere(usePointer: usePointer) else {
            status = usePointer ? "No readable text at the cursor or pointer"
                                : "Click into some text first (or use ⌃⌥F over any text)"
            return
        }
        narrate(text, options: NarrateOptions(title: "From \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "here")"))
    }
}
