import Foundation
import AppKit
import IOKit.ps

/// Something saved to listen to later.
struct InboxItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var text: String
    var headings: [String] = []
    var sourceURL: URL?
    var addedAt = Date()
    /// Cache key of a background-prepared recording (instant playback).
    var preparedKey: String?
    var error: String?
}

/// The read-later list, persisted in Application Support.
@MainActor
final class InboxStore: ObservableObject {
    @Published private(set) var items: [InboxItem] = []
    /// Item currently being prepared in the background.
    @Published var preparingID: UUID?

    private let url: URL

    init() {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("Narrateify", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("inbox.json")
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([InboxItem].self, from: data) {
            items = decoded
        }
    }

    func add(_ item: InboxItem) {
        items.append(item)
        persist()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        persist()
    }

    func removeAll() {
        items.removeAll()
        persist()
    }

    func update(_ id: UUID, _ change: (inout InboxItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url)
    }
}

extension AppState {
    // MARK: Adding

    /// Save text for later. A bare URL is fetched and its article extracted.
    func addToInbox(_ text: String, title: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { status = "Nothing to add"; return }
        if let url = Self.bareURL(in: trimmed) {
            addToInbox(url: url)
            return
        }
        inbox.add(InboxItem(title: title ?? String(trimmed.prefix(60)), text: trimmed))
        status = "Added to Inbox (\(inbox.items.count))"
        startInboxPrefetch()
    }

    func addToInbox(url: URL) {
        status = "Fetching \(url.host ?? "page") for your Inbox…"
        Task {
            do {
                let article = try await ArticleExtractor.fetch(url)
                self.inbox.add(InboxItem(title: article.title, text: article.text,
                                         headings: article.headings, sourceURL: url))
                self.status = "Added “\(article.title)” to Inbox"
                self.startInboxPrefetch()
            } catch {
                self.status = "Couldn't add page: \(error.localizedDescription)"
            }
        }
    }

    func addSelectionToInbox() {
        status = "Reading selection…"
        // The ⌘C fallback must not set off the clipboard auto-narrator.
        suppressClipboardWatch()
        TextCapture.selectedText(preferAccessibility: preferAXSelection,
                                 restoreClipboard: restoreClipboard) { [weak self] text in
            guard let self else { return }
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { self.status = "No text selected"; return }
            self.addToInbox(trimmed)
        }
    }

    // MARK: Playing

    /// Narrate an item (instant when prepared) and move it to History.
    func playInboxItem(_ item: InboxItem) {
        inbox.remove(item.id)
        enqueue(item.text, title: item.title, headings: item.headings)
    }

    func playAllInbox() {
        let items = inbox.items
        guard !items.isEmpty else { return }
        for item in items { playInboxItem(item) }
    }

    /// Whether an item's audio is ready for the *current* voice settings.
    func isPrepared(_ item: InboxItem) -> Bool {
        guard let key = item.preparedKey, history.record(forCacheKey: key) != nil else { return false }
        return inboxCacheKey(for: item) == key
    }

    /// The cache key an item would narrate with under the current settings.
    /// Memoized per item + settings fingerprint: the menu asks on every redraw
    /// (several times a second during playback) and a full plan means
    /// preprocessing and hashing the whole article.
    func inboxCacheKey(for item: InboxItem) -> String? {
        let config = voiceConfig(for: provider)
        let fingerprint = [config.signature, translateEnabled ? translateLanguage.rawValue : "-",
                           multiVoiceMode.rawValue, "\(secondVoices.sorted { $0.key < $1.key })",
                           "\(cleanText)\(speakStructures)\(citationMode.rawValue)",
                           "\(pronunciations.map { "\($0.from)>\($0.to)\($0.wholeWord)" })"]
            .joined(separator: "|")
        if let cached = inboxKeyMemo[item.id], cached.fingerprint == fingerprint { return cached.key }
        let key = makePlan(item.text, options: NarrateOptions(title: item.title, headings: item.headings))?.cacheKey
        if let key { inboxKeyMemo[item.id] = (fingerprint, key) }
        return key
    }

    // MARK: Background preparation

    /// Free engines only (no surprise bills), on AC power, not in Low Power
    /// Mode, and never while something is synthesizing or playing.
    var canPrefetchNow: Bool {
        guard inboxPrefetch, !isSynthesizing, !audio.isPlaying, !ReaderController.shared.isPlaying,
              !ProcessInfo.processInfo.isLowPowerModeEnabled, Self.onACPower,
              !translateEnabled, !provider.isCloud, readinessError(provider) == nil else { return false }
        return true
    }

    static var onACPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else {
            return true   // desktops without a battery report nothing useful
        }
        return type == kIOPMACPowerKey
    }

    /// (Re)arms the idle check that prepares the next unprepared item.
    func startInboxPrefetch() {
        guard inboxPrefetch else { return }
        if prefetchTimer == nil {
            let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.prefetchNextInboxItem() }
            }
            RunLoop.main.add(t, forMode: .common)
            prefetchTimer = t
        }
        prefetchNextInboxItem()
    }

    /// Stops any in-flight preparation (a live narration takes priority).
    func cancelInboxPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchToken = nil
        inbox.preparingID = nil
        if !inboxPrefetch {
            prefetchTimer?.invalidate()
            prefetchTimer = nil
        }
    }

    /// How many Inbox items to keep prepared ahead. Bounded by the History
    /// limit: prepared audio lives in History, so preparing more than it keeps
    /// would prune earlier preparations and re-render them forever.
    var inboxPrefetchHorizon: Int {
        historyLimit > 0 ? max(1, min(10, historyLimit / 2)) : 10
    }

    private func prefetchNextInboxItem() {
        guard prefetchTask == nil, canPrefetchNow else { return }
        guard let item = inbox.items.prefix(inboxPrefetchHorizon)
                .first(where: { $0.error == nil && !isPrepared($0) }),
              let plan = makePlan(item.text, options: NarrateOptions(title: item.title, headings: item.headings))
        else { return }
        if history.record(forCacheKey: plan.cacheKey) != nil {
            inbox.update(item.id) { $0.preparedKey = plan.cacheKey }
            return
        }
        inbox.preparingID = item.id
        let token = UUID()
        prefetchToken = token
        prefetchTask = Task {
            defer {
                // A cancelled task finishing late must not clear a newer one.
                if self.prefetchToken == token {
                    self.prefetchTask = nil
                    self.inbox.preparingID = nil
                }
            }
            do {
                _ = try await self.render(plan, live: false)
                self.inbox.update(item.id) { $0.preparedKey = plan.cacheKey }
            } catch {
                guard !Task.isCancelled else { return }
                self.inbox.update(item.id) { $0.error = error.localizedDescription }
            }
        }
    }
}
